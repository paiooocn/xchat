import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/data/sandbox_repository.dart';
import 'package:xchat/models/sandbox_file.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  const repo = SandboxRepository();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xchat_sandbox');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      Process.runSync('chmod', <String>['-R', 'u+rwx', tmp.path]);
      tmp.deleteSync(recursive: true);
    }
  });

  void write(String relative, [String content = 'x']) {
    final file = File('${tmp.path}/$relative');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  List<String> names(SandboxScan scan) =>
      scan.files.map((f) => f.relativePath).toList();

  group('扫描纪律', () {
    setUp(() {
      write('chart.png');
      write('reports/report.md');
      write('reports/deep/deck.pptx');
      write('reports/deep/deeper/sales.csv');
      write('notes.txt');
    });

    test('递归列出全部文件，字段来自磁盘 stat', () async {
      final scan = await repo.scan(tmp.path);
      expect(scan.error, isNull);
      expect(scan.ok, isTrue);
      expect(scan.truncated, isFalse);
      expect(
        names(scan),
        <String>[
          'chart.png',
          'notes.txt',
          'reports/deep/deck.pptx',
          'reports/deep/deeper/sales.csv',
          'reports/report.md',
        ],
      );
      final csv = scan.files.firstWhere((f) => f.name == 'sales.csv');
      expect(csv.kind, SandboxFileKind.sheet);
      expect(csv.relativeDir, 'reports/deep/deeper');
      expect(csv.path, '${tmp.path}/reports/deep/deeper/sales.csv');
      expect(csv.modifiedAt, isNotNull);
      expect(csv.missing, isFalse);
      expect(csv.sizeBytes, 1);
    });

    test('includeCode: false 跳过「代码」类文件并计数', () async {
      write('main.dart');
      write('scripts/run.py');
      final scan = await repo.scan(tmp.path, includeCode: false);
      expect(names(scan), <String>[
        'chart.png',
        'notes.txt',
        'reports/deep/deck.pptx',
        'reports/deep/deeper/sales.csv',
        'reports/report.md',
      ]);
      expect(scan.skippedCodeCount, 2);
      expect(names(scan).any((n) => n.endsWith('.dart')), isFalse);

      final all = await repo.scan(tmp.path);
      expect(all.skippedCodeCount, 0);
      expect(names(all), contains('main.dart'));
      expect(names(all), contains('scripts/run.py'));
    });

    test('maxDepth 限制下潜层数', () async {
      final flat = await repo.scan(tmp.path, maxDepth: 0);
      expect(names(flat), <String>['chart.png', 'notes.txt']);

      final two = await repo.scan(tmp.path, maxDepth: 2);
      expect(
        names(two),
        <String>[
          'chart.png',
          'notes.txt',
          'reports/deep/deck.pptx',
          'reports/report.md',
        ],
      );
    });

    test('阈值是 4 / 2000（故意比外部 md 扫描的 3 / 800 大）', () {
      expect(kSandboxScanMaxDepth, 4);
      expect(kSandboxScanMaxFiles, 2000);
      expect(kSandboxScanMaxDepth, greaterThan(3));
      expect(kSandboxScanMaxFiles, greaterThan(800));
    });

    test('命中数量上限时标记 truncated 且不超上限', () async {
      final scan = await repo.scan(tmp.path, maxFiles: 2);
      expect(scan.files.length, 2);
      expect(scan.truncated, isTrue);
    });

    test('跳过 . 开头项、构建目录与符号链接', () async {
      write('.hidden/secret.md');
      write('.git/config');
      write('.env');
      write('__pycache__/main.cpython-311.pyc');
      write('node_modules/pkg/index.js');
      write('build/out.o');
      write('dist/app.js');
      try {
        Link('${tmp.path}/link.png').createSync('chart.png');
        Link('${tmp.path}/escape').createSync('reports');
      } on FileSystemException {
        debugPrint('本平台不允许创建符号链接，跳过后该项断言不变');
      }
      final scan = await repo.scan(tmp.path);
      expect(names(scan), <String>[
        'chart.png',
        'notes.txt',
        'reports/deep/deck.pptx',
        'reports/deep/deeper/sales.csv',
        'reports/report.md',
      ]);
    });

    test('attachments/ 默认排除，入参放行', () async {
      write('attachments/uploaded.png');
      write('attachments/nested/deep.md');

      final hidden = await repo.scan(tmp.path);
      expect(names(hidden), isNot(contains('attachments/uploaded.png')));
      expect(names(hidden), isNot(contains('attachments/nested/deep.md')));

      final shown = await repo.scan(tmp.path, includeAttachments: true);
      expect(names(shown), contains('attachments/uploaded.png'));
      expect(names(shown), contains('attachments/nested/deep.md'));
      expect(
        shown.files.firstWhere((f) => f.name == 'uploaded.png').kind,
        SandboxFileKind.image,
      );
    });

    test('子目录读失败只跳过该目录，不拖垮整次扫描', () async {
      if (Platform.isWindows) return;
      write('good/a.md');
      write('bad/b.md');
      final bad = Directory('${tmp.path}/bad');
      final result = Process.runSync('chmod', <String>['000', bad.path]);
      if (result.exitCode != 0) {
        debugPrint('chmod 不可用，跳过本例：${result.stderr}');
        return;
      }
      final scan = await repo.scan(tmp.path);
      Process.runSync('chmod', <String>['755', bad.path]);
      expect(scan.error, isNull);
      expect(names(scan), contains('good/a.md'));
      expect(names(scan), contains('chart.png'));
      expect(names(scan), isNot(contains('bad/b.md')));
      expect(scan.truncated, isFalse);
    });

    test('总计体积 = 各项之和', () async {
      write('big.bin', '1234567890');
      final scan = await repo.scan(tmp.path);
      expect(scan.totalBytes, 5 + 10);
      expect(scan.sizeLabel, '15 B');
    });
  });

  group('错误文案（不能退化成「还没有产出文件」）', () {
    test('sandbox 为空 → 明确说明没有工作目录', () async {
      final scan = await repo.scan('');
      expect(scan.error, '会话还没有工作目录');
      expect(scan.files, isEmpty);
      expect(scan.ok, isFalse);
    });

    test('目录不存在 → 「工作目录不存在：<path>」', () async {
      final missing = '${tmp.path}/nope';
      final scan = await repo.scan(missing);
      expect(scan.error, '工作目录不存在：$missing');
      expect(scan.error, isNot(contains('还没有产出文件')));
    });

    test('根目录不可读 → 「工作目录不可读：…」', () async {
      if (Platform.isWindows) return;
      write('a.md');
      final result = Process.runSync('chmod', <String>['000', tmp.path]);
      if (result.exitCode != 0) {
        debugPrint('chmod 不可用，跳过本例');
        return;
      }
      final scan = await repo.scan(tmp.path);
      Process.runSync('chmod', <String>['755', tmp.path]);
      expect(scan.error, startsWith('工作目录不可读：'));
      expect(scan.files, isEmpty);
      expect(scan.truncated, isFalse);
    });

    test('空目录是正常态而不是错误', () async {
      final scan = await repo.scan(tmp.path);
      expect(scan.error, isNull);
      expect(scan.files, isEmpty);
      expect(scan.truncated, isFalse);
    });
  });

  group('readTextPreview（只读）', () {
    test('普通文本逐字读入，行尾统一成 LF', () async {
      write('note.md', '# 标题\r\n正文\r\n');
      final preview = await repo.readTextPreview('${tmp.path}/note.md');
      expect(preview.ok, isTrue);
      expect(preview.text, '# 标题\n正文\n');
      expect(preview.truncated, isFalse);
    });

    test('超长文本按 maxChars 截断并标记', () async {
      write('long.txt', 'a' * 500);
      final preview =
          await repo.readTextPreview('${tmp.path}/long.txt', maxChars: 100);
      expect(preview.text.length, 100);
      expect(preview.truncated, isTrue);
    });

    test('二进制内容给错误而不是乱码', () async {
      File('${tmp.path}/raw.bin').writeAsBytesSync(<int>[0, 1, 2, 3]);
      final preview = await repo.readTextPreview('${tmp.path}/raw.bin');
      expect(preview.ok, isFalse);
      expect(preview.error, contains('不是文本文件'));
    });

    test('文件不存在给真实文案', () async {
      final preview = await repo.readTextPreview('${tmp.path}/gone.md');
      expect(preview.error, '文件已不存在');
    });

    test('中文按字符数截断而不是半个字节序列', () async {
      write('cn.md', '汉' * 200);
      final preview =
          await repo.readTextPreview('${tmp.path}/cn.md', maxChars: 50);
      expect(preview.text, '汉' * 50);
      expect(preview.truncated, isTrue);
    });
  });
}
