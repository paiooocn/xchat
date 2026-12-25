import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/tools/file_ops.dart';
import 'package:xchat/data/project_files.dart';
import 'package:xchat/agent/tools/path_guard.dart';

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('xchat-fileops');
  });

  tearDown(() async {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  File write(String name, String content) {
    final file = File('${sandbox.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    return file;
  }

  test('项目 Markdown 存盘、加载及另存', () async {
    final files = ProjectFiles(sandbox.path);
    await files.initialize();
    await files.save('.saved', '示例', '# 原文');
    await files.save('文档/草稿', '回复.md', '内容');
    expect(await files.prompts(), ['示例.md']);
    expect(await files.read('示例.md'), '# 原文');
    expect(File('${sandbox.path}/文档/草稿/回复.md').readAsStringSync(), '内容');
    await expectLater(files.save('.saved', '示例', '覆盖'), throwsFormatException);
    await expectLater(files.save('../外部', '示例', ''), throwsFormatException);
    if (!Platform.isWindows) {
      await Link('${sandbox.path}/link').create(sandbox.parent.path);
      await expectLater(files.save('link', '示例', ''), throwsFormatException);
    }
  });

  test('追加保留 Markdown 原文，仅允许已存在的 .saved 文件', () async {
    final files = ProjectFiles(sandbox.path);
    await files.save('.saved', '记录', '');
    await files.append('记录.md', '# 第一条');
    await files.append('记录.md', '**第二条**');
    expect(await files.read('记录.md'), '# 第一条\n\n**第二条**');
    final other = write('外部.md', '原文');
    write('.saved/普通.txt', '原文');
    for (final name in ['不存在.md', '../外部.md', '普通.txt']) {
      await expectLater(files.append(name, '内容'), throwsFormatException);
    }
    if (!Platform.isWindows) {
      await Link('${sandbox.path}/.saved/链接.md').create(other.path);
      await expectLater(files.append('链接.md', '内容'), throwsFormatException);
    }
    expect(await other.readAsString(), '原文');
  });

  test('grep_file 默认跳过内置目录，显式指定路径可搜索', () async {
    for (final dir in ['.tmp', '.saved', '.memory', 'docs']) {
      write('$dir/example.md', 'needle');
    }
    final tool = buildGrepFileTool(PathGuard(sandbox.path));
    final result = await tool.call({'pattern': 'needle'});
    expect('$result', contains('docs'));
    for (final dir in ProjectFiles.builtins) {
      expect('$result', isNot(contains(dir)));
      final explicit = await tool.call({'pattern': 'needle', 'path': dir});
      expect('$explicit', contains('example.md'));
    }
  });

  group('mv_file', () {
    test('重命名文件', () async {
      write('a.txt', 'hello');
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'a.txt', 'destination': 'b.txt'})}';
      expect(result, contains('OK: moved'));
      expect(File('${sandbox.path}/b.txt').existsSync(), isTrue);
      expect(File('${sandbox.path}/a.txt').existsSync(), isFalse);
    });

    test('移动到已存在的目录', () async {
      write('a.txt', 'hello');
      Directory('${sandbox.path}/sub').createSync();
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'a.txt', 'destination': 'sub'})}';
      expect(result, contains('OK: moved'));
      expect(File('${sandbox.path}/sub/a.txt').existsSync(), isTrue);
    });

    test('目标已存在且未指定 overwrite 时报错', () async {
      write('a.txt', 'A');
      write('b.txt', 'B');
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'a.txt', 'destination': 'b.txt'})}';
      expect(result, contains('ERROR'));
      expect(File('${sandbox.path}/b.txt').readAsStringSync(), 'B');
    });

    test('overwrite=true 覆盖目标文件', () async {
      write('a.txt', 'A');
      write('b.txt', 'B');
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({
        'source': 'a.txt',
        'destination': 'b.txt',
        'overwrite': true,
      })}';
      expect(result, contains('OK: moved'));
      expect(File('${sandbox.path}/b.txt').readAsStringSync(), 'A');
    });

    test('源不存在时报错', () async {
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'nope.txt', 'destination': 'x.txt'})}';
      expect(result, contains('ERROR'));
    });

    test('拒绝移出沙箱', () async {
      write('a.txt', 'hello');
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'a.txt', 'destination': '../out.txt'})}';
      expect(result, contains('ERROR'));
    });

    test('移动目录', () async {
      write('dir/a.txt', 'x');
      final tool = buildMvFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'source': 'dir', 'destination': 'dir2'})}';
      expect(result, contains('OK: moved'));
      expect(File('${sandbox.path}/dir2/a.txt').existsSync(), isTrue);
    });
  });

  group('grep_file', () {
    test('匹配内容并给出行号', () async {
      write('a.txt', 'line1\nfoo target\nline3');
      write('b.py', 'nothing here');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target'})}';
      expect(result, contains('a.txt:2:'));
      expect(result, contains('1 match(es)'));
      expect(result, isNot(contains('b.py')));
    });

    test('glob 过滤文件', () async {
      write('a.txt', 'target');
      write('b.py', 'target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target', 'glob': '**/*.py'})}';
      expect(result, contains('b.py:1:'));
      expect(result, isNot(contains('a.txt')));
    });

    test('regex=false 时按普通文本匹配', () async {
      write('a.txt', 'a.b\naxb');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'a.b', 'regex': false})}';
      expect(result, contains('1 match(es)'));
    });

    test('大小写不敏感', () async {
      write('a.txt', 'Target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({
        'pattern': 'target',
        'case_sensitive': false,
      })}';
      expect(result, contains('1 match(es)'));
    });

    test('上下文行以 - 标记', () async {
      write('a.txt', 'l1\nl2\ntarget\nl4\nl5');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target', 'context': 1})}';
      expect(result, contains('a.txt:2-'));
      expect(result, contains('a.txt:3:'));
      expect(result, contains('a.txt:4-'));
    });

    test('非法正则返回错误', () async {
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': '('})}';
      expect(result, contains('ERROR'));
    });

    test('无匹配时返回提示', () async {
      write('a.txt', 'hello');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'zzz'})}';
      expect(result, contains('No matches'));
    });

    test('跳过二进制文件', () async {
      File('${sandbox.path}/bin.dat').writeAsBytesSync([1, 0, 2, 3]);
      write('a.txt', 'target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target'})}';
      expect(result, contains('1 match(es)'));
      expect(result, isNot(contains('bin.dat')));
    });

    test('忽略 .gitignore 里列出的目录', () async {
      write('.gitignore', '# 忽略\nbuild/\n/tmp_out\nlogs\ndist/*\n');
      write('build/a.txt', 'target');
      write('sub/build/b.txt', 'target');
      write('tmp_out/c.txt', 'target');
      write('logs/d.txt', 'target');
      write('dist/e.txt', 'target');
      write('src/keep.txt', 'target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target'})}';
      expect(result, contains('src/keep.txt:1:'));
      expect(result, isNot(contains('build/a.txt')));
      expect(result, isNot(contains('sub/build/b.txt')));
      expect(result, isNot(contains('tmp_out/c.txt')));
      expect(result, isNot(contains('logs/d.txt')));
      expect(result, isNot(contains('dist/e.txt')));
    });

    test('文件通配支持取反，目录专用规则不排除同名文件', () async {
      write('.gitignore', '*.log\n!keep.log\ncache/\n');
      write('sub/debug.log', 'target');
      write('sub/keep.log', 'target');
      write('sub/cache', 'target');
      write('cache/data.txt', 'target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target'})}';
      expect(result, contains('sub/keep.log:1:'));
      expect(result, contains('sub/cache:1:'));
      expect(result, isNot(contains('debug.log')));
      expect(result, isNot(contains('data.txt')));
    });

    test('子目录的 .gitignore 同样生效且支持取反', () async {
      write('sub/.gitignore', 'out/\n!out/keep/\n');
      write('sub/out/a.txt', 'target');
      write('sub/out/keep/b.txt', 'target');
      write('sub/ok.txt', 'target');
      final tool = buildGrepFileTool(PathGuard(sandbox.path));
      final result = '${await tool.call({'pattern': 'target'})}';
      expect(result, contains('sub/ok.txt:1:'));
      expect(result, isNot(contains('sub/out/a.txt')));
      // 父目录本身被忽略，取反规则不会让遍历进入它。
      expect(result, isNot(contains('sub/out/keep/b.txt')));
    });
  });
}
