import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/sandbox_file.dart';

SandboxFile file(
  String relative, {
  int size = 10,
  DateTime? at,
  bool missing = false,
}) =>
    SandboxFile(
      path: '/sbx/$relative',
      relativePath: relative,
      sizeBytes: size,
      modifiedAt: at,
      missing: missing,
    );

void main() {
  group('分类表（§4.1 的 8 类）', () {
    test('每类都命中代表扩展名', () {
      expect(classifySandboxFile('a/chart.png'), SandboxFileKind.image);
      expect(classifySandboxFile('a/hero.mp4'), SandboxFileKind.video);
      expect(classifySandboxFile('a/narration.mp3'), SandboxFileKind.audio);
      expect(classifySandboxFile('a/report.md'), SandboxFileKind.document);
      expect(classifySandboxFile('a/sales.csv'), SandboxFileKind.sheet);
      expect(classifySandboxFile('a/deck.pptx'), SandboxFileKind.slide);
      expect(classifySandboxFile('a/plot.py'), SandboxFileKind.code);
      expect(classifySandboxFile('a/out.bin'), SandboxFileKind.other);
    });

    test('分类表覆盖设计文档列出的全部扩展名', () {
      const table = <String, SandboxFileKind>{
        'x.png': SandboxFileKind.image,
        'x.jpg': SandboxFileKind.image,
        'x.jpeg': SandboxFileKind.image,
        'x.webp': SandboxFileKind.image,
        'x.gif': SandboxFileKind.image,
        'x.bmp': SandboxFileKind.image,
        'x.mp4': SandboxFileKind.video,
        'x.webm': SandboxFileKind.video,
        'x.mov': SandboxFileKind.video,
        'x.mkv': SandboxFileKind.video,
        'x.avi': SandboxFileKind.video,
        'x.mp3': SandboxFileKind.audio,
        'x.wav': SandboxFileKind.audio,
        'x.m4a': SandboxFileKind.audio,
        'x.aac': SandboxFileKind.audio,
        'x.flac': SandboxFileKind.audio,
        'x.ogg': SandboxFileKind.audio,
        'x.md': SandboxFileKind.document,
        'x.txt': SandboxFileKind.document,
        'x.rst': SandboxFileKind.document,
        'x.doc': SandboxFileKind.document,
        'x.docx': SandboxFileKind.document,
        'x.csv': SandboxFileKind.sheet,
        'x.tsv': SandboxFileKind.sheet,
        'x.xls': SandboxFileKind.sheet,
        'x.xlsx': SandboxFileKind.sheet,
        'x.json': SandboxFileKind.sheet,
        'x.jsonl': SandboxFileKind.sheet,
        'x.ppt': SandboxFileKind.slide,
        'x.pptx': SandboxFileKind.slide,
        'x.dart': SandboxFileKind.code,
        'x.py': SandboxFileKind.code,
        'x.js': SandboxFileKind.code,
        'x.ts': SandboxFileKind.code,
        'x.go': SandboxFileKind.code,
        'x.rs': SandboxFileKind.code,
        'x.c': SandboxFileKind.code,
        'x.cpp': SandboxFileKind.code,
        'x.h': SandboxFileKind.code,
        'x.java': SandboxFileKind.code,
        'x.sh': SandboxFileKind.code,
        'x.sql': SandboxFileKind.code,
        'x.html': SandboxFileKind.code,
        'x.xml': SandboxFileKind.code,
        'x.yaml': SandboxFileKind.code,
        'x.toml': SandboxFileKind.code,
        'x.ini': SandboxFileKind.code,
      };
      table.forEach((path, kind) {
        expect(classifySandboxFile(path), kind, reason: path);
      });
    });

    test('大小写不敏感', () {
      expect(classifySandboxFile('IMG.PNG'), SandboxFileKind.image);
      expect(classifySandboxFile('Report.Md'), SandboxFileKind.document);
      expect(classifySandboxFile('Main.PY'), SandboxFileKind.code);
    });

    test('扩展名缺失 / 隐藏文件 / 多点名', () {
      // 无扩展名 → 其他。
      expect(classifySandboxFile('Makefile'), SandboxFileKind.other);
      expect(sandboxFileExtension('Makefile'), '');
      // 隐藏文件的首点不算扩展名。
      expect(classifySandboxFile('.env'), SandboxFileKind.other);
      expect(classifySandboxFile('.gitignore'), SandboxFileKind.other);
      expect(sandboxFileExtension('.bashrc'), '');
      // 多点名取最后一段。
      expect(sandboxFileExtension('data.tar.gz'), '.gz');
      expect(classifySandboxFile('data.tar.gz'), SandboxFileKind.other);
      expect(classifySandboxFile('notes.final.PY'), SandboxFileKind.code);
      // 目录名带点不影响判定。
      expect(classifySandboxFile('v1.2/report.md'), SandboxFileKind.document);
      // 尾点 / 空串不崩。
      expect(sandboxFileExtension('weird.'), '');
      expect(classifySandboxFile(''), SandboxFileKind.other);
    });

    test('未知扩展名归其他，且不会被相似前缀误判', () {
      expect(classifySandboxFile('a.docx.txt'), SandboxFileKind.document);
      expect(classifySandboxFile('a.pdf'), SandboxFileKind.other);
      expect(classifySandboxFile('a.ps1'), SandboxFileKind.other);
      expect(classifySandboxFile('a.ipynb'), SandboxFileKind.other);
    });
  });

  group('SandboxFile 派生字段', () {
    test('名称 / 目录段 / 根目录标签', () {
      final nested = file('reports/2026/chart.png');
      expect(nested.name, 'chart.png');
      expect(nested.relativeDir, 'reports/2026');
      expect(nested.dirLabel, 'reports/2026');
      expect(nested.kind, SandboxFileKind.image);
      expect(nested.isImage, isTrue);

      final root = file('main.py');
      expect(root.relativeDir, '');
      expect(root.dirLabel, '（根）');
    });

    test('体积文案', () {
      expect(formatSandboxBytes(512), '512 B');
      expect(file('a.md', size: 2048).sizeLabel, '2.0 KB');
      expect(file('a.md', size: 5 * 1024 * 1024).sizeLabel, '5.0 MB');
    });

    test('显式传入的 kind 覆盖扩展名判定（只读一次分类）', () {
      final f = SandboxFile(
        path: '/sbx/x.bin',
        relativePath: 'x.bin',
        kind: SandboxFileKind.code,
      );
      expect(f.kind, SandboxFileKind.code);
    });

    test('missing 标记保留（磁盘已删的失效条目）', () {
      expect(file('gone.png', missing: true).missing, isTrue);
    });
  });

  group('搜索匹配', () {
    final f = file('reports/chart_q3.png');

    test('文件名命中', () {
      expect(sandboxFileMatchesQuery(f, 'chart'), isTrue);
      expect(sandboxFileMatchesQuery(f, 'CHART_Q3'), isTrue);
    });

    test('相对路径命中（目录段也算）', () {
      expect(sandboxFileMatchesQuery(f, 'reports'), isTrue);
      expect(sandboxFileMatchesQuery(f, 'ports/chart'), isTrue);
    });

    test('大小写不敏感 + 前后空格', () {
      expect(sandboxFileMatchesQuery(f, ' Q3.PNG '), isTrue); // 大小写 + 空格
      expect(sandboxFileMatchesQuery(f, ' CHART_Q3.PNG '), isTrue);
    });

    test('空查询不过滤', () {
      expect(sandboxFileMatchesQuery(f, ''), isTrue);
      expect(sandboxFileMatchesQuery(f, '   '), isTrue);
    });

    test('不命中', () {
      expect(sandboxFileMatchesQuery(f, 'video'), isFalse);
    });
  });

  group('排序', () {
    final base = <SandboxFile>[
      file('b.md', size: 100, at: DateTime.utc(2026, 1, 2)),
      file('a.md', size: 300, at: DateTime.utc(2026, 1, 5)),
      file('c.md', size: 200, at: DateTime.utc(2026, 1, 3)),
    ];

    test('默认修改时间倒序', () {
      final sorted = sortSandboxFiles(base, SandboxFileSortBy.modified);
      expect(sorted.map((f) => f.name), <String>['a.md', 'c.md', 'b.md']);
    });

    test('升序 / 名称 / 大小', () {
      expect(
        sortSandboxFiles(base, SandboxFileSortBy.name, ascending: true)
            .map((f) => f.name),
        <String>['a.md', 'b.md', 'c.md'],
      );
      expect(
        sortSandboxFiles(base, SandboxFileSortBy.size, ascending: true)
            .map((f) => f.sizeBytes),
        <int>[100, 200, 300],
      );
    });

    test('名称排序大小写不敏感', () {
      final mixed = <SandboxFile>[file('Zed.md'), file('alpha.md')];
      expect(
        sortSandboxFiles(mixed, SandboxFileSortBy.name, ascending: true)
            .map((f) => f.name),
        <String>['alpha.md', 'Zed.md'],
      );
    });

    test('排序稳定：同值项保持进入顺序', () {
      final same = <SandboxFile>[
        file('x1.md', size: 7, at: DateTime.utc(2026, 3, 1)),
        file('x2.md', size: 7, at: DateTime.utc(2026, 3, 1)),
        file('x3.md', size: 7, at: DateTime.utc(2026, 3, 1)),
      ];
      // 排序键完全相同时（mtime / size），两个方向都必须保持原序。
      for (final by in <SandboxFileSortBy>[
        SandboxFileSortBy.modified,
        SandboxFileSortBy.size,
      ]) {
        for (final asc in <bool>[false, true]) {
          expect(
            sortSandboxFiles(same, by, ascending: asc).map((f) => f.name),
            <String>['x1.md', 'x2.md', 'x3.md'],
            reason: 'by=$by ascending=$asc',
          );
        }
      }
      // 名称不区分大小写相同也算同值。
      final sameName = <SandboxFile>[
        file('x/a.md'),
        file('y/A.md'),
        file('z/a.MD'),
      ];
      expect(
        sortSandboxFiles(sameName, SandboxFileSortBy.name, ascending: true)
            .map((f) => f.relativePath),
        <String>['x/a.md', 'y/A.md', 'z/a.MD'],
      );
    });

    test('缺 mtime 的项排到末尾，且不参与「假时间」比较', () {
      final withNull = <SandboxFile>[
        file('no-time.md'),
        file('has.md', at: DateTime.utc(2026, 1, 1)),
      ];
      final sorted = sortSandboxFiles(withNull, SandboxFileSortBy.modified);
      expect(sorted.map((f) => f.name), <String>['has.md', 'no-time.md']);
    });

    test('类型排序同类型内按相对路径，保持稳定', () {
      final mixed = <SandboxFile>[
        file('z.py'),
        file('b.md'),
        file('a.png'),
      ];
      final sorted =
          sortSandboxFiles(mixed, SandboxFileSortBy.kind, ascending: true);
      // 声明序：image → document → code。
      expect(
        sorted.map((f) => f.relativePath),
        <String>['a.png', 'b.md', 'z.py'],
      );
      // 同类型内按相对路径升序（不是随机/进入顺序）。
      final sameKind = <SandboxFile>[file('b.py'), file('a.py'), file('c.py')];
      expect(
        sortSandboxFiles(sameKind, SandboxFileSortBy.kind, ascending: true)
            .map((f) => f.relativePath),
        <String>['a.py', 'b.py', 'c.py'],
      );
    });

    test('不修改入参列表', () {
      final input = <SandboxFile>[...base];
      sortSandboxFiles(input, SandboxFileSortBy.size);
      expect(input.map((f) => f.name), <String>['b.md', 'a.md', 'c.md']);
    });
  });

  group('分组与计数恒等', () {
    final files = <SandboxFile>[
      file('chart.png'),
      file('shots/hero.mp4'),
      file('report.md'),
      file('sales.csv'),
      file('plot.py'),
      file('blob.dat'),
    ];

    test('按类型分组：每组计数 = 成员数，总和 = 输入数', () {
      final groups = groupSandboxFiles(files, SandboxFileGroupBy.kind);
      expect(
        groups.map((g) => '${g.label}:${g.count}').toList(),
        <String>['图片:1', '视频:1', '文档:1', '表格:1', '代码:1', '其他:1'],
      );
      expect(groups.fold(0, (n, g) => n + g.count), files.length);
      for (final g in groups) {
        expect(g.count, g.files.length);
      }
    });

    test('按类型分组跳过空组，且按声明序输出', () {
      final few = <SandboxFile>[file('b.py'), file('a.png'), file('c.py')];
      final groups = groupSandboxFiles(few, SandboxFileGroupBy.kind);
      expect(groups.map((g) => g.label), <String>['图片', '代码']);
      // 组内保持传入顺序（分组不重排）。
      expect(groups.last.files.map((f) => f.name), <String>['b.py', 'c.py']);
    });

    test('按目录分组：根在前，其余升序，空组不列', () {
      final groups = groupSandboxFiles(files, SandboxFileGroupBy.directory);
      expect(groups.map((g) => '${g.label}:${g.count}').toList(),
          <String>['（根）:5', 'shots:1']);
      expect(groups.fold(0, (n, g) => n + g.count), files.length);
      expect(groups.first.directory, '');
    });

    test('不分组 = 单组「全部」', () {
      final groups = groupSandboxFiles(files, SandboxFileGroupBy.none);
      expect(groups.length, 1);
      expect(groups.single.label, '全部');
      expect(groups.single.count, files.length);
    });

    test('空列表 → 分组结果为空（不分组除外）', () {
      expect(groupSandboxFiles(<SandboxFile>[], SandboxFileGroupBy.kind), isEmpty);
      expect(
        groupSandboxFiles(<SandboxFile>[], SandboxFileGroupBy.directory),
        isEmpty,
      );
      expect(
        groupSandboxFiles(<SandboxFile>[], SandboxFileGroupBy.none).single.count,
        0,
      );
    });

    test('类型计数恒含 8 类（含 0 计数项）', () {
      final counts = sandboxKindCounts(files);
      expect(counts.length, SandboxFileKind.values.length);
      expect(counts[SandboxFileKind.image], 1);
      expect(counts[SandboxFileKind.slide], 0);
      expect(
        counts.values.fold(0, (a, b) => a + b),
        files.length,
        reason: '各类型之和必须等于条目数',
      );
    });

    test('分组前排序不影响总和', () {
      final sorted = sortSandboxFiles(files, SandboxFileSortBy.name);
      final groups = groupSandboxFiles(sorted, SandboxFileGroupBy.kind);
      expect(groups.fold(0, (n, g) => n + g.count), files.length);
    });
  });
}
