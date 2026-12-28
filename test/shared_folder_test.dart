import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/shared_folder.dart';
import 'package:xchat/core/storage_migration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late SharedFolder service;
  late Map<String, Map<String, dynamic>> dirs;
  late Map<String, String> files;
  int writes = 0, releases = 0;
  bool revoked = false;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    root = await Directory.systemTemp.createTemp();
    service = SharedFolder();
    SharedPreferences.setMockInitialValues({});
    dirs = {'': {}};
    files = {};
    writes = releases = 0;
    revoked = false;
    messenger.setMockMethodCallHandler(SharedFolder.channel, (call) async {
      final a = call.arguments as Map?;
      final id = a?['id'] as String? ?? '';
      final name = a?['name'];
      switch (call.method) {
        case 'pick':
          return {'uri': 'content://provider/tree/share', 'write': true};
        case 'release':
          releases++;
          return null;
        case 'list':
          if (revoked) throw PlatformException(code: 'revoked');
          return dirs[id];
        case 'mkdir':
          dirs[id]![name] = {'id': '$id/$name', 'dir': true};
          dirs['$id/$name'] = {};
          return '$id/$name';
        case 'write':
          final path = name == null ? id : '$id/$name';
          files[path] = await File(a!['file']).readAsString();
          final slash = path.lastIndexOf('/');
          dirs[path.substring(0, slash)]![path.substring(slash + 1)] = {
            'id': path,
            'dir': false,
            'stamp': 'v${++writes}',
          };
          return path;
        case 'read':
          await File(a!['file']).writeAsString(files[id]!);
          return null;
      }
      fail('Unexpected method ${call.method}');
    });
    await service.start(root.path);
  });
  tearDown(() async {
    service.dispose();
    messenger.setMockMethodCallHandler(SharedFolder.channel, null);
    await root.delete(recursive: true);
  });
  Future<File> local(String name, String text) async {
    final f = File('${root.path}/$name');
    await f.create(recursive: true);
    return f.writeAsString(text);
  }

  test(
    'pull changes and additions without resurrecting local deletions',
    () async {
      final file = await local('projects/p/a.txt', 'initial');
      await service.select();
      await service.sync();
      files['/projects/p/a.txt'] = 'edited';
      dirs['/projects/p']!['a.txt']['stamp'] = 'changed';
      files['/projects/p/b.txt'] = 'new';
      dirs['/projects/p']!['b.txt'] = {
        'id': '/projects/p/b.txt',
        'dir': false,
        'stamp': 'new',
      };
      await service.sync(quick: true);
      expect(await file.readAsString(), 'edited');
      expect(await File('${file.parent.path}/b.txt').readAsString(), 'new');
      await file.delete();
      await service.sync();
      expect(await file.exists(), isFalse);
      await file.parent.delete(recursive: true);
      await service.sync(quick: true);
      expect(await file.parent.exists(), isFalse);
      expect(writes, 1);
    },
  );

  test(
    'only selected data leaves private storage, no link traversal',
    () async {
      await service.select();
      await service.toggle('skills');
      await local('skills/a/skill.md', 'skill');
      await local('config.json', 'secret');
      await local('extensions/vault.json', 'secret');
      await local('projects/p/.env', 'secret');
      await local('projects/p/.memory/README.md', 'memory');
      await Link(
        '${root.path}/projects/p/link',
      ).create('${root.path}/config.json');
      await service.sync();
      expect(files, {'/projects/p/.memory/README.md': 'memory'});
      await service.select(disconnect: true);
      expect(releases, 1);
      expect(service.tree, isNull);
    },
  );
  test(
    'incremental sync, external changes, revoked access and local deletion',
    () async {
      final note = await local('notes/a.md', 'first');
      await service.select();
      await service.sync();
      await service.sync();
      expect(writes, 1);
      await note.writeAsString('second');
      await service.sync(quick: true);
      expect(files['/notes/a.md'], 'second');
      dirs['/notes']!['a.md']['stamp'] = 'external';
      await note.writeAsString('new');
      await service.sync();
      expect(writes, 2);
      expect(service.status, contains('跳过 1'));
      revoked = true;
      await service.sync();
      expect(service.status, contains('未完成'));
      expect(await note.readAsString(), 'new');
      revoked = false;
      await note.delete();
      await service.sync();
      expect(files['/notes/a.md'], 'second');
    },
  );
  test(
    'import refuses traversal, skips existing files and config by default',
    () async {
      dirs[''] = {
        'notes': {'id': 'n', 'dir': true},
        'config.json': {'id': 'config', 'dir': false},
      };
      dirs['n'] = {
        for (final n in ['a.md', 'b.md', '../evil', '/absolute'])
          n: {'id': n, 'dir': false},
      };
      files = {'a.md': 'remote', 'b.md': 'copy', 'config': '{"old":true}'};
      final note = await local('notes/a.md', 'local');
      final config = await local('config.json', '{}');
      int refreshed = 0;
      await service.restore(() async {
        refreshed++;
      });
      expect(refreshed, 1);
      expect(await note.readAsString(), 'local');
      expect(await File('${root.path}/notes/b.md').readAsString(), 'copy');
      expect(await config.readAsString(), '{}');
      await service.restore(() async {}, legacy: true);
      expect(await config.readAsString(), '{"old":true}');
      expect(
        root.listSync().where((f) => f.path.endsWith('.bak')),
        hasLength(1),
      );
    },
  );
  test(
    'restart restores directory, selection and ownership of existing copies',
    () async {
      final f = await local('notes/a.md', 'old');
      await service.select();
      await service.toggle('skills');
      await service.sync();
      service.dispose();
      service = SharedFolder();
      await service.start(root.path);
      expect(service.tree, 'content://provider/tree/share');
      expect(service.groups, isNot(contains('skills')));
      revoked = true;
      await service.sync(quick: true);
      expect(service.status, contains('未完成'));
      revoked = false;
      await f.writeAsString('updated');
      await service.sync();
      expect(files['/notes/a.md'], 'updated');
    },
  );
  test(
    'rebase legacy attachment and sandbox without editing chat text',
    () async {
      const old = '/storage/emulated/0/com.yimo.xchat/data';
      final f = await local(
        'sessions/a.xml',
        '<chat sandbox="$old/sandboxs/a"><meta><id>a</id></meta><attachment>$old/sandboxs/a/a.png</attachment><text>$old</text></chat>',
      );
      await relocateXml(f, 'sessions/a.xml', root.path);
      final xml = await f.readAsString();
      expect(xml, contains('sandbox="${root.path}/sandboxs/a"'));
      expect(xml, contains('<attachment>${root.path}/sandboxs/a/a.png'));
      expect(xml, contains('<text>$old</text>'));
    },
  );
}
