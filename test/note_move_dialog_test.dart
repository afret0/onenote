import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/content_cipher.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/remote_store.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

import 'sync/fake_remote_store.dart';

class GatedFakeStore extends FakeRemoteStore {
  Completer<void>? gate;
  Completer<void>? readStarted;

  @override
  Future<RemoteReadResult> read(String path, {String? ifNoneMatch}) async {
    final g = gate;
    if (g != null) {
      final started = readStarted;
      if (started != null && !started.isCompleted) started.complete();
      await g.future;
    }
    return super.read(path, ifNoneMatch: ifNoneMatch);
  }
}

void main() {
  Future<(AppDb, AppState, Notebook, Notebook)> seed(WidgetTester tester,
      {Future<void> Function(AppDb, AppState, Notebook, Notebook)? prepare,
      RemoteStore? syncStore}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_note_move_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db, syncStoreOverride: syncStore);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late Notebook work;
    late Notebook life;
    await tester.runAsync(() async {
      work = await db.createNotebook('工作');
      life = await db.createNotebook('生活');
      now += 1000;
      await db.createNote(work.id, title: 'buffer', content: 'buffer body');
      now += 1000;
      await db.createNote(work.id, title: '锅先生游记', content: 'travel body');
      await state.init();
      if (syncStore != null) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await prepare?.call(db, state, work, life);
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await tester.pumpAndSettle();
    return (db, state, work, life);
  }

  Future<void> openMoveDialog(WidgetTester tester, String title) async {
    await tester.tap(find.widgetWithText(NoteCard, title),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移动到…'));
    await tester.pumpAndSettle();
    expect(find.text('移动笔记'), findsOneWidget);
  }

  Future<void> flushSnackBar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  }

  testWidgets('move dialog batch-moves checked notes to the target notebook',
      (WidgetTester tester) async {
    final (db, _, work, life) = await seed(tester);
    await tester.tap(find.widgetWithText(ScopeTile, '工作'));
    await tester.pumpAndSettle();

    await openMoveDialog(tester, 'buffer');
    final dialog = find.byType(Dialog);
    await tester.tap(find.descendant(
        of: dialog, matching: find.widgetWithText(CheckboxListTile, '锅先生游记')));
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: dialog, matching: find.text('生活')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '移动'));
    await tester.pumpAndSettle();

    expect(find.text('已移动 2 篇到「生活」'), findsOneWidget);
    expect(find.widgetWithText(NoteCard, 'buffer'), findsNothing);
    expect(find.widgetWithText(NoteCard, '锅先生游记'), findsNothing);
    await tester.runAsync(() async {
      final rows = await db.listNotes(notebookId: life.id);
      expect(rows.length, 2);
      expect((await db.listNotes(notebookId: work.id)), isEmpty);
    });
    await flushSnackBar(tester);
  });

  testWidgets('locked target notebook is selectable and unlocks before moving',
      (WidgetTester tester) async {
    final (db, state, _, life) = await seed(tester, prepare: (db, state, _, life) async {
      await state.setNotebookPassword(life.id, 'pw-123');
      await state.lockApp();
    });

    await openMoveDialog(tester, 'buffer');
    final dialog = find.byType(Dialog);
    await tester.tap(
        find.descendant(of: dialog, matching: find.text('生活')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '移动'));
    await tester.pumpAndSettle();

    expect(find.text('解锁笔记本'), findsOneWidget);
    final field = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(field, 'pw-123');
    await tester.pumpAndSettle();

    expect(find.text('已移动 1 篇到「生活」'), findsOneWidget);
    await tester.runAsync(() async {
      final moved = await db.listNotes(notebookId: life.id);
      expect(moved.length, 1);
      expect(moved.single.title, 'buffer');
      expect(ContentCipher.scopeOf(moved.single.content),
          'notebook:${life.id}');
    });
    await flushSnackBar(tester);
    await state.lockApp();
  });

  testWidgets('locked note row is disabled and cancel keeps notes in place',
      (WidgetTester tester) async {
    late String bufferId;
    final (db, state, work, _) = await seed(tester, prepare: (db, state, work, _) async {
      final buffer =
          (await db.listNotes(notebookId: work.id)).firstWhere((n) => n.title == 'buffer');
      bufferId = buffer.id;
      await state.setNotePassword(bufferId, 'pw-123');
      await state.lockApp();
    });

    await openMoveDialog(tester, '锅先生游记');
    final lockedRow = tester.widget<CheckboxListTile>(find.descendant(
        of: find.byType(Dialog),
        matching: find.widgetWithText(CheckboxListTile, 'buffer')));
    expect(lockedRow.onChanged, isNull);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('移动笔记'), findsNothing);
    await tester.runAsync(() async {
      expect((await db.getNote(bufferId)).notebookId, work.id);
    });
  });

  testWidgets('move shows blocking progress dialog until the move completes',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final store = GatedFakeStore();
    final (db, state, work, life) = await seed(tester, syncStore: store);
    await tester.tap(find.widgetWithText(ScopeTile, '工作'));
    await tester.pumpAndSettle();
    await openMoveDialog(tester, 'buffer');
    await tester.runAsync(() async {
      store.gate = Completer<void>();
      store.readStarted = Completer<void>();
      await tester.tap(find.descendant(
          of: find.byType(Dialog), matching: find.text('生活')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.widgetWithText(FilledButton, '移动'));
      for (var i = 0; i < 200 && !store.readStarted!.isCompleted; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(store.readStarted!.isCompleted, isTrue);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在移动…'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在移动…'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在移动…'), findsOneWidget);
    await tester.runAsync(() async {
      store.gate!.complete();
      var done = false;
      for (var i = 0; i < 300 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        done = !state.sync.syncing &&
            find.text('已移动 1 篇到「生活」').evaluate().isNotEmpty;
      }
      expect(done, isTrue);
      expect((await db.listNotes(notebookId: life.id)).single.title, 'buffer');
      expect((await db.listNotes(notebookId: work.id)).single.title, '锅先生游记');
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在移动…'), findsNothing);
    await flushSnackBar(tester);
  });

}