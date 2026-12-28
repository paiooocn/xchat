import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/message_attachment.dart';

/// Reference local files in place. Import only files outside the sandbox.
Future<List<MessageAttachment>> storeAttachments(
  List<MessageAttachment> picked, {
  required String sandbox,
  required String messageId,
  required int maxImageBytes,
  required int maxFileBytes,
}) async {
  if (picked.isEmpty) return const [];
  final root = await Directory(sandbox).resolveSymbolicLinks();
  final stored = <MessageAttachment>[];
  for (final (index, file) in picked.indexed) {
    try {
      final image = file.kind == AttachmentKind.image;
      final source = file.path == null ? null : File(file.path!);
      if (source != null && file.data == null) {
        final resolved = await source.resolveSymbolicLinks();
        if (p.isWithin(root, resolved)) {
          stored.add(
            file.copyWith(
              path: p.join(sandbox, p.relative(resolved, from: root)),
            ),
          );
          continue;
        }
      }
      final dir = Directory(
        p.join(sandbox, image ? 'attachments' : 'externals'),
      );
      await dir.create(recursive: true);
      if (!p.equals(
        await dir.resolveSymbolicLinks(),
        p.join(root, p.basename(dir.path)),
      )) {
        continue; // Never write through a redirected import directory.
      }
      if (image) {
        final bytes = await file.readBytes();
        if (bytes == null ||
            (maxImageBytes > 0 && bytes.length > maxImageBytes)) {
          continue;
        }
        final ext = p.extension(file.path ?? file.name);
        final suffix = ext.isEmpty ? _extensionForMime(file.mimeType) : ext;
        final target = File(p.join(dir.path, '$messageId-${index + 1}$suffix'));
        await target.writeAsBytes(bytes);
        stored.add(file.copyWith(path: target.path));
      } else if (source != null) {
        if (maxFileBytes > 0 && await source.length() > maxFileBytes) continue;
        final target = await importExternalFile(source, dir);
        stored.add(MessageAttachment.file(target.path));
      }
    } on FileSystemException {
      // A vanished or unreadable file must not prevent the other imports.
      continue;
    }
  }
  return stored;
}

/// Reserve the destination atomically, including across concurrent sends.
Future<File> importExternalFile(
  File source,
  Directory dir, {
  String? originalName,
  Future<bool> Function(File)? reuse,
}) async {
  final name = originalName ?? p.basename(source.path);
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      p.windows.basename(name) != name ||
      p.posix.basename(name) != name ||
      p.windows.rootPrefix(name).isNotEmpty) {
    throw FileSystemException('Invalid attachment name', name);
  }
  final stem = p.basenameWithoutExtension(name);
  final ext = p.extension(name);
  for (var n = 0; ; n++) {
    final target = File(p.join(dir.path, n == 0 ? name : '$stem ($n)$ext'));
    try {
      await target.create(exclusive: true);
    } on FileSystemException {
      if (await FileSystemEntity.type(target.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        rethrow;
      }
      if (reuse != null && await reuse(target)) return target;
      continue;
    }
    try {
      await source.openRead().pipe(target.openWrite());
      return target;
    } catch (_) {
      await target.delete();
      rethrow;
    }
  }
}

String _extensionForMime(String mimeType) => switch (mimeType) {
  'image/png' => '.png',
  'image/jpeg' => '.jpg',
  'image/webp' => '.webp',
  'image/gif' => '.gif',
  'image/bmp' => '.bmp',
  _ => '.bin',
};
