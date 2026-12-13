import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

import '../data/app_db.dart';
import '../data/attachment_store.dart';
import '../data/content_cipher.dart';
import '../data/decrypt_cache.dart';
import '../data/markdown_headings.dart';
import '../data/password_lock.dart';

class ContentVault {
  ContentVault(this.db,
      {AttachmentStore? Function()? attachments,
      DecryptCache? Function()? diskCache,
      int plainAssetCacheMaxBytes = 32 * 1024 * 1024,
      int diskCacheMaxBytes = DecryptCache.defaultMaxBytes})
      : _attachments = attachments ?? (() => null),
        _disk = diskCache ?? (() => null),
        _cacheMax = plainAssetCacheMaxBytes,
        _diskMax = diskCacheMaxBytes;

  final AppDb db;
  final AttachmentStore? Function() _attachments;
  final DecryptCache? Function() _disk;
  final Map<String, List<Uint8List>> _keys = {};
  final Map<String, List<String>> _salts = {};
  final Map<String, ({String salt, Uint8List key})> _newest = {};
  final Set<String> _assetRefetchTried = {};
  Future<Uint8List?> Function(String assetKey)? refetchEncryptedAsset;
  final int _cacheMax;
  final int _diskMax;
  final Map<String, Uint8List> _plainAssets = {};
  int _plainAssetBytes = 0;
  final Set<String> _warming = {};

  bool hasKey(String scope) => (_keys[scope] ?? const []).isNotEmpty;

  Future<void> remember(String scope, String password, PasswordLock lock) async {
    final key = await ContentCipher.deriveKeyAsync(password, lock.salt);
    _addKey(scope, lock.salt, key);
    developer.log(
        'done, 内容密钥已缓存(仅本次运行), scope: $scope, keyCount: ${_keys[scope]?.length ?? 0}');
    await _warmHeadingIndexes(scope);
  }

  void _addKey(String scope, String salt, Uint8List key) {
    final list = _keys.putIfAbsent(scope, () => []);
    if (!list.any((k) => _sameKey(k, key))) {
      list.add(key);
    }
    final salts = _salts.putIfAbsent(scope, () => []);
    if (!salts.contains(salt)) {
      salts.add(salt);
    }
    _newest[scope] = (salt: salt, key: key);
  }

  String? custodyPayload(String scope) {
    final newest = _newest[scope];
    if (newest == null) {
      return null;
    }
    return '${newest.salt}|${base64.encode(newest.key)}';
  }

  Future<bool> restoreCustodyKey(String scope, String payload) async {
    final sep = payload.indexOf('|');
    if (sep <= 0) {
      developer.log('skip, 托管密钥格式非法缺盐分隔, scope: $scope');
      return false;
    }
    final Uint8List key;
    try {
      key = base64.decode(payload.substring(sep + 1));
    } catch (err) {
      developer.log('skip, 托管密钥非法 base64 丢弃, scope: $scope, err: $err');
      return false;
    }
    if (key.length != ContentCipher.keyBytes) {
      developer.log(
          'skip, 托管密钥长度不符丢弃, scope: $scope, bytes: ${key.length}, 需要: ${ContentCipher.keyBytes}');
      return false;
    }
    _addKey(scope, payload.substring(0, sep), key);
    developer.log('done, 托管密钥已装回本次运行, scope: $scope');
    await _warmHeadingIndexes(scope);
    return true;
  }

  Future<void> _warmHeadingIndexes(String scope) async {
    var warmed = 0;
    for (final note in await _memberNotes(scope)) {
      if (note.headingIndex.isNotEmpty ||
          !ContentCipher.isEncrypted(note.content)) {
        continue;
      }
      final plain = await plainOfAsync(note.content);
      if (plain == null) {
        continue;
      }
      await db.setNoteHeadingIndex(
          note.id, await markdownHeadingSearchTextAsync(plain));
      warmed++;
    }
    if (warmed > 0) {
      developer.log(
          'done, 加密笔记标题索引已补齐(仅本机不同步), scope: $scope, warmed: $warmed');
    }
  }

  void forget(String scope) {
    _keys.remove(scope);
    _salts.remove(scope);
    _newest.remove(scope);
    developer.log('done, 内容密钥已清除, scope: $scope');
  }

  Future<PasswordLock?> lockForScope(String scope) async {
    if (scope.startsWith('note:')) {
      final note = await db.findNote(scope.substring(5));
      final lock = PasswordLock.parse(note?.lock);
      return lock != null && lock.active ? lock : null;
    }
    final notebook =
        await db.findNotebook(scope.substring('notebook:'.length));
    final lock = PasswordLock.parse(notebook?.lock);
    return lock != null && lock.active ? lock : null;
  }

  bool canSeal(String scope, PasswordLock lock) {
    final salts = _salts[scope];
    return hasKey(scope) &&
        salts != null &&
        salts.isNotEmpty &&
        salts.last == lock.salt;
  }

  Future<bool> canSealScope(String scope) async {
    final lock = await lockForScope(scope);
    return lock != null && canSeal(scope, lock);
  }

  Future<Uint8List?> decryptBytesNewest(String scope, Uint8List sealed) async {
    final key = _newestKey(scope);
    if (key == null) {
      return null;
    }
    try {
      return await ContentCipher.decryptBytesAsync(sealed, key);
    } catch (_) {
      return null;
    }
  }

  static bool _sameKey(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  String? plainOf(String content) {
    if (!ContentCipher.isEncrypted(content)) {
      return content;
    }
    final scope = ContentCipher.scopeOf(content);
    final keys = scope == null ? null : _keys[scope];
    if (keys == null) {
      return null;
    }
    for (final key in keys.reversed) {
      try {
        return ContentCipher.decrypt(content, key);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Uint8List? _newestKey(String scope) {
    final list = _keys[scope];
    return list == null || list.isEmpty ? null : list.last;
  }

  String sealContent(String plain, String scope) {
    final key = _newestKey(scope);
    if (key == null) {
      throw ContentCipherException('no cached key for scope $scope');
    }
    return ContentCipher.encrypt(plain, scope, key);
  }

  Future<String> sealContentAsync(String plain, String scope) async {
    final key = _newestKey(scope);
    if (key == null) {
      throw ContentCipherException('no cached key for scope $scope');
    }
    return ContentCipher.encryptAsync(plain, scope, key);
  }

  Future<String?> plainOfAsync(String content) async {
    if (!ContentCipher.isEncrypted(content)) {
      return content;
    }
    final scope = ContentCipher.scopeOf(content);
    final keys = scope == null ? null : _keys[scope];
    if (keys == null) {
      return null;
    }
    for (final key in keys.reversed) {
      try {
        return await ContentCipher.decryptAsync(content, key);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Future<String?> activeScopeFor(String noteId) async {
    final note = await db.findNote(noteId);
    if (note == null) {
      return null;
    }
    final noteLock = PasswordLock.parse(note.lock);
    if (noteLock != null && noteLock.active) {
      return ContentCipher.noteScope(noteId);
    }
    final notebook = await db.findNotebook(note.notebookId);
    final notebookLock = PasswordLock.parse(notebook?.lock);
    if (notebookLock != null && notebookLock.active) {
      return ContentCipher.notebookScope(note.notebookId);
    }
    return null;
  }

  Future<List<Note>> _memberNotes(String scope) async {
    final all = await db.listAllNotes();
    if (scope.startsWith('note:')) {
      final id = scope.substring(5);
      return all.where((n) => n.id == id).toList();
    }
    final id = scope.substring('notebook:'.length);
    return all.where((n) {
      if (n.notebookId != id) {
        return false;
      }
      final own = PasswordLock.parse(n.lock);
      return own == null || !own.active;
    }).toList();
  }

  @visibleForTesting
  static Future<void> Function()? debugSealNoteGate;

  Future<void> sealNote(String noteId) async {
    final gate = debugSealNoteGate;
    if (gate != null) {
      await gate();
    }
    final scope = await activeScopeFor(noteId);
    if (scope == null) {
      return;
    }
    await sealScope(scope, onlyNoteId: noteId);
  }

  Future<bool> unsealNote(String noteId) async {
    await _dropAssetCache('note:$noteId');
    final note = await db.findNote(noteId);
    if (note == null) {
      return false;
    }
    final versions = await db.listVersions(noteId);
    if (!ContentCipher.isEncrypted(note.content) &&
        versions.every((v) => !ContentCipher.isEncrypted(v.content))) {
      return true;
    }
    final plain = await plainOfAsync(note.content);
    if (plain == null) {
      developer.log('fail, 密钥缺失无法解密笔记保留原密文, noteId: $noteId');
      return false;
    }
    final plains = <String, String>{};
    for (final version in versions) {
      final vPlain = await plainOfAsync(version.content);
      if (vPlain == null) {
        developer.log(
            'fail, 密钥缺失无法解密历史版本保留原密文, noteId: $noteId, versionId: ${version.id}');
        return false;
      }
      plains[version.id] = vPlain;
    }
    final assetKeys = <String>{
      ...AppDb.assetKeysOf(note.content, note.assetRefs),
      for (final v in versions) ...AppDb.assetKeysOf(v.content, v.assetRefs),
    };
    await _restorePlainAssets(assetKeys);
    await db.rewriteNoteContent(
        noteId, plain, AppDb.encodeAssetKeys(AttachmentStore.referencedIds(plain)));
    for (final entry in plains.entries) {
      final vPlain = entry.value;
      await db.rewriteVersionContent(entry.key, vPlain,
          AppDb.encodeAssetKeys(AttachmentStore.referencedIds(vPlain)));
    }
    developer.log(
        'done, 单篇笔记已解密回落明文(锁域其它笔记不动), noteId: $noteId, versions: ${plains.length}');
    return true;
  }

  Future<void> _restorePlainAssets(Iterable<String> assetKeys) async {
    final store = _attachments();
    if (store == null) {
      return;
    }
    for (final assetKey in assetKeys) {
      if (!assetKey.startsWith(AttachmentStore.encPrefix)) {
        continue;
      }
      final sha = assetKey.split('/').last;
      if (await store.read(sha) != null) {
        continue;
      }
      final scope = scopeOfAssetKey(assetKey);
      final sealed = await store.readKey(assetKey);
      final plain = sealed == null || scope == null
          ? null
          : await _decryptBytesAny(scope, sealed);
      if (plain == null) {
        developer.log('fail, 密钥缺失无法还原明文附件, assetKey: $assetKey');
        continue;
      }
      final name = await store.nameOfKey(assetKey) ?? sha;
      await store.save(plain, name);
      developer.log('done, 明文附件副本已还原, id: $sha, assetKey: $assetKey');
    }
  }

  Future<void> sealScope(String scope, {String? onlyNoteId}) async {
    if (!await canSealScope(scope)) {
      developer.log('skip, 无匹配当前锁的密钥不加密, scope: $scope');
      return;
    }
    final store = _attachments();
    final affected = <String>{};
    var sealedNotes = 0;
    var sealedVersions = 0;
    for (final note in await _memberNotes(scope)) {
      if (onlyNoteId != null && note.id != onlyNoteId) {
        continue;
      }
      if (!ContentCipher.isEncrypted(note.content)) {
        final refs = AttachmentStore.referencedIds(note.content);
        affected.addAll(refs);
        await ensureEncryptedAssets(scope, refs);
        await db.rewriteNoteContent(
            note.id,
            await sealContentAsync(note.content, scope),
            AppDb.encodeAssetKeys(_encKeys(scope, refs)));
        sealedNotes++;
      }
      for (final version in await db.listVersions(note.id)) {
        if (ContentCipher.isEncrypted(version.content)) {
          continue;
        }
        final refs = AttachmentStore.referencedIds(version.content);
        affected.addAll(refs);
        await ensureEncryptedAssets(scope, refs);
        await db.rewriteVersionContent(
            version.id,
            await sealContentAsync(version.content, scope),
            AppDb.encodeAssetKeys(_encKeys(scope, refs)));
        sealedVersions++;
      }
    }
    if (store != null && affected.isNotEmpty) {
      final plainKeys = (await db.allAttachmentRefs())
          .where((k) => !k.startsWith(AttachmentStore.encPrefix));
      for (final sha in affected) {
        if (!plainKeys.contains(sha)) {
          await store.delete(sha);
          developer.log('done, 明文附件副本已回收(仅加密域引用), id: $sha, scope: $scope');
        }
      }
    }
    developer.log(
        'done, 锁域内容已加密, scope: $scope, sealedNotes: $sealedNotes, sealedVersions: $sealedVersions');
  }

  Future<void> resealScope(String scope) async {
    final key = _newestKey(scope);
    if (key == null) {
      return;
    }
    var resealed = 0;
    for (final note in await db.listAllNotes()) {
      if (ContentCipher.scopeOf(note.content) != scope) {
        continue;
      }
      final plain = await plainOfAsync(note.content);
      if (plain == null) {
        developer.log('fail, 旧密钥缺失无法换密重加密保留原密文, noteId: ${note.id}, scope: $scope');
        continue;
      }
      await db.rewriteNoteContent(note.id,
          await ContentCipher.encryptAsync(plain, scope, key), note.assetRefs);
      resealed++;
    }
    for (final version in await db.allVersions()) {
      if (ContentCipher.scopeOf(version.content) != scope) {
        continue;
      }
      final plain = await plainOfAsync(version.content);
      if (plain == null) {
        continue;
      }
      await db.rewriteVersionContent(
          version.id,
          await ContentCipher.encryptAsync(plain, scope, key),
          version.assetRefs);
      resealed++;
    }
    final store = _attachments();
    if (store != null) {
      for (final assetKey in await store.listKeys()) {
        if (!assetKey.startsWith(
            '${AttachmentStore.encPrefix}${ContentCipher.scopeDir(scope)}/')) {
          continue;
        }
        final sealed = await store.readKey(assetKey);
        if (sealed == null) {
          continue;
        }
        final plain = await _decryptBytesAny(scope, sealed);
        if (plain == null) {
          developer.log('fail, 旧密钥缺失无法换密重加密附件保留原密文, assetKey: $assetKey');
          continue;
        }
        await store.saveRaw(
            assetKey,
            await ContentCipher.encryptBytesAsync(plain, key),
            await store.nameOfKey(assetKey) ?? '');
      }
    }
    developer.log('done, 密码变更已重加密, scope: $scope, resealedRows: $resealed');
  }

  Future<void> unsealScope(String scope) async {
    await _dropAssetCache(scope);
    var unsealed = 0;
    for (final note in await db.listAllNotes()) {
      if (ContentCipher.scopeOf(note.content) != scope) {
        continue;
      }
      final plain = await plainOfAsync(note.content);
      if (plain == null) {
        developer.log('fail, 密钥缺失无法解密保留原密文, noteId: ${note.id}, scope: $scope');
        continue;
      }
      await db.rewriteNoteContent(
          note.id,
          plain,
          AppDb.encodeAssetKeys(AttachmentStore.referencedIds(plain)));
      unsealed++;
    }
    for (final version in await db.allVersions()) {
      if (ContentCipher.scopeOf(version.content) != scope) {
        continue;
      }
      final plain = await plainOfAsync(version.content);
      if (plain == null) {
        continue;
      }
      await db.rewriteVersionContent(
          version.id,
          plain,
          AppDb.encodeAssetKeys(AttachmentStore.referencedIds(plain)));
      unsealed++;
    }
    final store = _attachments();
    if (store != null) {
      final dir = ContentCipher.scopeDir(scope);
      for (final assetKey in await store.listKeys()) {
        if (!assetKey.startsWith('${AttachmentStore.encPrefix}$dir/')) {
          continue;
        }
        final sealed = await store.readKey(assetKey);
        final sha = assetKey.split('/').last;
        final plain =
            sealed == null ? null : await _decryptBytesAny(scope, sealed);
        if (plain == null) {
          developer.log('fail, 密钥缺失无法还原明文附件, assetKey: $assetKey');
          continue;
        }
        final name = await store.nameOfKey(assetKey) ?? sha;
        await store.save(plain, name);
      }
      await store.deleteScope(scope);
    }
    forget(scope);
    developer.log('done, 锁域内容已解密回落明文, scope: $scope, unsealedRows: $unsealed');
  }

  static Iterable<String> _encKeys(String scope, Iterable<String> shas) =>
      shas.map((sha) =>
          '${AttachmentStore.encPrefix}${ContentCipher.scopeDir(scope)}/$sha');

  Future<void> ensureEncryptedAssets(String scope, Iterable<String> shas) async {
    final store = _attachments();
    final key = _newestKey(scope);
    if (store == null || key == null) {
      return;
    }
    if (!await canSealScope(scope)) {
      developer.log('skip, 缓存密钥盐与当前锁不匹配不生成加密附件副本, scope: $scope');
      return;
    }
    for (final sha in shas) {
      final assetKey =
          '${AttachmentStore.encPrefix}${ContentCipher.scopeDir(scope)}/$sha';
      if (await store.keyFileOf(assetKey).exists()) {
        continue;
      }
      final plain = await _bytesForSha(sha);
      if (plain == null) {
        developer.log('skip, 附件字节缺失无法加密副本, id: $sha, scope: $scope');
        continue;
      }
      final name = await store.nameOf(sha) ??
          await store.nameOfKey(assetKey) ??
          sha;
      await store.saveRaw(
          assetKey, await ContentCipher.encryptBytesAsync(plain, key), name);
      developer.log('done, 附件加密副本已生成, assetKey: $assetKey, size: ${plain.length}');
    }
  }

  Future<Uint8List?> _bytesForSha(String sha) async {
    final store = _attachments();
    if (store == null) {
      return null;
    }
    final plain = await store.read(sha);
    if (plain != null) {
      return plain;
    }
    for (final assetKey in await store.listKeys()) {
      if (!assetKey.startsWith(AttachmentStore.encPrefix) ||
          !assetKey.endsWith('/$sha')) {
        continue;
      }
      final scope = scopeOfAssetKey(assetKey);
      final sealed = await store.readKey(assetKey);
      final bytes = sealed == null || scope == null
          ? null
          : await _decryptBytesAny(scope, sealed);
      if (bytes != null) {
        return bytes;
      }
    }
    return null;
  }

  static String? scopeOfAssetKey(String assetKey) {
    final parts = assetKey.split('/');
    if (parts.length != 3 || parts[0] != 'enc') {
      return null;
    }
    final dir = parts[1];
    final split = dir.indexOf('_');
    if (split <= 0) {
      return null;
    }
    return '${dir.substring(0, split)}:${dir.substring(split + 1)}';
  }

  Future<Uint8List?> _decryptBytesAny(String scope, Uint8List sealed) async {
    final keys = _keys[scope];
    if (keys == null) {
      return null;
    }
    for (final key in keys.reversed) {
      try {
        return await ContentCipher.decryptBytesAsync(sealed, key);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  @visibleForTesting
  bool isAssetCached(String key) => _plainAssets.containsKey(key);

  Uint8List? _cachedAsset(String key) {
    final bytes = _plainAssets.remove(key);
    if (bytes == null) {
      return null;
    }
    _plainAssets[key] = bytes;
    return bytes;
  }

  void _putAsset(String key, Uint8List bytes) {
    if (bytes.length > _cacheMax) {
      return;
    }
    final old = _plainAssets.remove(key);
    if (old != null) {
      _plainAssetBytes -= old.length;
    }
    _plainAssets[key] = bytes;
    _plainAssetBytes += bytes.length;
    while (_plainAssetBytes > _cacheMax && _plainAssets.isNotEmpty) {
      final oldest = _plainAssets.keys.first;
      _plainAssetBytes -= _plainAssets.remove(oldest)!.length;
    }
  }

  Future<void> _dropAssetCache(String scope) async {
    final prefix =
        '${AttachmentStore.encPrefix}${ContentCipher.scopeDir(scope)}/';
    for (final key
        in _plainAssets.keys.where((k) => k.startsWith(prefix)).toList()) {
      _plainAssetBytes -= _plainAssets.remove(key)!.length;
    }
    await _disk()?.dropPrefix(prefix);
  }

  Future<void> _putDisk(String key, Uint8List bytes) async {
    final disk = _disk();
    if (disk == null) {
      return;
    }
    try {
      await disk.put(key, bytes, maxBytes: _diskMax);
    } catch (e) {
      developer.log('fail, 解密附件写硬盘缓存失败, key: $key, err: $e');
    }
  }

  Future<void> warmNoteAssets(String noteId) async {
    if (!_warming.add(noteId)) {
      return;
    }
    var warmed = 0;
    final sw = Stopwatch()..start();
    try {
      final store = _attachments();
      if (store == null) {
        return;
      }
      final note = await db.findNote(noteId);
      if (note == null) {
        return;
      }
      for (final assetKey in AppDb.assetKeysOf(note.content, note.assetRefs)) {
        if (!assetKey.startsWith(AttachmentStore.encPrefix) ||
            _plainAssets.containsKey(assetKey)) {
          continue;
        }
        final scope = scopeOfAssetKey(assetKey);
        if (scope == null || !hasKey(scope)) {
          continue;
        }
        final disk = _disk();
        final fromDisk = disk == null ? null : await disk.get(assetKey);
        if (fromDisk != null) {
          _putAsset(assetKey, fromDisk);
          warmed++;
          continue;
        }
        final sealed = await store.readKey(assetKey);
        if (sealed == null) {
          continue;
        }
        var bytes = await _decryptBytesAny(scope, sealed);
        if (bytes == null &&
            refetchEncryptedAsset != null &&
            _assetRefetchTried.add(assetKey)) {
          final fresh = await refetchEncryptedAsset!(assetKey);
          if (fresh != null) {
            bytes = await _decryptBytesAny(scope, fresh);
          }
          if (bytes == null) {
            _assetRefetchTried.remove(assetKey);
          }
        }
        if (bytes != null) {
          _putAsset(assetKey, bytes);
          await _putDisk(assetKey, bytes);
          warmed++;
        }
      }
    } finally {
      _warming.remove(noteId);
    }
    if (warmed > 0) {
      developer.log(
          'done, 加密附件已预解密入内存缓存, noteId: $noteId, warmed: $warmed, ms: ${sw.elapsedMilliseconds}');
    }
  }

  Future<Uint8List?> readAsset(String noteId, String sha) async {
    final store = _attachments();
    if (store == null) {
      return null;
    }
    final note = await db.findNote(noteId);
    if (note != null) {
      for (final assetKey in AppDb.assetKeysOf(note.content, note.assetRefs)) {
        if (assetKey == sha) {
          return store.read(sha);
        }
        if (!assetKey.endsWith('/$sha')) {
          continue;
        }
        final cached = _cachedAsset(assetKey);
        if (cached != null) {
          return cached;
        }
        final scope = scopeOfAssetKey(assetKey);
        if (scope != null && hasKey(scope)) {
          final fromDisk = await _disk()?.get(assetKey);
          if (fromDisk != null) {
            _putAsset(assetKey, fromDisk);
            developer.log(
                'hit, 解密附件命中硬盘缓存, key: $assetKey, size: ${fromDisk.length}');
            return fromDisk;
          }
        }
        final sealed = await store.readKey(assetKey);
        var bytes = sealed == null || scope == null
            ? null
            : await _decryptBytesAny(scope, sealed);
        if (bytes == null &&
            sealed != null &&
            scope != null &&
            refetchEncryptedAsset != null &&
            _assetRefetchTried.add(assetKey)) {
          final fresh = await refetchEncryptedAsset!(assetKey);
          if (fresh != null) {
            bytes = await _decryptBytesAny(scope, fresh);
            if (bytes != null) {
              developer.log(
                  'hit, 本地加密附件为旧盐密文已回源刷新, assetKey: $assetKey, size: ${fresh.length}');
            }
          }
          if (bytes == null) {
            _assetRefetchTried.remove(assetKey);
          }
        }
        if (bytes != null) {
          _putAsset(assetKey, bytes);
          await _putDisk(assetKey, bytes);
          return bytes;
        }
      }
    }
    return store.read(sha);
  }

  Future<String?> assetName(String noteId, String sha) async {
    final store = _attachments();
    if (store == null) {
      return null;
    }
    final note = await db.findNote(noteId);
    if (note != null) {
      for (final assetKey in AppDb.assetKeysOf(note.content, note.assetRefs)) {
        if (assetKey.endsWith('/$sha')) {
          final name = await store.nameOfKey(assetKey);
          if (name != null && name.isNotEmpty) {
            return name;
          }
        }
      }
    }
    return store.nameOf(sha);
  }

  String assetKeysFor(String scope, String plainContent) =>
      AppDb.encodeAssetKeys(
          _encKeys(scope, AttachmentStore.referencedIds(plainContent)));

  Future<String> sealNoteWrite(String noteId, String plain) async {
    final scope = await activeScopeFor(noteId);
    if (scope == null || !await canSealScope(scope)) {
      return plain;
    }
    await ensureEncryptedAssets(
        scope, AttachmentStore.referencedIds(plain));
    return sealContentAsync(plain, scope);
  }
}

class ScopedAttachments extends AttachmentStore {
  ScopedAttachments(this.vault, this.noteId, AttachmentStore base)
      : super.forTest(base.root);

  final ContentVault vault;
  final String noteId;

  @override
  Future<Uint8List?> read(String id) => vault.readAsset(noteId, id);

  @override
  Future<String?> nameOf(String id) => vault.assetName(noteId, id);
}
