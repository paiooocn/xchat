import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/skills/skill_dependencies.dart';
import 'package:xchat/skills/skill_security.dart';
import 'package:xchat/skills/skill_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SkillToolDependencies parse(String headers, String body) =>
      SkillDefinition.parse(
        '---\nname: specimen\ndescription: 测试技能\n$headers\n---\n$body',
      ).metadata.toolDependencies;

  test('explicit dependencies are authoritative, required beats optional', () {
    final d = parse('''
required-tools:
  - web_search
  - webview_fetch
tool-dependencies:
  required: [web_search, unknown_tool]
  recommended: [webview_fetch, datetime, unavailable_tool, unknown_other]
allowed-tools: unrelated_tool''', '工具：`shell`');
    expect(d.required, ['web_search', 'webview_fetch', 'unknown_tool']);
    expect(d.recommended, ['datetime', 'unavailable_tool', 'unknown_other']);
    expect(d.origins['webview_fetch'], SkillDependencyOrigin.explicitRequired);
    final r = d.resolve(
      available: ['web_search', 'datetime'],
      known: ['web_search', 'webview_fetch', 'unavailable_tool'],
    );
    expect(r.availableRequired, ['web_search']);
    expect(r.unavailableRequired, ['webview_fetch']);
    expect(r.unknownRequired, ['unknown_tool']);
    expect(r.availableRecommended, ['datetime']);
    expect(r.unavailableRecommended, ['unavailable_tool']);
    expect(r.unknownRecommended, ['unknown_other']);
  });

  test(
    'only explicit Markdown tool references are suggested; no authority',
    () {
      final d = parse('', '''
请调用 `web_search` 查资料。
使用 `webview_fetch` 阅读网页。
`function_name` 只是普通文件示例。
禁止调用 `shell`。
> 调用 `other_tool`
<!--
工具 `hidden_tool`
-->
~~~json
调用 `write_file`
~~~
## 可用工具
- `datetime`：当前时间
- 普通文字。
## 示例文件
`example_file`
`internal_function(arg)` 仅为程序示例。
''');
      expect(d.required, isEmpty);
      expect(d.recommended, ['web_search', 'webview_fetch', 'datetime']);
      expect(d.origins.values.toSet(), {SkillDependencyOrigin.inferred});
    },
  );

  test('Agent Skills allowed-tools lists are advisory, not shell commands', () {
    final d = parse(
      'allowed-tools: web_search Bash(git status:*) mcp:catalog__query datetime',
      '用来查资料。',
    );
    expect(d.required, isEmpty);
    expect(d.recommended, ['web_search', 'mcp:catalog__query', 'datetime']);
    expect(d.origins.values.toSet(), {
      SkillDependencyOrigin.explicitRecommended,
    });
    expect(
      () => parse('required-tools: [web_search, "../shell"]', '说明'),
      throwsFormatException,
    );
    expect(
      () => parse('tool-dependencies: {unknown: true}', '说明'),
      throwsFormatException,
    );
  });

  test(
    'checked catalog retains built-in and audited user dependencies',
    () async {
      final root = await Directory.systemTemp.createTemp('xchat-skill-deps');
      addTearDown(() => root.delete(recursive: true));
      final store = SkillStore(root.path);
      await store.save('''
---
name: sample-deps
description: 审核样本
required-tools: [web_search]
recommended-tools: [datetime]
---
工具使用说明：查询可核对的公开来源。''');
      final c = await store.checkedCatalog(['sample-deps', 'deep-research']);
      expect(c.errors, isEmpty);
      final user = c.entries['sample-deps']!;
      expect(user.source, SkillSource.user);
      expect(user.toolDependencies.required, ['web_search']);
      expect(user.toolDependencies.recommended, ['datetime']);
      final builtin = c.entries['deep-research']!;
      expect(builtin.source, SkillSource.builtIn);
      expect(builtin.toolDependencies.required, [
        'web_search',
        'webview_fetch',
      ]);
      expect(builtin.toolDependencies.recommended, ['datetime', 'http_fetch']);
    },
  );
}
