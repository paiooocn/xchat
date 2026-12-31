import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../core/app_paths.dart';
import '../core/ids.dart';
import '../models/agent_workspace.dart';
import 'atomic_file.dart';

/// Rebase only state this installation of XChat owns; project names, messages
/// and linked directory strings are not path-rewritten. The caller has checked
/// entity IDs, schema, references, and timeline ordering before entry.
class AgentRelocation {
  static String owned(String root, String agent, String project) =>
      p.join(root, 'workspaces', agent, project);

  static String scratch(String root, String agent, String session) =>
      p.join(root, 'agents', agent, 'scratch', session);

  /// Reject symlink intermediates, even for app-owned paths. A broken link is
  /// not an absent directory. Never follow it when creating or publishing.
  static Future<void> checkPath(String root, String target) async {
    final relative = p.relative(target, from: root);
    if (p.isAbsolute(relative) || p.split(relative).contains('..')) {
      throw const FormatException('智能体内部路径超出数据根');
    }
    var path = root;
    for (final part in p.split(relative)) {
      path = p.join(path, part);
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const FormatException('智能体内部路径含有链接');
      }
    }
  }

  static Future<String?> _oldRoot(AppPaths paths, AgentJson state) async {
    final saved = state['storageRoot'];
    if (saved is String && p.isAbsolute(saved)) return saved;
    final agent = state['id'] as String;
    final global = state['global'] as String;
    final file = File(
      p.join(paths.agentsDir, agent, 'sessions', '$global.xml'),
    );
    try {
      await checkPath(paths.root, file.path);
      final node = XmlDocument.parse(await file.readAsString()).rootElement;
      final value = node.getAttribute('sandbox');
      if (value == null || !p.isAbsolute(value)) return null;
      final parts = p.split(value);
      if (parts.length <= 4) return null;
      final prefix = p.joinAll(parts.take(parts.length - 4));
      return p.equals(value, scratch(prefix, agent, global)) ? prefix : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    } on XmlException {
      return null;
    }
  }

  static Future<void> migrate(AppPaths paths, AgentJson state) async {
    final agent = state['id'] as String;
    final old = await _oldRoot(paths, state);
    final moved = old != null && !p.equals(old, paths.root);
    final differentDevice =
        state['installation'] != null &&
        state['installation'] != paths.installationId;
    if (!moved &&
        !differentDevice &&
        state['storageRoot'] == paths.root &&
        state['installation'] == paths.installationId) {
      return;
    }
    final file = p.join(paths.agentsDir, 'state.json');
    await checkPath(paths.root, file);
    final projects = (state['projects'] as List).cast<AgentJson>();
    final tasks = (state['tasks'] as List).cast<AgentJson>();
    final links = (state['links'] as List).cast<AgentJson>();

    // A pending marker makes metadata-last relocation restartable for an old
    // manifest that did not record its origin. It never names a write target.
    final marker = File('$file.relocation');
    await checkPath(paths.root, marker.path);
    String? from = old;
    if (await marker.exists()) {
      final saved = jsonDecode(await marker.readAsString()) as Map;
      if (saved['agent'] != agent ||
          saved['from'] is! String ||
          !p.isAbsolute(saved['from'] as String)) {
        throw const FormatException('迁移记录无效，已保留原件');
      }
      from = saved['from'] as String;
    }
    final rebase = from != null && !p.equals(from, paths.root);
    if (rebase || differentDevice) {
      if (rebase && !await marker.exists()) {
        await writeAtomic(
          marker.path,
          jsonEncode({'agent': agent, 'from': from}),
        );
      }
      final actualRoot = await Directory(paths.root).resolveSymbolicLinks();
      final byTask = {for (final t in tasks) t['id']: t};
      for (final link in links) {
        final id = link['id'] as String;
        final t = byTask[link['workTaskId']];
        final global = link['role'] == AgentRole.global.name;
        final managed = t?['workspaceType'] == 'managed';
        if (!rebase || (!global && !managed)) continue;
        final was = global
            ? scratch(from, agent, id)
            : owned(from, agent, t!['projectId'] as String);
        final next = global
            ? scratch(paths.root, agent, id)
            : owned(paths.root, agent, t!['projectId'] as String);
        final xml = File(p.join(paths.agentsDir, agent, 'sessions', '$id.xml'));
        await checkPath(paths.root, xml.path);
        await checkPath(paths.root, next);
        // Missing or malformed records are isolated by AgentStore.open. Never
        // repair or overwrite their original bytes from guessed content.
        if (!await xml.exists()) continue;
        XmlDocument doc;
        try {
          doc = XmlDocument.parse(await xml.readAsString());
        } on XmlException {
          continue;
        }
        final node = doc.rootElement;
        if (node.getElement('meta')?.getElement('id')?.innerText != id) {
          continue;
        }
        final sandbox = node.getAttribute('sandbox');
        if (sandbox != was && sandbox != next) continue;
        var changed = sandbox != next;
        if (changed) node.setAttribute('sandbox', next);
        for (final user in node.findAllElements('user')) {
          for (final pair in [
            ('files', 'file'),
            ('attachments', 'attachment'),
          ]) {
            for (final entry
                in user.getElement(pair.$1)?.findElements(pair.$2) ??
                    const <XmlElement>[]) {
              final source = entry.innerText;
              if (p.isAbsolute(source) && p.isWithin(was, source)) {
                entry.innerText = p.join(next, p.relative(source, from: was));
                changed = true;
              }
            }
          }
        }
        if (changed) await writeAtomic(xml.path, doc.toXmlString());
        // New scratch is app-owned, unlike both managed and linked working
        // roots. Never manufacture a missing project or its results.
        if (global) await Directory(next).create(recursive: true);
      }
      for (final project in projects) {
        if (project['workspaceType'] == 'managed') {
          if (rebase) {
            final id = project['id'] as String;
            if (project['root'] != owned(from, agent, id)) {
              throw const FormatException('托管目录归属不符，已停止迁移');
            }
            project['root'] = owned(paths.root, agent, id);
            project['canonical'] = owned(actualRoot, agent, id);
          }
        } else if (project['linked'] == true) {
          project['needsReauthorization'] = true;
        }
      }
      for (final task in tasks) {
        if (task['workspaceType'] == 'managed' && rebase) {
          final pid = task['projectId'] as String;
          if (task['root'] != owned(from, agent, pid)) {
            throw const FormatException('任务托管快照无效');
          }
          task['root'] = owned(paths.root, agent, pid);
          task['canonical'] = owned(actualRoot, agent, pid);
        }
        if ([
          'queued',
          'running',
          'waitingResource',
          'waitingApproval',
        ].contains(task['status'])) {
          task['status'] = WorkStatus.interrupted.name;
          task['runId'] ??= newId();
          task['revision'] = (task['revision'] as int) + 1;
          task['result'] = '数据根或设备已更换，请核对文件和既有操作后手动恢复。';
        }
      }
      for (final e in (state['timeline'] as List).cast<AgentJson>()) {
        // The timeline lives in immutable day snapshots; reject any outstanding
        // coordinator turn through the normal crash path rather than allowing a
        // queued command to acquire a different device's authority. The caller
        // persists changed day snapshots before publishing the new manifest.
        if (e['delivery'] == 'pending') e['delivery'] = 'running';
      }
    }
    state['storageRoot'] = paths.root;
    state['installation'] = paths.installationId;
  }
}
