/// 扩展应用脚本化接口的**执行器**（本期只有 Python 3）。
///
/// 以后若接入 Lua 等执行器：在这里按语言分派一个 `runXxxScript`，stdin/stdout
/// 协议（`lib/models/extension_script.dart`）与调用方都不用变。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/node_runtime.dart';
import '../../core/python_runtime.dart';
import '../../models/extension_script.dart';

/// 一次脚本执行的结果（未脱敏；调用方负责 `redactSecrets`）。
class ExtensionScriptRun {
  ExtensionScriptRun({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
    this.startError = '',
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;

  /// 进程没起来（解释器缺失 / 脚本文件不存在等）时的原因。
  final String startError;
}

/// 用 [python] 运行一个扩展脚本。
///
/// [scriptPath] 指向磁盘上的脚本；或给 [scriptSource] 时写临时文件执行（编辑器「测试运行」用）。
/// 参数按协议走 stdin（JSON `{"args": {...}}`），不经过命令行（避开引号/转义坑）。
Future<ExtensionScriptRun> runExtensionScript({
  required PythonRuntime python,
  String? scriptPath,
  String? scriptSource,
  Map<String, Object?> args = const <String, Object?>{},
  Map<String, String> environment = const <String, String>{},
  required String workingDirectory,
  Duration timeout = const Duration(seconds: 60),
}) async {
  Directory? tempDir;
  var path = scriptPath?.trim() ?? '';
  try {
    if (path.isEmpty) {
      final source = scriptSource ?? '';
      if (source.trim().isEmpty) {
        return ExtensionScriptRun(
          exitCode: -1,
          stdout: '',
          stderr: '',
          startError: '脚本内容为空',
        );
      }
      tempDir = await Directory.systemTemp.createTemp('xchat-ext-script-');
      final file = File(p.join(tempDir.path, 'script.py'));
      await file.writeAsString(source, flush: true);
      path = file.path;
    }
    if (!await File(path).exists()) {
      return ExtensionScriptRun(
        exitCode: -1,
        stdout: '',
        stderr: '',
        startError: '脚本文件不存在：$path',
      );
    }
    if (!await Directory(workingDirectory).exists()) {
      await Directory(workingDirectory).create(recursive: true);
    }
    final Process process;
    try {
      process = await Process.start(
        python.executable,
        <String>[path],
        workingDirectory: workingDirectory,
        environment: NodeRuntime.active?.environment(environment) ?? environment,
      );
    } on ProcessException catch (error) {
      return ExtensionScriptRun(
        exitCode: -1,
        stdout: '',
        stderr: '',
        startError: '无法启动 Python 解释器 ${python.executable}：${error.message}',
      );
    }
    // stdin：只写一次并关掉（脚本 read() 到 EOF 才会继续）。
    try {
      process.stdin.write(buildExtensionScriptStdin(args));
      await process.stdin.flush();
    } catch (_) {
      // 脚本可能没读 stdin 就退出了：忽略写管道错误，继续等结果。
    }
    try {
      await process.stdin.close();
    } catch (_) {
      // 同上。
    }
    final stdoutBytes = <int>[];
    final stderrBytes = <int>[];
    final outDone = Completer<void>();
    final errDone = Completer<void>();
    final outSub = process.stdout.listen(
      stdoutBytes.addAll,
      onDone: outDone.complete,
      onError: (Object _, StackTrace _) => outDone.complete(),
    );
    final errSub = process.stderr.listen(
      stderrBytes.addAll,
      onDone: errDone.complete,
      onError: (Object _, StackTrace _) => errDone.complete(),
    );
    var timedOut = false;
    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      exitCode = -1;
      try {
        process.kill(ProcessSignal.sigkill);
      } catch (_) {
        // 已退出。
      }
    }
    await outDone.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    await errDone.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    await outSub.cancel();
    await errSub.cancel();
    return ExtensionScriptRun(
      exitCode: exitCode,
      stdout: utf8.decode(stdoutBytes, allowMalformed: true),
      stderr: utf8.decode(stderrBytes, allowMalformed: true),
      timedOut: timedOut,
    );
  } catch (error) {
    return ExtensionScriptRun(
      exitCode: -1,
      stdout: '',
      stderr: '',
      startError: '$error',
    );
  } finally {
    if (tempDir != null) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // 临时目录清理失败无所谓。
      }
    }
  }
}
