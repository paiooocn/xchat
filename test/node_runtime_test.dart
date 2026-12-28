import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xchat/core/node_runtime.dart';

void main() {
  test(
    'node commands resolve without shell and preserve explicit registry',
    () {
      final runtime = NodeRuntime('node path');
      final env = runtime.environment({
        'PATH': 'existing',
        'NPM_CONFIG_REGISTRY': 'custom',
      });
      expect(env['PATH'], startsWith(runtime.bin));
      expect(env['PATH'], endsWith('existing'));
      expect(env.containsKey('npm_config_registry'), false);
      expect(
        runtime.environment({})['npm_config_registry'],
        NodeRuntime.registry,
      );
      final (exe, args) = runtime.resolve('npx', ['-y', 'example']);
      expect(exe, runtime.node);
      expect(args, [runtime.cli('npx'), '-y', 'example']);
    },
  );
  test(
    'corrupt mirror falls back to official and rejects invalid archive',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final runtime = NodeRuntime('${dir.path}/node');
      final hosts = <String>[];
      await expectLater(
        runtime.install(
          (_) {},
          clientFactory: () => MockClient((req) async {
            hosts.add(req.url.host);
            return http.Response('invalid', 200);
          }),
        ),
        throwsFormatException,
      );
      expect(hosts, ['registry.npmmirror.com', 'nodejs.org']);
      expect(dir.listSync(), isEmpty);
    },
    skip: NodeRuntime.target == null,
  );
  const archive = String.fromEnvironment('NODE_ARCHIVE');
  test(
    'install verified local distribution and run node npm npx',
    () async {
      final dir = await Directory.systemTemp.createTemp('node test ');
      addTearDown(() => dir.delete(recursive: true));
      final runtime = NodeRuntime('${dir.path}/node');
      await runtime.install(
        (_) {},
        clientFactory: () => MockClient(
          (req) async =>
              http.Response.bytes(await File(archive).readAsBytes(), 200),
        ),
      );
      expect(await runtime.verify(), contains('npm'));
    },
    skip: archive.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
