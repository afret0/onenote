import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

Finder cardOf(String noteId) =>
    find.byWidgetPredicate((w) => w is NoteCard && w.note.id == noteId);

dynamic painterOf(WidgetTester tester, String noteId) =>
    tester
        .widget<CustomPaint>(find.descendant(
          of: cardOf(noteId),
          matching: find.byWidgetPredicate((w) =>
              w is CustomPaint &&
              w.foregroundPainter?.runtimeType.toString() ==
                  '_NoteCardBracketPainter'),
        ))
        .foregroundPainter;

Note fakeNote(String id, int createAt) => Note(
      id: id,
      notebookId: 'nb',
      title: id,
      content: '',
      format: 'markdown',
      assetRefs: '',
      headingIndex: '',
      createAt: createAt,
      updateAt: createAt,
      syncModifiedAt: createAt,
    );

double colorDistance(int a, int b) {
  final ha = HSLColor.fromColor(Color(a));
  final hb = HSLColor.fromColor(Color(b));
  final dh = (ha.hue - hb.hue).abs();
  final hue = dh > 180 ? 360 - dh : dh;
  return hue + 180 * (ha.lightness - hb.lightness).abs();
}

void main() {
  test('close base hashes are pushed apart and earlier bindings stay stable',
      () {
    String? a;
    String? b;
    for (var i = 0; a == null && i < 300; i++) {
      for (var j = i + 1; j < 300; j++) {
        final x = 'note-$i';
        final y = 'note-$j';
        if (colorDistance(noteBoundColor(x), noteBoundColor(y)) <
            noteAccentCloseDistance) {
          a = x;
          b = y;
          break;
        }
      }
    }
    expect(a, isNotNull);
    final first = fakeNote(a!, 1000);
    final second = fakeNote(b!, 2000);
    final map = noteAccentColors([second, first]);
    expect(map[a], noteBoundColor(a));
    expect(colorDistance(map[a]!, map[b]!),
        greaterThanOrEqualTo(noteAccentCloseDistance));
    expect(noteAccentColors([first, second]), map);
    final grown = noteAccentColors([first, second, fakeNote('note-new', 3000)]);
    expect(grown[a], map[a]);
    expect(grown[b], map[b]);
  });

  test('noteBoundColor stays inside the palette and is stable per id', () {
    final seen = <int>{};
    for (var i = 0; i < 64; i++) {
      final id = 'note-id-$i';
      final value = noteBoundColor(id);
      expect(notebookPalette, contains(value));
      expect(noteBoundColor(id), value);
      seen.add(value);
    }
    expect(seen.length, greaterThan(1));
  });

  test('bracket path hugs the left edge and wraps both left corners', () {
    const size = Size(300, 44);
    final metric = noteCardBracketPath(size).computeMetrics().single;
    final start = metric.getTangentForOffset(0)!.position;
    final end = metric.getTangentForOffset(metric.length)!.position;
    expect(start.dx, closeTo(4.575, 0.01));
    expect(start.dy, closeTo(4.575, 0.01));
    expect(end.dx, closeTo(4.575, 0.01));
    expect(end.dy, closeTo(size.height - 4.575, 0.01));
    var lastY = -1.0;
    for (var f = 0.0; f <= 1.0; f += 0.02) {
      final p = metric.getTangentForOffset(metric.length * f)!.position;
      expect(p.dx, lessThanOrEqualTo(4.68));
      expect(p.dy, greaterThanOrEqualTo(lastY - 0.01));
      lastY = p.dy;
    }
  });

  testWidgets(
      'note cards paint a corner-following accent bracket; notebook scope binds per-note color',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_accent_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late final Notebook work;
    late final Note alpha;
    late final Note beta;
    await tester.runAsync(() async {
      work = await db.createNotebook('工作');
      now += 1000;
      alpha = await db.createNote(work.id, title: 'alpha', content: 'a');
      now += 1000;
      beta = await db.createNote(work.id, title: 'beta', content: 'b');
      await state.init();
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await tester.pumpAndSettle();

    final t = buildInkTheme(Brightness.dark).extension<InkTokens>()!;
    Color muted(Color c) => Color.lerp(c, t.surface, noteBracketMute)!;
    final notebookColor = Color(state.notebookColor(work.id));
    for (final note in [alpha, beta]) {
      final card = tester.widget<NoteCard>(cardOf(note.id));
      expect(card.tintColor, notebookColor);
      final painter = painterOf(tester, note.id);
      expect(painter.accent, muted(notebookColor));
      expect(painter.outline, card.selected ? notebookColor : t.hairline);
    }

    await tester.tap(find.widgetWithText(ScopeTile, '工作'));
    await tester.pumpAndSettle();

    final accents = noteAccentColors([alpha, beta]);
    for (final note in [alpha, beta]) {
      final bound = Color(accents[note.id]!);
      final card = tester.widget<NoteCard>(cardOf(note.id));
      expect(card.tintColor, bound);
      final painter = painterOf(tester, note.id);
      expect(painter.accent, muted(bound));
      expect(painter.outline, card.selected ? bound : t.hairline);
    }

    expect(
        tester
            .widgetList<NoteCard>(find.byType(NoteCard))
            .where((w) => w.selected),
        isNotEmpty);

    await tester.tap(find.widgetWithText(ScopeTile, '全部'));
    await tester.pumpAndSettle();
    expect(tester.widget<NoteCard>(cardOf(alpha.id)).tintColor, notebookColor);
    expect(painterOf(tester, alpha.id).accent, muted(notebookColor));
  });
}