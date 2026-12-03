import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/settings_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppState, AppDb, Note)> seed(WidgetTester tester,
      {String content = 'alpha',
      int Function()? clock,
      String format = AppDb.noteFormatMarkdown}) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_shortcut_test');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: clock ?? () => now);
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late Note note;
    await tester.runAsync(() async {
      now += 1000;
      final notebook = await db.createNotebook('work');
      now += 1000;
      note = await db.createNote(notebook.id,
          title: 't', content: content, format: format);
      await state.init();
    });
    return (state, db, note);
  }

  Widget app(AppState state) => MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      );

  void wide(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  void narrow(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key,
      {bool meta = false, bool control = false}) async {
    final mod = meta
        ? LogicalKeyboardKey.metaLeft
        : control
            ? LogicalKeyboardKey.controlLeft
            : null;
    if (mod != null) {
      await tester.sendKeyDownEvent(mod);
    }
    await tester.sendKeyEvent(key);
    if (mod != null) {
      await tester.sendKeyUpEvent(mod);
    }
    await tester.pumpAndSettle();
  }

  TextField searchField(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField));

  Finder contentField() =>
      find.byWidgetPredicate((w) => w is TextField && w.expands == true);

  Finder hintField(String hint) => find.byWidgetPredicate((w) =>
      w is TextField &&
      w.decoration is InputDecoration &&
      (w.decoration as InputDecoration).hintText == hint);

  TextEditingController contentController(WidgetTester tester) =>
      tester.widget<TextField>(contentField()).controller!;

  Finder replacePanel() => find.byKey(const ValueKey('replacePanel'));

  List<MethodCall> captureSystemExits() {
    final calls = <MethodCall>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') {
          calls.add(call);
        }
        return null;
      },
    );
    addTearDown(() => binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    return calls;
  }

  testWidgets('cmd+f focuses global search on wide layout', (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('点击/键盘/滚轮都续 App 空闲租期, 空闲到期回锁屏', (tester) async {
    wide(tester);
    var now = 1700000000000;
    final (state, _, note) = await seed(tester,
        content: List.generate(80, (i) => 'line $i alpha').join('\n'),
        clock: () => now);
    await tester.runAsync(() async {
      await state.setAppPassword('pw-app');
      await state.setLockLeaseMinutes(5);
      await state.openNote(note.id);
    });
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    Future<void> advance(int ms) async {
      now += ms;
      state.sweepLeases();
      await tester.pump();
    }

    await advance(4 * 60000);
    await tester.tap(find.byType(NoteView), warnIfMissed: false);
    await tester.pump();
    await advance(4 * 60000);
    expect(state.openNoteId, note.id);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await advance(4 * 60000);
    expect(state.openNoteId, note.id);

    final scrollTarget = tester.getCenter(find.byType(NoteView));
    await tester.sendEventToBinding(PointerScrollEvent(
        position: scrollTarget, scrollDelta: const Offset(0, 120)));
    await tester.pumpAndSettle();
    await advance(4 * 60000);
    expect(state.openNoteId, note.id);

    var locked = 0;
    state.lockHandler = () => locked++;
    await advance(2 * 60000);
    expect(locked, 1);
    expect(state.openNoteId, isNull);
  });

  testWidgets('esc exits search mode and clears the query', (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(find.byType(TextField).first, 'alpha');
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('搜索结果'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('搜索结果'), findsNothing);
    expect(searchField(tester).controller!.text, isEmpty);
    expect(searchField(tester).focusNode!.hasFocus, isFalse);

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('ctrl+f focuses global search on wide layout', (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, control: true);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('cmd+f schedules a frame so focus lands while idle',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);

    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('cmd+f works right after startup before any click',
      (tester) async {
    wide(tester);
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_startup_focus');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      now += 1000;
      final notebook = await db.createNotebook('work');
      now += 1000;
      final note =
          await db.createNote(notebook.id, title: 't', content: 'alpha');
      await db.setSetting(AppDb.lastViewScopeKey, 'all');
      await db.setSetting(AppDb.lastViewNoteKey, note.id);
    });
    await tester.pumpWidget(
        ListenableBuilder(listenable: state, builder: (_, _) => app(state)));
    await tester.pump();
    await tester.runAsync(() async {
      await state.init();
    });
    await tester.pumpAndSettle();
    expect(state.openNoteId, isNotNull);

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('cmd+f still works after leaving edit mode', (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithIcon(FilledButton, Icons.check));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('cmd+f while editing on narrow opens in-note find instead of global search',
      (tester) async {
    narrow(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(contentField(), 'pending edit');

    await press(tester, LogicalKeyboardKey.keyF, meta: true);

    expect(state.openNoteId, note.id);
    expect(replacePanel(), findsOneWidget);
    expect(find.text('替换为'), findsNothing);
    expect(tester.widget<TextField>(hintField('查找（区分大小写）')).focusNode!.hasFocus, isTrue);

    await press(tester, LogicalKeyboardKey.escape);
    expect(replacePanel(), findsNothing);
    await tester.tap(find.widgetWithIcon(FilledButton, Icons.check));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);

    expect(state.openNoteId, isNull);
    expect(find.byType(NoteView), findsNothing);
    expect(searchField(tester).focusNode!.hasFocus, isTrue);
    final fresh = await db.findNote(note.id);
    expect(fresh!.content, 'pending edit');
  });

  testWidgets('cmd+f in edit opens find-only panel and cmd+r adds replace row',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester, content: 'Foo foo\nfoo bar');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(replacePanel(), findsOneWidget);
    expect(find.text('替换为'), findsNothing);
    expect(tester.widget<TextField>(hintField('查找（区分大小写）')).focusNode!.hasFocus, isTrue);

    await tester.enterText(hintField('查找（区分大小写）'), 'foo');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(contentController(tester).selection,
        const TextSelection(baseOffset: 4, extentOffset: 7));

    await press(tester, LogicalKeyboardKey.keyR, meta: true);
    expect(replacePanel(), findsOneWidget);
    expect(find.text('替换为'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.escape);
    expect(replacePanel(), findsNothing);
    expect(tester.widget<TextField>(contentField()).focusNode!.hasFocus, isTrue);
  });

  testWidgets('system back on narrow closes drawer, then note, then exits',
      (tester) async {
    narrow(tester);
    final (state, _, _) = await seed(tester);
    final exits = captureSystemExits();
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();
    expect(state.openNoteId, isNotNull);

    await tester.dragFrom(const Offset(2, 300), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ScopeTile, 'work'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ScopeTile, 'work'), findsNothing);
    expect(state.openNoteId, isNotNull);
    expect(exits, isEmpty);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(state.openNoteId, isNull);
    expect(find.byType(NoteView), findsNothing);
    expect(find.widgetWithText(NoteCard, 't'), findsOneWidget);
    expect(exits, isEmpty);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, hasLength(1));
  });

  testWidgets('system back on narrow flushes pending edits then closes note',
      (tester) async {
    narrow(tester);
    final (state, db, note) = await seed(tester);
    captureSystemExits();
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(contentField(), 'pending edit');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(state.openNoteId, isNull);
    expect(find.byType(NoteView), findsNothing);
    final fresh = await db.findNote(note.id);
    expect(fresh!.content, 'pending edit');
  });

  testWidgets('system back on wide keeps default exit behavior',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    final exits = captureSystemExits();
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();
    expect(state.openNoteId, isNotNull);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, hasLength(1));
  });

  testWidgets('cmd+comma opens settings page', (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.comma, meta: true);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('cmd+r replace panel is edit-only and case-sensitive',
      (tester) async {
    wide(tester);
    final (state, db, note) =
        await seed(tester, content: 'Foo foo\nfoo bar');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyR, meta: true);
    expect(replacePanel(), findsNothing);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyR, meta: true);
    expect(replacePanel(), findsOneWidget);

    await tester.enterText(hintField('查找（区分大小写）'), 'foo');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(contentController(tester).selection,
        const TextSelection(baseOffset: 4, extentOffset: 7));

    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(contentController(tester).selection,
        const TextSelection(baseOffset: 8, extentOffset: 11));

    await tester.enterText(hintField('替换为'), 'baz');
    await tester.tap(find.text('替换'));
    await tester.pumpAndSettle();
    expect(contentController(tester).text, 'Foo foo\nbaz bar');
    expect(find.text('1/1'), findsOneWidget);

    await tester.tap(find.text('全部替换'));
    await tester.pumpAndSettle();
    expect(contentController(tester).text, 'Foo baz\nbaz bar');
    expect(find.text('已替换 1 处'), findsOneWidget);
    expect(find.text('0/0'), findsOneWidget);

    await tester.tap(find.widgetWithIcon(FilledButton, Icons.check));
    await tester.pumpAndSettle();
    expect(replacePanel(), findsNothing);
    final fresh = await db.findNote(note.id);
    expect(fresh!.content, 'Foo baz\nbaz bar');

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyR, meta: true);
    expect(replacePanel(), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    expect(replacePanel(), findsNothing);
    expect(tester.widget<TextField>(contentField()).focusNode!.hasFocus, isTrue);
  });

  testWidgets('esc exits search after opening a hit note', (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(find.byType(TextField).first, 'alpha');
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('搜索结果'), findsOneWidget);

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();
    expect(state.openNoteId, note.id);

    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('搜索结果'), findsNothing);
    expect(searchField(tester).controller!.text, isEmpty);
  });

  testWidgets('esc exits search with focus inside the note body',
      (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(find.byType(TextField).first, 'alpha');
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();
    expect(state.openNoteId, note.id);

    final paragraph = find.descendant(
        of: find.byType(MarkdownView),
        matching:
            find.byWidgetPredicate((w) => w is Text && w.textSpan != null));
    await tester.tap(paragraph.first, warnIfMissed: false);
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('搜索结果'), findsNothing);
    expect(searchField(tester).controller!.text, isEmpty);
  });

  testWidgets('esc closes note search bar when focus left the note subtree',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(
        of: find.byType(NoteView), matching: find.byIcon(Icons.search)));
    await tester.pumpAndSettle();
    await tester.enterText(hintField('搜索本篇笔记'), 'alpha');
    await tester.pump();
    expect(hintField('搜索本篇笔记'), findsOneWidget);

    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(hintField('搜索本篇笔记')).focusNode!.hasFocus,
        isFalse);

    await press(tester, LogicalKeyboardKey.escape);
    expect(hintField('搜索本篇笔记'), findsNothing);
  });

  testWidgets('esc unwinds global search then note search bar in two presses',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(find.byType(TextField).first, 'alpha');
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.tap(find.widgetWithText(NoteCard, 't'));
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(
        of: find.byType(NoteView), matching: find.byIcon(Icons.search)));
    await tester.pumpAndSettle();
    await tester.enterText(hintField('搜索本篇笔记'), 'beta');
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('搜索结果'), findsNothing);
    expect(hintField('搜索本篇笔记'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.escape);
    expect(hintField('搜索本篇笔记'), findsNothing);
  });

  testWidgets('esc closes richtext replace panel', (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester,
        content: 'alpha beta', format: AppDb.noteFormatRichtext);
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 't'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(hintField('标题'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.keyR, meta: true);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(hintField('查找（区分大小写）'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.escape);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(hintField('查找（区分大小写）'), findsNothing);
  });

  testWidgets('esc exits search while focus rests on the home node',
      (tester) async {
    wide(tester);
    final (state, _, _) = await seed(tester, content: 'alpha beta');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(find.byType(TextField).first, 'alpha');
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('搜索结果'), findsOneWidget);

    final homeFocus = tester
        .widgetList<Focus>(find.descendant(
            of: find.byType(HomePage),
            matching: find.byWidgetPredicate(
                (w) => w is Focus && w.autofocus && w.focusNode != null)))
        .first
        .focusNode!;
    homeFocus.requestFocus();
    await tester.pump();
    expect(homeFocus.hasFocus, isTrue);

    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('搜索结果'), findsNothing);
    expect(searchField(tester).controller!.text, isEmpty);
  });

  testWidgets('find panel paints match highlights and scrolls to far match',
      (tester) async {
    wide(tester);
    final filler = List.generate(80, (i) => 'line $i').join('\n');
    final (state, _, _) =
        await seed(tester, content: 'NEEDLE head\n$filler\nNEEDLE tail');
    await tester.pumpWidget(app(state));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    await tester.enterText(hintField('查找（区分大小写）'), 'NEEDLE');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);

    final t = buildInkTheme(Brightness.dark).extension<InkTokens>()!;
    List<(String, Color?)> hits() {
      final root = contentController(tester).buildTextSpan(
        context: tester.element(contentField()),
        style: const TextStyle(fontSize: 16),
        withComposing: false,
      );
      final out = <(String, Color?)>[];
      root.visitChildren((s) {
        if (s is TextSpan &&
            (s.style?.backgroundColor == t.searchMark ||
                s.style?.backgroundColor == t.searchActive)) {
          out.add((s.text ?? '', s.style?.backgroundColor));
        }
        return true;
      });
      return out;
    }

    expect(hits(), [('NEEDLE', t.searchActive), ('NEEDLE', t.searchMark)]);
    final scroll = tester.widget<TextField>(contentField()).scrollController!;
    expect(scroll.position.pixels, 0);

    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(scroll.position.pixels, greaterThan(0));
    expect(hits(), [('NEEDLE', t.searchMark), ('NEEDLE', t.searchActive)]);

    await press(tester, LogicalKeyboardKey.escape);
    expect(replacePanel(), findsNothing);
    expect(hits(), isEmpty);
  });
}
