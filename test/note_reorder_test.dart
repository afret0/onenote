import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  group('reorderNote 数据层', () {
    late AppDb db;
    var now = 1700000000000;

    setUp(() {
      now = 1700000000000;
      db = AppDb(NativeDatabase.memory(), clock: () => now);
    });

    tearDown(() async {
      await db.close();
    });

    Future<Note> seed(Notebook notebook, String title) async {
      now += 1000;
      return db.createNote(notebook.id, title: title, content: '$title body');
    }

    test('时间序首次拖动转手动并回填回收站槽位, 不动 updateAt 不记版本', () async {
      final nb = await db.createNotebook('工作');
      final a = await seed(nb, '甲');
      final b = await seed(nb, '乙');
      final c = await seed(nb, '丙');
      now += 1000;
      final d = await seed(nb, '丁');
      await db.softDeleteNote(d.id);
      final versionsBefore = (await db.listVersions(a.id)).length;
      now += 1000;

      await db.reorderNote(a.id, 0);

      final rows = await db.listNotes(notebookId: nb.id);
      expect(rows.map((n) => n.title).toList(), ['甲', '丙', '乙']);
      expect(rows.map((n) => n.sortKey).toList(), [0, 1, 2]);
      expect((await db.getNote(d.id)).sortKey, 3);
      final movedRow = await db.getNote(a.id);
      expect(movedRow.updateAt, a.updateAt);
      expect((await db.listVersions(a.id)).length, versionsBefore);
      expect((await db.getNote(b.id)).updateAt, b.updateAt);
      expect((await db.getNote(c.id)).updateAt, c.updateAt);
    });

    test('手动序再次拖动只重排变化行, 越界目标夹到末位', () async {
      final nb = await db.createNotebook('工作');
      final a = await seed(nb, '甲');
      await seed(nb, '乙');
      final c = await seed(nb, '丙');
      await db.reorderNote(a.id, 0);

      await db.reorderNote(a.id, 99);

      final rows = await db.listNotes(notebookId: nb.id);
      expect(rows.map((n) => n.title).toList(), ['丙', '乙', '甲']);
      expect(rows.map((n) => n.sortKey).toList(), [0, 1, 2]);
      expect((await db.getNote(c.id)).updateAt, c.updateAt);
    });

    test('置顶已在顶部的笔记不写库', () async {
      final nb = await db.createNotebook('工作');
      await seed(nb, '甲');
      final b = await seed(nb, '乙');
      await db.reorderNote(b.id, 0);
      final before = await db.listNotes(notebookId: nb.id);

      await db.reorderNote(b.id, 0);

      final after = await db.listNotes(notebookId: nb.id);
      expect(after.map((n) => n.id).toList(), before.map((n) => n.id).toList());
      expect(after.map((n) => n.sortKey).toList(),
          before.map((n) => n.sortKey).toList());
    });
  });

  group('笔记列表拖动与置顶', () {
    Future<(AppDb, AppState, Notebook)> seed(WidgetTester tester,
        {bool lockMiddle = false}) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('onenote_reorder_test');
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
      late Notebook nb;
      await tester.runAsync(() async {
        nb = await db.createNotebook('工作');
        Future<void> note(String title) async {
          now += 1000;
          await db.createNote(nb.id, title: title, content: '$title body');
        }

        await note('甲');
        await note('乙');
        await note('丙');
        if (lockMiddle) {
          final rows = await db.listNotes(notebookId: nb.id);
          final middle = rows.firstWhere((n) => n.title == '乙');
          await state.setNotePassword(middle.id, 'pw');
          await state.lockApp();
        }
        await state.init();
        await state.selectScope(NoteScope.notebook(nb.id));
      });
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pumpAndSettle();
      return (db, state, nb);
    }

    List<String> titles(AppState state) =>
        state.notes.map((n) => n.title).toList();

    testWidgets('桌面整卡拖动改手动序, 不动 updateAt', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final (db, state, _) = await seed(tester);
        expect(titles(state), ['丙', '乙', '甲']);
        final before = state.notes.last.updateAt;

        final rect = tester.getRect(find.widgetWithText(NoteCard, '甲'));
        final gesture =
            await tester.startGesture(rect.center, kind: PointerDeviceKind.mouse);
        await gesture.moveBy(const Offset(0, -30));
        await tester.pump();
        await gesture.moveBy(const Offset(0, -60));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.moveBy(const Offset(0, -60));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.up();
        await tester.pumpAndSettle();

        expect(titles(state), ['甲', '丙', '乙']);
        expect(find.text('版本历史'), findsNothing);
        await tester.runAsync(() async {
          final rows = await db.listNotes(notebookId: state.scope.notebookId);
          expect(rows.map((n) => n.sortKey).toList(), [0, 1, 2]);
          expect(rows.first.updateAt, before);
        });
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('右键菜单置顶移到最顶, 已在顶部时置灰', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final (_, state, _) = await seed(tester);

        await tester.tap(find.widgetWithText(NoteCard, '甲'),
            buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.text('置顶'), findsOneWidget);
        await tester.tap(find.text('置顶'));
        await tester.pumpAndSettle();
        expect(titles(state), ['甲', '丙', '乙']);

        await tester.tap(find.widgetWithText(NoteCard, '甲'),
            buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        final pin = tester.widget<PopupMenuItem<String>>(
            find.widgetWithText(PopupMenuItem<String>, '置顶'));
        expect(pin.enabled, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('触屏长按后拖动排序, 松手不弹菜单不打开笔记', (WidgetTester tester) async {
      final (_, state, _) = await seed(tester);
      final opened = state.openNoteId;

      final rect = tester.getRect(find.widgetWithText(NoteCard, '甲'));
      final gesture =
          await tester.startGesture(rect.center, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(titles(state), ['甲', '丙', '乙']);
      expect(find.text('版本历史'), findsNothing);
      expect(state.openNoteId, opened);
    });

    testWidgets('触屏长按原地松手弹菜单, 不打开笔记, 菜单置顶可用',
        (WidgetTester tester) async {
      final (_, state, _) = await seed(tester);
      final opened = state.openNoteId;

      final rect = tester.getRect(find.widgetWithText(NoteCard, '乙'));
      final gesture =
          await tester.startGesture(rect.center, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.text('版本历史'), findsOneWidget);
      expect(find.text('置顶'), findsOneWidget);
      expect(state.openNoteId, opened);

      await tester.tap(find.text('置顶'));
      await tester.pumpAndSettle();
      expect(titles(state), ['乙', '丙', '甲']);
    });

    testWidgets('锁定笔记不可拖动且菜单置顶置灰', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final (_, state, _) = await seed(tester, lockMiddle: true);
        expect(titles(state), ['乙', '丙', '甲']);
        expect(state.isNoteLocked(state.notes.first.id), isTrue);

        final rect = tester.getRect(find.widgetWithText(NoteCard, '乙'));
        final gesture =
            await tester.startGesture(rect.center, kind: PointerDeviceKind.mouse);
        await gesture.moveBy(const Offset(0, 30));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 60));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(titles(state), ['乙', '丙', '甲']);

        await tester.tap(find.widgetWithText(NoteCard, '乙'),
            buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.text('输入密码解锁'), findsOneWidget);
        final pin = tester.widget<PopupMenuItem<String>>(
            find.widgetWithText(PopupMenuItem<String>, '置顶'));
        expect(pin.enabled, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}