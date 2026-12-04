import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/clip/clip_server.dart';
import 'package:onenote/clip/screenshot_capture.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('主页未挂载时截图通知挂起, 挂载后取走一次清空', (tester) async {
    HttpOverrides.global = null;
    final dir = Directory.systemTemp.createTempSync('onenote_clip_notice');
    addTearDown(() => dir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db);
    late ClipServer server;
    late Notebook work;
    await tester.runAsync(() async {
      await state.init();
      server = ClipServer(state);
      await server.start(0);
      now += 1000;
      work = await db.createNotebook('工作');
      await state.refresh();
    });
    addTearDown(() async {
      await server.stop();
      state.dispose();
      await db.close();
    });
    ScreenshotCapture.captureOverride =
        () async => Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 9, 9]);
    addTearDown(() => ScreenshotCapture.captureOverride = null);

    expect(state.onClipSaved, isNull);
    now += 1000;
    await tester.runAsync(() async {
      final client = HttpClient()..findProxy = (uri) => 'DIRECT';
      final request = await client.openUrl(
          'POST', Uri.parse('http://127.0.0.1:${server.port}/screenshot'));
      request.headers.set('X-Clip-Token', state.clipToken);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({'notebookId': work.id, 'title': '示例页面'}));
      final response = await request.close();
      final text = await utf8.decoder.bind(response).join();
      client.close(force: true);
      expect(response.statusCode, 200, reason: text);
    });

    final pending = state.takePendingClipNotices();
    expect(pending, hasLength(1));
    expect(pending.single, contains('工作'));
    expect(pending.single, contains('示例页面'));
    expect(state.takePendingClipNotices(), isEmpty);
  });

  test('notifyClipSaved 挂载直走回调, dispose 清空挂起队列', () async {
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    final notices = <String>[];
    state.onClipSaved = notices.add;
    state.notifyClipSaved('a');
    expect(notices, ['a']);
    expect(state.takePendingClipNotices(), isEmpty);
    state.onClipSaved = null;
    state.notifyClipSaved('b');
    expect(state.takePendingClipNotices(), ['b']);
    state.notifyClipSaved('c');
    state.dispose();
    expect(state.takePendingClipNotices(), isEmpty);
    await db.close();
  });
}