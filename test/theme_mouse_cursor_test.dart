import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  test('button themes resolve to hand cursor, disabled falls back to basic',
      () {
    for (final brightness in Brightness.values) {
      final t = buildInkTheme(brightness);
      final styles = <String, ButtonStyle?>{
        'iconButton': t.iconButtonTheme.style,
        'textButton': t.textButtonTheme.style,
        'filledButton': t.filledButtonTheme.style,
        'elevatedButton': t.elevatedButtonTheme.style,
        'outlinedButton': t.outlinedButtonTheme.style,
      };
      styles.forEach((name, style) {
        expect(style!.mouseCursor!.resolve(<WidgetState>{}),
            SystemMouseCursors.click,
            reason: '$name enabled');
        expect(style.mouseCursor!.resolve(<WidgetState>{WidgetState.disabled}),
            SystemMouseCursors.basic,
            reason: '$name disabled');
      });
      expect(t.popupMenuTheme.mouseCursor!.resolve(<WidgetState>{}),
          SystemMouseCursors.click);
      expect(t.checkboxTheme.mouseCursor!.resolve(<WidgetState>{}),
          SystemMouseCursors.click);
      expect(t.listTileTheme.mouseCursor!.resolve(<WidgetState>{}),
          SystemMouseCursors.click);
    }
  });

  testWidgets('search clear icon button inherits hand cursor from theme',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: IconButton(
          onPressed: () {},
          icon: const Icon(Icons.close, size: 18),
        ),
      ),
    ));
    final button = tester.widget<IconButton>(find.byType(IconButton));
    final effective = button.style ??
        Theme.of(tester.element(find.byType(IconButton))).iconButtonTheme.style;
    expect(effective!.mouseCursor!.resolve(<WidgetState>{}),
        SystemMouseCursors.click);
  });

  testWidgets('scope tiles and note cards hover with hand cursor',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: Column(
          children: [
            ScopeTile(
              label: 'work',
              selected: false,
              onTap: () {},
            ),
          ],
        ),
      ),
    ));
    final inkWell = tester.widget<InkWell>(find.descendant(
        of: find.byType(ScopeTile), matching: find.byType(InkWell)));
    expect(inkWell.mouseCursor, SystemMouseCursors.click);
  });
}