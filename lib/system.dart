// 和操作系统打交道的小工具：用户目录、打开文件夹或网址。

import 'dart:io';

/// 用户主目录（Windows 上没有 HOME，用 USERPROFILE）。
String get homeDir =>
    Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';

/// 用系统默认的程序打开文件夹、文件或 http(s) 网址。
void openExternal(String target) {
  final (cmd, args) = Platform.isMacOS
      ? ('open', [target])
      : Platform.isWindows
      ? ('explorer', [target])
      : ('xdg-open', [target]);
  Process.start(cmd, args, mode: ProcessStartMode.detached).ignore();
}

/// 把含敏感信息的文件限制为仅当前用户可读写（0600）。Posix 上尽力而为：
/// Windows 没有 chmod，失败也不影响主流程。
void restrictFilePermissions(String path) {
  if (Platform.isWindows) return;
  try {
    Process.runSync('chmod', ['600', path]);
  } on ProcessException {
    // 尽力而为
  }
}
