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

Finder pillOf(String noteId, Color color) => find.descendant(
      of: cardOf(noteId),
      matching: find.byWidgetPredicate((w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == color &&
          (w.decoration as BoxDecoration).borderRadius != null),
    );

void main() {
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

  testWidgets(
      'note cards keep a rounded inset accent; notebook scope binds per-note color',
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

    final notebookColor = Color(state.notebookColor(work.id));
    for (final note in [alpha, beta]) {
      final card = tester.widget<NoteCard>(cardOf(note.id));
      expect(card.tintColor, notebookColor);
      final pill = pillOf(note.id, notebookColor);
      expect(pill, findsOneWidget);
      final pillSize = tester.getSize(pill);
      expect(pillSize.width, 3);
      expect(pillSize.height, 20);
      final inset = tester.getTopLeft(pill).dx -
          tester.getTopLeft(cardOf(note.id)).dx;
      expect(inset, greaterThanOrEqualTo(4));
      expect(pillSize.height,
          lessThan(tester.getSize(cardOf(note.id)).height));
    }

    await tester.tap(find.widgetWithText(ScopeTile, '工作'));
    await tester.pumpAndSettle();

    for (final note in [alpha, beta]) {
      final bound = Color(noteBoundColor(note.id));
      final card = tester.widget<NoteCard>(cardOf(note.id));
      expect(card.tintColor, bound);
      expect(pillOf(note.id, bound), findsOneWidget);
    }

    final selected = tester
        .widgetList<NoteCard>(find.byType(NoteCard))
        .firstWhere((w) => w.selected);
    final borderBox = tester.widget<Container>(find.descendant(
      of: cardOf(selected.note.id),
      matching: find.byWidgetPredicate(
          (w) => w is Container && w.foregroundDecoration is BoxDecoration),
    ));
    final border =
        (borderBox.foregroundDecoration as BoxDecoration).border as Border;
    expect(border.top.color, Color(noteBoundColor(selected.note.id)));

    await tester.tap(find.widgetWithText(ScopeTile, '全部'));
    await tester.pumpAndSettle();
    expect(tester.widget<NoteCard>(cardOf(alpha.id)).tintColor, notebookColor);
  });
}