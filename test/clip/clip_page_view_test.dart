import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/ui/asset_resize.dart';
import 'package:onenote/ui/clip_page_view.dart';
import 'package:onenote/ui/theme.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

class _FakeController extends PlatformWebViewController {
  _FakeController(super.params) : super.implementation();

  bool loaded = false;
  _FakeNavigationDelegate? delegate;

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    final callback = delegate?.onNavigationRequest;
    if (callback != null) {
      final decision = await callback(
        NavigationRequest(url: baseUrl ?? 'about:blank', isMainFrame: true),
      );
      if (decision != NavigationDecision.navigate) {
        return;
      }
    }
    loaded = true;
  }

  @override
  Future<void> setBackgroundColor(Color color) {
    throw UnimplementedError('opaque is not implemented on macOS');
  }

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {
    delegate = handler as _FakeNavigationDelegate;
  }
}

class _FakeNavigationDelegate extends PlatformNavigationDelegate {
  _FakeNavigationDelegate(super.params) : super.implementation();

  NavigationRequestCallback? onNavigationRequest;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback onNavigationRequest,
  ) async {
    this.onNavigationRequest = onNavigationRequest;
  }
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: Key('fake-webview'));
}

class _FakeWebViewPlatform extends WebViewPlatform {
  final controllers = <_FakeController>[];

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final controller = _FakeController(params);
    controllers.add(controller);
    return controller;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) =>
      _FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) =>
      _FakeWebViewWidget(params);
}

void main() {
  testWidgets('mac 内嵌剪藏页跳过背景色且放行初始加载, 其余导航拦截', (tester) async {
    final platform = _FakeWebViewPlatform();
    WebViewPlatform.instance = platform;

    late Directory root;
    late AttachmentStore store;
    late String id;
    await tester.runAsync(() async {
      root = Directory.systemTemp.createTempSync('clip_page_view_test');
      store = AttachmentStore.forTest(root);
      id = await store.save(
        Uint8List.fromList(utf8.encode('<html><body>clip</body></html>')),
        'page.html',
      );
    });
    addTearDown(() => root.deleteSync(recursive: true));

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: ClipPageEmbed(store: store, id: id, name: 'page.html'),
      ),
    ));
    for (var i = 0;
        i < 50 && find.byKey(const Key('fake-webview')).evaluate().isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }

    expect(find.textContaining('页面解析失败'), findsNothing);
    expect(find.byKey(const Key('fake-webview')), findsOneWidget);
    expect(platform.controllers.single.loaded, isTrue);

    final callback = platform.controllers.single.delegate!.onNavigationRequest!;
    expect(
      await callback(
          NavigationRequest(url: 'https://example.com/', isMainFrame: true)),
      NavigationDecision.prevent,
    );
    expect(
      await callback(NavigationRequest(url: 'about:blank', isMainFrame: true)),
      NavigationDecision.prevent,
    );
  });

  testWidgets('未记录剪藏默认文本列宽, 左缘外拖可加宽', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    WebViewPlatform.instance = _FakeWebViewPlatform();
    late Directory root;
    late AttachmentStore store;
    late String id;
    await tester.runAsync(() async {
      root = Directory.systemTemp.createTempSync('clip_resize_test');
      store = AttachmentStore.forTest(root);
      id = await store.save(
        Uint8List.fromList(utf8.encode('<html><body>clip</body></html>')),
        'page.html',
      );
    });
    addTearDown(() => root.deleteSync(recursive: true));

    final widths = <String, double>{};
    final embed = ClipPageEmbed(store: store, id: id, name: 'page.html');
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 1000,
            height: 700,
            child: Center(
              child: ResizableAssetBox(
                assetId: id,
                onResize: (w) => widths[id] = w,
                builder: (context, width) => width == null
                    ? embed
                    : SizedBox(width: width, child: embed),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();

    final handles = find.descendant(
      of: find.byType(ResizableAssetBox),
      matching: find.byType(MouseRegion),
    );
    expect(handles, findsNWidgets(2));
    expect(
      tester.getSize(find.byType(ClipPageEmbed)).width,
      noteTextColumnWidth,
    );

    final gesture =
        await tester.startGesture(tester.getCenter(handles.last));
    await gesture.moveBy(const Offset(-20, 0));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
    }
    expect(
      tester.getSize(find.byType(ClipPageEmbed)).width,
      noteTextColumnWidth + 100,
    );
    await gesture.up();
    await tester.pump();
    expect(widths[id], noteTextColumnWidth + 100);
    debugDefaultTargetPlatformOverride = null;
  });
}