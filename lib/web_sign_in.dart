// 插件的网页登录（host.webSignIn）：由原生窗口完成，见
// macos/Runner/MainFlutterWindow.swift、windows/runner/web_sign_in.cpp、
// linux/runner/web_sign_in.cc。

import 'dart:io';

import 'package:flutter/services.dart';

import 'l10n/l10n.dart';

const _channel = MethodChannel('yesplaymusic/websignin');

/// 打开登录窗口，等到要的 Cookie 都有了返回 `{cookie}`。用户关掉窗口时抛错。
Future<Map<String, Object?>> webSignIn(Map<String, Object?> args) async {
  if (!Platform.isMacOS && !Platform.isWindows && !Platform.isLinux) {
    throw StateError(L.webSignInUnsupported);
  }
  try {
    final cookie = await _channel.invokeMethod<String>('open', args);
    return {'cookie': cookie ?? ''};
  } on PlatformException catch (e) {
    throw StateError(e.message ?? e.code);
  }
}
