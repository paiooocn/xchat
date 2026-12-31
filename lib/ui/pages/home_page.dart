import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_panel.dart';
import '../../core/node_runtime.dart';
import '../../agent/tools/builtin_tools.dart';
import '../../core/app_activity.dart';
import '../../core/app_brand.dart';
import '../../core/app_paths.dart';
import '../../core/app_version.dart';
import '../../models/archive_group.dart';
import '../../models/expertise.dart';
import '../../models/external_doc.dart';
import '../../models/project.dart';
import '../../models/sidebar_filter.dart';
import '../../models/note.dart';
import '../../models/session.dart';
import '../../models/session_template.dart';
import '../../models/agent_mode.dart';
import '../../models/message_attachment.dart';
import '../../models/provider_config.dart';
import '../../models/session_message.dart';
import '../../models/session_params.dart';
import '../../models/task_item.dart';
import '../../session/session_controller.dart';
import '../../session/session_ops.dart';
import '../../state/app_state.dart';
import '../../state/approval_center.dart';
import '../../util/editor_launcher.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/file_drop_zone.dart';
import '../widgets/brand_mark.dart';
import '../widgets/input_area.dart';
import '../widgets/skill_suggestions.dart';
import '../widgets/shell_escalation_dialog.dart';
import '../widgets/message_bubble.dart';
import '../widgets/model_picker.dart';
import '../widgets/reasoning_toggles.dart';
import '../widgets/project_dialog.dart';
import '../widgets/session_files_view.dart';
import '../widgets/session_extensions_pill.dart';
import '../widgets/session_info_dialog.dart';
import '../widgets/task_session_view.dart';
import '../widgets/system_prompt_config.dart';
import '../widgets/tag_filter_chip.dart';
import '../widgets/thinking_block.dart';
import '../widgets/tool_call_block.dart';
import '../widgets/note_list.dart';
import 'notes_panel.dart';
import 'node_runtime_page.dart';
import 'pip_packages_page.dart';
import '../widgets/usage_badge.dart';
import '../theme/app_fonts.dart';
import '../theme/app_theme.dart';
import 'archive_page.dart';
import 'compress_prompts_page.dart';
import 'expertise_page.dart';
import 'extensions_page.dart';
import 'orphans_page.dart';
import 'providers_page.dart';
import 'session_wizard_page.dart';
import 'search_page.dart';
import 'sync_page.dart';
import 'settings_page.dart';
import 'templates_page.dart';
import 'tools_page.dart';
import 'xml_editor_page.dart';
import 'skills_page.dart';

/// Does not instantiate a background agent just to decorate ordinary chat.
class _AgentReportBadge extends StatelessWidget {
  const _AgentReportBadge(this.icon);
  final Widget icon;
  @override
  Widget build(BuildContext context) {
    final agent = context.read<AppState>().initializedAgent;
    if (agent == null) return icon;
    return ListenableBuilder(listenable:agent, builder:(_,_) {
      final count = agent.store?.unreadTaskReports ?? 0;
      return count == 0 ? icon : Badge.count(count:count, child:
        Semantics(label:'$count 条未读智能体汇报', child:icon));
    });
  }
}

/// 侧栏顶行按钮的统一尺寸：28×28、图标 17、零内边距。
///
/// Material 3 的 `IconButton` 一旦拿到 `style`（`IconButton.filled` 也算）就会
/// **忽略 `constraints`**，尺寸只能靠 style 的 minimum/maximumSize 钉住 —— 否则
/// 回落成 48（compact 后 40）的命中区，280px 的侧栏顶行会溢出。
final ButtonStyle _brandRowIconStyle = IconButton.styleFrom(
  minimumSize: const Size(28, 28),
  maximumSize: const Size(28, 28),
  padding: EdgeInsets.zero,
  iconSize: 17,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

/// 会话在「最近会话」/ 会话页顶栏里的展示标题：
/// 归属项目的会话显示 `{会话标题} - {项目}`；全局会话（无项目 / 项目条目缺失）
/// 只显示 `{会话标题}`。
String sessionDisplayTitle(
  Session session,
  AppState state, {
  String unnamed = '(未命名会话)',
  bool breadcrumb = false,
}) {
  final base = session.title.isNotEmpty ? session.title : unnamed;
  final projectId = session.projectId;
  if (projectId.isEmpty) return base;
  final name = state.projectById(projectId)?.name.trim() ?? '';
  if (name.isEmpty) return base;
  return breadcrumb ? '$name / $base' : '$base - $name';
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

/// 工作区 Tab：会话 / 笔记。
///
/// 笔记**不是独立路由** —— 它是左栏的一个 Tab，主区随 Tab 切换。
enum _WorkspaceTab { session, note, agent }

/// 首页快捷配置：AI专长集合 + 厂家（provider）+ 模型 + 思考强度。
class _QuickStartConfig {
  const _QuickStartConfig({
    required this.expertiseIds,
    required this.skills,
    required this.providerId,
    required this.model,
    required this.thinking,
    required this.reasoningEffort,
  });

  final Set<String> expertiseIds;
  final List<String> skills;
  final String providerId;
  final String model;

  /// 思考开关（默认 on）。
  final ThinkingSwitch thinking;

  /// '' = 不显式传入（用服务默认）。
  final String reasoningEffort;
}

class _HomePageState extends State<HomePage> {
  String? _selectedId;

  /// 当前工作区 Tab（会话 / 笔记）。
  bool _collapsed = false;
  bool _notesVisited = false;
  final _searchFocus = FocusNode();
  bool _searchOpen = false;

  void _showSearch(bool open) {
    setState(() {
      _searchOpen = open;
      if (open) {
        _collapsed = false;
      } else {
        _searchController.clear();
        _searchFocus.unfocus();
      }
    });
    if (open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchOpen) _searchFocus.requestFocus();
      });
    }
  }
  bool _agentMode = false;
  bool _modeChosen = false;
  static const _workModeKey = 'xchat_last_agent_work_mode';
  void _workTab(bool flip) {
    _modeChosen = true;
    if (flip) {
      _agentMode = !_agentMode;
      unawaited(_saveWorkMode(_agentMode));
    }
    _tab = _agentMode ? _WorkspaceTab.agent : _WorkspaceTab.session;
  }

  _WorkspaceTab _tab = _WorkspaceTab.session;

  /// 窄屏是否停在「首页」（桌面版欢迎页）。仅窄屏生效：宽屏的欢迎页由
  /// `selected == null` 决定，不受这个开关影响。移动端默认落在首页，
  /// 「回到首页」按钮与底部「首页」Tab 都切到它。
  bool _showHome = true;

  /// 当前打开的笔记（笔记 Tab）。
  String? _selectedNoteId;

  /// 当前打开的外部 md 文件（笔记 Tab；与 [_selectedNoteId] 互斥）。
  String? _selectedExternalPath;

  /// 任务式会话中当前打开的任务项（空 = 显示任务列表）。
  String? _activeTaskId;

  /// Selected session tag filters (empty = show all).
  final Set<String> _tagFilter = <String>{};

  /// 侧栏会话列表的搜索框：`文本`=项目 / `$文本`=全局会话 / `#文本`=标签。
  final TextEditingController _searchController = TextEditingController();

  /// Whether the global sessions section is expanded (persisted).
  bool _globalSessionsExpanded = true;

  /// Whether a manual session-list refresh is in flight (spinner in header).
  bool _refreshingSessions = false;

  /// Whether the global approval window is on screen. While closed, pending
  /// requests stay queued and surface via the app-bar badge instead.
  bool _approvalDialogOpen = false;

  /// Set when the user dismisses the window via 稍后处理: the still-pending
  /// requests must NOT trigger an immediate auto-reopen (that made the button
  /// look broken). Cleared by the next *new* request or when the queue drains.
  bool _approvalSnoozed = false;

  /// Ids of requests already seen, to tell a brand-new request from a change
  /// on an existing one.
  final Set<String> _knownApprovalIds = <String>{};

  /// Captured in initState: the center outlives this State, and `context`
  /// must not be touched in dispose.
  late final ApprovalCenter _approvalCenter;

  static const _globalExpandedKey = 'xchat_global_sessions_expanded';

  @override
  void initState() {
    super.initState();
    _loadGlobalExpanded();
    _approvalCenter = context.read<AppState>().approvalCenter;
    // 恢复上次打开的外部目录（扫描可能慢，放到首帧之后）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AppState>().loadExternalState();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Approvals can arrive from any session at any time (including one whose
      // panel is not visible), so the queue is observed from the page root.
      _approvalCenter.addListener(_onApprovalsChanged);
      _maybeOpenApprovalDialog();
    });
  }

  @override
  void dispose() {
    _approvalCenter.removeListener(_onApprovalsChanged);
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onApprovalsChanged() {
    if (!mounted) return;
    final pending = _approvalCenter.pending;
    // A brand-new request always reopens the window, even after 稍后处理.
    final hasNew = pending.any((r) => !_knownApprovalIds.contains(r.id));
    _knownApprovalIds
      ..clear()
      ..addAll(pending.map((r) => r.id));
    if (pending.isEmpty || hasNew) _approvalSnoozed = false;
    setState(() {}); // refresh the app-bar badge
    _maybeOpenApprovalDialog();
  }

  /// Auto-open driven by the approval queue: suppressed while the user has
  /// dismissed the window via 稍后处理 (until the next new request arrives).
  /// New requests arriving while it is open are appended to its list by the
  /// dialog itself.
  void _maybeOpenApprovalDialog() {
    if (_approvalDialogOpen || _approvalSnoozed) return;
    _showApprovalDialog();
  }

  /// Manual open from the app-bar badge: explicit user intent, so it always
  /// opens — the 稍后处理 snooze only gates *automatic* reopening.
  void _openApprovalDialog() {
    _approvalSnoozed = false;
    _showApprovalDialog();
  }

  void _showApprovalDialog() {
    if (_approvalDialogOpen) return;
    if (_approvalCenter.pending.isEmpty) return;
    _approvalDialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ApprovalDialog(
        onDismissed: () => _approvalSnoozed = true,
      ),
    ).whenComplete(() {
      _approvalDialogOpen = false;
      // A request may have arrived while the dialog was closing.
      if (mounted) _maybeOpenApprovalDialog();
    });
  }

  /// 侧栏工具条里的审批入口；角标显示待处理数量。
  Widget _approvalBadge() {
    final count = context.watch<AppState>().approvalCenter.pending.length;
    return IconButton(
      tooltip: count > 0 ? '工具审批（$count 项待处理）' : '工具审批',
      style: _brandRowIconStyle,
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text('$count'),
        child: const Icon(Icons.fact_check_outlined),
      ),
      onPressed: _openApprovalDialog,
    );
  }

  Future<void> _loadGlobalExpanded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getBool(_globalExpandedKey);
      final agent = prefs.getBool(_workModeKey);
      if (mounted && (value != null || agent != null)) {
        setState(() {
          if(value != null) _globalSessionsExpanded = value;
          if(!_modeChosen && agent != null) {
            _agentMode = agent;
            if (_tab != _WorkspaceTab.note) _tab = agent ? _WorkspaceTab.agent : _WorkspaceTab.session;
          }
        });
      }
    } catch (_) {
      // Ignore — use default (expanded).
    }
  }

  Future<void> _saveWorkMode(bool value) async {
    try { await (await SharedPreferences.getInstance()).setBool(_workModeKey, value); }
    catch (_) { /* The in-memory choice still applies. */ }
  }

  Future<void> _saveGlobalExpanded(bool expanded) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_globalExpandedKey, expanded);
    } catch (_) {
      // Ignore — state is still kept in memory.
    }
  }

  void _toggleTag(String tag) {
    setState(() {
      if (!_tagFilter.remove(tag)) _tagFilter.add(tag);
    });
  }

  final _archiving = <String>{};

  Future<void> _archiveSession(Session session) async {
    final state = context.read<AppState>();
    final id = session.id;
    if (state.runningSessionIds.contains(id) || !_archiving.add(id)) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await state.setSessionArchived(id, true);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已归档「${session.title.isEmpty ? '未命名会话' : session.title}」',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          duration: const Duration(seconds: 6),
          persist: false,
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              try {
                if (state.archivedSessions.any((item) => item.id == id)) {
                  await state.setSessionArchived(id, false);
                }
              } catch (error) {
                if (mounted) messenger.showSnackBar(SnackBar(content: Text('撤销归档失败：$error')));
              }
            },
          ),
        ),
      );
    } catch (error) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text('归档失败：$error')));
    } finally {
      _archiving.remove(id);
    }
  }

  /// Re-reads the session index from disk (picks up sessions created,
  /// deleted or archived by another app instance) and rebuilds the lists.
  Future<void> _refreshSessions() async {
    if (_refreshingSessions) return;
    setState(() => _refreshingSessions = true);
    try {
      final state = context.read<AppState>();
      await state.refreshSessions();
      await state.refreshArchived();
    } finally {
      if (mounted) setState(() => _refreshingSessions = false);
    }
  }

  /// Re-reads the note index from disk (picks up notes created, deleted or
  /// archived by another app instance) and rebuilds the note lists.
  Future<void> _refreshNotes() async {
    if (_refreshingSessions) return;
    setState(() => _refreshingSessions = true);
    try {
      final state = context.read<AppState>();
      await state.refreshNotes();
      await state.refreshExternalRoot();
    } finally {
      if (mounted) setState(() => _refreshingSessions = false);
    }
  }

  /// Creates a note and opens it in the main area.
  Future<void> _newNote(BuildContext context) async {
    final state = context.read<AppState>();
    final note = await state.createNote();
    if (!mounted) return;
    _openNote(note.id);
  }

  /// 打开一篇笔记：宽屏进主区；窄屏压栈进编辑页（列表 → 编辑 → AI 抽屉）。
  void _openNote(String id) {
    setState(() {
      _tab = _WorkspaceTab.note;
      _selectedNoteId = id;
      _selectedExternalPath = null;
      _showHome = false;
    });
    if (MediaQuery.sizeOf(context).width < 820) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => _MobileNotePage(noteId: id)),
      );
    }
  }

  // ------------------------------------------------------------ 外部 md

  /// 打开一个外部 md 文件：宽屏进主区；窄屏压栈进编辑页。
  ///
  /// 若这个文件其实是本机笔记（`<root>/notes/`），改走内部笔记视图 ——
  /// 同一个文件不能有两个真相。
  Future<void> _openExternal(String path) async {
    final state = context.read<AppState>();
    final noteId = state.internalNoteIdForPath(path);
    if (noteId != null) {
      _openNote(noteId);
      return;
    }
    await state.openExternalFile(path);
    if (!mounted) return;
    final target = state.externalFile ?? path;
    setState(() {
      _tab = _WorkspaceTab.note;
      _selectedNoteId = null;
      _selectedExternalPath = target;
      _showHome = false;
    });
    if (MediaQuery.sizeOf(context).width < 820) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => _MobileNotePage(externalPath: target),
        ),
      );
    }
  }

  /// 「打开 md 文件…」：系统文件选择器。
  Future<void> _pickExternalFile() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['md', 'markdown'],
        dialogTitle: '打开 Markdown 文件',
      );
      if (files.isEmpty) return;
      final path = files.first.path;
      if (path == null || path.trim().isEmpty) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('拿不到文件路径，请用「手动输入路径」')),
        );
        return;
      }
      await _openExternal(path.trim());
    } catch (error) {
      messenger?.showSnackBar(SnackBar(content: Text('打开文件失败：$error')));
    }
  }

  /// 「打开文件夹…」：选择目录后把它目录内的 md 列进侧栏。
  Future<void> _pickExternalDirectory() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final picked = await FilePicker.getDirectoryPath(
        dialogTitle: '选择包含 Markdown 的文件夹',
      );
      if (picked == null || picked.trim().isEmpty) return;
      await _openExternalRoot(picked.trim());
    } catch (error) {
      messenger?.showSnackBar(
        SnackBar(content: Text('选择文件夹失败：$error（可用「手动输入路径」）')),
      );
    }
  }

  Future<void> _openExternalRoot(String dir) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final state = context.read<AppState>();
    await state.openExternalRoot(dir);
    if (!mounted) return;
    setState(() {
      _tab = _WorkspaceTab.note;
      _showHome = false;
    });
    final error = state.externalScan?.error;
    if (error != null) {
      messenger?.showSnackBar(SnackBar(content: Text('打开目录失败：$error')));
    }
  }

  Future<void> _closeExternalRoot() async {
    await context.read<AppState>().closeExternalRoot();
  }

  Future<void> _closeExternalFile() async {
    final state = context.read<AppState>();
    await state.closeExternalFile();
    if (!mounted) return;
    if (_selectedExternalPath != null) {
      setState(() => _selectedExternalPath = null);
    }
  }

  /// 窄屏底部 Tab（首页｜会话｜笔记）—— 唯一的工作区切换入口。
  ///
  /// 「首页」与桌面欢迎页同一套内容（快捷配置 + 输入栏 + 专长）；切到
  /// 会话 / 笔记会离开首页（[_showHome] = false），顶行「回到首页」再切回。
  Widget _mobileTabBar(ThemeData theme) {
    final index = _showHome
        ? 0
        : _tab != _WorkspaceTab.note
            ? 1
            : 2;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: NavigationBar(
        height: 58,
        backgroundColor: Colors.transparent,
        indicatorColor: theme.colorScheme.primary.withValues(alpha: 0.12),
        selectedIndex: index,
        onDestinationSelected: (value) => setState(() {
          if (value == 1) _workTab(index == 1);
          _showHome = value == 0;
          if (value == 2) {
            _tab = _WorkspaceTab.note;
          }
        }),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: '首页',
          ),
          if (_agentMode)
            const NavigationDestination(icon: _AgentReportBadge(Icon(Icons.smart_toy_outlined)), label: '智能体', tooltip: '再次点击切换到会话')
          else
          const NavigationDestination(
            tooltip: '再次点击切换到智能体',
            icon: _AgentReportBadge(Icon(Icons.chat_bubble_outline)),
            selectedIcon: _AgentReportBadge(Icon(Icons.chat_bubble)),
            label: '会话',
          ),
          const NavigationDestination(
            icon: Icon(Icons.description_outlined),
            selectedIcon: Icon(Icons.description),
            label: '笔记',
          ),
        ],
      ),
    );
  }

  /// 打开创建向导；返回创建的会话（取消 = null）。窄屏首页可据此直接进聊天。
  Future<Session?> _newSession(BuildContext context, {String? projectId, SessionTemplate? template}) async {
    final state = context.read<AppState>();
    final created = await Navigator.of(context).push<Session>(
      MaterialPageRoute(
        builder: (_) => SessionWizardPage(initialProjectId: projectId, initialTemplate: template),
      ),
    );
    if (created != null && mounted) {
      setState(() => _selectedId = created.id);
      await state.refreshSessions();
    }
    return created;
  }

  Future<void> _newProject(BuildContext context) async {
    final state = context.read<AppState>();
    final result = await _showProjectDialog(context);
    if (result == null) return;
    await state.createProject(
      name: result.name,
      description: result.description,
      sandbox: result.sandbox,
      systemPrompt: result.systemPrompt,
      memoryEnabled: result.memoryEnabled,
      showCodeFiles: result.showCodeFiles,
    );
  }

  Future<void> _editProject(BuildContext context, Project project) async {
    final state = context.read<AppState>();
    final result = await _showProjectDialog(context, existing: project);
    if (result == null) return;
    project
      ..name = result.name
      ..description = result.description
      ..sandbox = result.sandbox
      ..systemPrompt = result.systemPrompt
      ..memoryEnabled = result.memoryEnabled
      ..showCodeFiles = result.showCodeFiles;
    await state.saveProject(project);
    // 打开记忆开关时补齐骨架；已存在的文件不会被覆盖。
    if (result.memoryEnabled) {
      await state.ensureProjectMemory(project);
    }
  }

  /// 编辑项目标签（逗号分隔），与会话的「编辑标签」同一套写法。
  Future<void> _editProjectTags(BuildContext context, Project project) async {
    final text = await _promptText(
      context,
      '编辑项目标签（逗号分隔）',
      project.tags.join(','),
    );
    if (text == null || !context.mounted) return;
    final tags = text
        .split(RegExp(r'[,，]'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    await context.read<AppState>().setProjectTags(project.id, tags);
  }

  /// 单行文本输入框（新建/重命名/标签编辑共用）。
  Future<String?> _promptText(
    BuildContext context,
    String title,
    String initial,
  ) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    // 不在这里 dispose：dialog 关闭动画期间 TextField 仍挂着 controller，
    // 提前释放会抛「used after being disposed」（与 `_SessionMenu._prompt` 一致）。
  }

  /// Selects a session and reloads its content from disk so the latest
  /// conversation is always shown when (re)opening it.
  Future<void> _openSession(BuildContext context, String id) async {
    final state = context.read<AppState>();
    // Load the authoritative copy (full conversation) before showing it, so the
    // panel always has messages instead of the index's metadata-only entry.
    await state.reloadSession(id);
    if (mounted) {
      setState(() {
        _selectedId = id;
        _activeTaskId = null;
        _showHome = false;
      });
    }
  }

  /// Opens the project create/edit dialog.
  ///
  /// The dialog owns its text controllers (they are disposed with the
  /// dialog widget, i.e. after the closing animation) — disposing them
  /// right after `showDialog` returns would break the still-mounted dialog.
  Future<ProjectDialogResult?> _showProjectDialog(
    BuildContext context, {
    Project? existing,
  }) {
    return showDialog<ProjectDialogResult>(
      context: context,
      builder: (context) => ProjectDialog(existing: existing),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final sessions = state.sessions;
    final projects = state.projects;
    final selected = _firstWhereOrNull(sessions, (s) => s.id == _selectedId);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 820;
        final scheme = Theme.of(context).colorScheme;

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyJ, control: true, shift: true): () {
              setState(() {
                _workTab(_tab != _WorkspaceTab.note && (wide || !_showHome));
                _showHome = false;
              });
            },
            if (wide && _tab == _WorkspaceTab.session)
              for (final shortcut in const [
                SingleActivator(LogicalKeyboardKey.keyK, control: true),
                SingleActivator(LogicalKeyboardKey.keyK, meta: true),
              ])
                shortcut: () => _showSearch(true),
            if (_searchOpen && _tab == _WorkspaceTab.session)
              const SingleActivator(LogicalKeyboardKey.escape): () => _showSearch(false),
          },
          child: Focus(
            autofocus: wide,
            canRequestFocus: wide,
            child: Scaffold(
              // 窄屏：底部 Tab 是唯一的工作区切换入口（D9）。
              bottomNavigationBar: wide ? null : _mobileTabBar(Theme.of(context)),
              body: wide
                  ? Row(
                      children: [
                        SizedBox(
                          child: _collapsed
                              ? Align(
                                  alignment: Alignment.topCenter,
                                  child: IconButton(
                                    tooltip: '展开侧边栏',
                                    icon: const Icon(Icons.keyboard_double_arrow_right),
                                    onPressed: () => setState(() => _collapsed = false),
                                  ),
                                )
                              : null,
                        ),
                        ExcludeFocus(
                          excluding: _collapsed,
                          child: Offstage(
                            offstage: _collapsed,
                            child: SizedBox(
                              width: AppTheme.sidebarWidth,
                              child: _Sidebar(
                                onTemplate: (template) => _newSession(context, template: template),
                                toolbarActions: [
                                  _approvalBadge(),
                                  if (_tab == _WorkspaceTab.note) _templatesButton(context),
                                ],
                                onCollapse: () => setState(() => _collapsed = true),
                                moreMenu: _moreMenu(context),
                                agentMode: _agentMode,
                                tab: _tab,
                                onTabChanged: (tab) => setState(() {
                                  if (tab == _WorkspaceTab.note) {
                                    _tab = tab;
                                  } else {
                                    _workTab(_tab != _WorkspaceTab.note);
                                  }
                                  if (tab == _WorkspaceTab.note) _notesVisited = true;
                                }),
                                notes: state.notes,
                                archivedNotes: state.archivedNotes,
                                selectedNoteId: _selectedNoteId,
                                onSelectNote: (id) => _openNote(id),
                                onNewNote: () => _newNote(context),
                                externalRoot: state.externalRoot,
                                externalFiles: state.externalFiles,
                                externalTruncated: state.externalScan?.truncated ?? false,
                                externalError: state.externalScan?.error,
                                externalFilePath: state.externalFile,
                                selectedExternalPath: _selectedExternalPath,
                                onOpenExternal: _openExternal,
                                onCloseExternalFile: _closeExternalFile,
                                onPickExternalFile: _pickExternalFile,
                                onPickExternalDirectory: _pickExternalDirectory,
                                onRefreshExternal: () =>
                                    context.read<AppState>().refreshExternalRoot(),
                                onCloseExternalRoot: _closeExternalRoot,
                                sessions: sessions,
                                projects: projects,
                                selectedId: _selectedId,
                                runningIds: state.runningSessionIds,
                                onArchiveSession: _archiveSession,
                                tagFilter: _tagFilter,
                                onTagToggle: _toggleTag,
                                searchFocus: _searchFocus,
                                searchOpen: _searchOpen,
                                onShowSearch: _showSearch,
                                searchController: _searchController,
                                onSearchChanged: () => setState(() {}),
                                globalSessionsExpanded: _globalSessionsExpanded,
                                onGlobalExpandedChanged: (expanded) {
                                  setState(() => _globalSessionsExpanded = expanded);
                                  _saveGlobalExpanded(expanded);
                                },
                                recentSessionCount: state.config.recentSessionCount,
                                onRefreshSessions: _refreshSessions,
                                onRefreshNotes: _refreshNotes,
                                refreshingSessions: _refreshingSessions,
                                onSelect: (id) => _openSession(context, id),
                                onNewSession: (projectId) =>
                                    _newSession(context, projectId: projectId),
                                onNewProject: () => _newProject(context),
                                onEditProject: (p) => _editProject(context, p),
                                onEditProjectTags: (p) => _editProjectTags(context, p),
                                onGoHome: _goHome,
                              ),
                            ),
                          ),
                        ),
                        VerticalDivider(width: 1, color: scheme.outlineVariant),
                        Expanded(
                          child: IndexedStack(
                            index: _tab.index,
                            sizing: StackFit.expand,
                            children: [
                              selected == null
                                  ? _WelcomeView(
                                      onRecent: (id) => _openSession(context, id),
                                      onNewSession: () => _newSession(context),
                                      onSend:
                                          (
                                            text,
                                            attachments, {
                                            required _QuickStartConfig config,
                                            required AgentMode mode,
                                            String? projectPath,
                                          }) => _startSession(
                                            text,
                                            attachments,
                                            config: config,
                                            mode: mode,
                                            projectPath: projectPath,
                                          ),
                                    )
                                  : _sessionArea(context, state, selected),
                              if (!_notesVisited &&
                                  _tab != _WorkspaceTab.note &&
                                  _selectedNoteId == null &&
                                  _selectedExternalPath == null)
                                const SizedBox.shrink()
                              else
                                NotesPanel(
                                  noteId: _selectedNoteId,
                                  externalPath: _selectedExternalPath,
                                ),
                              if (_tab == _WorkspaceTab.agent) const AgentPanel() else const SizedBox.shrink(),
                            ],
                          ),
                        ),
                      ],
                    )
                  : _showHome
                  ? _mobileHome()
                  : _tab == _WorkspaceTab.agent
                  ? const Column(children: [Flexible(child: AgentPanel(sidebar: true)), Expanded(flex: 2, child: AgentPanel())])
                  : _Sidebar(
                      toolbarActions: [_approvalBadge(), _templatesButton(context)],
                      moreMenu: _moreMenu(context),
                      compact: true,
                      tab: _tab,
                      onTabChanged: (tab) => setState(() {
                        _tab = tab;
                      }),
                      notes: state.notes,
                      archivedNotes: state.archivedNotes,
                      selectedNoteId: _selectedNoteId,
                      onSelectNote: (id) => _openNote(id),
                      onNewNote: () => _newNote(context),
                      externalRoot: state.externalRoot,
                      externalFiles: state.externalFiles,
                      externalTruncated: state.externalScan?.truncated ?? false,
                      externalError: state.externalScan?.error,
                      externalFilePath: state.externalFile,
                      selectedExternalPath: _selectedExternalPath,
                      onOpenExternal: _openExternal,
                      onCloseExternalFile: _closeExternalFile,
                      onPickExternalFile: _pickExternalFile,
                      onPickExternalDirectory: _pickExternalDirectory,
                      onRefreshExternal: () => context.read<AppState>().refreshExternalRoot(),
                      onCloseExternalRoot: _closeExternalRoot,
                      sessions: sessions,
                      projects: projects,
                      selectedId: _selectedId,
                      runningIds: state.runningSessionIds,
                      onArchiveSession: _archiveSession,
                      tagFilter: _tagFilter,
                      onTagToggle: _toggleTag,
                      searchFocus: _searchFocus,
                      searchOpen: _searchOpen,
                      onShowSearch: _showSearch,
                      searchController: _searchController,
                      onSearchChanged: () => setState(() {}),
                      globalSessionsExpanded: _globalSessionsExpanded,
                      onGlobalExpandedChanged: (expanded) {
                        setState(() => _globalSessionsExpanded = expanded);
                        _saveGlobalExpanded(expanded);
                      },
                      recentSessionCount: state.config.recentSessionCount,
                      onRefreshSessions: _refreshSessions,
                      onRefreshNotes: _refreshNotes,
                      refreshingSessions: _refreshingSessions,
                      // 底行工具条已挪到顶行，列表底部只留一点呼吸空间。
                      bottomInset: 8,
                      onSelect: (id) async {
                        await _openSession(context, id);
                        if (!context.mounted) return;
                        Navigator.of(
                          context,
                        ).push(MaterialPageRoute(builder: (_) => _MobileChatPage(sessionId: id)));
                      },
                      onNewSession: (projectId) => _newSession(context, projectId: projectId),
                      onNewProject: () => _newProject(context),
                      onEditProject: (p) => _editProject(context, p),
                      onEditProjectTags: (p) => _editProjectTags(context, p),
                      onGoHome: _goHome,
                    ),
            ),
          ),
        );
      },
    );
  }

  /// 右栏内容：普通会话直接进对话；任务式会话先进任务列表，再进某个任务的对话。
  Widget _sessionArea(BuildContext context, AppState state, Session session) {
    if (!session.isTaskSession) {
      return SessionChatPanel(
        key: ValueKey(session.id),
        sessionId: session.id,
        onCompressCompleted: (id) async => _openSession(context, id),
      );
    }
    final taskId = _activeTaskId;
    if (taskId == null) {
      final controller = state.controllerFor(session.id);
      return TaskListView(
        key: ValueKey('tasks-${session.id}'),
        session: session,
        controller: controller,
        onOpenTask: (id) => setState(() => _activeTaskId = id),
      );
    }
    return SessionChatPanel(
      key: ValueKey('${session.id}-$taskId'),
      sessionId: session.id,
      taskId: taskId,
      onBackToTasks: () => setState(() => _activeTaskId = null),
      onCompressCompleted: (id) async => _openSession(context, id),
    );
  }

  /// 侧栏顶行里的「模板」入口。
  Widget _templatesButton(BuildContext context) => IconButton(
        tooltip: '模板',
        style: _brandRowIconStyle,
        icon: const Icon(Icons.dashboard_customize_outlined),
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const TemplatesPage()),
        ),
      );

  /// 侧栏和窄屏首页共用的「更多」菜单（图标为三横线）。
  Widget _moreMenu(BuildContext context) => PopupMenuButton<String>(
        tooltip: '更多',
        padding: EdgeInsets.zero,
        onSelected: (value) {
          if (value == 'theme') {
            _toggleTheme();
            return;
          }
          _navigate(context, value);
        },
        // child 版按钮：尺寸就是 28×28（icon 版会套一个 48px 的 IconButton，
        // 280px 的侧栏顶行放不下）。
        child: const SizedBox(
          width: 28,
          height: 28,
          child: Icon(Icons.menu, size: 19),
        ),
        itemBuilder: (context) {
          final mode = context.read<AppState>().config.themeMode;
          final themeIcon = switch (mode) {
            'light' => Icons.light_mode_outlined,
            'dark' => Icons.dark_mode_outlined,
            _ => Icons.brightness_auto_outlined,
          };
          final themeLabel = switch (mode) {
            'light' => '主题：亮',
            'dark' => '主题：暗',
            _ => '主题：跟随系统',
          };
          return [
            PopupMenuItem(
              value: 'expertises',
              child: _MoreMenuItem(
                icon: Icons.auto_awesome,
                label: 'AI专长管理',
              ),
            ),
            PopupMenuItem(
              value: 'search',
              child: _MoreMenuItem(
                icon: Icons.travel_explore,
                label: '手动搜索',
              ),
            ),
            PopupMenuItem(
              value: 'tools',
              child: _MoreMenuItem(
                icon: Icons.handyman_outlined,
                label: '工具管理',
              ),
            ),
            PopupMenuItem(
              value: 'skills',
              child: _MoreMenuItem(icon: Icons.auto_awesome_outlined, label: '技能管理'),
            ),
            PopupMenuItem(
              value: 'extensions',
              child: _MoreMenuItem(
                icon: Icons.extension_outlined,
                label: '扩展应用',
              ),
            ),
            if (NodeRuntime.target != null)
              PopupMenuItem(
                value: 'node',
                child: _MoreMenuItem(icon: Icons.terminal, label: 'Node.js 工具'),
              ),
            PopupMenuItem(
              value: 'pip',
              child: _MoreMenuItem(
                icon: Icons.inventory_2_outlined,
                label: 'pip 库管理',
              ),
            ),
            PopupMenuItem(
              value: 'providers',
              child: _MoreMenuItem(
                icon: Icons.cloud_outlined,
                label: '模型服务',
              ),
            ),
            PopupMenuItem(
              value: 'sync',
              child: _MoreMenuItem(
                icon: Icons.wifi_tethering,
                label: '局域网同步',
              ),
            ),
            PopupMenuItem(
              value: 'archive',
              child: _MoreMenuItem(
                icon: Icons.archive_outlined,
                label: '归档管理',
              ),
            ),
            PopupMenuItem(
              value: 'orphans',
              child: _MoreMenuItem(
                icon: Icons.cleaning_services_outlined,
                label: '未索引文件',
              ),
            ),
            PopupMenuItem(
              value: 'theme',
              child: _MoreMenuItem(
                icon: themeIcon,
                label: '$themeLabel（点击切换）',
              ),
            ),
            PopupMenuItem(
              value: 'settings',
              child: _MoreMenuItem(
                icon: Icons.settings_outlined,
                label: '设置',
              ),
            ),
            PopupMenuDivider(),
            // 最后一项显示应用版本号（只读，不可点击）。
            PopupMenuItem(
              enabled: false,
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '版本 $kAppVersionFull',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
          ];
        },
      );

  /// 侧边栏入口 / 溢出菜单的统一路由。
  void _navigate(BuildContext context, String destination) {
    switch (destination) {
      case 'expertises':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ExpertisePage()),
        );
      case 'search':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SearchPage()),
        );
      case 'templates':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const TemplatesPage()),
        );
      case 'tools':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ToolsPage()),
        );
      case 'skills':
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SkillsPage()));
      case 'extensions':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ExtensionsPage()),
        );
      case 'node':
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NodeRuntimePage()));
      case 'pip':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const PipPackagesPage()),
        );
      case 'providers':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ProvidersPage()),
        );
      case 'archive':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ArchivePage()),
        );
      case 'orphans':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const OrphansPage()),
        );
      case 'sync':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SyncPage()),
        );
      case 'settings':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SettingsPage()),
        );
    }
  }

  /// 主题在「跟随系统 → 亮 → 暗」之间轮换。
  Future<void> _toggleTheme() async {
    final state = context.read<AppState>();
    final next = switch (state.config.themeMode) {
      'system' => 'light',
      'light' => 'dark',
      _ => 'system',
    };
    state.config.themeMode = next;
    await state.saveConfig();
    if (mounted) setState(() {});
  }

  /// 回到首页：宽屏 = 清空选中（主区回落到欢迎页）；窄屏 = 切到底部
  /// 「首页」Tab，与桌面同一套内容。
  void _goHome() {
    setState(() {
      _selectedId = null;
      _activeTaskId = null;
      _agentMode = false;
      _tab = _WorkspaceTab.session;
      _showHome = true;
    });
  }

  /// 窄屏压栈进移动端聊天页（调用前应已确认会话存在）。
  void _openChatOnMobile(String sessionId) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _MobileChatPage(sessionId: sessionId)),
    );
  }

  /// 窄屏首页：顶行（品牌 + 审批 / 模板 / 新建 / 更多）+ 桌面同款欢迎页内容。
  ///
  /// 发送后直接压栈进 `_MobileChatPage`；创建向导建好后同样直接进聊天。
  Widget _mobileHome() {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 2, 8),
            child: Row(
              children: [
                const BrandMark.solid(size: 26),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    kAppBrandName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                _approvalBadge(),
                const SizedBox(width: _Sidebar._brandRowGap),
                _templatesButton(context),
                const SizedBox(width: _Sidebar._brandRowGap),
                IconButton.filled(
                  tooltip: '新建会话',
                  style: _brandRowIconStyle.merge(
                    IconButton.styleFrom(
                      foregroundColor: theme.colorScheme.onPrimary,
                      backgroundColor: theme.colorScheme.primary,
                    ),
                  ),
                  icon: const Icon(Icons.add),
                  onPressed: () async {
                    final created = await _newSession(context);
                    if (created != null) _openChatOnMobile(created.id);
                  },
                ),
                const SizedBox(width: _Sidebar._brandRowGap),
                _moreMenu(context),
              ],
            ),
          ),
          Divider(height: 1, color: theme.colorScheme.outlineVariant),
          Expanded(
            child: _WelcomeView(
              onRecent: (id) async {
                await _openSession(context, id);
                if (mounted) _openChatOnMobile(id);
              },
              onNewSession: () async {
                final created = await _newSession(context);
                if (created != null) _openChatOnMobile(created.id);
              },
              onSend: (
                text,
                attachments, {
                required _QuickStartConfig config,
                required AgentMode mode,
                String? projectPath,
              }) async {
                // 先建会话并落盘，立即跳聊天页；首轮发送在后台继续（网络耗时
                // 不再拖住跳转，_home 的 busy 也仍覆盖整轮生成）。
                final session = await _startSession(
                  text,
                  attachments,
                  config: config,
                  mode: mode,
                  projectPath: projectPath,
                  sendFirstTurn: false,
                );
                _openChatOnMobile(session.id);
                if (!mounted) return;
                await _sendFirstTurn(
                  context.read<AppState>(),
                  session,
                  text,
                  attachments,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 欢迎页发起的第一轮：按快捷配置建会话并直接发送。
  ///
  /// [config] 是首页选择的 AI专长 / 厂家 / 模型 / 思考强度；[mode] 是执行模式；
  /// [projectPath] 非空时在指定文件夹下建项目，并在该项目内建会话。
  ///
  /// 会话先在内存中建好并立即切换到聊天面板，落盘在后台完成——
  /// 磁盘写入不应延迟界面切换。
  ///
  /// [sendFirstTurn] = false 时**只建会话并落盘就返回**，首轮发送交给调用方
  /// （窄屏首页：先跳聊天页，再后台发送），避免网络耗时拖住页面跳转。
  /// 返回新建的会话（窄屏首页据此压栈进聊天页）。
  Future<Session> _startSession(
    String text,
    List<MessageAttachment> attachments, {
    required _QuickStartConfig config,
    AgentMode mode = AgentMode.auto,
    String? projectPath,
    bool sendFirstTurn = true,
  }) async {
    final state = context.read<AppState>();
    final path = projectPath?.trim() ?? '';
    String? projectId;
    String? sandbox;
    if (path.isNotEmpty) {
      final project = await state.ensureProjectForPath(path);
      projectId = project.id;
      sandbox = project.sandbox;
    }
    // 系统提示词只由选中的 AI专长组合；未选专长时为空（不再依赖会话模板）。
    final params = state.config.defaultParams.copyWith()
      ..thinking = config.thinking
      ..reasoningEffort =
          config.reasoningEffort.isEmpty ? null : config.reasoningEffort;
    final session = state.createSessionDraft(
      mode: mode,
      providerId: config.providerId.isEmpty ? null : config.providerId,
      model: config.model.trim(),
      systemPrompt: composeExpertisePrompt(config.expertiseIds, state.expertises),
      params: params,
      // 首页用专长开启的会话搭配的工具（设置页可调，默认 kDefaultExpertiseTools）。
      // 只取内置工具：扩展应用工具只能在会话页（「扩展应用」/「更多操作 →
      // 扩展应用工具」）里选。
      skills: config.skills,
      tools: state.config.expertiseTools
          .where(BuiltinTools.descriptions.containsKey)
          .toList(),
      toolCallsLimit: state.config.defaultToolCallsLimit,
      thinkingReplyMode: ThinkingReplyMode.auto,
      projectId: projectId,
      sandbox: sandbox,
    );
    if (!mounted) {
      unawaited(state.persistSession(session));
      return session;
    }
    // 立即切到新会话，落盘与首轮发送在后台继续。
    setState(() => _selectedId = session.id);
    await state.persistSession(session);
    if (sendFirstTurn) {
      await _sendFirstTurn(state, session, text, attachments);
    }
    return session;
  }

  /// 欢迎页建好会话后的首轮发送（空输入则跳过）。
  ///
  /// 审批处理先接到全局队列：此时聊天面板可能还没挂载，挂载后会覆盖成等价
  /// 的处理器，两条路径不会并存。
  Future<void> _sendFirstTurn(
    AppState state,
    Session session,
    String text,
    List<MessageAttachment> attachments,
  ) async {
    if (text.trim().isEmpty && attachments.isEmpty) return;
    final controller = state.controllerFor(session.id);
    final center = state.approvalCenter;
    controller.approvalHandler = (tool, arguments, note) => center.request(
          sessionId: session.id,
          sessionTitle: session.title,
          tool: tool,
          arguments: arguments,
          note: note,
        );
    controller.onStop = () => center.dropForSession(session.id);
    await controller.send(text, attachments: attachments);
  }
}

/// One row of the app-bar「更多」menu: icon + label.
class _MoreMenuItem extends StatelessWidget {
  const _MoreMenuItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Text(label),
      ],
    );
  }
}

/// 欢迎页（尚未选中会话）：品牌水印 + 问候语 + 居中输入卡 + 快捷配置。
class _WelcomeView extends StatefulWidget {
  const _WelcomeView({required this.onSend, required this.onNewSession, required this.onRecent});

  final ValueChanged<String> onRecent;

  /// Called with the first user message; the page creates the session.
  /// [config] 是快捷配置（AI专长 / 厂家 / 模型 / 思考强度），[mode] 是执行模式，
  /// [projectPath] 非空时在指定文件夹（项目）内建会话。
  final Future<void> Function(
    String text,
    List<MessageAttachment> attachments, {
    required _QuickStartConfig config,
    required AgentMode mode,
    String? projectPath,
  })
  onSend;

  /// 未选专长时提供「新建会话」入口（走创建向导）。
  final Future<void> Function() onNewSession;

  @override
  State<_WelcomeView> createState() => _WelcomeViewState();
}

class _WelcomeViewState extends State<_WelcomeView> {
  /// True while the first session is being created — blocks a double send.
  bool _busy = false;

  /// 执行模式：建会话时生效。
  AgentMode _mode = AgentMode.auto;

  /// 指定的项目文件夹；空串 = 未指定（建全局会话）。
  String _projectPath = '';

  /// 快捷配置：选中的 AI专长 id。
  final Set<String> _expertiseIds = <String>{};

  /// 快捷配置：厂家 / 模型 / 思考开关（默认 on）/ 思考强度（默认 low）。
  late String _providerId;
  late String _model;
  ThinkingSwitch _thinking = ThinkingSwitch.on;
  String _effort = 'low';

  @override
  void initState() {
    super.initState();
    final config = context.read<AppState>().config;
    _providerId = config.currentProviderId;
    _model = config.currentModel;
  }

  /// 只有从补全中明确选择、发送时仍在正文中的技能才会随新会话启用。
  final _pickedSkills = <String>{};

  _QuickStartConfig _config(String text) => _QuickStartConfig(
    skills: _pickedSkills.intersection(mentionedSkills(text)).toList(),
    expertiseIds: Set<String>.of(_expertiseIds),
    providerId: _providerId,
    model: _model,
    thinking: _thinking,
    reasoningEffort: _effort,
  );

  /// 发送第一轮对话：直接用快捷配置建会话并发送（不再需要会话模板）。
  ///
  /// 返回 false 表示消息未被接受，输入框会保留草稿（未选专长 / 用户在
  /// shell 提级警告里点了「取消」）。
  Future<bool> _send(String text, List<MessageAttachment> attachments) async {
    if (_busy) return false;
    // 未选专长时不直接建会话：提示去点选，或改走「新建会话」向导。
    if (_expertiseIds.isEmpty) {
      unawaited(_askExpertiseOrNewSession());
      return false;
    }
    // 清理/删除类任务且 shell 未登记命令还是 2 级时，先红色警告再发送。
    final proceed = await confirmShellEscalationIfNeeded(
      context,
      text: text,
      config: context.read<AppState>().config,
    );
    if (!proceed || !mounted) return false;
    setState(() => _busy = true);
    unawaited(
      widget
          .onSend(text, attachments, config: _config(text), mode: _mode, projectPath: _projectPath)
          .whenComplete(() {
            if (mounted) setState(() => _busy = false);
          }),
    );
    return true;
  }

  /// 未选专长时的提示：去输入栏下方点选，或改走「新建会话」向导。
  Future<void> _askExpertiseOrNewSession() async {
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('请选择 AI 专长'),
        content: const Text(
          '未选择任何 AI 专长：可在下方直接点选至少一项；'
          '也可以进入「新建会话」向导，用模板与更多参数创建。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('pick'),
            child: const Text('选择专长'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('new'),
            child: const Text('新建会话'),
          ),
        ],
      ),
    );
    if (action == 'new' && mounted) await widget.onNewSession();
  }

  /// 切换厂家：模型重置为该厂家第一个模型，思考强度回到默认 low。
  void _changeProvider(String id) {
    final models = context.read<AppState>().config.providerById(id)?.models ?? const <String>[];
    setState(() {
      _providerId = id;
      _model = models.isNotEmpty ? models.first : '';
      _effort = 'low';
    });
  }

  /// 按时段问候，跟参考界面一致。
  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 6) return '夜深了';
    if (hour < 11) return '早上好呀';
    if (hour < 14) return '中午好呀';
    if (hour < 18) return '下午好呀';
    return '晚上好呀';
  }

  /// 选中/取消专长（输入栏下方直接点选）。
  void _toggleExpertise(String id) => setState(() {
    if (!_expertiseIds.remove(id)) _expertiseIds.add(id);
  });

  String _recentTime(DateTime updated) {
    final local = updated.toLocal();
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final time = '${two(local.hour)}:${two(local.minute)}';
    if (DateUtils.isSameDay(local, now)) return '今天 $time';
    if (DateUtils.isSameDay(local, DateUtils.addDaysToDate(now, -1))) return '昨天 $time';
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }

  /// 输入栏下方的 AI专长选择区（居中、无围框）。
  Widget _buildExpertiseSection(AppState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (state.expertises.isEmpty) {
      return Center(
        child: Text(
          SystemPromptConfig.emptyLibraryText,
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return Column(
      children: [
        Center(
          child: Text(
            'AI专长',
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w400),
          ),
        ),
        const SizedBox(height: 8),
        ExpertiseBadges(
          expertises: state.expertises,
          selectedIds: _expertiseIds,
          onToggle: _toggleExpertise,
          framed: false,
          centered: true,
          dense: true,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = context.watch<AppState>();
    final recent = (List<Session>.of(
      state.sessions,
    )..sort((a, b) => b.updatedAt.compareTo(a.updatedAt))).take(3);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 820,
              minHeight: (constraints.maxHeight - 48).clamp(0.0, double.infinity),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(height: ((constraints.maxHeight - 480) * .32).clamp(24.0, 170.0)),
                    const Center(child: BrandMark.solid(size: 56)),
                    const SizedBox(height: 18),
                    Text(
                      '$_greeting，接下来交给我吧',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '描述你的需求，$kAppBrandName 会调用工具完成剩下的事',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 26),
                    InputArea(
                      key: const Key('welcome-input'),
                      skillsRoot:
                          state.config.defaultToolCallsLimit != 0 &&
                              state.config.providerById(_providerId)?.specFor(_model)?.toolCall !=
                                  false
                          ? state.paths.skillsDir
                          : null,
                      onSkillPicked: _pickedSkills.add,
                      onTextChanged: (text) {
                        if (_pickedSkills.isNotEmpty) {
                          _pickedSkills.retainAll(mentionedSkills(text));
                        }
                      },
                      onSend: (text, attachments) => _send(text, attachments),
                      onStop: () {},
                      running: _busy,
                      mode: _mode,
                      onModeChanged: (value) => setState(() => _mode = value),
                      hint: '描述你的任务，例如「帮我修复这个报错」',
                      afterMode: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ProjectFolderPicker(
                            path: _projectPath,
                            onChanged: (path) => setState(() => _projectPath = path),
                          ),
                          if (state.config.providers.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            ProviderPicker(
                              providers: state.config.providers,
                              value: _providerId,
                              onChanged: _changeProvider,
                            ),
                            const SizedBox(width: 6),
                            ModelPicker(
                              provider: state.config.providers.firstWhere(
                                (item) => item.id == _providerId,
                                orElse: () => state.config.providers.first,
                              ),
                              model: _model,
                              onChanged: (value) => setState(() => _model = value),
                            ),
                            const SizedBox(width: 6),
                            ReasoningToggles(
                              thinking: _thinking,
                              onThinkingChanged: (value) => setState(() => _thinking = value),
                              effort: _effort,
                              effortOptions: reasoningEffortOptionsFor(
                                state.config.providers.firstWhere(
                                  (item) => item.id == _providerId,
                                  orElse: () => state.config.providers.first,
                                ),
                                _model,
                              ),
                              onEffortChanged: (value) => setState(() => _effort = value),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _buildExpertiseSection(state),
                  ],
                ),
                if (recent.isNotEmpty)
                  Padding(
                    key: const Key('welcome-recent'),
                    padding: const EdgeInsets.only(top: 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('最近会话', style: theme.textTheme.titleSmall),
                        const SizedBox(height: 6),
                        for (final session in recent)
                          InkWell(
                            key: ValueKey('welcome-session-${session.id}'),
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => widget.onRecent(session.id),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline,
                                    size: 17,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      sessionDisplayTitle(session, state, breadcrumb: true),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    _recentTime(session.updatedAt),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏笔记编辑页：列表 → 编辑（上预览 / 下编辑，与桌面同一套）→ AI 底部抽屉。
class _MobileNotePage extends StatelessWidget {
  const _MobileNotePage({this.noteId, this.externalPath});

  final String? noteId;

  /// 外部 md 文件路径（与 [noteId] 互斥，优先）。
  final String? externalPath;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: NotesPanel(
          noteId: noteId,
          externalPath: externalPath,
          mobile: true,
        ),
      ),
    );
  }
}

/// Mobile chat page that resolves the session from the store by id.
class _MobileChatPage extends StatefulWidget {
  const _MobileChatPage({required this.sessionId});

  final String sessionId;

  @override
  State<_MobileChatPage> createState() => _MobileChatPageState();
}

class _MobileChatPageState extends State<_MobileChatPage> {
  /// Session info / model selector header is hidden by default on mobile to
  /// reclaim vertical space; toggled from the top bar.
  bool _showInfo = false;

  /// 任务式会话：当前打开的任务项（空 = 任务列表）。
  String? _activeTaskId;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final session = state.sessionById(widget.sessionId);
    final taskId = session?.isTaskSession == true ? _activeTaskId : null;
    if (session != null && session.isTaskSession && taskId == null) {
      final controller = state.controllerFor(session.id);
      return Scaffold(
        appBar: AppBar(
          title: Text(sessionDisplayTitle(session, state, unnamed: '任务式会话')),
        ),
        body: TaskListView(
          session: session,
          controller: controller,
          onOpenTask: (id) => setState(() => _activeTaskId = id),
        ),
      );
    }
    final controller = session == null ? null : state.controllerFor(session.id);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          session == null
              ? '会话'
              : sessionDisplayTitle(session, state, unnamed: '会话'),
        ),
        actions: [
          IconButton(
            tooltip: '会话信息 / 模型 / 思考设置',
            icon: Icon(_showInfo ? Icons.info : Icons.info_outline),
            onPressed: () => setState(() => _showInfo = !_showInfo),
          ),
          // 「资源」入口从信息区移到顶栏（i 图标右侧）；计数随 controller 刷新。
          if (controller != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Center(
                child: ListenableBuilder(
                  listenable: controller,
                  builder: (context, _) => _FilesPill(
                    controller: controller,
                    onTap: controller.requestFilesView,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: session == null
          ? const Center(child: Text('会话不存在'))
          : SessionChatPanel(
              key: ValueKey(session.id),
              sessionId: session.id,
              taskId: taskId,
              onBackToTasks: () => setState(() => _activeTaskId = null),
              showHeader: _showInfo,
              mobileLayout: true,
              onCompressCompleted: (id) {
                final state = context.read<AppState>();
                final created = state.sessionById(id);
                if (created != null) {
                  Navigator.of(context).pushReplacement(MaterialPageRoute(
                    builder: (_) => _MobileChatPage(sessionId: id),
                  ));
                }
              },
            ),
    );
  }
}

/// Left sidebar: global (standalone) sessions on top, then each project with
/// its own sessions nested underneath — so project sessions never mix into the
/// global list and are visually tied to their project.
/// 侧栏会话搜索框右侧的「?」按钮弹出的**搜索语法**说明框。
///
/// 语法原来写在输入框 hintText 里（`搜索：文本=项目 · $=全局会话 · #=标签`），
/// 280px 的侧栏放不下，现在换成图标按钮 + 弹框。
Future<void> _showSidebarSearchSyntax(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('sidebar-search-syntax-dialog'),
      title: const Text('会话搜索语法'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _syntaxRow(context, '文本', '搜项目（名称 / 说明）'),
              _syntaxRow(context, r'$文本', '搜全局会话（标题）'),
              _syntaxRow(context, '#文本', '搜标签（项目 + 会话；归属项目的会话' '继承项目标签）'),
              Text(
                '标签 chips 与 #文本 同时生效（取交集）：点 chip 选中 / 取消，可多选；'
                '清空输入框即退出搜索。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('sidebar-search-syntax-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

/// 语法说明框里的一行：`语法` + 含义。
Widget _syntaxRow(BuildContext context, String syntax, String meaning) {
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(syntax, style: theme.textTheme.labelLarge),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(meaning, style: theme.textTheme.bodyMedium)),
      ],
    ),
  );
}

/// Left sidebar: brand + navigation on top, then global (standalone) sessions
/// and each project with its own sessions nested underneath — so project
/// sessions never mix into the global list and are visually tied to their
/// project.
class _Sidebar extends StatelessWidget {
  final bool agentMode;
  const _Sidebar({
    this.agentMode = false,
    required this.sessions,
    required this.projects,
    required this.selectedId,
    required this.runningIds,
    required this.onArchiveSession,
    required this.onSelect,
    required this.onNewSession,
    required this.onNewProject,
    this.onTemplate,
    this.onCollapse,
    required this.searchFocus,
    required this.searchOpen,
    required this.onShowSearch,
    required this.tagFilter,
    required this.onTagToggle,
    required this.searchController,
    required this.onSearchChanged,
    required this.globalSessionsExpanded,
    required this.onGlobalExpandedChanged,
    required this.recentSessionCount,
    required this.onRefreshSessions,
    required this.refreshingSessions,
    required this.tab,
    required this.onTabChanged,
    required this.notes,
    required this.archivedNotes,
    required this.selectedNoteId,
    required this.onSelectNote,
    required this.onNewNote,
    this.onRefreshNotes,
    this.externalRoot,
    this.externalFiles = const <ExternalMdEntry>[],
    this.externalTruncated = false,
    this.externalError,
    this.externalFilePath,
    this.selectedExternalPath,
    this.onOpenExternal,
    this.onCloseExternalFile,
    this.onPickExternalFile,
    this.onPickExternalDirectory,
    this.onRefreshExternal,
    this.onCloseExternalRoot,
    this.bottomInset = 0,
    this.onEditProject,
    this.onEditProjectTags,
    this.onGoHome,
    this.toolbarActions = const [],
    required this.moreMenu,
    this.compact = false,
  });

  final List<Session> sessions;
  final List<Project> projects;
  final String? selectedId;

  /// Ids of sessions whose agent turn is running (shown with a spinner).
  final Set<String> runningIds;

  final ValueChanged<Session> onArchiveSession;
  final void Function(String id) onSelect;
  final void Function(String? projectId) onNewSession;
  final VoidCallback onNewProject;
  final ValueChanged<SessionTemplate>? onTemplate;
  final VoidCallback? onCollapse;
  final FocusNode searchFocus;
  final bool searchOpen;
  final ValueChanged<bool> onShowSearch;
  final Set<String> tagFilter;
  final void Function(String tag) onTagToggle;

  /// 会话列表搜索框（`文本`=项目 / `$文本`=全局会话 / `#文本`=标签）。
  final TextEditingController searchController;
  final VoidCallback onSearchChanged;

  final bool globalSessionsExpanded;
  final void Function(bool expanded) onGlobalExpandedChanged;

  /// 「最近会话」下拉菜单显示的会话数（0 = 不显示；设置页可改）。
  final int recentSessionCount;

  /// Re-lists sessions from disk (manual refresh button in the header).
  final VoidCallback onRefreshSessions;

  /// Re-lists notes from disk (the same button, note tab).
  final VoidCallback? onRefreshNotes;

  // ---- 外部 md 文件区（转交给 [NoteList]）--------------------------------

  final String? externalRoot;
  final List<ExternalMdEntry> externalFiles;
  final bool externalTruncated;
  final String? externalError;
  final String? externalFilePath;
  final String? selectedExternalPath;
  final ValueChanged<String>? onOpenExternal;
  final VoidCallback? onCloseExternalFile;
  final VoidCallback? onPickExternalFile;
  final VoidCallback? onPickExternalDirectory;
  final VoidCallback? onRefreshExternal;
  final VoidCallback? onCloseExternalRoot;

  /// Whether the refresh is running — swaps the icon for a spinner.
  final bool refreshingSessions;

  /// Which workspace the sidebar shows (会话 / 笔记).
  final _WorkspaceTab tab;

  /// Switches the workspace tab (list **and** main area follow).
  final ValueChanged<_WorkspaceTab> onTabChanged;

  /// Note summaries (metadata only — the body is read on demand).
  final List<NoteSummary> notes;

  /// Archived notes (metadata only).
  final List<NoteSummary> archivedNotes;

  /// The note currently open in the main area.
  final String? selectedNoteId;

  /// Opens a note in the main area.
  final ValueChanged<String> onSelectNote;

  /// Creates a new note (top bar 「＋」 in the note tab).
  final VoidCallback onNewNote;

  /// Extra space reserved at the end of the list so the floating
  /// 「新建会话」button never covers the last rows.
  final double bottomInset;
  final void Function(Project project)? onEditProject;

  /// 编辑项目标签（侧栏项目行的菜单项）。
  final void Function(Project project)? onEditProjectTags;

  /// Back to the welcome page (clears the selected session).
  final VoidCallback? onGoHome;

  /// 审批和模板入口。
  final List<Widget> toolbarActions;

  /// 侧栏和窄屏首页共用的「更多」菜单。
  final Widget moreMenu;

  /// 窄屏（移动端）：工作区由底部 Tab 切换，侧栏内部的分段 Tab 不再显示
  /// —— 底部 Tab 是唯一入口（D9）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 用 Material 而不是 ColoredBox：ListTile / ExpansionTile 的选中底色与
    // 水波纹会画在最近的 Material 祖先上，中间夹一层 ColoredBox 会让它们
    // 被遮住（Flutter 会断言告警）。
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          if (agentMode && tab == _WorkspaceTab.agent)
            Row(children: [...toolbarActions, const Spacer(), if (onCollapse != null) IconButton(onPressed: onCollapse, icon: const Icon(Icons.menu_open))])
          else _brandRow(context, theme),
          if (!compact && tab != _WorkspaceTab.agent) _createRow(context, theme),
          Expanded(
            child: tab == _WorkspaceTab.agent ? const AgentPanel(sidebar: true) : tab == _WorkspaceTab.session
                ? _sessionList(context, theme)
                : _noteList(context, theme),
          ),
          if (!compact) ...[
            const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  SizedBox.square(dimension: 40, child: moreMenu),
                  const SizedBox(width: 8),
                  Expanded(child: _tabRow(context, theme)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 会话 Tab 的列表区（搜索 + 标签筛选 + 全局会话 + 项目）。
  Widget _sessionList(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final query = parseSidebarSearch(searchController.text);
    final searchActive = !query.isEmpty;

    // 标签筛选：chips 的选中标签 + 搜索框的 `#标签` 都作用在会话与项目上。
    bool tagOk(List<String> tags) {
      if (!matchesTagFilter(tags, tagFilter)) return false;
      if (searchActive &&
          query.mode == SidebarSearchMode.tag &&
          !matchesTagQuery(tags, query.text)) {
        return false;
      }
      return true;
    }

    // 归属项目的会话**继承项目标签**参与筛选（会话自己的标签不被改写，
    // 落盘的 <tags> 仍是自身标签）。
    final projectTags = projectTagIndex(projects);
    final taggedSessions = sessions
        .where((s) => tagOk(effectiveSessionTags(s, projectTags: projectTags)))
        .toList();
    final taggedProjects = projects.where((p) => tagOk(p.tags)).toList();

    // 「所属项目条目缺失」的会话：带 project id，但侧栏里没有这个项目分组
    // （项目 XML 被删 / 没同步过来 / 项目已归档 / 被标签筛选隐藏）。
    // 它们既不是全局会话（projectId 非空），也落不进任何项目分组，所以**并入全局
    // 会话列表**，定位时同样跳到全局分组。
    final orphanIds = buildOrphanProjectSessions(
      taggedSessions,
      projectIds: <String>{for (final project in taggedProjects) project.id},
    ).map((s) => s.id).toSet();
    final globalPool = taggedSessions
        .where((s) => s.projectId.isEmpty || orphanIds.contains(s.id))
        .toList();

    // 搜索框三种模式各自决定显示哪一段：
    //   文本  → 只显示名字/说明命中的项目（全局会话段隐藏）；
    //   $文本 → 只显示标题命中的全局会话（项目段隐藏）；
    //   #文本 → 上面 tagOk 已按标签过滤，两段都显示。
    final List<Project> shownProjects;
    final List<Session> global;
    if (searchActive && query.mode == SidebarSearchMode.project) {
      shownProjects = taggedProjects
          .where((project) => projectMatchesSearch(project, query))
          .toList();
      global = const <Session>[];
    } else if (searchActive && query.mode == SidebarSearchMode.globalSession) {
      shownProjects = const <Project>[];
      global = globalPool.where((session) => sessionMatchesSearch(session, query)).toList();
    } else {
      shownProjects = taggedProjects;
      global = globalPool;
    }

    final allTags = <String>{
      ...tagFilter,
      for (final s in sessions) ...s.tags.where((t) => t.trim().isNotEmpty),
      for (final p in projects) ...p.tags.where((t) => t.trim().isNotEmpty),
    }.toList()..sort();

    // 「最近会话」：最近使用的 n 个会话（含全局与项目会话），按更新时间倒序。
    // 搜索时隐藏（搜索结果才是主角）；标签筛选仍生效（与其余列表同一口径）。
    final recentCount = recentSessionCount < 0 ? 0 : recentSessionCount;
    final recentSessions = (List<Session>.of(
      taggedSessions,
    )..sort((a, b) => b.updatedAt.compareTo(a.updatedAt))).take(recentCount).toList();
    final showRecent = !searchActive && recentSessions.isNotEmpty;
    final groups = <String, Project>{for (final project in shownProjects) project.id: project};
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: allTags.isEmpty
                        ? Text(
                            '标签',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 72),
                            child: SingleChildScrollView(
                              primary: false,
                              child: Wrap(
                                spacing: 5,
                                runSpacing: 2,
                                children: [
                                  for (final tag in allTags)
                                    TagFilterChip(
                                      label: tag,
                                      selected: tagFilter.contains(tag),
                                      onSelected: (_) => onTagToggle(tag),
                                    ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  if (tagFilter.isNotEmpty)
                    IconButton(
                      tooltip: '清除筛选',
                      style: _brandRowIconStyle,
                      icon: const Icon(Icons.filter_alt_off_outlined),
                      onPressed: () {
                        for (final tag in tagFilter.toList()) {
                          onTagToggle(tag);
                        }
                      },
                    ),
                  IconButton(
                    key: const Key('sidebar-toggle-search'),
                    tooltip: searchOpen ? '收起并清空搜索' : '搜索会话',
                    isSelected: searchOpen,
                    icon: const Icon(Icons.search, size: 20),
                    selectedIcon: const Icon(Icons.keyboard_arrow_up),
                    onPressed: () => onShowSearch(!searchOpen),
                  ),
                ],
              ),
              if (searchOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: TextField(
                    key: const Key('sidebar-search'),
                    focusNode: searchFocus,
                    controller: searchController,
                    onChanged: (_) => onSearchChanged(),
                    textInputAction: TextInputAction.search,
                    style: theme.textTheme.bodyMedium,
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 38),
                      suffixIconConstraints: const BoxConstraints(minHeight: 36),
                      hintText: '搜索项目 / 会话 / 标签',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      // 右侧：有输入时先给一个清空键，再是「搜索语法」提示按钮。
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (searchController.text.isNotEmpty)
                            IconButton(
                              tooltip: '清空搜索',
                              style: _brandRowIconStyle,
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                searchController.clear();
                                onSearchChanged();
                              },
                            ),
                          IconButton(
                            key: const Key('sidebar-search-syntax'),
                            tooltip: '搜索语法',
                            style: _brandRowIconStyle,
                            icon: const Icon(Icons.help_outline),
                            onPressed: () => _showSidebarSearchSyntax(context),
                          ),
                        ],
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      filled: true,
                      fillColor: scheme.surfaceContainer,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 两个分组共享可用高度的上限，短列表按内容收缩，余量全部留给项目。
                final height = constraints.maxHeight;
                final rowLimit = ((height - 144) * .36).clamp(40.0, 240.0);
                Widget sessionRows(String storageKey, List<Widget> rows) => ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: rowLimit),
                  child: SingleChildScrollView(
                    key: PageStorageKey(storageKey),
                    primary: false,
                    child: Column(children: rows),
                  ),
                );

                final headers = <Widget>[
                  // ---- 最近会话（打开或定位到原始行）---------
                  if (showRecent)
                    ExpansionTile(
                      key: const PageStorageKey('sidebar-recent-sessions'),
                      initiallyExpanded: false,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                      childrenPadding: const EdgeInsets.only(left: 4),
                      leading: const Icon(Icons.history, size: 20),
                      dense: true,
                      title: Text('最近会话', style: theme.textTheme.titleSmall),
                      children: [
                        sessionRows('sidebar-recent-scroll', [
                          for (final session in recentSessions)
                            _RecentSessionTile(
                              session: session,
                              title: sessionDisplayTitle(session, context.read<AppState>()),
                              onLocate: () => _locateSession(
                                session,
                                groups[session.projectId] ?? searchController,
                              ),
                              selected: session.id == selectedId,
                              running: runningIds.contains(session.id),
                              onTap: () => onSelect(session.id),
                            ),
                        ]),
                      ],
                    ),
                  // ---- 全局会话 ------------------------------------------------
                  ExpansionTile(
                    dense: true,
                    key: const ValueKey('global-sessions'),
                    expansionAnimationStyle: _groupAnimation,
                    initiallyExpanded: globalSessionsExpanded,
                    onExpansionChanged: onGlobalExpandedChanged,
                    tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                    childrenPadding: const EdgeInsets.only(left: 4),
                    leading: Icon(
                      Icons.public_outlined,
                      key: _GroupKey(searchController),
                      size: 20,
                    ),
                    title: Row(
                      children: [
                        Expanded(child: Text('全局会话', style: theme.textTheme.titleSmall)),
                        if (!compact)
                          IconButton(
                            style: _brandRowIconStyle,
                            tooltip: '新建全局会话',
                            onPressed: () => onNewSession(null),
                            icon: const Icon(Icons.add),
                          ),
                      ],
                    ),
                    children: [
                      sessionRows('sidebar-global-scroll', [
                        for (final session in global)
                          _SessionTile(
                            session: session,
                            selected: session.id == selectedId,
                            running: runningIds.contains(session.id),
                            onArchive: () => onArchiveSession(session),
                            onTap: () => onSelect(session.id),
                            onTagToggle: onTagToggle,
                          ),
                        if (global.isEmpty)
                          const Padding(
                            padding: EdgeInsets.fromLTRB(44, 4, 16, 8),
                            child: Text('暂无全局会话', style: TextStyle(color: Colors.grey)),
                          ),
                      ]),
                    ],
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  // ---- 项目 ----------------------------------------------------
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
                    child: Row(
                      children: [
                        Text('项目', style: theme.textTheme.titleSmall),
                        const Spacer(),
                        IconButton(
                          tooltip: '新建项目',
                          iconSize: 18,
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.create_new_folder_outlined),
                          onPressed: onNewProject,
                        ),
                      ],
                    ),
                  ),
                ];
                // 保持屏外项目挂载，让最近会话的定位按钮可以直接展开目标。
                final projects = Column(
                  children: [
                    for (final project in shownProjects)
                      _ProjectGroup(
                        project: project,
                        sessions: taggedSessions.where((s) => s.projectId == project.id).toList(),
                        selectedId: selectedId,
                        runningIds: runningIds,
                        onSelect: onSelect,
                        onNewSession: () => onNewSession(project.id),
                        onEdit: () => onEditProject?.call(project),
                        onEditTags: () => onEditProjectTags?.call(project),
                        onTagToggle: onTagToggle,
                        onArchiveSession: onArchiveSession,
                        onArchive: () =>
                            context.read<AppState>().setProjectArchived(project.id, true),
                        onDelete: () async {
                          final state = context.read<AppState>();
                          final ok = await confirmDeleteProject(
                            context,
                            '项目「${project.name.isEmpty ? project.id : project.name}」',
                            state.totalSessionsOfProject(project.id),
                          );
                          if (ok && context.mounted) {
                            await state.deleteProject(project.id);
                          }
                        },
                      ),
                    if (shownProjects.isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
                        child: Text('暂无项目', style: TextStyle(color: Colors.grey)),
                      ),
                    SizedBox(height: bottomInset),
                  ],
                );
                return Column(
                  children: [
                    // 键盘弹出时若高度过小，分组区自身可滚动，仍与项目区分离。
                    if (height < 260)
                      Flexible(
                        flex: 2,
                        child: SingleChildScrollView(
                          primary: false,
                          child: Column(children: headers),
                        ),
                      )
                    else
                      ...headers,
                    Expanded(
                      child: SingleChildScrollView(
                        key: const PageStorageKey('sidebar-project-scroll'),
                        primary: false,
                        child: projects,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 笔记 Tab 的列表区（搜索 / 置顶 / 最近 / 标签 / 归档）。
  Widget _noteList(BuildContext context, ThemeData theme) {
    return NoteList(
      notes: notes,
      archivedNotes: archivedNotes,
      selectedId: selectedNoteId,
      onSelect: onSelectNote,
      externalRoot: externalRoot,
      externalFiles: externalFiles,
      externalTruncated: externalTruncated,
      externalError: externalError,
      externalFilePath: externalFilePath,
      selectedExternalPath: selectedExternalPath,
      onOpenExternal: onOpenExternal,
      onCloseExternalFile: onCloseExternalFile,
      onPickExternalFile: onPickExternalFile,
      onPickExternalDirectory: onPickExternalDirectory,
      onRefreshExternal: onRefreshExternal,
      onCloseExternalRoot: onCloseExternalRoot,
    );
  }

  /// 桌面端点击徽标返回首页，新建与模板选择合并在下一行。
  ///
  /// 「刷新」按钮在两个 Tab 之间**复用同一个 widget**，只换 tooltip 与行为；
  /// 「＋ 新建」在会话 Tab 新建会话、在笔记 Tab 新建笔记。
  /// 侧栏只有 `AppTheme.sidebarWidth`（280px）宽：按钮统一 28×28（图标 17）
  /// 且**彼此留 [_brandRowGap] 的间距**（贴在一起会显得很挤）；标题占掉剩余
  /// 宽度并从左对齐，过长时省略。
  /// 「打开外部 Markdown」不再是独立按钮（顶行放不下 7 个），已并入「更多」菜单。
  static const double _brandRowGap = 6;

  Widget _brandRow(BuildContext context, ThemeData theme) {
    final isNote = tab == _WorkspaceTab.note;
    final actions = <Widget>[
      ...toolbarActions,
      IconButton(
        tooltip: isNote ? '刷新笔记列表' : '刷新会话列表',
        style: _brandRowIconStyle,
        icon: refreshingSessions
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh),
        onPressed: refreshingSessions
            ? null
            : (isNote ? (onRefreshNotes ?? onRefreshSessions) : onRefreshSessions),
      ),
      if (compact)
        IconButton.filled(
          tooltip: isNote ? '新建笔记' : '新建会话',
          style: _brandRowIconStyle.merge(
            IconButton.styleFrom(
              // 图标颜色必须显式给 onPrimary：应用的 iconTheme 把所有 IconButton
              // 的前景色定成 onSurfaceVariant，而 filled 按钮的底色是 primary
              // —— 深灰图标压在蓝底上几乎看不见（只剩一个蓝圆块）。
              foregroundColor: theme.colorScheme.onPrimary,
              backgroundColor: theme.colorScheme.primary,
            ),
          ),
          icon: const Icon(Icons.add),
          onPressed: isNote ? onNewNote : () => onNewSession(null),
        ),
      if (!compact)
        IconButton(
          tooltip: '收起侧边栏',
          style: _brandRowIconStyle,
          onPressed: onCollapse,
          icon: const Icon(Icons.keyboard_double_arrow_left),
        ),
      if (compact)
        IconButton(
          tooltip: '回到首页',
          style: _brandRowIconStyle,
          icon: const Icon(Icons.home_outlined),
          onPressed: onGoHome,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 2, 8),
      child: Row(
        children: [
          if (compact)
            const BrandMark.solid(size: 26)
          else
            IconButton(
              tooltip: '回到首页',
              style: _brandRowIconStyle,
              onPressed: onGoHome,
              icon: const BrandMark.solid(size: 26),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              kAppBrandName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          if (compact) moreMenu,
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: _brandRowGap),
            actions[i],
          ],
        ],
      ),
    );
  }

  Widget _createRow(BuildContext context, ThemeData theme) {
    final note = tab == _WorkspaceTab.note;
    final label = note ? '新建笔记' : '新建会话';
    final templates = context.watch<AppState>().templates;
    final colors = theme.colorScheme;
    return Container(
      height: 38,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: label,
                child: InkWell(
                  onTap: note ? onNewNote : () => onNewSession(null),
                  child: Row(
                    children: [
                      const SizedBox(width: 12),
                      Icon(Icons.add, color: colors.primary),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: theme.textTheme.titleSmall?.copyWith(color: colors.primary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!note) ...[
              VerticalDivider(width: 1, color: colors.primary.withValues(alpha: .16)),
              MenuAnchor(
                builder: (context, menu, _) => IconButton(
                  tooltip: '模板',
                  color: colors.primary,
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                  icon: const Icon(Icons.expand_more),
                ),
                menuChildren: [
                  // 限制整个菜单的高度，让滚动只发生在模板列表内。
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (MediaQuery.sizeOf(context).height * .6).clamp(96.0, 420.0),
                    ),
                    child: SizedBox(
                      width: 256,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MenuItemButton(
                            leadingIcon: const Icon(Icons.dashboard_customize_outlined),
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute(builder: (_) => const TemplatesPage()),
                            ),
                            child: const Text('管理会话模板'),
                          ),
                          if (templates.isNotEmpty) ...[
                            const Divider(height: 1),
                            Flexible(
                              child: SingleChildScrollView(
                                key: const Key('session-template-list'),
                                primary: false,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    for (final template in templates)
                                      MenuItemButton(
                                        onPressed: () => onTemplate!(template),
                                        leadingIcon: const Icon(Icons.description_outlined),
                                        child: Text(
                                          template.name.isEmpty ? '(未命名模板)' : template.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tabRow(BuildContext context, ThemeData theme) {
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            _tabButton(
              context,
              theme,
              agentMode ? _WorkspaceTab.agent : _WorkspaceTab.session,
              agentMode ? '智能体' : '会话',
              agentMode ? Icons.smart_toy_outlined : Icons.chat_bubble_outline,
              Icons.swap_horiz,
            ),
            _tabButton(
              context,
              theme,
              _WorkspaceTab.note,
              '笔记',
              Icons.description_outlined,
              Icons.description,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabButton(
    BuildContext context,
    ThemeData theme,
    _WorkspaceTab value,
    String label,
    IconData icon,
    IconData selectedIcon,
  ) {
    final selected = tab == value;
    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        hint: selected && value != _WorkspaceTab.note ? (agentMode ? '切换到会话' : '切换到智能体') : null,
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: () => onTabChanged(value),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: selected ? theme.colorScheme.primaryContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if(value == _WorkspaceTab.note)
                Icon(
                  selected ? selectedIcon : icon,
                  size: 16,
                  color: selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                )
                else
                  _AgentReportBadge(Icon(selected ? selectedIcon : icon,size:16,
                    color:selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant)),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: selected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                    fontWeight: selected ? FontWeight.w600 : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端仅在鼠标经过或键盘聚焦时展开行操作，触屏保持常显。
class _SidebarActions extends StatefulWidget {
  const _SidebarActions({required this.builder});
  final Widget Function(bool visible, ValueChanged<bool> setMenuOpen) builder;

  @override
  State<_SidebarActions> createState() => _SidebarActionsState();
}

class _SidebarActionsState extends State<_SidebarActions> {
  bool hovered = false;
  bool focused = false;
  // 弹出菜单接管鼠标和焦点后，保留触发按钮直到选择或取消回调完成。
  bool menuOpen = false;

  void setMenuOpen(bool value) {
    if (menuOpen != value) setState(() => menuOpen = value);
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android ||
        platform == TargetPlatform.iOS ||
        MediaQuery.accessibleNavigationOf(context)) {
      return widget.builder(true, setMenuOpen);
    }
    return MouseRegion(
      onEnter: (_) => setState(() => hovered = true),
      onExit: (_) => setState(() => hovered = false),
      child: Focus(
        onFocusChange: (value) => setState(() => focused = value),
        child: widget.builder(hovered || focused || menuOpen, setMenuOpen),
      ),
    );
  }
}

/// A project row that expands to reveal its own sessions.
class _ProjectGroup extends StatelessWidget {
  const _ProjectGroup({
    required this.project,
    required this.sessions,
    required this.selectedId,
    required this.runningIds,
    required this.onSelect,
    required this.onNewSession,
    required this.onEdit,
    required this.onEditTags,
    required this.onTagToggle,
    required this.onArchive,
    required this.onDelete,
    required this.onArchiveSession,
  });

  final Project project;
  final List<Session> sessions;
  final String? selectedId;
  final Set<String> runningIds;
  final void Function(String id) onSelect;
  final VoidCallback onNewSession;
  final VoidCallback onEdit;
  final VoidCallback onEditTags;
  final void Function(String tag) onTagToggle;
  final VoidCallback onArchive;
  final VoidCallback onDelete;

  final ValueChanged<Session> onArchiveSession;

  @override
  Widget build(BuildContext context) {
    return _SidebarActions(
      builder: (visible, setMenuOpen) => ExpansionTile(
        shape: const Border(),
        key: PageStorageKey('project-${project.id}'),
        expansionAnimationStyle: _groupAnimation,
        initiallyExpanded: false,
        dense: true,
        visualDensity: VisualDensity.compact,
        tilePadding: const EdgeInsets.symmetric(horizontal: 8),
        leading: _ProjectFolderIcon(key: _GroupKey(project)),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              project.name.isEmpty ? '(未命名项目)' : project.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            _TagBadges(tags: project.tags, onTagToggle: onTagToggle),
          ],
        ),
        trailing: !visible
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '在项目中新建会话',
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.add),
                    onPressed: onNewSession,
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert, size: 18),
                    onOpened: () => setMenuOpen(true),
                    onCanceled: () => setMenuOpen(false),
                    onSelected: (value) {
                      setMenuOpen(false);
                      switch (value) {
                        case 'edit':
                          onEdit();
                        case 'tags':
                          onEditTags();
                        case 'archive':
                          onArchive();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: 'edit', child: Text('编辑')),
                      PopupMenuItem(value: 'tags', child: Text('编辑标签')),
                      PopupMenuItem(value: 'archive', child: Text('归档')),
                      PopupMenuItem(value: 'delete', child: Text('删除')),
                    ],
                  ),
                ],
              ),
        children: [
          for (final session in sessions)
            _SessionTile(
              session: session,
              selected: session.id == selectedId,
              running: runningIds.contains(session.id),
              onArchive: () => onArchiveSession(session),
              onTap: () => onSelect(session.id),
              onTagToggle: onTagToggle,
            ),
          if (sessions.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(44, 4, 16, 4),
              child: Text('暂无会话', style: TextStyle(color: Colors.grey)),
            ),
        ],
      ),
    );
  }
}

/// 文件夹使用相同的背板。展开时将前盖向右倾斜，显示打开的空间。
class _ProjectFolderIcon extends StatelessWidget {
  const _ProjectFolderIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = ExpansibleController.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final open = controller.isExpanded;
        return CustomPaint(
          key: ValueKey(open ? 'folder-open' : 'folder-closed'),
          size: const Size.square(18),
          painter: _FolderPainter(open, open ? scheme.primary : scheme.onSurfaceVariant),
        );
      },
    );
  }
}

class _FolderPainter extends CustomPainter {
  const _FolderPainter(this.open, this.color);
  final bool open;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final outline = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.55
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final folder = Path()
      ..moveTo(4, 20)
      ..quadraticBezierTo(2, 20, 2, 18)
      ..lineTo(2, 6)
      ..quadraticBezierTo(2, 4, 4, 4)
      ..lineTo(9, 4)
      ..lineTo(12, 7)
      ..lineTo(open ? 17 : 19, 7);
    if (open) {
      folder
        ..quadraticBezierTo(19, 7, 19, 9)
        ..lineTo(19, 10);
      final flap = Path()
        ..moveTo(3, 20)
        ..lineTo(6.5, 11.5)
        ..quadraticBezierTo(7, 10, 8.5, 10)
        ..lineTo(22, 10)
        ..quadraticBezierTo(23.5, 10, 23, 11.5)
        ..lineTo(19.5, 19)
        ..quadraticBezierTo(19, 20, 17.5, 20)
        ..close();
      canvas.drawPath(flap, Paint()..color = color.withValues(alpha: .09));
      canvas.drawPath(flap, outline);
    } else {
      folder
        ..quadraticBezierTo(21, 7, 21, 9)
        ..lineTo(21, 18)
        ..quadraticBezierTo(21, 20, 19, 20)
        ..close()
        ..moveTo(2, 10)
        ..lineTo(21, 10);
    }
    canvas.drawPath(folder, outline);
  }

  @override
  bool shouldRepaint(_FolderPainter old) => open != old.open || color != old.color;
}

const _groupAnimation = AnimationStyle(duration: Duration(milliseconds: 180));

class _GroupKey extends GlobalObjectKey {
  const _GroupKey(super.value);
}

class _RowKey extends GlobalObjectKey<_SessionTileState> {
  const _RowKey(super.value);
}

Future<void> _locateSession(Session session, Object group) async {
  final header = _GroupKey(group).currentContext;
  if (header == null) return;
  final controller = ExpansibleController.of(header);
  if (!controller.isExpanded) {
    controller.expand();
    // 动画从下一次布局开始，等展开后再按最终的滚动范围定位。
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(_groupAnimation.duration!);
    await WidgetsBinding.instance.endOfFrame;
  }
  final row = _RowKey(session).currentState;
  if (row == null || !row.mounted) return;
  await Scrollable.ensureVisible(
    row.context,
    alignment: .45,
    duration: const Duration(milliseconds: 240),
    curve: Curves.easeOutCubic,
  );
  if (!row.mounted) return;
  row.highlight();
  row.widget.onTap();
}

class _RecentSessionTile extends StatelessWidget {
  const _RecentSessionTile({
    required this.session,
    required this.title,
    required this.selected,
    required this.running,
    required this.onTap,
    required this.onLocate,
  });

  final Session session;
  final String title;
  final bool selected;
  final bool running;
  final VoidCallback onTap;
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: Key('recent-session-${session.id}'),
      dense: true,
      visualDensity: VisualDensity.compact,
      minVerticalPadding: 0,
      selected: selected,
      contentPadding: const EdgeInsets.only(left: 30, right: 6),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (running) const _RunningIndicator(),
          IconButton(
            key: ValueKey('locate-${session.id}'),
            tooltip: '定位到会话',
            style: _brandRowIconStyle,
            icon: const Icon(Icons.my_location_outlined),
            onPressed: onLocate,
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _RunningIndicator extends StatelessWidget {
  const _RunningIndicator();

  @override
  Widget build(BuildContext context) => const Tooltip(
    message: '正在工作',
    child: SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
  );
}

class _SessionTile extends StatefulWidget {
  _SessionTile({
    required this.session,
    required this.selected,
    required this.onTap,
    required this.onArchive,
    required this.onTagToggle,
    required this.running,
  }) : super(key: _RowKey(session));

  final Session session;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onArchive;
  final ValueChanged<String> onTagToggle;
  final bool running;

  @override
  State<_SessionTile> createState() => _SessionTileState();
}

class _SessionTileState extends State<_SessionTile> {
  Timer? _timer;
  bool _highlight = false;

  void highlight() {
    _timer?.cancel();
    setState(() => _highlight = true);
    _timer = Timer(const Duration(milliseconds: 1500), () => setState(() => _highlight = false));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = widget.session;
    return _SidebarActions(
      builder: (visible, setMenuOpen) => ListTile(
        key: ValueKey('session-row-${session.id}'),
        dense: true,
        visualDensity: VisualDensity.compact,
        selectedColor: theme.colorScheme.primary,
        selectedTileColor: _highlight ? theme.colorScheme.primary.withValues(alpha: .22) : null,
        selected: widget.selected || _highlight,
        contentPadding: const EdgeInsets.only(left: 30, right: 4),
        horizontalTitleGap: 4,
        minVerticalPadding: 0,
        title: Row(
          children: [
            Expanded(
              child: Text(
                session.title.isNotEmpty ? session.title : '(未命名会话)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (session.isTaskSession && session.tasks.isNotEmpty)
              Text(
                '${session.tasks.where((t) => t.done).length}/${session.tasks.length}',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ),
        subtitle: session.tags.isEmpty
            ? null
            : _TagBadges(tags: session.tags, onTagToggle: widget.onTagToggle),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.running) const _RunningIndicator(),
            if (visible || widget.selected) ...[
              if (!widget.running)
                IconButton(
                  key: ValueKey('archive-${session.id}'),
                  tooltip: '归档会话',
                  style: _brandRowIconStyle,
                  icon: const Icon(Icons.archive_outlined),
                  onPressed: widget.onArchive,
                ),
              _SessionMenu(
                rowContext: context,
                setMenuOpen: setMenuOpen,
                session: session,
                state: context.read<AppState>(),
                onShowFiles: widget.onTap,
              ),
            ],
          ],
        ),
        onTap: widget.onTap,
      ),
    );
  }
}

/// 会话 / 项目行上的标签 badge：点击 = 按该标签筛选。
class _TagBadges extends StatelessWidget {
  const _TagBadges({required this.tags, required this.onTagToggle});

  final List<String> tags;
  final void Function(String tag) onTagToggle;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        spacing: 4,
        runSpacing: 2,
        children: [
          for (final tag in tags.take(3))
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => onTagToggle(tag),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  tag,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                    fontSize: 10,
                  ),
                ),
              ),
            ),
          if (tags.length > 3)
            Text('+${tags.length - 3}', style: theme.textTheme.labelSmall?.copyWith(fontSize: 10)),
        ],
      ),
    );
  }
}

class _SessionMenu extends StatelessWidget {
  const _SessionMenu({
    required this.rowContext,
    required this.setMenuOpen,
    required this.session,
    required this.state,
    this.onShowFiles,
  });

  final Session session;
  final AppState state;

  // 菜单关闭后按钮可能被移除，异步加载会话后仍需用行的上下文打开对话框。
  final BuildContext rowContext;
  final ValueChanged<bool> setMenuOpen;

  /// 选中该会话（侧栏行的 onTap）；为空时「产出文件」只做请求。
  final VoidCallback? onShowFiles;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert, size: 18),
      onOpened: () => setMenuOpen(true),
      onCanceled: () => setMenuOpen(false),
      onSelected: (value) {
        setMenuOpen(false);
        _handle(rowContext, value);
      },
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'info', child: Text('查看会话信息')),
        PopupMenuItem(value: 'rename', child: Text('重命名')),
        PopupMenuItem(value: 'tags', child: Text('编辑标签')),
        PopupMenuItem(value: 'autoname', child: Text('AI 自动命名')),
        PopupMenuItem(value: 'clone_empty', child: Text('克隆（到首轮之前）')),
        PopupMenuItem(value: 'clone_first', child: Text('克隆（含首次对话）')),
        PopupMenuItem(value: 'clone_full', child: Text('克隆（完整会话）')),
        PopupMenuItem(value: 'edit_xml', child: Text('用编辑工具打开')),
        PopupMenuItem(value: 'files', child: Text('产出文件')),
        PopupMenuItem(value: 'skills', child: Text('会话技能')),
        PopupMenuItem(value: 'extensions', child: Text('扩展应用工具')),
        PopupMenuItem(value: 'open_dir', child: Text('打开工作目录')),
        PopupMenuItem(value: 'delete', child: Text('删除')),
      ],
    );
  }

  Future<void> _handle(BuildContext context, String action) async {
    switch (action) {
      case 'info':
        await _showSessionInfo(context);
      case 'rename':
        final text = await _prompt(context, '重命名', session.title);
        if (text != null && text.trim().isNotEmpty) {
          await state.renameSession(session.id, text.trim());
        }
      case 'tags':
        await _editTags(context);
      case 'autoname':
        await _autoName(context);
      case 'clone_empty':
        final clone = await state.cloneSession(session);
        if (context.mounted) _toast(context, '已克隆为 ${clone.id.substring(0, 8)}');
      case 'clone_first':
        final clone = await state.cloneSessionWithFirstTurn(session);
        if (context.mounted) _toast(context, '已克隆为 ${clone.id.substring(0, 8)}');
      case 'clone_full':
        final clone = await state.cloneSessionFull(session);
        if (context.mounted) _toast(context, '已克隆为 ${clone.id.substring(0, 8)}');
      case 'edit_xml':
        final path = AppPaths.instance.sessionFile(session.id);
        final result = await openInEditor(path, state.config.editorCommand);
        if (!context.mounted) return;
        if (!result.ok) {
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => XmlEditorPage(sessionId: session.id)),
          );
        } else {
          _toast(context, result.message);
        }
      case 'open_dir':
        final result = await openDirectory(session.sandbox);
        if (context.mounted) _toast(context, result.message);
      case 'files':
        // 一次性请求：面板已挂载时在 _onChange 里消费，未挂载时由
        // initState 消费（不新增路由，P1）。
        state.controllerFor(session.id).requestFilesView();
        onShowFiles?.call();
      case 'skills':
        await configureSkills(context, state, session.id);
      case 'extensions':
        // 会话级裁剪：勾选即写进 session.tools（`<tools>` 仍是唯一依据）。
        await showExtensionToolsDialog(context, state, session);
      case 'delete':
        if (!context.mounted) return;
        final ok = await confirmDelete(
          context,
          '会话「${session.title.isNotEmpty ? session.title : session.id}」',
        );
        if (ok) await state.deleteSession(session.id);
    }
  }

  /// Edits the session's tags (comma-separated).
  Future<void> _editTags(BuildContext context) async {
    final full = await state.loadFullSession(session.id);
    if (!context.mounted) return;
    final text = await _prompt(context, '编辑标签（逗号分隔）', full.tags.join(','));
    if (text == null) return;
    final tags = text
        .split(RegExp(r'[,，]'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    await state.setSessionTags(session.id, tags);
  }

  /// Asks the app default model to name the session from its first turn's
  /// user/assistant messages.
  Future<void> _autoName(BuildContext context) async {
    _toast(context, '正在生成标题…');
    try {
      final title = await state.autoNameSession(session.id);
      if (context.mounted) _toast(context, '已重命名为「$title」');
    } catch (e) {
      if (context.mounted) _toast(context, '自动命名失败：$e');
    }
  }

  /// Shows the full session information (file path, token usage, model /
  /// thinking settings, enabled tools, system prompt, timestamps).
  Future<void> _showSessionInfo(BuildContext context) async {
    final full = await state.loadFullSession(session.id);
    if (!context.mounted) return;
    final path = AppPaths.instance.sessionFile(full.id);
    showDialog<void>(
      context: context,
      builder: (context) => SessionInfoDialog(
        session: full,
        filePath: path,
      ),
    );
  }

  static void _toast(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  static Future<String?> _prompt(BuildContext context, String title, String initial) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(controller: controller),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }
}

/// 项目文件夹选择器：未指定（建全局会话）或具体路径（用最后一级目录名建项目）。
///
/// 选中的路径只在建会话时落库：项目不存在时按目录名新建项目，会话建在项目内。
class _ProjectFolderPicker extends StatelessWidget {
  const _ProjectFolderPicker({required this.path, required this.onChanged});

  /// Current folder path; empty = 未指定.
  final String path;

  /// Called with the new path (empty = 未指定).
  final ValueChanged<String> onChanged;

  static const _none = '__none__';
  static const _current = '__current__';
  static const _pick = '__pick__';
  static const _input = '__input__';

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final label = path.isEmpty ? '项目文件夹' : p.basename(path);
    return PopupMenuButton<String>(
      tooltip: '指定项目文件夹',
      onSelected: (value) => _handle(context, value, state),
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: _none,
          child: Row(
            children: [
              Icon(Icons.public_outlined, size: 18),
              SizedBox(width: 10),
              Text('未指定（全局会话）'),
            ],
          ),
        ),
        if (path.isNotEmpty)
          PopupMenuItem(
            value: _current,
            child: Row(
              children: [
                const Icon(Icons.folder, size: 18),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(p.basename(path), overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
        const PopupMenuDivider(),
        for (final project in state.projects)
          PopupMenuItem(
            value: 'p:${project.id}',
            child: Row(
              children: [
                const Icon(Icons.folder_outlined, size: 18),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    '${project.name.isEmpty ? '(未命名项目)' : project.name}'
                    ' · ${project.sandbox}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        if (state.projects.isNotEmpty) const PopupMenuDivider(),
        const PopupMenuItem(
          value: _pick,
          child: Row(
            children: [
              Icon(Icons.drive_folder_upload_outlined, size: 18),
              SizedBox(width: 10),
              Text('选择文件夹…'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _input,
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 18),
              SizedBox(width: 10),
              Text('输入路径…'),
            ],
          ),
        ),
      ],
      child: ToolbarPill(
        icon: Icons.folder_outlined,
        label: label,
        trailing: true,
        active: path.isNotEmpty,
      ),
    );
  }

  /// Applies the menu choice: an existing project's folder, a freshly picked
  /// folder, a typed path, or 未指定.
  Future<void> _handle(
    BuildContext context,
    String value,
    AppState state,
  ) async {
    if (value == _none) {
      onChanged('');
      return;
    }
    if (value == _current) return;
    if (value.startsWith('p:')) {
      final id = value.substring(2);
      final project = state.projectById(id);
      if (project != null) onChanged(project.sandbox);
      return;
    }
    if (value == _pick) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      try {
        final picked = await FilePicker.getDirectoryPath(
          dialogTitle: '选择项目文件夹',
        );
        if (picked != null && picked.trim().isNotEmpty) onChanged(picked.trim());
      } catch (error) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text('选择文件夹失败：$error'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return;
    }
    if (value == _input) {
      final input = await _askPath(context);
      if (input != null && input.trim().isNotEmpty) onChanged(input.trim());
    }
  }

  /// 手动输入文件夹路径（跨平台可用，作为系统选择器的补充）。
  Future<String?> _askPath(BuildContext context) async {
    final controller = TextEditingController(text: path);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('输入项目文件夹路径'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '例如 /storage/emulated/0/Documents/demo',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }
}

/// Chat panel for one session: header, message list, live stream, input.
///
/// 会话主区的视图（对话 / 产出文件）。资源查看器不新增路由、不新增侧栏
/// Tab（设计文档 §5.2 / P1），只是同一个 `SessionChatPanel` 的另一个视图。
enum _ChatPanelView { chat, files }

/// The panel is addressed by [sessionId] and always mirrors the live instance
/// held by [AppState] — so re-opening a session (including a project session)
/// shows the persisted conversation instead of a stale/empty copy.
class SessionChatPanel extends StatefulWidget {
  const SessionChatPanel({
    super.key,
    required this.sessionId,
    this.onCompressCompleted,
    this.showHeader = true,
    this.mobileLayout = false,
    this.taskId,
    this.onBackToTasks,
  });

  final String sessionId;

  /// Called after "compress session" created a new session (to select it).
  final ValueChanged<String>? onCompressCompleted;

  /// Whether to show the session info / model selector header. Mobile hides it
  /// by default to reclaim vertical space and toggles it from the app bar.
  final bool showHeader;

  /// 移动端布局：模型选择 / 思考开关 / 思考强度从输入栏移到顶部「i」面板里，
  /// 输入栏右侧只保留发送键——窄屏下原本这两组控件会把发送键挤出可视区。
  final bool mobileLayout;

  /// 任务式会话中当前打开的任务项；为空表示普通会话视图（显示整会话消息）。
  ///
  /// 模型可见的历史范围由会话的 isolateTasks 设置决定。
  final String? taskId;

  /// 从任务对话返回任务列表。
  final VoidCallback? onBackToTasks;

  @override
  State<SessionChatPanel> createState() => _SessionChatPanelState();
}

class _SessionChatPanelState extends State<SessionChatPanel> {
  SessionController? _controller;
  final _scroll = ScrollController();

  /// Handle on the input card, so a file dropped anywhere in the chat area is
  /// staged in the same place the picker stages to.
  final _inputKey = GlobalKey<InputAreaState>();
  final _lastUserKey = GlobalKey();
  bool _wasRunning = false;
  bool _autoNaming = false;

  /// 主区视图：对话 ⇄ 产出文件（P1：同一个面板的两个视图，不新增路由）。
  _ChatPanelView _view = _ChatPanelView.chat;

  /// 会话主视窗右侧的资源边栏（保持会话窗的同时浏览产出文件）。
  bool _filesSidebarOpen = false;

  @override
  void initState() {
    super.initState();
    _controller = _build();
    // 第二入口：侧栏「更多操作 → 产出文件」可能在本面板挂载前就发了请求。
    if (_controller?.filesViewRequested == true) {
      _controller!.clearFilesViewRequest();
      _view = _ChatPanelView.files;
    }
    if (widget.taskId != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _maybeStartTask());
    }
    // 顶栏胶囊的计数走缓存：没扫过就后台补扫一次（build 里绝不扫盘）。
    if (_controller?.producedFileCount == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refreshFileCount());
    }
  }

  @override
  void didUpdateWidget(covariant SessionChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切会话复位成对话视图（面板通常带 session.id 的 key 重建，这里是兼容路径）。
    if (widget.sessionId != oldWidget.sessionId) {
      _controller?.clearFilesViewRequest();
      _view = _ChatPanelView.chat;
      _filesSidebarOpen = false;
    }
  }

  /// 本会话所属项目是否允许在资源查看里列出「代码」类文件（默认不看；
  /// 不属于任何项目的会话同样不看）。
  bool _projectShowsCodeFiles(Session session) {
    final projectId = session.projectId;
    if (projectId.isEmpty) return false;
    return context.read<AppState>().projectById(projectId)?.showCodeFiles ??
        false;
  }

  /// 扫一次产出文件数，回填 [SessionController.producedFileCount] 缓存。
  ///
  /// 只看磁盘 stat；扫不出来（无目录 / 不可读）记 0，胶囊只做计数——
  /// 真实错误文案由资源视图的空态给。
  Future<void> _refreshFileCount() async {
    final controller = _controller;
    final session = controller?.session;
    if (controller == null || session == null) return;
    if (session.sandbox.trim().isEmpty) {
      controller.setProducedFileCount(0);
      return;
    }
    final showCodeFiles = _projectShowsCodeFiles(session);
    final scan = await context.read<AppState>().sandboxRepository.scan(
          session.sandbox,
          includeCode: showCodeFiles,
        );
    if (!mounted) return;
    controller.setProducedFileCount(scan.error == null ? scan.files.length : 0);
  }

  /// 打开一个「新任务」（该任务项下还没有 assistant 回复）时，询问用户是否
  /// 立即发送：发送会把任务内容写成该任务的第一条 user 消息并跑一轮。
  Future<void> _maybeStartTask() async {
    final controller = _controller;
    final session = controller?.session;
    final taskId = widget.taskId;
    if (!mounted || controller == null || session == null || taskId == null) {
      return;
    }
    if (controller.isRunning) return;
    final task = session.taskById(taskId);
    // 已完成的任务被锁定：不再提示「立即发送」。
    if (task == null || task.done || session.taskHasReply(taskId)) return;
    final start = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('开始这个任务？'),
        content: Text(
          '该任务还没有回复。立即发送会把任务内容作为第一条 user 消息发出，并开始一轮对话。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('稍后（先看任务）'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('立即发送'),
          ),
        ],
      ),
    );
    if (start != true || !mounted) return;
    await _startTask(controller, task);
  }

  /// Ensures the task content is the task's first `user` message, then runs a
  /// turn with the existing history (the whole session history is sent).
  ///
  /// Seeding lives in the controller so 「自动执行」 uses the exact same rule.
  Future<void> _startTask(SessionController controller, TaskItem task) async {
    // 任务内容命中「清理/删除」字样且 shell 仍是 2 级 → 先红色提级确认。
    final proceed = await _confirmShellEscalationForResend(
      text: '${task.title}\n${task.content}',
      taskId: task.id,
    );
    if (!proceed || !mounted) return;
    if (!await controller.seedTaskMessage(task)) return;
    if (!mounted) return;
    await controller.resend(taskId: task.id);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final live = context.watch<AppState>().sessionById(widget.sessionId);
    final current = _controller?.session;
    // Adopt a refreshed instance (e.g. after reload) unless we are mid-stream:
    // a running turn keeps mutating (and persisting) the instance it started
    // with, so swapping it out mid-run would detach the engine's state.
    if (live != null &&
        !identical(live, current) &&
        !(_controller?.isRunning ?? false)) {
      _controller?.open(live);
      setState(() {});
    }
  }

  SessionController _build() {
    // The controller is owned by AppState (keyed by session id), so it — and
    // the agent turn it drives — survives the panel being swapped out when
    // switching sessions: multiple sessions can run at the same time.
    final controller = context.read<AppState>().controllerFor(widget.sessionId);
    // Captured here (not via `context` in the handler): the engine keeps
    // running — and asking for approval — after this panel is disposed, and a
    // disposed State's `context` can no longer be touched.
    final center = context.read<AppState>().approvalCenter;
    controller.approvalHandler = (tool, arguments, note) =>
        _requestApproval(center, tool, arguments, note);
    controller.onStop = () => center.dropForSession(widget.sessionId);
    controller.addListener(_onChange);
    return controller;
  }

  /// Forwards the engine's approval ask to the global [ApprovalCenter].
  ///
  /// The prompt is deliberately not tied to this panel: switching to another
  /// session disposes the panel, so a per-session dialog would strand — and
  /// silently deny — the background session's approval. The center keeps the
  /// request pending until the user resolves it from the global approval
  /// window, whichever session is visible.
  Future<bool> _requestApproval(
    ApprovalCenter center,
    String tool,
    String arguments,
    String? note,
  ) {
    return center.request(
      sessionId: widget.sessionId,
      sessionTitle: _controller?.session?.title ?? '',
      tool: tool,
      arguments: arguments,
      note: note,
    );
  }

  void _onChange() {
    if (!mounted) return;
    // 「更多操作 → 产出文件」的一次性请求（面板已挂载时走这里）。
    if (_controller?.filesViewRequested == true) {
      _controller!.clearFilesViewRequest();
      _view = _ChatPanelView.files;
    }
    setState(() {});
    final running = _controller?.isRunning ?? false;
    // When the stream ends, the assistant message switches from plain streaming
    // text to full markdown — whose layout (code highlighting, wrapping) settles
    // over the next frames. Re-pin to the bottom across those frames so the view
    // stays on the freshly finished reply.
    _scheduleScrollToBottom(settle: _wasRunning && !running);
    // 第一轮对话结束时，若标题仍为空则由会话模型自动命名。
    if (_wasRunning && !running) _maybeAutoName();
    _wasRunning = running;
  }

  /// Titles a still-untitled session from its first turn on the session's own
  /// model (one attempt per turn end; a failed attempt is retried later).
  Future<void> _maybeAutoName() async {
    if (_autoNaming || !mounted) return;
    final session = _controller?.session;
    if (session == null || session.title.trim().isNotEmpty) return;
    _autoNaming = true;
    final state = context.read<AppState>();
    try {
      await state.autoNameFirstTurn(session.id);
    } catch (_) {
      _autoNaming = false;
    }
  }

  void _scheduleScrollToBottom({bool settle = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    if (!settle) return;
    // Once the stream ends, re-pin to the bottom across the following frames so
    // the markdown layout (code highlighting, wrapping) settling doesn't leave
    // the view stranded above the reply.
    for (final ms in const [80, 200, 400, 700]) {
      Future<void>.delayed(Duration(milliseconds: ms), () {
        if (mounted) _scrollToBottom();
      });
    }
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
    );
  }

  /// Guards a scroll action: message text (markdown) must be fully laid out
  /// first. If it is still loading (or a turn is streaming), tells the user to
  /// wait and retry instead of scrolling to a stale position.
  Future<void> _guardedScroll(Future<void> Function() action) async {
    if (!_scroll.hasClients) return;
    if ((_controller?.isRunning ?? false) || !await _contentSettled()) {
      _notifyNotReady();
      return;
    }
    await action();
  }

  /// Waits until the list's extent stops changing across a couple of frames —
  /// i.e. asynchronous rendering (markdown, code highlighting, images) is done.
  Future<bool> _contentSettled() async {
    double? previous;
    var stableFrames = 0;
    for (var i = 0; i < 10; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return false;
      final current = _scroll.position.maxScrollExtent;
      if (previous != null && (current - previous).abs() < 0.5) {
        if (++stableFrames >= 2) return true;
      } else {
        stableFrames = 0;
      }
      previous = current;
    }
    return false;
  }

  void _notifyNotReady() {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('消息内容仍在加载渲染中，请稍候完成后再操作一次'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Returns the viewport to the top of the most recent user message, so the
  /// reply is read from its start.
  ///
  /// The message list is lazy, so on a re-opened session the target may not be
  /// built yet: snap to the bottom first (laying out the tail items), then walk
  /// upward until it appears, and finally align its top to the viewport top.
  Future<void> _scrollToLastUser() async {
    if (!_scroll.hasClients) return;
    // A freshly-opened list may not have resolved its metrics yet; without this
    // `maxScrollExtent` reads 0 and the snap below becomes a no-op.
    for (var i = 0;
        i < 4 && _scroll.hasClients && _scroll.position.viewportDimension == 0;
        i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!_scroll.hasClients) return;

    var box = _lastUserBox();
    if (box == null) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      await WidgetsBinding.instance.endOfFrame;
      box = _lastUserBox();
    }
    if (box == null) {
      final step = _scroll.position.viewportDimension * 0.8;
      var offset = _scroll.position.pixels;
      while (box == null && offset > 0 && mounted) {
        offset = (offset - step).clamp(0.0, _scroll.position.maxScrollExtent);
        _scroll.jumpTo(offset);
        await WidgetsBinding.instance.endOfFrame;
        box = _lastUserBox();
      }
    }
    if (box == null) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final target = viewport
        .getOffsetToReveal(box, 0.0)
        .offset
        .clamp(0.0, _scroll.position.maxScrollExtent);
    await _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  /// 本轮起始 user 消息的发送时间：从 [globalIndex] 往前找最近一条 user。
  /// 找不到（旧存档 / 会话以 assistant 开头）→ `null`，此时不显示耗时。
  DateTime? _turnUserAt(List<SessionMessage> messages, int globalIndex) {
    for (var i = globalIndex - 1; i >= 0; i--) {
      final message = messages[i];
      if (message.role == MessageRole.user) return message.sentAt;
    }
    return null;
  }

  RenderBox? _lastUserBox() {
    final box = _lastUserKey.currentContext?.findRenderObject();
    return (box is RenderBox && box.hasSize) ? box : null;
  }

  @override
  void dispose() {
    // The controller belongs to AppState and outlives this panel — only the
    // listener is removed here so a background turn keeps running after the
    // user switches to another session.
    _controller?.removeListener(_onChange);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final session = controller?.session;
    if (controller == null || session == null) {
      return const Center(child: Text('会话不存在'));
    }
    final history = widget.taskId == null
        ? session.messages
        : session.taskHistory(widget.taskId);
    final messages = chatRows(
      history is List<SessionMessage> ? history : history.toList(growable: false),
    );
    final lastUserIndex = SessionOps.lastUserIndex(session, onlyTaskId: widget.taskId);
    // 同一会话串行执行：只有本视图所属任务在运行时才显示流式区。
    final live = controller.isRunning && controller.runningTaskId == widget.taskId;
    // 任务勾了「完成」→ 锁定发送（需求二）。取消勾选即恢复。
    final taskDone = widget.taskId != null && (session.taskById(widget.taskId)?.done ?? false);
    // 「代码」类文件是否在资源查看里列出（项目配置，默认不看）。
    final showCodeFiles = _projectShowsCodeFiles(session);

    // 从文件管理器把文件拖到对话主区 → 交给输入卡暂存（与「附件」按钮同一条路径）。
    return FileDropZone(
      onFiles: (paths) => _inputKey.currentState?.stagePaths(paths),
      child: Column(
        children: [
          if (widget.taskId != null) ...[
            TaskChatHeader(
              session: session,
              taskId: widget.taskId!,
              running: controller.isRunning,
              onBack: widget.onBackToTasks,
            ),
            const Divider(height: 1),
          ],
          if (widget.showHeader) ...[
            _Header(
              controller: controller,
              showControls: widget.mobileLayout,
              // 移动端：标题在 AppBar 里、「资源」按钮也在 AppBar 上（i 图标右侧），
              // 信息区不再重复这两项。
              showTitleRow: !widget.mobileLayout,
              onShowFiles: () => setState(() => _view = _ChatPanelView.files),
              onToggleFilesSidebar: widget.mobileLayout
                  ? null
                  : () => setState(() => _filesSidebarOpen = !_filesSidebarOpen),
              filesSidebarOpen: _filesSidebarOpen,
            ),
            const Divider(height: 1),
          ],
          if (_view == _ChatPanelView.files)
            Expanded(
              child: SessionFilesView(
                key: ValueKey('files-${session.id}'),
                sandbox: session.sandbox,
                showCodeFiles: showCodeFiles,
                onBack: () => setState(() => _view = _ChatPanelView.chat),
                // 引用到对话：走输入卡已有的暂存通道（不变量 26/27，不复制）。
                onStage: (path) => _inputKey.currentState?.stagePaths([path]),
                onCountChanged: controller.setProducedFileCount,
              ),
            )
          else
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final chat = Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 800),
                      child: ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                        itemCount: messages.length + (live ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index >= messages.length) {
                            return _LiveStream(controller: controller);
                          }
                          Widget bubble(SessionMessage message) {
                            final globalIndex = session.messages.indexOf(message);
                            final isLastUser = globalIndex == lastUserIndex;
                            // assistant 卡的「本轮耗时」= 接收时间 − 本轮起始 user 的发送时间。
                            final turnUserAt = message.role == MessageRole.assistant
                                ? _turnUserAt(session.messages, globalIndex)
                                : null;
                            return Padding(
                              key: isLastUser ? _lastUserKey : null,
                              padding: const EdgeInsets.only(bottom: 16),
                              child: MessageBubble(
                                projectRoot:
                                    context
                                        .read<AppState>()
                                        .projectById(session.projectId)
                                        ?.sandbox ??
                                    session.sandbox,
                                message: message,
                                isLastUser: isLastUser,
                                turnUserAt: turnUserAt,
                                onEdit: () => _editLastUser(context, session),
                                onDelete: () async {
                                  final shared = widget.taskId != null && message.taskId == null;
                                  final ok = await confirmDelete(
                                    context,
                                    shared ? '所有任务共用的这条预置消息' : '这条消息',
                                  );
                                  if (!ok) return;
                                  SessionOps.deleteMessage(session, globalIndex);
                                  await controller.save();
                                  if (mounted) setState(() {});
                                },
                              ),
                            );
                          }

                          final row = messages[index];
                          if (row.length > 1) {
                            return ExecutionSummary(
                              key: ObjectKey(row.first),
                              messages: row,
                              bubble: bubble,
                            );
                          }
                          return bubble(row.single);
                        },
                      ),
                    ),
                  );
                  // 资源边栏：宽屏才挂（太窄时让位给对话，不挤成两条缝）。
                  final showSidebar =
                      _filesSidebarOpen && constraints.maxWidth >= kFilesSidebarMinPanelWidth;
                  if (!showSidebar) return chat;
                  final sidebarWidth = (constraints.maxWidth * kFilesSidebarWidthFactor).clamp(
                    kFilesSidebarMinWidth,
                    kFilesSidebarMaxWidth,
                  );
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: chat),
                      const VerticalDivider(width: 1),
                      SizedBox(
                        width: sidebarWidth,
                        child: SessionFilesView(
                          key: ValueKey('files-sidebar-${session.id}'),
                          sandbox: session.sandbox,
                          showCodeFiles: showCodeFiles,
                          embedded: true,
                          onBack: () => setState(() => _filesSidebarOpen = false),
                          onStage: (path) => _inputKey.currentState?.stagePaths([path]),
                          onCountChanged: controller.setProducedFileCount,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          if (controller.error != null || controller.notice != null)
            _StatusBar(
              text: controller.error ?? controller.notice!,
              isError: controller.error != null,
              // A broken turn can be resumed: `resend()` replays the history,
              // which already contains the salvaged (incomplete) answer, so the
              // model continues from where it stopped instead of starting over.
              // 任务已完成时不提供（否则绕过发送锁）。
              onRetry: controller.error != null && !controller.isRunning && !taskDone
                  ? () async {
                      // 重发的还是那轮对话：同样要先过清理/删除的提级确认。
                      if (!await _confirmShellEscalationForResend()) return;
                      await _controller?.resend(taskId: widget.taskId);
                    }
                  : null,
            ),
          // 缺密钥 / 配置不全时的「去配置」失败卡（只在本会话真的选了相关工具时出现）。
          SessionExtensionsNotice(session: session),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 880),
                child: InputArea(
                  key: _inputKey,
                  skillsRoot:
                      session.toolCallsLimit != 0 &&
                          controller.activeProvider.specFor(session.model)?.toolCall != false
                      ? context.read<AppState>().paths.skillsDir
                      : null,
                  enabledSkills: session.skills,
                  running: controller.isRunning,
                  // 任务勾了「完成」→ 锁定发送；取消勾选立即恢复。
                  sendLocked: taskDone,
                  // 输入栏「扩展 n」胶囊（本会话启用的扩展 + 会话级临时停用）。
                  afterMode: SessionExtensionsPill(session: session),
                  lockedHint: taskDone ? '任务已完成：取消「完成」后才能继续发送' : null,
                  onSend: (text, attachments) async {
                    if (taskDone) return false;
                    // 清理/删除类任务且 shell 未登记命令还是 2 级 → 先红色警告；
                    // 点「取消」则不发送（草稿保留在输入框）。
                    final proceed = await confirmShellEscalationIfNeeded(
                      context,
                      text: text,
                      config: context.read<AppState>().config,
                    );
                    if (!proceed || !mounted) return false;
                    controller.send(text, attachments: attachments, taskId: widget.taskId);
                    return true;
                  },
                  onStop: controller.stop,
                  mode: session.mode,
                  onModeChanged: (value) => controller.setMode(value),
                  maxAttachmentBytes: context.watch<AppState>().config.maxAttachmentBytes,
                  maxFileAttachmentBytes: context.watch<AppState>().config.maxFileAttachmentBytes,
                  webSearchAvailable: session.tools.contains('web_search'),
                  webSearchEnabled: session.webSearchEnabled,
                  onWebSearchChanged: (value) => controller.setWebSearch(value),
                  onCompress: _compressSession,
                  onScrollToRecent: () => _guardedScroll(_scrollToLastUser),
                  onScrollToBottom: () => _guardedScroll(() async => _scrollToBottom()),
                  trailing: widget.mobileLayout
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _ModelSelector(controller: controller),
                            const SizedBox(width: 6),
                            _ReasoningControls(controller: controller),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Compress flow: pick/enter a prompt, call the LLM, create a new session
  /// with the compressed context as the first user/assistant pair.
  Future<void> _compressSession() async {
    final controller = _controller;
    final session = controller?.session;
    if (controller == null || session == null || controller.isRunning) return;
    final prompt = await showCompressDialog(context, session);
    if (prompt == null || !mounted) return;
    final state = context.read<AppState>();
    final cancel = llm.CancelToken();
    final progress = ValueNotifier<String>('');
    var dialogVisible = true;
    var progressDead = false;
    // Show a progress dialog streaming the compressed text so the user can
    // follow (and cancel) the compression work. The notifier is disposed only
    // once the route is gone — disposing while the dialog is still on screen
    // would break its listener and abort the rest of the flow.
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _CompressProgressDialog(
          progress: progress,
          onCancel: () {
            cancel.cancel();
            Navigator.of(dialogContext).pop();
          },
        ),
      ).whenComplete(() {
        dialogVisible = false;
        progressDead = true;
        progress.dispose();
      }),
    );
    // Live partial text from the compressor stream, shown in the dialog.
    try {
      final created = await state.compressSession(
        session.id,
        prompt,
        onProgress: (text) {
          if (!progressDead) progress.value = text;
        },
        cancel: cancel,
      );
      await state.refreshSessions();
      if (dialogVisible && mounted) Navigator.of(context).pop();
      if (!mounted) return;
      widget.onCompressCompleted?.call(created.id);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已创建并保存压缩会话「${created.title}」')),
      );
    } catch (error) {
      if (dialogVisible && mounted) Navigator.of(context).pop();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(cancel.isCancelled ? '已取消压缩' : '压缩失败：$error')),
      );
    }
  }

  /// 重发前的 shell 提级确认（重试 / 编辑后重发 / 任务「立即发送」共用）。
  ///
  /// 判定文本：显式传入的 [text]（编辑后的新内容、任务内容）优先，否则取本轮
  /// 范围内的最后一条 user 消息。返回 false = 用户在红色提级框里取消，**不得重发**。
  Future<bool> _confirmShellEscalationForResend({String? text, String? taskId}) async {
    var probe = text;
    if (probe == null) {
      final session = _controller?.session;
      if (session != null) {
        final index =
            SessionOps.lastUserIndex(session, onlyTaskId: taskId ?? widget.taskId);
        if (index >= 0) probe = session.messages[index].content;
      }
    }
    return confirmShellEscalationIfNeeded(
      context,
      text: probe,
      config: context.read<AppState>().config,
    );
  }

  Future<void> _editLastUser(BuildContext context, Session session) async {
    final index = SessionOps.lastUserIndex(session, onlyTaskId: widget.taskId);
    if (index < 0) return;
    final controller = TextEditingController(text: session.messages[index].content ?? '');
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编辑最近一次用户消息（将重发）'),
        content: SizedBox(
          width: 520,
          child: TextField(controller: controller, maxLines: 8, minLines: 3),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存并重发'),
          ),
        ],
      ),
    );
    if (text == null) return;
    // 编辑后的内容命中「清理/删除」字样且 shell 仍是 2 级 → 先红色提级确认。
    final proceed = await _confirmShellEscalationForResend(
      text: text,
      taskId: widget.taskId,
    );
    if (!proceed || !mounted) return;
    if (SessionOps.editLastUser(session, text, onlyTaskId: widget.taskId)) {
      await _controller?.resend(taskId: widget.taskId);
      setState(() {});
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.controller,
    this.showControls = false,
    this.showTitleRow = true,
    this.onShowFiles,
    this.onToggleFilesSidebar,
    this.filesSidebarOpen = false,
  });

  final SessionController controller;

  /// 移动端布局：模型选择与思考开关并入本面板（输入栏没有横向空间）。
  final bool showControls;

  /// 第一行（会话标题 + 「资源 n」胶囊 + 资源边栏开关）。
  /// 移动端标题在 AppBar、入口在 AppBar 上，这里关掉。
  final bool showTitleRow;

  /// 切到资源视图；为空时不渲染入口胶囊（单测直接挂 `_Header` 的场景）。
  final VoidCallback? onShowFiles;

  /// 开关右侧的资源边栏；为空（移动端）时不渲染开关。
  final VoidCallback? onToggleFilesSidebar;

  /// 资源边栏当前是否展开。
  final bool filesSidebarOpen;

  @override
  Widget build(BuildContext context) {
    final session = controller.session!;
    final usage = controller.cumulativeUsage;
    final contextWindow = controller.activeProvider.contextWindowFor(session.model);
    final contextTokens = controller.contextTokens;
    // 累计耗时 = 已落盘的各轮之和 + 正在生成的这一轮（未落盘部分）。
    final totalDuration = session.totalAssistantDuration + controller.liveRoundElapsed;
    final ratio = (contextWindow != null && contextWindow > 0 && contextTokens != null)
        ? (contextTokens / contextWindow).clamp(0.0, 1.0)
        : null;
    final stats = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        UsageBadge(
          usage: usage,
          contextTokens: contextTokens,
          duration: totalDuration.inSeconds > 0 ? totalDuration : null,
        ),
        const SizedBox(width: 12),
        _ShellLevelIcon(
          baseLevel: controller.effectiveShellBaseLevel,
          escalated: controller.shellEscalatedThisTurn,
        ),
        const SizedBox(width: 4),
        Text(
          '工具 ${session.toolCalls}/${session.toolCallsLimit == 0 ? '禁用' : session.toolCallsLimit}',
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
    );
    final showControls = this.showControls;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showTitleRow) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    sessionDisplayTitle(session, context.watch<AppState>(), breadcrumb: true),
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                MenuAnchor(
                  builder: (context, menu, _) => TextButton.icon(
                    key: const Key('session-usage'),
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    icon: ratio == null
                        ? const Icon(Icons.insights, size: 18)
                        : SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(
                              value: ratio,
                              strokeWidth: 3,
                              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                            ),
                          ),
                    label: Text(ratio == null ? '统计' : '${(ratio * 100).round()}%'),
                  ),
                  menuChildren: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('会话统计', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 8),
                          if (ratio != null) Text('上下文 $contextTokens / $contextWindow'),
                          SingleChildScrollView(scrollDirection: Axis.horizontal, child: stats),
                        ],
                      ),
                    ),
                  ],
                ),
                // 「资源 n」胶囊：常驻（n=0 不带数字），计数只读缓存、绝不扫盘。
                if (onShowFiles != null) _FilesPill(controller: controller, onTap: onShowFiles!),
                // 资源边栏开关（排在「资源」胶囊右侧）：保持会话窗的同时浏览产出文件。
                if (onToggleFilesSidebar != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: _FilesSidebarToggle(
                      open: filesSidebarOpen,
                      onTap: onToggleFilesSidebar!,
                    ),
                  ),
              ],
            ),
          ],
          if (!showTitleRow) SingleChildScrollView(scrollDirection: Axis.horizontal, child: stats),
          if (!showTitleRow && ratio != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: ratio, minHeight: 4),
            ),
          ],
          // 移动端：模型选择 / 思考开关 / 思考强度放在这里，输入栏只留发送。
          if (showControls) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ModelSelector(controller: controller),
                _ReasoningControls(controller: controller),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 「未登记 shell 命令」的审批等级标识：2 级 = `gpp_maybe`，3 级 = `gpp_good`。
///
/// 显示的是**会话本轮实际生效**的等级（`SessionController.effectiveShellBaseLevel`）：
/// 在红色提级框里点「确认并发送」后，本轮立刻变成 3 级对应的图标，本轮结束
/// （用户又能发送新消息时）自动回到 2 级。悬停（移动端长按）给出说明。
/// 顶栏第一行右侧的「资源 n」入口胶囊（设计文档 §5.1）。
///
/// 常驻：`n == 0` 只显示「资源」（空态也要有门）；计数读
/// [SessionController.producedFileCount] 缓存，本 widget 不碰文件系统。
class _FilesPill extends StatelessWidget {
  const _FilesPill({required this.controller, required this.onTap});

  final SessionController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = controller.producedFileCount ?? 0;
    final session = controller.session;
    return Tooltip(
      message: '本会话的产出文件（$count 个）· '
          '${session?.sandbox.isEmpty ?? true ? '未设工作目录' : session!.sandbox}',
      child: Material(
        key: const Key('chat-files-toggle'),
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 26,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.folder_outlined,
                      size: 14, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Text('资源',
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: theme.colorScheme.onSurface)),
                  if (count > 0) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏第一行右侧的资源边栏开关（与「资源 n」胶囊并排）。
///
/// 展开后会话主区右侧多一列资源浏览器（[SessionFilesView] 的 `embedded` 模式），
/// 对话仍是主区域，可以边聊边看产出文件。
class _FilesSidebarToggle extends StatelessWidget {
  const _FilesSidebarToggle({required this.open, required this.onTap});

  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = open
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurfaceVariant;
    return Tooltip(
      message: open ? '收起资源边栏' : '资源边栏：保持会话窗的同时浏览产出文件',
      child: Material(
        key: const Key('chat-files-sidebar-toggle'),
        color: open
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 26,
            width: 32,
            child: Icon(
              open ? Icons.view_sidebar : Icons.view_sidebar_outlined,
              size: 15,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShellLevelIcon extends StatelessWidget {
  const _ShellLevelIcon({required this.baseLevel, this.escalated = false});

  /// 当前生效的等级（2 或 3）。
  final int baseLevel;

  /// 是否本轮因「清理/删除」类任务临时提级。
  final bool escalated;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final high = baseLevel >= 3;
    return Tooltip(
      message: high
          ? (escalated
              ? '本轮已临时提到 3 级：shell 未登记命令按 3 级审批'
                  '（「清理 / 删除 文件 / 文件夹 / 目录 / 邮件 / 邮箱」类任务）。\n'
                  '本轮结束后自动回到 2 级。'
              : 'shell 未登记命令：3 级（总是审批，托管模式也不例外）。\n'
                  '可在「工具管理 → shell ⓘ」改为 2 级。')
          : 'shell 未登记命令：2 级（普通/自动模式需审批，托管模式自动执行）。\n'
              '「清理 / 删除 文件 / 文件夹 / 目录 / 邮件 / 邮箱」类任务的这一轮会临时'
              '提到 3 级，本轮结束后回到 2 级。\n'
              '可在「工具管理 → shell ⓘ」改为 3 级。',
      child: Icon(
        high ? Icons.gpp_good : Icons.gpp_maybe,
        size: 14,
        color: theme.colorScheme.onSurfaceVariant,
        semanticLabel: 'shell 未登记命令 $baseLevel 级',
      ),
    );
  }
}

class _ModelSelector extends StatelessWidget {
  const _ModelSelector({required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    final session = controller.session!;
    return ModelPicker(
      provider: controller.activeProvider,
      model: session.model,
      onChanged: controller.setModel,
    );
  }
}

/// 思考开关 + 思考强度：与模型选择并排，改动后写回会话文件
/// （`meta/params/thinking` 与 `meta/params/reasoning_effort`）。
///
/// 两个控件都做成紧凑的图标按钮：桌面端它们位于输入区工具栏右侧，移动端则
/// 移到顶部「i」信息面板里（窄屏工具栏放不下，会把发送键挤出可视区）。
class _ReasoningControls extends StatelessWidget {
  const _ReasoningControls({required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    // 服务配置（「同步思考强度」的档位）存在 AppState 里：订阅一下，同步完就
    // 立刻换菜单，而不是等父级因为别的原因重建。
    context.watch<AppState>();
    final session = controller.session;
    if (session == null) return const SizedBox.shrink();
    final params = session.params;
    final efforts = _effortOptions(session);
    final effort = params.reasoningEffort ?? '';
    return ReasoningToggles(
      thinking: params.thinking,
      onThinkingChanged: controller.setThinking,
      effort: effort,
      effortOptions: efforts,
      onEffortChanged: controller.setReasoningEffort,
      effortTooltip: '思考强度：${effort.isEmpty ? '默认（不传入）' : effort}'
          ' · 最大输出tokens：${_maxTokensLabel(session)}',
    );
  }

  /// 思考强度选项：服务开启「同步思考强度」且有同步值时用同步档位，否则用
  /// 会话模板 `reasoning_effort` 的全部候选值（见 [reasoningEffortOptionsFor]）。
  List<String> _effortOptions(Session session) =>
      reasoningEffortOptionsFor(controller.activeProvider, session.model);

  /// 当前会话生效的输出上限：会话（模板）里显式指定的值优先，否则用模型
  /// 服务的配置（可按思考档位取值）。`null` = 不限制。
  String _maxTokensLabel(Session session) {
    final value = session.params.maxTokens ??
        controller.activeProvider.maxOutputTokensFor(session.params.reasoningEffort);
    return value == null ? '不限制' : '$value';
  }
}


class _LiveStream extends StatelessWidget {
  const _LiveStream({required this.controller});

  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    final reasoning = controller.streamReasoning;
    final content = controller.streamContent;
    final calls = controller.liveToolCalls;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (reasoning.isNotEmpty)
            ThinkingBlock(text: reasoning, streaming: true, initiallyExpanded: true),
          if (calls.isNotEmpty) ToolCallBlock(calls: calls),
          if (content.isNotEmpty)
            DefaultTextStyle(
              style: Theme.of(context).textTheme.bodyMedium!,
              child: Text(content),
            ),
          if (reasoning.isEmpty && content.isEmpty && calls.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          // L4: while the app is in the background the system may freeze/kill
          // the process, so warn instead of letting the user wonder why the
          // answer stopped.
          ListenableBuilder(
            listenable: AppActivity.instance,
            builder: (context, _) => AppActivity.instance.isActive
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.battery_alert_outlined,
                          size: 14,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '应用在后台：系统可能中断本次生成，回前台后请留意底部的状态条',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.text, required this.isError, this.onRetry});

  final String text;
  final bool isError;

  /// Shown as a「继续生成」button — resumes the interrupted turn.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color =
        isError ? theme.colorScheme.onErrorContainer : theme.colorScheme.onSurfaceVariant;
    return Container(
      width: double.infinity,
      color: isError
          ? theme.colorScheme.errorContainer
          : theme.colorScheme.secondaryContainer.withValues(alpha: 0.4),
      padding: EdgeInsets.fromLTRB(16, onRetry == null ? 8 : 4, 16, onRetry == null ? 8 : 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
          if (onRetry != null)
            TextButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('继续生成'),
              style: TextButton.styleFrom(
                foregroundColor: color,
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
    );
  }
}

T? _firstWhereOrNull<T>(Iterable<T> items, bool Function(T item) test) {
  for (final item in items) {
    if (test(item)) return item;
  }
  return null;
}

/// Non-dismissible progress dialog shown while a session is being compressed.
/// Streams the partial compressed text so the user can follow the work, with a
/// cancel button that aborts the underlying LLM request.
class _CompressProgressDialog extends StatelessWidget {
  const _CompressProgressDialog({required this.progress, required this.onCancel});

  final ValueNotifier<String> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          const Text('正在压缩会话…'),
        ],
      ),
      content: SizedBox(
        width: 480,
        height: 260,
        child: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (context, text, _) {
            if (text.isEmpty) {
              return const Center(child: Text('正在生成压缩摘要…'));
            }
            return SingleChildScrollView(
              child: SelectableText(text),
            );
          },
        ),
      ),
      actions: [
        TextButton(onPressed: onCancel, child: const Text('取消')),
      ],
    );
  }
}

/// Global tool-approval window: a list column of every pending request (from
/// all sessions) beside a detail pane for the selected one.
///
/// The dialog watches [ApprovalCenter], so requests that arrive while it is
/// open are appended to the list, and it auto-closes once the queue drains.
class _ApprovalDialog extends StatefulWidget {
  const _ApprovalDialog({this.onDismissed});

  /// Called when the user picks 稍后处理, before the window closes, so the
  /// page can suppress auto-reopen until the next new request arrives.
  final VoidCallback? onDismissed;

  @override
  State<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends State<_ApprovalDialog> {
  late final ApprovalCenter _center;
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _center = context.read<AppState>().approvalCenter;
    _center.addListener(_onCenterChanged);
    _selectedId = _center.pending.isNotEmpty ? _center.pending.first.id : null;
  }

  void _onCenterChanged() {
    if (!mounted) return;
    setState(() {
      final pending = _center.pending;
      if (pending.isEmpty) {
        // Everything resolved — nothing left to review.
        _selectedId = null;
        Navigator.of(context).pop();
        return;
      }
      // Keep a valid selection: follow the selected request out, else fall
      // back to the oldest pending one.
      if (_selectedId == null || !pending.any((r) => r.id == _selectedId)) {
        _selectedId = pending.first.id;
      }
    });
  }

  @override
  void dispose() {
    _center.removeListener(_onCenterChanged);
    super.dispose();
  }

  ApprovalRequest? get _selected {
    final id = _selectedId;
    if (id == null) return null;
    for (final r in _center.pending) {
      if (r.id == id) return r;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = _center.pending;
    final selected = _selected;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.fact_check_outlined, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text('工具审批（${pending.length} 项待处理）'),
        ],
      ),
      content: SizedBox(
        // Upper bounds only: parents tighten these on small screens, and the
        // LayoutBuilder below adapts the list/detail layout to the width.
        width: 640,
        height: 380,
        child: pending.isEmpty
            ? const Center(child: Text('暂无待处理的审批'))
            : LayoutBuilder(
                builder: (context, constraints) {
                  final narrow = constraints.maxWidth < 560;
                  final list = _ApprovalList(
                    requests: pending,
                    selectedId: _selectedId,
                    onSelect: (id) => setState(() => _selectedId = id),
                  );
                  final detail = selected == null
                      ? const Center(child: Text('从列表中选择一项审批'))
                      : _ApprovalDetail(
                          request: selected,
                          onResolve: (approved) => _center.resolve(selected.id, approved),
                        );
                  if (narrow) {
                    return Column(
                      children: [
                        SizedBox(height: 150, child: list),
                        const Divider(height: 1),
                        Expanded(child: detail),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      SizedBox(width: 240, child: list),
                      const VerticalDivider(width: 1),
                      Expanded(child: detail),
                    ],
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.onDismissed?.call();
            Navigator.of(context).pop();
          },
          child: const Text('稍后处理'),
        ),
      ],
    );
  }
}

/// The list column: one row per pending approval, showing which session it
/// came from, the tool, and when it was asked.
class _ApprovalList extends StatelessWidget {
  const _ApprovalList({
    required this.requests,
    required this.selectedId,
    required this.onSelect,
  });

  final List<ApprovalRequest> requests;
  final String? selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView.separated(
      itemCount: requests.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final req = requests[index];
        final selected = req.id == selectedId;
        return ListTile(
          dense: true,
          selected: selected,
          leading: Icon(
            Icons.handyman_outlined,
            size: 18,
            color: selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
          ),
          title: Text(
            req.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium,
          ),
          subtitle: Text(
            '${req.tool} · ${_formatTime(req.createdAt)}',
            style: theme.textTheme.bodySmall,
          ),
          onTap: () => onSelect(req.id),
        );
      },
    );
  }

  static String _formatTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

/// Detail pane for the selected approval: why it was asked, the arguments,
/// and the allow/deny actions.
class _ApprovalDetail extends StatelessWidget {
  const _ApprovalDetail({required this.request, required this.onResolve});

  final ApprovalRequest request;
  final ValueChanged<bool> onResolve;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('允许执行工具「${request.tool}」？', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text('来自会话：${request.displayTitle}', style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        if (request.note != null && request.note!.isNotEmpty) ...[
          Text(
            request.note!,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(6),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                request.arguments.isEmpty ? '(无参数)' : request.arguments,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallback,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => onResolve(false),
              child: const Text('拒绝'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => onResolve(true),
              child: const Text('允许'),
            ),
          ],
        ),
      ],
    );
  }
}
