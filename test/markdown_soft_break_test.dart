import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

Future<void> _pump(WidgetTester tester, String content) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildInkTheme(Brightness.dark),
    home: Scaffold(
      body: MarkdownView(content: content),
    ),
  ));
  await tester.pumpAndSettle();
}

List<String> _paragraphTexts(WidgetTester tester) {
  return tester
      .widgetList<Text>(find.descendant(
          of: find.byType(MarkdownView),
          matching:
              find.byWidgetPredicate((w) => w is Text && w.textSpan != null)))
      .map((w) => w.textSpan!.toPlainText())
      .toList();
}

void main() {
  testWidgets('single newline renders as separate paragraphs',
      (WidgetTester tester) async {
    await _pump(tester, '第一行\n第二行');
    final texts = _paragraphTexts(tester);
    expect(texts, ['第一行', '第二行']);
    final first = tester.getRect(find.text('第一行'));
    final second = tester.getRect(find.text('第二行'));
    expect(second.top - first.bottom, greaterThan(8));
  });

  testWidgets('blank line still separates paragraphs',
      (WidgetTester tester) async {
    await _pump(tester, '甲\n\n乙');
    expect(_paragraphTexts(tester), ['甲', '乙']);
  });

  testWidgets('blank line adds one extra line of gap, not stacked',
      (WidgetTester tester) async {
    await _pump(tester, '甲\n乙');
    double gap() {
      final first = tester.getRect(find.text('甲'));
      final second = tester.getRect(find.text('乙'));
      return second.top - first.bottom;
    }

    final singleGap = gap();
    await _pump(tester, '甲\n\n乙');
    final blankGap = gap();
    expect(blankGap - singleGap, greaterThan(20));
    await _pump(tester, '甲\n\n\n\n乙');
    expect(gap(), blankGap);
  });

  testWidgets('code fence keeps lines inside one block',
      (WidgetTester tester) async {
    await _pump(tester, '```\nx\ny\n```');
    final texts = _paragraphTexts(tester);
    expect(texts.where((t) => t.contains('x\ny')).length, 1);
  });

  testWidgets('list items and task checkboxes unaffected',
      (WidgetTester tester) async {
    await _pump(tester, '- [ ] 待办一\n- [x] 待办二');
    expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    expect(_paragraphTexts(tester), ['待办一', '待办二']);
  });

  testWidgets('setext heading keeps its underline parse',
      (WidgetTester tester) async {
    await _pump(tester, '标题\n===\n\n正文');
    final texts = _paragraphTexts(tester);
    expect(texts, ['标题', '正文']);
    final heading = tester.widget<Text>(find.text('标题'));
    expect(heading.textSpan!.style!.fontSize,
        greaterThan(tester.widget<Text>(find.text('正文')).textSpan!.style!.fontSize!));
  });

  testWidgets('blockquote lines split into paragraphs inside the quote',
      (WidgetTester tester) async {
    await _pump(tester, '> 引一\n> 引二');
    expect(_paragraphTexts(tester), ['引一', '引二']);
  });

  testWidgets('emphasis spanning a soft break stays one paragraph',
      (WidgetTester tester) async {
    await _pump(tester, '*em1\nem2*');
    expect(_paragraphTexts(tester), ['em1 em2']);
  });

  testWidgets('table rows are not split into paragraphs',
      (WidgetTester tester) async {
    await _pump(tester, '| a | b |\n| - | - |\n| 1 | 2 |');
    final texts = _paragraphTexts(tester);
    expect(texts, ['a', 'b', '1', '2']);
  });
}
