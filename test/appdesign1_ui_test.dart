import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/remote_store.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

import 'sync/fake_remote_store.dart';

void main() {
  Future<(AppDb, AppState, Note)> seed(WidgetTester tester,
      {RemoteStore? store, double width = 1400}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_design_ui_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db, syncStoreOverride: store);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late Note note;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      await db.createNotebook('生活');
      note = await db.createNote(work.id, title: '甲', content: '独有词甲');
      now += AppDb.versionCoalesceWindowMs;
      await db.saveNote(note.id, '甲', '独有词甲 v2');
      await state.init();
    });
    return (db, state, note);
  }

  Future<void> pumpHome(WidgetTester tester, AppState state) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> settleReal(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  testWidgets('search hint follows scope, clear button resets query',
      (WidgetTester tester) async {
    final (db, state, _) = await seed(tester);
    await pumpHome(tester, state);

    expect(find.text('搜索全部笔记'), findsOneWidget);
    expect(find.byIcon(Icons.search), findsWidgets);
    expect(find.byIcon(Icons.close), findsNothing);

    final work = state.notebooks.first;
    await tester.runAsync(() async {
      await state.setSearchScope({work.id});
    });
    await tester.pumpAndSettle();
    expect(find.text('搜索 1 本笔记本'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '完全无命中词');
    await settleReal(tester);
    expect(find.text('没有匹配的笔记'), findsOneWidget);
    expect(find.text('试试更换关键词，或在设置中扩大搜索范围'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await settleReal(tester);
    expect(find.widgetWithText(NoteCard, '甲'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.text('搜索 1 本笔记本'), findsOneWidget);
  });

  testWidgets('sync failure surfaces error caption and warning icon',
      (WidgetTester tester) async {
    final store = FakeRemoteStore()..failAll = true;
    final (_, state, _) = await seed(tester, store: store);
    await tester.runAsync(() async {
      await state.syncNow('test');
    });
    await pumpHome(tester, state);

    expect(find.text('同步失败，点击同步重试'), findsOneWidget);
    expect(find.byIcon(Icons.sync_problem), findsOneWidget);
    expect(find.byIcon(Icons.sync), findsNothing);
  });

  testWidgets('history opens as dialog on wide desktop and sheet on narrow',
      (WidgetTester tester) async {
    final (_, state, note) = await seed(tester);
    await pumpHome(tester, state);

    await tester.tap(find.widgetWithText(NoteCard, '甲'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('版本历史'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('版本历史'), findsOneWidget);

    await tester.tap(find.descendant(
        of: find.byType(Dialog), matching: find.byIcon(Icons.close)));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(state.openNoteId, note.id);
  });

  testWidgets('history stays a bottom sheet on narrow screens',
      (WidgetTester tester) async {
    final (_, state, _) = await seed(tester, width: 800);
    await pumpHome(tester, state);

    await tester.tap(find.widgetWithText(NoteCard, '甲'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('版本历史'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('inkScrollTo jumps instantly under reduced motion',
      (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: ListView(
          controller: controller,
          children: [
            for (var i = 0; i < 50; i++) SizedBox(height: 100),
          ],
        ),
      ),
    ));
    controller.jumpTo(400);
    await tester.pump();
    final context = tester.element(find.byType(ListView));
    inkScrollTo(context, controller.position, 0);
    expect(controller.offset, 0);
  });

  testWidgets('inkScrollTo animates when motion is allowed',
      (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ListView(
        controller: controller,
        children: [
          for (var i = 0; i < 50; i++) SizedBox(height: 100),
        ],
      ),
    ));
    controller.jumpTo(400);
    await tester.pump();
    final context = tester.element(find.byType(ListView));
    inkScrollTo(context, controller.position, 0);
    expect(controller.offset, 400);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });
}