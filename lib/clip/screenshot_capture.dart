import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'clip_server.dart';

class ScreenshotCapture {
  static Future<Uint8List?> Function()? captureOverride;

  static Future<Uint8List?> capture() async {
    final override = captureOverride;
    if (override != null) {
      return override();
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      throw ClipException(500, '测试环境未注入截图实现');
    }
    if (Platform.isMacOS) {
      return _captureMac();
    }
    if (Platform.isWindows) {
      return _captureWindows();
    }
    if (Platform.isLinux) {
      return _captureLinux();
    }
    throw ClipException(500, '当前平台不支持系统截图');
  }

  static Future<Uint8List?> _captureMac() async {
    final dir = await Directory.systemTemp.createTemp('onenote_shot_');
    try {
      final path = '${dir.path}/shot.png';
      await Process.run('screencapture', ['-i', path]);
      final file = File(path);
      if (!await file.exists()) {
        return null;
      }
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } on ProcessException catch (err) {
      throw ClipException(500, '无法启动系统截图 screencapture：${err.message}');
    } finally {
      await _removeDir(dir);
    }
  }

  static Future<Uint8List?> _captureWindows() async {
    const script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
function Get-ClipPng {
  try {
    $img = [System.Windows.Forms.Clipboard]::GetImage()
    if ($null -eq $img) { return $null }
    $ms = New-Object System.IO.MemoryStream
    $img.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    return [Convert]::ToBase64String($ms.ToArray())
  } catch { return $null }
}
$before = Get-ClipPng
Start-Process 'ms-screenclip:'
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 500
  $after = Get-ClipPng
  if (($null -ne $after) -and ($after -ne $before)) {
    [Console]::Out.Write($after)
    exit 0
  }
}
exit 3
''';
    final Process process;
    try {
      process = await Process.start('powershell',
          ['-NoProfile', '-NonInteractive', '-STA', '-Command', script]);
    } on ProcessException catch (err) {
      throw ClipException(500, '无法启动 PowerShell 截图：${err.message}');
    }
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    final int code;
    try {
      code = await process.exitCode.timeout(const Duration(seconds: 140));
    } on TimeoutException {
      process.kill();
      return null;
    }
    if (code == 3) {
      return null;
    }
    final text = (await out).trim();
    if (code != 0) {
      final detail = (await err).trim();
      throw ClipException(
          500, '系统截图失败（需 Windows 10 1809+ 截图工具）：$detail');
    }
    if (text.isEmpty) {
      return null;
    }
    return base64Decode(text);
  }

  static Future<Uint8List?> _captureLinux() async {
    final dir = await Directory.systemTemp.createTemp('onenote_shot_');
    try {
      final path = '${dir.path}/shot.png';
      const tools = ['flameshot', 'gnome-screenshot', 'spectacle', 'scrot'];
      for (final tool in tools) {
        if (tool == 'flameshot') {
          final Process process;
          try {
            process = await Process.start('flameshot', ['gui', '--raw']);
          } on ProcessException {
            continue;
          }
          final chunks = <int>[];
          final done = process.stdout.forEach(chunks.addAll);
          await process.exitCode;
          await done;
          if (chunks.isEmpty) {
            return null;
          }
          return Uint8List.fromList(chunks);
        }
        final args = switch (tool) {
          'gnome-screenshot' => ['-a', '-f', path],
          'spectacle' => ['-b', '-n', '-r', '-o', path],
          _ => ['-s', path],
        };
        try {
          await Process.run(tool, args);
        } on ProcessException {
          continue;
        }
        final file = File(path);
        if (!await file.exists()) {
          return null;
        }
        final bytes = await file.readAsBytes();
        return bytes.isEmpty ? null : bytes;
      }
      throw ClipException(
          500, '未找到截图工具：请安装 flameshot / gnome-screenshot / spectacle / scrot 之一');
    } finally {
      await _removeDir(dir);
    }
  }

  static Future<void> _removeDir(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }
}