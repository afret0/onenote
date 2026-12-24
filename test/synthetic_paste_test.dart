import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/synthetic_paste.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> deliverSynthetic(String method) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'onenote/synthetic_paste',
      StandardMethodCodec().encodeMethodCall(MethodCall(method)),
      (_) {},
    );
  }

  final clipboardWrites = <String>[];

  void mockClipboard(String text) {
    clipboardWrites.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          return {'text': text};
        }
        if (call.method == 'Clipboard.hasStrings') {
          return {'value': true};
        }
        if (call.method == 'Clipboard.setData') {
          clipboardWrites.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
  }

  testWidgets('synthetic paste inserts clipboard text into focused field',
      (tester) async {
    SyntheticPaste.install();
    mockClipboard('from raycast');
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TextField(controller: controller, autofocus: true),
      ),
    ));
    await tester.pumpAndSettle();

    await deliverSynthetic('paste');
    await tester.pumpAndSettle();

    expect(controller.text, 'from raycast');
  });

  testWidgets('synthetic select all selects focused field text',
      (tester) async {
    SyntheticPaste.install();
    final controller = TextEditingController(text: 'secret');
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TextField(controller: controller, autofocus: true),
      ),
    ));
    await tester.pumpAndSettle();

    await deliverSynthetic('selectAll');
    await tester.pumpAndSettle();

    expect(controller.selection.baseOffset, 0);
    expect(controller.selection.extentOffset, 'secret'.length);
  });

  testWidgets('ancestor PasteTextIntent override wins over standard paste',
      (tester) async {
    SyntheticPaste.install();
    mockClipboard('from raycast');
    var overridden = false;
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Actions(
          actions: {
            PasteTextIntent: CallbackAction<PasteTextIntent>(
              onInvoke: (_) {
                overridden = true;
                return null;
              },
            ),
          },
          child: TextField(controller: controller, autofocus: true),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await deliverSynthetic('paste');
    await tester.pumpAndSettle();

    expect(overridden, isTrue);
    expect(controller.text, isEmpty);
  });

  testWidgets('note editor pastes synthetic clipboard through paste handler',
      (tester) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_synthetic_paste');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => null,
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pasteboard'), null));
    SyntheticPaste.install();
    mockClipboard('raycast 剪贴板');

    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });

    late Note note;
    await tester.runAsync(() async {
      final notebook = await db.createNotebook('work');
      note = await db.createNote(notebook.id, title: 't', content: 'hello');
      await state.init();
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark, sans: miSansFamily),
      home: Scaffold(
        body: NoteView(
          state: state,
          noteId: note.id,
          showBack: false,
          onBack: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();

    await deliverSynthetic('paste');
    await tester.pumpAndSettle();

    final contentField = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((f) => f.expands);
    expect(contentField.controller!.text, 'raycast 剪贴板hello');
  });

  testWidgets('synthetic copy writes selected text without changing content',
      (tester) async {
    SyntheticPaste.install();
    mockClipboard('');
    final controller = TextEditingController(text: 'hello')
      ..selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TextField(controller: controller, autofocus: true),
      ),
    ));
    await tester.pumpAndSettle();

    await deliverSynthetic('copy');
    await tester.pumpAndSettle();

    expect(clipboardWrites, ['hello']);
    expect(controller.text, 'hello');
  });

  testWidgets('synthetic cut clears selection and writes clipboard',
      (tester) async {
    SyntheticPaste.install();
    mockClipboard('');
    final controller = TextEditingController(text: 'hello')
      ..selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TextField(controller: controller, autofocus: true),
      ),
    ));
    await tester.pumpAndSettle();

    await deliverSynthetic('cut');
    await tester.pumpAndSettle();

    expect(clipboardWrites, ['hello']);
    expect(controller.text, isEmpty);
  });

  testWidgets('synthetic undo and redo revert and restore last edit',
      (tester) async {
    SyntheticPaste.install();
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TextField(controller: controller, autofocus: true),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'a');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 600));

    await deliverSynthetic('undo');
    await tester.pumpAndSettle();
    expect(controller.text, 'a');

    await deliverSynthetic('redo');
    await tester.pumpAndSettle();
    expect(controller.text, 'ab');
  });

  testWidgets('drag-selected rendered note text copies via synthetic and physical Cmd+C',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_synthetic_copy');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => null,
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pasteboard'), null));
    SyntheticPaste.install();
    mockClipboard('');

    const content = 'hello world copied text';
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });

    late Note note;
    await tester.runAsync(() async {
      final notebook = await db.createNotebook('work');
      note = await db.createNote(notebook.id, title: 't', content: content);
      await state.init();
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark, sans: miSansFamily),
      home: Scaffold(
        body: NoteView(
          state: state,
          noteId: note.id,
          showBack: false,
          onBack: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final paragraph = find.byWidgetPredicate((w) =>
        w is Text &&
        (w.data ?? w.textSpan?.toPlainText() ?? '').contains(content));
    expect(paragraph, findsOneWidget);
    final start = tester.getTopLeft(paragraph) + const Offset(2, 16);
    final gesture =
        await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    await deliverSynthetic('copy');
    await tester.pumpAndSettle();
    expect(clipboardWrites, hasLength(1));
    final copied = clipboardWrites.single;
    expect(copied, isNotEmpty);
    expect(content.startsWith(copied), isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(clipboardWrites, [copied, copied]);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('copying across paragraphs keeps line breaks', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_multiline_copy');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => null,
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pasteboard'), null));
    SyntheticPaste.install();
    mockClipboard('');

    const content = '`registry-vpc.cn-hangzhou.aliyuncs.com`\n\n'
        '`qygqiguo`\n\n`WOSHi010`';
    const expected =
        'registry-vpc.cn-hangzhou.aliyuncs.com\nqygqiguo\nWOSHi010';
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });

    late Note note;
    await tester.runAsync(() async {
      final notebook = await db.createNotebook('work');
      note = await db.createNote(notebook.id, title: 't', content: content);
      await state.init();
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark, sans: miSansFamily),
      home: Scaffold(
        body: NoteView(
          state: state,
          noteId: note.id,
          showBack: false,
          onBack: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    Finder chip(String text) => find.descendant(
        of: find.byType(NoteView),
        matching: find.byWidgetPredicate((w) =>
            w is Text &&
            w.textSpan != null &&
            w.textSpan!.toPlainText() == text));
    expect(chip('registry-vpc.cn-hangzhou.aliyuncs.com'), findsOneWidget);
    expect(chip('WOSHi010'), findsOneWidget);

    final start = tester.getTopLeft(chip('registry-vpc.cn-hangzhou.aliyuncs.com')) +
        const Offset(2, 8);
    final end = tester.getBottomRight(chip('WOSHi010')) - const Offset(2, 8);
    final gesture = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    await deliverSynthetic('copy');
    await tester.pumpAndSettle();
    expect(clipboardWrites, [expected]);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(clipboardWrites, [expected, expected]);

    final rightClick = await tester.startGesture(
        tester.getCenter(chip('qygqiguo')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton);
    await rightClick.up();
    await tester.pumpAndSettle();
    final copyButton = find.text('Copy');
    expect(copyButton, findsOneWidget);
    await tester.tap(copyButton);
    await tester.pumpAndSettle();
    expect(clipboardWrites, [expected, expected, expected]);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('pressing Cmd alone keeps drag selection in linked paragraph',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_cmd_selection');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async => null,
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('pasteboard'), null));
    SyntheticPaste.install();
    mockClipboard('');

    const content = 'see [example](https://example.com) for details';
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });

    late Note note;
    await tester.runAsync(() async {
      final notebook = await db.createNotebook('work');
      note = await db.createNote(notebook.id, title: 't', content: content);
      await state.init();
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark, sans: miSansFamily),
      home: Scaffold(
        body: NoteView(
          state: state,
          noteId: note.id,
          showBack: false,
          onBack: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final paragraph = find.byWidgetPredicate((w) =>
        w is Text &&
        (w.data ?? w.textSpan?.toPlainText() ?? '').contains('see example'));
    expect(paragraph, findsOneWidget);
    final start = tester.getTopLeft(paragraph) + const Offset(2, 16);
    final gesture =
        await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    String? selectedText() {
      final registrar =
          SelectionContainer.maybeOf(tester.element(paragraph));
      final content = registrar is SelectionHandler
          ? (registrar as SelectionHandler).getSelectedContent()
          : null;
      return content?.plainText;
    }

    final before = selectedText();
    expect(before, isNotNull);
    expect(before, isNotEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    final after = selectedText();
    expect(after, before);

    await deliverSynthetic('copy');
    await tester.pumpAndSettle();
    expect(clipboardWrites, hasLength(1));
    expect('see example for details'.startsWith(clipboardWrites.single), isTrue);

    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  });
}
