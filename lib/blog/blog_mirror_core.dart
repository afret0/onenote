import 'dart:convert';
import 'dart:typed_data';

import 'blog_config.dart';
import 'github_store.dart';

class BlogMirrorState {
  BlogMirrorState({
    required this.target,
    required this.headSha,
    required this.mirroredAt,
    required this.files,
  });

  final String target;
  final String headSha;
  final int mirroredAt;
  final Map<String, String> files;

  static String targetOf(BlogConfig config) =>
      '${config.sftpHost.trim()}:${config.effectiveSftpPort}'
      '|${config.sftpDir.trim()}|${config.effectiveDeployRepo}'
      '|${config.effectiveDeployBranch}';

  static BlogMirrorState? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return BlogMirrorState(
        target: json['target'] as String? ?? '',
        headSha: json['headSha'] as String? ?? '',
        mirroredAt: (json['mirroredAt'] as num?)?.toInt() ?? 0,
        files: {
          for (final e in (json['files'] as Map? ?? {}).entries)
            e.key as String: e.value as String,
        },
      );
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
        'target': target,
        'headSha': headSha,
        'mirroredAt': mirroredAt,
        'files': files,
      });

  static BlogMirrorState emptyFor(BlogConfig config) => BlogMirrorState(
      target: targetOf(config), headSha: '', mirroredAt: 0, files: {});
}

class BlogTreeDiff {
  BlogTreeDiff({required this.changed, required this.removed});

  final List<GithubTreeEntry> changed;
  final List<String> removed;

  bool get isEmpty => changed.isEmpty && removed.isEmpty;
}

BlogTreeDiff blogTreeDiff(
    List<GithubTreeEntry> tree, Map<String, String> lastFiles) {
  final current = {for (final e in tree) e.path};
  final changed = [
    for (final e in tree)
      if (lastFiles[e.path] != e.sha) e,
  ]..sort((a, b) => a.path.compareTo(b.path));
  final removed = [
    for (final path in lastFiles.keys)
      if (!current.contains(path)) path,
  ]..sort();
  return BlogTreeDiff(changed: changed, removed: removed);
}

abstract class BlogSftpSession {
  Future<void> put(String path, Uint8List bytes);

  Future<void> remove(String path);

  Future<void> close();
}

typedef BlogSftpConnect = Future<BlogSftpSession> Function(
  BlogConfig config,
  String? knownFingerprint,
  void Function(String fingerprint) rememberFingerprint,
);

class BlogMirrorOutcome {
  BlogMirrorOutcome({
    required this.ran,
    this.error,
    this.uploaded = 0,
    this.removed = 0,
    this.state,
    this.headSha = '',
  });

  final bool ran;
  final String? error;
  final int uploaded;
  final int removed;
  final BlogMirrorState? state;
  final String headSha;

  bool get ok => ran && error == null;
}

Future<BlogMirrorOutcome> runBlogMirror({
  required BlogConfig config,
  required GithubStore siteStore,
  required BlogSftpConnect connect,
  GithubStore? sourceStore,
  String? waitForSourceSha,
  BlogMirrorState? lastState,
  Duration buildBudget = const Duration(minutes: 8),
  Duration pollInterval = const Duration(seconds: 10),
  Future<void> Function(Duration)? sleep,
  void Function(String stage, int done, int total)? onProgress,
  String? knownFingerprint,
  void Function(String fingerprint)? rememberFingerprint,
  bool Function()? isCancelled,
  int Function()? clock,
}) async {
  final wait = sleep ?? (d) => Future<void>.delayed(d);
  final now = clock ?? () => DateTime.now().millisecondsSinceEpoch;
  final cancelled = isCancelled ?? () => false;
  if (!config.sftpConfigured) {
    return BlogMirrorOutcome(ran: false, error: '未配置服务器');
  }
  final target = BlogMirrorState.targetOf(config);
  final base = lastState != null && lastState.target == target
      ? lastState
      : BlogMirrorState.emptyFor(config);
  final files = Map<String, String>.of(base.files);
  var uploaded = 0;
  var removed = 0;
  BlogMirrorState snapshot(String head) => BlogMirrorState(
      target: target, headSha: head, mirroredAt: now(), files: files);

  try {
    if (waitForSourceSha != null && sourceStore != null) {
      final deadline = now() + buildBudget.inMilliseconds;
      onProgress?.call('等待云端构建', 0, 0);
      while (true) {
        if (cancelled()) {
          return BlogMirrorOutcome(
              ran: true, error: '已取消', state: snapshot(base.headSha));
        }
        final runs = await sourceStore.runsForSha(waitForSourceSha);
        final done = runs.where((r) => r.completed).toList();
        if (done.any((r) => r.success)) {
          break;
        }
        if (done.isNotEmpty && done.every((r) => !r.success)) {
          return BlogMirrorOutcome(
              ran: true,
              error: '云端构建失败（${done.first.conclusion}），未镜像',
              state: snapshot(base.headSha));
        }
        if (now() >= deadline) {
          return BlogMirrorOutcome(
              ran: true,
              error: '等待云端构建超时，稍后可手动镜像',
              state: snapshot(base.headSha));
        }
        await wait(pollInterval);
      }
    }

    final head = await siteStore.headSha(config.effectiveDeployBranch);
    if (head == base.headSha && base.files.isNotEmpty) {
      return BlogMirrorOutcome(ran: true, state: snapshot(head));
    }
    onProgress?.call('获取站点文件列表', 0, 0);
    final tree = await siteStore.tree(head);
    final diff = blogTreeDiff(tree, files);
    if (diff.isEmpty) {
      return BlogMirrorOutcome(ran: true, state: snapshot(head));
    }

    onProgress?.call('连接服务器', 0, diff.changed.length + diff.removed.length);
    final session = await connect(
        config, knownFingerprint, rememberFingerprint ?? (_) {});
    try {
      for (final entry in diff.changed) {
        if (cancelled()) {
          return BlogMirrorOutcome(
              ran: true,
              error: '已取消',
              uploaded: uploaded,
              removed: removed,
              state: snapshot(base.headSha));
        }
        final bytes = await siteStore.blob(entry.sha);
        await session.put(entry.path, bytes);
        files[entry.path] = entry.sha;
        uploaded++;
        onProgress?.call(
            '上传', uploaded, diff.changed.length + diff.removed.length);
      }
      for (final path in diff.removed) {
        if (cancelled()) {
          return BlogMirrorOutcome(
              ran: true,
              error: '已取消',
              uploaded: uploaded,
              removed: removed,
              state: snapshot(base.headSha));
        }
        await session.remove(path);
        files.remove(path);
        removed++;
        onProgress?.call(
            '清理', uploaded + removed, diff.changed.length + diff.removed.length);
      }
    } finally {
      await session.close();
    }
    return BlogMirrorOutcome(
        ran: true,
        uploaded: uploaded,
        removed: removed,
        state: snapshot(head),
        headSha: head);
  } on BlogException catch (err) {
    return BlogMirrorOutcome(
        ran: true,
        error: err.message,
        uploaded: uploaded,
        removed: removed,
        state: snapshot(base.headSha));
  } catch (err) {
    return BlogMirrorOutcome(
        ran: true,
        error: '镜像失败：$err',
        uploaded: uploaded,
        removed: removed,
        state: snapshot(base.headSha));
  }
}