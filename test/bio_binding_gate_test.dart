import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/lock/bio_binding.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/password_prompts.dart';
import 'package:onenote/ui/theme.dart';

import 'fake_local_auth.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppState, String)> seed(WidgetTester tester) async {
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_bio_gate_test');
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
    late String nbId;
    await tester.runAsync(() async {
      now += 1000;
      nbId = (await db.createNotebook('work')).id;
      await state.init();
    });
    return (state, nbId);
  }

  FakeLocalAuth useFakeAuth() {
    final fake = FakeLocalAuth();
    final original = LocalAuthPlatform.instance;
    LocalAuthPlatform.instance = fake;
    addTearDown(() => LocalAuthPlatform.instance = original);
    return fake;
  }

  Future<void> pumpHost(WidgetTester tester, AppState state,
      Future<bool> Function(BuildContext) open, void Function(bool) done) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () async => done(await open(context)),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> waitUntil(WidgetTester tester, bool Function() cond) async {
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!cond() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
  }

  Future<void> enterAndWait(
      WidgetTester tester, String password, bool Function() cond) async {
    final field = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(field, password);
    await waitUntil(tester, cond);
  }

  testWidgets('笔记本未绑定不出指纹, 输对一次绑定, 再解锁自动弹, 改密后需重输',
      (tester) async {
    final fake = useFakeAuth();
    final (state, nbId) = await seed(tester);
    await tester.runAsync(() async {
      await state.setNotebookPassword(nbId, 'nb-pass');
      await state.lockApp();
    });
    bool? opened;
    await pumpHost(tester, state,
        (context) => unlockNotebookDialog(context, state, nbId), (ok) {
      opened = ok;
    });

    await tester.tap(find.text('打开'));
    await waitUntil(tester, () => find.text('解锁笔记本').evaluate().isNotEmpty);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
    });
    expect(fake.authCalls, 0);
    expect(find.text('生物识别解锁'), findsNothing);

    await enterAndWait(tester, 'nb-pass', () => opened != null);
    expect(opened, isTrue);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      expect(await state.db.getSetting(BioBinding.notebookKey(nbId)),
          BioBinding.fingerprint(state.notebookLock(nbId)!));
      await state.lockApp();
    });

    opened = null;
    await tester.tap(find.text('打开'));
    await waitUntil(tester, () => opened != null);
    expect(opened, isTrue);
    expect(fake.authCalls, 1);
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await state.setNotebookPassword(nbId, 'nb-pass-2');
      await state.lockApp();
    });
    opened = null;
    await tester.tap(find.text('打开'));
    await waitUntil(tester, () => find.text('解锁笔记本').evaluate().isNotEmpty);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
    });
    expect(fake.authCalls, 1);
    expect(find.text('生物识别解锁'), findsNothing);
    await enterAndWait(tester, 'nb-pass-2', () => opened != null);
    expect(opened, isTrue);
    await tester.runAsync(() async {
      expect(await state.db.getSetting(BioBinding.notebookKey(nbId)),
          BioBinding.fingerprint(state.notebookLock(nbId)!));
      await state.lockApp();
    });
    await tester.pump();
  });

  testWidgets('笔记锁同构: 未绑定不出指纹, 输对绑定后再解锁自动弹', (tester) async {
    final fake = useFakeAuth();
    final (state, nbId) = await seed(tester);
    late String noteId;
    await tester.runAsync(() async {
      noteId = (await state.db.createNote(nbId, title: 'n')).id;
      await state.refresh();
      await state.setNotePassword(noteId, 'note-pass');
      await state.lockApp();
    });
    bool? opened;
    await pumpHost(tester, state,
        (context) => unlockNoteDialog(context, state, noteId), (ok) {
      opened = ok;
    });

    await tester.tap(find.text('打开'));
    await waitUntil(tester, () => find.text('解锁笔记').evaluate().isNotEmpty);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
    });
    expect(fake.authCalls, 0);
    expect(find.text('生物识别解锁'), findsNothing);

    await enterAndWait(tester, 'note-pass', () => opened != null);
    expect(opened, isTrue);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      expect(await state.db.getSetting(BioBinding.noteKey(noteId)),
          BioBinding.fingerprint(state.noteLock(noteId)!));
      await state.lockApp();
    });

    opened = null;
    await tester.tap(find.text('打开'));
    await waitUntil(tester, () => opened != null);
    expect(opened, isTrue);
    expect(fake.authCalls, 1);
    await tester.runAsync(() async {
      await state.lockApp();
    });
    await tester.pump();
  });
}