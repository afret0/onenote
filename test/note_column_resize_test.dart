import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<(AppDb, AppState, Note)> seed(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_note_column');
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
    late Note note;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      now += 1000;
      note = await db.createNote(work.id,
          title: '列宽笔记', content: 'before\n\nafter');
      await state.refresh();
      await state.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    return (db, state, note);
  }

  Finder grips() => find.descendant(
      of: find.byType(NoteView),
      matching: find.byWidgetPredicate((w) =>
          w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn));

  double columnWidth(WidgetTester tester) =>
      tester.widget<MarkdownView>(find.byType(MarkdownView)).columnWidth!;

  Future<void> dragGrip(WidgetTester tester, double dx,
      {bool left = false}) async {
    final center =
        tester.getCenter(left ? grips().last : grips().first);
    final gesture = await tester.startGesture(center);
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(Offset(dx / 4, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('dragging either edge widens the note column and persists',
      (tester) async {
    final (db, state, note) = await seed(tester);
    expect(state.noteColumnWidth, isNull);
    expect(columnWidth(tester), noteTextColumnWidth);
    expect(grips(), findsNWidgets(2));

    await dragGrip(tester, 200);
    expect(state.noteColumnWidth, noteTextColumnWidth + 200);
    expect(columnWidth(tester), noteTextColumnWidth + 200);
    await tester.runAsync(() async {
      expect(await db.getSetting(AppDb.noteColumnWidthKey),
          '${(noteTextColumnWidth + 200).round()}');
    });

    await dragGrip(tester, -100, left: true);
    expect(state.noteColumnWidth, noteTextColumnWidth + 300);
    expect(columnWidth(tester), noteTextColumnWidth + 300);

    final state2 = AppState(db);
    addTearDown(state2.dispose);
    await tester.runAsync(() async {
      await state2.init();
      await state2.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state2),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    expect(state2.noteColumnWidth, noteTextColumnWidth + 300);
    expect(columnWidth(tester), noteTextColumnWidth + 300);
  });

  testWidgets('window shrink clamps display only, stored width unchanged',
      (tester) async {
    final (_, state, _) = await seed(tester);
    await dragGrip(tester, 200);
    expect(state.noteColumnWidth, noteTextColumnWidth + 200);
    tester.view.physicalSize = const Size(1100, 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(state.noteColumnWidth, noteTextColumnWidth + 200);
    expect(grips(), findsNWidgets(2));
    final areaRight = tester.getRect(find.byType(MarkdownView)).right;
    final right = tester.getRect(grips().first);
    expect(right.right, lessThanOrEqualTo(areaRight + 1));
  });
}