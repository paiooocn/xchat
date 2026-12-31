import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'skill_dependencies.dart';

enum SkillSource { user, builtIn, project }

class SkillMetadata {
  const SkillMetadata(
    this.name,
    this.description,
    this.fields, {
    this.source = SkillSource.user,
    this.toolDependencies = const SkillToolDependencies.empty(),
  });
  final String name;
  final String description;
  final YamlMap fields;
  final SkillSource source;
  final SkillToolDependencies toolDependencies;
}

class SkillDefinition {
  const SkillDefinition(this.metadata, this.body);
  final SkillMetadata metadata;
  final String body;

  static SkillDefinition parse(
    String text, {
    SkillSource source = SkillSource.user,
  }) {
    final lines = const LineSplitter().convert(
      text.replaceFirst(RegExp(r'^\uFEFF'), ''),
    );
    final end = lines.indexWhere((line) => line.trimRight() == '---', 1);
    if (lines.isEmpty || lines.first.trimRight() != '---' || end < 1) {
      throw const FormatException('请用两行 --- 包围 YAML 头部');
    }
    final fields = loadYaml(lines.sublist(1, end).join('\n'));
    if (fields is! YamlMap) throw const FormatException('需要 YAML 键值对');
    final name = fields['name'];
    final description = fields['description'];
    if (name is! String || !SkillStore.validName(name)) {
      throw const FormatException('name 需为 1–64 个小写字母、数字或连字符，不能以连字符开头或结尾');
    }
    if (description is! String ||
        description.trim().isEmpty ||
        description.length > 1024) {
      throw const FormatException('description 需要 1–1024 个字符');
    }
    final body = lines.skip(end + 1).join('\n').trim();
    if (body.isEmpty) throw const FormatException('技能正文不能为空');
    return SkillDefinition(
      SkillMetadata(
        name,
        description.trim(),
        fields,
        source: source,
        toolDependencies: SkillToolDependencies.parse(fields, body),
      ),
      body,
    );
  }
}

class SkillCatalog {
  final scripted = <String>{};
  final scriptPaths = <String, List<String>>{};
  final entries = <String, SkillMetadata>{};
  final errors = <String, String>{};
}

/// A skill's stable identifier is its directory name. Never follow links
/// when importing a tree or resolving a model-supplied resource.
class SkillStore {
  SkillStore(this.root);
  final String root;
  static const builtIns = {
    'deep-research',
    'skill-creator',
    'handoff',
    'task-planner',
    'html-visualization',
  };

  // Existing user entries, even malformed ones, retain their session references.
  Future<bool> _isBuiltIn(String id) async =>
      builtIns.contains(id) &&
      await FileSystemEntity.type(
            (await folder(id)).path,
            followLinks: false,
          ) ==
          FileSystemEntityType.notFound;

  Future<String> _asset(String id) =>
      rootBundle.loadString('assets/skills/$id.md');

  static bool validName(String id) =>
      RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$').hasMatch(id) &&
      !id.endsWith('-') &&
      !RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$').hasMatch(id);

  Future<void> ensureRoot() async {
    if (await Link(root).exists()) throw const FormatException('技能目录不能是链接');
    await Directory(root).create(recursive: true);
  }

  Future<Directory> folder(String id) async {
    if (!validName(id)) throw const FormatException('无效技能名称');
    await ensureRoot();
    final dir = Directory(p.join(root, id));
    if (await Link(dir.path).exists()) throw const FormatException('技能目录不能是链接');
    return dir;
  }

  Future<String> text(String id, [String path = 'SKILL.md']) async {
    if (await _isBuiltIn(id)) {
      if (path != 'SKILL.md') throw const FormatException('找不到技能文件');
      return _asset(id);
    }
    return _userText(id, path);
  }

  Future<String> _userText(String id, String path) async {
    var current = (await folder(id)).path;
    for (final part in path.split('/')) {
      if (part.isEmpty ||
          part == '.' ||
          part == '..' ||
          part.contains(RegExp(r'[\\:\x00]'))) {
        throw const FormatException('请提供技能目录内的相对路径');
      }
      current = p.join(current, part);
      if (await Link(current).exists()) {
        throw const FormatException('不允许读取符号链接');
      }
    }
    if (await FileSystemEntity.type(current, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('找不到技能文件');
    }
    final file = File(current);
    if (await file.length() > 1024 * 1024) {
      throw const FormatException('文本文件超过 1 MiB');
    }
    final value = await file.readAsString();
    if (value.contains('\x00')) throw const FormatException('仅支持 UTF-8 文本');
    return value;
  }

  Future<SkillDefinition> read(String id) async {
    final skill = await _isBuiltIn(id)
        ? SkillDefinition.parse(await _asset(id), source: SkillSource.builtIn)
        : SkillDefinition.parse(await _userText(id, 'SKILL.md'));
    if (skill.metadata.name != id) {
      throw const FormatException('name 与技能目录名不一致');
    }
    return skill;
  }

  Future<SkillCatalog> scan([Iterable<String>? selected]) async {
    final catalog = SkillCatalog();
    await ensureRoot();
    final ids =
        selected?.toSet().toList() ??
        await Directory(root)
            .list(followLinks: false)
            .where(
              (entry) =>
                  entry is Directory && !p.basename(entry.path).startsWith('.'),
            )
            .map((entry) => p.basename(entry.path))
            .toList();
    if (selected == null) ids.addAll(builtIns.difference(ids.toSet()));
    for (final id in ids..sort()) {
      try {
        catalog.entries[id] = (await read(id)).metadata;
      } catch (e) {
        catalog.errors[id] = e.toString();
      }
    }
    return catalog;
  }

  Future<void> save(String source, {String? editing, Directory? from}) async {
    final id = SkillDefinition.parse(source).metadata.name;
    if (utf8.encode(source).length > 1024 * 1024) {
      throw const FormatException('技能文件超过 1 MiB');
    }
    final dir = await folder(id);
    if (await _isBuiltIn(id)) throw const FormatException('内置技能只读，请使用其他名称');
    if (editing != null) {
      if (editing != id) throw const FormatException('编辑时不能修改 name，请新建技能');
      final file = File(p.join(dir.path, 'SKILL.md'));
      if (await Link(file.path).exists()) {
        throw const FormatException('技能文件不能是链接');
      }
      final tmp = await Directory(root).createTemp('.edit-');
      try {
        await File(
          p.join(tmp.path, 'SKILL.md'),
        ).writeAsString(source, flush: true);
        await File(p.join(tmp.path, 'SKILL.md')).rename(file.path);
      } finally {
        await tmp.delete(recursive: true);
      }
      return;
    }
    if (await dir.exists()) throw FormatException('技能 $id 已存在');
    if (from != null) {
      final src = await from.resolveSymbolicLinks();
      final dest = await Directory(root).resolveSymbolicLinks();
      if (p.equals(src, dest) || p.isWithin(src, dest)) {
        throw const FormatException('不能导入包含技能库的目录');
      }
    }
    final tmp = await Directory(root).createTemp('.import-');
    try {
      if (from != null) {
        await for (final entry in from.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entry is Link) throw const FormatException('请移除符号链接后再导入');
          final relative = p.relative(entry.path, from: from.path);
          if (relative == 'SKILL.md') continue;
          final target = p.join(tmp.path, relative);
          if (entry is Directory) {
            await Directory(target).create(recursive: true);
          }
          if (entry is File) await entry.copy(target);
        }
      }
      await File(
        p.join(tmp.path, 'SKILL.md'),
      ).writeAsString(source, flush: true);
      await tmp.rename(dir.path);
    } catch (_) {
      await tmp.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> importFolder(String path) async {
    final file = File(p.join(path, 'SKILL.md'));
    if (await Link(file.path).exists()) {
      throw const FormatException('技能文件不能是链接');
    }
    await save(await file.readAsString(), from: Directory(path));
  }
}
