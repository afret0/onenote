import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

Future<Uint8List> loadFluidBundleAsset(String key) async {
  final data = await rootBundle.load('assets/blog/fluid/$key');
  return data.buffer.asUint8List();
}