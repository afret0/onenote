import 'dart:async';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../data/app_db.dart';
import '../data/attachment_refs.dart';
import '../state/content_vault.dart';
import 'blog_config.dart';
import 'blog_markdown.dart';
import 'blog_mirror.dart';
import 'github_store.dart';
import 'site_model.dart';
import 'site_publisher.dart';
import 'site_renderer.dart';
import 'fluid_assets.dart';
import 'fluid_templates.dart';

export 'github_store.dart' show gitBlobSha;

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

class _SiteContent {
  _SiteContent({
    required this.posts,
    required this.assetFiles,
    this.about,
  });

  final List<SitePost> posts;
  final SitePost? about;
  final Map<String, Uint8List> assetFiles;
}

class BlogService {
  BlogService({
    required this.db,
    required this.vault,
    http.Client? httpClient,
    BlogSftpConnect? sftpConnect,
    int Function()? clock,
  })  : _client = httpClient ?? http.Client(),
        _sftpConnect = sftpConnect ?? connectBlogSftp,
        _clock = clock ?? db.clock;

  final AppDb db;
  final ContentVault vault;
  final http.Client _client;
  final BlogSftpConnect _sftpConnect;
  final int Function() _clock;

  static const sftpFingerprintPrefix = 'blogSftpFp:';

  void Function()? onChanged;
  void Function(BlogLastResult result)? onResult;

  BlogLastResult? lastResult;
  int _resultSeq = 0;

  final Set<String> _publishing = {};
  bool _siteBusy = false;
  bool _mirrorBusy = false;
  bool rebuilding = false;
  bool mirroring = false;
  String mirrorStage = '';
  int mirrorDone = 0;
  int mirrorTotal = 0;

  bool isPublishing(String noteId) => _publishing.contains(noteId);
  bool get siteWorking => _siteBusy;

  GithubStore _store(String repo, String token) =>
      GithubStore(repo: repo, token: token.trim(), client: _client);

  Future<void> loadLastResult() async {
    lastResult =
        BlogLastResult.decode(await db.getSetting(AppDb.blogLastResultKey));
  }

  Future<BlogLastResult> _recordResult({
    required String kind,
    required bool ok,
    String message = '',
    String? error,
    String detail = '',
    String? title,
    String? link,
    bool mirrorPending = false,
    bool persist = true,
    bool notify = true,
  }) async {
    final result = BlogLastResult(
      id: persist ? ++_resultSeq : -1,
      kind: kind,
      ok: ok,
      atMs: _clock(),
      message: message,
      error: error,
      detail: detail,
      title: title,
      link: link,
      mirrorPending: mirrorPending,
    );
    if (persist) {
      lastResult = result;
      await db.setSetting(AppDb.blogLastResultKey, result.encode());
    }
    onChanged?.call();
    if (notify) {
      onResult?.call(result);
    }
    return result;
  }

  Future<void> _attachMirror(int resultId, BlogMirrorOutcome mirror) async {
    final current = lastResult;
    if (current == null || current.id != resultId) {
      developer.log(
          'skip, 镜像结果不覆盖更新的操作, resultId: $resultId, 当前: ${current?.id}');
      return;
    }
    final updated = current.withMirrorResult(
        ok: mirror.ok, error: mirror.error, atMs: _clock());
    lastResult = updated;
    await db.setSetting(AppDb.blogLastResultKey, updated.encode());
    onChanged?.call();
    onResult?.call(updated);
  }

  bool _willMirror(BlogConfig config) =>
      !kIsWeb && config.mirrorEnabled && config.sftpConfigured;

  String _pushDetail(
          ({String? commitSha, int uploads, int deletions, Map<String, Uint8List> files}) pushed) =>
      pushed.commitSha == null
          ? ''
          : '推送 ${pushed.uploads} 个文件'
              '${pushed.deletions > 0 ? ' · 删除 ${pushed.deletions} 个' : ''}';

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
    await db.setSetting(AppDb.blogConfigUpdateAtKey, '${db.clock()}');
    developer.log(
        'done, 博客全局配置已保存, deployRepo: ${config.effectiveDeployRepo}');
    onChanged?.call();
  }

  Future<void> saveOverride(String notebookId, BlogOverride? override) async {
    final key = '${AppDb.blogOverridePrefix}$notebookId';
    if (override == null) {
      await db.deleteSetting(key);
    } else {
      await db.setSetting(key, override.encode());
    }
    await db.setSetting(AppDb.blogConfigUpdateAtKey, '${db.clock()}');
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

  Future<int> publishablePostCount({String? notebookId}) async {
    final config = await configFor(notebookId);
    final records = await allRecords();
    var count = 0;
    for (final entry in records.entries) {
      if (entry.value.isAbout) {
        continue;
      }
      final note = await db.findNote(entry.key);
      if (note == null) {
        continue;
      }
      final resolved = await configFor(note.notebookId);
      if (resolved.effectiveDeployRepo != config.effectiveDeployRepo ||
          resolved.effectiveSiteUrl != config.effectiveSiteUrl) {
        continue;
      }
      count++;
    }
    return count;
  }

  String? _configError(BlogConfig config) {
    if (!config.publishConfigured) {
      return '请先在设置 → 博客里配置部署仓库与访问令牌';
    }
    if (config.effectiveSiteUrl.isEmpty) {
      return '请先在设置 → 博客里配置站点地址';
    }
    return null;
  }

  Future<_SiteContent> _buildContent(
    BlogConfig config, {
    Note? focusNote,
    BlogPostMeta? focusMeta,
    String? focusPlain,
    String? dropNoteId,
  }) async {
    final records = await allRecords();
    final widths = <String, double>{
      for (final entry
          in (await db.settingsWithPrefix(AppDb.assetWidthPrefix)).entries)
        entry.key.substring(AppDb.assetWidthPrefix.length):
            double.tryParse(entry.value) ?? 0,
    };
    final assetBytes = <String, Uint8List>{};
    final assetFiles = <String, Uint8List>{};
    final posts = <SitePost>[];
    SitePost? about;
    var aboutCount = 0;

    Future<void> addPost({
      required String noteId,
      required Note note,
      required String title,
      required String filename,
      required int dateMs,
      required List<String> tags,
      required List<String> extraFront,
      required String page,
      required String plain,
    }) async {
      final names = <String, String?>{};
      for (final sha in renderedAttachmentRefTotals(plain).keys) {
        if (!assetBytes.containsKey(sha)) {
          final bytes = await vault.readAsset(noteId, sha);
          if (bytes == null) {
            throw BlogException('附件 $sha 本地缺失（《$title》），同步补齐后再发布');
          }
          assetBytes[sha] = bytes;
        }
        names[sha] = await vault.assetName(noteId, sha);
      }
      final rewrite = blogRewriteAssetRefs(
        content: plain,
        assetWidths: widths,
        nameOf: (sha) => names[sha],
        bytesOf: (sha) => assetBytes[sha],
      );
      for (final ref in rewrite.assets.values) {
        assetFiles[ref.sitePath.substring(1)] = assetBytes[ref.sha]!;
      }
      final post = SitePost(
        noteId: noteId,
        title: title,
        slug: filename,
        dateMs: dateMs,
        updatedMs: note.updateAt,
        tags: tags,
        extras: SiteFrontExtras.parse(extraFront),
        markdown: rewrite.markdown,
        isAbout: page == 'about',
      );
      if (post.isAbout) {
        aboutCount++;
        about = post;
      } else {
        posts.add(post);
      }
    }

    for (final entry in records.entries) {
      final noteId = entry.key;
      if (noteId == dropNoteId) {
        continue;
      }
      final record = entry.value;
      if (focusNote != null && noteId == focusNote.id) {
        continue;
      }
      final note = await db.findNote(noteId);
      if (note == null) {
        await db.deleteSetting('${AppDb.blogPubPrefix}$noteId');
        developer.log('skip, 发布记录对应笔记已删除, 清理记录, noteId: $noteId');
        continue;
      }
      final resolved = await configFor(note.notebookId);
      if (resolved.effectiveDeployRepo != config.effectiveDeployRepo ||
          resolved.effectiveSiteUrl != config.effectiveSiteUrl) {
        continue;
      }
      final plain = await vault.plainOfAsync(note.content);
      if (plain == null) {
        throw BlogException('《${record.title}》正文已加密且本机无密钥，解锁后再发布');
      }
      await addPost(
        noteId: noteId,
        note: note,
        title: record.title,
        filename: record.filename,
        dateMs: record.dateMs,
        tags: record.tags,
        extraFront: record.extraFront,
        page: record.page,
        plain: plain,
      );
    }

    if (focusNote != null && focusMeta != null && focusPlain != null) {
      await addPost(
        noteId: focusNote.id,
        note: focusNote,
        title: focusMeta.title,
        filename: focusMeta.filename,
        dateMs: focusMeta.dateMs,
        tags: focusMeta.tags,
        extraFront: focusMeta.extraFront,
        page: focusMeta.page,
        plain: focusPlain,
      );
    }

    if (aboutCount > 1) {
      throw BlogException('同一站点只能有一篇关于页，先撤回另一篇再发布');
    }
    return _SiteContent(posts: posts, about: about, assetFiles: assetFiles);
  }

  Future<({String? commitSha, int uploads, int deletions, Map<String, Uint8List> files})> _pushSite(
    BlogConfig config,
    _SiteContent content,
    String message,
  ) async {
    final assets = await FluidAssets.load();
    final site = FluidSite(
      identity: const SiteIdentity(),
      siteUrl: config.effectiveSiteUrl,
      posts: content.posts,
      about: content.about,
      assets: assets,
    );
    final files = renderSite(site)..addAll(content.assetFiles);
    final store = _store(config.effectiveDeployRepo, config.token);
    final branch = config.effectiveDeployBranch;
    final head = await store.headSha(branch);
    final plan = await planSitePublish(store: store, head: head, files: files);
    final commitSha = await commitSitePublish(
      store: store,
      branch: branch,
      head: head,
      plan: plan,
      message: message,
    );
    developer.log(
        'done, 站点已推送, repo: ${config.effectiveDeployRepo}, uploads: ${plan.uploads.length}, deletions: ${plan.deletions.length}, unchanged: ${plan.unchanged}, commit: $commitSha');
    return (
      commitSha: commitSha,
      uploads: plan.uploads.length,
      deletions: plan.deletions.length,
      files: files
    );
  }

  void _maybeMirror(
    BlogConfig config,
    Map<String, Uint8List> files, {
    String? notebookId,
    required int resultId,
  }) {
    if (!_willMirror(config)) {
      return;
    }
    final blobs = <String, Uint8List>{
      for (final entry in files.entries) gitBlobSha(entry.value): entry.value,
    };
    unawaited(mirrorNow(
      notebookId: notebookId,
      localBlob: (sha) => blobs[sha],
      recordResult: false,
    ).then((mirror) async {
      if (mirror.error != null) {
        developer.log('skip, 发布后自动镜像未成功, err: ${mirror.error}');
      }
      await _attachMirror(resultId, mirror);
    }));
  }

  Future<BlogPublishOutcome> publishNote({
    required Note note,
    required BlogPostMeta meta,
  }) async {
    if (_publishing.contains(note.id)) {
      await _recordResult(
          kind: BlogLastResult.kindPublish,
          ok: false,
          error: '这篇笔记正在发布中',
          persist: false);
      return BlogPublishOutcome(ok: false, error: '这篇笔记正在发布中');
    }
    if (_siteBusy) {
      await _recordResult(
          kind: BlogLastResult.kindPublish,
          ok: false,
          error: '已有发布或重建任务进行中',
          persist: false);
      return BlogPublishOutcome(ok: false, error: '已有发布或重建任务进行中');
    }
    _publishing.add(note.id);
    _siteBusy = true;
    onChanged?.call();
    try {
      final config = await configFor(note.notebookId);
      final configError = _configError(config);
      if (configError != null) {
        await _recordResult(
            kind: BlogLastResult.kindPublish,
            ok: false,
            error: configError,
            persist: false);
        return BlogPublishOutcome(ok: false, error: configError, config: config);
      }
      final plain = await vault.plainOfAsync(note.content);
      if (plain == null) {
        await _recordResult(
            kind: BlogLastResult.kindPublish,
            ok: false,
            error: '正文已加密，输入密码解锁后才能发布',
            persist: false);
        return BlogPublishOutcome(
            ok: false, error: '正文已加密，输入密码解锁后才能发布', config: config);
      }
      final existing = await recordOf(note.id);
      final content = await _buildContent(
        config,
        focusNote: note,
        focusMeta: meta,
        focusPlain: plain,
      );
      final pushed =
          await _pushSite(config, content, 'onenote: publish ${meta.title}');
      final indexPath = meta.page == 'about'
          ? 'about/index.html'
          : '${sitePostDir(meta.dateMs, meta.filename)}/index.html';
      final record = BlogPublishRecord(
        path: indexPath,
        filename: meta.filename,
        title: meta.title,
        dateMs: meta.dateMs,
        tags: meta.tags,
        publishedAt: _clock(),
        extraFront: meta.extraFront,
        page: meta.page,
      );
      await db.setSetting(
          '${AppDb.blogPubPrefix}${note.id}', record.encode());
      developer.log(
          'done, 博客发布完成, noteId: ${note.id}, path: ${record.path}, commit: ${pushed.commitSha}');
      final result = await _recordResult(
        kind: BlogLastResult.kindPublish,
        ok: true,
        message: existing == null ? '已发布到博客' : '博客文章已更新',
        detail: _pushDetail(pushed),
        title: record.title,
        link: record.permalink(config.effectiveSiteUrl),
        mirrorPending: _willMirror(config),
        notify: !_willMirror(config),
      );
      _maybeMirror(config, pushed.files,
          notebookId: note.notebookId, resultId: result.id);
      return BlogPublishOutcome(
        ok: true,
        permalink: record.permalink(config.effectiveSiteUrl),
        commitSha: pushed.commitSha,
        path: record.path,
        config: config,
      );
    } on BlogException catch (err) {
      developer.log('fail, 博客发布失败, noteId: ${note.id}, err: $err');
      await _recordResult(
          kind: BlogLastResult.kindPublish, ok: false, error: err.message);
      return BlogPublishOutcome(ok: false, error: err.message);
    } catch (err) {
      developer.log('fail, 博客发布失败, noteId: ${note.id}, err: $err');
      await _recordResult(
          kind: BlogLastResult.kindPublish, ok: false, error: '发布失败：$err');
      return BlogPublishOutcome(ok: false, error: '发布失败：$err');
    } finally {
      _publishing.remove(note.id);
      _siteBusy = false;
      onChanged?.call();
    }
  }

  Future<String?> unpublishNote(String noteId) async {
    final record = await recordOf(noteId);
    if (record == null) {
      return null;
    }
    if (_siteBusy) {
      await _recordResult(
          kind: BlogLastResult.kindUnpublish,
          ok: false,
          error: '已有发布或重建任务进行中',
          persist: false);
      return '已有发布或重建任务进行中';
    }
    _siteBusy = true;
    onChanged?.call();
    try {
      final note = await db.findNote(noteId);
      final config = await configFor(note?.notebookId);
      final configError = _configError(config);
      if (configError != null) {
        await _recordResult(
            kind: BlogLastResult.kindUnpublish,
            ok: false,
            error: configError,
            persist: false);
        return configError;
      }
      final content = await _buildContent(config, dropNoteId: noteId);
      final pushed = await _pushSite(
          config, content, 'onenote: unpublish ${record.title}');
      await db.deleteSetting('${AppDb.blogPubPrefix}$noteId');
      developer.log('done, 博客已撤回, noteId: $noteId, path: ${record.path}');
      final result = await _recordResult(
        kind: BlogLastResult.kindUnpublish,
        ok: true,
        message: '已撤回博客文章',
        detail: _pushDetail(pushed),
        title: record.title,
        mirrorPending: _willMirror(config),
        notify: !_willMirror(config),
      );
      _maybeMirror(config, pushed.files,
          notebookId: note?.notebookId, resultId: result.id);
      return null;
    } on BlogException catch (err) {
      await _recordResult(
          kind: BlogLastResult.kindUnpublish, ok: false, error: err.message);
      return err.message;
    } catch (err) {
      await _recordResult(
          kind: BlogLastResult.kindUnpublish, ok: false, error: '撤回失败：$err');
      return '撤回失败：$err';
    } finally {
      _siteBusy = false;
      onChanged?.call();
    }
  }

  Future<BlogPublishOutcome> rebuildNow({String? notebookId}) async {
    if (_siteBusy) {
      await _recordResult(
          kind: BlogLastResult.kindRebuild,
          ok: false,
          error: '已有发布或重建任务进行中',
          persist: false);
      return BlogPublishOutcome(ok: false, error: '已有发布或重建任务进行中');
    }
    _siteBusy = true;
    rebuilding = true;
    onChanged?.call();
    try {
      final config = await configFor(notebookId);
      final configError = _configError(config);
      if (configError != null) {
        await _recordResult(
            kind: BlogLastResult.kindRebuild,
            ok: false,
            error: configError,
            persist: false);
        return BlogPublishOutcome(ok: false, error: configError, config: config);
      }
      final content = await _buildContent(config);
      final pushed = await _pushSite(config, content, 'onenote: rebuild site');
      final result = await _recordResult(
        kind: BlogLastResult.kindRebuild,
        ok: true,
        message: pushed.commitSha == null
            ? '站点已是最新，无需推送'
            : '全站已重建并推送到部署仓库',
        detail: _pushDetail(pushed),
        mirrorPending: _willMirror(config),
        notify: !_willMirror(config),
      );
      _maybeMirror(config, pushed.files,
          notebookId: notebookId, resultId: result.id);
      return BlogPublishOutcome(
        ok: true,
        commitSha: pushed.commitSha,
        config: config,
      );
    } on BlogException catch (err) {
      developer.log('fail, 重建站点失败, err: $err');
      await _recordResult(
          kind: BlogLastResult.kindRebuild, ok: false, error: err.message);
      return BlogPublishOutcome(ok: false, error: err.message);
    } catch (err) {
      developer.log('fail, 重建站点失败, err: $err');
      await _recordResult(
          kind: BlogLastResult.kindRebuild, ok: false, error: '重建失败：$err');
      return BlogPublishOutcome(ok: false, error: '重建失败：$err');
    } finally {
      _siteBusy = false;
      rebuilding = false;
      onChanged?.call();
    }
  }

  Future<BlogMirrorOutcome> mirrorNow({
    String? notebookId,
    Uint8List? Function(String sha)? localBlob,
    void Function(String stage, int done, int total)? onProgress,
    bool recordResult = true,
  }) async {
    final config = await configFor(notebookId);
    if (!config.sftpConfigured) {
      if (recordResult) {
        await _recordResult(
            kind: BlogLastResult.kindMirror,
            ok: false,
            error: '未配置服务器（设置 → 博客）',
            persist: false);
      }
      return BlogMirrorOutcome(ran: false, error: '未配置服务器（设置 → 博客）');
    }
    if (_mirrorBusy) {
      if (recordResult) {
        await _recordResult(
            kind: BlogLastResult.kindMirror,
            ok: false,
            error: '已有镜像在进行中',
            persist: false);
      }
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
        siteStore: _store(config.effectiveDeployRepo, config.token),
        localBlob: localBlob,
        connect: _sftpConnect,
        lastState: BlogMirrorState.decode(await db.getSetting(stateKey)),
        knownFingerprint: await db.getSetting(fpKey),
        rememberFingerprint: (fp) => db.setSetting(fpKey, fp),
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
      if (recordResult) {
        await _recordResult(
          kind: BlogLastResult.kindMirror,
          ok: outcome.ok,
          message: outcome.ok ? '镜像完成' : '',
          error: outcome.error,
          detail: '上传 ${outcome.uploaded} 个文件 · 删除 ${outcome.removed} 个',
        );
      }
      return outcome;
    } finally {
      _mirrorBusy = false;
      mirroring = false;
      onChanged?.call();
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