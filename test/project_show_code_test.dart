import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/data/xml/project_xml.dart';
import 'package:xchat/models/catalog_index.dart';
import 'package:xchat/models/project.dart';

/// 项目配置 `show_code_files`（资源查看是否列出「代码」类文件）：
/// 默认不看（false），打开后在 XML / 索引 / JSON 里往返。
void main() {
  Project project({bool showCodeFiles = false}) => Project(
        id: 'p1',
        name: '项目一',
        sandbox: '/tmp/xchat/projects/p1',
        createdAt: DateTime.utc(2025),
        updatedAt: DateTime.utc(2025),
        showCodeFiles: showCodeFiles,
      );

  group('ProjectXml', () {
    test('默认不看：不写 show_code_files 元素（旧文件字节不变）', () {
      final xml = ProjectXml.encode(project());
      expect(xml.contains('show_code_files'), isFalse);
      final decoded = ProjectXml.decode(xml,
          filePath: '/tmp/xchat/projects/p1.xml');
      expect(decoded.showCodeFiles, isFalse);
    });

    test('打开后往返 true', () {
      final xml = ProjectXml.encode(project(showCodeFiles: true));
      expect(xml.contains('<show_code_files>true</show_code_files>'), isTrue);
      final decoded = ProjectXml.decode(xml,
          filePath: '/tmp/xchat/projects/p1.xml');
      expect(decoded.showCodeFiles, isTrue);
    });

    test('旧档（无该元素）读出不看', () {
      const legacy = '''<?xml version="1.0" encoding="UTF-8"?>
<project sandbox="/tmp/xchat/projects/p1">
  <id>p1</id>
  <name>项目一</name>
</project>
''';
      final decoded = ProjectXml.decode(legacy,
          filePath: '/tmp/xchat/projects/p1.xml');
      expect(decoded.showCodeFiles, isFalse);
    });
  });

  group('ProjectIndexEntry', () {
    test('随索引往返', () {
      final entry = ProjectIndexEntry.fromProject(project(showCodeFiles: true));
      expect(entry.toJson()['show_code_files'], isTrue);
      expect(entry.toProject().showCodeFiles, isTrue);
      final restored = ProjectIndexEntry.fromJson(entry.toJson());
      expect(restored.showCodeFiles, isTrue);
      expect(restored.toProject().showCodeFiles, isTrue);
    });

    test('默认不看时不写字段；旧索引（无字段）读出不看', () {
      final entry = ProjectIndexEntry.fromProject(project());
      expect(entry.toJson().containsKey('show_code_files'), isFalse);
      final restored = ProjectIndexEntry.fromJson(<String, Object?>{
        'id': 'p1',
        'sandbox': '/tmp/xchat/projects/p1',
      });
      expect(restored.showCodeFiles, isFalse);
    });
  });

  group('Project JSON', () {
    test('默认不写字段；打开后往返 true', () {
      expect(project().toJson().containsKey('show_code_files'), isFalse);
      final on = project(showCodeFiles: true);
      expect(on.toJson()['show_code_files'], isTrue);
      expect(Project.fromJson(on.toJson()).showCodeFiles, isTrue);
      expect(Project.fromJson(project().toJson()).showCodeFiles, isFalse);
    });
  });
}
