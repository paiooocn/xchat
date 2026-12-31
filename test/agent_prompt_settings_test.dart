import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/prompts/prompt_store.dart';
import 'package:xchat/ui/pages/agent_prompts_page.dart';

class _Module extends Fake implements PromptModule {
  _Module(
    this.id, {
    this.mode = 'builtin',
    this.custom = '',
    this.editable = true,
  });
  @override
  final String id, mode, custom;
  @override
  final bool editable;
  @override
  String get layer => editable ? 'L1' : 'L0';
  @override
  String get version => '1';
  @override
  String get text => '内置模板';
  @override
  String get suggestion => '逐项说明证据。';
  @override
  String get baseText => '上个内置模板';
  @override
  List<String> get variables => const ['goal'];
  @override
  String get effective => mode == 'replace' ? custom : '内置模板$custom';
}

class _Snapshot extends Fake implements PromptSnapshot {
  _Snapshot(this.revision, this.modules);
  @override
  final String revision;
  @override
  final Map<String, PromptModule> modules;
  @override
  String get packageVersion => '1.0.0';
  @override
  Map<String, String> get warnings => {};
  @override
  List<MapEntry<String, String>> preview(
    String role, {
    bool pending = false,
    bool remote = false,
    bool repairing = false,
  }) => [
    MapEntry(
      '模拟 L1',
      '${modules['global']!.effective} · $role · pending=$pending',
    ),
  ];
}

class _Store extends Fake implements PromptStore {
  final s0 = _Snapshot('r0', {
    'global': _Module('global'),
    'policy': _Module('policy', editable: false),
  });
  late PromptSnapshot s = s0;
  String? restored, imported;
  @override
  Future<PromptSnapshot> current() async => s;
  @override
  Future<List<String>> history() async => [
    'r0',
    if (s.revision != 'r0') s.revision,
  ];
  @override
  Future<PromptSnapshot> revision(String revision) async => s0;
  @override
  Future<void> rollback(String revision) async {
    restored = revision;
    s = s0;
  }

  @override
  Future<void> save(String id, String mode, String text) async {
    if (text == 'bad') throw const FormatException('不支持的变量');
    s = _Snapshot('r1', {
      ...s.modules,
      id: _Module(id, mode: mode, custom: text),
    });
  }

  @override
  Future<String> exportConfig() async => '{"modules":{}}';
  @override
  Future<void> importConfig(String json) async {
    if (json == '?') throw const FormatException('无效 JSON');
    imported = json;
  }
}

void main() {
  testWidgets('edit template, render simulated request and compare rollback', (
    t,
  ) async {
    final store = _Store();
    await t.pumpWidget(MaterialApp(home: AgentPromptsPage(store: store)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('module:policy')));
    await t.pumpAndSettle();
    expect(find.text('保存'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('module:global')));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('追加自定义').last);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), 'bad');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.textContaining('不支持的变量'), findsOneWidget);
    await t.enterText(find.byType(TextFormField), '清楚标注未验证项。');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(store.s.modules['global']!.custom, '清楚标注未验证项。');
    await t.tap(find.text('模拟预览'));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('工作执行').last);
    await t.pumpAndSettle();
    await t.tap(find.text('有后续阶段'));
    await t.pumpAndSettle();
    expect(
      find.textContaining('清楚标注未验证项。 · work · pending=true'),
      findsOneWidget,
    );
    await t.tap(find.text('版本历史'));
    await t.pumpAndSettle();
    await t.tap(find.text('r0'));
    await t.pumpAndSettle();
    expect(find.text('版本差异'), findsOneWidget);
    await t.tap(find.text('回退到此版本'));
    await t.pumpAndSettle();
    expect(store.restored, 'r0');
  });
  testWidgets(
    'suggestion is only a draft until saved; reset restores built-in',
    (t) async {
      final store = _Store();
      await t.pumpWidget(MaterialApp(home: AgentPromptsPage(store: store)));
      await t.pumpAndSettle();
      final module = find.byKey(const ValueKey('module:global'));
      await t.tap(module);
      await t.pumpAndSettle();
      await t.tap(find.text('试用建议追加（保存后生效）'));
      await t.pumpAndSettle();
      expect(
        t.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
        '逐项说明证据。',
      );
      expect(store.s.modules['global']!.mode, 'builtin');
      await t.ensureVisible(find.text('保存'));
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(store.s.modules['global']!.mode, 'append');
      await t.tap(module);
      await t.pumpAndSettle();
      expect(find.text('内置版本更新：查看上游差异'), findsOneWidget);
      await t.ensureVisible(find.text('恢复默认'));
      await t.tap(find.text('恢复默认'));
      await t.pumpAndSettle();
      expect(store.s.modules['global']!.mode, 'builtin');
    },
  );
  testWidgets(
    'import validates and retains errors; export only shows template payload',
    (t) async {
      final store = _Store();
      await t.pumpWidget(MaterialApp(home: AgentPromptsPage(store: store)));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('导入或导出配置'));
      await t.pumpAndSettle();
      await t.tap(find.text('导入配置 JSON'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '?');
      await t.pump();
      await t.tap(find.text('校验并应用配置'));
      await t.pumpAndSettle();
      expect(find.textContaining('无效 JSON'), findsOneWidget);
      await t.enterText(find.byType(TextField), '{}');
      await t.pump();
      await t.tap(find.text('校验并应用配置'));
      await t.pumpAndSettle();
      expect(store.imported, '{}');
      await t.tap(find.byTooltip('导入或导出配置'));
      await t.pumpAndSettle();
      await t.tap(find.text('导出配置 JSON'));
      await t.pumpAndSettle();
      expect(find.text('{"modules":{}}'), findsOneWidget);
    },
  );
}
