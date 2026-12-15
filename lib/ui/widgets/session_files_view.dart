import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/sandbox_repository.dart';
import '../../models/sandbox_file.dart';
import '../../state/app_state.dart';
import '../theme/app_fonts.dart';
import '../../util/editor_launcher.dart';
import 'file_preview_stage.dart';
import 'tag_filter_chip.dart';

// --------------------------------------------------------------- 尺寸规格
// 取自 docs/mockups/resource_viewer.html 画板⑥，别在 build 里散落数字。

/// 左导航成栏的最小宽度；低于它改为顶部类型 chips 行。
const double kFilesNavMinWidth = 1200;

/// 右预览栏成栏的最小宽度；低于它去掉预览栏（点条目进覆盖层）。
const double kFilesPreviewMinWidth = 1000;

const double kFilesNavWidth = 184;
const double kFilesPreviewWidth = 380;
const double kFilesPreviewNarrowWidth = 300;
const double kFilesRailWidth = 40;
const double kFilesBackBarHeight = 38;
const double kFilesToolbarHeight = 44;
const double kFilesGridThumbHeight = 92;
const double kFilesGridCellWidth = 132;
const double kFilesGridGap = 10;
const double kFilesListRowHeight = 38;
const double kFilesListHeaderHeight = 28;
const double kFilesTypeChipRowHeight = 40;

/// 工具条收成紧凑样式（图标按钮 + 单位切换键）的宽度阈值。
const double kFilesToolbarCompactWidth = 560;

/// 会话主视窗右侧「资源边栏」：主区宽度低于 [kFilesSidebarMinPanelWidth]
/// 时不挂边栏（让位给对话）；否则宽 = 主区宽 × [kFilesSidebarWidthFactor]，
/// 夹在 [kFilesSidebarMinWidth] 与 [kFilesSidebarMaxWidth] 之间。
const double kFilesSidebarMinPanelWidth = 640;
const double kFilesSidebarWidthFactor = 0.32;
const double kFilesSidebarMinWidth = 260;
const double kFilesSidebarMaxWidth = 340;

/// 预览覆盖层在桌面端是**居中弹窗**：尺寸上限与距窗口边缘的最小留白。
const double kFilesOverlayMaxWidth = 1240;
const double kFilesOverlayMaxHeight = 900;
const double kFilesOverlayDialogMargin = 48;

/// 窗口小于这两值时不做弹窗（弹窗会挤得没法看），退回整屏覆盖层。
const double kFilesOverlayDialogMinWidth = 760;
const double kFilesOverlayDialogMinHeight = 520;

/// 预览栏收起状态的持久化键。
const String kFilesPreviewCollapsedKey = 'files_preview_collapsed';

/// 中栏视图模式。
enum FilesViewMode { grid, list }

/// 会话 sandbox 的产出文件浏览器（对话 ⇄ 资源里的「资源」视图）。
///
/// 只读：一期不提供删除 / 重命名 / 移动 / 新建（P5）。所有磁盘访问都走
/// [SandboxRepository]（不变量 2），扫描在 `initState` 之后的帧里异步跑，
/// **绝不在 build 里扫盘**。
class SessionFilesView extends StatefulWidget {
  const SessionFilesView({
    super.key,
    required this.sandbox,
    required this.onBack,
    required this.onStage,
    this.onCountChanged,
    this.embedded = false,
    this.showCodeFiles = false,
  });

  /// 会话工作目录（绝对路径）。
  final String sandbox;

  /// ‹ 返回对话。
  final VoidCallback onBack;

  /// 引用到对话（走 `InputAreaState.stagePaths`，不复制文件）。
  final ValueChanged<String> onStage;

  /// 扫描完成后回报条目数（顶栏胶囊的缓存计数）。
  final ValueChanged<int>? onCountChanged;

  /// 边栏模式（会话主视窗右侧）：头栏不显示「返回对话」，换成标题 + 收起键；
  /// 条目单击直接进预览弹窗（没有预览栏）。
  final bool embedded;

  /// 是否列出「代码」类文件（`SandboxFileKind.code`）。默认 **不看**，
  /// 由项目配置（`Project.showCodeFiles`）控制。
  final bool showCodeFiles;

  @override
  State<SessionFilesView> createState() => _SessionFilesViewState();
}

class _SessionFilesViewState extends State<SessionFilesView> {
  final _search = TextEditingController();

  /// 顶部类别 chips 行的横向滚动（滚轮 / 拖动都能滚）。
  final _chipsScroll = ScrollController();

  SandboxScan? _scan;
  bool _loading = true;
  bool _includeAttachments = false;

  String _query = '';
  SandboxFileKind? _kindFilter;
  String? _dirFilter;
  SandboxFileGroupBy _groupBy = SandboxFileGroupBy.kind;
  SandboxFileSortBy _sortBy = SandboxFileSortBy.modified;
  bool _sortAscending = false;
  FilesViewMode _mode = FilesViewMode.grid;

  SandboxFile? _selected;
  bool _previewCollapsed = false;

  /// 预览栏图片舞台的缩放（覆盖层自带一个，互不影响）。
  final _zoom = TransformationController();

  @override
  void initState() {
    super.initState();
    _loadCollapsed();
    // 扫描是真实 I/O，放到首帧之后：build 里绝不碰文件系统。
    WidgetsBinding.instance.addPostFrameCallback((_) => _rescan());
  }

  @override
  void didUpdateWidget(covariant SessionFilesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showCodeFiles != oldWidget.showCodeFiles ||
        widget.sandbox != oldWidget.sandbox) {
      if (!widget.showCodeFiles && _kindFilter == SandboxFileKind.code) {
        _kindFilter = null;
      }
      // 真实 I/O 不在 build 里跑：帧后重扫（项目配置改了立即生效）。
      WidgetsBinding.instance.addPostFrameCallback((_) => _rescan());
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _chipsScroll.dispose();
    _zoom.dispose();
    super.dispose();
  }

  Future<void> _loadCollapsed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(kFilesPreviewCollapsedKey) && mounted) {
        setState(() => _previewCollapsed = prefs.getBool(kFilesPreviewCollapsedKey)!);
      }
    } catch (_) {
      // 拿不到 prefs 就用内存态，不阻塞浏览。
    }
  }

  Future<void> _saveCollapsed(bool collapsed) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kFilesPreviewCollapsedKey, collapsed);
    } catch (_) {
      // Ignore — 下次启动回到默认。
    }
  }

  Future<void> _rescan({bool announce = false}) async {
    if (mounted) setState(() => _loading = true);
    final scan = await context.read<AppState>().sandboxRepository.scan(
      widget.sandbox,
      includeAttachments: _includeAttachments,
      includeCode: widget.showCodeFiles,
    );
    if (!mounted) return;
    setState(() {
      _scan = scan;
      _loading = false;
      // 磁盘上删掉的条目刷新后自然消失；选中项没了就清空选中。
      if (_selected != null &&
          !scan.files.any((f) => f.path == _selected!.path)) {
        _selected = null;
      }
    });
    widget.onCountChanged?.call(scan.files.length);
    if (announce) {
      final hidden = scan.skippedCodeCount > 0
          ? '（已隐藏 ${scan.skippedCodeCount} 个代码文件）'
          : '';
      _toast(scan.error ??
          '已扫描 · ${scan.files.length} 个文件 · ${scan.sizeLabel}$hidden');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  // ---------------------------------------------------------------- 筛选

  /// 当前筛选 + 排序后的条目（网格/列表与覆盖层翻页都用它：所见即所得）。
  List<SandboxFile> get _visible {
    final filtered = <SandboxFile>[
      for (final f in _scan?.files ?? const <SandboxFile>[])
        if ((_kindFilter == null || f.kind == _kindFilter) &&
            (_dirFilter == null || f.relativeDir == _dirFilter) &&
            sandboxFileMatchesQuery(f, _query))
          f,
    ];
    return sortSandboxFiles(filtered, _sortBy, ascending: _sortAscending);
  }

  bool get _hasFilter =>
      _query.isNotEmpty || _kindFilter != null || _dirFilter != null;

  void _clearFilters() {
    _search.clear();
    setState(() {
      _query = '';
      _kindFilter = null;
      _dirFilter = null;
    });
  }

  void _selectKind(SandboxFileKind? kind) {
    setState(() => _kindFilter = _kindFilter == kind ? null : kind);
  }

  void _selectSort(SandboxFileSortBy by) {
    setState(() {
      if (_sortBy == by) {
        _sortAscending = !_sortAscending;
      } else {
        _sortBy = by;
        _sortAscending = by == SandboxFileSortBy.name;
      }
    });
  }

  // ---------------------------------------------------------------- 动作

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    _toast('已复制路径');
  }

  Future<void> _openExternal(SandboxFile file) async {
    // 音频/视频交给**系统默认程序**（播放器）：编辑器命令开不了媒体，
    // 而 Linux 的内置 WebView 又缺系统解码器（见 file_preview_stage.dart）。
    final result = file.isMedia
        ? await openWithSystemDefault(file.path)
        : await openInEditor(
            file.path,
            context.read<AppState>().config.editorCommand,
          );
    _toast(result.message);
  }

  Future<void> _openSandbox() async {
    final result = await openDirectory(widget.sandbox);
    _toast(result.message);
  }

  /// 预览覆盖层：双击条目、「预览」动作、以及没有预览栏的窄断点都走它
  /// （桌面 = 居中弹窗，窄窗口 = 整屏）。
  void _showOverlay(List<SandboxFile> files, int index) {
    if (files.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (context) => _FilesOverlay(
        files: files,
        index: index,
        repository: context.read<AppState>().sandboxRepository,
        onStage: widget.onStage,
        onCopyPath: _copyPath,
        onOpenExternal: _openExternal,
      ),
    );
  }

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _buildBackBar(context),
        Expanded(child: _buildColumns(context)),
      ],
    );
  }

  Widget _buildBackBar(BuildContext context) {
    final theme = Theme.of(context);
    final scan = _scan;
    final count = scan?.files.length ?? 0;
    final hiddenCode = scan?.skippedCodeCount ?? 0;
    final summary = _loading
        ? '正在扫描工作目录…'
        : '$count 个文件${hiddenCode > 0 ? ' · 隐藏 $hiddenCode 个代码' : ''} · '
            '${scan?.sizeLabel ?? '0 B'}'
            '${widget.embedded ? '' : ' · ${_shortSandbox()}'}';
    return Container(
      height: kFilesBackBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Row(
        children: [
          if (widget.embedded)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.folder_outlined,
                      size: 15, color: theme.colorScheme.primary),
                  const SizedBox(width: 5),
                  Text('资源', style: theme.textTheme.labelMedium),
                ],
              ),
            )
          else
            InkWell(
              key: const Key('chat-view-back'),
              borderRadius: BorderRadius.circular(6),
              onTap: widget.onBack,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  children: [
                    Icon(Icons.chevron_left, size: 18, color: theme.colorScheme.primary),
                    Text(
                      '返回对话',
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: theme.colorScheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          IconButton(
            key: const Key('files-refresh'),
            tooltip: '重新扫描工作目录',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            style: IconButton.styleFrom(
              minimumSize: const Size(28, 28),
              maximumSize: const Size(28, 28),
              padding: EdgeInsets.zero,
            ),
            onPressed: () => _rescan(announce: true),
            icon: const Icon(Icons.refresh),
          ),
          PopupMenuButton<String>(
            key: const Key('files-bar-menu'),
            tooltip: '更多：打开工作目录',
            iconSize: 16,
            style: IconButton.styleFrom(
              minimumSize: const Size(28, 28),
              maximumSize: const Size(28, 28),
              padding: EdgeInsets.zero,
            ),
            onSelected: (value) {
              if (value == 'open_dir') unawaited(_openSandbox());
              if (value == 'copy_dir') unawaited(_copyPath(widget.sandbox));
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'open_dir', child: Text('打开工作目录')),
              PopupMenuItem(value: 'copy_dir', child: Text('复制工作目录路径')),
            ],
          ),
          if (widget.embedded)
            IconButton(
              key: const Key('files-sidebar-close'),
              tooltip: '收起资源边栏',
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              style: IconButton.styleFrom(
                minimumSize: const Size(28, 28),
                maximumSize: const Size(28, 28),
                padding: EdgeInsets.zero,
              ),
              onPressed: widget.onBack,
              icon: const Icon(Icons.close),
            ),
        ],
      ),
    );
  }

  /// 顶栏胶囊 tooltip 用的短路径（末两级）。
  String _shortSandbox() {
    final parts = widget.sandbox.replaceAll(r'\', '/').split('/')
      ..removeWhere((s) => s.isEmpty);
    if (parts.isEmpty) return widget.sandbox;
    return parts.length <= 2 ? parts.join('/') : parts.sublist(parts.length - 2).join('/');
  }

  Widget _buildColumns(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final showNav = width >= kFilesNavMinWidth;
        final showPreview = width >= kFilesPreviewMinWidth;
        final files = _visible;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showNav) _buildNav(context),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!showNav) _buildTypeChips(context),
                  _buildToolbar(context),
                  Expanded(child: _buildBody(context, files)),
                ],
              ),
            ),
            if (showPreview)
              _previewCollapsed
                  ? _buildPreviewRail(context)
                  : _buildPreview(
                      context,
                      files,
                      showNav ? kFilesPreviewWidth : kFilesPreviewNarrowWidth,
                    ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------- 左导航

  Widget _buildNav(BuildContext context) {
    final theme = Theme.of(context);
    final files = _scan?.files ?? const <SandboxFile>[];
    final kindCounts = sandboxKindCounts(files);
    final dirs = groupSandboxFiles(files, SandboxFileGroupBy.directory);
    return Container(
      key: const Key('files-nav'),
      width: kFilesNavWidth,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(right: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
              children: [
                _navHeading(context, '类型'),
                _navRow(
                  context,
                  key: const Key('files-nav-all'),
                  label: '全部',
                  icon: Icons.folder_outlined,
                  count: files.length,
                  selected: _kindFilter == null,
                  onTap: () => _selectKind(null),
                ),
                for (final kind in SandboxFileKind.values)
                  // 代码类文件不看时（项目配置默认）连入口也不列。
                  if (kind != SandboxFileKind.code || widget.showCodeFiles)
                    _navRow(
                      context,
                      key: Key('files-nav-${kind.name}'),
                      label: kind.label,
                      icon: fileKindIcon(kind),
                      count: kindCounts[kind] ?? 0,
                      selected: _kindFilter == kind,
                      onTap: () => _selectKind(kind),
                    ),
                const SizedBox(height: 6),
                _navHeading(context, '目录'),
                _navRow(
                  context,
                  key: const Key('files-nav-dir-all'),
                  label: '全部目录',
                  icon: Icons.folder_outlined,
                  count: files.length,
                  selected: _dirFilter == null,
                  onTap: () => setState(() => _dirFilter = null),
                ),
                for (final group in dirs)
                  _navRow(
                    context,
                    key: Key('files-nav-dir-${group.directory}'),
                    label: group.label,
                    icon: group.directory == ''
                        ? Icons.folder_open_outlined
                        : Icons.folder_outlined,
                    count: group.count,
                    selected: _dirFilter == group.directory,
                    onTap: () => setState(() => _dirFilter = group.directory),
                  ),
              ],
            ),
          ),
          _buildAttachmentsSwitch(context),
        ],
      ),
    );
  }

  Widget _buildAttachmentsSwitch(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('files-attachments-switch'),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('包含上传附件', style: theme.textTheme.bodySmall),
              ),
              Switch(
                value: _includeAttachments,
                onChanged: (value) {
                  setState(() => _includeAttachments = value);
                  unawaited(_rescan());
                },
              ),
            ],
          ),
          Text(
            '默认隐藏 attachments/（那是你拖进来的输入）',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _navHeading(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 类型/目录行：选中语言与 [TagFilterChip] 一致（蓝底白字、无对钩）。
  Widget _navRow(
    BuildContext context, {
    required String label,
    required IconData icon,
    required int count,
    required bool selected,
    required VoidCallback onTap, Key? key,
  }) {
    final theme = Theme.of(context);
    final foreground = selected ? Colors.white : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        key: key,
        color: selected ? TagFilterChip.selectedColor : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: SizedBox(
            height: 26,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Icon(icon, size: 15, color: foreground),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: foreground),
                    ),
                  ),
                  Text(
                    '$count',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: selected
                          ? Colors.white
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 1000–1199：左导航收成顶部类型 chips（复用 [TagFilterChip] 的选中态）。
  Widget _buildTypeChips(BuildContext context) {
    final files = _scan?.files ?? const <SandboxFile>[];
    final counts = sandboxKindCounts(files);
    return Container(
      key: const Key('files-type-chips'),
      height: kFilesTypeChipRowHeight,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
      ),
      // 类别 badge 一行放不下时：桌面用鼠标滚轮横向滚，触屏/鼠标拖动也能滚
      // （默认 ScrollBehavior 不把滚轮/鼠标拖动映射到横向 ListView）。
      child: Listener(
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent) return;
          final delta =
              event.scrollDelta.dy != 0 ? event.scrollDelta.dy : event.scrollDelta.dx;
          if (delta == 0 || !_chipsScroll.hasClients) return;
          final position = _chipsScroll.position;
          _chipsScroll.jumpTo(
            (position.pixels + delta).clamp(0.0, position.maxScrollExtent),
          );
        },
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: const <PointerDeviceKind>{
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.stylus,
            },
          ),
          child: ListView(
            key: const Key('files-type-chips-list'),
            controller: _chipsScroll,
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            children: [
              TagFilterChip(
                label: '全部 ${files.length}',
                selected: _kindFilter == null,
                onSelected: (_) => _selectKind(null),
              ),
              for (final kind in SandboxFileKind.values)
                if ((counts[kind] ?? 0) > 0 || _kindFilter == kind)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: TagFilterChip(
                      label: '${kind.label} ${counts[kind] ?? 0}',
                      selected: _kindFilter == kind,
                      onSelected: (_) => _selectKind(kind),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------- 工具条

  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('files-toolbar'),
      height: kFilesToolbarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 边栏 / 窄窗口：工具条收成紧凑样式（图标按钮 + 网格⇄列表单键），
          // 否则分组/排序/模式按钮会把搜索框挤没。
          final compact = constraints.maxWidth < kFilesToolbarCompactWidth;
          final search = _buildSearchField(context);
          return Row(
            children: [
              if (compact)
                Expanded(child: search)
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: search,
                ),
              const SizedBox(width: 8),
              if (_hasFilter)
                compact
                    ? IconButton(
                        key: const Key('files-clear-filter'),
                        tooltip: '清空筛选',
                        iconSize: 15,
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          minimumSize: const Size(28, 28),
                          maximumSize: const Size(28, 28),
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: _clearFilters,
                        icon: const Icon(Icons.filter_alt_off_outlined),
                      )
                    : TextButton(
                        key: const Key('files-clear-filter'),
                        onPressed: _clearFilters,
                        child: const Text('清空筛选'),
                      ),
              if (!compact)
                const Spacer()
              else
                const SizedBox(width: 2),
              _menuButton(
                key: const Key('files-group-menu'),
                icon: Icons.merge_type,
                label: compact ? null : '分组：${_groupBy.label}',
                hint: '分组方式：${_groupBy.label}',
                values: [for (final by in SandboxFileGroupBy.values) by],
                selected: _groupBy,
                onSelected: (by) => setState(() => _groupBy = by),
                labelOf: (by) => by.label,
              ),
              _menuButton(
                key: const Key('files-sort-menu'),
                icon: Icons.sort,
                label: compact
                    ? null
                    : '${_sortBy.label}${_sortAscending ? ' ↑' : ' ↓'}',
                hint: '排序方式：${_sortBy.label}',
                values: [for (final by in SandboxFileSortBy.values) by],
                selected: _sortBy,
                onSelected: _selectSort,
                labelOf: (by) => by.label,
              ),
              const SizedBox(width: 4),
              if (compact)
                IconButton(
                  key: const Key('files-mode-toggle'),
                  tooltip: _mode == FilesViewMode.grid ? '切换为列表' : '切换为网格',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(28, 28),
                    maximumSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: () => setState(() => _mode =
                      _mode == FilesViewMode.grid
                          ? FilesViewMode.list
                          : FilesViewMode.grid),
                  icon: Icon(_mode == FilesViewMode.grid
                      ? Icons.view_list_outlined
                      : Icons.grid_view_outlined),
                )
              else
                SegmentedButton<FilesViewMode>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                  ),
                  segments: const [
                    ButtonSegment<FilesViewMode>(
                      value: FilesViewMode.grid,
                      icon: Icon(Icons.grid_view_outlined, size: 16),
                      label: Text('网格', key: Key('files-mode-grid-label')),
                    ),
                    ButtonSegment<FilesViewMode>(
                      value: FilesViewMode.list,
                      icon: Icon(Icons.view_list_outlined, size: 16),
                      label: Text('列表', key: Key('files-mode-list-label')),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (value) => setState(() => _mode = value.first),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSearchField(BuildContext context) {
    final theme = Theme.of(context);
    return TextField(
      key: const Key('files-search'),
      controller: _search,
      style: theme.textTheme.bodySmall,
      decoration: InputDecoration(
        isDense: true,
        hintText: '搜索文件名 / 相对路径',
        prefixIcon: const Icon(Icons.search, size: 15),
        prefixIconConstraints: const BoxConstraints(minWidth: 30),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close, size: 14),
                tooltip: '清空',
                onPressed: () {
                  _search.clear();
                  setState(() => _query = '');
                },
              ),
        suffixIconConstraints: const BoxConstraints(minWidth: 28),
      ),
      onChanged: (value) => setState(() => _query = value),
    );
  }

  Widget _menuButton<T>({
    required Key key,
    required IconData icon,
    required String? label,
    required String hint,
    required List<T> values,
    required T? selected,
    required ValueChanged<T> onSelected,
    required String Function(T) labelOf,
  }) {
    final context = this.context;
    final theme = Theme.of(context);
    return PopupMenuButton<T>(
      key: key,
      tooltip: hint,
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      style: IconButton.styleFrom(
        minimumSize: const Size(0, 28),
        padding: EdgeInsets.symmetric(horizontal: label == null ? 6 : 8),
        visualDensity: VisualDensity.compact,
      ),
      itemBuilder: (context) => [
        for (final value in values)
          PopupMenuItem<T>(value: value, child: Text(labelOf(value))),
      ],
      child: label == null
          ? Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                Icon(Icons.expand_more,
                    size: 15, color: theme.colorScheme.onSurfaceVariant),
              ],
            ),
    );
  }

  // ------------------------------------------------------------- 中栏主体

  Widget _buildBody(BuildContext context, List<SandboxFile> files) {
    if (_loading && _scan == null) return _buildSkeleton(context);
    final scan = _scan;
    if (scan != null && scan.error != null) {
      // 无目录 / 不存在 / 不可读 ——文案给仓库层的真实错误，不退化成
      // 「还没有产出文件」（设计文档 §4.2）。
      final missing = scan.error == '会话还没有工作目录' ||
          scan.error!.startsWith('工作目录不存在');
      return _buildEmptyState(
        context,
        icon: missing ? Icons.folder_off_outlined : Icons.lock_outline,
        title: missing ? '还没有可浏览的工作目录' : '工作目录读不到',
        detail: scan.error!,
        actionLabel: '打开工作目录',
        onAction: _openSandbox,
      );
    }
    if ((scan?.files.isEmpty ?? true) && !_hasFilter) {
      final hiddenCode = scan?.skippedCodeCount ?? 0;
      if (hiddenCode > 0) {
        // 工作目录里只有代码类文件：默认不看，提示去项目配置打开。
        return _buildEmptyState(
          context,
          icon: Icons.code_off,
          title: '只找到代码类文件（$hiddenCode 个）',
          detail: '「代码」类文件默认不在资源查看里显示；'
              '到 项目配置（编辑项目）打开「资源查看显示代码文件」后可见。',
          actionLabel: '打开工作目录',
          onAction: _openSandbox,
        );
      }
      return _buildEmptyState(
        context,
        icon: Icons.folder_open_outlined,
        title: '这个会话还没有产出文件',
        detail: 'agent 用 write_file / shell 写入工作目录的文件会出现在这里。',
        actionLabel: '打开工作目录',
        onAction: _openSandbox,
      );
    }
    if (files.isEmpty) {
      return _buildEmptyState(
        context,
        icon: Icons.search_off,
        title: '没有匹配的文件',
        detail: '当前筛选：${_filterSummary()}',
        actionLabel: '清空筛选',
        onAction: () {
          _clearFilters();
        },
      );
    }
    return Column(
      children: [
        if (scan?.truncated ?? false)
          _buildTruncatedBar(context, scan!),
        Expanded(child: _buildScroll(context, files)),
      ],
    );
  }

  String _filterSummary() {
    final parts = <String>[
      if (_kindFilter != null) '类型「${_kindFilter!.label}」',
      if (_dirFilter != null) '目录「${_dirFilter!.isEmpty ? '（根）' : _dirFilter}」',
      if (_query.trim().isNotEmpty) '关键词「${_query.trim()}」',
      if (!_includeAttachments) '未含上传附件',
    ];
    return parts.isEmpty ? '（无）' : parts.join(' + ');
  }

  Widget _buildTruncatedBar(BuildContext context, SandboxScan scan) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('files-truncated'),
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              size: 15, color: theme.colorScheme.onTertiaryContainer),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '文件超过 $kSandboxScanMaxFiles 项，只显示前 $kSandboxScanMaxFiles 项 · '
              '用左侧目录或搜索收窄',
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onTertiaryContainer),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScroll(BuildContext context, List<SandboxFile> files) {
    final groups = groupSandboxFiles(files, _groupBy);
    return ListView(
      key: const Key('files-body'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
      children: [
        for (final group in groups) ...[
          _buildGroupHeader(context, group, files.length),
          if (_mode == FilesViewMode.grid)
            _buildGrid(context, group)
          else
            _buildList(context, group),
        ],
      ],
    );
  }

  Widget _buildGroupHeader(BuildContext context, SandboxFileGroup group, int total) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
      child: Row(
        children: [
          if (group.kind != null)
            Icon(fileKindIcon(group.kind!), size: 14, color: theme.colorScheme.primary),
          if (group.kind != null) const SizedBox(width: 6),
          Text(
            group.label,
            style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 6),
          Text(
            '${group.count}',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const Spacer(),
          Text(
            _groupBy == SandboxFileGroupBy.kind
                ? '共 $total 项 · 单击预览 / 双击覆盖层'
                : '共 $total 项',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid(BuildContext context, SandboxFileGroup group) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = ((width + kFilesGridGap) /
                (kFilesGridCellWidth + kFilesGridGap))
            .floor()
            .clamp(1, 1 << 15);
        final cellWidth =
            (width - kFilesGridGap * (columns - 1)) / columns;
        return GridView.builder(
          key: const Key('files-grid'),
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: kFilesGridGap,
            mainAxisSpacing: kFilesGridGap,
            childAspectRatio: cellWidth / (kFilesGridThumbHeight + 46),
          ),
          itemCount: group.count,
          itemBuilder: (context, index) => _buildCard(context, group.files[index]),
        );
      },
    );
  }

  Widget _buildCard(BuildContext context, SandboxFile file) {
    final theme = Theme.of(context);
    final selected = _selected?.path == file.path;
    return GestureDetector(
      key: Key('files-card-${file.relativePath}'),
      // 边栏 / 无预览栏时单击即开预览弹窗（没有右栏可看，选中无意义）。
      onTap: () {
        if (widget.embedded) {
          final files = _visible;
          _showOverlay(files, files.indexOf(file));
        } else {
          setState(() => _selected = file);
        }
      },
      onDoubleTap: widget.embedded
          ? null
          : () => _showOverlay(_visible, _visible.indexOf(file)),
      child: Semantics(
        label: '${file.name}, ${file.kind.label}, ${file.sizeLabel}, '
            '${formatSandboxModified(file.modifiedAt)}',
        button: true,
        child: Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
              width: selected ? 1.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: kFilesGridThumbHeight,
                child: _buildThumb(context, file, cover: true),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: file.missing
                              ? theme.colorScheme.onSurfaceVariant
                              : null,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        file.missing
                            ? '文件已不存在'
                            : '${file.dirLabel} · ${file.sizeLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          color: file.missing
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildThumb(BuildContext context, SandboxFile file, {bool cover = false}) {
    final theme = Theme.of(context);
    final background = file.missing
        ? theme.colorScheme.surfaceContainerHigh
        : theme.colorScheme.surfaceContainer;
    Widget core;
    if (file.missing) {
      core = Icon(Icons.broken_image_outlined,
          size: 22, color: theme.colorScheme.onSurfaceVariant);
    } else if (file.isImage) {
      core = Image.file(
        File(file.path),
        fit: cover ? BoxFit.cover : BoxFit.contain,
        errorBuilder: (context, error, stack) => Icon(
          fileKindIcon(file.kind),
          size: 22,
          color: theme.colorScheme.primary,
        ),
      );
    } else {
      core = Icon(fileKindIcon(file.kind), size: 22, color: theme.colorScheme.primary);
    }
    return ColoredBox(color: background, child: Stack(
      fit: StackFit.expand,
      children: [
        core,
        if (!file.missing && !file.isImage)
          Positioned(
            left: 5,
            bottom: 4,
            child: Text(
              sandboxFileExtension(file.name).replaceFirst('.', '').toUpperCase(),
              style: theme.textTheme.labelSmall?.copyWith(fontSize: 9),
            ),
          ),
      ],
    ));
  }

  Widget _buildList(BuildContext context, SandboxFileGroup group) {
    return Column(
      children: [
        _buildListHeader(context),
        for (var i = 0; i < group.files.length; i++)
          _buildListRow(context, group.files[i], i),
      ],
    );
  }

  Widget _buildListHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('files-list-header'),
      height: kFilesListHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 30),
          _headerCell(context, '名称', SandboxFileSortBy.name, flex: 4),
          _headerCell(context, '类型', SandboxFileSortBy.kind, flex: 2),
          _headerCell(context, '大小', SandboxFileSortBy.size, flex: 1, end: true),
          _headerCell(context, '修改时间', SandboxFileSortBy.modified, flex: 2, end: true),
          const SizedBox(width: 28),
        ],
      ),
    );
  }

  Widget _headerCell(
    BuildContext context,
    String label,
    SandboxFileSortBy by, {
    int flex = 1,
    bool end = false,
  }) {
    final theme = Theme.of(context);
    final active = _sortBy == by;
    return Expanded(
      flex: flex,
      child: InkWell(
        onTap: () => _selectSort(by),
        child: Row(
          mainAxisAlignment: end ? MainAxisAlignment.end : MainAxisAlignment.start,
          children: [
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: active
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            if (active)
              Icon(
                _sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
                size: 12,
                color: theme.colorScheme.primary,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildListRow(
    BuildContext context,
    SandboxFile file,
    int index,
  ) {
    final theme = Theme.of(context);
    final selected = _selected?.path == file.path;
    return InkWell(
      key: Key('files-row-${file.relativePath}'),
      onTap: () {
        if (widget.embedded) {
          final files = _visible;
          _showOverlay(files, files.indexOf(file));
        } else {
          setState(() => _selected = file);
        }
      },
      onDoubleTap: widget.embedded
          ? null
          : () {
              final files = _visible;
              _showOverlay(files, files.indexOf(file));
            },
      child: Container(
        height: kFilesListRowHeight,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.10)
              : (index.isOdd ? theme.colorScheme.surfaceContainerLow : null),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              height: 26,
              child: _buildThumb(context, file),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: Text(
                file.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: file.missing ? theme.colorScheme.onSurfaceVariant : null,
                ),
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                file.kind.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              flex: 1,
              child: Text(
                file.missing ? '—' : file.sizeLabel,
                textAlign: TextAlign.end,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                formatSandboxModified(file.modifiedAt),
                textAlign: TextAlign.end,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            SizedBox(
              width: 28,
              child: _rowMenu(context, file),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowMenu(BuildContext context, SandboxFile file) {
    return PopupMenuButton<String>(
      key: Key('files-row-menu-${file.relativePath}'),
      tooltip: '操作',
      icon: const Icon(Icons.more_horiz, size: 16),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      onSelected: (value) => _onAction(value, file),
      itemBuilder: (context) => _actionMenu(file),
    );
  }

  List<PopupMenuItem<String>> _actionMenu(SandboxFile file) => const [
        PopupMenuItem(value: 'preview', child: Text('预览')),
        PopupMenuItem(value: 'stage', child: Text('引用到对话')),
        PopupMenuItem(value: 'copy', child: Text('复制路径')),
        PopupMenuItem(value: 'open', child: Text('外部打开')),
      ];

  void _onAction(String value, SandboxFile file) {
    switch (value) {
      case 'preview':
        final files = _visible;
        _showOverlay(files, files.indexOf(file));
      case 'stage':
        widget.onStage(file.path);
        _toast('已添加到输入区');
      case 'copy':
        unawaited(_copyPath(file.path));
      case 'open':
        unawaited(_openExternal(file));
    }
  }

  // ------------------------------------------------------------- 预览栏

  Widget _buildPreviewRail(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('files-preview-rail'),
      width: kFilesRailWidth,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(left: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Column(
        children: [
          IconButton(
            key: const Key('files-preview-expand'),
            tooltip: '展开预览栏',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            onPressed: () {
              setState(() => _previewCollapsed = false);
              unawaited(_saveCollapsed(false));
            },
            icon: const Icon(Icons.chevron_left),
          ),
          RotatedBox(
            quarterTurns: 3,
            child: Text(
              '预览',
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          if (_selected != null)
            Icon(fileKindIcon(_selected!.kind),
                size: 16, color: theme.colorScheme.primary),
        ],
      ),
    );
  }

  Widget _buildPreview(
    BuildContext context,
    List<SandboxFile> files,
    double width,
  ) {
    final theme = Theme.of(context);
    final file = _selected;
    return Container(
      key: const Key('files-preview'),
      width: width,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(left: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: file == null
          ? _buildPreviewPlaceholder(context, files)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildPreviewHeader(context, file),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildPreviewStage(context, file),
                        const SizedBox(height: 12),
                        _buildActions(context, file),
                        const SizedBox(height: 12),
                        _buildMetadata(context, file),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildPreviewPlaceholder(BuildContext context, List<SandboxFile> files) {
    final theme = Theme.of(context);
    final recent = sortSandboxFiles(files, SandboxFileSortBy.modified).take(3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
          child: Text(
            '选择一个文件即可预览',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        if (recent.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Text(
              '最近产出',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final file in recent)
            InkWell(
              onTap: () => setState(() => _selected = file),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    Icon(fileKindIcon(file.kind), size: 15),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(file.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall),
                    ),
                    Text(file.sizeLabel, style: theme.textTheme.labelSmall),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildPreviewHeader(BuildContext context, SandboxFile file) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(fileKindIcon(file.kind), size: 17, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              IconButton(
                key: const Key('files-preview-collapse'),
                tooltip: '收起预览栏',
                iconSize: 16,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() => _previewCollapsed = true);
                  unawaited(_saveCollapsed(true));
                },
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          InkWell(
            onTap: () => unawaited(_copyPath(file.relativePath)),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    file.relativePath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: AppFonts.mono,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Icon(Icons.copy, size: 12, color: theme.colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 预览舞台：图片 / 视频 / 音频 / Markdown / 文本·代码 / Office 全部走
  /// [FilePreviewStage]（应用内渲染，读不了才给软提示）。
  Widget _buildPreviewStage(BuildContext context, SandboxFile file) {
    final media = file.kind == SandboxFileKind.video ||
        file.kind == SandboxFileKind.audio;
    return _stageBox(
      context,
      minHeight: media ? 190 : 176,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: FilePreviewStage(
          key: ValueKey('stage-${file.path}'),
          file: file,
          repository: context.read<AppState>().sandboxRepository,
          zoom: _zoom,
          onOpenExternal: () => _openExternal(file),
        ),
      ),
    );
  }

  Widget _stageBox(BuildContext context, {
    required Widget child,
    double minHeight = 176,
  }) {
    final theme = Theme.of(context);
    return Container(
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _buildActions(BuildContext context, SandboxFile file) {
    final theme = Theme.of(context);
    Widget button(String key, IconData icon, String label, bool primary,
        VoidCallback onTap) {
      final color = primary
          ? theme.colorScheme.primary
          : theme.colorScheme.onSurfaceVariant;
      return Material(
        color: primary ? theme.colorScheme.primary : theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: Key('files-action-$key'),
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: primary ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: primary ? Colors.white : color),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: primary ? Colors.white : theme.colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        button('preview', Icons.visibility_outlined, '预览', false,
            () => _onAction('preview', file)),
        button('stage', Icons.reply, '引用到对话', true,
            () => _onAction('stage', file)),
        button('copy', Icons.copy, '复制路径', false,
            () => _onAction('copy', file)),
        button('open', Icons.open_in_new,
            file.isMedia ? '系统播放器' : '外部打开', false,
            () => _onAction('open', file)),
      ],
    );
  }

  Widget _buildMetadata(BuildContext context, SandboxFile file) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '元数据',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        _metaRow(context, '类型', file.kind.label),
        _metaRow(context, '大小', file.missing ? '—' : file.sizeLabel),
        _metaRow(context, '修改', formatSandboxModified(file.modifiedAt)),
        _metaRow(context, '状态', file.missing ? '已失效（磁盘上找不到）' : '正常'),
        _metaRow(context, '相对路径', file.relativePath),
        _metaRow(context, '绝对路径', file.path),
      ],
    );
  }

  Widget _metaRow(BuildContext context, String key, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 62,
            child: Text(
              key,
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: AppFonts.mono,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- 空/骨架

  Widget _buildSkeleton(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      key: const Key('files-skeleton'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
      children: [
        for (var i = 0; i < 3; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                for (var c = 0; c < 4; c++)
                  Expanded(
                    child: Container(
                      height: 118,
                      margin: EdgeInsets.only(right: c == 3 ? 0 : 10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Center(
          child: Text(
            '正在扫描工作目录（深度 ≤ $kSandboxScanMaxDepth · 上限 $kSandboxScanMaxFiles 项）',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 78,
              height: 60,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: theme.colorScheme.outline, width: 2),
              ),
              child: Icon(icon, size: 28, color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              key: const Key('files-empty-title'),
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 330),
              child: Text(
                detail,
                key: const Key('files-empty-detail'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const Key('files-empty-action'),
              onPressed: onAction,
              icon: const Icon(Icons.open_in_new, size: 15),
              label: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// 预览覆盖层（画板③）：头 40 / 底 44，键盘 `← → + - F Esc`，
/// 翻页范围 = 当前筛选+排序后的列表（所见即所得）。
///
/// 桌面端是**居中弹窗**（点弹窗外的蒙层也能关）；窗口窄到放不下一件像样的弹窗时
/// 才退回 `Dialog.fullscreen`。外壳见 [_FilesOverlayState._overlayShell]。
class _FilesOverlay extends StatefulWidget {
  const _FilesOverlay({
    required this.files,
    required this.index,
    required this.repository,
    required this.onStage,
    required this.onCopyPath,
    required this.onOpenExternal,
  });

  final List<SandboxFile> files;
  final int index;
  final SandboxRepository repository;
  final ValueChanged<String> onStage;
  final void Function(String path) onCopyPath;
  final void Function(SandboxFile file) onOpenExternal;

  @override
  State<_FilesOverlay> createState() => _FilesOverlayState();
}

class _FilesOverlayState extends State<_FilesOverlay> {
  late int _index = widget.index.clamp(0, widget.files.length - 1);
  final _zoom = TransformationController();

  /// 弹窗手动最大化（= 整屏）——视频/大图想要更大区域时的唯一正路，
  /// 也是「放大后还能退回来」的保障。
  bool _maximized = false;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _step(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.files.length) return;
    setState(() {
      _index = next;
      _zoom.value = Matrix4.identity();
    });
  }

  void _zoomBy(double factor) {
    final current = _zoom.value.getMaxScaleOnAxis() * factor;
    _zoom.value = Matrix4.diagonal3Values(
      current.clamp(1.0, 6.0),
      current.clamp(1.0, 6.0),
      1.0,
    );
    setState(() {});
  }

  void _toggleMaximize() => setState(() => _maximized = !_maximized);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      // 已整屏时 Esc 先退回弹窗，再按才关窗（不能让人困在整屏里）。
      if (_maximized) {
        _toggleMaximize();
      } else {
        Navigator.of(context).pop();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _toggleMaximize();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _step(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _step(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.add || key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.numpadAdd) {
      _zoomBy(1.25);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract) {
      _zoomBy(1 / 1.25);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.files.isEmpty) {
      return const Dialog.fullscreen(child: Center(child: Text('该文件已不在当前列表里')));
    }
    final file = widget.files[_index];
    final scale = (_zoom.value.getMaxScaleOnAxis() * 100).round();
    return _overlayShell(
      background: theme.colorScheme.surface,
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          children: [
            SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    IconButton(
                      key: const Key('files-overlay-close'),
                      tooltip: '关闭（Esc）',
                      iconSize: 18,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                    Icon(fileKindIcon(file.kind), size: 16,
                        color: theme.colorScheme.primary),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${file.relativePath} · ${file.sizeLabel} · '
                      '${formatSandboxModified(file.modifiedAt)}',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const Spacer(),
                    Text('${_index + 1} / ${widget.files.length}',
                        key: const Key('files-overlay-pos'),
                        style: theme.textTheme.labelSmall),
                    IconButton(
                      key: const Key('files-overlay-maximize'),
                      tooltip: _maximized
                          ? '还原弹窗大小（F / Esc）'
                          : '最大化（F）—— 图片/视频会用满整个窗口',
                      iconSize: 18,
                      onPressed: _toggleMaximize,
                      icon: Icon(_maximized
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen),
                    ),
                    IconButton(
                      tooltip: '上一个（←）',
                      iconSize: 18,
                      onPressed: _index > 0 ? () => _step(-1) : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    IconButton(
                      key: const Key('files-overlay-next'),
                      tooltip: '下一个（→）',
                      iconSize: 18,
                      onPressed: _index < widget.files.length - 1
                          ? () => _step(1)
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilePreviewStage(
                  key: ValueKey('overlay-${file.path}'),
                  file: file,
                  repository: widget.repository,
                  zoom: _zoom,
                  compact: false,
                  onOpenExternal: () => widget.onOpenExternal(file),
                ),
              ),
            ),
            const Divider(height: 1),
            SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '缩小（-）',
                      iconSize: 17,
                      onPressed: file.isImage ? () => _zoomBy(1 / 1.25) : null,
                      icon: const Icon(Icons.zoom_out),
                    ),
                    SizedBox(
                      width: 46,
                      child: Text('$scale%',
                          key: const Key('files-overlay-zoom'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall),
                    ),
                    IconButton(
                      key: const Key('files-overlay-zoom-in'),
                      tooltip: '放大（+）',
                      iconSize: 17,
                      onPressed: file.isImage ? () => _zoomBy(1.25) : null,
                      icon: const Icon(Icons.zoom_in),
                    ),
                    IconButton(
                      tooltip: '适合窗口',
                      iconSize: 17,
                      onPressed: () => setState(
                          () => _zoom.value = Matrix4.identity()),
                      icon: const Icon(Icons.fit_screen),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      key: const Key('files-overlay-stage'),
                      onPressed: () {
                        widget.onStage(file.path);
                        Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.reply, size: 16),
                      label: const Text('引用到对话'),
                    ),
                    TextButton.icon(
                      onPressed: () => widget.onCopyPath(file.path),
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('复制路径'),
                    ),
                    TextButton.icon(
                      onPressed: () => widget.onOpenExternal(file),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: Text(file.isMedia ? '系统播放器' : '外部打开'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 覆盖层外壳：默认**居中弹窗**（≤ `kFilesOverlayMax*`、离窗口边缘至少
  /// `kFilesOverlayDialogMargin`，点外面即关）；头栏的 ⤢ 或 `F` 切换到整屏；
  /// 窗口不够大时直接整屏（弹窗会挤得没法看）。
  Widget _overlayShell({required Color background, required Widget child}) {
    final scheme = Theme.of(context).colorScheme;
    final screen = MediaQuery.sizeOf(context);
    if (_maximized ||
        screen.width < kFilesOverlayDialogMinWidth ||
        screen.height < kFilesOverlayDialogMinHeight) {
      return Dialog.fullscreen(
        key: const Key('files-overlay'),
        backgroundColor: background,
        child: child,
      );
    }
    double capped(double extent, double max) =>
        math.min(extent - 2 * kFilesOverlayDialogMargin, max);
    return Dialog(
      key: const Key('files-overlay'),
      backgroundColor: background,
      elevation: 8,
      insetPadding: const EdgeInsets.all(kFilesOverlayDialogMargin),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: SizedBox(
        width: capped(screen.width, kFilesOverlayMaxWidth),
        height: capped(screen.height, kFilesOverlayMaxHeight),
        child: child,
      ),
    );
  }
}
