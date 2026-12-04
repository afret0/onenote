import 'dart:developer' as developer;

import 'package:flutter/services.dart';

class MenuCommands {
  static const channel = MethodChannel('onenote/menu');

  static void install(Future<void> Function(String command) dispatch) {
    channel.setMethodCallHandler((call) async {
      developer.log('recv, 原生菜单命令, command: ${call.method}');
      await dispatch(call.method);
    });
  }
}