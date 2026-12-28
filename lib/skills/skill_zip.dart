import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'skill_store.dart';

const maxSkillZipBytes = 32 * 1024 * 1024;
const _maxEntries = 1024;

void _checkBudget(int count, int size) {
  if (count > _maxEntries || size > maxSkillZipBytes || size < 0) {
    throw const FormatException('技能包最多包含 1024 个条目，压缩前后均不能超过 32 MiB');
  }
}

String _safePath(String path) {
  final name = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  final parts = name.split('/');
  if (parts.length > 64 ||
      parts.any(
        (part) =>
            part.isEmpty ||
            part.endsWith('.') ||
            part.endsWith(' ') ||
            part.contains(RegExp(r'[\\:*?"<>|\x00-\x1f]')) ||
            RegExp(
              r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
              caseSensitive: false,
            ).hasMatch(part),
      )) {
    throw const FormatException('技能包包含不安全或不兼容的路径');
  }
  return name;
}

extension SkillZip on SkillStore {
  Future<Uint8List> exportZip(String id) async {
    if ((await read(id)).metadata.source == SkillSource.builtIn) {
      final archive = Archive()
        ..add(ArchiveFile.string('$id/SKILL.md', await text(id)));
      return ZipEncoder().encodeBytes(archive);
    }
    final dir = (await folder(id)).path;
    return Isolate.run(() => _pack(dir, id));
  }

  Future<String> importZip(Uint8List bytes) async {
    _checkBudget(0, bytes.length);
    await ensureRoot();
    final tmp = await Directory(root).createTemp('.zip-');
    try {
      final path = tmp.path;
      await Isolate.run(() => _unpack(bytes, path));
      final source = await File(p.join(path, 'SKILL.md')).readAsString();
      final id = SkillDefinition.parse(source).metadata.name;
      await save(source, from: tmp);
      return id;
    } finally {
      await tmp.delete(recursive: true);
    }
  }
}

Uint8List _pack(String dir, String id) {
  final archive = Archive();
  var total = 0;
  final seen = <String>{};
  for (final entity in Directory(
    dir,
  ).listSync(recursive: true, followLinks: false)) {
    final relative = p.split(p.relative(entity.path, from: dir)).join('/');
    final name = _safePath('$id/$relative');
    if (entity is File && relative.endsWith('/SKILL.md')) {
      throw const FormatException('技能包只支持一个 SKILL.md，请移除嵌套技能');
    }
    if (!seen.add(name.toLowerCase())) {
      throw const FormatException('存在仅大小写不同的重复路径');
    }
    if (entity is Link) throw const FormatException('不支持导出符号链接');
    if (entity is File) total += entity.lengthSync();
    _checkBudget(seen.length, total);
    if (entity is File) {
      archive.add(ArchiveFile.bytes(name, entity.readAsBytesSync()));
    } else if (entity is Directory) {
      archive.add(ArchiveFile.directory('$name/'));
    }
  }
  final result = ZipEncoder().encodeBytes(archive);
  _checkBudget(archive.length, result.length);
  return result;
}

void unpackSkillRepository(Uint8List bytes, String destination) =>
    _unpack(bytes, destination, repository: true);

void _unpack(Uint8List bytes, String destination, {bool repository = false}) {
  _checkBudget(0, bytes.length);
  final links = <String>{};
  // Bound the archive before decoding any entry, including symlink payloads.
  var total = 0;
  final seen = <String>{};
  for (final h in ZipDirectory().headers(
    InputMemoryStream(bytes),
    verify: true,
    files: false,
  )) {
    final name = _safePath(h.filename);
    if (!seen.add(name.toLowerCase())) throw const FormatException('技能包存在重复路径');
    final link = (h.externalFileAttributes >> 16) & 0xf000 == 0xa000;
    if (link) links.add(name);
    if ((link && !repository) || h.generalPurposeBitFlag & 1 != 0) {
      throw const FormatException('不支持符号链接或加密文件');
    }
    total += h.uncompressedSize;
    _checkBudget(seen.length, total);
  }
  final archive = ZipDecoder().decodeBytes(bytes, verify: true);
  final entries = archive
      .where((e) => !e.name.startsWith('__MACOSX/'))
      .toList();
  final manifests = entries
      .where((e) => e.isFile && p.posix.basename(e.name) == 'SKILL.md')
      .toList();
  if (!repository &&
      (manifests.length != 1 || manifests.single.name.split('/').length > 2)) {
    throw const FormatException('请导入仅包含一个技能的 ZIP，SKILL.md 应位于根目录或一层子目录');
  }
  final prefix = repository
      ? ''
      : manifests.single.name.substring(
          0,
          manifests.single.name.length - 'SKILL.md'.length,
        );
  for (final entry in entries) {
    final name = _safePath(entry.name);
    if (repository && (links.contains(name) || entry.isSymbolicLink)) continue;
    if (entry.isSymbolicLink) throw const FormatException('不支持符号链接');
    if (name == '.DS_Store' || (entry.isDirectory && '$name/' == prefix)) {
      continue;
    }
    if (!name.startsWith(prefix)) throw const FormatException('存在技能目录外的其他文件');
    final relative = name.substring(prefix.length);
    final target = p.joinAll([destination, ...relative.split('/')]);
    if (!p.isWithin(destination, target)) throw const FormatException('非法资源路径');
    if (entry.isDirectory) {
      Directory(target).createSync(recursive: true);
    } else {
      if (p.posix.basename(relative) == 'SKILL.md' &&
          entry.size > 1024 * 1024) {
        throw const FormatException('技能文件超过 1 MiB');
      }
      final file = File(target);
      file.parent.createSync(recursive: true);
      file.createSync(exclusive: true);
      file.writeAsBytesSync(entry.content);
    }
  }
}
