import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

typedef BlogAssetLoader = Future<Uint8List> Function(String assetKey);

BlogAssetLoader? volantisAssetLoaderOverride;

const Map<String, String> volantisAssetManifest = {
  'css/style.css': 'css/style.css',
  'css/first.css': 'css/first.css',
  'css/vendor/hljs-github.min.css': 'css/vendor/hljs-github.min.css',
  'css/vendor/hljs-github-dark.min.css': 'css/vendor/hljs-github-dark.min.css',
  'css/vendor/iziToast.min.css': 'css/vendor/iziToast.min.css',
  'css/vendor/fancybox.css': 'css/vendor/fancybox.css',
  'css/vendor/fontawesome/all.min.css': 'css/vendor/fontawesome/all.min.css',
  'css/vendor/fontawesome/webfonts/fa-solid-900.woff2':
      'css/vendor/fontawesome/webfonts/fa-solid-900.woff2',
  'css/vendor/fontawesome/webfonts/fa-solid-900.ttf':
      'css/vendor/fontawesome/webfonts/fa-solid-900.ttf',
  'css/vendor/fontawesome/webfonts/fa-regular-400.woff2':
      'css/vendor/fontawesome/webfonts/fa-regular-400.woff2',
  'css/vendor/fontawesome/webfonts/fa-regular-400.ttf':
      'css/vendor/fontawesome/webfonts/fa-regular-400.ttf',
  'css/vendor/fontawesome/webfonts/fa-brands-400.woff2':
      'css/vendor/fontawesome/webfonts/fa-brands-400.woff2',
  'css/vendor/fontawesome/webfonts/fa-brands-400.ttf':
      'css/vendor/fontawesome/webfonts/fa-brands-400.ttf',
  'css/vendor/fontawesome/webfonts/fa-v4compatibility.woff2':
      'css/vendor/fontawesome/webfonts/fa-v4compatibility.woff2',
  'css/vendor/fontawesome/webfonts/fa-v4compatibility.ttf':
      'css/vendor/fontawesome/webfonts/fa-v4compatibility.ttf',
  'js/app.js': 'js/app.js',
  'js/global.js': 'js/global.js',
  'js/search/hexo.js': 'js/search/hexo.js',
  'js/vendor/jquery.min.js': 'js/vendor/jquery.min.js',
  'js/vendor/lazyload.min.js': 'js/vendor/lazyload.min.js',
  'js/vendor/scrollreveal.min.js': 'js/vendor/scrollreveal.min.js',
  'js/vendor/highlight.min.js': 'js/vendor/highlight.min.js',
  'js/vendor/iziToast.min.js': 'js/vendor/iziToast.min.js',
  'js/vendor/fancybox.umd.js': 'js/vendor/fancybox.umd.js',
  'fonts/UbuntuMono-Regular.ttf': 'fonts/UbuntuMono-Regular.ttf',
  'fonts/VarelaRound-Regular.ttf': 'fonts/VarelaRound-Regular.ttf',
  'fonts/LICENSE-UbuntuFont-1.0.txt': 'fonts/LICENSE-UbuntuFont-1.0.txt',
  'fonts/LICENSE-VarelaRound-OFL.txt': 'fonts/LICENSE-VarelaRound-OFL.txt',
  'img/twemoji/1f4f0.svg': 'img/twemoji/1f4f0.svg',
  'img/twemoji/1f516.svg': 'img/twemoji/1f516.svg',
  'img/twemoji/1f5c3.svg': 'img/twemoji/1f5c3.svg',
  'img/twemoji/2139.svg': 'img/twemoji/2139.svg',
  'img/twemoji/1f4cc.svg': 'img/twemoji/1f4cc.svg',
  'img/placeholder/3442075.svg': 'img/placeholder/3442075.svg',
  'img/placeholder/8f277b4ee0ecd.svg': 'img/placeholder/8f277b4ee0ecd.svg',
  'img/placeholder/76b86c0226ffd.svg': 'img/placeholder/76b86c0226ffd.svg',
  'img/placeholder/2659360.svg': 'img/placeholder/2659360.svg',
  'img/favicon.png': 'img/favicon.png',
  'LICENSE-Volantis.txt': 'LICENSE-Volantis.txt',
};

class VolantisAssets {
  VolantisAssets(this.files, {required this.globalJs, required this.firstCss});

  final Map<String, Uint8List> files;
  final String globalJs;
  final String firstCss;

  static Future<VolantisAssets> load() async {
    final loader = volantisAssetLoaderOverride ??
        (key) async {
          final data = await rootBundle.load('assets/blog/volantis/$key');
          return data.buffer.asUint8List();
        };
    final files = <String, Uint8List>{};
    for (final entry in volantisAssetManifest.entries) {
      files[entry.value] = await loader(entry.key);
    }
    return VolantisAssets(
      files,
      globalJs: utf8.decode(files['js/global.js']!),
      firstCss: utf8.decode(files['css/first.css']!),
    );
  }
}