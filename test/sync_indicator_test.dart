import 'dart:async';
import 'dart:io';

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

class _HangingStore extends FakeRemoteStore {
  Completer<void>? gate;
  final attempted = <String>[];

  @override
  Future<RemoteReadResult> read(String path, {String? ifNoneMatch}) async {
    attempted.add(path);
    final g = gate;
    gate = null;
    if (g != null) {
      await g.future;
    }
    return super.read(path, ifNoneMatch: ifNoneMatch);
  }
}

void main() {
  testWidgets('同步进行中顶部进度条与文字提示, 新建不阻塞保存排队, 完成后收敛',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_sync_indicator');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final startupGate = Completer<void>();
    final store = _HangingStore()..gate = startupGate;
    final state = AppState(db, syncStoreOverride: store);
    late Note alpha;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      alpha = await db.createNote(work.id, title: '甲', content: '正文甲');
      now += 1000;
      await state.init();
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
    expect(store.attempted, isNotEmpty);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('正在同步…'), findsWidgets);
    expect(find.text('同步中…'), findsOneWidget);

    await state.openNote(alpha.id);
    await settleReal();
    expect(
        find.descendant(
            of: find.byType(NoteView), matching: find.text('正在同步…')),
        findsOneWidget);

    Note? createdNote;
    unawaited(state.createNote().then((n) => createdNote = n));
    await settleReal();
    expect(createdNote, isNotNull);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    var saved = false;
    unawaited(state
        .saveNote(alpha.id, '甲', '正文甲改')
        .then((_) => saved = true));
    await settleReal();
    expect(saved, isFalse);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.runAsync(() async {
      startupGate.complete();
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!saved && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    expect(saved, isTrue);
    for (var i = 0;
        i < 40 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++) {
      await settleReal();
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('同步中…'), findsNothing);
    expect(find.text('正在同步…'), findsNothing);
    state.dispose();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await db.close();
  });
}