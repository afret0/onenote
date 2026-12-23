import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/main.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppDb> seed(WidgetTester tester, {String? themeMode}) async {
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
    final dir = Directory.systemTemp.createTempSync('onenote_menu_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) async => false,
    );
    final db = AppDb(NativeDatabase.memory());
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      await db.createNote(work.id, title: '首篇', content: '正文');
      if (themeMode != null) {
        await db.setSetting(AppDb.themeModeKey, themeMode);
      }
    });
    return db;
  }

  Future<void> pumpApp(WidgetTester tester, AppDb db) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(OneNoteApp(db: db));
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        final home = find.byType(HomePage);
        if (home.evaluate().isNotEmpty &&
            tester.widget<HomePage>(home).state.initialized) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> sendMenu(String command) async {
    final data =
        const StandardMethodCodec().encodeMethodCall(MethodCall(command));
    await binding.defaultBinaryMessenger
        .handlePlatformMessage('onenote/menu', data, (_) {});
  }

  testWidgets('toggleSidebar command hides and restores the wide sidebar',
      (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);
    expect(find.byType(ScopeTile), findsWidgets);

    await sendMenu('toggleSidebar');
    await tester.pumpAndSettle();
    expect(find.byType(ScopeTile), findsNothing);
    await tester.runAsync(() async {
      expect(await db.getSetting(AppDb.sidebarHiddenKey), '1');
    });

    await sendMenu('toggleSidebar');
    await tester.pumpAndSettle();
    expect(find.byType(ScopeTile), findsWidgets);
    await tester.runAsync(() async {
      expect(await db.getSetting(AppDb.sidebarHiddenKey), '0');
    });
  });

  testWidgets('sidebar toggle button matches the menu command',
      (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);

    await tester.tap(find.byIcon(Icons.view_sidebar_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(ScopeTile), findsNothing);
    expect(find.byIcon(Icons.view_sidebar), findsOneWidget);

    await tester.tap(find.byIcon(Icons.view_sidebar));
    await tester.pumpAndSettle();
    expect(find.byType(ScopeTile), findsWidgets);
  });

  testWidgets('find command focuses the global search field',
      (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);
    expect(tester.testTextInput.isVisible, isFalse);

    await sendMenu('find');
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('newNote command creates a note', (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);

    await sendMenu('newNote');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(() async {
      expect((await db.listNotes()).length, 2);
    });
  });

  testWidgets('settings command opens the settings page',
      (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);

    await sendMenu('settings');
    await tester.pumpAndSettle();
    expect(find.text('外观模式'), findsOneWidget);
  });

  testWidgets('persisted light theme mode applies at startup',
      (WidgetTester tester) async {
    final db = await seed(tester, themeMode: 'light');
    await pumpApp(tester, db);
    final context = tester.element(find.byType(HomePage));
    expect(Theme.of(context).brightness, Brightness.light);
  });

  testWidgets('default theme mode stays dark', (WidgetTester tester) async {
    final db = await seed(tester);
    await pumpApp(tester, db);
    final context = tester.element(find.byType(HomePage));
    expect(Theme.of(context).brightness, Brightness.dark);
  });
}