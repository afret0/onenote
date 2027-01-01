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
    Offset? target;
    for (var i = 0; i < 80; i++) {
      final center = tester.getCenter(
          find.text('正文第 $i 段，一些比较长的中文文字内容。', findRichText: true));
      if (center.dy > 40 && center.dy < 560) {
        target = center;
        break;
      }
    }
    expect(target, isNotNull, reason: 'jumpTo(300) 后应有段落位于视口内');
    tester.binding.handlePointerEvent(pointer.hover(target!));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, -120)));
    await tester.pump();
    tester.binding.handlePointerEvent(pointer.removePointer());
    expect(controller.offset, lessThan(300));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('selectable paragraphs have no inner scrollable at all',
      (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpBody(tester, controller);
    expect(find.byType(SelectableText), findsNothing);
    expect(
        find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
        findsWidgets);
    expect(find.byType(Scrollable), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

}
