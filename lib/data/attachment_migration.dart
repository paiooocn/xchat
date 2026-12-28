import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../models/message_attachment.dart';
import '../models/session.dart';
import 'attachment_store.dart';
import 'xml/session_xml.dart';

/// Edit the existing document so unknown fields and conversation timestamps
/// survive. No failed import or failed XML replacement authorizes a deletion.
Future<Session> openAndRepairSession(File xml) async {
  final original = await xml.readAsString();
  final session = SessionXml.decode(original, filePath: xml.path);
  if (!original.contains('<attachment') && !original.contains('<files')) {
    return session;
  }
  final sandbox = p.normalize(session.sandbox);
  final document = XmlDocument.parse(original);
  final copies = <String, File>{};
  var changed = false;
  for (final user in document.rootElement.findElements('user')) {
    var files = user.getElement('files');
    for (final group in user.childElements.toList()) {
      final legacy = group.name.local == 'attachments';
      if (!legacy && group.name.local != 'files') continue;
      final entries = group
          .findElements(legacy ? 'attachment' : 'file')
          .toList();
      for (final node in entries) {
        final item = SessionXml.decodeAttachment(node, sandbox);
        if (item == null || item.kind == AttachmentKind.image) continue;
        final source = p.normalize(item.path!);
        File? target;
        if (p.equals(p.dirname(source), p.join(sandbox, 'attachments'))) {
          try {
            target =
                copies[source] ??
                await _migrateFile(sandbox, File(source), item.name);
            if (target != null) copies[source] = target;
          } on FileSystemException catch (e) {
            debugPrint('Attachment migration deferred: $e');
          }
        }
        if (!legacy && target == null) continue;
        final path = target == null
            ? node.innerText.trim()
            : p.relative(target.path, from: sandbox);
        final name = target == null ? item.name : p.basename(target.path);
        if (files == null) {
          files = XmlElement(XmlName('files'));
          user.children.insert(user.children.indexOf(group) + 1, files);
        }
        final replacement = XmlElement(
          XmlName('file'),
          [XmlAttribute(XmlName('name'), name)],
          [XmlText(path)],
        );
        if (legacy) {
          files.children.add(replacement);
          group.children.remove(node);
        } else {
          group.children[group.children.indexOf(node)] = replacement;
        }
        changed = true;
      }
      if (legacy &&
          entries.isNotEmpty &&
          group.childElements.isEmpty &&
          group.innerText.trim().isEmpty) {
        user.children.remove(group);
      }
    }
  }
  if (!changed) return session;
  final updated = document.toXmlString();
  final repaired = SessionXml.decode(updated, filePath: xml.path);
  try {
    final temp = await xml.parent.createTemp('.repair-');
    try {
      final staged = File(p.join(temp.path, 'session.xml'));
      await staged.writeAsString(updated, flush: true);
      final latest = await xml.readAsString();
      if (latest != original) {
        return SessionXml.decode(latest, filePath: xml.path);
      }
      // No delete-and-retry fallback: retain the original if rename fails.
      await staged.rename(xml.path);
    } finally {
      await temp.delete(recursive: true);
    }
  } on FileSystemException catch (e) {
    debugPrint('Session repair deferred: $e');
    return SessionXml.decode(await xml.readAsString(), filePath: xml.path);
  }
  if (copies.isNotEmpty) {
    try {
      await _removeUnreferenced(xml.parent, copies);
    } on FileSystemException catch (e) {
      debugPrint('Keeping original attachments: $e');
    }
  }
  return repaired;
}

Future<File?> _migrateFile(
  String sandbox,
  File source,
  String displayName,
) async {
  if (await FileSystemEntity.type(source.path, followLinks: false) !=
      FileSystemEntityType.file) {
    return null;
  }
  final root = await Directory(sandbox).resolveSymbolicLinks();
  if (!p.equals(
    await source.parent.resolveSymbolicLinks(),
    p.join(root, 'attachments'),
  )) {
    return null;
  }
  final dir = Directory(p.join(sandbox, 'externals'));
  await dir.create(recursive: true);
  if (!p.equals(await dir.resolveSymbolicLinks(), p.join(root, 'externals'))) {
    return null;
  }

  var name = p.windows.basename(displayName.trim());
  if (name.isEmpty || name == '.' || name == '..' || name.contains(':')) {
    name = p.basename(source.path);
  }
  // Legacy Office imports sometimes contain only the extracted .txt.
  final ext = p.extension(source.path);
  if (ext.isNotEmpty && p.extension(name).toLowerCase() != ext.toLowerCase()) {
    name += ext;
  }
  final target = await importExternalFile(
    source,
    dir,
    originalName: name,
    reuse: (candidate) => _sameContents(source, candidate),
  );
  if (!await _sameContents(source, target)) return null;
  return target;
}

Future<bool> _sameContents(File a, File b) async {
  for (final file in [a, b]) {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
  }
  final length = await a.length();
  if (length != await b.length()) return false;
  final left = await a.open();
  try {
    final right = await b.open();
    try {
      final x = Uint8List(65536);
      final y = Uint8List(65536);
      var remaining = length;
      while (remaining > 0) {
        final n = remaining < x.length ? remaining : x.length;
        if (await left.readInto(x, 0, n) != n ||
            await right.readInto(y, 0, n) != n ||
            !listEquals(x, y)) {
          return false;
        }
        remaining -= n;
      }
      return await left.length() == length && await right.length() == length;
    } finally {
      await right.close();
    }
  } finally {
    await left.close();
  }
}

/// Only retire engine-generated names. Check every local session, including
/// archived sessions and free-text tool references. Uncertainty keeps copies.
Future<void> _removeUnreferenced(
  Directory sessions,
  Map<String, File> copies,
) async {
  final candidates = {...copies}
    ..removeWhere(
      (path, _) => !RegExp(
        r'^[a-zA-Z0-9]+-[0-9]+(?:\.[^/\\]+)?$',
      ).hasMatch(p.basename(path)),
    );
  if (candidates.isEmpty) return;
  await for (final entry in sessions.list(followLinks: false)) {
    if (!entry.path.toLowerCase().endsWith('.xml')) continue;
    if (entry is! File) return;
    try {
      final content = await entry.readAsString();
      final doc = XmlDocument.parse(content);
      final text = doc.innerText.toLowerCase();
      final raw = content.toLowerCase();
      candidates.removeWhere((path, _) {
        final name = p.basename(path).toLowerCase();
        return text.contains(name) || raw.contains(name);
      });
    } on FormatException {
      return;
    } on XmlException {
      return;
    }
    if (candidates.isEmpty) return;
  }
  for (final entry in candidates.entries) {
    final source = File(entry.key);
    final root = await source.parent.parent.resolveSymbolicLinks();
    if (!p.equals(
          await source.parent.resolveSymbolicLinks(),
          p.join(root, 'attachments'),
        ) ||
        !p.equals(
          await entry.value.parent.resolveSymbolicLinks(),
          p.join(root, 'externals'),
        )) {
      continue;
    }
    if (await _sameContents(source, entry.value)) await source.delete();
  }
}
