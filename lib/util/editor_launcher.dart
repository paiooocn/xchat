import 'dart:io';

import 'package:path/path.dart' as p;

/// Result of trying to open a file in an external editor.
class EditorLaunchResult {
  const EditorLaunchResult(this.ok, this.message);

  final bool ok;
  final String message;
}

/// Opens [filePath] using the configured [command] template or the system
/// default handler. `{file}` in [command] is replaced with the path.
Future<EditorLaunchResult> openInEditor(String filePath, String command) async {
  if (!(Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    return const EditorLaunchResult(false, '当前平台不支持外部编辑器，请使用内置编辑器');
  }
  try {
    if (command.trim().isNotEmpty) {
      final parts = _split(command.replaceAll('{file}', filePath));
      if (parts.isEmpty) {
        return const EditorLaunchResult(false, '编辑器命令为空');
      }
      await Process.start(parts.first, parts.sublist(1), mode: ProcessStartMode.detached);
      return EditorLaunchResult(true, '已用 ${parts.first} 打开');
    }
    // Fall back to the OS default handler.
    if (Platform.isMacOS) {
      await Process.start('open', [filePath], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', filePath], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [filePath], mode: ProcessStartMode.detached);
    }
    return EditorLaunchResult(true, '已用系统默认程序打开 ${p.basename(filePath)}');
  } catch (error) {
    return EditorLaunchResult(false, '打开失败：$error');
  }
}

/// 交给**系统默认程序**打开（不看 `editorCommand`）。
///
/// 媒体文件必须走这条：`editorCommand` 通常指向编辑器（`code --goto {file}`），
/// 拿它开 mp4/mp3 只会得到一个打不开的标签页；而 Linux 上系统 WebView 的解码
/// 又依赖系统 GStreamer（`gstreamer1.0-libav` 之类经常没装），外部播放器才有解码器。
Future<EditorLaunchResult> openWithSystemDefault(String path) async {
  if (!(Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    return const EditorLaunchResult(false, '当前平台不支持外部程序打开');
  }
  try {
    if (Platform.isMacOS) {
      await Process.start('open', [path], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', path],
          mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
    }
    return EditorLaunchResult(true, '已交给系统默认程序打开 ${p.basename(path)}');
  } catch (error) {
    return EditorLaunchResult(false, '打开失败：$error');
  }
}

/// Opens [dirPath] in the system file explorer (Finder / Explorer / xdg-open).
Future<EditorLaunchResult> openDirectory(String dirPath) async {
  if (!(Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    return const EditorLaunchResult(false, '当前平台不支持打开目录，请手动访问');
  }
  try {
    if (Platform.isMacOS) {
      await Process.start('open', [dirPath], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows) {
      await Process.start('explorer', [dirPath], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [dirPath], mode: ProcessStartMode.detached);
    }
    return EditorLaunchResult(true, '已打开工作目录');
  } catch (error) {
    return EditorLaunchResult(false, '打开失败：$error');
  }
}

/// Opens [url] in the system default browser.
Future<EditorLaunchResult> openUrl(String url) async {
  final target = url.trim();
  if (target.isEmpty) return const EditorLaunchResult(false, 'URL 为空');
  if (!(Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
    return const EditorLaunchResult(false, '当前平台不支持打开浏览器');
  }
  try {
    if (Platform.isMacOS) {
      await Process.start('open', [target], mode: ProcessStartMode.detached);
    } else if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', target], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [target], mode: ProcessStartMode.detached);
    }
    return const EditorLaunchResult(true, '已在浏览器打开');
  } catch (error) {
    return EditorLaunchResult(false, '打开失败：$error');
  }
}

List<String> _split(String input) {
  final result = <String>[];
  final buffer = StringBuffer();
  var quote = '';
  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (quote.isNotEmpty) {
      if (char == quote) {
        quote = '';
      } else {
        buffer.write(char);
      }
    } else if (char == '"' || char == "'") {
      quote = char;
    } else if (char == ' ') {
      if (buffer.isNotEmpty) {
        result.add(buffer.toString());
        buffer.clear();
      }
    } else {
      buffer.write(char);
    }
  }
  if (buffer.isNotEmpty) result.add(buffer.toString());
  return result;
}
