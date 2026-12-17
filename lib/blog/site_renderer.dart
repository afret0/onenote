import 'dart:convert';
import 'dart:typed_data';

import 'markdown_html.dart';
import 'site_model.dart';
import 'volantis_templates.dart';

const int sitePerPage = 10;

Map<String, Uint8List> renderSite(VolantisSite site) {
  final rendered = renderAllPosts(
    site,
    imgWrap: (tag, src) => tag.replaceFirst('<img', '<img fancybox'),
  );
  final posts = [...site.posts]..sort(compareSitePosts);
  final home = posts.where((p) => !p.extras.hideInList).toList();
  final files = <String, Uint8List>{};

  void put(String path, String html) {
    files[path] = Uint8List.fromList(utf8.encode(html));
  }

  final pageCount = home.isEmpty ? 1 : (home.length + sitePerPage - 1) ~/ sitePerPage;
  for (var page = 1; page <= pageCount; page++) {
    final slice = home.skip((page - 1) * sitePerPage).take(sitePerPage).toList();
    final items = slice.map((p) => rendered[p.noteId]!).toList();
    final prevLink = page <= 1
        ? ''
        : (page == 2 ? '/' : '/page/${page - 1}/');
    final nextLink = page >= pageCount ? '' : '/page/${page + 1}/';
    final body = '<div id="l_main" class="l_main">'
        '<div class="post-wrapper">'
        '${volantisPostList(site, items, current: page, total: pageCount, prevLink: prevLink, nextLink: nextLink)}'
        '</div></div>';
    final href = page == 1 ? '/' : '/page/$page/';
    put(page == 1 ? 'index.html' : 'page/$page/index.html',
        volantisPageShell(
      site,
      title: '${site.identity.title} - ${site.identity.subtitle}',
      description: site.identity.subtitle,
      canonicalHref: href,
      body: body,
      sidebarWidgets: const ['blogger', 'tagcloud', 'recent'],
      cover: page == 1 ? 'full' : 'none',
    ));
  }

  final byDate = [...site.posts]
    ..sort((a, b) {
      final date = b.dateMs.compareTo(a.dateMs);
      return date != 0 ? date : a.slug.compareTo(b.slug);
    });
  for (var i = 0; i < byDate.length; i++) {
    final post = byDate[i];
    final item = rendered[post.noteId]!;
    final prev = i > 0 ? rendered[byDate[i - 1].noteId] : null;
    final next = i + 1 < byDate.length ? rendered[byDate[i + 1].noteId] : null;
    final body = '<div id="l_main" class="l_main">'
        '${volantisArticle(site, item, prev: prev, next: next)}'
        '</div>';
    put(post.indexPath, volantisPageShell(
      site,
      title: '${post.title} - ${site.identity.title}',
      description: item.excerptPlain,
      canonicalHref: post.href,
      body: body,
      sidebarWidgets: const ['toc', 'recent'],
      toc: item.result.toc,
      isPage: true,
    ));
  }

  put('archives/index.html', volantisPageShell(
    site,
    title: '归档 - ${site.identity.title}',
    description: site.identity.subtitle,
    canonicalHref: '/archives/',
    body: '<div id="l_main" class="l_main">'
        '${volantisArchiveBody(site, byDate)}'
        '</div>',
    sidebarWidgets: const ['blogger', 'recent'],
    cover: 'half',
  ));

  put('tags/index.html', volantisPageShell(
    site,
    title: '标签 - ${site.identity.title}',
    description: site.identity.subtitle,
    canonicalHref: '/tags/',
    body: '<div id="l_main" class="l_main">'
        '${volantisTagCloudBody(site)}'
        '</div>',
    sidebarWidgets: const ['blogger', 'recent'],
  ));

  final tagNames = site.tagCounts.keys.toList()..sort();
  for (final tag in tagNames) {
    final tagged = byDate.where((p) => p.tags.contains(tag)).toList();
    final items = tagged.map((p) => rendered[p.noteId]!).toList();
    put('tags/${Uri.encodeComponent(tag)}/index.html', volantisPageShell(
      site,
      title: '标签: $tag - ${site.identity.title}',
      description: site.identity.subtitle,
      canonicalHref: site.tagHref(tag),
      body: '<div id="l_main" class="l_main">'
          '<div class="post-wrapper">'
          '<article class="post white-box reveal" id="tag">'
          '<h2>标签: ${siteHtmlEscape(tag)}</h2>'
          '</article>'
          '${volantisPostList(site, items)}'
          '</div></div>',
      sidebarWidgets: const ['blogger', 'recent'],
    ));
  }

  if (site.about != null) {
    final about = site.about!;
    final item = rendered[about.noteId]!;
    put(about.indexPath, volantisPageShell(
      site,
      title: '${about.title} - ${site.identity.title}',
      description: item.excerptPlain,
      canonicalHref: about.href,
      body: '<div id="l_main" class="l_main">'
          '${volantisArticle(site, item, isPostLayout: false)}'
          '</div>',
      sidebarWidgets: const ['recent'],
      isPage: true,
    ));
  }

  put('404.html', volantisPageShell(
    site,
    title: '页面不存在 - ${site.identity.title}',
    description: site.identity.subtitle,
    canonicalHref: '/404.html',
    robots: 'noindex,follow',
    body: '<div id="l_main" class="l_main">'
        '<article class="post article white-box reveal md" id="page">'
        '<h1 class="title">404</h1>'
        '<div id="post-body"><p>页面不存在或已被移除。</p>'
        '<p><a href="/">返回首页</a></p></div>'
        '</article></div>',
    sidebarWidgets: const ['recent'],
  ));

  files['content.json'] =
      Uint8List.fromList(utf8.encode(jsonEncode(_searchIndex(site, rendered, byDate))));

  for (final entry in site.assets.files.entries) {
    files[entry.key] = entry.value;
  }
  return files;
}

Map<String, dynamic> _searchIndex(
  VolantisSite site,
  Map<String, SiteRenderedPost> rendered,
  List<SitePost> byDate,
) {
  Map<String, dynamic> entryOf(SitePost post, {bool withTags = false}) {
    final item = rendered[post.noteId]!;
    final map = <String, dynamic>{
      'title': post.title,
      'permalink': site.absolute(post.href),
      'date': DateTime.fromMillisecondsSinceEpoch(post.dateMs).toIso8601String(),
      'updated':
          DateTime.fromMillisecondsSinceEpoch(post.updatedMs).toIso8601String(),
      'text': item.result.plainText,
      'excerpt': item.excerptPlain,
    };
    if (withTags) {
      map['tags'] = post.tags
          .map((t) => {'name': t, 'permalink': site.absolute(site.tagHref(t))})
          .toList();
    }
    return map;
  }

  final posts = [...byDate]
    ..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
  return {
    'pages': [if (site.about != null) entryOf(site.about!)],
    'posts': posts.map((p) => entryOf(p, withTags: true)).toList(),
    'tags': (site.tagCounts.keys.toList()..sort())
        .map((t) => {'name': t, 'permalink': site.absolute(site.tagHref(t))})
        .toList(),
  };
}