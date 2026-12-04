import 'project.dart';
import 'session.dart';

/// 侧栏搜索框的三种语义（会话 Tab）：
///
/// * `文本`  → 搜**项目**（名称 / 说明）
/// * `$文本` → 搜**全局会话**（标题）
/// * `#文本` → 搜**标签**（项目 + 会话）
///
/// 会话按标签匹配时用的是**生效标签**（自身 + 所属项目，见
/// [effectiveSessionTags]）：归属项目的会话继承项目标签，自身标签不受影响。
///
/// 解析与匹配都是纯函数，方便单测；UI 只负责把结果分组渲染。
enum SidebarSearchMode { project, globalSession, tag }

class SidebarSearch {
  const SidebarSearch({required this.mode, required this.text});

  final SidebarSearchMode mode;

  /// 去掉前缀后的关键字（已 trim）。
  final String text;

  /// 空查询 = 不过滤。
  bool get isEmpty => text.isEmpty;
}

/// 解析搜索框输入。前缀后允许空格（`# 标签` 等价 `#标签`）。
SidebarSearch parseSidebarSearch(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    return const SidebarSearch(mode: SidebarSearchMode.project, text: '');
  }
  if (text.startsWith('#')) {
    return SidebarSearch(
      mode: SidebarSearchMode.tag,
      text: text.substring(1).trim(),
    );
  }
  if (text.startsWith(r'$')) {
    return SidebarSearch(
      mode: SidebarSearchMode.globalSession,
      text: text.substring(1).trim(),
    );
  }
  return SidebarSearch(mode: SidebarSearchMode.project, text: text);
}

bool _contains(String haystack, String needle) =>
    haystack.toLowerCase().contains(needle.toLowerCase());

/// 项目是否命中当前搜索（项目模式按名称/说明；标签模式按标签）。
bool projectMatchesSearch(Project project, SidebarSearch search) {
  switch (search.mode) {
    case SidebarSearchMode.project:
      return _contains(project.name, search.text) ||
          _contains(project.description, search.text);
    case SidebarSearchMode.globalSession:
      return false;
    case SidebarSearchMode.tag:
      return matchesTagQuery(project.tags, search.text);
  }
}

/// 「项目 id → 项目标签」查表，给 [effectiveSessionTags] 用。
///
/// 只收录**有标签**的项目，省掉调用点的空列表分配；侧栏一次构建、逐会话查。
Map<String, List<String>> projectTagIndex(Iterable<Project> projects) => {
      for (final p in projects)
        if (p.tags.any((t) => t.trim().isNotEmpty)) p.id: p.tags,
    };

/// 会话的**生效标签** = 自身标签 +（归属项目时）所属项目的标签。
///
/// 继承只发生在筛选这一层：既不改写 `session.tags`，也不回写会话 XML ——
/// 「编辑标签」看到的仍是会话自己的标签（项目标签**不会**被并入自身标签）。
/// 顺序：自身在前、继承在后；空标签丢弃，大小写不敏感去重。
List<String> effectiveSessionTags(
  Session session, {
  Map<String, List<String>> projectTags = const <String, List<String>>{},
}) {
  final inherited = session.projectId.isEmpty
      ? const <String>[]
      : projectTags[session.projectId];
  if (inherited == null || inherited.isEmpty) return session.tags;
  final out = <String>[];
  final seen = <String>{};
  for (final raw in <String>[...session.tags, ...inherited]) {
    final tag = raw.trim();
    if (tag.isEmpty || !seen.add(tag.toLowerCase())) continue;
    out.add(tag);
  }
  return out;
}

/// 会话是否命中当前搜索（全局会话模式要求无项目且标题命中；
/// 标签模式按**生效标签** —— 归属项目的会话继承项目标签）。
bool sessionMatchesSearch(
  Session session,
  SidebarSearch search, {
  Map<String, List<String>> projectTags = const <String, List<String>>{},
}) {
  switch (search.mode) {
    case SidebarSearchMode.project:
      return false;
    case SidebarSearchMode.globalSession:
      return session.projectId.isEmpty &&
          _contains(session.title, search.text);
    case SidebarSearchMode.tag:
      return matchesTagQuery(
        effectiveSessionTags(session, projectTags: projectTags),
        search.text,
      );
  }
}

/// 已选中的标签 chips 是否命中（大小写敏感，与既有筛选行为一致）。
bool matchesTagFilter(List<String> tags, Set<String> selected) =>
    selected.isEmpty || tags.any(selected.contains);

/// `#关键字` 是否命中标签（大小写不敏感，子串匹配）。
bool matchesTagQuery(List<String> tags, String query) {
  if (query.isEmpty) return true;
  final needle = query.toLowerCase();
  return tags.any((tag) => tag.toLowerCase().contains(needle));
}
