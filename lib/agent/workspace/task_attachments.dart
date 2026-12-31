import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/ids.dart';
import '../../models/agent_workspace.dart';
import '../../models/message_attachment.dart';
import '../../models/session.dart';

/// Only picked inputs are supported. There is no model-controlled file path.
/// References are scoped by the timeline and contain no source-machine path.
class TaskAttachments {
  TaskAttachments(this.agentRoot);
  final String agentRoot;
  static const countLimit = 8;
  static const maxText = 512 * 1024, maxImage = 4 * 1024 * 1024;
  static final _id = RegExp(r'^[a-f0-9-]{36}$');
  static const prefix = 'xchat-upload-';
  static List<AgentJson> refs(AgentJson entry) =>
      (entry['attachments'] as List? ?? const []).cast<AgentJson>();
  static bool image(AgentJson ref) => ref['mime'] != 'text/plain';
  static String imageName(AgentJson ref) =>
      '$prefix${ref['id']}${p.extension(ref['name'] as String).toLowerCase()}';
  static bool valid(AgentJson ref) {
    final id = ref['id'], name = ref['name'], bytes = ref['bytes'];
    if (id is! String ||
        !_id.hasMatch(id) ||
        name is! String ||
        !_validName(name) ||
        bytes is! int ||
        bytes < 0 ||
        ref['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(ref['sha256'] as String)) {
      return false;
    }
    final mime =
        mimeForExtension(p.extension(name).toLowerCase()) ?? 'text/plain';
    return ref['mime'] == mime &&
        bytes <= (mime == 'text/plain' ? maxText : maxImage);
  }

  static bool _validName(String s) =>
      s.isNotEmpty &&
      s != '.' &&
      s != '..' &&
      s.length <= 160 &&
      !RegExp(r'[\\/:\x00-\x1f\x7f]').hasMatch(s);

  Future<Directory> _directory({bool create = false}) async {
    final root = Directory(agentRoot);
    final parent = await root.parent.resolveSymbolicLinks();
    if (!p.equals(
      await root.resolveSymbolicLinks(),
      p.join(parent, p.basename(agentRoot)),
    )) {
      throw StateError('智能体附件目录不可用');
    }
    final dir = Directory(p.join(root.path, 'uploads'));
    if (create) await dir.create();
    if (!p.equals(
      await dir.resolveSymbolicLinks(),
      p.join(parent, p.basename(agentRoot), 'uploads'),
    )) {
      throw StateError('智能体附件目录已改变');
    }
    return dir;
  }

  static Future<Uint8List> _bounded(File file, int limit) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('附件不是普通文件');
    }
    final handle = await file.open();
    try {
      if (await handle.length() > limit) {
        throw const FormatException('附件超过大小限制');
      }
      final bytes = await handle.read(limit + 1);
      if (bytes.length > limit) throw const FormatException('附件超过大小限制');
      return bytes;
    } finally {
      await handle.close();
    }
  }

  Future<List<AgentJson>> capture(List<String> paths) async {
    if (paths.length > countLimit) throw const FormatException('每条消息最多 8 个附件');
    final dir = await _directory(create: true);
    final completed = <File>[];
    try {
      final refs = <AgentJson>[];
      for (final path in paths) {
        final name = p.basename(path);
        if (!_validName(name)) throw const FormatException('附件名称无效');
        final mime = mimeForExtension(p.extension(name).toLowerCase());
        final bytes = await _bounded(
          File(path),
          mime == null ? maxText : maxImage,
        );
        if (mime == null &&
            (bytes.contains(0) ||
                !utf8.decoder
                    .convert(bytes)
                    .runes
                    .every((r) => r >= 32 || [9, 10, 13].contains(r)))) {
          throw const FormatException('仅支持 UTF-8 文本和常见图片');
        }
        final id = newId();
        final target = File(p.join(dir.path, id));
        await target.create(exclusive: true);
        completed.add(target);
        await target.writeAsBytes(bytes, flush: true);
        refs.add({
          'id': id,
          'name': name,
          'bytes': bytes.length,
          'mime': mime ?? 'text/plain',
          'sha256': sha256.convert(bytes).toString(),
        });
      }
      return refs;
    } catch (_) {
      for (final file in completed) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
  }

  Future<Uint8List> read(AgentJson ref) async {
    if (!valid(ref)) throw const FormatException('附件引用无效');
    final dir = await _directory();
    final bytes = await _bounded(
      File(p.join(dir.path, ref['id'] as String)),
      ref['bytes'] as int,
    );
    if (bytes.length != ref['bytes'] ||
        sha256.convert(bytes).toString() != ref['sha256']) {
      throw const FormatException('附件内容发生变化');
    }
    return bytes;
  }

  Future<String> readText(AgentJson ref, int offset, int length) async {
    if (image(ref) || offset < 0 || length < 1 || length > 8000) {
      throw const FormatException('附件读取范围无效');
    }
    final runes = utf8.decode(await read(ref)).runes.toList();
    if (offset > runes.length) throw const FormatException('附件偏移超过末尾');
    final end = (offset + length).clamp(offset, runes.length);
    return jsonEncode({
      'name': ref['name'],
      'offset': offset,
      'next': end < runes.length ? end : null,
      'text': String.fromCharCodes(runes, offset, end),
    });
  }
}

/// An agent image reference is virtual. Unlike ordinary imported files, it
/// must not be copied into the shared project directory by AgentEngine.
abstract interface class ScopedUserImages {
  Future<List<MessageAttachment>> resolveUserImages(
    Session owner,
    List<MessageAttachment> images,
  );
}
