import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as digest;
import 'package:http/http.dart' as http;

import '../data/app_db.dart';
import '../data/attachment_refs.dart';
import '../state/content_vault.dart';
import 'blog_config.dart';
import 'blog_markdown.dart';
import 'blog_mirror.dart';
import 'blog_workflow.dart';
import 'github_store.dart';

class BlogPublishOutcome {
  BlogPublishOutcome({
    required this.ok,
    this.error,
    this.permalink,
    this.commitSha,
    this.path = '',
    this.config,
  });

  final bool ok;
  final String? error;
  final String? permalink;
  final String? commitSha;
  final String path;
  final BlogConfig? config;
}

String gitBlobSha(Uint8List bytes) {
  final header = utf8.encode('blob ${bytes.length}\u0000');
  return digest.sha1.convert([...header, ...bytes]).toString();
}

class BlogService {
  BlogService({
    required this.db,
    required this.vault,
    http.Client? httpClient,
    BlogSftpConnect? sftpConnect,
    this.sleep,
    int Function()? clock,
  })  : _client = httpClient ?? http.Client(),
        _sftpConnect = sftpConnect ?? connectBlogSftp,
        _clock = clock ?? db.clock;

  final AppDb db;
  final ContentVault vault;
  final http.Client _client;
  final BlogSftpConnect _sftpConnect;
  final Future<void> Function(Duration)? sleep;
  final int Function() _clock;

  static const sftpFingerprintPrefix = 'blogSftpFp:';

  void Function()? onChanged;

  final Set<String> _publishing = {};
  bool _mirrorBusy = false;
  bool mirroring = false;
  String mirrorStage = '';
  int mirrorDone = 0;
  int mirrorTotal = 0;

  bool isPublishing(String noteId) => _publishing.contains(noteId);

  GithubStore _store(String repo, String token) =>
      GithubStore(repo: repo, token: token.trim(), client: _client);

  Future<BlogConfig> configFor(String? notebookId) async {
    final settings = await db.allSettings();
    final global = BlogConfig.fromSettings(settings);
    if (notebookId == null) {
      return global;
    }
    return global.mergedWith(BlogOverride.decode(
        settings['${AppDb.blogOverridePrefix}$notebookId']));
  }

  Future<void> saveGlobalConfig(BlogConfig config) async {
    for (final entry in config.toSettings().entries) {
      await db.setSetting(entry.key, entry.value);
    }
    developer.log('done, 博客全局配置已保存, repo: ${config.effectiveRepo}');
    onChanged?.call();
  }

  Future<void> saveOverride(String notebookId, BlogOverride? override) async {
    final key = '${AppDb.blogOverridePrefix}$notebookId';
    if (override == null) {
      await db.deleteSetting(key);
    } else {
      await db.setSetting(key, override.encode());
    }
    developer.log(
        'done, 笔记本博客独立配置已保存, notebookId: $notebookId, enabled: ${override?.enabled}');
    onChanged?.call();
  }

  Future<BlogOverride?> overrideOf(String notebookId) async =>
      BlogOverride.decode(
          await db.getSetting('${AppDb.blogOverridePrefix}$notebookId'));

  Future<BlogPublishRecord?> recordOf(String noteId) async =>
      BlogPublishRecord.decode(
          await db.getSetting('${AppDb.blogPubPrefix}$noteId'));

  Future<Map<String, BlogPublishRecord>> allRecords() async {
    final raw = await db.settingsWithPrefix(AppDb.blogPubPrefix);
    final records = <String, BlogPublishRecord>{};
    for (final entry in raw.entries) {
      final record = BlogPublishRecord.decode(entry.value);
      if (record != null) {
        records[entry.key.substring(AppDb.blogPubPrefix.length)] = record;
      }
    }
    return records;
  }

  Future<BlogPublishOutcome> publishNote({
    required Note note,
    required BlogPostMeta meta,
  }) async {
    if (_publishing.contains(note.id)) {
      return BlogPublishOutcome(ok: false, error: '这篇笔记正在发布中');
    }
    _publishing.add(note.id);
    try {
      final config = await configFor(note.notebookId);
      if (!config.publishConfigured) {
        return BlogPublishOutcome(
            ok: false, error: '请先在设置 → 博客里配置源仓库与访问令牌', config: config);
      }
      final plain = await vault.plainOfAsync(note.content);
      if (plain == null) {
        return BlogPublishOutcome(
            ok: false, error: '正文已加密，输入密码解锁后才能发布', config: config);
      }
      final previous = await recordOf(note.id);
      final widths = <String, double>{
        for (final entry
            in (await db.settingsWithPrefix(AppDb.assetWidthPrefix)).entries)
          entry.key.substring(AppDb.assetWidthPrefix.length):
              double.tryParse(entry.value) ?? 0,
      };
      final assetBytes = <String, Uint8List>{};
      final assetNames = <String, String?>{};
      for (final sha in renderedAttachmentRefTotals(plain).keys) {
        final bytes = await vault.readAsset(note.id, sha);
        if (bytes == null) {
          return BlogPublishOutcome(
              ok: false,
              error: '附件 $sha 本地缺失（可能在别的设备上），同步补齐后再发布',
              config: config);
        }
        assetBytes[sha] = bytes;
        assetNames[sha] = await vault.assetName(note.id, sha);
      }
      final export = blogExportMarkdown(
        content: plain,
        meta: meta,
        config: config,
        assetWidths: widths,
        nameOf: (sha) => assetNames[sha],
        bytesOf: (sha) => assetBytes[sha],
      );
      final store = _store(config.effectiveRepo, config.token);
      final branch = config.effectiveBranch;
      for (final asset in export.assets) {
        final bytes = assetBytes[asset.sha]!;
        final existing = await store.getFile(asset.repoPath, branch);
        if (existing != null && existing.sha == gitBlobSha(bytes)) {
          continue;
        }
        await store.putFile(asset.repoPath, bytes,
            'onenote: asset ${asset.sha.substring(0, 8)}', branch,
            sha: existing?.sha);
      }
      final postPath = '${config.effectivePostsDir}/${meta.filename}.md';
      final postBytes = Uint8List.fromList(utf8.encode(export.markdown));
      final existingPost = await store.getFile(postPath, branch);
      String? commitSha;
      if (existingPost == null || existingPost.sha != gitBlobSha(postBytes)) {
        commitSha = await store.putFile(
            postPath, postBytes, 'onenote: publish ${meta.title}', branch,
            sha: existingPost?.sha);
      }
      if (previous != null &&
          previous.path.isNotEmpty &&
          previous.path != postPath) {
        final old = await store.getFile(previous.path, branch);
        if (old != null) {
          await store.deleteFile(
              previous.path, old.sha, 'onenote: rename ${meta.title}', branch);
        }
      }
      final record = BlogPublishRecord(
        path: postPath,
        filename: meta.filename,
        title: meta.title,
        dateMs: meta.dateMs,
        tags: meta.tags,
        publishedAt: _clock(),
        extraFront: meta.extraFront,
      );
      await db.setSetting(
          '${AppDb.blogPubPrefix}${note.id}', record.encode());
      developer.log(
          'done, 博客发布完成, noteId: ${note.id}, path: $postPath, assets: ${export.assets.length}, commit: $commitSha');
      onChanged?.call();
      return BlogPublishOutcome(
        ok: true,
        permalink: record.permalink(config.effectiveSiteUrl),
        commitSha: commitSha,
        path: postPath,
        config: config,
      );
    } on BlogException catch (err) {
      developer.log('fail, 博客发布失败, noteId: ${note.id}, err: $err');
      return BlogPublishOutcome(ok: false, error: err.message);
    } catch (err) {
      developer.log('fail, 博客发布失败, noteId: ${note.id}, err: $err');
      return BlogPublishOutcome(ok: false, error: '发布失败：$err');
    } finally {
      _publishing.remove(note.id);
      onChanged?.call();
    }
  }

  Future<String?> unpublishNote(String noteId) async {
    final record = await recordOf(noteId);
    if (record == null || record.path.isEmpty) {
      await db.deleteSetting('${AppDb.blogPubPrefix}$noteId');
      return null;
    }
    final note = await db.findNote(noteId);
    final config = await configFor(note?.notebookId);
    if (!config.publishConfigured) {
      return '请先在设置 → 博客里配置源仓库与访问令牌';
    }
    try {
      final store = _store(config.effectiveRepo, config.token);
      final file = await store.getFile(record.path, config.effectiveBranch);
      if (file != null) {
        await store.deleteFile(record.path, file.sha,
            'onenote: unpublish ${record.title}', config.effectiveBranch);
      }
      await db.deleteSetting('${AppDb.blogPubPrefix}$noteId');
      developer.log('done, 博客已撤回, noteId: $noteId, path: ${record.path}');
      onChanged?.call();
      return null;
    } on BlogException catch (err) {
      return err.message;
    } catch (err) {
      return '撤回失败：$err';
    }
  }

  Future<BlogMirrorOutcome> mirrorNow({
    String? notebookId,
    String? waitForSourceSha,
    void Function(String stage, int done, int total)? onProgress,
  }) async {
    final config = await configFor(notebookId);
    if (!config.sftpConfigured) {
      return BlogMirrorOutcome(ran: false, error: '未配置服务器（设置 → 博客）');
    }
    if (_mirrorBusy) {
      return BlogMirrorOutcome(ran: false, error: '已有镜像在进行中');
    }
    _mirrorBusy = true;
    mirroring = true;
    mirrorStage = '准备';
    mirrorDone = 0;
    mirrorTotal = 0;
    onChanged?.call();
    final stateKey =
        '${AppDb.blogMirrorStatePrefix}${BlogMirrorState.targetOf(config)}';
    final fpKey = '$sftpFingerprintPrefix'
        '${config.sftpHost.trim()}:${config.effectiveSftpPort}';
    try {
      final outcome = await runBlogMirror(
        config: config,
        siteStore:
            _store(config.effectiveDeployRepo, config.token),
        sourceStore: _store(config.effectiveRepo, config.token),
        waitForSourceSha: waitForSourceSha,
        connect: _sftpConnect,
        lastState: BlogMirrorState.decode(await db.getSetting(stateKey)),
        knownFingerprint: await db.getSetting(fpKey),
        rememberFingerprint: (fp) => db.setSetting(fpKey, fp),
        sleep: sleep,
        clock: _clock,
        onProgress: (stage, done, total) {
          mirrorStage = stage;
          mirrorDone = done;
          mirrorTotal = total;
          onChanged?.call();
          onProgress?.call(stage, done, total);
        },
      );
      if (outcome.state != null) {
        await db.setSetting(stateKey, outcome.state!.encode());
      }
      if (outcome.ok) {
        developer.log(
            'done, 博客镜像完成, uploaded: ${outcome.uploaded}, removed: ${outcome.removed}, head: ${outcome.state?.headSha}');
      } else {
        developer.log(
            'fail, 博客镜像未成功, uploaded: ${outcome.uploaded}, err: ${outcome.error}');
      }
      return outcome;
    } finally {
      _mirrorBusy = false;
      mirroring = false;
      onChanged?.call();
    }
  }

  Future<String?> initWorkflow({String? notebookId}) async {
    final config = await configFor(notebookId);
    if (!config.publishConfigured) {
      return '请先填写并保存源仓库与访问令牌';
    }
    try {
      final store = _store(config.effectiveRepo, config.token);
      final branch = config.effectiveBranch;
      final existing = await store.getFile(blogWorkflowPath, branch);
      final yaml = blogWorkflowYaml(
        branch: branch,
        deployRepo: config.effectiveDeployRepo,
        deployBranch: config.effectiveDeployBranch,
      );
      await store.putWorkflowFile(
          blogWorkflowPath, yaml, 'onenote: init blog workflow', branch,
          sha: existing?.sha);
      developer.log(
          'done, 云端构建 workflow 已写入, repo: ${config.effectiveRepo}, deployRepo: ${config.effectiveDeployRepo}');
      return null;
    } on BlogException catch (err) {
      developer.log('fail, 写入云端构建 workflow 失败, err: $err');
      return err.message;
    } catch (err) {
      developer.log('fail, 写入云端构建 workflow 失败, err: $err');
      return '写入 workflow 失败：$err';
    }
  }

  Future<void> resetSftpFingerprint(BlogConfig config) async {
    await db.deleteSetting('$sftpFingerprintPrefix'
        '${config.sftpHost.trim()}:${config.effectiveSftpPort}');
    developer.log('done, 已重置服务器主机指纹, host: ${config.sftpHost}');
  }

  void dispose() {
    _client.close();
  }
}