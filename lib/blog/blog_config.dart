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
    this.repo = '',
    this.branch = '',
    this.token = '',
    this.postsDir = '',
    this.imgDir = '',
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

  static const defaultBranch = 'master';
  static const defaultPostsDir = 'source/_posts';
  static const defaultImgDir = 'source/img';
  static const defaultDeployBranch = 'master';
  static const defaultSftpPort = '22';

  final String repo;
  final String branch;
  final String token;
  final String postsDir;
  final String imgDir;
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

  static String normalizeDir(String raw) {
    var v = raw.trim();
    while (v.startsWith('/')) {
      v = v.substring(1);
    }
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  static bool repoValid(String repo) {
    final parts = repo.split('/');
    return parts.length == 2 && parts.every((p) => p.isNotEmpty);
  }

  bool get publishConfigured =>
      repoValid(normalizeRepo(repo)) && token.trim().isNotEmpty;

  String get effectiveRepo => normalizeRepo(repo);

  String get effectiveBranch =>
      branch.trim().isEmpty ? defaultBranch : branch.trim();

  String get effectivePostsDir =>
      normalizeDir(postsDir).isEmpty ? defaultPostsDir : normalizeDir(postsDir);

  String get effectiveImgDir =>
      normalizeDir(imgDir).isEmpty ? defaultImgDir : normalizeDir(imgDir);

  String get effectiveSiteUrl => normalizeSiteUrl(siteUrl);

  String get effectiveDeployRepo {
    final v = normalizeRepo(deployRepo);
    if (v.isNotEmpty) {
      return v;
    }
    final owner = effectiveRepo.split('/').first;
    return owner.isEmpty ? '' : '$owner/$owner.github.io';
  }

  String get effectiveDeployBranch =>
      deployBranch.trim().isEmpty ? defaultDeployBranch : deployBranch.trim();

  bool get sftpConfigured =>
      sftpHost.trim().isNotEmpty &&
      sftpUser.trim().isNotEmpty &&
      sftpDir.trim().isNotEmpty &&
      (sftpPass.isNotEmpty || sftpKey.trim().isNotEmpty);

  int get effectiveSftpPort =>
      int.tryParse(sftpPort.trim()) ?? int.parse(defaultSftpPort);

  String imgSitePath(String sha, String ext) {
    var dir = effectiveImgDir;
    if (dir.startsWith('source/')) {
      dir = dir.substring('source/'.length);
    }
    return '/$dir/$sha$ext';
  }

  BlogConfig mergedWith(BlogOverride? override) {
    if (override == null || !override.enabled) {
      return this;
    }
    String pick(String own, String base) => own.trim().isEmpty ? base : own;
    return BlogConfig(
      repo: pick(override.repo, repo),
      branch: pick(override.branch, branch),
      token: pick(override.token, token),
      postsDir: pick(override.postsDir, postsDir),
      imgDir: pick(override.imgDir, imgDir),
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
        repo: settings[AppDb.blogRepoKey] ?? '',
        branch: settings[AppDb.blogBranchKey] ?? '',
        token: settings[AppDb.blogTokenKey] ?? '',
        postsDir: settings[AppDb.blogPostsDirKey] ?? '',
        imgDir: settings[AppDb.blogImgDirKey] ?? '',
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
        AppDb.blogRepoKey: repo,
        AppDb.blogBranchKey: branch,
        AppDb.blogTokenKey: token,
        AppDb.blogPostsDirKey: postsDir,
        AppDb.blogImgDirKey: imgDir,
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
    this.repo = '',
    this.branch = '',
    this.token = '',
    this.postsDir = '',
    this.imgDir = '',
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
  final String repo;
  final String branch;
  final String token;
  final String postsDir;
  final String imgDir;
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
        repo: s('repo'),
        branch: s('branch'),
        token: s('token'),
        postsDir: s('postsDir'),
        imgDir: s('imgDir'),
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
        if (repo.isNotEmpty) 'repo': repo,
        if (branch.isNotEmpty) 'branch': branch,
        if (token.isNotEmpty) 'token': token,
        if (postsDir.isNotEmpty) 'postsDir': postsDir,
        if (imgDir.isNotEmpty) 'imgDir': imgDir,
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
  });

  final String path;
  final String filename;
  final String title;
  final int dateMs;
  final List<String> tags;
  final int publishedAt;
  final List<String> extraFront;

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
  });

  String? permalink(String siteUrl) {
    final base = BlogConfig.normalizeSiteUrl(siteUrl);
    if (base.isEmpty || dateMs <= 0 || filename.isEmpty) {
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
  });

  final String title;
  final String filename;
  final int dateMs;
  final List<String> tags;
  final List<String> extraFront;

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