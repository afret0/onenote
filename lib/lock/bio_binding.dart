import 'dart:developer' as developer;

import '../data/app_db.dart';
import '../data/password_lock.dart';

class BioBinding {
  static const _prefix = 'bioBind:';
  static const passwordRefreshMs = 3 * 86400000;

  static String appKey(String? spaceId) =>
      spaceId == null || spaceId.isEmpty
          ? '${_prefix}app'
          : '${_prefix}app:$spaceId';

  static String notebookKey(String notebookId) =>
      '${_prefix}notebook:$notebookId';

  static String noteKey(String noteId) => '${_prefix}note:$noteId';

  static String fingerprint(PasswordLock lock) => '${lock.salt}|${lock.hash}';

  static Future<bool> bound(
      AppDb rootDb, String key, PasswordLock lock) async {
    if (!lock.active) {
      return false;
    }
    final saved = await rootDb.getSetting(key);
    final parts = (saved ?? '').split('|');
    if (parts.length < 3 ||
        '${parts[0]}|${parts[1]}' != fingerprint(lock)) {
      developer.log(
          'skip, 指纹未绑定该锁或密码已变更或旧格式待重绑, key: $key, hasRecord: ${saved != null && saved.isNotEmpty}');
      return false;
    }
    final age = rootDb.clock() - (int.tryParse(parts[2]) ?? 0);
    if (age >= passwordRefreshMs) {
      developer.log(
          'skip, 超过3天未输密码强制输一次防遗忘, key: $key, ageMs: $age, 上限ms: $passwordRefreshMs');
      return false;
    }
    return true;
  }

  static Future<void> bind(
      AppDb rootDb, String key, PasswordLock lock) async {
    if (!lock.active) {
      return;
    }
    await rootDb.setSetting(key, '${fingerprint(lock)}|${rootDb.clock()}');
    developer.log('done, 本机输对密码指纹绑定已记录, key: $key');
  }

  static Future<void> clear(AppDb rootDb, String key) async {
    final saved = await rootDb.getSetting(key);
    if (saved == null || saved.isEmpty) {
      return;
    }
    await rootDb.setSetting(key, '');
    developer.log('done, 密码设置/变更/移除指纹绑定已清除, key: $key');
  }
}