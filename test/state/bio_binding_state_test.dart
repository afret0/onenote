import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/password_lock.dart';
import 'package:onenote/lock/bio_binding.dart';
import 'package:onenote/state/app_state.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  var now = 1700000000000;

  setUp(() async {
    now = 1700000000000;
    supportDir = await Directory.systemTemp.createTemp('onenote_bio_bind_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    db = AppDb(NativeDatabase.memory(), clock: () => now);
    state = AppState(db);
  });

  tearDown(() async {
    state.dispose();
    await db.close();
    await supportDir.delete(recursive: true);
  });

  group('BioBinding 指纹绑定', () {
    test('同密码重设换 salt, 指纹随之失效', () {
      final a = PasswordLock.create('same', now);
      final b = PasswordLock.create('same', now + 1);
      expect(BioBinding.fingerprint(a) == BioBinding.fingerprint(b), isFalse);
      expect(BioBinding.fingerprint(a), BioBinding.fingerprint(a));
    });

    test('bind/bound/clear 语义与空间隔离', () async {
      final lock = PasswordLock.create('p', now);
      expect(await BioBinding.bound(db, BioBinding.appKey(null), lock), isFalse);
      await BioBinding.bind(db, BioBinding.appKey(null), lock);
      expect(await BioBinding.bound(db, BioBinding.appKey(null), lock), isTrue);
      expect(
          await BioBinding.bound(db, BioBinding.appKey('space-x'), lock), isFalse);
      expect(BioBinding.appKey(''), BioBinding.appKey(null));

      final cleared = PasswordLock.clearedAt(now + 1);
      await BioBinding.bind(db, BioBinding.appKey(null), cleared);
      expect(await BioBinding.bound(db, BioBinding.appKey(null), lock), isTrue);
      expect(await BioBinding.bound(db, BioBinding.appKey(null), cleared), isFalse);

      await BioBinding.clear(db, BioBinding.appKey(null));
      expect(await db.getSetting(BioBinding.appKey(null)), '');
      expect(await BioBinding.bound(db, BioBinding.appKey(null), lock), isFalse);
    });

    test('3天未输密码强制输一次, 再输对后恢复指纹', () async {
      final lock = PasswordLock.create('p', now);
      final key = BioBinding.appKey(null);
      await BioBinding.bind(db, key, lock);
      now += BioBinding.passwordRefreshMs - 1;
      expect(await BioBinding.bound(db, key, lock), isTrue);
      now += 1;
      expect(await BioBinding.bound(db, key, lock), isFalse);
      await BioBinding.bind(db, key, lock);
      expect(await BioBinding.bound(db, key, lock), isTrue);
    });

    test('旧格式绑定无时间戳视为过期强制输一次', () async {
      final lock = PasswordLock.create('p', now);
      final key = BioBinding.appKey(null);
      await db.setSetting(key, BioBinding.fingerprint(lock));
      expect(await BioBinding.bound(db, key, lock), isFalse);
      await BioBinding.bind(db, key, lock);
      expect(await BioBinding.bound(db, key, lock), isTrue);
    });

    test('bioAllowed 随锁编码往返, 缺省视为不允许', () {
      final off = PasswordLock.create('p', now);
      expect(off.bioAllowed, isFalse);
      expect(PasswordLock.parse(off.encode())!.bioAllowed, isFalse);
      final on = PasswordLock.create('p', now, bioAllowed: true);
      expect(PasswordLock.parse(on.encode())!.bioAllowed, isTrue);
      expect(
          PasswordLock.fromJson({'salt': 'x', 'hash': 'y', 'updateAt': 1})
              .bioAllowed,
          isFalse);
    });

    test('设置笔记本密码不自动绑定, 改密与移除清除绑定', () async {
      final nb = await db.createNotebook('work');
      final key = BioBinding.notebookKey(nb.id);
      await state.init();
      now += 1000;
      await state.setNotebookPassword(nb.id, 'p1');
      final lock1 = state.notebookLock(nb.id)!;
      expect(await BioBinding.bound(db, key, lock1), isFalse);

      await BioBinding.bind(db, key, lock1);
      expect(await BioBinding.bound(db, key, lock1), isTrue);
      now += 1000;
      await state.setNotebookPassword(nb.id, 'p2', bioAllowed: true);
      final lock2 = state.notebookLock(nb.id)!;
      expect(lock1.bioAllowed, isFalse);
      expect(lock2.bioAllowed, isTrue);
      expect(await db.getSetting(key), '');
      expect(await BioBinding.bound(db, key, lock2), isFalse);

      await BioBinding.bind(db, key, lock2);
      now += 1000;
      await state.removeNotebookPassword(nb.id);
      expect(await db.getSetting(key), '');
    });

    test('设置笔记密码不自动绑定, 改密与移除清除绑定', () async {
      final nb = await db.createNotebook('work');
      final note = await db.createNote(nb.id, title: 'n');
      final key = BioBinding.noteKey(note.id);
      await state.init();
      now += 1000;
      await state.setNotePassword(note.id, 'p1');
      final lock1 = state.noteLock(note.id)!;
      expect(await BioBinding.bound(db, key, lock1), isFalse);

      await BioBinding.bind(db, key, lock1);
      now += 1000;
      await state.setNotePassword(note.id, 'p2');
      expect(await db.getSetting(key), '');
      expect(await BioBinding.bound(db, key, state.noteLock(note.id)!), isFalse);

      await BioBinding.bind(db, key, state.noteLock(note.id)!);
      now += 1000;
      await state.removeNotePassword(note.id);
      expect(await db.getSetting(key), '');
    });

    test('设置 App 密码不自动绑定, 改密与移除清除绑定', () async {
      final key = BioBinding.appKey(null);
      await state.init();
      now += 1000;
      await state.setAppPassword('a1');
      expect(await BioBinding.bound(db, key, state.appLock!), isFalse);

      await BioBinding.bind(db, key, state.appLock!);
      now += 1000;
      await state.setAppPassword('a2');
      expect(await db.getSetting(key), '');
      expect(await BioBinding.bound(db, key, state.appLock!), isFalse);

      await BioBinding.bind(db, key, state.appLock!);
      now += 1000;
      await state.removeAppPassword();
      expect(await db.getSetting(key), '');
    });
  });
}