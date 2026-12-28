import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'skill_store.dart';
import 'skill_zip.dart';

String? skillRepository(String input) {
  final text = input.trim().replaceAll('`', '');
  const slug = r'([a-zA-Z0-9_-][a-zA-Z0-9_.-]*/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*)';
  final command = RegExp(
    '^npx\\s+skills(?:@latest)?\\s+add\\s+(?:https://github\\.com/)?$slug(?:\\s+(?:-y|-g|--yes|--global))*\$',
  );
  final match = text.startsWith('npx')
      ? command.firstMatch(text)
      : RegExp(
          '(?:^|https://github\\.com/|安装\\s*|安装技能\\s*|安装\\s*skill\\s+|install\\s+)$slug(?=/?(?:[\\s，。！]|\$|的))',
          caseSensitive: false,
        ).firstMatch(text);
  if (match != null) return match[1]!.replaceFirst(RegExp(r'\.git$'), '');
  if (text.startsWith('npx') || text.contains('://')) {
    throw const FormatException(
      '请提供公开 GitHub 仓库，例如 zenstory-ai/oh-story，命令仅支持 -y 和 -g',
    );
  }
  return null;
}

Future<Uint8List> downloadSkills(String repo) async {
  final client = http.Client();
  try {
    return await (() async {
      final response = await client.send(
        http.Request(
          'GET',
          Uri.https('codeload.github.com', '/$repo/zip/HEAD'),
        ),
      );
      if (response.statusCode != 200) {
        throw HttpException('下载失败（HTTP ${response.statusCode}），请检查公开仓库地址');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > maxSkillZipBytes) {
          throw const FormatException('仓库超过 32 MiB');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    })().timeout(const Duration(minutes: 2));
  } finally {
    client.close();
  }
}

class InstallCandidate {
  InstallCandidate(this.source, [this.folder])
    : metadata = SkillDefinition.parse(source).metadata;
  final String source;
  final Directory? folder;
  final SkillMetadata metadata;
}

Future<List<InstallCandidate>> inspectSkills(
  Uint8List bytes,
  String path,
) => Isolate.run(() {
  unpackSkillRepository(bytes, path);
  final files = Directory(path)
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((f) => f.uri.pathSegments.last == 'SKILL.md')
      .toList();
  if (files.isEmpty) throw const FormatException('仓库里没有找到 SKILL.md');
  final candidates = <InstallCandidate>[];
  for (final file in files) {
    if (files.any(
      (other) =>
          other.path.startsWith(
            '${file.parent.path}${Platform.pathSeparator}',
          ) &&
          other.path != file.path,
    )) {
      continue;
    }
    try {
      candidates.add(InstallCandidate(file.readAsStringSync(), file.parent));
    } catch (e) {
      throw FormatException(
        '${file.parent.uri.pathSegments.reversed.skip(1).first}/SKILL.md 无效：$e',
      );
    }
  }
  return candidates..sort((a, b) => a.metadata.name.compareTo(b.metadata.name));
});
