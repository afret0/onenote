import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/asset_resize.dart';
import 'package:onenote/ui/attachment_viewer.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  const sha =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  const content = '[doc.pdf](onenote-asset://$sha)';

  testWidgets('触屏点按 PDF 链接打开翻页浏览器, 拖选与长按不打开',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: MarkdownView(
          content: content,
          onAttachmentPdfTap: (id, ordinal) => calls.add(id),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final link = find.text('doc.pdf');
    expect(link, findsOneWidget);

    final hold = await tester.startGesture(tester.getCenter(link));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)));
    await hold.up();
    await tester.pump();
    expect(calls, isEmpty);

    final gesture = await tester.startGesture(tester.getCenter(link));
    await gesture.moveBy(const Offset(80, 0));
    await gesture.up();
    await tester.pump();
    expect(calls, isEmpty);

    await tester.tap(link);
    await tester.pump();
    expect(calls, [sha]);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('桌面点按 PDF 链接不打开(仍需修饰键)', (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: MarkdownView(
          content: content,
          onAttachmentPdfTap: (id, ordinal) => calls.add(id),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('doc.pdf'), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(calls, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('翻页浏览器顶栏带收起/展开钮', (WidgetTester tester) async {
    final toggles = <bool>[];
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showPdfViewer(
                context,
                bytes: Uint8List.fromList([1, 2, 3]),
                name: 'doc.pdf',
                onAction: (_) async => null,
                onOpenExternal: () {},
                collapsed: true,
                onCollapse: (next) async => toggles.add(next),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    final expand = find.byIcon(Icons.unfold_more);
    expect(expand, findsOneWidget);
    await tester.tap(expand);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(toggles, [false]);
    expect(find.byIcon(Icons.unfold_less), findsOneWidget);
    await tester.tap(find.byIcon(Icons.unfold_less));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(toggles, [false, true]);
  });

  testWidgets('窄屏隐藏拖宽热区, 宽屏保留', (WidgetTester tester) async {
    final handle = find.byWidgetPredicate(
        (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn);
    Widget box() => MaterialApp(
          theme: buildInkTheme(Brightness.dark),
          home: Scaffold(
            body: ResizableAssetBox(
              assetId: sha,
              onResize: (_) {},
              builder: (_, width) =>
                  SizedBox(width: width ?? 300, height: 40),
            ),
          ),
        );
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(box());
    await tester.pumpAndSettle();
    expect(handle, findsNothing);
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpWidget(box());
    await tester.pumpAndSettle();
    expect(handle, findsNWidgets(2));
  });
}