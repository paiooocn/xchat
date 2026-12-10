import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_all/webview_all.dart';

import '../../data/office_text.dart';
import '../../data/sandbox_repository.dart';
import '../../models/sandbox_file.dart';
import '../theme/app_fonts.dart';
import 'markdown_view.dart';

/// 类型图标（设计文档 §4.1 的映射；Material Icons）。
IconData fileKindIcon(SandboxFileKind kind) {
  switch (kind) {
    case SandboxFileKind.image:
      return Icons.image_outlined;
    case SandboxFileKind.video:
      return Icons.movie_outlined;
    case SandboxFileKind.audio:
      return Icons.graphic_eq;
    case SandboxFileKind.document:
      return Icons.description_outlined;
    case SandboxFileKind.sheet:
      return Icons.table_chart;
    case SandboxFileKind.slide:
      return Icons.slideshow_outlined;
    case SandboxFileKind.code:
      return Icons.code;
    case SandboxFileKind.other:
      return Icons.insert_drive_file_outlined;
  }
}

/// 「刚刚 / 2 分钟前 / 3 小时前 / 5 天前 / 2026-01-05」式的修改时间文案。
String formatSandboxModified(DateTime? at) {
  if (at == null) return '未知';
  final local = at.toLocal();
  final diff = DateTime.now().difference(local);
  if (diff.isNegative) return '刚刚';
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final mm = local.month.toString().padLeft(2, '0');
  final dd = local.day.toString().padLeft(2, '0');
  return '${local.year}-$mm-$dd';
}

/// 产出文件的**应用内舞台**：图片 / 视频 / 音频 / Markdown / 文本·代码 / Office。
///
/// 零新增依赖：图片走 `Image.file` + `InteractiveViewer`；Markdown 走 `markdownView()`
/// （不变量：不许另写渲染器）；文本走 `SandboxRepository.readTextPreview`；
/// 视频/音频走**已有的** `webview_all`（HTML5 播放器，Android / Linux / Windows /
/// macOS 都是系统 WebView）。任何一路不可用都退化成提示卡 + 「外部打开」，
/// 不整页报错（P2/P3 的「不引播放器依赖」由用户改口为「内置支持打开」，
/// 于是改走 WebView 而不是 `video_player` / `audioplayers`）。
class FilePreviewStage extends StatefulWidget {
  const FilePreviewStage({
    super.key,
    required this.file,
    required this.repository,
    this.zoom,
    this.compact = true,
    this.onOpenExternal,
  });

  final SandboxFile file;
  final SandboxRepository repository;

  /// 图片缩放控制器（覆盖层的 +/− 按钮与舞台共用一个）。
  final TransformationController? zoom;

  /// 预览栏里为 true（字号收紧、不显示长文提示以外的留白）。
  final bool compact;

  /// 交给系统程序打开（内置播不出来时的出口）；null 则提示卡不给这个按钮。
  final VoidCallback? onOpenExternal;

  @override
  State<FilePreviewStage> createState() => _FilePreviewStageState();
}

class _FilePreviewStageState extends State<FilePreviewStage> {
  SandboxTextPreview? _text;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadText();
  }

  @override
  void didUpdateWidget(covariant FilePreviewStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path ||
        oldWidget.file.modifiedAt != widget.file.modifiedAt) {
      _text = null;
      _loadText();
    }
  }

  bool get _isMarkdown {
    final ext = sandboxFileExtension(widget.file.relativePath);
    return ext == '.md' || ext == '.markdown';
  }

  bool get _isOffice => isOfficeExtension(sandboxFileExtension(widget.file.relativePath));

  Future<void> _loadText() async {
    if (widget.file.kind == SandboxFileKind.image ||
        widget.file.kind == SandboxFileKind.video ||
        widget.file.kind == SandboxFileKind.audio ||
        widget.file.missing) {
      return;
    }
    setState(() => _loading = true);
    final preview = _isOffice
        ? await _readOffice(widget.file.path)
        : await widget.repository.readTextPreview(widget.file.path);
    if (!mounted) return;
    setState(() {
      _text = preview;
      _loading = false;
    });
  }

  /// Office 抽文本（`extractOfficeText` 永不抛，失败返回 null）。
  Future<SandboxTextPreview> _readOffice(String path) async {
    final text = await extractOfficeText(path);
    if (text == null || text.trim().isEmpty) {
      return SandboxTextPreview(path: path, error: '没抽到正文，请用外部程序打开');
    }
    return SandboxTextPreview(
      path: path,
      text: text,
      truncated: text.endsWith('已截断）'),
    );
  }

  /// 预览栏（`compact`）外层是可滚动 Column，图片 / 媒体的舞台必须有界高度；
  /// 覆盖层在 `Expanded` 里，自然有界。
  double? get _fixedHeight {
    if (!widget.compact) return null;
    switch (widget.file.kind) {
      case SandboxFileKind.image:
        return 230;
      case SandboxFileKind.video:
        return 200;
      case SandboxFileKind.audio:
        return 130;
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody(context);
    final height = _fixedHeight;
    return height == null ? body : SizedBox(height: height, child: body);
  }

  Widget _buildBody(BuildContext context) {
    final file = widget.file;
    if (file.missing) {
      return _StageNote(
        icon: Icons.broken_image_outlined,
        text: '文件已不存在（磁盘上找不到）\n刷新后会从列表里消失',
        tone: StageTone.warn,
      );
    }
    switch (file.kind) {
      case SandboxFileKind.image:
        return ImagePreview(file: file, zoom: widget.zoom);
      case SandboxFileKind.video:
      case SandboxFileKind.audio:
        return MediaPreview(
          key: ValueKey(file.path),
          file: file,
          onOpenExternal: widget.onOpenExternal,
        );
      default:
        return _buildText(context);
    }
  }

  Widget _buildText(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading && _text == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final preview = _text;
    if (preview == null) {
      return _StageNote(
        icon: fileKindIcon(widget.file.kind),
        text: '该类型不在应用内预览\n用「外部打开」交给系统程序',
      );    }
    if (!preview.ok) {
      return _StageNote(
        icon: Icons.error_outline,
        text: preview.error ?? '读取失败',
        tone: StageTone.warn,
      );
    }
    if (preview.text.trim().isEmpty) {
      return const _StageNote(icon: Icons.notes_outlined, text: '（空文件）');
    }
    if (_isMarkdown) {
      // 必须走 markdownView()：自己接 MarkdownBody 会重踩 GOTCHAS §8。
      // 正文必须自带滚动 + 限高：覆盖层的舞台在 `Expanded` 里 = **有界**高度，
      // 长 md 不滚动就会「RenderFlex OVERFLOWING」（Axis.vertical）；
      // 预览栏里不限高则会把卡片撑到几千像素。
      return SelectionArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.compact ? 260 : double.infinity),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: markdownView(preview.text),
          ),
        ),
      );
    }
    return SelectionArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.compact ? 260 : double.infinity),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: SelectableText(
            preview.text,
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontFamilyFallback: AppFonts.monoFallback,
              fontSize: widget.compact ? 11.5 : 13,
              height: 1.6,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

/// 图片舞台：`InteractiveViewer` 1–6 倍、双击复位（与 `message_bubble` 同参数）。
class ImagePreview extends StatelessWidget {
  const ImagePreview({super.key, required this.file, this.zoom});

  final SandboxFile file;
  final TransformationController? zoom;

  @override
  Widget build(BuildContext context) {
    final controller = zoom ?? TransformationController();
    return GestureDetector(
      onDoubleTap: () => controller.value = Matrix4.identity(),
      child: InteractiveViewer(
        transformationController: controller,
        minScale: 1,
        maxScale: 6,
        child: Image.file(
          // 只读展示：像素解码由 Flutter 图像管道负责（扫盘与正文读取仍在仓库层）。
          File(file.path),
          fit: BoxFit.contain,
          errorBuilder: (context, error, stack) => const _StageNote(
            icon: Icons.broken_image_outlined,
            text: '图片读取失败',
            tone: StageTone.warn,
          ),
        ),
      ),
    );
  }
}

/// 视频 / 音频舞台：用**已有的** `webview_all` 播（HTML5 原生控件）。
///
/// Linux 的两个前提（都已处理，改动前先读这段）：
/// 1. **不能崩进程**：WebKitGTK 在 GBM EGL 起不来的机器上（NVIDIA 专有驱动 +
///    mesa 无对应 DRI 驱动）会 `abort()` 掉**整个应用**，Dart 侧完全抓不住 ⇒
///    `linux/runner/main.cc` 启动时设 `WEBKIT_DISABLE_DMABUF_RENDERER` 等开关
///    绕开；这里再加一个「硬崩探针」[kMediaWebViewProbeKey]：
///    建会话前置位、正常失败或关闭时清位 ⇒ 位还留着就说明上次是硬崩，
///    本次直接给提示卡 +「重试内置播放」，不再重复炸。
/// 2. **解码靠系统 GStreamer**：没有 `gstreamer1.0-libav` / `gstreamer1.0-plugins-bad`
///    时 H.264 / AAC 播不出来（画面黑、控件在），这属于系统缺解码器，
///    不是本应用的 bug —— 用「外部打开」交给系统播放器。
class MediaPreview extends StatefulWidget {
  const MediaPreview({super.key, required this.file, this.onOpenExternal});

  final SandboxFile file;
  final VoidCallback? onOpenExternal;

  @override
  State<MediaPreview> createState() => _MediaPreviewState();
}

/// Linux 硬崩探针的键：置位 = 有一次内嵌 WebView 媒体会话没有干净收尾
/// （失败与 dispose 都会清位，只有进程被 WebKitGTK 的 `abort()` 带走才会留下）。
const String kMediaWebViewProbeKey = 'files_media_webview_probe';

/// 媒体元素状态回读（**永远返字符串**：`runJavaScriptReturningResult` 对
/// null/undefined 会抛 ArgumentError）。waiting = 还没出结果，ready = 能播。
const String _kMediaProbeJs = '(() => {'
    'const el = document.querySelector("video,audio");'
    'if (!el) return "waiting";'
    'if (el.error) return "error:" + el.error.code;'
    'if (el.readyState >= 2 || !el.paused) return "ready";'
    'return "waiting";'
    '})()';

/// HTMLMediaElement.error.code → 人话（Linux 上最常见的就是 3/4：缺解码器）。
String _mediaFailureText(String code) {
  switch (code) {
    case '1':
      return '播放被中断';
    case '2':
      return '读不到文件（路径失效或权限不足）';
    case '3':
      return '本机缺该编码的解码器（GStreamer）';
    case '4':
      return '不支持该格式/编码，Linux 上 H.264 / AAC 需装 gstreamer1.0-libav';
    default:
      return '播放失败（错误码 $code）';
  }
}

class _MediaPreviewState extends State<MediaPreview> {
  WebViewSession? _session;
  WebViewController? _controller;
  String? _error;
  bool _starting = true;
  bool _blocked = false;
  String? _playFail;
  Timer? _probe;
  int _probeTries = 0;
  SharedPreferences? _prefs;

  bool get _isVideo => widget.file.kind == SandboxFileKind.video;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void didUpdateWidget(covariant MediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path) unawaited(_restart());
  }

  Future<void> _restart() async {
    final old = _session;
    _probe?.cancel();
    _session = null;
    _controller = null;
    setState(() {
      _blocked = false;
      _playFail = null;
      _starting = true;
      _error = null;
    });
    if (old != null) unawaited(old.close());
    await _start();
  }

  /// 探针只在 Linux 有意义（WebView = 系统 WebKitGTK）；读不到偏好消息
  /// 也不能因此挡住播放，所以返回 null 时整套逻辑自动退化成「无探针」。
  Future<SharedPreferences?> _loadPrefs() async {
    if (!Platform.isLinux) return null;
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeProbe(bool armed) async {
    try {
      await _prefs?.setBool(kMediaWebViewProbeKey, armed);
    } catch (_) {
      // 只影响下一次启动的判定，不影响本次播放。
    }
  }

  Future<void> _start() async {
    final prefs = _prefs ??= await _loadPrefs();
    if (!mounted) return;
    if (prefs != null && prefs.getBool(kMediaWebViewProbeKey) == true) {
      setState(() {
        _blocked = true;
        _starting = false;
      });
      return;
    }
    WebViewSession? session;
    try {
      await _writeProbe(true);
      session = await WebViewSession.create(mode: WebViewSessionMode.shared);
      if (session == null) {
        await _writeProbe(false);
        _fail('这台设备没有可用的 WebView 播放引擎，请用「外部打开」');
        return;
      }
      final controller = session.controller;
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setBackgroundColor(Colors.black);
      await controller.loadRequest(Uri.file(widget.file.path));
      if (!mounted) {
        unawaited(session.close());
        await _writeProbe(false);
        return;
      }
      setState(() {
        _session = session;
        _controller = controller;
        _starting = false;
      });
      _startProbe();
    } catch (error) {
      try {
        await session?.close();
      } catch (_) {
        // 关闭失败不影响退化提示。
      }
      await _writeProbe(false);
      _fail('内置播放不可用：$error');
    }
  }

  /// 提示卡上的「重试内置播放」：清掉探针位再走一次（驱动/依赖已修好的场景）。
  Future<void> _retry() async {
    _probe?.cancel();
    await _writeProbe(false);
    if (!mounted) return;
    setState(() {
      _blocked = false;
      _playFail = null;
      _error = null;
      _starting = true;
    });
    await _start();
  }

  /// Linux：WebKit 的解码器来自**系统 GStreamer**，装不齐就是「控件在、画面黑」。
  /// 隔一会儿读一次媒体元素状态，明确失败就换成提示卡（给系统播放器出口）。
  void _startProbe() {
    if (!Platform.isLinux) return; // 其他平台的系统 WebView 自带解码
    _probe?.cancel();
    _probeTries = 0;
    _probe = Timer.periodic(const Duration(milliseconds: 600), (timer) async {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (++_probeTries > 10) {
        timer.cancel(); // 没报错就当能用，别误报
        return;
      }
      final controller = _controller;
      if (controller == null) return;
      final String state;
      try {
        state = (await controller
                .runJavaScriptReturningResult(_kMediaProbeJs))
            .toString();
      } catch (_) {
        timer.cancel(); // 平台不支持回读就别再打扰
        return;
      }
      if (state.startsWith('ready')) {
        timer.cancel();
        return;
      }
      if (!state.startsWith('error:')) return;
      timer.cancel();
      if (!mounted) return;
      setState(() => _playFail = _mediaFailureText(
          state.substring('error:'.length).replaceAll('"', '')));
    });
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _starting = false;
    });
  }

  @override
  void dispose() {
    final session = _session;
    _probe?.cancel();
    _session = null;
    unawaited(_writeProbe(false));
    if (session != null) unawaited(session.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller = _controller;
    if (_blocked) {
      return _StageNote(
        icon: _isVideo ? Icons.movie_outlined : Icons.graphic_eq,
        text: '上次内置播放让程序异常退出，已暂停内置播放\n'
            '先用「系统播放器」（底栏按钮）；驱动修好后可点下面的重试',
        tone: StageTone.warn,
        actionLabel: '重试内置播放',
        actionKey: const Key('media-preview-retry'),
        onAction: () => unawaited(_retry()),
      );
    }
    if (_playFail != null) {
      final external = widget.onOpenExternal;
      return _StageNote(
        icon: _isVideo ? Icons.videocam_off : Icons.music_off,
        text: '内置播放器放不出这个文件\n$_playFail',
        tone: StageTone.warn,
        actionLabel: external == null ? null : '用系统播放器打开',
        actionKey: const Key('media-preview-external'),
        onAction: external,
      );
    }
    if (_error != null) {
      return _StageNote(
        icon: _isVideo ? Icons.movie_outlined : Icons.graphic_eq,
        text: '${_error!}\n（元数据与「系统播放器」仍可用）',
        tone: StageTone.warn,
      );
    }
    if (controller == null) {
      return Center(
        child: _starting
            ? const CircularProgressIndicator(strokeWidth: 2)
            : const SizedBox.shrink(),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            WebViewWidget(
              key: ValueKey('webview-${widget.file.path}'),
              controller: controller,
            ),
            Positioned(
              left: 8,
              bottom: 6,
              child: IgnorePointer(
                child: Text(
                  _isVideo ? '内置播放 · 点画面 ▶ 开始' : '内置播放 · 点 ▶ 开始',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum StageTone { plain, warn }

/// 舞台里的软提示（不可预览 / 读失败 / 引擎缺失）——不整页报错。
class _StageNote extends StatelessWidget {
  const _StageNote({
    required this.icon,
    required this.text,
    this.tone = StageTone.plain,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final StageTone tone;

  /// 可选动作（如「重试内置播放」）——提示卡不只是说明，还得给出口。
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = tone == StageTone.warn
        ? theme.colorScheme.error
        : theme.colorScheme.onSurfaceVariant;
    final label = actionLabel;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 32, color: color),
            const SizedBox(height: 8),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
            if (label != null && onAction != null) ...[
              const SizedBox(height: 6),
              OutlinedButton(
                key: actionKey,
                onPressed: onAction,
                child: Text(label),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
