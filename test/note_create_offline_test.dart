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
import 'package:onenote/ui/theme.dart';

class _HangingStore implements RemoteStore {
  final readStarted = Completer<void>();
  final release = Completer<void>();

  @override
  String get describe => 'hanging remote';

  @override
  Future<void> ensureReady() async {}

  @override
  Future<RemoteReadResult> read(String path, {String? ifNoneMatch}) {
    if (!readStarted.isCompleted) {
      readStarted.complete();
    }
    return release.future.then((_) => const RemoteReadResult.missing());
  }

  @override
  Future<String?> write(String path, Uint8List bytes) async => null;

  @override
  Future<void> remove(String path) async {}

  @override
  Future<List<String>> listDevices() => release.future.then((_) => <String>[]);

  @override
  Future<List<String>> listBlobs() => release.future.then((_) => <String>[]);

  @override
  Future<List<String>> listKeys(String prefix) =>
      release.future.then((_) => <String>[]);
}

void main() {
  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<(AppState, _HangingStore)> seed(WidgetTester tester) async {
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
    final dir =
        Directory.systemTemp.createTempSync('onenote_create_offline_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    final db = AppDb(NativeDatabase.memory());
    final store = _HangingStore();
    final state = AppState(db, syncStoreOverride: store);
    addTearDown(() async {
      if (!store.release.isCompleted) {
        store.release.complete();
      }
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      for (var i = 0; i < 3; i++) {
        await db.createNote(work.id, title: 'note$i', content: 'body $i');
      }
      await state.init();
      for (var i = 0; i < 50 && !store.readStarted.isCompleted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await pumpFrames(tester);
    return (state, store);
  }

  testWidgets('new note is created locally while sync is hanging',
      (WidgetTester tester) async {
    final (state, store) = await seed(tester);
    expect(store.readStarted.isCompleted, true);
    expect(state.sync.syncing, true);
    expect(state.notes.length, 3);

    await tester.tap(find.bySemanticsLabel('新建笔记'));
    await pumpFrames(tester);

    expect(state.notes.length, 4);
    expect(state.openNoteId, state.notes.first.id);
    expect(state.sync.syncing, true);
  });

  testWidgets('rapid double tap creates a single note',
      (WidgetTester tester) async {
    final (state, _) = await seed(tester);
    final add = find.bySemanticsLabel('新建笔记');
    await tester.tap(add);
    await tester.tap(add);
    await pumpFrames(tester);
    expect(state.notes.length, 4);
  });

  testWidgets('新建笔记立即进入编辑模式且焦点落在标题, 不等挂死的同步',
      (WidgetTester tester) async {
    final (state, store) = await seed(tester);
    expect(state.sync.syncing, true);

    await tester.tap(find.bySemanticsLabel('新建笔记'));
    await pumpFrames(tester);

    expect(state.notes.length, 4);
    expect(state.sync.syncing, true, reason: '同步仍挂死, 自动编辑不得等待它');
    expect(find.byIcon(Icons.check), findsOneWidget, reason: '新建后应激活编辑模式');
    final titleField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '标题');
    expect(titleField, findsOneWidget);
    final titleFocus = tester.widget<TextField>(titleField).focusNode!;
    expect(titleFocus.hasFocus, isTrue, reason: '焦点应自动落在标题输入框');
    final contentField =
        find.byWidgetPredicate((w) => w is TextField && w.expands == true);
    expect(contentField, findsOneWidget);
    expect(tester.widget<TextField>(contentField).focusNode!.hasFocus, isFalse,
        reason: '焦点在标题而非正文');
    expect(store.readStarted.isCompleted, true);
  });
}