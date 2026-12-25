import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/app_db.dart';
import '../data/app_log.dart';
import '../data/attachment_store.dart';
import '../data/content_cipher.dart';
import '../data/password_lock.dart';
import '../state/content_vault.dart';
import 'diff3.dart';
import 'oss_store.dart';
import 'remote_store.dart';
import 'seg_record.dart';
import 'sync_manifest.dart';
import 'webdav_store.dart';

class SyncOutcome {
  const SyncOutcome({
    required this.ran,
    this.changedLocal = false,
    this.uploadedNotes = 0,
    this.downloadedNotes = 0,
    this.uploadedAssets = 0,
    this.downloadedAssets = 0,
    this.conflicts = 0,
    this.error,
  });

  final bool ran;
  final bool changedLocal;
  final int uploadedNotes;
  final int downloadedNotes;
  final int uploadedAssets;
  final int downloadedAssets;
  final int conflicts;
  final String? error;

  bool get ok => ran && error == null;
}

class SyncManifestEngine extends ChangeNotifier {
  SyncManifestEngine(this.db,
      {AttachmentStore? Function()? attachments,
      this.storeOverride,
      this.vault})
      : _attachments = attachments ?? (() => null);

  final AppDb db;
  final AttachmentStore? Function() _attachments;
  final RemoteStore? storeOverride;
  static RemoteStore? storeOverrideForTest;
  final ContentVault? vault;
  Future<void> Function()? onMaintenance;

  static const manifestFile = 'manifest.json';

  bool syncing = false;
  String? lastError;
  final Set<String> _staleBodyBusy = {};
  final Set<String> _assetRefetchBusy = {};
  int? lastSyncAt;
  int remoteNoteCount = 0;
  int remoteNotebookCount = 0;
  int pollMinutes = 0;
  bool lossProtect = true;
  Set<String> conflictIds = {};

  RemoteStore? _store;
  String? _storeFingerprint;
  Timer? _pollTimer;
  Future<SyncOutcome>? _inFlight;
  Future<SyncOutcome>? _followUp;
  bool _followUpRequested = false;
  int _backoffUntilMs = 0;
  bool _disposed = false;
  _CycleStats _stats = _CycleStats();

  static const Duration failureBackoff = Duration(seconds: 30);

  void Function(SyncOutcome outcome)? onOutcome;
  void Function()? onChanged;

  bool get inFailureBackoff => db.clock() < _backoffUntilMs;

  Future<void> init() async {
    conflictIds = await db.conflictNoteIds();
    lastSyncAt = int.tryParse(await db.getSetting(AppDb.syncLastAtKey) ?? '');
    final cachedRaw = await db.getSetting(AppDb.syncManifestCacheKey);
    if (cachedRaw != null) {
      try {
        final cached = SyncManifest.decode(cachedRaw);
        remoteNoteCount = cached.notes.length;
        remoteNotebookCount = cached.notebooks.length;
      } catch (err) {
        developer.log('skip, 缓存 manifest 解析失败计数保持零, err: $err');
      }
    }
    await reloadConfig();
    developer.log(
        'done, 同步引擎就绪, pollMinutes: $pollMinutes, conflicts: ${conflictIds.length}');
  }

  Future<RemoteStore?> buildStore() async {
    if (storeOverride != null) {
      return storeOverride;
    }
    if (storeOverrideForTest != null) {
      return storeOverrideForTest;
    }
    return _storeFromSettings(await db.allSettings());
  }

  RemoteStore? _storeFromSettings(Map<String, String> settings) {
    final protocol = settings[AppDb.syncProtocolKey] ?? AppDb.syncProtocolOff;
    if (protocol == AppDb.syncProtocolWebdav) {
      final url = (settings[AppDb.syncWebdavUrlKey] ?? '').trim();
      final user = settings[AppDb.syncWebdavUserKey] ?? '';
      if (url.isEmpty || user.isEmpty) {
        developer.log(
            'skip, WebDAV 配置不完整不建 store, urlEmpty: ${url.isEmpty}, userEmpty: ${user.isEmpty}');
        return null;
      }
      return WebdavStore(
        baseUrl: url,
        username: user,
        password: settings[AppDb.syncWebdavPassKey] ?? '',
        rootPath: WebdavStore.normalizeRoot(
            settings[AppDb.syncWebdavPathKey] ?? ''),
      );
    }
    if (protocol == AppDb.syncProtocolOss) {
      final endpoint = (settings[AppDb.syncOssEndpointKey] ?? '').trim();
      final bucket = (settings[AppDb.syncOssBucketKey] ?? '').trim();
      final ak = settings[AppDb.syncOssAkKey] ?? '';
      if (endpoint.isEmpty || bucket.isEmpty || ak.isEmpty) {
        developer.log(
            'skip, OSS 配置不完整不建 store, endpointEmpty: ${endpoint.isEmpty}, bucketEmpty: ${bucket.isEmpty}, akEmpty: ${ak.isEmpty}');
        return null;
      }
      return OssStore(
        endpoint: endpoint,
        bucket: bucket,
        accessKeyId: ak,
        accessKeySecret: settings[AppDb.syncOssSkKey] ?? '',
        prefix: OssStore.normalizePrefix(
            settings[AppDb.syncOssPrefixKey] ?? ''),
      );
    }
    return null;
  }

  Map<String, String> _childSyncSettings(
      Map<String, String> parent, String spaceId) {
    final child = <String, String>{};
    for (final key in const [
      AppDb.syncProtocolKey,
      AppDb.syncWebdavUrlKey,
      AppDb.syncWebdavUserKey,
      AppDb.syncWebdavPassKey,
      AppDb.syncWebdavPathKey,
      AppDb.syncOssEndpointKey,
      AppDb.syncOssBucketKey,
      AppDb.syncOssAkKey,
      AppDb.syncOssSkKey,
      AppDb.syncOssPrefixKey,
      AppDb.syncPollMinutesKey,
    ]) {
      final value = parent[key];
      if (value != null) {
        child[key] = value;
      }
    }
    final path = parent[AppDb.syncWebdavPathKey];
    if (path != null) {
      child[AppDb.syncWebdavPathKey] =
          '${WebdavStore.normalizeRoot(path)}/spaces/$spaceId';
    }
    final prefix = parent[AppDb.syncOssPrefixKey];
    if (prefix != null) {
      child[AppDb.syncOssPrefixKey] =
          '${OssStore.normalizePrefix(prefix)}/spaces/$spaceId';
    }
    return child;
  }

  Future<void> provisionPrivacySpace(PrivacySpaceRef ref) async {
    final parentSettings = await db.allSettings();
    final child = AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(ref.id)));
    try {
      final childLock =
          PasswordLock.parse(await child.getSetting(AppDb.appLockKey));
      if (childLock == null || ref.lock.updateAt > childLock.updateAt) {
        await child.setSetting(AppDb.appLockKey, ref.lock.encode());
      } else {
        developer.log(
            'skip, 子空间本地密码更新不回退, spaceId: ${ref.id}, childUpdateAt: ${childLock.updateAt}, refUpdateAt: ${ref.lock.updateAt}');
      }
      await child.setSetting(AppDb.spaceIdKey, ref.id);
      await child.setSetting(
          AppDb.spaceParentKey, parentSettings[AppDb.spaceIdKey] ?? '');
      for (final entry
          in _childSyncSettings(parentSettings, ref.id).entries) {
        await child.setSetting(entry.key, entry.value);
      }
      developer.log(
          'done, 隐私空间数据库已就绪, spaceId: ${ref.id}, parentSpaceId: ${parentSettings[AppDb.spaceIdKey] ?? ''}, protocol: ${parentSettings[AppDb.syncProtocolKey] ?? AppDb.syncProtocolOff}');
    } finally {
      await child.close();
    }
  }

  Future<void> destroyPrivacySpaceData(String spaceId) async {
    final parentSettings = await db.allSettings();
    final store =
        _storeFromSettings(_childSyncSettings(parentSettings, spaceId));
    if (store != null) {
      final read = await store.read(manifestFile);
      if (!read.missing && read.object != null) {
        final manifest = SyncManifest.decode(utf8.decode(read.object!.bytes));
        for (final id in manifest.notes.keys) {
          await store.remove(contentFileOf(id));
        }
        for (final assetId in manifest.assets) {
          await store.remove(assetFileOf(assetId));
        }
        await store.remove(manifestFile);
        developer.log(
            'done, 远端隐私空间数据已清理, spaceId: $spaceId, notes: ${manifest.notes.length}, assets: ${manifest.assets.length}');
      } else {
        developer.log('skip, 远端无隐私空间 manifest 只清本地, spaceId: $spaceId');
      }
    } else {
      developer.log('skip, 未配置同步远端只清本地空间, spaceId: $spaceId');
    }
    final child = AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(spaceId)));
    try {
      await child.wipeSpaceData();
    } finally {
      await child.close();
    }
    developer.log('done, 隐私空间本地数据已销毁, spaceId: $spaceId');
  }

  Future<void> syncLockMarkers() async {
    if (_disposed) {
      return;
    }
    final store = _store ?? await buildStore();
    if (_disposed || store == null) {
      developer.log('skip, 未配置同步远端锁屏直接用本地密码标记');
      return;
    }
    try {
      final cachedEtag = await db.getSetting(AppDb.syncManifestEtagKey);
      final read = await store.read(manifestFile,
          ifNoneMatch: cachedEtag == null || cachedEtag.isEmpty
              ? null
              : cachedEtag);
      if (read.missing) {
        developer.log('skip, 远端无 manifest 锁屏用本地密码标记');
        return;
      }
      final SyncManifest remote;
      if (read.notModified) {
        final cachedRaw = await db.getSetting(AppDb.syncManifestCacheKey);
        if (cachedRaw == null) {
          developer.log('skip, manifest 304 但无缓存用本地密码标记');
          return;
        }
        remote = SyncManifest.decode(cachedRaw);
      } else {
        remote = SyncManifest.decode(utf8.decode(read.object!.bytes));
      }
      await _adoptLockMarkers(
          _newerLock(
              PasswordLock.parse(await db.getSetting(AppDb.appLockKey)),
              remote.appLock == null
                  ? null
                  : PasswordLock.fromJson(remote.appLock!)),
          _newerPrivacy(
              PrivacySpaceRef.parse(
                  await db.getSetting(AppDb.privacySpaceKey)),
              remote.privacy == null
                  ? null
                  : PrivacySpaceRef.fromJson(remote.privacy!)));
      developer.log('done, 锁屏前密码标记已对齐远端');
    } catch (err) {
      developer.log('skip, 锁屏前拉取密码标记失败回退本地离线解锁, err: $err');
    }
  }

  PasswordLock? _newerLock(PasswordLock? local, PasswordLock? remote) {
    if (local == null) {
      return remote;
    }
    if (remote == null) {
      return local;
    }
    return remote.updateAt > local.updateAt ? remote : local;
  }

  PrivacySpaceRef? _newerPrivacy(
      PrivacySpaceRef? local, PrivacySpaceRef? remote) {
    if (local == null) {
      return remote;
    }
    if (remote == null) {
      return local;
    }
    return remote.lock.updateAt > local.lock.updateAt ? remote : local;
  }

  Future<void> _adoptLockMarkers(
      PasswordLock? appLock, PrivacySpaceRef? privacy) async {
    final desiredApp = appLock?.encode();
    if (desiredApp != await db.getSetting(AppDb.appLockKey)) {
      if (desiredApp == null) {
        await db.deleteSetting(AppDb.appLockKey);
      } else {
        await db.setSetting(AppDb.appLockKey, desiredApp);
      }
      _stats.changedLocal = true;
      developer.log(
          'done, App 密码标记已随远端更新, active: ${appLock?.active ?? false}, cleared: ${appLock?.cleared ?? false}');
    }
    final desiredPrivacy = privacy?.encode();
    if (desiredPrivacy == await db.getSetting(AppDb.privacySpaceKey)) {
      return;
    }
    if (desiredPrivacy == null) {
      await db.deleteSetting(AppDb.privacySpaceKey);
    } else {
      await db.setSetting(AppDb.privacySpaceKey, desiredPrivacy);
    }
    _stats.changedLocal = true;
    if (privacy != null && privacy.active) {
      await provisionPrivacySpace(privacy);
    }
    developer.log(
        'done, 隐私空间标记已随远端更新, active: ${privacy?.active ?? false}, spaceId: ${privacy?.id ?? ''}');
  }

  Future<void> reloadConfig() async {
    final raw = await db.getSetting(AppDb.syncPollMinutesKey);
    final parsed = int.tryParse(raw ?? '') ?? 0;
    if (raw != null && (parsed < 0 || parsed > AppDb.syncPollMinutesMax)) {
      developer.log(
          'skip, 轮询分钟数非法回退关闭, raw: $raw, max: ${AppDb.syncPollMinutesMax}');
    }
    pollMinutes = parsed < 0 || parsed > AppDb.syncPollMinutesMax ? 0 : parsed;
    final protectRaw = await db.getSetting(AppDb.syncLossProtectKey);
    lossProtect = protectRaw != '0';
    if (!lossProtect) {
      developer.log('skip, 远端丢失保护已被用户关闭, syncLossProtect: $protectRaw');
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    if (pollMinutes > 0) {
      _pollTimer = Timer.periodic(Duration(minutes: pollMinutes), (_) {
        developer.log('hit, 定时轮询触发同步, pollMinutes: $pollMinutes');
        requestSync('poll', force: true);
      });
      developer.log('done, 定时轮询已启动, pollMinutes: $pollMinutes');
    } else {
      developer.log('skip, 定时轮询关闭, pollMinutes: 0');
    }
    _store = await buildStore();
    _storeFingerprint = await _fingerprint();
    _safeNotify();
  }

  Future<String> _fingerprint() async {
    const keys = [
      AppDb.syncProtocolKey,
      AppDb.syncWebdavUrlKey,
      AppDb.syncWebdavUserKey,
      AppDb.syncWebdavPassKey,
      AppDb.syncWebdavPathKey,
      AppDb.syncOssEndpointKey,
      AppDb.syncOssBucketKey,
      AppDb.syncOssAkKey,
      AppDb.syncOssSkKey,
      AppDb.syncOssPrefixKey,
    ];
    final values = [for (final key in keys) await db.getSetting(key) ?? ''];
    return values.join('|');
  }

  Future<SyncOutcome> requestSync(String reason, {bool force = false}) {
    if (_disposed) {
      return Future.value(const SyncOutcome(ran: false));
    }
    if (!force && inFailureBackoff) {
      developer.log(
          'skip, 同步失败退避期内写操作只落本地不发起同步, reason: $reason, remainingMs: ${_backoffUntilMs - db.clock()}');
      return Future.value(const SyncOutcome(ran: false));
    }
    if (_inFlight != null) {
      developer.log('hit, 同步进行中合并为一次补跑, reason: $reason');
      _followUpRequested = true;
      return _followUp ??= _runFollowUp();
    }
    return _startRound(reason);
  }

  Future<SyncOutcome> _startRound(String reason) {
    final future = _run(reason);
    _inFlight = future;
    unawaited(future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }));
    return future;
  }

  Future<SyncOutcome> _runFollowUp() async {
    while (_inFlight != null) {
      try {
        await _inFlight;
      } catch (_) {
        // 本轮结果由 outcome 携带, 等待方只需它结束
      }
      if (_disposed) {
        _followUp = null;
        _followUpRequested = false;
        return const SyncOutcome(ran: false);
      }
    }
    _followUp = null;
    final requested = _followUpRequested;
    _followUpRequested = false;
    if (!requested || _disposed) {
      return const SyncOutcome(ran: false);
    }
    if (inFailureBackoff) {
      developer.log(
          'skip, 补跑落入失败退避期取消, remainingMs: ${_backoffUntilMs - db.clock()}');
      return const SyncOutcome(ran: false);
    }
    return _startRound('coalesced');
  }

  void _ensureAlive() {
    if (_disposed) {
      throw const SyncAbort();
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
      onChanged?.call();
    }
  }

  Future<String> storeFingerprint() => _fingerprint();

  Future<RemoteStore?> storeForSpace(String spaceId) async =>
      _storeFromSettings(_childSyncSettings(await db.allSettings(), spaceId));

  PasswordLock? newerLock(PasswordLock? local, PasswordLock? remote) =>
      _newerLock(local, remote);

  PrivacySpaceRef? newerPrivacy(
          PrivacySpaceRef? local, PrivacySpaceRef? remote) =>
      _newerPrivacy(local, remote);

  Future<void> adoptLockMarkers(
          PasswordLock? appLock, PrivacySpaceRef? privacy) =>
      _adoptLockMarkers(appLock, privacy);

  Future<String> deviceName() => _deviceName();

  Future<String?> readContent(RemoteStore store, String noteId) =>
      _readContent(store, noteId);

  SegRecord notebookRecord(
          Notebook notebook, String deviceId, String deviceName) =>
      SegRecord(
        table: AppDb.syncKindNotebook,
        id: notebook.id,
        deleted: false,
        updatedAt: notebook.updateAt,
        deviceId: deviceId,
        payload: _localNotebookJson(notebook, deviceId, deviceName),
      );

  Future<SegRecord> noteRecord(
      Note note, String deviceId, String deviceName) async {
    final refs =
        AppDb.assetKeysOf(note.content, note.assetRefs).toList()..sort();
    return SegRecord(
      table: AppDb.syncKindNote,
      id: note.id,
      deleted: false,
      updatedAt: note.updateAt,
      deviceId: deviceId,
      payload: {
        ..._localNoteJson(note, refs, deviceId, deviceName),
        'content': note.content,
      },
    );
  }

  Future<SegRecord?> pushableNoteRecord(SegRecord record) async {
    final state = await db.syncStateOf(record.key);
    if (state == null) {
      return record;
    }
    final base = SegRecord.fromJson(
        (jsonDecode(state.baseJson) as Map).cast<String, dynamic>());
    final refs =
        [for (final id in (record.payload['assets'] as List? ?? const [])) id as String];
    final content = record.payload['content'] as String? ?? '';
    final metaEqual = base.payload['content'] == content &&
        _samePayload(_stripLocalOnly(base.payload),
            _stripLocalOnly(record.payload));
    if (!metaEqual) {
      return record;
    }
    final attachments = _attachments();
    for (final assetId in refs) {
      if (!assetId.startsWith(AttachmentStore.encPrefix)) {
        continue;
      }
      final scope = ContentVault.scopeOfAssetKey(assetId);
      final bytes = await attachments?.readKey(assetId);
      if (scope == null || bytes == null || vault == null) {
        continue;
      }
      if (await vault!.decryptBytesNewest(scope, bytes) == null) {
        developer.log(
            'hit, 加密附件为旧盐密文触发笔记重推换盐, noteId: ${record.id}, assetId: $assetId');
        return record;
      }
    }
    return null;
  }

  Future<bool> canUploadEncryptedAsset(String assetId) async {
    final scope = ContentVault.scopeOfAssetKey(assetId);
    final lock = scope == null ? null : await vault?.lockForScope(scope);
    if (scope == null ||
        vault == null ||
        lock == null ||
        !vault!.canSeal(scope, lock)) {
      developer.log(
          'skip, 缓存密钥盐与当前锁不匹配不推送加密附件, assetId: $assetId');
      return false;
    }
    final bytes = await _attachments()?.readKey(assetId);
    if (bytes == null || await vault!.decryptBytesNewest(scope, bytes) == null) {
      developer.log('skip, 本地加密附件为旧盐密文不推送, assetId: $assetId');
      return false;
    }
    return true;
  }

  Future<List<SegRecord>> metaRecords(String deviceId) async {
    final settings = await db.allSettings();
    final records = <SegRecord>[];
    final appLock = PasswordLock.parse(settings[AppDb.appLockKey]);
    if (appLock != null) {
      records.add(SegRecord(
        table: AppDb.syncKindAppLock,
        id: 'app',
        deleted: false,
        updatedAt: appLock.updateAt,
        deviceId: deviceId,
        payload: appLock.toJson(),
      ));
    }
    final privacy = PrivacySpaceRef.parse(settings[AppDb.privacySpaceKey]);
    if (privacy != null) {
      records.add(SegRecord(
        table: AppDb.syncKindPrivacy,
        id: 'privacy',
        deleted: false,
        updatedAt: privacy.lock.updateAt,
        deviceId: deviceId,
        payload: privacy.toJson(),
      ));
    }
    final scopeRaw = settings[AppDb.searchScopeKey];
    if (scopeRaw != null) {
      var scopeTs =
          int.tryParse(settings[AppDb.searchScopeUpdateAtKey] ?? '') ?? 0;
      if (scopeTs == 0) {
        scopeTs = db.clock();
        await db.setSetting(AppDb.searchScopeUpdateAtKey, '$scopeTs');
        developer.log('done, 本地搜索范围首次同步补时间戳, updateAt: $scopeTs');
      }
      final ids = scopeRaw.split(',').where((id) => id.isNotEmpty).toList()
        ..sort();
      records.add(SegRecord(
        table: AppDb.syncKindSearchScope,
        id: 'scope',
        deleted: false,
        updatedAt: scopeTs,
        deviceId: deviceId,
        payload: {'ids': ids},
      ));
    }
    final excludeTs = <String, int>{};
    final excludeIds = <String, List<String>>{};
    settings.forEach((key, value) {
      if (key.startsWith(AppDb.searchExcludeNotesPrefix)) {
        final id = key.substring(AppDb.searchExcludeNotesPrefix.length);
        final ids = value.split(',').where((e) => e.isNotEmpty).toList()..sort();
        if (ids.isNotEmpty) {
          excludeIds[id] = ids;
        }
      } else if (key.startsWith(AppDb.searchExcludeUpdateAtPrefix)) {
        final id = key.substring(AppDb.searchExcludeUpdateAtPrefix.length);
        excludeTs[id] = int.tryParse(value) ?? 0;
      }
    });
    for (final id in {...excludeIds.keys, ...excludeTs.keys}) {
      var ts = excludeTs[id];
      if (ts == null) {
        ts = db.clock();
        await db.setSetting(
            '${AppDb.searchExcludeUpdateAtPrefix}$id', '$ts');
        developer.log('done, 本地搜索排除首次同步补时间戳, notebookId: $id, updateAt: $ts');
      }
      records.add(SegRecord(
        table: AppDb.syncKindSearchExclude,
        id: id,
        deleted: false,
        updatedAt: ts,
        deviceId: deviceId,
        payload: {'ids': excludeIds[id] ?? const <String>[]},
      ));
    }
    return records;
  }

  Future<SyncOutcome> _run(String reason) async {
    var outcome = const SyncOutcome(ran: true);
    var started = false;
    try {
      _ensureAlive();
      if (_store == null) {
        developer.log('skip, 未配置同步远端不执行, reason: $reason');
        return const SyncOutcome(ran: false);
      }
      final fingerprint = await _fingerprint();
      _ensureAlive();
      if (fingerprint != _storeFingerprint) {
        _store = await buildStore();
        _storeFingerprint = fingerprint;
      }
      final store = _store;
      if (store == null) {
        developer.log('skip, 同步配置已失效不执行, reason: $reason');
        return const SyncOutcome(ran: false);
      }
      syncing = true;
      started = true;
      lastError = null;
      _stats = _CycleStats();
      _safeNotify();
      developer.log('recv, 同步开始, reason: $reason, remote: ${store.describe}');
      if (!reason.startsWith('afterWrite:')) {
        await db.purgeExpired();
        final attachments = _attachments();
        if (attachments != null) {
          await attachments.purgeUnreferenced(await db.allAttachmentRefs());
        }
        final maintenance = onMaintenance;
        if (maintenance != null) {
          await maintenance();
        }
        _ensureAlive();
      }
      await _syncOnce(store);
      _ensureAlive();
      lastSyncAt = db.clock();
      _backoffUntilMs = 0;
      await db.setSetting(AppDb.syncLastAtKey, '$lastSyncAt');
      outcome = SyncOutcome(
        ran: true,
        changedLocal: _stats.changedLocal,
        uploadedNotes: _stats.uploadedNotes,
        downloadedNotes: _stats.downloadedNotes,
        uploadedAssets: _stats.uploadedAssets,
        downloadedAssets: _stats.downloadedAssets,
        conflicts: (await db.conflictNoteIds()).length,
      );
      developer.log(
          'done, 同步完成, reason: $reason, changedLocal: ${outcome.changedLocal}, uploadedNotes: ${outcome.uploadedNotes}, downloadedNotes: ${outcome.downloadedNotes}, uploadedAssets: ${outcome.uploadedAssets}, downloadedAssets: ${outcome.downloadedAssets}, conflicts: ${outcome.conflicts}');
    } on SyncAbort {
      developer.log('skip, 引擎已释放中止本轮同步, reason: $reason');
      outcome = const SyncOutcome(ran: false);
    } catch (err) {
      lastError = '$err';
      _backoffUntilMs = db.clock() + failureBackoff.inMilliseconds;
      outcome = SyncOutcome(ran: true, error: '$err');
      developer.log(
          'fail, 同步失败本地数据保持不动进入退避, reason: $reason, backoffMs: ${failureBackoff.inMilliseconds}, err: $err');
      AppLog.write('fail, 同步失败本地数据保持不动, reason: $reason, err: $err');
    } finally {
      if (started) {
        syncing = false;
        if (!_disposed) {
          try {
            conflictIds = await db.conflictNoteIds();
          } catch (err) {
            developer.log('skip, 收尾读取冲突失败忽略, err: $err');
          }
        }
        _safeNotify();
        onOutcome?.call(outcome);
      }
    }
    return outcome;
  }

  Future<void> _syncOnce(RemoteStore store) async {
    final cachedRaw = await db.getSetting(AppDb.syncManifestCacheKey);
    final cachedEtag = await db.getSetting(AppDb.syncManifestEtagKey);
    _ensureAlive();
    final read = await store.read(manifestFile,
        ifNoneMatch: cachedRaw != null ? cachedEtag : null);
    SyncManifest remote;
    String? remoteRaw;
    String? remoteEtag;
    if (read.missing) {
      developer.log('hit, 远端无 manifest 视为首次同步只上传不删除');
      remote = SyncManifest();
    } else if (read.notModified) {
      remote = SyncManifest.decode(cachedRaw!);
      remoteRaw = cachedRaw;
      remoteEtag = cachedEtag;
      developer.log('hit, manifest 未变更走 304 零正文流量');
    } else {
      remoteRaw = utf8.decode(read.object!.bytes);
      remoteEtag = read.object!.etag;
      remote = SyncManifest.decode(remoteRaw);
    }
    await _pull(store, remote);
    final pushed = await _push(store, remote, remoteRaw);
    if (pushed != null) {
      await db.setSetting(AppDb.syncManifestCacheKey, pushed.raw);
      await db.setSetting(AppDb.syncManifestEtagKey, pushed.etag ?? '');
    } else if (remoteRaw != null) {
      await db.setSetting(AppDb.syncManifestCacheKey, remoteRaw);
      await db.setSetting(AppDb.syncManifestEtagKey, remoteEtag ?? '');
    }
    final shown = pushed != null ? SyncManifest.decode(pushed.raw) : remote;
    remoteNoteCount = shown.notes.length;
    remoteNotebookCount = shown.notebooks.length;
  }

  Map<String, dynamic> _decode(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;

  Map<String, dynamic> _stripLocalOnly(Map<String, dynamic> json) =>
      Map<String, dynamic>.from(json)
        ..remove('content')
        ..remove('assetHashes');

  Future<Map<String, String>> _localEncHashes(Iterable<String> refs) async {
    final store = _attachments();
    if (store == null) {
      return {};
    }
    final blocks = <String, Uint8List>{};
    for (final id in refs) {
      if (!id.startsWith(AttachmentStore.encPrefix)) {
        continue;
      }
      final bytes = await store.readKey(id);
      if (bytes != null) {
        blocks[id] = bytes;
      }
    }
    return AttachmentStore.contentHashesAsync(blocks);
  }

  Map<String, dynamic> _stripVolatile(Map<String, dynamic> json) =>
      Map<String, dynamic>.from(json)
        ..remove('deviceId')
        ..remove('deviceName');

  bool _samePayload(Map<String, dynamic> a, Map<String, dynamic> b) =>
      jsonEncode(_stripVolatile(a)) == jsonEncode(_stripVolatile(b));

  Map<String, dynamic> _localNotebookJson(
          Notebook notebook, String deviceId, String deviceName) =>
      {
        'id': notebook.id,
        'name': notebook.name,
        'color': notebook.color,
        if (notebook.sortKey != null) 'sortKey': notebook.sortKey,
        if (notebook.lock != null) 'lock': notebook.lock,
        'createAt': notebook.createAt,
        'updateAt': notebook.updateAt,
        'deviceId': deviceId,
        'deviceName': deviceName,
      };

  Map<String, dynamic> _localNoteJson(Note note, List<String> assets,
          String deviceId, String deviceName) =>
      {
        'id': note.id,
        'notebookId': note.notebookId,
        'title': note.title,
        if (note.sortKey != null) 'sortKey': note.sortKey,
        if (note.lock != null) 'lock': note.lock,
        if (note.format != 'markdown') 'format': note.format,
        'createAt': note.createAt,
        'updateAt': note.updateAt,
        if (note.deletedAt != null) 'deletedAt': note.deletedAt,
        'deviceId': deviceId,
        'deviceName': deviceName,
        if (assets.isNotEmpty) 'assets': assets,
      };

  Future<void> _pull(RemoteStore store, SyncManifest remote) async {
    final states = await db.syncStateMap();
    final resealedNotebooks = <String>{};
    final localNotes = {
      for (final note in await db.listAllNotes()) note.id: note,
    };
    final localNotebooks = {
      for (final notebook in await db.listNotebooks()) notebook.id: notebook,
    };
    if (remote.isEmpty &&
        states.isNotEmpty &&
        (localNotes.isNotEmpty || localNotebooks.isNotEmpty)) {
      developer.log(
          'skip, 远端 manifest 为空但本地有数据, 保护本地绝不删除只走推送重建, noteCount: ${localNotes.length}, notebookCount: ${localNotebooks.length}');
      return;
    }
    final localTombstones = {
      for (final tomb in await db.listTombstones()) tomb.id: tomb,
    };
    final deviceId = await db.deviceId();
    final deviceName = await _deviceName();

    for (final tomb in remote.tombstones.values) {
      _ensureAlive();
      if (tomb.kind != AppDb.syncKindNote &&
          tomb.kind != AppDb.syncKindNotebook) {
        developer.log('skip, 未知墓碑类型忽略, id: ${tomb.id}, kind: ${tomb.kind}');
        continue;
      }
      final state = states[tomb.id];
      if (tomb.kind == AppDb.syncKindNote) {
        final local = localNotes[tomb.id];
        if (local != null) {
          final base = state == null ? null : _decode(state.baseJson);
          final localChangedSinceBase =
              base == null || local.updateAt > (base['updateAt'] as int);
          if (localChangedSinceBase) {
            developer.log(
                'hit, 远端已删但本地基线后有改动按本地优先复活, noteId: ${tomb.id}, localUpdateAt: ${local.updateAt}, remoteDeletedAt: ${tomb.deletedAt}');
            await db.removeTombstone(tomb.id);
            continue;
          }
          await db.applyRemoteHardDeleteNote(tomb.id);
          await db.addTombstoneAt(tomb.id, tomb.kind, tomb.deletedAt);
          localNotes.remove(tomb.id);
          _stats.changedLocal = true;
          continue;
        }
      } else {
        final local = localNotebooks[tomb.id];
        if (local != null) {
          final notesInside =
              localNotes.values.where((n) => n.notebookId == tomb.id).length;
          final base = state == null ? null : _decode(state.baseJson);
          final localChangedSinceBase =
              base == null || local.updateAt > (base['updateAt'] as int);
          if (localChangedSinceBase || notesInside > 0) {
            developer.log(
                'hit, 远端已删笔记本但本地有改动或非空按本地优先保留, notebookId: ${tomb.id}, notesInside: $notesInside');
            await db.removeTombstone(tomb.id);
            continue;
          }
          await db.applyRemoteHardDeleteNotebook(tomb.id);
          await db.addTombstoneAt(tomb.id, tomb.kind, tomb.deletedAt);
          localNotebooks.remove(tomb.id);
          _stats.changedLocal = true;
          continue;
        }
      }
      final localTomb = localTombstones[tomb.id];
      if (localTomb == null || localTomb.deletedAt < tomb.deletedAt) {
        await db.addTombstoneAt(tomb.id, tomb.kind, tomb.deletedAt);
        localTombstones[tomb.id] =
            Tombstone(id: tomb.id, kind: tomb.kind, deletedAt: tomb.deletedAt);
        _stats.changedLocal = true;
      }
    }

    for (final entry in remote.notebooks.values) {
      _ensureAlive();
      if (remote.tombstones.containsKey(entry.id)) {
        continue;
      }
      final local = localNotebooks[entry.id];
      final localTomb = localTombstones[entry.id];
      final state = states[entry.id];
      final remoteJson = entry.toJson();
      if (localTomb != null && localTomb.deletedAt >= entry.updateAt) {
        continue;
      }
      if (local == null) {
        await db.applyRemoteNotebook(entry.id, entry.name, entry.color,
            entry.sortKey, entry.createAt, entry.updateAt,
            lock: entry.lock);
        await db.setSyncState(entry.id, AppDb.syncKindNotebook, remoteJson);
        if (localTomb != null) {
          await db.removeTombstone(entry.id);
        }
        _stats.changedLocal = true;
        continue;
      }
      final localJson = _localNotebookJson(local, deviceId, deviceName);
      if (_samePayload(localJson, remoteJson)) {
        if (state == null ||
            !_samePayload(_decode(state.baseJson), localJson)) {
          await db.setSyncState(entry.id, AppDb.syncKindNotebook, localJson);
        }
        continue;
      }
      final base = state == null ? null : _decode(state.baseJson);
      final localChanged = base == null || !_samePayload(base, localJson);
      final remoteChanged = base == null || !_samePayload(base, remoteJson);
      if (localChanged && !remoteChanged) {
        continue;
      }
      if (!localChanged ||
          (remoteChanged && entry.updateAt > local.updateAt)) {
        final oldSalt = PasswordLock.parse(local.lock)?.salt;
        final newSalt = PasswordLock.parse(entry.lock)?.salt;
        if (oldSalt != null && newSalt != null && oldSalt != newSalt) {
          resealedNotebooks.add(entry.id);
          developer.log(
              'hit, 笔记本锁盐变更本轮强制比对笔记密文, notebookId: ${entry.id}');
        }
        await db.applyRemoteNotebook(entry.id, entry.name, entry.color,
            entry.sortKey, entry.createAt, entry.updateAt,
            lock: entry.lock);
        await db.setSyncState(entry.id, AppDb.syncKindNotebook, remoteJson);
        _stats.changedLocal = true;
        developer.log(
            'done, 笔记本拉取远端, notebookId: ${entry.id}, localChanged: $localChanged, remoteUpdateAt: ${entry.updateAt}');
        continue;
      }
      developer.log(
          'hit, 笔记本双端改动本地更新时间不早于远端保留本地待推送, notebookId: ${entry.id}, localUpdateAt: ${local.updateAt}, remoteUpdateAt: ${entry.updateAt}');
    }

    for (final entry in remote.notes.values) {
      _ensureAlive();
      if (remote.tombstones.containsKey(entry.id)) {
        continue;
      }
      if (!remote.notebooks.containsKey(entry.notebookId) &&
          !localNotebooks.containsKey(entry.notebookId)) {
        developer.log(
            'skip, 远端笔记的笔记本缺失本轮不拉取, noteId: ${entry.id}, notebookId: ${entry.notebookId}');
        continue;
      }
      final local = localNotes[entry.id];
      final localTomb = localTombstones[entry.id];
      final state = states[entry.id];
      final base = state == null ? null : _decode(state.baseJson);
      final remoteMeta = entry.toJson();
      if (localTomb != null && localTomb.deletedAt >= entry.updateAt) {
        continue;
      }
      if (local == null) {
        final content = await _readContent(store, entry.id);
        if (content == null) {
          developer.log(
              'skip, 远端正文缺失本轮不拉取该笔记, noteId: ${entry.id}');
          continue;
        }
        await _downloadAssets(store, remote, entry.assets);
        await db.applyRemoteNote(entry.id, entry.notebookId, entry.title,
            content, entry.sortKey, entry.createAt, entry.updateAt,
            entry.deletedAt,
            lock: entry.lock,
            format: entry.format,
            assetRefs: AppDb.encodeAssetKeys(entry.assets));
        final newHashes = await _localEncHashes(entry.assets);
        await db.setSyncState(entry.id, AppDb.syncKindNote, {
          ...remoteMeta,
          'content': content,
          if (newHashes.isNotEmpty) 'assetHashes': newHashes,
        });
        if (localTomb != null) {
          await db.removeTombstone(entry.id);
        }
        _stats.changedLocal = true;
        _stats.downloadedNotes++;
        continue;
      }
      final localRefs =
          AppDb.assetKeysOf(local.content, local.assetRefs).toList()..sort();
      final localMeta = _localNoteJson(local, localRefs, deviceId, deviceName);
      final fullLocal = {...localMeta, 'content': local.content};
      final baseMeta = base == null ? null : _stripLocalOnly(base);
      final deviceDiverged = base != null &&
          (base['deviceId'] != remoteMeta['deviceId'] ||
              resealedNotebooks.contains(entry.notebookId) ||
              PasswordLock.parse(base['lock'] as String?)?.salt !=
                  PasswordLock.parse(remoteMeta['lock'] as String?)?.salt);
      if (base != null &&
          _samePayload(baseMeta!, remoteMeta) &&
          local.content == base['content'] &&
          !deviceDiverged) {
        continue;
      }
      final fetchedContent = await _readContent(store, entry.id);
      if (fetchedContent == null && lossProtect) {
        developer.log(
            'skip, 远端正文缺失保护开启不触碰本地笔记, noteId: ${entry.id}, localLength: ${local.content.length}');
        continue;
      }
      final remoteContent = fetchedContent ?? '';
      final fullRemote = {...remoteMeta, 'content': remoteContent};
      if (local.content == remoteContent &&
          _samePayload(localMeta, remoteMeta)) {
        final equalHashes = await _localEncHashes(localRefs);
        await db.setSyncState(entry.id, AppDb.syncKindNote, {
          ...fullRemote,
          if (equalHashes.isNotEmpty) 'assetHashes': equalHashes,
        });
        continue;
      }
      final localChanged = base == null || !_samePayload(base, fullLocal);
      final remoteChanged = base == null ||
          !_samePayload(baseMeta!, remoteMeta) ||
          remoteContent != base['content'];
      if (localChanged && !remoteChanged) {
        continue;
      }
      if (!localChanged) {
        await _downloadAssets(store, remote, entry.assets);
        await db.applyRemoteNote(entry.id, entry.notebookId, entry.title,
            remoteContent, entry.sortKey, entry.createAt, entry.updateAt,
            entry.deletedAt,
            lock: entry.lock,
            format: entry.format,
            assetRefs: AppDb.encodeAssetKeys(entry.assets));
        final adoptHashes = await _localEncHashes(entry.assets);
        await db.setSyncState(entry.id, AppDb.syncKindNote, {
          ...fullRemote,
          if (adoptHashes.isNotEmpty) 'assetHashes': adoptHashes,
        });
        _stats.changedLocal = true;
        _stats.downloadedNotes++;
        developer.log('done, 笔记拉取远端更新, noteId: ${entry.id}');
        continue;
      }
      var baseText = base?['content'] as String? ?? '';
      var localText = local.content;
      var remoteText = remoteContent;
      String? mergeScope;
      if (ContentCipher.isEncrypted(baseText) ||
          ContentCipher.isEncrypted(localText) ||
          ContentCipher.isEncrypted(remoteText)) {
        final basePlain = await vault?.plainOfAsync(baseText);
        final localPlain = await vault?.plainOfAsync(localText);
        final remotePlain = await vault?.plainOfAsync(remoteText);
        if (basePlain == null || localPlain == null || remotePlain == null) {
          await db.setConflict(entry.id, {
            'remoteMeta': remoteMeta,
            'remoteContent': remoteContent,
            'localUpdateAt': local.updateAt,
            'segments': [
              {'conflict': true, 'local': localText, 'remote': remoteText},
            ],
          });
          await _downloadAssets(store, remote, entry.assets);
          _stats.changedLocal = true;
          developer.log(
              'hit, 加密笔记缺密钥无法合并保留两份待解锁裁决, noteId: ${entry.id}');
          continue;
        }
        baseText = basePlain;
        localText = localPlain;
        remoteText = remotePlain;
        mergeScope = ContentCipher.scopeOf(local.content) ??
            ContentCipher.scopeOf(remoteContent);
      }
      final merge = await diff3MergeAsync(baseText, localText, remoteText);
      final resolvedMeta =
          entry.updateAt >= local.updateAt ? remoteMeta : localMeta;
      if (!merge.hasConflict) {
        var merged = merge.autoMerged;
        var mergedRefs =
            AppDb.encodeAssetKeys(AttachmentStore.referencedIds(merged));
        if (mergeScope != null &&
            vault != null &&
            await vault!.canSealScope(mergeScope)) {
          await vault!.ensureEncryptedAssets(
              mergeScope, AttachmentStore.referencedIds(merged));
          merged = await vault!.sealContentAsync(merged, mergeScope);
          mergedRefs = vault!.assetKeysFor(mergeScope, merge.autoMerged);
        } else if (mergeScope != null) {
          developer.log(
              'skip, 缓存密钥盐与当前锁不匹配不做合并密封, noteId: ${entry.id}, scope: $mergeScope');
        }
        await _downloadAssets(store, remote, entry.assets);
        final mergedUpdateAt = db.clock();
        await db.applyRemoteNote(
            entry.id,
            resolvedMeta['notebookId'] as String,
            resolvedMeta['title'] as String,
            merged,
            resolvedMeta['sortKey'] as int?,
            local.createAt,
            mergedUpdateAt,
            resolvedMeta['deletedAt'] as int?,
            lock: resolvedMeta['lock'] as String?,
            format: resolvedMeta['format'] as String? ?? 'markdown',
            assetRefs: mergedRefs);
        final mergedJson = {
          ...resolvedMeta,
          'updateAt': mergedUpdateAt,
          'content': merged,
        }..remove('assets');
        if (mergedRefs.isNotEmpty) {
          mergedJson['assets'] = mergedRefs.split(',');
        }
        if (base?['assetHashes'] != null) {
          mergedJson['assetHashes'] = base!['assetHashes'];
        }
        await db.setSyncState(entry.id, AppDb.syncKindNote, mergedJson);
        _stats.changedLocal = true;
        developer.log(
            'done, 笔记双端改动 diff3 自动合并成功待推送, noteId: ${entry.id}, mergedLength: ${merged.length}');
        continue;
      }
      await db.setConflict(entry.id, {
        'remoteMeta': remoteMeta,
        'remoteContent': remoteContent,
        'localUpdateAt': local.updateAt,
        'segments': [
          for (final segment in merge.segments)
            segment.isConflict
                ? {
                    'conflict': true,
                    'local': segment.local,
                    'remote': segment.remote,
                  }
                : {'conflict': false, 'text': segment.text},
        ],
      });
      await _downloadAssets(store, remote, entry.assets);
      _stats.changedLocal = true;
      developer.log(
          'hit, 笔记双端改动存在冲突块进入裁决面板, noteId: ${entry.id}, conflictCount: ${merge.conflictCount}');
    }

    final mergedApp = _newerLock(
        PasswordLock.parse(await db.getSetting(AppDb.appLockKey)),
        remote.appLock == null
            ? null
            : PasswordLock.fromJson(remote.appLock!));
    final mergedPrivacy = _newerPrivacy(
        PrivacySpaceRef.parse(await db.getSetting(AppDb.privacySpaceKey)),
        remote.privacy == null
            ? null
            : PrivacySpaceRef.fromJson(remote.privacy!));
    await _adoptLockMarkers(mergedApp, mergedPrivacy);
    await _mergeSearchSelection(remote);
  }

  Future<_SearchSelectionMerge> _mergeSearchSelection(
      SyncManifest remote) async {
    final settings = await db.allSettings();
    final liveNotebooks = {
      for (final notebook in await db.listNotebooks()) notebook.id,
      ...remote.notebooks.keys,
    };
    final deadNotes = <String>{};
    for (final tomb in await db.listTombstones()) {
      if (tomb.kind == AppDb.syncKindNotebook) {
        liveNotebooks.remove(tomb.id);
      }
      if (tomb.kind == AppDb.syncKindNote) {
        deadNotes.add(tomb.id);
      }
    }
    remote.tombstones.forEach((id, tomb) {
      if (tomb.kind == AppDb.syncKindNotebook) {
        liveNotebooks.remove(id);
      }
      if (tomb.kind == AppDb.syncKindNote) {
        deadNotes.add(id);
      }
    });

    Set<String>? localScope;
    var localScopeTs = 0;
    final rawScope = settings[AppDb.searchScopeKey];
    if (rawScope != null) {
      localScope = rawScope.split(',').where((id) => id.isNotEmpty).toSet();
      final rawTs = settings[AppDb.searchScopeUpdateAtKey];
      if (rawTs == null) {
        localScopeTs = db.clock();
        await db.setSetting(AppDb.searchScopeUpdateAtKey, '$localScopeTs');
        developer
            .log('done, 本地搜索范围首次同步补时间戳, updateAt: $localScopeTs');
      } else {
        localScopeTs = int.tryParse(rawTs) ?? 0;
      }
    }
    Set<String>? mergedScope;
    var mergedScopeTs = 0;
    if (remote.searchScope != null &&
        (localScope == null ||
            remote.searchScopeUpdateAt > localScopeTs)) {
      mergedScope = remote.searchScope;
      mergedScopeTs = remote.searchScopeUpdateAt;
      final desired = mergedScope!.join(',');
      if (desired != rawScope) {
        await db.setSetting(AppDb.searchScopeKey, desired);
        _stats.changedLocal = true;
        developer.log(
            'done, 搜索范围已随远端更新, count: ${mergedScope.length}, updateAt: $mergedScopeTs');
      }
      if (settings[AppDb.searchScopeUpdateAtKey] != '$mergedScopeTs') {
        await db.setSetting(AppDb.searchScopeUpdateAtKey, '$mergedScopeTs');
      }
    } else if (localScope != null) {
      mergedScope = localScope;
      mergedScopeTs = localScopeTs;
    }

    final localExclusions = <String, Set<String>>{};
    final localExclusionTs = <String, int>{};
    settings.forEach((key, value) {
      if (key.startsWith(AppDb.searchExcludeNotesPrefix)) {
        final id = key.substring(AppDb.searchExcludeNotesPrefix.length);
        final ids = value.split(',').where((e) => e.isNotEmpty).toSet();
        if (ids.isNotEmpty) {
          localExclusions[id] = ids;
        }
      } else if (key.startsWith(AppDb.searchExcludeUpdateAtPrefix)) {
        final id = key.substring(AppDb.searchExcludeUpdateAtPrefix.length);
        localExclusionTs[id] = int.tryParse(value) ?? 0;
      }
    });
    final selectionIds = {
      ...localExclusions.keys,
      ...localExclusionTs.keys,
      ...remote.searchNoteExclusions.keys,
    };
    final mergedSelections = <String, RemoteSearchSelection>{};
    for (final id in selectionIds) {
      _ensureAlive();
      final localIds = localExclusions[id];
      var localTs = localExclusionTs[id];
      final remoteEntry = remote.searchNoteExclusions[id];
      if (!liveNotebooks.contains(id)) {
        if (localIds != null || localTs != null) {
          await db.deleteSetting('${AppDb.searchExcludeNotesPrefix}$id');
          await db.deleteSetting('${AppDb.searchExcludeUpdateAtPrefix}$id');
          _stats.changedLocal = true;
          developer.log('done, 笔记本已删除清理本地搜索排除记录, notebookId: $id');
        }
        continue;
      }
      if (localIds != null && localTs == null) {
        localTs = db.clock();
        await db.setSetting(
            '${AppDb.searchExcludeUpdateAtPrefix}$id', '$localTs');
        developer.log(
            'done, 本地搜索排除首次同步补时间戳, notebookId: $id, updateAt: $localTs');
      }
      final localHas = localIds != null || localTs != null;
      final remoteWins = remoteEntry != null &&
          (!localHas || remoteEntry.updateAt > (localTs ?? 0));
      RemoteSearchSelection winner;
      if (remoteWins) {
        winner = remoteEntry;
      } else {
        if (!localHas) {
          continue;
        }
        winner = RemoteSearchSelection(
            notebookId: id,
            excludedNotes: localIds ?? const {},
            updateAt: localTs ?? 0);
      }
      final pruned = winner.excludedNotes.difference(deadNotes);
      if (pruned.length != winner.excludedNotes.length) {
        developer.log(
            'done, 搜索排除清理已删笔记, notebookId: $id, removed: ${winner.excludedNotes.length - pruned.length}');
        winner = RemoteSearchSelection(
            notebookId: id,
            excludedNotes: pruned,
            updateAt: winner.updateAt);
      }
      final desired = winner.excludedNotes.isEmpty
          ? null
          : (winner.excludedNotes.toList()..sort()).join(',');
      final current =
          localIds == null ? null : (localIds.toList()..sort()).join(',');
      if (desired != current) {
        if (desired == null) {
          await db.deleteSetting('${AppDb.searchExcludeNotesPrefix}$id');
        } else {
          await db.setSetting('${AppDb.searchExcludeNotesPrefix}$id', desired);
        }
        _stats.changedLocal = true;
        developer.log(
            'done, 搜索排除已对齐合并结果, notebookId: $id, excludedCount: ${winner.excludedNotes.length}, updateAt: ${winner.updateAt}, remoteWins: $remoteWins');
      }
      if (localTs != winner.updateAt) {
        await db.setSetting(
            '${AppDb.searchExcludeUpdateAtPrefix}$id', '${winner.updateAt}');
      }
      mergedSelections[id] = winner;
    }
    return _SearchSelectionMerge(
        mergedScope?.where(liveNotebooks.contains).toSet(),
        mergedScopeTs,
        mergedSelections);
  }

  Future<void> _rebuildSearchSelection(SyncManifest remote) async {
    final settings = await db.allSettings();
    for (final key in settings.keys) {
      if (key == AppDb.searchScopeKey ||
          key == AppDb.searchScopeUpdateAtKey ||
          key.startsWith(AppDb.searchExcludeNotesPrefix) ||
          key.startsWith(AppDb.searchExcludeUpdateAtPrefix)) {
        await db.deleteSetting(key);
      }
    }
    if (remote.searchScope != null) {
      await db.setSetting(
          AppDb.searchScopeKey, remote.searchScope!.join(','));
      await db.setSetting(
          AppDb.searchScopeUpdateAtKey, '${remote.searchScopeUpdateAt}');
    }
    for (final entry in remote.searchNoteExclusions.values) {
      if (entry.excludedNotes.isNotEmpty) {
        await db.setSetting(
            '${AppDb.searchExcludeNotesPrefix}${entry.notebookId}',
            (entry.excludedNotes.toList()..sort()).join(','));
      }
      await db.setSetting(
          '${AppDb.searchExcludeUpdateAtPrefix}${entry.notebookId}',
          '${entry.updateAt}');
    }
    developer.log(
        'done, 搜索选择已按远端重建, scopeCount: ${remote.searchScope?.length ?? 0}, exclusionNotebooks: ${remote.searchNoteExclusions.length}');
  }

  Future<String?> _readContent(RemoteStore store, String noteId) async {
    final read = await store.read(contentFileOf(noteId));
    if (read.missing) {
      developer.log('fail, 远端笔记正文文件缺失, noteId: $noteId');
      return null;
    }
    return utf8.decode(read.object!.bytes);
  }

  Future<void> _downloadAssets(
      RemoteStore store, SyncManifest remote, List<String> ids) async {
    final attachments = _attachments();
    if (attachments == null || ids.isEmpty) {
      return;
    }
    for (final id in ids) {
      if (await attachments.keyFileOf(id).exists()) {
        continue;
      }
      final read = await store.read(assetFileOf(id));
      if (read.missing) {
        developer.log('fail, 远端附件文件缺失跳过, assetId: $id');
        continue;
      }
      final name = remote.assetNames[id] ?? id;
      if (id.startsWith(AttachmentStore.encPrefix)) {
        await attachments.saveRaw(id, read.object!.bytes, name);
      } else {
        await attachments.save(read.object!.bytes, name);
      }
      _stats.downloadedAssets++;
      developer.log(
          'done, 附件已下载, assetId: $id, size: ${read.object!.bytes.length}');
    }
  }

  Future<String> _deviceName() async {
    final saved = await db.getSetting(AppDb.syncDeviceNameKey);
    if (saved != null && saved.isNotEmpty) {
      return saved;
    }
    if (!kIsWeb) {
      try {
        final host = Platform.localHostname;
        if (host.isNotEmpty) {
          return host;
        }
      } catch (err) {
        developer.log('skip, 读取主机名失败用默认设备名, err: $err');
      }
    }
    return '未命名设备';
  }

  Future<_PushResult?> _push(
      RemoteStore store, SyncManifest remote, String? remoteRaw) async {
    final deviceId = await db.deviceId();
    final deviceName = await _deviceName();
    final states = await db.syncStateMap();
    final conflicts = await db.conflictNoteIds();
    final attachments = _attachments();
    final mergedApp = _newerLock(
        PasswordLock.parse(await db.getSetting(AppDb.appLockKey)),
        remote.appLock == null
            ? null
            : PasswordLock.fromJson(remote.appLock!));
    final mergedPrivacy = _newerPrivacy(
        PrivacySpaceRef.parse(await db.getSetting(AppDb.privacySpaceKey)),
        remote.privacy == null
            ? null
            : PrivacySpaceRef.fromJson(remote.privacy!));
    await _adoptLockMarkers(mergedApp, mergedPrivacy);
    final selection = await _mergeSearchSelection(remote);
    final merged = SyncManifest(
      updatedAt: remote.updatedAt,
      notebooks: {...remote.notebooks},
      notes: {...remote.notes},
      assets: {...remote.assets},
      assetNames: {...remote.assetNames},
      tombstones: {...remote.tombstones},
      appLock: mergedApp?.toJson(),
      privacy: mergedPrivacy?.toJson(),
      searchScope: selection.scope,
      searchScopeUpdateAt: selection.scopeUpdateAt,
      searchNoteExclusions: selection.selections,
    );
    final referencedAssets = <String>{};

    for (final notebook in await db.listNotebooks()) {
      _ensureAlive();
      final state = states[notebook.id];
      final localJson = _localNotebookJson(notebook, deviceId, deviceName);
      final existing = merged.notebooks[notebook.id];
      final baselineMatches =
          state != null && _samePayload(_decode(state.baseJson), localJson);
      if (baselineMatches &&
          existing != null &&
          _samePayload(existing.toJson(), localJson)) {
        continue;
      }
      merged.notebooks[notebook.id] = RemoteNotebook.fromJson(localJson);
      merged.tombstones.remove(notebook.id);
      await db.setSyncState(notebook.id, AppDb.syncKindNotebook, localJson);
    }

    for (final note in await db.listAllNotes()) {
      _ensureAlive();
      final refs =
          AppDb.assetKeysOf(note.content, note.assetRefs).toList()..sort();
      referencedAssets.addAll(refs);
      if (conflicts.contains(note.id)) {
        developer.log('skip, 笔记存在未裁决冲突不推送, noteId: ${note.id}');
        continue;
      }
      final state = states[note.id];
      final base = state == null ? null : _decode(state.baseJson);
      final localMeta = _localNoteJson(note, refs, deviceId, deviceName);
      final localAssetHashes = await _localEncHashes(refs);
      final fullLocal = {
        ...localMeta,
        'content': note.content,
        if (localAssetHashes.isNotEmpty) 'assetHashes': localAssetHashes,
      };
      final existing = merged.notes[note.id];
      var baselineMatches = state != null && _samePayload(base!, fullLocal);
      if (!baselineMatches && state != null) {
        final baseMap = base!;
        final metaEqual = baseMap['content'] == note.content &&
            _samePayload(_stripLocalOnly(baseMap), _stripLocalOnly(fullLocal));
        if (metaEqual) {
          for (final assetId in refs) {
            if (!assetId.startsWith(AttachmentStore.encPrefix)) {
              continue;
            }
            final scope = ContentVault.scopeOfAssetKey(assetId);
            final bytes = await attachments?.readKey(assetId);
            if (scope == null || bytes == null || vault == null) {
              continue;
            }
            if (await vault!.decryptBytesNewest(scope, bytes) == null) {
              baselineMatches = true;
              break;
            }
          }
        }
      }
      if (baselineMatches &&
          existing != null &&
          _samePayload(existing.toJson(), localMeta)) {
        merged.assets.addAll(refs);
        continue;
      }
      final baseHashes =
          (base?['assetHashes'] as Map?)?.cast<String, dynamic>() ?? {};
      for (final assetId in refs) {
        final isEnc = assetId.startsWith(AttachmentStore.encPrefix);
        if (merged.assets.contains(assetId) && !isEnc) {
          continue;
        }
        final bytes = await attachments?.readKey(assetId);
        if (bytes == null) {
          developer.log(
              'skip, 本地附件缺失无法上传, noteId: ${note.id}, assetId: $assetId');
          continue;
        }
        if (isEnc) {
          final scope = ContentVault.scopeOfAssetKey(assetId);
          final lock = scope == null ? null : await vault?.lockForScope(scope);
          if (scope == null ||
              vault == null ||
              lock == null ||
              !vault!.canSeal(scope, lock)) {
            developer.log(
                'skip, 缓存密钥盐与当前锁不匹配不推送加密附件, noteId: ${note.id}, assetId: $assetId');
            continue;
          }
          if (await vault!.decryptBytesNewest(scope, bytes) == null) {
            developer.log(
                'skip, 本地加密附件为旧盐密文不推送, noteId: ${note.id}, assetId: $assetId');
            continue;
          }
          if (merged.assets.contains(assetId) &&
              baseHashes[assetId] == localAssetHashes[assetId]) {
            continue;
          }
        }
        await store.write(assetFileOf(assetId), bytes);
        merged.assets.add(assetId);
        _stats.uploadedAssets++;
        final name = await attachments?.nameOfKey(assetId);
        if (name != null && name.isNotEmpty) {
          merged.assetNames[assetId] = name;
        }
        developer.log(
            'done, 附件已上传, assetId: $assetId, size: ${bytes.length}');
      }
      await store.write(contentFileOf(note.id),
          Uint8List.fromList(utf8.encode(note.content)));
      merged.notes[note.id] = RemoteNote.fromJson(localMeta);
      merged.tombstones.remove(note.id);
      merged.assets.addAll(refs);
      await db.setSyncState(note.id, AppDb.syncKindNote, fullLocal);
      _stats.uploadedNotes++;
      developer.log(
          'done, 笔记已推送, noteId: ${note.id}, contentBytes: ${utf8.encode(note.content).length}');
    }

    final tombstoneCutoff =
        db.clock() - AppDb.tombstoneRetentionDays * AppDb.msPerDay;
    for (final tomb in await db.listTombstones()) {
      _ensureAlive();
      if (tomb.deletedAt < tombstoneCutoff) {
        continue;
      }
      final existing = merged.tombstones[tomb.id];
      if (existing == null || existing.deletedAt < tomb.deletedAt) {
        merged.tombstones[tomb.id] = RemoteTombstone(
            id: tomb.id, kind: tomb.kind, deletedAt: tomb.deletedAt);
      }
      merged.notebooks.remove(tomb.id);
      if (merged.notes.remove(tomb.id) != null &&
          !remote.tombstones.containsKey(tomb.id)) {
        await store.remove(contentFileOf(tomb.id));
      }
    }
    for (final id in merged.tombstones.keys.toList()) {
      if (merged.notes.containsKey(id) || merged.notebooks.containsKey(id)) {
        merged.tombstones.remove(id);
        await db.removeTombstone(id);
        developer.log('hit, 实体已复活移除远端墓碑, id: $id');
      }
    }

    final liveAssets = <String>{...referencedAssets};
    for (final entry in merged.notes.values) {
      liveAssets.addAll(entry.assets);
    }
    for (final assetId in merged.assets.toList()) {
      if (!liveAssets.contains(assetId)) {
        await store.remove(assetFileOf(assetId));
        merged.assets.remove(assetId);
        developer.log('done, 远端孤儿附件已清理, assetId: $assetId');
      }
    }
    for (final id in merged.assetNames.keys.toList()) {
      if (!merged.assets.contains(id)) {
        merged.assetNames.remove(id);
      }
    }

    merged.updatedAt = db.clock();
    final raw = merged.encode();
    if (remoteRaw == null && merged.isEmpty) {
      developer.log('skip, 本地与远端均为空不写 manifest');
      return null;
    }
    if (remoteRaw != null) {
      final previous = SyncManifest.decode(remoteRaw);
      previous.updatedAt = merged.updatedAt;
      if (previous.encode() == raw) {
        developer.log('skip, 本地远端均无变化不写 manifest 零上传流量');
        return null;
      }
    }
    final etag = await store.write(
        manifestFile, Uint8List.fromList(utf8.encode(raw)));
    developer.log(
        'done, manifest 已推送, notebooks: ${merged.notebooks.length}, notes: ${merged.notes.length}, assets: ${merged.assets.length}, tombstones: ${merged.tombstones.length}');
    return _PushResult(raw: raw, etag: etag);
  }

  Future<String?> _plainForMerge(String text) async {
    if (!ContentCipher.isEncrypted(text)) {
      return text;
    }
    return vault?.plainOfAsync(text);
  }

  Future<bool> refreshStaleNoteBody(String noteId) async {
    final store = _store;
    final v = vault;
    if (store == null || v == null || !_staleBodyBusy.add(noteId)) {
      return false;
    }
    try {
      final note = await db.findNote(noteId);
      if (note == null || !ContentCipher.isEncrypted(note.content)) {
        return false;
      }
      final scope = ContentCipher.scopeOf(note.content);
      if (scope == null || !v.hasKey(scope)) {
        return false;
      }
      final read = await store.read(contentFileOf(noteId));
      if (read.missing || read.object == null) {
        return false;
      }
      final remote = utf8.decode(read.object!.bytes);
      if (remote == note.content) {
        return false;
      }
      if (await v.plainOfAsync(remote) == null) {
        developer.log(
            'skip, 远端密文也无法用缓存密钥解开不回源, noteId: $noteId');
        return false;
      }
      await db.rewriteNoteContent(noteId, remote, note.assetRefs);
      final state = (await db.syncStateMap())[noteId];
      if (state != null) {
        final base = _decode(state.baseJson);
        base['content'] = remote;
        await db.setSyncState(noteId, AppDb.syncKindNote, base);
      }
      developer.log('hit, 本地密文为旧盐版本已回源刷新, noteId: $noteId');
      return true;
    } catch (e) {
      developer.log('fail, 回源刷新密文失败, noteId: $noteId, err: $e');
      return false;
    } finally {
      _staleBodyBusy.remove(noteId);
    }
  }

  Future<Uint8List?> refetchEncryptedAsset(String assetKey) async {
    final store = _store;
    final attachments = _attachments();
    if (store == null ||
        attachments == null ||
        !assetKey.startsWith(AttachmentStore.encPrefix) ||
        !_assetRefetchBusy.add(assetKey)) {
      return null;
    }
    try {
      final read = await store.read(assetFileOf(assetKey));
      if (read.missing || read.object == null) {
        return null;
      }
      final bytes = read.object!.bytes;
      final local = await attachments.readKey(assetKey);
      if (local != null && listEquals(local, bytes)) {
        return null;
      }
      final name = await attachments.nameOfKey(assetKey) ?? assetKey;
      await attachments.saveRaw(assetKey, bytes, name);
      final hash = await AttachmentStore.contentHashAsync(bytes);
      for (final entry in (await db.syncStateMap()).entries) {
        if (entry.value.kind != AppDb.syncKindNote) {
          continue;
        }
        final json = _decode(entry.value.baseJson);
        final assets = (json['assets'] as List?)?.cast<String>() ?? const [];
        if (!assets.contains(assetKey)) {
          continue;
        }
        final hashes =
            ((json['assetHashes'] as Map?)?.cast<String, dynamic>() ?? {})
              ..[assetKey] = hash;
        json['assetHashes'] = hashes;
        await db.setSyncState(entry.key, AppDb.syncKindNote, json);
      }
      developer.log(
          'hit, 加密附件已回源覆盖本地旧盐密文, assetKey: $assetKey, size: ${bytes.length}');
      return bytes;
    } catch (e) {
      developer.log('fail, 回源刷新加密附件失败, assetKey: $assetKey, err: $e');
      return null;
    } finally {
      _assetRefetchBusy.remove(assetKey);
    }
  }

  Future<void> resolveConflict(String noteId, List<bool> pickLocal) async {
    final payload = await db.getConflict(noteId);
    if (payload == null) {
      developer.log('skip, 冲突已不存在无需裁决, noteId: $noteId');
      return;
    }
    final segments = <Diff3Segment>[];
    for (final raw in (payload['segments'] as List)) {
      final segment = raw as Map<String, dynamic>;
      if (segment['conflict'] == true) {
        final localPlain =
            await _plainForMerge(segment['local'] as String? ?? '');
        final remotePlain =
            await _plainForMerge(segment['remote'] as String? ?? '');
        if (localPlain == null || remotePlain == null) {
          developer.log(
              'skip, 加密冲突块缺密钥拒绝裁决保留待解锁, noteId: $noteId');
          return;
        }
        segments.add(Diff3Segment.conflict(localPlain, remotePlain));
      } else {
        final stablePlain =
            await _plainForMerge(segment['text'] as String? ?? '');
        if (stablePlain == null) {
          developer.log(
              'skip, 加密冲突块缺密钥拒绝裁决保留待解锁, noteId: $noteId');
          return;
        }
        segments.add(Diff3Segment.stable(stablePlain));
      }
    }
    final merged = Diff3Result(segments).mergedWith(pickLocal);
    final remoteMeta = payload['remoteMeta'] as Map<String, dynamic>;
    final remoteAssets = [
      for (final item in (remoteMeta['assets'] as List? ?? [])) item as String,
    ];
    final store = _store ?? await buildStore();
    if (store != null && remoteAssets.isNotEmpty) {
      final manifest = SyncManifest.decode(
          await db.getSetting(AppDb.syncManifestCacheKey) ?? '{}');
      await _downloadAssets(store, manifest, remoteAssets);
    }
    final note = await db.getNote(noteId);
    var stored = merged;
    String? storedRefs;
    final noteLock = PasswordLock.parse(note.lock);
    String? scope;
    if (noteLock != null && noteLock.active) {
      scope = ContentCipher.noteScope(noteId);
    } else {
      final notebook = await db.findNotebook(note.notebookId);
      final notebookLock = PasswordLock.parse(notebook?.lock);
      if (notebookLock != null && notebookLock.active) {
        scope = ContentCipher.notebookScope(note.notebookId);
      }
    }
    if (scope != null &&
        (vault == null || !await vault!.canSealScope(scope))) {
      developer.log(
          'skip, 缓存密钥盐与当前锁不匹配拒绝裁决, noteId: $noteId, scope: $scope');
      return;
    }
    if (scope != null && vault != null && vault!.hasKey(scope)) {
      await vault!
          .ensureEncryptedAssets(scope, AttachmentStore.referencedIds(merged));
      stored = await vault!.sealContentAsync(merged, scope);
      storedRefs = vault!.assetKeysFor(scope, merged);
    }
    await db.saveNote(noteId, note.title, stored,
        coalesce: false, assetRefs: storedRefs);
    final remoteContent = payload['remoteContent'] as String?;
    if (remoteContent != null) {
      await db.setSyncState(noteId, AppDb.syncKindNote,
          {...remoteMeta, 'content': remoteContent});
    }
    await db.removeConflict(noteId);
    conflictIds = await db.conflictNoteIds();
    _safeNotify();
    developer.log(
        'done, 冲突已按块裁决合并, noteId: $noteId, blocks: ${pickLocal.length}, mergedLength: ${merged.length}');
    await requestSync('conflictResolved');
  }

  Future<SyncOutcome> rebuildFromRemote() async {
    final store = _store ?? await buildStore();
    if (store == null) {
      developer.log('fail, 未配置同步远端无法重建');
      return const SyncOutcome(ran: false, error: '未配置同步远端');
    }
    developer.log('recv, 手动触发以远端为准重建');
    syncing = true;
    lastError = null;
    _safeNotify();
    try {
      final read = await store.read(manifestFile);
      if (read.missing) {
        developer.log('fail, 远端无 manifest 拒绝重建保护本地');
        return const SyncOutcome(ran: true, error: '远端没有同步数据');
      }
      final raw = utf8.decode(read.object!.bytes);
      final remote = SyncManifest.decode(raw);
      if (lossProtect && remote.isEmpty) {
        developer.log('fail, 远端 manifest 为空保护开启拒绝重建');
        return const SyncOutcome(
            ran: true, error: '远端数据为空，已开启远端丢失保护，拒绝清空本地重建');
      }
      final bodies = <String, String>{};
      final missingBodies = <String>[];
      for (final entry in remote.notes.values) {
        _ensureAlive();
        final content = await _readContent(store, entry.id);
        if (content == null) {
          missingBodies.add(entry.id);
        } else {
          bodies[entry.id] = content;
        }
      }
      if (lossProtect && missingBodies.isNotEmpty) {
        developer.log(
            'fail, 远端正文缺失保护开启拒绝重建, missingCount: ${missingBodies.length}, noteIds: $missingBodies');
        return SyncOutcome(
            ran: true,
            error: '远端有 ${missingBodies.length} 篇笔记正文缺失，'
                '已开启远端丢失保护，拒绝重建');
      }
      await db.wipeForRebuild();
      final attachments = _attachments();
      if (attachments != null) {
        await attachments.purgeUnreferenced({});
      }
      for (final entry in remote.notebooks.values) {
        await db.applyRemoteNotebook(entry.id, entry.name, entry.color,
            entry.sortKey, entry.createAt, entry.updateAt,
            lock: entry.lock);
        await db.setSyncState(
            entry.id, AppDb.syncKindNotebook, entry.toJson());
      }
      for (final entry in remote.notes.values) {
        final content = bodies[entry.id] ?? '';
        await _downloadAssets(store, remote, entry.assets);
        await db.applyRemoteNote(entry.id, entry.notebookId, entry.title,
            content, entry.sortKey, entry.createAt, entry.updateAt,
            entry.deletedAt,
            lock: entry.lock,
            format: entry.format,
            assetRefs: AppDb.encodeAssetKeys(entry.assets));
        await db.setSyncState(entry.id, AppDb.syncKindNote,
            {...entry.toJson(), 'content': content});
      }
      for (final tomb in remote.tombstones.values) {
        await db.addTombstoneAt(tomb.id, tomb.kind, tomb.deletedAt);
      }
      await _adoptLockMarkers(
          remote.appLock == null
              ? null
              : PasswordLock.fromJson(remote.appLock!),
          remote.privacy == null
              ? null
              : PrivacySpaceRef.fromJson(remote.privacy!));
      await _rebuildSearchSelection(remote);
      await db.setSetting(AppDb.syncManifestCacheKey, raw);
      await db.setSetting(AppDb.syncManifestEtagKey, read.object!.etag ?? '');
      lastSyncAt = db.clock();
      await db.setSetting(AppDb.syncLastAtKey, '$lastSyncAt');
      developer.log(
          'done, 以远端为准重建完成, notebooks: ${remote.notebooks.length}, notes: ${remote.notes.length}, assets: ${remote.assets.length}');
      return SyncOutcome(
        ran: true,
        changedLocal: true,
        downloadedNotes: remote.notes.length,
      );
    } catch (err) {
      lastError = '$err';
      developer.log('fail, 以远端为准重建失败, err: $err');
      AppLog.write('fail, 以远端为准重建失败, err: $err');
      return SyncOutcome(ran: true, error: '$err');
    } finally {
      syncing = false;
      if (!_disposed) {
        conflictIds = await db.conflictNoteIds();
      }
      _safeNotify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    super.dispose();
  }
}

class _CycleStats {
  bool changedLocal = false;
  int uploadedNotes = 0;
  int downloadedNotes = 0;
  int uploadedAssets = 0;
  int downloadedAssets = 0;
}

class _SearchSelectionMerge {
  _SearchSelectionMerge(this.scope, this.scopeUpdateAt, this.selections);

  final Set<String>? scope;
  final int scopeUpdateAt;
  final Map<String, RemoteSearchSelection> selections;
}

class _PushResult {
  _PushResult({required this.raw, required this.etag});

  final String raw;
  final String? etag;
}