import 'dart:io';
import 'dart:typed_data';

import 'package:onenote/blog/fluid_assets.dart';

export 'package:onenote/blog/fluid_assets.dart' show fluidAssetLoaderOverride;

Future<Map<String, Uint8List>> loadFluidFixture() async {
  final out = <String, Uint8List>{};
  for (final key in fluidAssetManifest.keys) {
    out[key] = await File('assets/blog/fluid/$key').readAsBytes();
  }
  return out;
}

void useFluidFixture(Map<String, Uint8List> fixture) {
  fluidAssetLoaderOverride = (key) async => fixture[key]!;
}