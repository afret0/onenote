import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/app_version.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/settings_page.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<AppState> seed(WidgetTester tester) async {
    final dir = Directory.systemTemp.createTempSync('onenote_settings_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await db.createNotebook('工作');
      await state.init();
    });
    return state;
  }

  Future<void> pumpSettings(WidgetTester tester, AppState state) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: SettingsPage(state: state),
    ));
    await tester.pumpAndSettle();
  }

  double dx(WidgetTester tester, String title) =>
      tester.getTopLeft(find.text(title)).dx;
  double dy(WidgetTester tester, String title) =>
      tester.getTopLeft(find.text(title)).dy;

  testWidgets('narrow settings stays single column with search scope last',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await pumpSettings(tester, state);

    const titles = ['外观', '启动', '笔记', '数据保留', '同步', '密码与隐私', '剪藏', '搜索范围', '博客', '关于'];
    for (final title in titles) {
      expect(dx(tester, title), dx(tester, '外观'));
    }
    for (var i = 1; i < titles.length; i++) {
      expect(dy(tester, titles[i]), greaterThan(dy(tester, titles[i - 1])));
    }
  });

  testWidgets('settings uses two columns from 900 width',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await pumpSettings(tester, state);

    expect(dx(tester, '启动'), dx(tester, '外观'));
    expect(dx(tester, '笔记'), dx(tester, '外观'));
    expect(dx(tester, '数据保留'), dx(tester, '外观'));
    expect(dx(tester, '同步'), dx(tester, '外观'));
    expect(dx(tester, '密码与隐私'), greaterThan(dx(tester, '外观')));
    expect(dx(tester, '剪藏'), dx(tester, '密码与隐私'));
    expect(dx(tester, '搜索范围'), dx(tester, '剪藏'));
    expect(dx(tester, '博客'), dx(tester, '剪藏'));
    expect(dx(tester, '关于'), dx(tester, '剪藏'));
    expect(dy(tester, '搜索范围'), greaterThan(dy(tester, '剪藏')));
    expect(dy(tester, '博客'), greaterThan(dy(tester, '搜索范围')));
    expect(dy(tester, '关于'), greaterThan(dy(tester, '博客')));
    expect(find.text('即将上线'), findsNothing);
  });

  testWidgets('appearance mode row switches and persists theme mode',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await pumpSettings(tester, state);

    expect(find.text('外观模式'), findsOneWidget);
    expect(find.text('深色'), findsOneWidget);

    await tester.tap(find.text('外观模式'));
    await tester.pumpAndSettle();
    expect(find.text('跟随系统'), findsOneWidget);

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(state.themeMode, AppState.themeModeLight);
    expect(find.text('浅色'), findsOneWidget);
  });

  testWidgets('settings back button uses click cursor without tooltip',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await pumpSettings(tester, state);

    expect(find.byTooltip('Back'), findsNothing);
    final region = tester.widget<MouseRegion>(find
        .ancestor(
            of: find.byIcon(Icons.arrow_back_ios),
            matching: find.byType(MouseRegion))
        .first);
    expect(region.cursor, SystemMouseCursors.click);
  });

  testWidgets('settings uses three columns from 1400 width',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await pumpSettings(tester, state);

    expect(dx(tester, '启动'), dx(tester, '外观'));
    expect(dx(tester, '笔记'), dx(tester, '外观'));
    expect(dx(tester, '数据保留'), dx(tester, '外观'));
    expect(dx(tester, '同步'), greaterThan(dx(tester, '外观')));
    expect(dx(tester, '密码与隐私'), dx(tester, '同步'));
    expect(dx(tester, '剪藏'), dx(tester, '同步'));
    expect(dx(tester, '搜索范围'), greaterThan(dx(tester, '同步')));
    expect(dx(tester, '博客'), dx(tester, '搜索范围'));
    expect(dx(tester, '关于'), dx(tester, '搜索范围'));
    expect(dy(tester, '博客'), greaterThan(dy(tester, '搜索范围')));
    expect(dy(tester, '关于'), greaterThan(dy(tester, '博客')));
  });

  testWidgets('about section shows app version from bundled pubspec',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    rootBundle.evict(appVersionAssetKey);
    var version = '';
    await tester.runAsync(() async {
      version = await loadAppVersion();
    });
    await pumpSettings(tester, state);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(version, matches(RegExp(r'^v\d+\.\d+\.\d+$')));
    expect(find.text('关于'), findsOneWidget);
    expect(find.text(version), findsOneWidget);
  });

  testWidgets('background and blur lock toggles are independent switches',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final state = await seed(tester);
    await tester.runAsync(() => state.setAppPassword('p'));
    await pumpSettings(tester, state);

    final bgTile = find.ancestor(
        of: find.text('切后台即锁'), matching: find.byType(InkWell));
    final blurTile = find.ancestor(
        of: find.text('失焦即锁'), matching: find.byType(InkWell));
    expect(bgTile, findsOneWidget);
    expect(blurTile, findsOneWidget);

    await tester.tap(find.descendant(
        of: blurTile, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(state.appBlurLock, isFalse);
    expect(state.appBackgroundLock, isTrue);

    await tester.tap(find.descendant(
        of: bgTile, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(state.appBackgroundLock, isFalse);
    expect(state.appBlurLock, isFalse);
  });
}