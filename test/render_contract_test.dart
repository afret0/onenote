import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

const _corpus = '# Title one\n'
    '\n'
    'alpha beta gamma\n'
    '\n'
    '- [ ] task one\n'
    '- [x] task two\n'
    '\n'
    '> quote line\n'
    '\n'
    '`code chip` tail\n'
    '\n'
    '[link text](https://example.com)\n'
    '\n'
    '| a | b |\n'
    '| - | - |\n'
    '| 1 | 2 |\n';

const _expectedLines = [
  'Title one',
  'alpha beta gamma',
  'task one',
  'task two',
  'quote line',
  'code chip tail',
  'link text',
  'a',
  'b',
  '1',
  '2',
];

final _paragraphs =
    find.byWidgetPredicate((w) => w is Text && w.textSpan != null);

MarkdownLinkSpan? _findLinkSpan(InlineSpan span) {
  if (span is MarkdownLinkSpan) {
    return span;
  }
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      final hit = _findLinkSpan(child);
      if (hit != null) {
        return hit;
      }
    }
  }
  return null;
}

void main() {
  Widget host({
    Color? tint,
    double gutter = 0,
    String? query,
    MarkdownHighlightController? controller,
    void Function(int)? onToggleTask,
    String content = _corpus,
  }) {
    return MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: MarkdownView(
          content: content,
          tint: tint,
          gutter: gutter,
          highlightQuery: query,
          highlightActiveIndex: query == null ? -1 : 0,
          highlightController: controller,
          onToggleTask: onToggleTask,
        ),
      ),
    );
  }

  for (final tint in <Color?>[null, const Color(0xFF9333EA)]) {
    for (final gutter in <double>[0, 24]) {
      for (final query in <String?>[null, 'task']) {
        final label =
            'tint=${tint != null} gutter=$gutter highlight=${query != null}';
        testWidgets('render contract holds: $label', (tester) async {
          final controller =
              query == null ? null : MarkdownHighlightController();
          await tester.pumpWidget(host(
              tint: tint,
              gutter: gutter,
              query: query,
              controller: controller));
          await tester.pumpAndSettle();

          final texts = tester
              .widgetList<Text>(_paragraphs)
              .map((w) => w.textSpan!.toPlainText())
              .toList();
          expect(texts, isNotEmpty);
          for (final line in _expectedLines) {
            expect(texts.where((s) => s == line).length, 1,
                reason: 'line "$line" must render exactly once ($label)');
          }

          MarkdownLinkSpan? link;
          for (final w in tester.widgetList<Text>(_paragraphs)) {
            link = _findLinkSpan(w.textSpan!);
            if (link != null) {
              break;
            }
          }
          expect(link, isNotNull, reason: label);
          expect(link!.href, 'https://example.com');
          expect(link.toPlainText(), 'link text');

          if (controller != null) {
            expect(controller.matches.length, 2, reason: label);
          }
          expect(find.byType(SelectableRegion), findsOneWidget,
              reason: label);
        });
      }
    }
  }

  testWidgets('tint change keeps paragraph element identity', (tester) async {
    final controller = MarkdownHighlightController();
    await tester.pumpWidget(host(
        tint: const Color(0xFF9333EA),
        gutter: 24,
        query: 'task',
        controller: controller));
    await tester.pumpAndSettle();
    final before = tester.elementList(_paragraphs).toList();
    expect(before, isNotEmpty);
    await tester.pumpWidget(host(
        tint: const Color(0xFF2E7D32),
        gutter: 24,
        query: 'task',
        controller: controller));
    await tester.pumpAndSettle();
    final after = tester.elementList(_paragraphs).toList();
    expect(after.length, before.length);
    for (var i = 0; i < before.length; i++) {
      expect(identical(before[i], after[i]), isTrue);
    }
  });

  testWidgets('drag selection spans multiple paragraphs', (tester) async {
    await tester.pumpWidget(host(
        content: 'first paragraph here\n\nsecond paragraph there'));
    await tester.pumpAndSettle();
    final paragraphs = tester.elementList(_paragraphs).toList();
    expect(paragraphs.length, 2);
    final first = tester.getTopLeft(_paragraphs.at(0));
    final second = tester.getCenter(_paragraphs.at(1));
    final gesture = await tester.startGesture(first + const Offset(2, 8),
        kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveTo(second);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final registrar = SelectionContainer.maybeOf(paragraphs.first);
    final content = registrar is SelectionHandler
        ? (registrar as SelectionHandler).getSelectedContent()
        : null;
    final selected = content?.plainText ?? '';
    expect(selected, contains('first'));
    expect(selected, contains('second'));
  });

  testWidgets('task toggle ordinal survives tint and gutter', (tester) async {
    final toggled = <int>[];
    await tester.pumpWidget(host(
        content: '- [ ] one\n- [ ] two',
        tint: const Color(0xFF9333EA),
        gutter: 24,
        onToggleTask: toggled.add));
    await tester.pumpAndSettle();
    final boxes = find.byIcon(Icons.check_box_outline_blank);
    expect(boxes, findsNWidgets(2));
    await tester.tap(boxes.at(1));
    await tester.pumpAndSettle();
    expect(toggled, [1]);
  });
}