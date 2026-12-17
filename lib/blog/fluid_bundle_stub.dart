import 'dart:io';
import 'dart:typed_data';

Future<Uint8List> loadFluidBundleAsset(String key) =>
    File('assets/blog/fluid/$key').readAsBytes();