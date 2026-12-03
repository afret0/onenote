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
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppState, AppDb, Note)> seed(WidgetTester tester,
      {String content = 'alpha needle beta needle gamma needle'}) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_note_search_test');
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
    late Note note;
    await tester.runAsync(() async {
      now += 1000;
      final notebook = await db.createNotebook('work');
      now += 1000;
      note = await db.createNote(notebook.id, title: 't', content: content);
      await state.init();
    });
    return (state, db, note);
  }

  void wide(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Widget noteApp(AppState state, Note note) => MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: Scaffold(
          body: NoteView(
            state: state,
            noteId: note.id,
            showBack: false,
            onBack: () {},
          ),
        ),
      );

  Widget homeApp(AppState state) => MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      );

  Finder hintField(String hint) => find.byWidgetPredicate((w) =>
      w is TextField &&
      w.decoration is InputDecoration &&
      (w.decoration as InputDecoration).hintText == hint);

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key,
      {bool meta = false}) async {
    if (meta) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    }
    await tester.sendKeyEvent(key);
    if (meta) {
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('搜索按钮在编辑按钮左侧, 打开搜索栏只高亮本篇命中, Esc 关闭',
      (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    final searchPos = tester.getCenter(find.byIcon(Icons.search));
    final editPos = tester.getCenter(find.byIcon(Icons.edit_outlined));
    expect(searchPos.dx, lessThan(editPos.dx));
    expect((searchPos.dy - editPos.dy).abs(), lessThan(1));

    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(hintField('搜索本篇笔记'), findsOneWidget);

    await tester.enterText(hintField('搜索本篇笔记'), 'needle');
    await tester.pumpAndSettle();
    final view = tester.widget<MarkdownView>(find.byType(MarkdownView));
    expect(view.highlightQuery, 'needle');
    expect(view.highlightController!.matches.length, 3);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(hintField('搜索本篇笔记'), findsNothing);
    expect(
        tester
            .widget<MarkdownView>(find.byType(MarkdownView))
            .highlightQuery,
        isNull);
  });

  testWidgets('焦点在笔记内容时 Cmd+F 打开本篇搜索, Esc 后焦点回主页 Cmd+F 走全局',
      (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester);
    await tester.pumpWidget(homeApp(state));
    await tester.pumpAndSettle();
    expect(state.openNoteId, note.id);

    await tester.tap(find.descendant(
        of: find.byType(NoteView), matching: find.textContaining('alpha')));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(hintField('搜索本篇笔记'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(hintField('搜索本篇笔记'), findsNothing);

    await press(tester, LogicalKeyboardKey.keyF, meta: true);
    expect(hintField('搜索本篇笔记'), findsNothing);
    final globalField = tester.widget<TextField>(find.byType(TextField).first);
    expect(globalField.focusNode?.hasFocus, isTrue);
  });

  testWidgets('右键笔记本菜单首项搜索, 弹窗只搜该本, 点结果打开笔记', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.runAsync(() async {
      final other = await db.createNotebook('other');
      await db.createNote(other.id, title: 'elsewhere', content: 'needle');
      await state.refresh();
    });
    await tester.pumpWidget(homeApp(state));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, 'elsewhere'));
    await tester.pumpAndSettle();
    expect(state.openNoteId, isNot(note.id));

    await tester.tap(find.widgetWithText(ScopeTile, 'work'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    final searchItem = find.widgetWithText(PopupMenuItem<String>, '搜索');
    expect(searchItem, findsOneWidget);
    await tester.tap(searchItem);
    await tester.pumpAndSettle();
    expect(find.text('搜索「work」'), findsOneWidget);

    await tester.enterText(hintField('搜索笔记标题与正文'), 'needle');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    final inDialog = find.descendant(
        of: find.byType(Dialog), matching: find.text('t'));
    expect(inDialog, findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(Dialog), matching: find.text('elsewhere')),
        findsNothing);

    await tester.tap(inDialog);
    await tester.pumpAndSettle();
    expect(state.openNoteId, note.id);
    expect(find.text('搜索「work」'), findsNothing);
  });

  testWidgets('无密钥加密笔记显示解锁卡片, 输对密码后正文可见', (tester) async {
    wide(tester);
    final (state, db, note) =
        await seed(tester, content: 'secret body 内容');
    late AppState cold;
    await tester.runAsync(() async {
      await state.setNotebookPassword(note.notebookId, 'nb-pass');
      cold = AppState(db);
      addTearDown(cold.dispose);
      await cold.init();
    });
    await tester.pumpWidget(noteApp(cold, note));
    await tester.pumpAndSettle();
    expect(find.text('正文已加密，本次运行尚未输入密码'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    final buttonBottom = tester
        .getRect(find.ancestor(
            of: find.byIcon(Icons.edit_outlined),
            matching: find.byType(OutlinedButton)).first)
        .bottom;
    final cardTop = tester
        .getTopLeft(find.ancestor(
            of: find.text('正文已加密，本次运行尚未输入密码'),
            matching: find.byType(Container)).first)
        .dy;
    expect(cardTop - buttonBottom, greaterThanOrEqualTo(16));

    await tester.tap(find.text('输入密码解锁'));
    await tester.pumpAndSettle();
    expect(find.text('解锁正文'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'nb-pass');
    await tester.pumpAndSettle();
    expect(find.text('解锁正文'), findsNothing);
    expect(find.textContaining('secret'), findsOneWidget);
    expect(find.text('正文已加密，本次运行尚未输入密码'), findsNothing);

    await state.lockApp();
    await cold.lockApp();
    await tester.pumpAndSettle();
  });

  testWidgets('本篇搜索框与单本搜索弹窗强调色跟随笔记本主题色', (tester) async {
    wide(tester);
    final (state, _, note) = await seed(tester);
    await tester.runAsync(() async {
      await state.setNotebookColor(note.notebookId, 0xFFF59E0B);
    });
    await tester.pumpWidget(homeApp(state));
    await tester.pumpAndSettle();
    final t = Theme.of(tester.element(find.byType(NoteView)))
        .extension<InkTokens>()!;
    final tint = Color(state.notebookColor(note.notebookId));
    final ink = readableOn(tint, t.surface);
    expect(ink, isNot(t.accent));

    await tester.tap(find.descendant(
        of: find.byType(NoteView), matching: find.byIcon(Icons.search)));
    await tester.pumpAndSettle();
    final barField = hintField('搜索本篇笔记');
    final barBorder = (tester.widget<TextField>(barField).decoration
        as InputDecoration)
        .focusedBorder as OutlineInputBorder;
    expect(barBorder.borderSide.color, ink);
    final barTheme = tester.widget<TextSelectionTheme>(find
        .ancestor(of: barField, matching: find.byType(TextSelectionTheme))
        .first);
    expect(barTheme.data.cursorColor, ink);
    expect(barTheme.data.selectionColor,
        readableOn(tint, t.surface, ratio: 3).withValues(alpha: 0.4));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ScopeTile, 'work'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, '搜索'));
    await tester.pumpAndSettle();
    final dialogBorder = (tester
            .widget<TextField>(hintField('搜索笔记标题与正文'))
            .decoration as InputDecoration)
        .focusedBorder as OutlineInputBorder;
    expect(dialogBorder.borderSide.color, ink);
  });

  testWidgets('空正文加密笔记输对密码后解锁卡片消失', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester, content: '');
    late AppState cold;
    await tester.runAsync(() async {
      await state.setNotebookPassword(note.notebookId, 'nb-pass');
      cold = AppState(db);
      addTearDown(cold.dispose);
      await cold.init();
    });
    await tester.pumpWidget(noteApp(cold, note));
    await tester.pumpAndSettle();
    expect(find.text('正文已加密，本次运行尚未输入密码'), findsOneWidget);

    await tester.tap(find.text('输入密码解锁'));
    await tester.pumpAndSettle();
    expect(find.text('解锁正文'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'nb-pass');
    await tester.pumpAndSettle();
    expect(find.text('解锁正文'), findsNothing);
    expect(find.text('正文已加密，本次运行尚未输入密码'), findsNothing);

    await state.lockApp();
    await cold.lockApp();
    await tester.pumpAndSettle();
  });
}