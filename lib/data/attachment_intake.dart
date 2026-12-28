import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/message_attachment.dart';

/// Picker and drop share size limits. Only supported images travel inline.
class AttachmentIntake {
  AttachmentIntake({
    required this.staged,
    required this.unsupported,
    required this.oversized,
    required this.maxImageBytes,
    required this.maxFileBytes,
  });

  final List<MessageAttachment> staged;
  final List<String> unsupported;
  final List<String> oversized;
  final int maxImageBytes;
  final int maxFileBytes;

  /// A one-line summary of what was refused, or `null` when everything made it.
  String? get note {
    final notes = <String>[
      if (unsupported.isNotEmpty) '已忽略无法读取的条目：${unsupported.join('、')}',
      if (oversized.isNotEmpty)
        '已忽略超过体积上限的文件：${oversized.join('、')}'
            '（图片 ${_size(maxImageBytes)}，其他文件 ${_size(maxFileBytes)}，'
            '可在设置中调整）',
    ];
    return notes.isEmpty ? null : notes.join('\n');
  }

  static String _size(int bytes) =>
      bytes <= 0 ? '不限' : '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
}

/// Classifies [paths] into attachments. Never throws: an unreadable path lands
/// in [AttachmentIntake.unsupported].
Future<AttachmentIntake> collectAttachments(
  Iterable<String> paths, {
  required int maxImageBytes,
  required int maxFileBytes,
}) async {
  final staged = <MessageAttachment>[];
  final unsupported = <String>[];
  final oversized = <String>[];
  for (final path in paths) {
    final name = p.basename(path);
    try {
      final stat = await FileStat.stat(path);
      if (stat.type == FileSystemEntityType.directory) {
        // A dropped folder could be a whole project; silently importing its
        // tree would be worse than asking the user to point at files.
        unsupported.add('$name/（文件夹）');
        continue;
      }
      if (stat.type != FileSystemEntityType.file) {
        unsupported.add(name);
        continue;
      }
      final image = MessageAttachment.fromFile(path, name: name);
      if (image != null) {
        if (maxImageBytes > 0 && stat.size > maxImageBytes) {
          oversized.add(name);
        } else {
          staged.add(image);
        }
        continue;
      }
      if (maxFileBytes > 0 && stat.size > maxFileBytes) {
        oversized.add(name);
        continue;
      }
      staged.add(MessageAttachment.file(path, name: name));
    } catch (_) {
      unsupported.add(name);
    }
  }
  return AttachmentIntake(
    staged: staged,
    unsupported: unsupported,
    oversized: oversized,
    maxImageBytes: maxImageBytes,
    maxFileBytes: maxFileBytes,
  );
}
