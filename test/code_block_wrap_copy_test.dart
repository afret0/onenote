import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Widget wrap(String content, {double width = 448}) {
    return MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: MarkdownView(content: content, gutter: 24),
          ),
        ),
      ),
    );
  }

  Finder codeText = find.byWidgetPredicate(
      (w) => w is Text && w.textSpan != null,
      description: 'code block Text.rich');

  List<String> mockClipboard(WidgetTester tester) {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    return copied;
  }

  testWidgets('long code line soft-wraps instead of horizontal scrolling',
      (WidgetTester tester) async {
    final line = 'docker run -d --restart=always ' * 8;
    await tester.pumpWidget(wrap('```bash\n$line\n```'));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.byType(Scrollbar), findsNothing);
    final sz = tester.getSize(codeText.first);
    expect(sz.width, lessThanOrEqualTo(400));
    expect(sz.height, greaterThan(60));
  });

  testWidgets('copy button copies the whole code block without trailing newline',
      (WidgetTester tester) async {
    final copied = mockClipboard(tester);
    const code = 'echo hello \\\n  && echo world\nexit 0';
    await tester.pumpWidget(wrap('```bash\n$code\n```'));
    await tester.pumpAndSettle();
    final button = find.byIcon(Icons.copy_outlined);
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(copied, [code]);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('代码已复制'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('代码已复制'), findsNothing);
  });

  testWidgets('copy button stays clear of wrapped code text',
      (WidgetTester tester) async {
    final line = 'x' * 300;
    await tester.pumpWidget(wrap('```\n$line\n```'));
    await tester.pumpAndSettle();
    final textRight = tester.getTopRight(codeText.first).dx;
    final buttonLeft = tester.getTopLeft(find.byIcon(Icons.copy_outlined)).dx;
    expect(textRight, lessThanOrEqualTo(buttonLeft));
  });

  testWidgets('each code block copies its own content',
      (WidgetTester tester) async {
    final copied = mockClipboard(tester);
    await tester.pumpWidget(wrap('```\nfirst block\n```\n\n```\nsecond block\n```'));
    await tester.pumpAndSettle();
    final buttons = find.byIcon(Icons.copy_outlined);
    expect(buttons, findsNWidgets(2));
    await tester.tap(buttons.at(1));
    await tester.pump();
    expect(copied, ['second block']);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('search highlight still counts matches inside wrapped code',
      (WidgetTester tester) async {
    final line = 'docker ' * 40;
    await tester.pumpWidget(wrap('```bash\n$line\n```'));
    await tester.pumpAndSettle();
    final plain = tester
        .widgetList<Text>(codeText)
        .map((w) => w.textSpan!.toPlainText())
        .join();
    expect('docker'.allMatches(plain).length, 40);
  });
}