import 'dart:async';
import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppState, AppDb, Note)> seed(WidgetTester tester,
      {String content = 'hello world'}) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_title_edit_test');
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

  final titleField = find.byWidgetPredicate((w) =>
      w is TextField &&
      w.decoration is InputDecoration &&
      (w.decoration as InputDecoration).hintText == '标题');

  Future<void> openTitleEditor(WidgetTester tester) async {
    await tester.tap(find.text('t'));
    await tester.pumpAndSettle();
    expect(titleField, findsOneWidget);
  }

  testWidgets('点击标题直接编辑, 回车保存且正文保持渲染', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    final cursorRegion = tester.widget<MouseRegion>(find.ancestor(
        of: find.text('t'), matching: find.byType(MouseRegion)).first);
    expect(cursorRegion.cursor, SystemMouseCursors.click);

    await openTitleEditor(tester);
    expect(find.byType(MarkdownView), findsOneWidget);
    expect(find.byIcon(Icons.check), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);

    await tester.enterText(titleField, '新标题');
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(titleField, findsNothing);
    expect(find.text('新标题'), findsOneWidget);
    expect(find.byType(MarkdownView), findsOneWidget);
    final fresh = await db.getNote(note.id);
    expect(fresh.title, '新标题');
    expect(fresh.content, 'hello world');
  });

  testWidgets('失焦提交保存标题', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    await openTitleEditor(tester);
    await tester.enterText(titleField, '改名');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    expect(titleField, findsNothing);
    expect(find.text('改名'), findsOneWidget);
    expect((await db.getNote(note.id)).title, '改名');
  });

  testWidgets('Esc 还原标题不写库不记版本', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();
    final versionsBefore = (await db.allVersions()).length;

    await openTitleEditor(tester);
    await tester.enterText(titleField, 'discard me');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(titleField, findsNothing);
    expect(find.text('t'), findsOneWidget);
    expect(find.text('discard me'), findsNothing);
    final fresh = await db.getNote(note.id);
    expect(fresh.title, 't');
    expect((await db.allVersions()).length, versionsBefore);
  });

  testWidgets('打字中自动保存不退出标题编辑', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    await openTitleEditor(tester);
    await tester.enterText(titleField, '自动落盘');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    expect(titleField, findsOneWidget);
    expect((await db.getNote(note.id)).title, '自动落盘');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(titleField, findsNothing);
  });

  testWidgets('铅笔进整篇编辑前先落盘行内标题', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    await openTitleEditor(tester);
    await tester.enterText(titleField, '先保存我');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.check), findsOneWidget);
    expect((await db.getNote(note.id)).title, '先保存我');
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();
    expect(find.text('先保存我'), findsOneWidget);
  });

  testWidgets('加密无密钥时改标题保留密文', (tester) async {
    wide(tester);
    final (state, db, note) =
        await seed(tester, content: 'secret body 内容');
    late AppState cold;
    late String sealed;
    await tester.runAsync(() async {
      await state.setNotebookPassword(note.notebookId, 'nb-pass');
      sealed = (await db.getNote(note.id)).content;
      cold = AppState(db);
      addTearDown(cold.dispose);
      await cold.init();
    });
    await tester.pumpWidget(noteApp(cold, note));
    await tester.pumpAndSettle();
    expect(find.text('输入密码解锁'), findsOneWidget);

    await openTitleEditor(tester);
    await tester.enterText(titleField, '密文标题');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final fresh = await db.getNote(note.id);
    expect(fresh.title, '密文标题');
    expect(fresh.content, sealed);
    expect(find.text('输入密码解锁'), findsOneWidget);

    await state.lockApp();
    await cold.lockApp();
    await tester.pumpAndSettle();
  });

  testWidgets('同步刷新落在打字中不冲掉半截标题', (tester) async {
    wide(tester);
    final (state, db, note) = await seed(tester);
    await tester.runAsync(() => state.openNote(note.id));
    await tester.pumpWidget(noteApp(state, note));
    await tester.pumpAndSettle();

    final gate = Completer<Note?>();
    state.debugNoteRead = (id) => gate.future;
    await tester.runAsync(() => state.refresh());
    await tester.pump();
    state.debugNoteRead = null;

    await openTitleEditor(tester);
    await tester.enterText(titleField, 'docker 安装半截');
    await tester.pump();

    gate.complete(
        (await db.findNote(note.id))!.copyWith(title: '远端合并标题', updateAt: note.updateAt + 5000));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(titleField);
    expect(field.controller!.text, 'docker 安装半截');
    expect(find.text('docker 安装半截'), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((await db.getNote(note.id)).title, 'docker 安装半截');
  });
}