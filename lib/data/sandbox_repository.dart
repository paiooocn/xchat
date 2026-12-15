import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/message_attachment.dart';
import '../models/sandbox_file.dart';

/// 递归深度上限（sandbox 里 `charts/`、`runs/2026-11/` 这类嵌套比外部 md 目录常见，
/// 所以**故意**比 `ExternalDocRepository` 的 `kExternalScanMaxDepth = 3` 大）。
const int kSandboxScanMaxDepth = 4;

/// 条目上限；超限只回 `truncated`，界面顶部给黄条提示「用目录收窄」。
const int kSandboxScanMaxFiles = 2000;

/// 始终跳过的目录名（构建产物 / 依赖树，没有浏览价值）。
const Set<String> kSandboxSkippedDirs = <String>{
  '__pycache__',
  'node_modules',
  'build',
  'dist',
};

/// 用户上传附件所在目录（相对 sandbox）。默认**不**列进产出（P7），
/// 由 `scan(includeAttachments: true)` 放行。
const String kSandboxAttachmentsDir = 'attachments';

/// 一次扫描的结果。`error` 非空时 `files` 一定为空 —— 空态要显示真实原因，
/// 不能退化成「还没有产出文件」。
class SandboxScan {
  SandboxScan({
    required this.root,
    List<SandboxFile>? files,
    this.truncated = false,
    this.skippedCodeCount = 0,
    this.error,
  }) : files = files ?? <SandboxFile>[];

  /// 归一化后的 sandbox 绝对路径（空串 = 会话没有工作目录）。
  final String root;
  final List<SandboxFile> files;
  final bool truncated;

  /// `includeCode: false` 时被隐藏的「代码」类文件数（只计数，不列出）。
  final int skippedCodeCount;
  final String? error;

  bool get ok => error == null;

  int get totalBytes =>
      files.fold(0, (sum, f) => sum + (f.missing ? 0 : f.sizeBytes));

  String get sizeLabel => formatSandboxBytes(totalBytes);
}

/// `readTextPreview` 的结果（V3 的文本 / 代码 / Office 预览用）。
class SandboxTextPreview {
  SandboxTextPreview({
    required this.path,
    this.text = '',
    this.truncated = false,
    this.error,
  });

  final String path;
  final String text;

  /// 只读了前 [kMaxTextAttachmentChars] 个字符（或文件本身更长）。
  final bool truncated;
  final String? error;

  bool get ok => error == null;
}

/// 会话工作目录（sandbox）的**只读**访问层。
///
/// 架构不变量 2：UI 不碰文件系统，一律经 repository。本类**不提供任何写接口**
/// （P5：查看器一期只读，改文件请去系统文件管理器）。
///
/// 扫描纪律照 `ExternalDocRepository.scanDirectory`：只 `stat` 不读正文、
/// `followLinks: false`（防环）、跳过 `.` 开头项与 [kSandboxSkippedDirs]、
/// 单个子目录读失败只跳过该目录、返回 `truncated` 标志；阈值见
/// [kSandboxScanMaxDepth] / [kSandboxScanMaxFiles]（**故意**比外部 md 扫描大）。
class SandboxRepository {
  const SandboxRepository();

  /// 递归扫描 [sandbox] 的产出文件。
  ///
  /// [includeAttachments] = false（默认）时跳过 `<sandbox>/attachments/` ——
  /// 那是用户拖进来的输入，不算 agent 产出（P7）。
  ///
  /// [includeCode] = false 时不列出「代码」类文件（`SandboxFileKind.code`），
  /// 只把它们记进 [SandboxScan.skippedCodeCount]；默认 true 保持仓库层原样扫描，
  /// 资源查看器按项目配置传参（默认不看代码）。
  Future<SandboxScan> scan(
    String sandbox, {
    bool includeAttachments = false,
    bool includeCode = true,
    int maxDepth = kSandboxScanMaxDepth,
    int maxFiles = kSandboxScanMaxFiles,
  }) async {
    final raw = sandbox.trim();
    if (raw.isEmpty) {
      return SandboxScan(root: '', error: '会话还没有工作目录');
    }
    final root = p.normalize(p.absolute(raw));
    final directory = Directory(root);
    try {
      if (!await directory.exists()) {
        return SandboxScan(root: root, error: '工作目录不存在：$root');
      }
    } on FileSystemException catch (error) {
      return SandboxScan(root: root, error: '工作目录不可读：${_reason(error)}');
    }

    final files = <SandboxFile>[];
    var truncated = false;
    var skippedCode = 0;
    String? unreadable;

    Future<void> walk(Directory current, int depth) async {
      if (truncated || unreadable != null) return;
      List<FileSystemEntity> children;
      try {
        children = await current.list(followLinks: false).toList();
      } on FileSystemException catch (error) {
        // 单个子目录读不到 → 跳过；根目录读不到 → 这是整次扫描的错误。
        if (depth == 0) unreadable = '工作目录不可读：${_reason(error)}';
        return;
      }
      final subdirs = <Directory>[];
      for (final child in children) {
        final name = p.basename(child.path);
        if (name.startsWith('.')) continue; // .git / .venv / .memory …
        if (child is Link) continue; // 防环
        if (child is Directory) {
          subdirs.add(child);
          continue;
        }
        if (child is! File) continue;
        if (files.length >= maxFiles) {
          truncated = true;
          return;
        }
        var size = 0;
        DateTime? modified;
        var missing = false;
        try {
          final stat = await child.stat();
          size = stat.size;
          modified = stat.modified;
        } catch (_) {
          // 拿不到 stat（被外部删掉 / 无权限）：照样列出来，卡片置灰。
          missing = true;
        }
        final file = SandboxFile(
          path: p.normalize(child.path),
          relativePath: _relative(child.path, root),
          sizeBytes: size,
          modifiedAt: modified,
          missing: missing,
        );
        if (!includeCode && file.kind == SandboxFileKind.code) {
          skippedCode++;
          continue;
        }
        files.add(file);
      }
      if (depth >= maxDepth) return;
      subdirs.sort((a, b) => a.path.compareTo(b.path));
      for (final sub in subdirs) {
        final name = p.basename(sub.path);
        if (kSandboxSkippedDirs.contains(name)) continue;
        if (depth == 0 && name == kSandboxAttachmentsDir && !includeAttachments) {
          continue;
        }
        await walk(sub, depth + 1);
      }
    }

    await walk(directory, 0);
    if (unreadable != null) {
      return SandboxScan(root: root, error: unreadable);
    }

    files.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return SandboxScan(
      root: root,
      files: files,
      truncated: truncated,
      skippedCodeCount: skippedCode,
    );
  }

  /// 读文本预览（最多 [kMaxTextAttachmentChars] 字，与附件同一口径）。
  ///
  /// 只做**读**：不复制、不写、不改（P5）。超限部分不读进内存，`truncated`
  /// 为真时由界面提示「用外部编辑器打开完整文件」。
  Future<SandboxTextPreview> readTextPreview(
    String path, {
    int maxChars = kMaxTextAttachmentChars,
  }) async {
    final normalized = p.normalize(p.absolute(path));
    final file = File(normalized);
    RandomAccessFile? handle;
    try {
      if (!await file.exists()) {
        return SandboxTextPreview(path: normalized, error: '文件已不存在');
      }
      handle = await file.open();
      final stat = await file.stat();
      // 一次多读 4 倍字节：UTF-8 中文占 3 字节，按字符截断要留余量。
      final bytes = await handle.read(stat.size < maxChars * 4 + 4
          ? stat.size
          : maxChars * 4 + 4);
      if (bytes.contains(0)) {
        return SandboxTextPreview(
          path: normalized,
          error: '不是文本文件，请用外部程序打开',
        );
      }
      var text = utf8.decode(bytes, allowMalformed: true);
      text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      var cut = stat.size > bytes.length;
      if (text.length > maxChars) {
        text = text.substring(0, maxChars);
        cut = true;
      }
      return SandboxTextPreview(path: normalized, text: text, truncated: cut);
    } on FileSystemException catch (error) {
      return SandboxTextPreview(
        path: normalized,
        error: '读取失败：${_reason(error)}',
      );
    } finally {
      await handle?.close();
    }
  }

  /// 相对 sandbox 的路径，统一成正斜杠（界面与分组都用它）。
  static String _relative(String path, String root) =>
      p.relative(path, from: root).replaceAll(r'\', '/');

  static String _reason(FileSystemException error) =>
      error.osError?.message ?? error.message;
}
