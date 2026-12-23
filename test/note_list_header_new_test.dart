import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  Future<(AppDb, AppState, void Function())> seed(WidgetTester tester) async {
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_header_new_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      for (var i = 0; i < 30; i++) {
        now += 1000;
        await db.createNote(work.id, title: 'note$i', content: 'body $i');
      }
      await state.init();
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await tester.pumpAndSettle();
    return (db, state, () => now += 1000);
  }

  testWidgets('header add button creates a note without scrolling the list',
      (WidgetTester tester) async {
    final (_, state, bump) = await seed(tester);
    expect(state.notes.length, 30);
    expect(find.byTooltip('新建笔记'), findsNothing);

    final headerAdd = find.bySemanticsLabel('新建笔记');
    expect(headerAdd, findsOneWidget);
    bump();
    await tester.tap(headerAdd);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(state.notes.length, 31);
    expect(state.openNoteId, state.notes.first.id);
    expect(find.text('31'), findsOneWidget);
  });

  testWidgets('header add button hides in search and trash',
      (WidgetTester tester) async {
    await seed(tester);
    expect(find.bySemanticsLabel('新建笔记'), findsOneWidget);
    expect(find.byTooltip('新建笔记'), findsNothing);

    await tester.enterText(find.byType(TextField), 'note1');
    await tester.pumpAndSettle();
    expect(find.text('搜索结果'), findsOneWidget);
    expect(find.bySemanticsLabel('新建笔记'), findsNothing);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('新建笔记'), findsOneWidget);

    await tester.tap(find.widgetWithText(ScopeTile, '回收站'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('新建笔记'), findsNothing);
  });
}