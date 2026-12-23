import 'dart:async';
import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/remote_store.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/theme.dart';

import 'sync/fake_remote_store.dart';

class _GatedStore extends FakeRemoteStore {
  Completer<void>? gate;
  final Completer<void> _entered = Completer<void>();
  bool get enteredSeen => _entered.isCompleted;

  @override
  Future<RemoteReadResult> read(String path, {String? ifNoneMatch}) async {
    final g = gate;
    if (g != null) {
      if (!_entered.isCompleted) {
        _entered.complete();
      }
      await g.future;
    }
    return super.read(path, ifNoneMatch: ifNoneMatch);
  }

  void release() {
    final g = gate;
    gate = null;
    if (g != null && !g.isCompleted) {
      g.complete();
    }
  }
}

class _MidSaveRemoteDb extends AppDb {
  _MidSaveRemoteDb(super.executor, {super.clock});

  String? injectContent;

  @override
  Future<({String title, String content})?> syncBaseContent(String id) async {
    final pending = injectContent;
    injectContent = null;
    if (pending != null) {
      final note = await getNote(id);
      await saveNote(id, note.title, pending);
    }
    return super.syncBaseContent(id);
  }
}

void main() {
  testWidgets('编辑中保存触发后台同步, 指示器出现与消失不打断焦点与编辑器',
      (WidgetTester tester) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_edit_focus');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final store = _GatedStore();
    final state = AppState(db, syncStoreOverride: store);
    late Note alpha;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      alpha = await db.createNote(work.id, title: '甲', content: '正文甲');
      now += 1000;
      await state.init();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    Future<void> settleReal() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
      }
    }

    Future<void> pumpUntil(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!done() && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    await settleReal();
    await state.openNote(alpha.id);
    await settleReal();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await pumpUntil(() => find.byIcon(Icons.check).evaluate().isNotEmpty);
    await tester.pump();

    final contentField =
        find.byWidgetPredicate((w) => w is TextField && w.expands == true);
    await tester.enterText(contentField, '正文甲改');
    await tester.pump();
    final fieldWidget = tester.widget<TextField>(contentField);
    final focusNode = fieldWidget.focusNode!;
    expect(focusNode.hasFocus, isTrue);
    final noteViewState = tester.state<NoteViewState>(find.byType(NoteView));
    final fieldElement = tester.element(contentField);

    tester.testTextInput.log.clear();
    store.gate = Completer<void>();
    var saved = false;
    unawaited(state
        .saveNote(alpha.id, '甲', '正文甲改')
        .then((_) => saved = true));
    await pumpUntil(() => saved);
    await pumpUntil(() => state.sync.syncing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
        tester.testTextInput.log
            .where((c) => c.method == 'TextInput.clearClient'),
        isEmpty,
        reason: '同步指示器出现不得断开输入法连接（断开后须重新点击才能继续输入）');
    expect(tester.state<NoteViewState>(find.byType(NoteView)),
        same(noteViewState));
    expect(tester.element(contentField), same(fieldElement));
    expect(focusNode.hasFocus, isTrue);

    await pumpUntil(() => store.enteredSeen);
    await tester.runAsync(() async {
      store.release();
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (state.sync.syncing && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();
    expect(state.sync.syncing, isFalse);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.state<NoteViewState>(find.byType(NoteView)),
        same(noteViewState));
    expect(tester.element(contentField), same(fieldElement));
    expect(focusNode.hasFocus, isTrue);
    expect(
        tester.testTextInput.log
            .where((c) => c.method == 'TextInput.clearClient'),
        isEmpty,
        reason: '同步指示器消失不得断开输入法连接');

    await tester.enterText(contentField, '正文甲改续');
    await tester.pump();
    expect(tester.widget<TextField>(contentField).controller!.text, '正文甲改续');

    state.dispose();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await db.close();
  });

  testWidgets('保存合并回填不重置光标, 编辑可继续', (WidgetTester tester) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_save_caret');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = _MidSaveRemoteDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db, syncStoreOverride: _GatedStore());
    late Note alpha;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      alpha = await db.createNote(work.id,
          title: '甲', content: '第一行\n第二行');
      now += 1000;
      await state.init();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    Future<void> settleReal() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
      }
    }

    await settleReal();
    await state.openNote(alpha.id);
    await settleReal();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (find.byIcon(Icons.check).evaluate().isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.pump();

    final contentField =
        find.byWidgetPredicate((w) => w is TextField && w.expands == true);
    await tester.enterText(contentField, '第一行本地改\n第二行');
    await tester.pump();
    final controller = tester.widget<TextField>(contentField).controller!;
    final focusNode = tester.widget<TextField>(contentField).focusNode!;
    expect(focusNode.hasFocus, isTrue);
    final caretBefore = controller.selection;
    expect(caretBefore.isValid, isTrue);

    db.injectContent = '第一行\n第二行远端改';
    await tester.pump(const Duration(milliseconds: 800));
    final saveDeadline = DateTime.now().add(const Duration(seconds: 10));
    while (!controller.text.contains('远端改') &&
        DateTime.now().isBefore(saveDeadline)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(controller.text, '第一行本地改\n第二行远端改');
    expect(focusNode.hasFocus, isTrue);
    expect(controller.selection.isValid, isTrue,
        reason: '保存回填不得把选区置为 -1（光标消失，须重新点击才能继续输入）');
    expect(controller.selection.baseOffset,
        caretBefore.baseOffset.clamp(0, controller.text.length));

    state.dispose();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await db.close();
  });
}