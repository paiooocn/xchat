import '../core/ids.dart';
import '../core/json_utils.dart';
import 'agent_mode.dart';
import 'session_message.dart';
import 'session_params.dart';
import 'task_item.dart';
import 'token_usage.dart';

/// How a session is presented and used.
enum SessionKind {
  /// A single conversation.
  normal,

  /// A list of task items; each item is its own conversation view, and the
  /// messages carry the owning task id. History is shared by default.
  task;

  static SessionKind parse(String? value) => switch (value) {
        'task' => SessionKind.task,
        _ => SessionKind.normal,
      };

  String get wire => name;
}

/// The in-memory representation of a session (mirrors the XML document).
///
/// XML mapping:
/// * `<meta>` holds id / created_at / updated_at / tool_calls /
///   tool_calls_limit / params.
/// * other chat-level elements map to the remaining fields.
/// * the `messages` list maps to the ordered `system`/`user`/`assistant`/`tool`
///   elements; the `system` element also carries the cumulative usage attrs.
class Session {
  Session({
    required this.id,
    required this.sandbox,
    required this.createdAt,
    required this.updatedAt,
    this.toolCalls = 0,
    this.toolCallsLimit = 0,
    this.title = '',
    this.projectId = '',
    this.archivedAt,
    List<String>? tags,
    this.provider = '',
    this.model = '',
    this.mode = AgentMode.auto,
    this.kind = SessionKind.normal,
    this.isolateTasks = false,
    List<TaskItem>? tasks,
    this.thinkingReplyMode = ThinkingReplyMode.auto,
    this.webSearchEnabled = true,
    List<String>? skills,
    List<String>? tools,
    SessionParams? params,
    List<SessionMessage>? messages,
    this.cumulativeUsage = TokenUsage.empty,
    this.contextTokens,
  })  : tags = tags ?? <String>[],
        skills = skills ?? <String>[],
        tools = tools ?? <String>[],
        params = params ?? SessionParams(),
        tasks = tasks ?? <TaskItem>[],
        messages = messages ?? <SessionMessage>[];

  String id;
  String sandbox;
  DateTime createdAt;
  DateTime updatedAt;

  /// Cumulative number of tool calls made in this session.
  int toolCalls;

  /// Tool-call budget; `0` means tools are disabled for this session.
  int toolCallsLimit;

  String title;

  /// Owning project id (empty = standalone session).
  String projectId;

  /// When set, the session is archived and hidden from the active list.
  DateTime? archivedAt;
  List<String> tags;
  String provider;
  String model;

  /// Execution mode controlling tool-call approval.
  AgentMode mode;

  /// Normal conversation or task list (see [SessionKind]).
  SessionKind kind;
  bool isolateTasks;

  /// Task items of a [SessionKind.task] session.
  List<TaskItem> tasks;
  ThinkingReplyMode thinkingReplyMode;

  /// Whether `web_search` is passed in the request (manual per-send switch).
  bool webSearchEnabled;
  List<String> skills;
  List<String> tools;
  SessionParams params;
  List<SessionMessage> messages;

  /// Cumulative token usage across every assistant turn (stored on `<system>`).
  TokenUsage cumulativeUsage;

  /// `input + output` of the most recent assistant turn.
  int? contextTokens;

  bool get hasBudget => toolCallsLimit > 0;

  bool get isArchived => archivedAt != null;

  bool get isTaskSession => kind == SessionKind.task;

  TaskItem? taskById(String? id) {
    if (id == null) return null;
    for (final task in tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  /// 共享历史只在列表首项预填，独立历史则每项预填。
  /// 预置消息不计入 taskMessages，以免跳过任务首发或误判已有回复。
  Iterable<SessionMessage> taskHistory(String? taskId, {
    List<SessionMessage>? history,
  }) sync* {
    var inPrelude = isolateTasks || (tasks.isNotEmpty && tasks.first.id == taskId);
    for (final message in history ?? messages) {
      if (message.taskId != null) {
        inPrelude = false;
        if (message.taskId == taskId) yield message;
      } else if (message.role == MessageRole.system ||
          (inPrelude && (message.role == MessageRole.user ||
              message.role == MessageRole.assistant))) {
        yield message;
      }
    }
  }

  /// The conversation messages belonging to one task item.
  List<SessionMessage> taskMessages(String taskId) => messages
      .where((m) => m.role != MessageRole.system && m.taskId == taskId)
      .toList(growable: false);

  /// Whether the task item already has an assistant reply (i.e. it is not a
  /// freshly created task).
  bool taskHasReply(String taskId) =>
      taskMessages(taskId).any((m) => m.role == MessageRole.assistant);

  /// Task items that 「自动执行」 should run, in list order.
  ///
  /// Always excludes finished (`done`) tasks — a finished task is locked and
  /// must be re-opened by un-checking it (see the send lock). With
  /// [includeReplied] off (the default) tasks that already have an assistant
  /// reply are skipped too, so a run only covers what has never been run.
  List<TaskItem> autoRunCandidates({bool includeReplied = false}) => [
        for (final task in tasks)
          if (!task.done && (includeReplied || !taskHasReply(task.id))) task,
      ];

  /// Removes a task item together with every message tagged with it.
  void removeTask(String taskId) {
    tasks.removeWhere((t) => t.id == taskId);
    messages.removeWhere(
      (m) => m.role != MessageRole.system && m.taskId == taskId,
    );
    recomputeToolCalls();
    recomputeUsage();
    updatedAt = DateTime.now();
  }

  /// The system message; created lazily so cumulative usage always has a home.
  SessionMessage ensureSystem() {
    if (messages.isEmpty || messages.first.role != MessageRole.system) {
      messages.insert(0, SessionMessage(role: MessageRole.system, content: ''));
    }
    return messages.first;
  }

  String get systemPrompt => ensureSystem().content ?? '';

  set systemPrompt(String value) => ensureSystem().content = value;

  List<SessionMessage> get conversation => messages
      .where((m) => m.role != MessageRole.system)
      .toList(growable: false);

  /// Regenerates the cumulative usage from all assistant turns, and refreshes
  /// `contextTokens` from the last assistant turn.
  void recomputeUsage() {
    var total = TokenUsage.empty;
    TokenUsage last = TokenUsage.empty;
    var sawLast = false;
    for (final message in messages) {
      if (message.role == MessageRole.assistant && message.usage.isNotEmpty) {
        total = total.merge(message.usage);
        last = message.usage;
        sawLast = true;
      }
    }
    cumulativeUsage = total;
    contextTokens = sawLast ? last.contextTotal : null;
  }

  /// 会话累计耗时：每个「轮次」的时长之和，一轮 = 一条 user 消息（[sentAt]）
  /// 到该轮**最后一条** assistant（[receivedAt]）。
  ///
  /// 同一轮里的多条 assistant（工具往返会连续产生若干条）只按最后一条计一次，
  /// 否则前一轮的时间会被后面的 assistant 重复累计。时间戳来自已落盘的
  /// 消息，旧存档缺时间戳的轮次不计入（不猜）。
  Duration get totalAssistantDuration {
    var total = Duration.zero;
    DateTime? turnStart;
    DateTime? turnEnd;
    for (final message in messages) {
      switch (message.role) {
        case MessageRole.user:
          total += _turnSpan(turnStart, turnEnd);
          turnStart = message.sentAt;
          turnEnd = null;
        case MessageRole.assistant:
          final at = message.receivedAt;
          if (at != null) turnEnd = at;
        case MessageRole.system:
        case MessageRole.tool:
          break;
      }
    }
    return total + _turnSpan(turnStart, turnEnd);
  }

  static Duration _turnSpan(DateTime? start, DateTime? end) {
    if (start == null || end == null) return Duration.zero;
    final span = end.difference(start);
    return span.isNegative ? Duration.zero : span;
  }

  /// Counts tool calls from the message list (used after edits).
  void recomputeToolCalls() {
    var count = 0;
    for (final message in messages) {
      if (message.role == MessageRole.assistant) count += message.toolCalls.length;
    }
    toolCalls = count;
  }

  /// Clone keeping only the configuration (system prompt + settings), i.e. the
  /// state right before the first turn. Used for "clone before first turn".
  Session cloneEmpty() => _cloneWith(_messagesToSystem());

  /// Clone copying `system` + the first user element only.
  Session cloneToFirstUser() => _cloneWith(_messagesToFirstUser());

  /// Clone copying `system` + the first full exchange: the first user turn and
  /// every following message up to (but excluding) the next user turn.
  Session cloneWithFirstTurn() => _cloneWith(_messagesThroughFirstTurn());

  /// Clone copying the entire conversation verbatim.
  Session cloneFull() => _cloneWith(_copyAllMessages());

  /// Builds a new session (fresh id) copying this session's configuration and
  /// the given messages, recomputing the derived counters.
  Session _cloneWith(List<SessionMessage> messages) {
    final clone = Session(
      id: newId(),
      sandbox: sandbox,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      toolCallsLimit: toolCallsLimit,
      title: title,
      projectId: projectId,
      tags: List<String>.of(tags),
      provider: provider,
      model: model,
      mode: mode,
      kind: kind,
      isolateTasks: isolateTasks,
      tasks: [for (final task in tasks) TaskItem(
            id: task.id,
            title: task.title,
            content: task.content,
            done: task.done,
          )],
      thinkingReplyMode: thinkingReplyMode,
      webSearchEnabled: webSearchEnabled,
      skills: List<String>.of(skills),
      tools: List<String>.of(tools),
      params: params.copyWith(),
      // Copy into a growable list: the clone must stay mutable (e.g.
      // `ensureSystem` inserts the system message on save) even when the
      // caller passes a fixed/const list.
      messages: List<SessionMessage>.of(messages),
    );
    clone.recomputeToolCalls();
    clone.recomputeUsage();
    return clone;
  }

  /// The leading `system` message only (deep copy), so "clone before first
  /// turn" keeps the system prompt. Falls back to an empty system message when
  /// the source has none.
  List<SessionMessage> _messagesToSystem() {
    final first = messages.isEmpty ? null : messages.first;
    return [
      (first != null && first.role == MessageRole.system)
          ? _copyMessage(first)
          : SessionMessage(role: MessageRole.system, content: ''),
    ];
  }

  List<SessionMessage> _messagesToFirstUser() {
    final out = <SessionMessage>[];
    for (final message in messages) {
      if (message.role == MessageRole.system) {
        out.add(SessionMessage(
          role: MessageRole.system,
          content: message.content,
        ));
        continue;
      }
      if (message.role == MessageRole.user) {
        out.add(SessionMessage(
          role: MessageRole.user,
          id: newShortId(),
          content: message.content,
          sentAt: message.sentAt,
        ));
        break;
      }
    }
    if (out.isEmpty || out.first.role != MessageRole.system) {
      out.insert(0, SessionMessage(role: MessageRole.system, content: ''));
    }
    return out;
  }

  /// `system` messages plus the first user turn and every following message up
  /// to (but excluding) the next user turn.
  List<SessionMessage> _messagesThroughFirstTurn() {
    final out = <SessionMessage>[];
    var seenUser = false;
    for (final message in messages) {
      if (message.role == MessageRole.system) {
        out.add(_copyMessage(message));
        continue;
      }
      if (message.role == MessageRole.user) {
        if (seenUser) break; // second user turn starts the next exchange
        seenUser = true;
        out.add(_copyMessage(message));
        continue;
      }
      if (seenUser) out.add(_copyMessage(message));
    }
    if (out.isEmpty || out.first.role != MessageRole.system) {
      out.insert(0, SessionMessage(role: MessageRole.system, content: ''));
    }
    return out;
  }

  /// Deep copy of every message (fresh ids, independent tool-call lists).
  List<SessionMessage> _copyAllMessages() =>
      [for (final message in messages) _copyMessage(message)];

  static SessionMessage _copyMessage(SessionMessage message) => SessionMessage(
        role: message.role,
        id: message.id ?? newShortId(),
        content: message.content,
        reasoning: message.reasoning,
        reasoningMode: message.reasoningMode,
        toolCalls: [
          for (final call in message.toolCalls)
            ToolCallData(id: call.id, name: call.name, arguments: call.arguments),
        ],
        toolCallId: message.toolCallId,
        toolName: message.toolName,
        isError: message.isError,
        usage: message.usage,
        taskId: message.taskId,
        sentAt: message.sentAt,
        receivedAt: message.receivedAt,
      );

  Map<String, Object?> toJson() => pruneNulls(<String, Object?>{
        'id': id,
        'sandbox': sandbox,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'tool_calls': toolCalls,
        'tool_calls_limit': toolCallsLimit,
        'title': title,
        if (projectId.isNotEmpty) 'project': projectId,
        if (archivedAt != null) 'archived_at': archivedAt!.toUtc().toIso8601String(),
        if (tags.isNotEmpty) 'tags': tags,
        'provider': provider,
        'model': model,
        'mode': mode.wire,
        'kind': kind.wire,
        if (isolateTasks) 'isolate_tasks': true,
        if (tasks.isNotEmpty) 'tasks': tasks.map((t) => t.toJson()).toList(),
        'thinking_reply_mode': thinkingReplyMode.wire,
        'web_search_enabled': webSearchEnabled,
        if (skills.isNotEmpty) 'skills': skills,
        if (tools.isNotEmpty) 'tools': tools,
        'params': params.toJson(),
        'messages': messages.map((m) => m.toJson()).toList(),
      });

  factory Session.fromJson(Object? value, {required String sandbox}) {
    final json = asMap(value);
    return Session(
      id: asString(json['id']) ?? newId(),
      sandbox: asString(json['sandbox']) ?? sandbox,
      createdAt: DateTime.tryParse(asString(json['created_at']) ?? '') ?? DateTime.now(),
      updatedAt: DateTime.tryParse(asString(json['updated_at']) ?? '') ?? DateTime.now(),
      toolCalls: asInt(json['tool_calls']) ?? 0,
      toolCallsLimit: asInt(json['tool_calls_limit']) ?? 0,
      title: asString(json['title']) ?? '',
      projectId: asString(json['project']) ?? '',
      archivedAt: DateTime.tryParse(asString(json['archived_at']) ?? ''),
      tags: asStringList(json['tags']),
      provider: asString(json['provider']) ?? '',
      model: asString(json['model']) ?? '',
      mode: AgentMode.parse(asString(json['mode'])),
      kind: SessionKind.parse(asString(json['kind'])),
      isolateTasks: asBool(json['isolate_tasks']),
      tasks: asList(json['tasks']).map(TaskItem.fromJson).toList(),
      thinkingReplyMode: ThinkingReplyMode.parse(asString(json['thinking_reply_mode'])),
      webSearchEnabled: asBool(json['web_search_enabled'], fallback: true),
      skills: asStringList(json['skills']),
      tools: asStringList(json['tools']),
      params: SessionParams.fromJson(json['params']),
      messages: asList(json['messages']).map(SessionMessage.fromJson).toList(),
    )..recomputeUsage();
  }
}
