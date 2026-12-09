import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/markdown_headings.dart';

void main() {
  test('只收 H1–H3, H4 及更深不参与', () {
    const content = '# alpha\n## beta\n### gamma\n#### delta\n##### eps\n###### zeta\n';
    expect(markdownHeadingSearchText(content), 'alpha\nbeta\ngamma');
    expect(markdownHeadingSearchText(content, maxLevel: 1), 'alpha');
  });

  test('setext 标题与引用/列表内的标题同样收录', () {
    const content = 'alpha\n===\n\nbeta\n---\n\n> ## gamma\n\n- ### delta\n';
    expect(markdownHeadingSearchText(content), 'alpha\nbeta\ngamma\ndelta');
  });

  test('代码块里的似标题不算标题', () {
    const content = '# real\n\n```\n# fake\n## fake2\n```\n\n    # indented\n';
    expect(markdownHeadingSearchText(content), 'real');
  });

  test('标题取渲染文本, 去掉强调/代码/链接标记', () {
    const content = '## **bold** `code` [link](https://example.com)\n';
    expect(markdownHeadingSearchText(content), 'bold code link');
  });

  test('空正文与无标题正文返回空串', () {
    expect(markdownHeadingSearchText(''), '');
    expect(markdownHeadingSearchText('   \n'), '');
    expect(markdownHeadingSearchText('plain paragraph\n'), '');
  });

  test('异步变体与同步结果一致', () async {
    const content = '# alpha\n## beta\n### gamma\n#### delta\n';
    expect(await markdownHeadingSearchTextAsync(content),
        markdownHeadingSearchText(content));
    expect(await markdownHeadingSearchTextAsync(content, maxLevel: 1), 'alpha');
    expect(await markdownHeadingSearchTextAsync(''), '');
  });
}