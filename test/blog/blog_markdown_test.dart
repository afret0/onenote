import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_markdown.dart';

void main() {
  final shaA = 'a' * 64;
  final shaB = 'b' * 64;
  final pngBytes = Uint8List.fromList(
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 1]);

  BlogRewriteResult rewrite(String content,
          {Map<String, double> widths = const {}}) =>
      blogRewriteAssetRefs(
        content: content,
        assetWidths: widths,
        nameOf: (sha) => sha == shaA ? '照片.png' : null,
        bytesOf: (sha) => sha == shaA ? pngBytes : Uint8List(0),
      );

  group('asset rewrite', () {
    test('image with dragged width becomes img tag', () {
      final result = rewrite('看图 ![照片](onenote-asset://$shaA) 结束',
          widths: {shaA: 420.4});
      expect(
          result.markdown,
          contains('<img src="/img/$shaA.png" alt="照片" width="420">'));
      expect(result.assets.values.single.repoPath, 'img/$shaA.png');
      expect(result.assets.values.single.sitePath, '/img/$shaA.png');
    });

    test('image without width stays markdown', () {
      final result = rewrite('![照片](onenote-asset://$shaA)');
      expect(result.markdown, contains('![照片](/img/$shaA.png)'));
      expect(result.markdown, isNot(contains('<img')));
    });

    test('file link keeps markdown without img', () {
      final result = rewrite('[文档](onenote-asset://$shaB)',
          widths: {shaB: 500});
      expect(result.markdown, contains('[文档](/img/$shaB.bin)'));
      expect(result.markdown, isNot(contains('<img')));
    });

    test('alt text is html escaped in img tag', () {
      final result = rewrite('![a"b<c>](onenote-asset://$shaA)',
          widths: {shaA: 300});
      expect(result.markdown, contains('alt="a&quot;b&lt;c&gt;"'));
    });

    test('same sha twice exports one asset', () {
      final result = rewrite(
          '![1](onenote-asset://$shaA)\n\n![2](onenote-asset://$shaA)');
      expect(result.assets, hasLength(1));
    });

    test('custom img path resolver honored', () {
      final result = blogRewriteAssetRefs(
        content: '![x](onenote-asset://$shaA)',
        assetWidths: const {},
        nameOf: (_) => null,
        bytesOf: (_) => pngBytes,
        imgPathOf: (sha, ext) => '/assets/$sha$ext',
      );
      expect(result.markdown, contains('![x](/assets/$shaA.png)'));
    });

    test('extension falls back to mime sniff then bin', () {
      expect(blogAssetExtension('照片.PNG', Uint8List(0)), '.png');
      expect(blogAssetExtension(null, pngBytes), '.png');
      expect(blogAssetExtension(null, Uint8List.fromList([1, 2, 3])), '.bin');
    });
  });

  group('code protection', () {
    test('fenced code block keeps asset literals', () {
      final result = rewrite(
          '前\n```md\n![x](onenote-asset://$shaA)\n```\n'
          '后 ![y](onenote-asset://$shaA)',
          widths: {shaA: 300});
      expect(result.markdown,
          contains('```md\n![x](onenote-asset://$shaA)\n```'));
      expect(result.markdown, contains('<img src="/img/$shaA.png"'));
      expect(result.assets, hasLength(1));
    });

    test('tilde fence and longer close fence handled', () {
      final result = rewrite(
          '~~~\n![x](onenote-asset://$shaA)\n~~~~\n'
          '![y](onenote-asset://$shaA)');
      expect(result.markdown,
          contains('~~~\n![x](onenote-asset://$shaA)\n~~~~'));
      expect(result.markdown, contains('![y](/img/$shaA.png)'));
    });

    test('inline code keeps asset literals', () {
      final result =
          rewrite('行内 `![x](onenote-asset://$shaA)` 与 ![y](onenote-asset://$shaA)');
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

  test('utf8 body survives rewrite', () {
    final result = rewrite('中文正文 🎉');
    expect(result.markdown, contains('中文正文 🎉'));
  });
}