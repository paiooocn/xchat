import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// Only rewrite machine-readable paths. Never replace matching text in messages.
Future<void> relocateXml(File file, String relative, String root) async {
  if (!RegExp(r'^(sessions|projects)/[^/]+\.xml$').hasMatch(relative)) return;
  final xml = XmlDocument.parse(await file.readAsString());
  final node = xml.rootElement;
  final id = (node.getElement('meta') ?? node).getElement('id')?.innerText;
  if (id != null && (id != p.basenameWithoutExtension(relative))) {
    throw FormatException('编号与文件名不符 $relative');
  }
  final old = RegExp(
    r'^/(?:(?:sdcard|storage/emulated/\d+)/(?:com\.yimo\.xchat/data|Android/data/com\.yimo\.xchat/app_flutter)|data/(?:user/\d+|data)/com\.yimo\.xchat/app_flutter/XChat)(?=/|$)',
  );
  String move(String path) => path.replaceFirst(old, root);
  final path = node.getAttribute('sandbox');
  var changed = false;
  if (path != null && move(path) != path) {
    node.setAttribute('sandbox', move(path));
    changed = true;
  }
  for (final item in node.findAllElements('attachment')) {
    final text = item.innerText;
    if (move(text) != text) {
      item.innerText = move(text);
      changed = true;
    }
  }
  if (changed) await file.writeAsString(xml.toXmlString(), flush: true);
}
