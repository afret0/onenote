import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/lock/app_focus.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<AppState> seed(WidgetTester tester) async {
    final dir = Directory.systemTemp.createTempSync('onenote_clip_notice_ui');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    // openExecutor 的连接 future 在构造时调度，必须生于 runAsync 真实区，
    // fake 区构造会永不完成（drift_flutter DatabaseConnection.delayed）。
    late AppState state;
    await tester.runAsync(() async {
      final db = AppDb(AppDb.openExecutor(), clock: () => now);
      state = AppState(db);
      addTearDown(() async {
        state.dispose();
        await db.close();
      });
      await db.createNotebook('工作');
      await state.init();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    return state;
  }

  Widget wrap(AppState state) => MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      );

  testWidgets('后台截图通知挂起, 回前台才弹且停留 10 秒', (WidgetTester tester) async {
    final state = await seed(tester);
    AppFocus.debugForeground = false;
    addTearDown(() => AppFocus.debugForeground = null);
    state.notifyClipSaved('截图已存入「工作」：后台页面');
    await tester.pumpWidget(wrap(state));
    await tester.pump();
    expect(find.text('截图已存入「工作」：后台页面'), findsNothing);

    AppFocus.debugReturnToForeground();
    await tester.pump();
    await tester.pump();
    expect(find.text('截图已存入「工作」：后台页面'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).duration,
        const Duration(seconds: 10));

    // duration timer 在入场动画完成后的 build 里才创建，先走完入场再跳时长。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('截图已存入「工作」：后台页面'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('前台截图通知立即弹, 新通知替换旧通知', (WidgetTester tester) async {
    final state = await seed(tester);
    AppFocus.debugForeground = true;
    addTearDown(() => AppFocus.debugForeground = null);
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();

    state.notifyClipSaved('第一条');
    await tester.pump();
    await tester.pump();
    expect(find.text('第一条'), findsOneWidget);

    state.notifyClipSaved('第二条');
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第二条'), findsOneWidget);
    expect(find.text('第一条'), findsNothing);

    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}