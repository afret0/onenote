import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/site_model.dart';
import 'package:onenote/blog/site_renderer.dart';
import 'package:onenote/blog/volantis_assets.dart';
import 'package:onenote/blog/volantis_templates.dart';

import 'volantis_fixture.dart';

void main() {
  late VolantisAssets assets;

  setUpAll(() async {
    final fixture = await loadVolantisFixture();
    assets = VolantisAssets(
      fixture,
      globalJs: utf8.decode(fixture['js/global.js']!),
      firstCss: utf8.decode(fixture['css/first.css']!),
    );
  });

  SitePost post(
    String id, {
    DateTime? date,
    int? updated,
    List<String> tags = const ['dart'],
    List<String> extras = const [],
    String markdown = '',
    bool isAbout = false,
  }) {
    final d = date ?? DateTime(2026, 12, 7, 9, 30);
    return SitePost(
      noteId: id,
      title: '文章$id',
      slug: id,
      dateMs: d.millisecondsSinceEpoch,
      updatedMs: updated ?? d.millisecondsSinceEpoch,
      tags: tags,
      extras: SiteFrontExtras.parse(extras),
      markdown: markdown.isEmpty ? '正文 $id' : markdown,
      isAbout: isAbout,
    );
  }

  Map<String, Uint8List> render(List<SitePost> posts, {SitePost? about}) =>
      renderSite(VolantisSite(
        identity: const SiteIdentity(),
        siteUrl: 'https://blog.afreto.top',
        posts: posts,
        assets: assets,
        about: about,
      ));

  String html(Map<String, Uint8List> files, String path) =>
      utf8.decode(files[path]!);

  test('home paginates at 10, prev-next links, cover only first page', () {
    final posts = [
      for (var i = 0; i < 12; i++)
        post('p$i', date: DateTime(2026, 12, 12 - i, 9, 30)),
    ];
    final files = render(posts);
    expect(files.keys, containsAll(['index.html', 'page/2/index.html']));
    expect(files.containsKey('page/3/index.html'), isFalse);
    final page1 = html(files, 'index.html');
    final page2 = html(files, 'page/2/index.html');
    expect('post post-v3'.allMatches(page1).length, 10);
    expect('post post-v3'.allMatches(page2).length, 2);
    expect(page1, contains('<a class="next" rel="next" href="/page/2/">'));
    expect(page1, isNot(contains('class="prev"')));
    expect(page2, contains('<a class="prev" rel="prev" href="/">'));
    expect(page2, isNot(contains('class="next"')));
    expect(page1, isNot(contains('<div id="l_cover"></div>')));
    expect(page2, contains('<div id="l_cover"></div>'));
    expect(page1, contains('文章p0'));
    expect(page2, contains('文章p11'));
  });

  test('isTop pins older post to top of home', () {
    final files = render([
      post('new', date: DateTime(2026, 12, 10)),
      post('pinned', date: DateTime(2026, 1, 1), extras: ['isTop: true']),
    ]);
    final page = html(files, 'index.html');
    expect(page.indexOf('文章pinned'), lessThan(page.indexOf('文章new')));
    expect(page, contains('<div class="pin">'));
  });

  test('article pages carry toc, date-ordered prev-next and fancybox', () {
    final files = render([
      post('old', date: DateTime(2026, 12, 1), markdown: '旧文'),
      post('new',
          date: DateTime(2026, 12, 10),
          markdown: '# 章节\n\n![图](/img/a.png)\n\n正文'),
    ]);
    final newer = html(files, '2026/12/10/new/index.html');
    final older = html(files, '2026/12/01/old/index.html');
    expect(newer, contains('widget toc-wrapper'));
    expect(newer, contains('<a class="next" href="/2026/12/01/old/">'));
    expect(newer, isNot(contains('class="prev"')));
    expect(older, contains('<a class="prev" href="/2026/12/10/new/">'));
    expect(newer, contains('<img fancybox src="/img/a.png"'));
    expect(newer, contains('pdata.ispage=true'));
  });

  test('archives group by year desc with month-day and half cover', () {
    final files = render([
      post('a', date: DateTime(2025, 3, 4)),
      post('b', date: DateTime(2026, 12, 7)),
    ]);
    final arc = html(files, 'archives/index.html');
    expect(arc.indexOf('<h2>2026</h2>'), lessThan(arc.indexOf('<h2>2025</h2>')));
    expect(arc, contains('<time>12-07</time>'));
    expect(arc, contains('<time>03-04</time>'));
    expect(arc, isNot(contains('<div id="l_cover"></div>')));
  });

  test('tag cloud counts and per-tag pages, chinese tag encoded', () {
    final files = render([
      post('a', tags: ['dart', 'flutter']),
      post('b', tags: ['dart']),
      post('c', tags: ['中文']),
    ]);
    final cloud = html(files, 'tags/index.html');
    expect(cloud, contains('<span class="tag-list-count">2</span>'));
    expect(cloud, contains('href="/tags/dart/"'));
    final dart =
        html(files, 'tags/dart/index.html').split('<aside id="l_side"').first;
    expect(dart, contains('文章a'));
    expect(dart, contains('文章b'));
    expect(dart, isNot(contains('文章c')));
    expect(files.containsKey('tags/${Uri.encodeComponent('中文')}/index.html'),
        isTrue);
  });

  test('about page stays out of home list and into search pages', () {
    final files = render(
      [post('a')],
      about: post('about', markdown: '关于我本人', isAbout: true),
    );
    expect(files.containsKey('about/index.html'), isTrue);
    final about = html(files, 'about/index.html');
    expect(about, contains('关于我本人'));
    final homeMain = html(files, 'index.html').split('<aside id="l_side"').first;
    expect(homeMain, isNot(contains('文章about')));
    final index = jsonDecode(utf8.decode(files['content.json']!))
        as Map<String, dynamic>;
    expect((index['pages'] as List).length, 1);
    expect((index['posts'] as List).length, 1);
  });

  test('content.json sorts by updated desc with absolute permalinks', () {
    final files = render([
      post('old',
          date: DateTime(2026, 1, 1),
          updated: DateTime(2026, 12, 20).millisecondsSinceEpoch),
      post('new', date: DateTime(2026, 12, 10), tags: ['dart', 'flutter']),
    ]);
    final index = jsonDecode(utf8.decode(files['content.json']!))
        as Map<String, dynamic>;
    final posts = (index['posts'] as List).cast<Map<String, dynamic>>();
    expect(posts.first['permalink'], 'https://blog.afreto.top/2026/01/01/old/');
    expect(posts.first['text'], contains('正文 old'));
    final tags = (posts.last['tags'] as List).cast<Map<String, dynamic>>();
    expect(tags.first['name'], 'dart');
    expect(tags.first['permalink'], 'https://blog.afreto.top/tags/dart/');
    expect((index['tags'] as List).length, 2);
  });

  test('about nav appears only when about published', () {
    final without = html(render([post('a')]), 'index.html');
    expect(without, isNot(contains('href="/about/"')));
    final with_ = html(
        render([post('a')], about: post('about', isAbout: true)), 'index.html');
    expect(with_, contains('href="/about/"'));
  });

  test('404 page is noindex and assets are merged', () {
    final files = render([post('a')]);
    final notFound = html(files, '404.html');
    expect(notFound, contains('noindex,follow'));
    expect(notFound, contains('页面不存在'));
    expect(files.containsKey('css/style.css'), isTrue);
    expect(files.containsKey('js/app.js'), isTrue);
    expect(files.containsKey('LICENSE-Volantis.txt'), isTrue);
  });
}