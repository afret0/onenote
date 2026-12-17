import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_version.dart';
import '../data/app_db.dart';
import '../state/app_state.dart';
import '../ui/update_dialog.dart';
import 'update_checker.dart';
import 'update_download.dart';
import 'update_installer.dart';
import 'update_mirror.dart';

bool _silentCheckRunning = false;

Future<String> Function()? updateCurrentVersionOverride;

Future<void> checkUpdateSilently(AppDb db, BuildContext context,
    {Future<UpdateRelease?> Function()? fetcher}) async {
  if (kIsWeb) return;
  if (_silentCheckRunning) {
    developer.log('skip, 已有一轮静默检查在途, 不重叠检查');
    return;
  }
  _silentCheckRunning = true;
  try {
    final current = await (updateCurrentVersionOverride ?? loadAppVersion)();
    final release = await (fetcher ?? fetchLatestRelease)();
    if (release == null || !context.mounted) return;
    final skipped = await db.getSetting(updateSkippedVersionKey);
    if (!shouldUpdate(current, release.version, skipped)) {
      developer.log(
          'skip, 启动检查无需提醒, current: $current, latest: ${release.version}, skipped: ${skipped ?? ''}');
      return;
    }
    if (!context.mounted) return;
    developer.log('hit, 检查发现新版本, 先静默下载, latest: ${release.version}');
    final silent = SilentUpdateDownload.instance;
    silent.ensureStarted(release);
    if (!silent.matches(release)) {
      developer.log(
          'skip, 当前平台无应用内更新包, 直接提醒打开下载页, platform: $updatePlatform');
      await _promptOnce(db, context, release,
          () => showUpdateDialog(context, db: db, release: release));
      return;
    }
    try {
      await silent.waitReady();
    } catch (err) {
      developer.log(
          'skip, 更新包未下载完成不提醒, version: ${release.version}, err: $err');
      return;
    }
    if (!context.mounted) return;
    await _promptOnce(db, context, release,
        () => showUpdateDialog(context, db: db, release: release));
  } finally {
    _silentCheckRunning = false;
  }
}

Future<void> _promptOnce(AppDb db, BuildContext context, UpdateRelease release,
    Future<void> Function() show) async {
  final prompted = await db.getSetting(updatePromptedVersionKey);
  if (prompted == release.version) {
    developer.log('skip, 该版本已提醒过不重复弹, version: ${release.version}');
    return;
  }
  final skipped = await db.getSetting(updateSkippedVersionKey);
  if (skipped != null && compareVersions(release.version, skipped) == 0) {
    developer.log('skip, 该版本已被跳过不提醒, version: ${release.version}');
    return;
  }
  if (!context.mounted) return;
  await db.setSetting(updatePromptedVersionKey, release.version);
  developer.log('done, 更新包就绪弹升级提醒, version: ${release.version}');
  await show();
}

class UpdateCheckLoop {
  UpdateCheckLoop({
    required this.db,
    required this.contextOf,
    this.fetcher,
    this.interval = const Duration(minutes: 30),
  });

  final AppDb db;
  final BuildContext? Function() contextOf;
  final Future<UpdateRelease?> Function()? fetcher;
  final Duration interval;
  Timer? _timer;

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) {
      final ctx = contextOf();
      if (ctx == null || !ctx.mounted) return;
      checkUpdateSilently(db, ctx, fetcher: fetcher);
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

Future<void> checkUpdateManually(BuildContext context, AppState state) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(
    content: Text('正在检查更新…'),
    duration: Duration(seconds: 30),
  ));
  final current = await loadAppVersion();
  final release = await fetchLatestRelease();
  messenger.hideCurrentSnackBar();
  if (!context.mounted) return;
  if (release == null) {
    messenger.showSnackBar(
        const SnackBar(content: Text('检查更新失败，请稍后重试')));
    return;
  }
  if (compareVersions(release.version, current) > 0) {
    SilentUpdateDownload.instance.ensureStarted(release);
    if (!context.mounted) return;
    await showUpdateDialog(context, db: state.db, release: release);
  } else {
    developer.log('done, 手动检查已是最新, current: $current');
    messenger.showSnackBar(SnackBar(content: Text('已是最新版本 $current')));
  }
}