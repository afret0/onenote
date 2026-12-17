import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_markdown.dart';

void main() {
  final shaA = 'a' * 64;
  final shaB = 'b' * 64;
  final pngBytes = Uint8List.fromList(
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 1]);
  final config = const BlogConfig(
      repo: 'afret0/myblog', token: 't', siteUrl: 'https://blog.afreto.top');
  final meta = BlogPostMeta(
    title: '你好 "世界"',
    filename: 'hello',
    dateMs: DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch,
    tags: const ['dart', '博客'],
  );

  BlogExportResult export(String content,
          {Map<String, double> widths = const {}}) =>
      blogExportMarkdown(
        content: content,
        meta: meta,
        config: config,
        assetWidths: widths,
        nameOf: (sha) => sha == shaA ? '照片.png' : null,
        bytesOf: (sha) => sha == shaA ? pngBytes : Uint8List(0),
      );

  group('front matter', () {
    test('quotes title and lists tags', () {
      final result = export('正文');
      expect(
          result.markdown,
          startsWith('---\n'
              'title: "你好 \\"世界\\""\n'
              'date: 2026-12-07 09:30:00\n'
              'published: true\n'
              'tags:\n'
              '  - "dart"\n'
              '  - "博客"\n'
              '---\n'
              '\n'
              '正文\n'));
      expect(result.assets, isEmpty);
    });

    test('no tags omits tags block', () {
      final result = blogExportMarkdown(
        content: 'x',
        meta: BlogPostMeta(
            title: 't',
            filename: 't',
            dateMs: meta.dateMs,
            tags: const []),
        config: config,
        assetWidths: const {},
        nameOf: (_) => null,
        bytesOf: (_) => null,
      );
      expect(result.markdown, isNot(contains('tags:')));
    });

    test('extra front lines kept after tags before close', () {
      final result = blogExportMarkdown(
        content: 'x',
        meta: BlogPostMeta(
            title: 't',
            filename: 't',
            dateMs: meta.dateMs,
            tags: const ['dart'],
            extraFront: const ['hideInList: true', 'isTop: true', '  ']),
        config: config,
        assetWidths: const {},
        nameOf: (_) => null,
        bytesOf: (_) => null,
      );
      expect(
          result.markdown,
          startsWith('---\n'
              'title: "t"\n'
              'date: 2026-12-07 09:30:00\n'
              'published: true\n'
              'tags:\n'
              '  - "dart"\n'
              'hideInList: true\n'
              'isTop: true\n'
              '---\n'));
    });
  });

  group('asset rewrite', () {
    test('image with dragged width becomes img tag', () {
      final result = export('看图 ![照片](onenote-asset://$shaA) 结束',
          widths: {shaA: 420.4});
      expect(
          result.markdown,
          contains('<img src="/img/$shaA.png" alt="照片" width="420">'));
      expect(result.assets.single.repoPath, 'source/img/$shaA.png');
      expect(result.assets.single.sitePath, '/img/$shaA.png');
    });

    test('image without width stays markdown', () {
      final result = export('![照片](onenote-asset://$shaA)');
      expect(result.markdown, contains('![照片](/img/$shaA.png)'));
      expect(result.markdown, isNot(contains('<img')));
    });

    test('file link keeps markdown without img', () {
      final result = export('[文档](onenote-asset://$shaB)',
          widths: {shaB: 500});
      expect(result.markdown, contains('[文档](/img/$shaB.bin)'));
      expect(result.markdown, isNot(contains('<img')));
    });

    test('alt text is html escaped in img tag', () {
      final result = export('![a"b<c>](onenote-asset://$shaA)',
          widths: {shaA: 300});
      expect(result.markdown, contains('alt="a&quot;b&lt;c&gt;"'));
    });

    test('same sha twice exports one asset', () {
      final result = export(
          '![1](onenote-asset://$shaA)\n\n![2](onenote-asset://$shaA)');
      expect(result.assets, hasLength(1));
    });

    test('extension falls back to mime sniff then bin', () {
      expect(blogAssetExtension('照片.PNG', Uint8List(0)), '.png');
      expect(blogAssetExtension(null, pngBytes), '.png');
      expect(blogAssetExtension(null, Uint8List.fromList([1, 2, 3])), '.bin');
    });
  });

  group('code protection', () {
    test('fenced code block keeps asset literals', () {
      final result = export(
          '前\n```md\n![x](onenote-asset://$shaA)\n```\n'
          '后 ![y](onenote-asset://$shaA)',
          widths: {shaA: 300});
      expect(result.markdown,
          contains('```md\n![x](onenote-asset://$shaA)\n```'));
      expect(result.markdown, contains('<img src="/img/$shaA.png"'));
      expect(result.assets, hasLength(1));
    });

    test('tilde fence and longer close fence handled', () {
      final result = export(
          '~~~\n![x](onenote-asset://$shaA)\n~~~~\n'
          '![y](onenote-asset://$shaA)');
      expect(result.markdown,
          contains('~~~\n![x](onenote-asset://$shaA)\n~~~~'));
      expect(result.markdown, contains('![y](/img/$shaA.png)'));
    });

    test('inline code keeps asset literals', () {
      final result =
          export('行内 `![x](onenote-asset://$shaA)` 与 ![y](onenote-asset://$shaA)');
      expect(result.markdown,
          contains('`![x](onenote-asset://$shaA)`'));
      expect(result.markdown, contains('![y](/img/$shaA.png)'));
    });
  });

  group('date', () {
    test('format parse roundtrip in local timezone', () {
      final ms = DateTime(2026, 1, 2, 3, 4, 5).millisecondsSinceEpoch;
      expect(blogFormatDate(ms), '2026-01-02 03:04:05');
      expect(blogParseDate('2026-01-02 03:04:05'), ms);
      expect(blogParseDate('2026-1-2'),
          DateTime(2026, 1, 2).millisecondsSinceEpoch);
      expect(blogParseDate('2026-01-02T03:04'),
          DateTime(2026, 1, 2, 3, 4).millisecondsSinceEpoch);
    });

    test('invalid dates rejected', () {
      expect(blogParseDate('2026-02-30'), isNull);
      expect(blogParseDate('2026-13-01'), isNull);
      expect(blogParseDate('20260102'), isNull);
      expect(blogParseDate(''), isNull);
    });
  });

  test('utf8 body survives export', () {
    final result = export('中文正文 🎉');
    expect(utf8.encode(result.markdown), isNotEmpty);
    expect(result.markdown, contains('中文正文 🎉'));
  });
}