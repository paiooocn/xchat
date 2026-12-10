/// 会话 sandbox 里的一个产出文件（浏览用的元数据，不含正文）。
///
/// 类型判定 / 搜索匹配 / 分组都收敛在本文件的纯函数里（与
/// `lib/models/sidebar_filter.dart` 同一口径）：分类只在 `classifySandboxFile`
/// 一处算，widget 里**不许**再按扩展名现算（设计文档 §4.1）。
library;

import 'package:path/path.dart' as p;

/// 资源类型（设计文档 §4.1 的 8 类）。
enum SandboxFileKind {
  image('图片'),
  video('视频'),
  audio('音频'),
  document('文档'),
  sheet('表格'),
  slide('演示'),
  code('代码'),
  other('其他');

  const SandboxFileKind(this.label);

  /// 界面文案。
  final String label;
}

/// 扩展名（小写、含点）→ 类型。分类表的**唯一出处**。
const Map<SandboxFileKind, Set<String>> kSandboxKindExtensions =
    <SandboxFileKind, Set<String>>{
  SandboxFileKind.image: <String>{
    '.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp',
  },
  SandboxFileKind.video: <String>{
    '.mp4', '.webm', '.mov', '.mkv', '.avi',
  },
  SandboxFileKind.audio: <String>{
    '.mp3', '.wav', '.m4a', '.aac', '.flac', '.ogg',
  },
  SandboxFileKind.document: <String>{
    '.md', '.txt', '.rst', '.doc', '.docx',
  },
  SandboxFileKind.sheet: <String>{
    '.csv', '.tsv', '.xls', '.xlsx', '.json', '.jsonl',
  },
  SandboxFileKind.slide: <String>{'.ppt', '.pptx'},
  SandboxFileKind.code: <String>{
    '.dart', '.py', '.js', '.ts', '.go', '.rs', '.c', '.cpp', '.h', '.java',
    '.sh', '.sql', '.html', '.xml', '.yaml', '.toml', '.ini',
  },
};

/// [path] 的扩展名（小写含点）；无扩展名 / 隐藏文件（`.bashrc`）返回 `''`。
///
/// 不用 `p.extension`：它把 `.bashrc` 这类首字母点当成文件名的一部分，多点名
/// （`a.tar.gz`）取最后一段 —— 这里要的正是「最后一段」，但隐藏文件必须算
/// 「无扩展名」，所以自己切。
String sandboxFileExtension(String path) {
  final name = p.basename(path.trim());
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return '';
  final ext = name.substring(dot).toLowerCase();
  // 尾点（`weird.`）算「无扩展名」，不然会得到一个孤开的 '.'。
  return ext == '.' ? '' : ext;
}

/// 按扩展名分类（大小写不敏感）；不命中 → [SandboxFileKind.other]。
SandboxFileKind classifySandboxFile(String path) {
  final ext = sandboxFileExtension(path);
  if (ext.isEmpty) return SandboxFileKind.other;
  for (final entry in kSandboxKindExtensions.entries) {
    if (entry.value.contains(ext)) return entry.key;
  }
  return SandboxFileKind.other;
}

/// 浏览排序维度（设计文档 §4.3）。
enum SandboxFileSortBy {
  modified('修改时间'),
  name('名称'),
  size('大小'),
  kind('类型');

  const SandboxFileSortBy(this.label);

  final String label;
}

/// 浏览分组方式。「按轮次」需要往会话 XML 记产出清单（P4），一期不做。
enum SandboxFileGroupBy {
  none('不分组'),
  kind('按类型'),
  directory('按目录');

  const SandboxFileGroupBy(this.label);

  final String label;
}

/// sandbox 里的一个文件（只带磁盘 stat 拿得到的字段）。
class SandboxFile {
  SandboxFile({
    required this.path,
    required this.relativePath,
    SandboxFileKind? kind,
    this.sizeBytes = 0,
    this.modifiedAt,
    this.missing = false,
  })  : name = p.basename(relativePath),
        kind = kind ?? classifySandboxFile(relativePath);

  /// 绝对路径（唯一键，也是「引用到对话 / 复制路径」用的值）。
  final String path;

  /// 相对 sandbox 的路径，一律正斜杠（界面只显示它，绝对路径只在元数据里）。
  final String relativePath;

  final String name;
  final SandboxFileKind kind;
  final int sizeBytes;
  final DateTime? modifiedAt;

  /// 已失效：扫描时 stat 不到（被外部删掉 / 无权限）。卡片置灰、不代删。
  final bool missing;

  /// 相对目录（`''` = sandbox 根）。
  String get relativeDir {
    final dir = p.dirname(relativePath);
    return (dir == '.' || dir == '') ? '' : dir;
  }

  /// 目录段的显示文案（根目录显示「（根）」）。
  String get dirLabel => relativeDir.isEmpty ? '（根）' : relativeDir;

  bool get isImage => kind == SandboxFileKind.image;

  /// 音频 / 视频：外部出口是**播放器**而不是编辑器，且 Linux 内置播受系统解码器限制。
  bool get isMedia =>
      kind == SandboxFileKind.video || kind == SandboxFileKind.audio;

  String get sizeLabel => formatSandboxBytes(sizeBytes);
}

/// 人类可读体积（128 KB / 1.5 MB）。
String formatSandboxBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 关键字是否命中文件（文件名 + 相对路径，大小写不敏感；空串恒真）。
bool sandboxFileMatchesQuery(SandboxFile file, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  return file.name.toLowerCase().contains(needle) ||
      file.relativePath.toLowerCase().contains(needle);
}

/// 稳定排序：同值项保持进入顺序（相等时用原始下标兜底，`List.sort` 本身
/// 不保证稳定，测试依赖这一点）。
List<SandboxFile> sortSandboxFiles(
  List<SandboxFile> files,
  SandboxFileSortBy by, {
  bool ascending = false,
}) {
  final decorated = <List<Object>>[];
  for (var i = 0; i < files.length; i++) {
    decorated.add(<Object>[files[i], i]);
  }
  decorated.sort((a, b) {
    final x = a.first as SandboxFile, y = b.first as SandboxFile;
    final origin = (a[1] as int).compareTo(b[1] as int);
    // 缺 mtime 的项恒排末尾：不随升/降序翻转，也不给它编个假时间。
    if (by == SandboxFileSortBy.modified) {
      final nx = x.modifiedAt == null, ny = y.modifiedAt == null;
      if (nx || ny) return nx && ny ? origin : (nx ? 1 : -1);
    }
    final order = _compareSandbox(x, y, by);
    if (order != 0) return ascending ? order : -order;
    return origin;
  });
  return <SandboxFile>[for (final item in decorated) item.first as SandboxFile];
}

int _compareSandbox(SandboxFile a, SandboxFile b, SandboxFileSortBy by) {
  switch (by) {
    case SandboxFileSortBy.modified:
      // 缺失 mtime 的排到最后（升序时），不给它编个假时间。
      final x = a.modifiedAt, y = b.modifiedAt;
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return x.compareTo(y);
    case SandboxFileSortBy.name:
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    case SandboxFileSortBy.size:
      return a.sizeBytes.compareTo(b.sizeBytes);
    case SandboxFileSortBy.kind:
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) return byKind;
      return a.relativePath.compareTo(b.relativePath);
  }
}

/// 一个分组（分组标题 + 计数 + 成员）。
class SandboxFileGroup {
  SandboxFileGroup({
    required this.label,
    required this.files,
    this.kind,
    this.directory,
  });

  final String label;
  final List<SandboxFile> files;

  /// 按类型分组时有值。
  final SandboxFileKind? kind;

  /// 按目录分组时有值（`''` = 根）。
  final String? directory;

  int get count => files.length;
}

/// 分组：恒等式 `sum(groups.count) == files.length`（计数与条目必须一致）。
///
/// * [SandboxFileGroupBy.none] → 单组「全部」；
/// * kind → 按 [SandboxFileKind] 声明序，只列非空组；
/// * directory → 根目录在前，其余按路径升序。
List<SandboxFileGroup> groupSandboxFiles(
  List<SandboxFile> files,
  SandboxFileGroupBy by,
) {
  if (by == SandboxFileGroupBy.none) {
    return <SandboxFileGroup>[SandboxFileGroup(label: '全部', files: files)];
  }
  if (by == SandboxFileGroupBy.kind) {
    final groups = <SandboxFileGroup>[];
    for (final kind in SandboxFileKind.values) {
      final members = <SandboxFile>[
        for (final f in files) if (f.kind == kind) f,
      ];
      if (members.isEmpty) continue;
      groups.add(
        SandboxFileGroup(label: kind.label, files: members, kind: kind),
      );
    }
    return groups;
  }
  final byDir = <String, List<SandboxFile>>{};
  for (final f in files) {
    byDir.putIfAbsent(f.relativeDir, () => <SandboxFile>[]).add(f);
  }
  final dirs = byDir.keys.toList()..sort((a, b) {
    if (a.isEmpty) return -1;
    if (b.isEmpty) return 1;
    return a.compareTo(b);
  });
  return <SandboxFileGroup>[
    for (final dir in dirs)
      SandboxFileGroup(
        label: dir.isEmpty ? '（根）' : dir,
        files: byDir[dir]!,
        directory: dir,
      ),
  ];
}

/// 「类型 → 数量」计数（左导航的类型段用；恒含全部 8 类，缺项记 0）。
Map<SandboxFileKind, int> sandboxKindCounts(Iterable<SandboxFile> files) {
  final counts = <SandboxFileKind, int>{
    for (final kind in SandboxFileKind.values) kind: 0,
  };
  for (final f in files) {
    counts[f.kind] = (counts[f.kind] ?? 0) + 1;
  }
  return counts;
}
