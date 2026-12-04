import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/password_lock.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/sync_engine.dart';

import '../sync/fake_remote_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('onenote_design_state');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    db = AppDb(NativeDatabase.memory());
    state = AppState(db);
  });

  tearDown(() async {
    state.dispose();
    await db.close();
    await supportDir.delete(recursive: true);
  });

  group('themeMode', () {
    test('缺省深色, 合法值落库, 同值跳过', () async {
      await state.init();
      expect(state.themeMode, AppState.themeModeDark);
      await state.setThemeMode(AppState.themeModeLight);
      expect(state.themeMode, AppState.themeModeLight);
      expect(await db.getSetting(AppDb.themeModeKey), 'light');
      await state.setThemeMode(AppState.themeModeSystem);
      expect(await db.getSetting(AppDb.themeModeKey), 'system');
    });

    test('非法值忽略, 存量非法回退深色', () async {
      await db.setSetting(AppDb.themeModeKey, 'neon');
      await state.init();
      expect(state.themeMode, AppState.themeModeDark);
      await state.setThemeMode('bogus');
      expect(state.themeMode, AppState.themeModeDark);
    });
  });

  group('sidebarHidden', () {
    test('缺省显示, 切换落库并可恢复', () async {
      await state.init();
      expect(state.sidebarHidden, isFalse);
      await state.toggleSidebarHidden();
      expect(state.sidebarHidden, isTrue);
      expect(await db.getSetting(AppDb.sidebarHiddenKey), '1');
      await state.setSidebarHidden(false);
      expect(state.sidebarHidden, isFalse);
      expect(await db.getSetting(AppDb.sidebarHiddenKey), '0');
    });

    test('存量脏值回退显示', () async {
      await db.setSetting(AppDb.sidebarHiddenKey, 'yes');
      await state.init();
      expect(state.sidebarHidden, isFalse);
    });
  });

  group('远端 App 锁回锁屏', () {
    test('远端下发密码且本机无租约时同步后触发锁屏', () async {
      final store = FakeRemoteStore();
      store.objects[SyncEngine.manifestFile] = Uint8List.fromList(utf8.encode(
          jsonEncode({'appLock': PasswordLock.create('remote-pass', 5000).toJson()})));
      state.dispose();
      state = AppState(db, syncStoreOverride: store);
      var locked = false;
      state.lockHandler = () => locked = true;
      await state.init();
      await state.syncNow('test');
      expect(state.appLock?.active, isTrue);
      expect(locked, isTrue);
    });

    test('本机已解锁持有租约时远端换密码不踢出会话', () async {
      await db.setSetting(
          AppDb.appLockKey, PasswordLock.create('local-pass', 1000).encode());
      final store = FakeRemoteStore();
      store.objects[SyncEngine.manifestFile] = Uint8List.fromList(utf8.encode(
          jsonEncode({'appLock': PasswordLock.create('newer-pass', 9000).toJson()})));
      state.dispose();
      state = AppState(db, syncStoreOverride: store);
      var locked = false;
      state.lockHandler = () => locked = true;
      await state.init();
      await state.syncNow('test');
      expect(state.appLock!.verify('newer-pass'), isTrue);
      expect(locked, isFalse);
    });
  });
}