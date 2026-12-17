import 'dart:io';
import 'dart:typed_data';

import 'package:onenote/blog/volantis_assets.dart';

export 'package:onenote/blog/volantis_assets.dart'
    show volantisAssetLoaderOverride;

Future<Map<String, Uint8List>> loadVolantisFixture() async {
  final out = <String, Uint8List>{};
  for (final key in volantisAssetManifest.keys) {
    out[key] = await File('assets/blog/volantis/$key').readAsBytes();
  }
  return out;
}

void useVolantisFixture(Map<String, Uint8List> fixture) {
  volantisAssetLoaderOverride = (key) async => fixture[key]!;
}