import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_paths.dart';

class NodeRuntime {
  NodeRuntime(this.root);
  final String root;
  static const version = 'v24.24.0';
  static const registry = 'https://registry.npmmirror.com/';
  // Pin the official https://nodejs.org/dist/v24.24.0/SHASUMS256.txt
  // independently of the download mirror.
  static const hashes = {
    'darwin-arm64.tar.gz':
        'a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14',
    'darwin-x64.tar.gz':
        '584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272',
    'linux-arm64.tar.gz':
        'b6f6681e3560e4d61ffbcd6686e25640624276f4b6b28015647bbeee0fb9a5a8',
    'linux-x64.tar.gz':
        'dde10a3a9dc4b3a942ecd0aef322dd9ed3ad869eebe7988cfba8101efd6ea937',
    'win-arm64.zip':
        'e182bd1026a6811c5ef22d8380dcc0bbb78006f752ee911f830f9b418e0da22f',
    'win-x64.zip':
        '97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc',
  };
  static String? get target => switch (Abi.current()) {
    Abi.linuxX64 => 'linux-x64.tar.gz',
    Abi.linuxArm64 => 'linux-arm64.tar.gz',
    Abi.macosX64 => 'darwin-x64.tar.gz',
    Abi.macosArm64 => 'darwin-arm64.tar.gz',
    Abi.windowsX64 => 'win-x64.zip',
    Abi.windowsArm64 => 'win-arm64.zip',
    _ => null,
  };
  static NodeRuntime get managed =>
      NodeRuntime(p.join(AppPaths.instance.runtimeDir, 'node-$version'));
  static NodeRuntime? get active {
    if (target == null || !AppPaths.isReady) return null;
    final runtime = managed;
    return File(runtime.node).existsSync() ? runtime : null;
  }

  String get bin => Platform.isWindows ? root : p.join(root, 'bin');
  String get node => p.join(bin, Platform.isWindows ? 'node.exe' : 'node');
  String cli(String name) => p.join(
    Platform.isWindows ? root : p.join(root, 'lib'),
    'node_modules',
    'npm',
    'bin',
    '$name-cli.js',
  );

  Map<String, String> environment(Map<String, String> base) {
    final key =
        base.keys.where((k) => k.toUpperCase() == 'PATH').firstOrNull ?? 'PATH';
    final path = base[key] ?? Platform.environment['PATH'] ?? '';
    return {
      ...base,
      key: '$bin${Platform.isWindows ? ";" : ":"}$path',
      if (!base.keys.any((k) => k.toLowerCase() == 'npm_config_registry'))
        'npm_config_registry': registry,
    };
  }

  (String, List<String>) resolve(String command, List<String> args) {
    switch (command) {
      case 'node':
      case 'node.exe':
        return (node, args);
      case 'npm':
      case 'npx':
      case 'npm.cmd':
      case 'npx.cmd':
        return (node, [cli(command.split('.').first), ...args]);
      default:
        return (command, args);
    }
  }

  static Future<String> probe(
    String executable,
    List<String> args, {
    Map<String, String>? env,
  }) async {
    final result = await Process.run(
      executable,
      args,
      environment: env,
      workingDirectory: Directory.systemTemp.path,
    ).timeout(const Duration(seconds: 15));
    if (result.exitCode != 0) throw StateError('运行失败：${result.stderr}');
    return result.stdout.toString().trim();
  }

  Future<String> verify() async {
    final env = environment({});
    if (await probe(node, ['--version'], env: env) != version) {
      throw StateError('Node.js 版本不匹配');
    }
    final npm = await probe(node, [cli('npm'), '--version'], env: env);
    await probe(node, [cli('npx'), '--version'], env: env);
    if (await probe(node, [
          cli('npm'),
          'config',
          'get',
          'registry',
        ], env: env) !=
        registry) {
      throw StateError('npm 镜像配置未生效');
    }
    return 'Node.js $version · npm $npm';
  }

  Future<void> install(
    void Function(String) progress, {
    bool officialOnly = false,
    http.Client Function()? clientFactory,
  }) async {
    final platform = target;
    if (platform == null) throw UnsupportedError('暂不支持此平台');
    final fileName = 'node-$version-$platform';
    final parent = Directory(p.dirname(root));
    await parent.create(recursive: true);
    final tmp = await parent.createTemp('.node-');
    try {
      final archive = File(p.join(tmp.path, fileName));
      for (final host in [
        if (!officialOnly) 'https://registry.npmmirror.com/-/binary/node',
        'https://nodejs.org/dist',
      ]) {
        final client = clientFactory?.call() ?? http.Client();
        final url = Uri.parse('$host/$version/$fileName');
        try {
          progress('连接 ${url.host}…');
          final response = await client
              .send(http.Request('GET', url))
              .timeout(const Duration(seconds: 20));
          if (response.statusCode != 200) {
            throw HttpException('HTTP ${response.statusCode}', uri: url);
          }
          var received = 0;
          var last = -1;
          await response.stream
              .timeout(const Duration(seconds: 30))
              .map((chunk) {
                received += chunk.length;
                if (received > 128 * 1024 * 1024) {
                  throw const FormatException('安装包过大');
                }
                final mb = received ~/ 1048576;
                if (mb != last) {
                  last = mb;
                  progress('${url.host} · 已下载 $mb MiB');
                }
                return chunk;
              })
              .pipe(archive.openWrite());
          progress('校验安装包…');
          if ((await sha256.bind(archive.openRead()).first).toString() !=
              hashes[platform]) {
            throw const FormatException('SHA-256 校验失败');
          }
          break;
        } catch (_) {
          if (url.host == 'nodejs.org') rethrow;
          progress('镜像不可用，切换至官网…');
        } finally {
          client.close();
        }
      }
      progress('正在解压…');
      if (Platform.isWindows) {
        final path = archive.path;
        final dest = tmp.path;
        await Isolate.run(() => extractFileToDisk(path, dest));
      } else {
        final result = await Process.run('/usr/bin/tar', [
          '-xzf',
          archive.path,
          '-C',
          tmp.path,
        ]);
        if (result.exitCode != 0) throw StateError('解压失败：${result.stderr}');
      }
      final dir = Directory(
        p.join(
          tmp.path,
          fileName.replaceFirst(RegExp(r'\.(tar\.gz|zip)$'), ''),
        ),
      );
      progress('验证 Node.js、npm、npx 和镜像配置…');
      await NodeRuntime(dir.path).verify();
      await dir.rename(root);
    } finally {
      await tmp.delete(recursive: true);
    }
  }
}
