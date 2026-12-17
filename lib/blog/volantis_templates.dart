import 'dart:convert';

import 'markdown_html.dart';
import 'site_model.dart';
import 'volantis_assets.dart';

const String volantisThemeVersion = '6.8.3';
const String volantisThemeUrl =
    'https://github.com/volantis-x/hexo-theme-volantis/';
const String _effects = 'shadow floatable blur';

class VolantisSite {
  VolantisSite({
    required this.identity,
    required this.siteUrl,
    required this.posts,
    required this.assets,
    this.about,
  });

  final SiteIdentity identity;
  final String siteUrl;
  final List<SitePost> posts;
  final SitePost? about;
  final VolantisAssets assets;

  String get siteHost => Uri.parse(siteUrl).host;

  List<SitePost> get homePosts =>
      posts.where((p) => !p.extras.hideInList).toList();

  List<SitePost> get recentPosts {
    final list = posts.where((p) => p.title.isNotEmpty).toList()
      ..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    return list.take(10).toList();
  }

  Map<String, int> get tagCounts {
    final counts = <String, int>{};
    for (final post in posts) {
      for (final tag in post.tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    return counts;
  }

  String tagHref(String tag) => '/tags/${Uri.encodeComponent(tag)}/';

  String absolute(String href) => '$siteUrl$href';
}

class SiteRenderedPost {
  SiteRenderedPost(this.post, this.result, this.excerptHtml, this.excerptPlain);

  final SitePost post;
  final MarkdownRenderResult result;
  final String excerptHtml;
  final String excerptPlain;
}

Map<String, SiteRenderedPost> renderAllPosts(
  VolantisSite site, {
  String Function(String imgTag, String src)? imgWrap,
}) {
  final map = <String, SiteRenderedPost>{};
  final all = [...site.posts, if (site.about != null) site.about!];
  for (final post in all) {
    final result = renderSiteMarkdown(post.markdown,
        siteHost: site.siteHost, hexoCode: false, imgWrap: imgWrap);
    final more = siteSplitMore(post.markdown);
    String excerptHtml;
    String excerptPlain;
    if (more != null) {
      final part = renderSiteMarkdown(more,
          siteHost: site.siteHost, hexoCode: false, imgWrap: imgWrap);
      excerptHtml = _wrapStandaloneImages(part.html);
      excerptPlain = part.plainText;
    } else {
      excerptHtml = '';
      excerptPlain = siteAutoExcerpt(result.plainText, maxChars: 200);
    }
    map[post.noteId] = SiteRenderedPost(
        post,
        MarkdownRenderResult(
          html: _wrapStandaloneImages(result.html),
          toc: result.toc,
          plainText: result.plainText,
        ),
        excerptHtml,
        excerptPlain);
  }
  return map;
}

String _wrapStandaloneImages(String html) {
  return html.replaceAllMapped(
    RegExp(r'<p>(<img\b[^>]*>)</p>'),
    (m) {
      final img = m.group(1)!;
      final alt = RegExp(r'alt="([^"]*)"').firstMatch(img)?.group(1) ?? '';
      return '<div class="img-wrap"><div class="img-bg">$img</div>'
          '<span class="image-caption">$alt</span></div>';
    },
  );
}

String _esc(String value) => siteHtmlEscape(value);

String _fmtDateCn(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}年${d.month}月${d.day}日';
}

String _fmtDateDash(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${siteTwoDigits(d.month)}-${siteTwoDigits(d.day)}';
}

String _fmtMonthDay(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${siteTwoDigits(d.month)}-${siteTwoDigits(d.day)}';
}

String _iso(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();

const Map<String, String> _navMenu = {
  '博客': '/',
  '标签': '/tags/',
  '归档': '/archives/',
  '关于': '/about/',
};

const Map<String, String> _navIcons = {
  '博客': 'fa-solid fa-rss',
  '标签': 'fa-solid fa-tags',
  '归档': 'fa-solid fa-archive',
  '关于': 'fa-solid fa-info-circle',
};

const Map<String, String> _coverFeatures = {
  '博客': '1f4f0',
  '标签': '1f516',
  '归档': '1f5c3',
  '关于': '2139',
};

String _actionOf(String href) {
  final stripped = href.replaceAll(RegExp(r'[/|%.]'), '');
  return stripped.isEmpty ? 'home' : stripped;
}

String _globalConfig(VolantisSite site) {
  final search = {
    'hits_empty': '找不到您查询的内容：\${query}',
    'hits_stats': '找到 \${hits} 条结果，用时 \${time} 毫秒',
    'normal': '输入关键词搜索',
    'hits_found': '找到 \${totalResults} 个相关结果',
    'history': '搜索历史',
    'no_history': '暂无搜索历史',
    'clear_history': '清除历史',
    'filter_all': '全部',
    'filter_posts': '文章',
    'filter_pages': '页面',
    'filter_tags': '标签',
    'searching': '搜索中...',
    'placeholder_search': '搜索文章、标签或分类...',
    'label_posts': '文章',
    'label_pages': '页面',
    'label_tags': '标签',
    'no_title': '无标题',
    'config_invalid': '搜索配置无效，请检查设置。',
  };
  final config = {
    'root': '/',
    'debug': false,
    'default': {
      'avatar': '/img/placeholder/3442075.svg',
      'link': '/img/placeholder/8f277b4ee0ecd.svg',
      'cover': '/img/placeholder/76b86c0226ffd.svg',
      'image': '/img/placeholder/2659360.svg',
      'image_onerror': '/img/placeholder/2659360.svg',
    },
    'scroll_behavior': 'smooth',
    'cdn': {
      'jquery': '/js/vendor/jquery.min.js',
      'izitoast_css': '/css/vendor/iziToast.min.css',
      'izitoast_js': '/js/vendor/iziToast.min.js',
      'fancybox_css': '/css/vendor/fancybox.css',
      'fancybox_js': '/js/vendor/fancybox.umd.js',
    },
    'sidebar': {
      'webinfo': {
        'lastupd': {'enable': false, 'friendlyShow': true},
        'runtime': {'data': '', 'unit': ''},
      },
    },
    'plugins': {
      'message': {
        'enable': true,
        'icon': {
          'default': 'fa-solid fa-info-circle light-blue',
          'quection': 'fa-solid fa-question-circle light-blue',
        },
        'time': {'default': 5000, 'quection': 20000},
        'position': 'topRight',
      },
    },
    'tag_plugins': {'chat': ''},
    'search': {'dataPath': '/content.json'},
    'languages': {'search': search},
  };
  return 'volantis.debug = false;\n'
      'volantis.GLOBAL_CONFIG = ${jsonEncode(config)};\n'
      'volantis.GLOBAL_CONFIG.lastupdate = new Date(0);';
}

String volantisHead(
  VolantisSite site, {
  required String title,
  required String description,
  required String canonicalHref,
  String robots = 'index,follow, max-image-preview:large',
}) {
  final canonical = site.absolute(canonicalHref);
  return '<head hexo-theme="$volantisThemeUrl#$volantisThemeVersion">'
      '<meta name="generator" content="onenote">'
      '<meta name="Volantis" content="$volantisThemeVersion">'
      '<meta charset="utf-8">'
      '<meta name="robots" content="$robots">'
      '<link rel="canonical" href="${_esc(canonical)}">'
      '<meta name="renderer" content="webkit">'
      '<meta name="force-rendering" content="webkit">'
      '<meta http-equiv="X-UA-Compatible" content="IE=Edge,chrome=1">'
      '<meta name="HandheldFriendly" content="True">'
      '<meta name="mobile-web-app-capable" content="yes">'
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=5">'
      '<meta content="black-translucent" name="apple-mobile-web-app-status-bar-style">'
      '<meta content="telephone=no" name="format-detection">'
      '<meta name="theme-color" content="#f4f4f4" media="(prefers-color-scheme: light)">'
      '<meta name="theme-color" content="#121212" media="(prefers-color-scheme: dark)">'
      '<link rel="shortcut icon" type="image/png" href="/img/favicon.png">'
      '<link rel="apple-touch-icon" sizes="180x180" href="/img/favicon.png">'
      '<title>${_esc(title)}</title>'
      '<meta name="description" content="${_esc(description)}">'
      '<meta property="og:title" content="${_esc(title)}">'
      '<meta property="og:description" content="${_esc(description)}">'
      '<meta property="og:url" content="${_esc(canonical)}">'
      '<meta property="og:site_name" content="${_esc(site.identity.title)}">'
      '<meta property="og:type" content="website">'
      '<meta property="og:image" content="${_esc(site.identity.avatar)}">'
      '<style>${site.assets.firstCss}</style>'
      '<link rel="stylesheet" href="/css/style.css" media="print" onload="this.media=\'all\';this.onload=null">'
      '<noscript><link rel="stylesheet" href="/css/style.css"></noscript>'
      '<script>let userColorScheme=localStorage.getItem("color-scheme");'
      'if(userColorScheme){document.documentElement.setAttribute("color-scheme",userColorScheme);}</script>'
      '<script>${site.assets.globalJs}</script>'
      '<script>${_globalConfig(site)}</script>'
      '</head>';
}

String _menuItem(String name, String href, {String? icon}) {
  final action = _actionOf(href);
  final iconHtml = icon == null ? '' : '<i class="$icon fa-fw"></i>';
  return '<li><a class="menuitem flat-box faa-parent animated-hover" '
      'href="$href" title="$name" active-action="action-$action">'
      '$iconHtml$name</a></li>';
}

String volantisHeader(VolantisSite site, {required bool hasToc}) {
  final menu = StringBuffer();
  final phoneMenu = StringBuffer();
  _navMenu.forEach((name, href) {
    if (name == '关于' && site.about == null) {
      return;
    }
    menu.write(_menuItem(name, href, icon: _navIcons[name]));
    phoneMenu.write(_menuItem(name, href, icon: _navIcons[name]));
  });
  const darkToggle = '<li><a class="menuitem flat-box header toggle-mode-btn">'
      '<i class="fa-solid fa-circle-half-stroke fa-fw"></i>昼夜</a></li>';
  menu.write(darkToggle);
  phoneMenu.write(darkToggle);
  final tocSwitch = hasToc
      ? '<li><a id="s-toc" class="s-toc fa-solid fa-list fa-fw" target="_self" title="toc"></a></li>'
      : '';
  return '<header itemscope itemtype="http://schema.org/WPHeader" id="l_header" '
      'class="l_header auto $_effects">'
      '<div class="container"><div id="wrapper">'
      '<div class="nav-sub"><p class="title"></p>'
      '<ul class="switcher nav-list-h m-phone" id="pjax-header-nav-list">'
      '$tocSwitch</ul></div>'
      '<div class="nav-main">'
      '<a class="title flat-box" target="_self" href="/">'
      '<img no-lazy alt="logo" class="logo" src="/img/favicon.png">'
      '${_esc(site.identity.title)}</a>'
      '<div class="menu navigation"><ul class="nav-list-h m-pc">$menu</ul></div>'
      '<div class="m_search">'
      '<form name="searchform" class="form u-search-form">'
      '<i class="icon fa-solid fa-search fa-fw"></i>'
      '<input type="text" class="input u-search-input" placeholder="Search...">'
      '</form></div>'
      '<ul class="switcher nav-list-h m-phone">'
      '<li><a class="s-search fa-solid fa-search fa-fw" target="_self" title="search"></a></li>'
      '<li><a class="s-menu fa-solid fa-bars fa-fw" target="_self" title="menu"></a>'
      '<ul class="menu-phone list-v navigation white-box">$phoneMenu</ul></li>'
      '</ul>'
      '</div></div></div></header>';
}

String volantisCover(VolantisSite site, {required bool full}) {
  final features = StringBuffer();
  _coverFeatures.forEach((name, emoji) {
    if (name == '关于' && site.about == null) {
      return;
    }
    final href = _navMenu[name]!;
    features.write('<a href="$href" active-action="action-${_actionOf(href)}">'
        '<img alt="img" src="/img/twemoji/$emoji.svg"><p>$name</p></a>');
  });
  return '<div class="cover-wrapper dock" id="${full ? 'full' : 'half'}">'
      '<div class="cover-bg lazyload placeholder" '
      'data-bg="${_esc(site.identity.coverImg)}"></div>'
      '<div class="cover-body"><div class="top">'
      '<p class="title">${_esc(site.identity.title)}</p>'
      '<p class="subtitle">${_esc(site.identity.subtitle)}</p>'
      '</div><div class="bottom"><div class="menu navigation">'
      '<div class="list-h">$features</div></div></div></div>'
      '${full ? '<div id="scroll-down"><i class="fa fa-chevron-down scroll-down-effects"></i></div>' : ''}'
      '</div>';
}

String _widgetHeader(String icon, String title, {String? url}) {
  final inner = '<i class="$icon fa-fw" aria-hidden="true"></i>'
      '<span class="name">${_esc(title)}</span>';
  final body = url == null ? inner : '<a href="$url">$inner</a>';
  return '<header>$body</header>';
}

String _bloggerWidget(VolantisSite site) {
  final id = site.identity;
  return '<section class="widget blogger desktop mobile $_effects pjax">'
      '<div class="content">'
      '<a class="avatar flat-box rectangle" href="${site.about == null ? '/' : '/about/'}">'
      '<img no-lazy src="${_esc(id.avatar)}" alt="avatar"></a>'
      '<div class="text"><h2>${_esc(id.author)}</h2>'
      '<p>${_esc(id.subtitle)}</p></div>'
      '<div class="social-wrapper">'
      '<a href="https://github.com/afret0" class="social fa-brands fa-github flat-btn" '
      'target="_blank" rel="external nofollow noopener noreferrer"></a>'
      '</div></div></section>';
}

String _tagcloudLinks(VolantisSite site) {
  final counts = site.tagCounts;
  if (counts.isEmpty) {
    return '';
  }
  final names = counts.keys.toList()..sort();
  final values = counts.values.toList();
  final minCount = values.reduce((a, b) => a < b ? a : b);
  final maxCount = values.reduce((a, b) => a > b ? a : b);
  double ratio(int count) => maxCount == minCount
      ? 0.5
      : (count - minCount) / (maxCount - minCount);
  int lerpChannel(int a, int b, double t) => (a + (b - a) * t).round();
  final out = StringBuffer();
  for (final name in names) {
    final t = ratio(counts[name]!);
    final size = (14 + (24 - 14) * t).toStringAsFixed(2);
    final color = '#${lerpChannel(0x99, 0x55, t).toRadixString(16).padLeft(2, '0') * 3}';
    out.write('<a href="${site.tagHref(name)}" '
        'style="font-size: ${size}px; color: $color;">${_esc(name)}</a>');
  }
  return out.toString();
}

String _tagcloudWidget(VolantisSite site) {
  final links = _tagcloudLinks(site);
  if (links.isEmpty) {
    return '';
  }
  return '<section class="widget tagcloud desktop mobile $_effects pjax">'
      '${_widgetHeader('fa-solid fa-tags', '热门标签', url: '/tags/')}'
      '<div class="content">$links</div></section>';
}

String _recentWidget(VolantisSite site) {
  final recent = site.recentPosts;
  if (recent.isEmpty) {
    return '';
  }
  final items = StringBuffer();
  for (final post in recent) {
    items.write('<a class="item title" href="${post.href}">'
        '<span class="title">${_esc(post.title)}</span></a>');
  }
  return '<section class="widget recent desktop mobile $_effects pjax">'
      '${_widgetHeader('fa-solid fa-clock', '最近更新')}'
      '<div class="content">'
      '<widget class="widget-wrapper recent post-list">'
      '<div class="widget-body fs14">$items</div></widget>'
      '</div></section>';
}

String volantisTocHtml(List<SiteTocEntry> entries) {
  if (entries.isEmpty) {
    return '';
  }
  final out = StringBuffer('<ol class="toc">');
  final counters = <int, int>{};
  var openLevel = 1;
  for (final entry in entries) {
    final level = entry.level.clamp(1, 6);
    if (level > openLevel) {
      for (var l = openLevel + 1; l <= level; l++) {
        out.write('<ol class="toc-child">');
        counters[l] = 0;
      }
    } else if (level < openLevel) {
      for (var l = openLevel; l > level; l--) {
        out.write('</li></ol>');
        counters.remove(l);
      }
      out.write('</li>');
    } else {
      out.write('</li>');
    }
    counters[level] = (counters[level] ?? 0) + 1;
    final number = List.generate(
        level, (i) => counters[i + 1] ?? 1).join('.');
    out.write('<li class="toc-item toc-level-$level">'
        '<a class="toc-link" href="#${_esc(entry.id)}">'
        '<span class="toc-number">$number.</span> '
        '<span class="toc-text">${_esc(entry.text)}</span></a>');
    openLevel = level;
  }
  for (var l = openLevel; l >= 1; l--) {
    out.write('</li></ol>');
  }
  return out.toString();
}

String _tocWidget(List<SiteTocEntry> entries) {
  final toc = volantisTocHtml(entries);
  if (toc.isEmpty) {
    return '';
  }
  return '<section class="widget toc-wrapper toc desktop mobile $_effects" id="toc-div">'
      '<div class="content">$toc</div></section>';
}

String volantisSidebar(
  VolantisSite site, {
  required List<String> widgets,
  List<SiteTocEntry> toc = const [],
}) {
  final normal = StringBuffer();
  final sticky = StringBuffer();
  for (final name in widgets) {
    switch (name) {
      case 'blogger':
        normal.write(_bloggerWidget(site));
      case 'tagcloud':
        normal.write(_tagcloudWidget(site));
      case 'recent':
        normal.write(_recentWidget(site));
      case 'toc':
        sticky.write(_tocWidget(toc));
    }
  }
  return '<aside id="l_side" itemscope itemtype="http://schema.org/WPSideBar">'
      '$normal<div class="widget-sticky pjax">$sticky</div></aside>';
}

String volantisFooter(VolantisSite site) {
  final id = site.identity;
  return '<footer class="footer clearfix" itemscope itemtype="http://schema.org/WPFooter">'
      '<br><br><br>'
      '<div class="social-wrapper" itemprop="about" itemscope itemtype="http://schema.org/Thing">'
      '<a href="https://github.com/afret0" class="social flat-btn" target="_blank" '
      'rel="external nofollow noopener noreferrer" itemprop="url">'
      '<img alt="avatar" src="${_esc(id.avatar)}" style="border-radius:120px"></a></div>'
      '<div><p>博客内容遵循 <a href="https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans" '
      'target="_blank" rel="external nofollow noopener noreferrer">署名-非商业性使用-相同方式共享 4.0 国际 '
      '(CC BY-NC-SA 4.0) 协议</a></p></div>'
      '本站使用 <a href="$volantisThemeUrl#$volantisThemeVersion" target="_blank" '
      'class="codename">Volantis</a> 作为主题'
      '<div class="copyright"><p><a href="/">Copyright © 2026 ${_esc(id.author)}</a></p>'
      '<p>${_esc(id.footerMotto)}</p></div>'
      '</footer>';
}

String volantisScripts(VolantisSite site) {
  return '<div>'
      '<script>volantis.css("/css/vendor/fontawesome/all.min.css");</script>'
      '<script src="/js/app.js"></script>'
      '<script>${_darkModeScript()}</script>'
      '<script defer src="/js/vendor/lazyload.min.js"></script>'
      '<script>window.lazyLoadOptions={elements_selector:".lazyload",threshold:0};'
      'window.addEventListener("LazyLoad::Initialized",function(event){'
      'window.lazyLoadInstance=event.detail.instance;},false);'
      'document.addEventListener("DOMContentLoaded",function(){lazyLoadInstance.update();});</script>'
      '<script>${_scrollRevealScript()}</script>'
      '<script>${_tocScript()}</script>'
      '<script>${_slowNetworkScript()}</script>'
      '<script>${_searchBootstrap()}</script>'
      '<script>volantis.css("/css/vendor/hljs-github.min.css");'
      'volantis.css("/css/vendor/hljs-github-dark.min.css");'
      'volantis.js("/js/vendor/highlight.min.js").then(()=>{'
      'volantis.requestAnimationFrame(hljs.highlightAll)});'
      'function pjax_highlightjs_copyCode(){'
      'if(!(document.querySelector(".highlight .code pre")||document.querySelector(".article pre code"))){return;}'
      'VolantisApp.utilCopyCode(".highlight .code pre, .article pre code");}'
      'volantis.requestAnimationFrame(pjax_highlightjs_copyCode);</script>'
      '</div>';
}

String _darkModeScript() => '''
const rootElement=document.documentElement;
const darkModeStorageKey="color-scheme";
const rootElementDarkModeAttributeName="color-scheme";
const setLS=(k,v)=>{localStorage.setItem(k,v);};
const removeLS=(k)=>{localStorage.removeItem(k);};
const getLS=(k)=>{return localStorage.getItem(k);};
const getModeFromCSSMediaQuery=()=>{return window.matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light";};
const resetRootDarkModeAttributeAndLS=()=>{rootElement.removeAttribute(rootElementDarkModeAttributeName);removeLS(darkModeStorageKey);};
const validColorModeKeys={dark:true,light:true};
const applyCustomDarkModeSettings=(mode)=>{
  const currentSetting=mode||getLS(darkModeStorageKey);
  getCustomDarkMode();
  if(currentSetting===getModeFromCSSMediaQuery()){resetRootDarkModeAttributeAndLS();}
  else if(validColorModeKeys[currentSetting]){rootElement.setAttribute(rootElementDarkModeAttributeName,currentSetting);}
  else{resetRootDarkModeAttributeAndLS();}
};
const invertDarkModeObj={dark:"light",light:"dark"};
const getCustomDarkMode=()=>{
  let currentSetting=getLS(darkModeStorageKey);
  if(validColorModeKeys[currentSetting]){currentSetting=invertDarkModeObj[currentSetting];}
  else if(currentSetting===null){currentSetting=invertDarkModeObj[getModeFromCSSMediaQuery()];}
  else{return;}
  if(currentSetting=="dark"){volantis.dark.mode="light";}else{volantis.dark.mode="dark";}
};
const toggleCustomDarkMode=()=>{
  let currentSetting=getLS(darkModeStorageKey);
  if(validColorModeKeys[currentSetting]){currentSetting=invertDarkModeObj[currentSetting];}
  else if(currentSetting===null){currentSetting=invertDarkModeObj[getModeFromCSSMediaQuery()];}
  else{return;}
  setLS(darkModeStorageKey,currentSetting);
  return currentSetting;
};
volantis.dark.toggle=()=>{
  const mode=toggleCustomDarkMode();
  applyCustomDarkModeSettings(mode);
  volantis.dark.method.toggle.start();
};
function bindToggleButton(){
  var btn=document.querySelectorAll("#wrapper .toggle-mode-btn,#rightmenu-wrapper .toggle-mode-btn");
  btn.forEach(function(e){volantis.dom.\$(e).on('click',volantis.dark.toggle);});
}
applyCustomDarkModeSettings();
document.addEventListener("DOMContentLoaded",()=>{volantis.requestAnimationFrame(bindToggleButton);});
volantis.pjax.push(bindToggleButton,"dark_bindToggleButton");
const darkModelListeners={
  dark:(mediaQueryList)=>{if(mediaQueryList.matches){volantis.dark.mode="dark";}volantis.dark.method.toggle.start();},
  light:(mediaQueryList)=>{if(mediaQueryList.matches){volantis.dark.mode="light";}volantis.dark.method.toggle.start();}
};
window.matchMedia('(prefers-color-scheme: dark)').addListener(darkModelListeners.dark);
window.matchMedia('(prefers-color-scheme: light)').addListener(darkModelListeners.light);
''';

String _scrollRevealScript() => '''
function pjax_scrollrebeal(){
  ScrollReveal().reveal("#l_main .reveal",{distance:"32px",duration:"800",interval:"100",scale:"1",easing:"ease-out"});
}
function init_scrollrebeal(){
  if(typeof ScrollReveal==="undefined"){volantis.js("/js/vendor/scrollreveal.min.js").then(pjax_scrollrebeal);}
  else{pjax_scrollrebeal();}
}
document.addEventListener("DOMContentLoaded",init_scrollrebeal);
volantis.pjax.push(init_scrollrebeal,"scrollreveal");
''';

String _tocScript() => '''
function listenSidebarTOC(){
  const navItems=document.querySelectorAll(".toc li");
  if(!navItems.length)return;
  const targets=[];
  Array.from(navItems).forEach((element)=>{
    const link=element.querySelector(".toc-link");
    const target=document.getElementById(
      link.getAttribute("href")?decodeURI(link.getAttribute("href")).replace("#",""):link.getAttribute("toc-action")?.split("toc-")[1]
    );
    targets.push(target);
    if(link.getAttribute("href")){
      link.setAttribute("toc-action","toc-"+decodeURI(link.getAttribute("href")).replace("#",""));
      link.removeAttribute("href");
    }
    if(target&&target.id){
      link.addEventListener("click",(event)=>{
        event.preventDefault();
        volantis.scroll.to(target,{addTop:5,observer:true});
        history.pushState(null,document.title,"#"+target.id);
      });
    }
    return target;
  });
  function activateNavByIndex(target){
    if(target.classList.contains("active-current"))return;
    document.querySelectorAll(".toc .active").forEach((element)=>{
      element.classList.remove("active","active-current");
    });
    target.classList.add("active","active-current");
    let parent=target.parentNode;
    while(!parent.matches(".toc")){
      if(parent.matches("li"))parent.classList.add("active");
      parent=parent.parentNode;
    }
  }
  volantis.activateNavIndex=0;
  activateNavByIndex(navItems[volantis.activateNavIndex]);
  if(targets[0]){
    volantis.scroll.push(volantis.debounce(()=>{
      if(targets[0].getBoundingClientRect().top>=0){
        volantis.activateNavIndex=0;
      }else if(targets[targets.length-1].getBoundingClientRect().top<0){
        volantis.activateNavIndex=targets.length-1;
      }else{
        for(let index=0;index<targets.length;index++){
          const target0=targets[index];
          const target1=targets[(index+1)%targets.length];
          if(target0.getBoundingClientRect().top<0&&target1.getBoundingClientRect().top>=0){
            volantis.activateNavIndex=index;
            break;
          }
        }
      }
      activateNavByIndex(navItems[volantis.activateNavIndex]);
    }),"sidebar-toc");
  }
}
document.addEventListener("DOMContentLoaded",()=>{
  volantis.requestAnimationFrame(listenSidebarTOC);
});
volantis.pjax.push(listenSidebarTOC,"listenSidebarTOC");
''';

String _slowNetworkScript() => '''
document.onreadystatechange=function(){
  if(document.readyState=='complete'){
    const {saveData,effectiveType}=navigator.connection||navigator.mozConnection||navigator.webkitConnection||{};
    if(getComputedStyle(document.querySelector("#safearea"),null)["display"]=="none"||saveData||/2g/.test(effectiveType)){
      document.querySelectorAll(".reveal").forEach(function(e){
        e.style["opacity"]="1";
      });
      document.querySelector("#safearea").style["display"]="block";
    }
  }
};
''';

String _searchBootstrap() => '''
async function loadSearchScript(){return volantis.js("/js/search/hexo.js");}
function loadSearchService(){
  loadSearchScript();
  document.querySelectorAll(".input.u-search-input").forEach((e)=>{e.removeEventListener("focus",loadSearchService,false);});
  document.querySelectorAll(".u-search-form").forEach((e)=>{e.addEventListener("submit",(event)=>{event.preventDefault();},false);});
}
function OpenSearch(s){
  if(typeof SearchService==='undefined'){loadSearchScript().then(()=>{SearchService.setQueryText(s);SearchService.search();});}
  else{SearchService.setQueryText(s);SearchService.search();}
}
if(window.location.search&&/^\\?s=/g.test(window.location.search)){
  let queryText=decodeURI(window.location.search).replace(/\\ /g,"-").replace(/^\\?s=/g,"");
  OpenSearch(queryText);
}
document.querySelectorAll(".input.u-search-input").forEach((e)=>{e.addEventListener("focus",loadSearchService,false);});
''';

String volantisPageShell(
  VolantisSite site, {
  required String title,
  required String description,
  required String canonicalHref,
  required String body,
  required List<String> sidebarWidgets,
  List<SiteTocEntry> toc = const [],
  String cover = 'none',
  bool isPage = false,
  String robots = 'index,follow, max-image-preview:large',
}) {
  final hasCover = cover != 'none';
  final header = volantisHeader(site, hasToc: toc.isNotEmpty);
  final styledHeader = hasCover
      ? header.replaceFirst('class="l_header auto $_effects"',
          'class="l_header auto $_effects" style="opacity: 0"')
      : header.replaceFirst('class="l_header auto $_effects"',
          'class="l_header auto $_effects show"');
  final coverHtml = hasCover
      ? '<div id="l_cover">${volantisCover(site, full: cover == 'full')}</div>'
      : '<div id="l_cover"></div>';
  final sidebar = volantisSidebar(site, widgets: sidebarWidgets, toc: toc);
  final pdata = '<pjax><script>window.pdata={};pdata.ispage=$isPage;'
      'pdata.commentPath="";pdata.commentPlaceholder="";pdata.commentConfig={};'
      '</script></pjax>';
  return '<!DOCTYPE html>'
      '<html lang="zh-CN">'
      '${volantisHead(site, title: title, description: description, canonicalHref: canonicalHref, robots: robots)}'
      '<body itemscope itemtype="http://schema.org/WebPage">'
      '$styledHeader'
      '<div id="l_body">$coverHtml<div id="safearea">'
      '<div class="body-wrapper">$body$sidebar$pdata</div>'
      '${volantisFooter(site)}'
      '<a id="s-top" class="fa-solid fa-arrow-up fa-fw" title="top"></a>'
      '</div></div>'
      '${volantisScripts(site)}'
      '</body></html>';
}

String volantisPostCard(VolantisSite site, SiteRenderedPost rendered) {
  final post = rendered.post;
  final pinned = post.extras.stickyWeight > 0;
  final pin = pinned
      ? '<div class="pin"><img alt="${_esc(post.title)}" src="/img/twemoji/1f4cc.svg"></div>'
      : '';
  final desc = rendered.excerptHtml.isNotEmpty
      ? rendered.excerptHtml
      : _esc(rendered.excerptPlain);
  final tags = StringBuffer();
  if (post.tags.isNotEmpty) {
    tags.write('<span class="dot"></span>');
    tags.write(post.tags
        .map((t) => '<a class="category-link" href="${site.tagHref(t)}" rel="tag">${_esc(t)}</a>')
        .join('<span class="sep"></span>'));
  }
  return '<div class="post-wrapper">'
      '<div class="post post-v3 white-box reveal $_effects" itemscope itemtype="http://schema.org/Article">'
      '<link itemprop="mainEntityOfPage" href="${_esc(site.absolute(post.href))}">'
      '$pin'
      '<h2 class="article-title" itemprop="name headline">'
      '<a href="${post.href}" itemprop="url">${_esc(post.title)}</a></h2>'
      '<div class="md article-desc" itemprop="articleBody">$desc</div>'
      '<div class="meta-v3" line_style="solid"><div>'
      '<time class="update-time" itemprop="dateModified" datetime="${_iso(post.updatedMs)}" '
      'title="${_fmtDateCn(post.updatedMs)}">${_fmtDateDash(post.updatedMs)}</time>'
      '$tags</div>'
      '<div><a class="readmore" href="${post.href}">阅读全文</a></div>'
      '</div></div></div>';
}

String volantisPostList(
  VolantisSite site,
  List<SiteRenderedPost> rendered, {
  int current = 1,
  int total = 1,
  String prevLink = '',
  String nextLink = '',
}) {
  final cards = StringBuffer('<section class="post-list">');
  for (final item in rendered) {
    cards.write(volantisPostCard(site, item));
  }
  cards.write('</section>');
  if (total > 1) {
    cards.write('<br><div class="prev-next">');
    if (prevLink.isNotEmpty) {
      cards.write('<a class="prev" rel="prev" href="$prevLink">'
          '<section class="post prev white-box $_effects">'
          '<i class="fa-solid fa-chevron-left" aria-hidden="true"></i>&nbsp;上一页&nbsp;</section></a>');
    }
    cards.write('<p class="current">$current / $total</p>');
    if (nextLink.isNotEmpty) {
      cards.write('<a class="next" rel="next" href="$nextLink">'
          '<section class="post next white-box $_effects">'
          '&nbsp;下一页&nbsp;<i class="fa-solid fa-chevron-right" aria-hidden="true"></i></section></a>');
    }
    cards.write('</div>');
  }
  return cards.toString();
}

String volantisArticleMetaTop(VolantisSite site, SitePost post) {
  final id = site.identity;
  return '<div class="article-meta" id="top">'
      '<h1 class="title allow-select" itemprop="name headline">${_esc(post.title)}</h1>'
      '<div class="new-meta-box">'
      '<div class="new-meta-item author" itemprop="author" itemscope itemtype="http://schema.org/Person">'
      '<a itemprop="url" class="author" href="/" rel="nofollow" alt="author">'
      '<img itemprop="image" src="${_esc(id.avatar)}" alt="author">'
      '<p itemprop="name">${_esc(id.author)}</p></a></div>'
      '<div class="new-meta-item date" itemprop="dateCreated datePublished" datetime="${_iso(post.dateMs)}">'
      '<a class="notlink"><i class="fa-solid fa-calendar-alt fa-fw" aria-hidden="true"></i>'
      '<p>发布于：${_fmtDateCn(post.dateMs)}</p></a></div>'
      '</div></div>';
}

String volantisArticleMetaBottom(VolantisSite site, SitePost post) {
  final tags = post.tags
      .map((t) => '<div class="new-meta-item meta-tags">'
          '<a class="tag" href="${site.tagHref(t)}" rel="nofollow">'
          '<i class="fa-solid fa-hashtag fa-fw" aria-hidden="true"></i>'
          '<p>${_esc(t)}</p></a></div>')
      .join(' ');
  return '<div class="article-meta" id="bottom"><div class="new-meta-box">'
      '<div class="new-meta-item date" itemprop="dateModified" datetime="${_iso(post.updatedMs)}">'
      '<a class="notlink"><i class="fa-solid fa-edit fa-fw" aria-hidden="true"></i>'
      '<p>更新于：${_fmtDateCn(post.updatedMs)}</p></a></div>'
      '$tags'
      '${post.tags.isEmpty ? '' : '<span hidden itemprop="keywords">${_esc(post.tags.join(' '))}</span>'}'
      '</div></div>';
}

String volantisArticle(
  VolantisSite site,
  SiteRenderedPost rendered, {
  SiteRenderedPost? prev,
  SiteRenderedPost? next,
  bool isPostLayout = true,
}) {
  final post = rendered.post;
  final layout = isPostLayout ? 'post' : 'page';
  final prevNext = StringBuffer();
  if (prev != null || next != null) {
    prevNext.write('<div class="prev-next">');
    if (prev != null) {
      prevNext.write('<a class="prev" href="${prev.post.href}">'
          '<p class="title"><i class="fa-solid fa-chevron-left" aria-hidden="true"></i>'
          '${_esc(prev.post.title)}</p>'
          '<p class="content">${_esc(siteAutoExcerpt(prev.excerptPlain.isNotEmpty ? prev.excerptPlain : prev.result.plainText, maxChars: 100))}</p></a>');
    }
    if (next != null) {
      prevNext.write('<a class="next" href="${next.post.href}">'
          '<p class="title">${_esc(next.post.title)}'
          '<i class="fa-solid fa-chevron-right" aria-hidden="true"></i></p>'
          '<p class="content">${_esc(siteAutoExcerpt(next.excerptPlain.isNotEmpty ? next.excerptPlain : next.result.plainText, maxChars: 100))}</p></a>');
    }
    prevNext.write('</div>');
  }
  return '<article itemscope itemtype="http://schema.org/Article" '
      'class="article post white-box reveal md $_effects article-type-$layout" id="$layout">'
      '<link itemprop="mainEntityOfPage" href="${_esc(site.absolute(post.href))}">'
      '<span hidden itemprop="publisher" itemscope itemtype="http://schema.org/Organization">'
      '<meta itemprop="name" content="${_esc(site.identity.title)}"></span>'
      '${volantisArticleMetaTop(site, post)}'
      '<div id="layoutHelper-page-plugins"></div>'
      '<div id="post-body" itemprop="articleBody">${rendered.result.html}</div>'
      '${volantisArticleMetaBottom(site, post)}'
      '$prevNext'
      '</article>';
}

String volantisArchiveBody(VolantisSite site, List<SitePost> posts) {
  final out = StringBuffer(
      '<article id="arc" class="post article white-box reveal $_effects">');
  var year = -1;
  for (final post in posts) {
    final y = DateTime.fromMillisecondsSinceEpoch(post.dateMs).year;
    if (y != year) {
      year = y;
      out.write('<h2>$y</h2>');
    }
    out.write('<div class="timenode"><a class="meta" href="${post.href}">'
        '<time>${_fmtMonthDay(post.dateMs)}</time>${_esc(post.title)}</a></div>');
  }
  out.write('</article>');
  return out.toString();
}

String volantisTagCloudBody(VolantisSite site) {
  final counts = site.tagCounts;
  final names = counts.keys.toList()
    ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  final items = StringBuffer('<ul class="tag-list" itemprop="keywords">');
  for (final name in names) {
    items.write('<li class="tag-list-item">'
        '<a class="tag-list-link" href="${site.tagHref(name)}" rel="tag">${_esc(name)}</a>'
        '<span class="tag-list-count">${counts[name]}</span></li>');
  }
  items.write('</ul>');
  return '<div class="post-wrapper">'
      '<article id="tag" class="post article white-box reveal $_effects">'
      '<h2>标签</h2><div class="all-tags">$items</div><br>'
      '</article></div>';
}