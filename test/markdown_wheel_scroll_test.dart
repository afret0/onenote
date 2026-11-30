import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpBody(WidgetTester tester, ScrollController controller,
      {TargetPlatform platform = TargetPlatform.macOS}) async {
    debugDefaultTargetPlatformOverride = platform;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          controller: controller,
          child: MarkdownBody(
            data: '6214850285555725\n\n开户行:太原金刚里支行\n\n'
                '${List.generate(80, (i) => '正文第 $i 段，一些比较长的中文文字内容。').join('\n\n')}',
            selectable: true,
            fitContent: false,
            gutter: 24,
            styleSheet: MarkdownStyleSheet(
                p: const TextStyle(fontSize: 18, height: 1.8)),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('wheel over paragraph text scrolls the note down',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpBody(tester, controller);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final target =
        tester.getCenter(find.text('6214850285555725', findRichText: true));
    tester.binding.handlePointerEvent(pointer.hover(target));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.removePointer());
    expect(controller.offset, greaterThan(0));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('wheel up over visible paragraph scrolls the note up',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpBody(tester, controller);
    controller.jumpTo(300);
    await tester.pump();
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final target = tester.getCenter(
        find.text('正文第 15 段，一些比较长的中文文字内容。', findRichText: true));
    tester.binding.handlePointerEvent(pointer.hover(target));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, -120)));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.removePointer());
    expect(controller.offset, lessThan(300));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('selectable paragraphs disable inner scrolling', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpBody(tester, controller);
    final paragraphs =
        tester.widgetList<SelectableText>(find.byType(SelectableText));
    expect(paragraphs, isNotEmpty);
    for (final p in paragraphs) {
      expect(p.scrollPhysics, const NeverScrollableScrollPhysics());
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('wheel over a height-constrained paragraph still scrolls note',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          controller: controller,
          child: Column(
            children: [
              SizedBox(
                height: 40,
                child: SelectableText.rich(
                  const TextSpan(
                    text: '6214850285555725\n开户行:太原金刚里支行\n'
                        '地址:太原市杏花岭区金刚堰路7号',
                    style: TextStyle(fontSize: 18, height: 1.8),
                  ),
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                ),
              ),
              for (var i = 0; i < 60; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('正文第 $i 段，一些比较长的中文文字内容。',
                      style: const TextStyle(fontSize: 18, height: 1.8)),
                ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    final inner = tester
        .stateList(find.byType(Scrollable))
        .map((s) => (s as ScrollableState).position)
        .firstWhere(
            (p) => p.maxScrollExtent > 0 && p.viewportDimension < 100);
    expect(inner.maxScrollExtent, greaterThan(0));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final target = tester
        .getCenter(find.textContaining('开户行', findRichText: true));
    tester.binding.handlePointerEvent(pointer.hover(target));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.removePointer());
    expect(inner.pixels, 0);
    expect(controller.offset, greaterThan(0));
    debugDefaultTargetPlatformOverride = null;
  });
}
