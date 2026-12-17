import 'dart:convert';

import '../data/app_db.dart';

class BlogException implements Exception {
  BlogException(this.message);

  final String message;

  @override
  String toString() => message;
}

class BlogConfig {
  const BlogConfig({
    this.token = '',
    this.siteUrl = '',
    this.deployRepo = '',
    this.deployBranch = '',
    this.sftpHost = '',
    this.sftpPort = '',
    this.sftpUser = '',
    this.sftpPass = '',
    this.sftpKey = '',
    this.sftpKeyPass = '',
    this.sftpDir = '',
    this.mirrorEnabled = true,
  });

  static const defaultDeployBranch = 'master';
  static const defaultSftpPort = '22';

  final String token;
  final String siteUrl;
  final String deployRepo;
  final String deployBranch;
  final String sftpHost;
  final String sftpPort;
  final String sftpUser;
  final String sftpPass;
  final String sftpKey;
  final String sftpKeyPass;
  final String sftpDir;
  final bool mirrorEnabled;

  static String normalizeRepo(String raw) {
    var v = raw.trim();
    for (final prefix in [
      'https://github.com/',
      'http://github.com/',
      'git@github.com:',
      'github.com/',
    ]) {
      if (v.startsWith(prefix)) {
        v = v.substring(prefix.length);
        break;
      }
    }
    if (v.endsWith('.git')) {
      v = v.substring(0, v.length - 4);
    }
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  static String normalizeSiteUrl(String raw) {
    var v = raw.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    if (v.isEmpty) {
      return v;
    }
    if (!v.startsWith('http://') && !v.startsWith('https://')) {
      v = 'https://$v';
    }
    return v;
  }

  static bool repoValid(String repo) {
    final parts = repo.split('/');
    return parts.length == 2 && parts.every((p) => p.isNotEmpty);
  }

  bool get publishConfigured =>
      repoValid(effectiveDeployRepo) && token.trim().isNotEmpty;

  String get effectiveSiteUrl => normalizeSiteUrl(siteUrl);

  String get effectiveDeployRepo => normalizeRepo(deployRepo);

  String get effectiveDeployBranch =>
      deployBranch.trim().isEmpty ? defaultDeployBranch : deployBranch.trim();

  bool get sftpConfigured =>
      sftpHost.trim().isNotEmpty &&
      sftpUser.trim().isNotEmpty &&
      sftpDir.trim().isNotEmpty &&
      (sftpPass.isNotEmpty || sftpKey.trim().isNotEmpty);

  int get effectiveSftpPort =>
      int.tryParse(sftpPort.trim()) ?? int.parse(defaultSftpPort);

  BlogConfig mergedWith(BlogOverride? override) {
    if (override == null || !override.enabled) {
      return this;
    }
    String pick(String own, String base) => own.trim().isEmpty ? base : own;
    return BlogConfig(
      token: pick(override.token, token),
      siteUrl: pick(override.siteUrl, siteUrl),
      deployRepo: pick(override.deployRepo, deployRepo),
      deployBranch: pick(override.deployBranch, deployBranch),
      sftpHost: pick(override.sftpHost, sftpHost),
      sftpPort: pick(override.sftpPort, sftpPort),
      sftpUser: pick(override.sftpUser, sftpUser),
      sftpPass: pick(override.sftpPass, sftpPass),
      sftpKey: pick(override.sftpKey, sftpKey),
      sftpKeyPass: pick(override.sftpKeyPass, sftpKeyPass),
      sftpDir: pick(override.sftpDir, sftpDir),
      mirrorEnabled: override.mirrorEnabled ?? mirrorEnabled,
    );
  }

  static BlogConfig fromSettings(Map<String, String> settings) => BlogConfig(
        token: settings[AppDb.blogTokenKey] ?? '',
        siteUrl: settings[AppDb.blogSiteUrlKey] ?? '',
        deployRepo: settings[AppDb.blogDeployRepoKey] ?? '',
        deployBranch: settings[AppDb.blogDeployBranchKey] ?? '',
        sftpHost: settings[AppDb.blogSftpHostKey] ?? '',
        sftpPort: settings[AppDb.blogSftpPortKey] ?? '',
        sftpUser: settings[AppDb.blogSftpUserKey] ?? '',
        sftpPass: settings[AppDb.blogSftpPassKey] ?? '',
        sftpKey: settings[AppDb.blogSftpKeyKey] ?? '',
        sftpKeyPass: settings[AppDb.blogSftpKeyPassKey] ?? '',
        sftpDir: settings[AppDb.blogSftpDirKey] ?? '',
        mirrorEnabled: settings[AppDb.blogMirrorEnabledKey] != '0',
      );

  Map<String, String> toSettings() => {
        AppDb.blogTokenKey: token,
        AppDb.blogSiteUrlKey: siteUrl,
        AppDb.blogDeployRepoKey: deployRepo,
        AppDb.blogDeployBranchKey: deployBranch,
        AppDb.blogSftpHostKey: sftpHost,
        AppDb.blogSftpPortKey: sftpPort,
        AppDb.blogSftpUserKey: sftpUser,
        AppDb.blogSftpPassKey: sftpPass,
        AppDb.blogSftpKeyKey: sftpKey,
        AppDb.blogSftpKeyPassKey: sftpKeyPass,
        AppDb.blogSftpDirKey: sftpDir,
        AppDb.blogMirrorEnabledKey: mirrorEnabled ? '1' : '0',
      };
}

class BlogOverride {
  const BlogOverride({
    this.enabled = false,
    this.token = '',
    this.siteUrl = '',
    this.deployRepo = '',
    this.deployBranch = '',
    this.sftpHost = '',
    this.sftpPort = '',
    this.sftpUser = '',
    this.sftpPass = '',
    this.sftpKey = '',
    this.sftpKeyPass = '',
    this.sftpDir = '',
    this.mirrorEnabled,
  });

  final bool enabled;
  final String token;
  final String siteUrl;
  final String deployRepo;
  final String deployBranch;
  final String sftpHost;
  final String sftpPort;
  final String sftpUser;
  final String sftpPass;
  final String sftpKey;
  final String sftpKeyPass;
  final String sftpDir;
  final bool? mirrorEnabled;

  static BlogOverride? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      String s(String key) => json[key] as String? ?? '';
      return BlogOverride(
        enabled: json['enabled'] == true,
        token: s('token'),
        siteUrl: s('siteUrl'),
        deployRepo: s('deployRepo'),
        deployBranch: s('deployBranch'),
        sftpHost: s('sftpHost'),
        sftpPort: s('sftpPort'),
        sftpUser: s('sftpUser'),
        sftpPass: s('sftpPass'),
        sftpKey: s('sftpKey'),
        sftpKeyPass: s('sftpKeyPass'),
        sftpDir: s('sftpDir'),
        mirrorEnabled: json['mirrorEnabled'] as bool?,
      );
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
        'enabled': enabled,
        if (token.isNotEmpty) 'token': token,
        if (siteUrl.isNotEmpty) 'siteUrl': siteUrl,
        if (deployRepo.isNotEmpty) 'deployRepo': deployRepo,
        if (deployBranch.isNotEmpty) 'deployBranch': deployBranch,
        if (sftpHost.isNotEmpty) 'sftpHost': sftpHost,
        if (sftpPort.isNotEmpty) 'sftpPort': sftpPort,
        if (sftpUser.isNotEmpty) 'sftpUser': sftpUser,
        if (sftpPass.isNotEmpty) 'sftpPass': sftpPass,
        if (sftpKey.isNotEmpty) 'sftpKey': sftpKey,
        if (sftpKeyPass.isNotEmpty) 'sftpKeyPass': sftpKeyPass,
        if (sftpDir.isNotEmpty) 'sftpDir': sftpDir,
        if (mirrorEnabled != null) 'mirrorEnabled': mirrorEnabled,
      });
}

class BlogPublishRecord {
  const BlogPublishRecord({
    required this.path,
    required this.filename,
    required this.title,
    required this.dateMs,
    required this.tags,
    required this.publishedAt,
    this.extraFront = const [],
    this.page = 'post',
  });

  final String path;
  final String filename;
  final String title;
  final int dateMs;
  final List<String> tags;
  final int publishedAt;
  final List<String> extraFront;
  final String page;

  bool get isAbout => page == 'about';

  static BlogPublishRecord? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return BlogPublishRecord(
        path: json['path'] as String? ?? '',
        filename: json['filename'] as String? ?? '',
        title: json['title'] as String? ?? '',
        dateMs: (json['dateMs'] as num?)?.toInt() ?? 0,
        tags: [
          for (final t in (json['tags'] as List? ?? [])) t as String,
        ],
        publishedAt: (json['publishedAt'] as num?)?.toInt() ?? 0,
    extraFront: [
      for (final l in (json['extraFront'] as List? ?? [])) l as String,
    ],
        page: json['page'] as String? ?? 'post',
      );
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
        'path': path,
        'filename': filename,
        'title': title,
        'dateMs': dateMs,
        'tags': tags,
        'publishedAt': publishedAt,
    if (extraFront.isNotEmpty) 'extraFront': extraFront,
        if (page != 'post') 'page': page,
  });

  String? permalink(String siteUrl) {
    final base = BlogConfig.normalizeSiteUrl(siteUrl);
    if (base.isEmpty) {
      return null;
    }
    if (isAbout) {
      return '$base/about/';
    }
    if (dateMs <= 0 || filename.isEmpty) {
      return null;
    }
    final d = DateTime.fromMillisecondsSinceEpoch(dateMs);
    String two(int v) => v.toString().padLeft(2, '0');
    return '$base/${d.year}/${two(d.month)}/${two(d.day)}/'
        '${Uri.encodeComponent(filename)}/';
  }
}

class BlogPostMeta {
  const BlogPostMeta({
    required this.title,
    required this.filename,
    required this.dateMs,
    required this.tags,
    this.extraFront = const [],
    this.page = 'post',
  });

  final String title;
  final String filename;
  final int dateMs;
  final List<String> tags;
  final List<String> extraFront;
  final String page;

  static String slugOf(String title) {
    final cleaned = title
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|#%\[\]{}()]+'), '')
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-');
    final trimmed = cleaned.replaceAll(RegExp(r'^-+|-+$'), '');
    return trimmed.isEmpty ? 'post' : trimmed;
  }
}
class BlogLastResult {
  const BlogLastResult({
    required this.id,
    required this.kind,
    required this.ok,
    required this.atMs,
    this.message = '',
    this.error,
    this.detail = '',
    this.title,
    this.link,
    this.mirrorPending = false,
    this.mirrorOk,
    this.mirrorError,
    this.mirrorAtMs,
  });

  final int id;
  final String kind;
  final bool ok;
  final int atMs;
  final String message;
  final String? error;
  final String detail;
  final String? title;
  final String? link;
  final bool mirrorPending;
  final bool? mirrorOk;
  final String? mirrorError;
  final int? mirrorAtMs;

  static const kindPublish = 'publish';
  static const kindUnpublish = 'unpublish';
  static const kindRebuild = 'rebuild';
  static const kindMirror = 'mirror';

  String get kindLabel {
    switch (kind) {
      case kindPublish:
        return '发布';
      case kindUnpublish:
        return '撤回';
      case kindMirror:
        return '镜像';
      default:
        return '重建';
    }
  }

  String get statusLabel =>
      !ok ? '失败' : (mirrorOk == false ? '部分成功' : '成功');

  String get mirrorSuffix {
    if (mirrorPending) {
      return '，镜像进行中…';
    }
    if (mirrorOk == true) {
      return '，镜像完成';
    }
    if (mirrorOk == false) {
      return '，镜像失败：${mirrorError ?? '未知原因'}';
    }
    return '';
  }

  String get body {
    if (!ok) {
      return error ?? '未知原因';
    }
    final counts = detail.isEmpty ? '' : ' · $detail';
    return '$message$counts$mirrorSuffix';
  }

  String get notice => ok ? body : (error ?? '$kindLabel失败');

  String line(String time) => '上次$kindLabel · $time · $statusLabel：$body';

  BlogLastResult withMirrorResult({
    required bool ok,
    String? error,
    int? atMs,
  }) =>
      BlogLastResult(
        id: id,
        kind: kind,
        ok: this.ok,
        atMs: this.atMs,
        message: message,
        error: this.error,
        detail: detail,
        title: title,
        link: link,
        mirrorOk: ok,
        mirrorError: error,
        mirrorAtMs: atMs,
      );

  static BlogLastResult? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return BlogLastResult(
        id: (json['id'] as num?)?.toInt() ?? 0,
        kind: json['kind'] as String? ?? kindRebuild,
        ok: json['ok'] as bool? ?? false,
        atMs: (json['atMs'] as num?)?.toInt() ?? 0,
        message: json['message'] as String? ?? '',
        error: json['error'] as String?,
        detail: json['detail'] as String? ?? '',
        title: json['title'] as String?,
        link: json['link'] as String?,
        mirrorPending: json['mirrorPending'] as bool? ?? false,
        mirrorOk: json['mirrorOk'] as bool?,
        mirrorError: json['mirrorError'] as String?,
        mirrorAtMs: (json['mirrorAtMs'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
        'id': id,
        'kind': kind,
        'ok': ok,
        'atMs': atMs,
        'message': message,
        if (error != null) 'error': error,
        'detail': detail,
        if (title != null) 'title': title,
        if (link != null) 'link': link,
        if (mirrorPending) 'mirrorPending': mirrorPending,
        if (mirrorOk != null) 'mirrorOk': mirrorOk,
        if (mirrorError != null) 'mirrorError': mirrorError,
        if (mirrorAtMs != null) 'mirrorAtMs': mirrorAtMs,
      });
}
