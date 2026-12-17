import 'dart:typed_data';

import 'fluid_bundle.dart';

typedef BlogAssetLoader = Future<Uint8List> Function(String assetKey);

BlogAssetLoader? fluidAssetLoaderOverride;

const Map<String, String> fluidAssetManifest = {
  'css/main.css': 'css/main.css',
  'css/highlight.css': 'css/highlight.css',
  'css/highlight-dark.css': 'css/highlight-dark.css',
  'css/iconfont.css': 'css/iconfont.css',
  'css/vendor/bootstrap.min.css': 'css/vendor/bootstrap.min.css',
  'css/vendor/nprogress.min.css': 'css/vendor/nprogress.min.css',
  'css/vendor/jquery.fancybox.min.css': 'css/vendor/jquery.fancybox.min.css',
  'js/utils.js': 'js/utils.js',
  'js/color-schema.js': 'js/color-schema.js',
  'js/events.js': 'js/events.js',
  'js/plugins.js': 'js/plugins.js',
  'js/img-lazyload.js': 'js/img-lazyload.js',
  'js/local-search.js': 'js/local-search.js',
  'js/boot.js': 'js/boot.js',
  'js/vendor/jquery.min.js': 'js/vendor/jquery.min.js',
  'js/vendor/bootstrap.min.js': 'js/vendor/bootstrap.min.js',
  'js/vendor/nprogress.min.js': 'js/vendor/nprogress.min.js',
  'js/vendor/typed.min.js': 'js/vendor/typed.min.js',
  'js/vendor/tocbot.min.js': 'js/vendor/tocbot.min.js',
  'js/vendor/anchor.min.js': 'js/vendor/anchor.min.js',
  'js/vendor/clipboard.min.js': 'js/vendor/clipboard.min.js',
  'js/vendor/jquery.fancybox.min.js': 'js/vendor/jquery.fancybox.min.js',
  'js/vendor/highlight.min.js': 'js/vendor/highlight.min.js',
  'fonts/iconfont.woff2': 'fonts/iconfont.woff2',
  'fonts/iconfont.woff': 'fonts/iconfont.woff',
  'fonts/iconfont.ttf': 'fonts/iconfont.ttf',
  'img/loading.gif': 'img/loading.gif',
  'img/fluid.png': 'img/fluid.png',
  'img/avatar.png': 'img/avatar.png',
  'img/default.png': 'img/default.png',
  'LICENSE-Fluid.txt': 'LICENSE-Fluid.txt',
};

class FluidAssets {
  FluidAssets(this.files);

  final Map<String, Uint8List> files;

  static Future<FluidAssets> load() async {
    final loader = fluidAssetLoaderOverride ?? loadFluidBundleAsset;
    final files = <String, Uint8List>{};
    for (final entry in fluidAssetManifest.entries) {
      files[entry.value] = await loader(entry.key);
    }
    return FluidAssets(files);
  }
}