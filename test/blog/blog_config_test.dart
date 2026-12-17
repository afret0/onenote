import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_config.dart';

void main() {
  group('normalize', () {
    test('repo strips urls and .git', () {
      expect(BlogConfig.normalizeRepo('https://github.com/afret0/myblog'),
          'afret0/myblog');
      expect(BlogConfig.normalizeRepo('git@github.com:afret0/myblog.git'),
          'afret0/myblog');
      expect(BlogConfig.normalizeRepo(' afret0/myblog/ '), 'afret0/myblog');
      expect(BlogConfig.repoValid('afret0/myblog'), isTrue);
      expect(BlogConfig.repoValid('myblog'), isFalse);
      expect(BlogConfig.repoValid('a/b/c'), isFalse);
    });

    test('site url adds scheme and strips trailing slash', () {
      expect(BlogConfig.normalizeSiteUrl('blog.afreto.top/'),
          'https://blog.afreto.top');
      expect(BlogConfig.normalizeSiteUrl('http://1.2.3.4:8080/'),
          'http://1.2.3.4:8080');
      expect(BlogConfig.normalizeSiteUrl(''), '');
    });

  });

  group('effective defaults', () {
    test('deploy defaults', () {
      const config = BlogConfig(
          deployRepo: 'afret0/afret0.github.io', token: 't');
      expect(config.effectiveDeployRepo, 'afret0/afret0.github.io');
      expect(config.effectiveDeployBranch, 'master');
      expect(config.effectiveSftpPort, 22);
      expect(config.publishConfigured, isTrue);
      expect(
          const BlogConfig(deployRepo: 'afret0', token: 't')
              .publishConfigured,
          isFalse);
    });

    test('publish requires deploy repo and token', () {
      expect(
          const BlogConfig(deployRepo: 'afret0/afret0.github.io')
              .publishConfigured,
          isFalse);
      expect(const BlogConfig(token: 't').publishConfigured, isFalse);
      expect(
          const BlogConfig(deployRepo: 'not-a-repo', token: 't')
              .publishConfigured,
          isFalse);
    });

    test('sftp requires host user dir and a credential', () {
      const base =
          BlogConfig(sftpHost: 'h', sftpUser: 'u', sftpDir: '/var/www');
      expect(base.sftpConfigured, isFalse);
      expect(
          const BlogConfig(
                  sftpHost: 'h',
                  sftpUser: 'u',
                  sftpDir: '/var/www',
                  sftpPass: 'p')
              .sftpConfigured,
          isTrue);
      expect(
          const BlogConfig(
                  sftpHost: 'h',
                  sftpUser: 'u',
                  sftpDir: '/var/www',
                  sftpKey: '-----BEGIN...')
              .sftpConfigured,
          isTrue);
    });

  });

  group('override merge', () {
    const global = BlogConfig(
      deployRepo: 'afret0/afret0.github.io',
      token: 'global-token',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'global-host',
      sftpUser: 'u',
      sftpPass: 'p',
      sftpDir: '/var/www',
      mirrorEnabled: true,
    );

    test('disabled or null override keeps global', () {
      expect(global.mergedWith(null), same(global));
      expect(
          global
              .mergedWith(const BlogOverride(
                  enabled: false, deployRepo: 'other/repo'))
              .deployRepo,
          'afret0/afret0.github.io');
    });

    test('empty fields fall back, filled fields win', () {
      final merged = global.mergedWith(const BlogOverride(
        enabled: true,
        deployRepo: 'other/other.github.io',
        mirrorEnabled: false,
      ));
      expect(merged.deployRepo, 'other/other.github.io');
      expect(merged.token, 'global-token');
      expect(merged.siteUrl, 'https://blog.afreto.top');
      expect(merged.sftpHost, 'global-host');
      expect(merged.mirrorEnabled, isFalse);
      expect(merged.effectiveDeployRepo, 'other/other.github.io');
      expect(
          global
              .mergedWith(const BlogOverride(enabled: true))
              .effectiveDeployRepo,
          'afret0/afret0.github.io');
    });

    test('override json roundtrip keeps only filled fields', () {
      const override = BlogOverride(
          enabled: true, deployRepo: 'other/blog', mirrorEnabled: false);
      final decoded = BlogOverride.decode(override.encode())!;
      expect(decoded.enabled, isTrue);
      expect(decoded.deployRepo, 'other/blog');
      expect(decoded.token, '');
      expect(decoded.mirrorEnabled, isFalse);
      expect(BlogOverride.decode(''), isNull);
      expect(BlogOverride.decode('not json'), isNull);
      expect(
          BlogOverride.decode(const BlogOverride(enabled: true).encode())!
              .mirrorEnabled,
          isNull);
    });
  });

  group('publish record', () {
    test('encode decode roundtrip', () {
      const record = BlogPublishRecord(
        path: 'source/_posts/hello.md',
        filename: 'hello',
        title: '你好',
        dateMs: 1700000000000,
        tags: ['dart', 'flutter'],
        publishedAt: 1700000001000,
      );
      final decoded = BlogPublishRecord.decode(record.encode())!;
      expect(decoded.path, record.path);
      expect(decoded.filename, 'hello');
      expect(decoded.title, '你好');
      expect(decoded.tags, ['dart', 'flutter']);
      expect(BlogPublishRecord.decode(null), isNull);
      expect(BlogPublishRecord.decode('{bad'), isNull);
    });

    test('extra front lines roundtrip, legacy records default empty', () {
      const record = BlogPublishRecord(
        path: 'source/_posts/a.md',
        filename: 'a',
        title: 'a',
        dateMs: 1,
        tags: [],
        publishedAt: 2,
        extraFront: ['hideInList: true', 'isTop: true'],
      );
      expect(BlogPublishRecord.decode(record.encode())!.extraFront,
          ['hideInList: true', 'isTop: true']);
      final legacy = BlogPublishRecord.decode('{"path":"p","filename":"f",'
          '"title":"t","dateMs":1,"tags":[],"publishedAt":2}')!;
      expect(legacy.extraFront, isEmpty);
    });

    test('about page roundtrip and permalink', () {
      const record = BlogPublishRecord(
        path: 'about/index.html',
        filename: 'about',
        title: '关于',
        dateMs: 1,
        tags: [],
        publishedAt: 2,
        page: 'about',
      );
      final decoded = BlogPublishRecord.decode(record.encode())!;
      expect(decoded.page, 'about');
      expect(decoded.permalink('https://blog.afreto.top'),
          'https://blog.afreto.top/about/');
      expect(
          BlogPublishRecord.decode('{"path":"p","filename":"f",'
                  '"title":"t","dateMs":1,"tags":[],"publishedAt":2}')!
              .page,
          'post');
    });

    test('permalink follows year/month/day/title', () {
      final date = DateTime(2026, 12, 7, 9, 30);
      final record = BlogPublishRecord(
        path: 'source/_posts/游记.md',
        filename: '游记',
        title: '游记',
        dateMs: date.millisecondsSinceEpoch,
        tags: const [],
        publishedAt: 0,
      );
      expect(
          record.permalink('https://blog.afreto.top'),
          'https://blog.afreto.top/2026/12/07/'
          '${Uri.encodeComponent('游记')}/');
      expect(record.permalink(''), isNull);
    });
  });

  group('slug', () {
    test('strips illegal chars and collapses whitespace', () {
      expect(BlogPostMeta.slugOf('Hello World'), 'Hello-World');
      expect(BlogPostMeta.slugOf('a/b:c*d?'), 'abcd');
      expect(BlogPostMeta.slugOf('  多  空格  '), '多-空格');
      expect(BlogPostMeta.slugOf('???'), 'post');
      expect(BlogPostMeta.slugOf('中文标题'), '中文标题');
    });
  });
}