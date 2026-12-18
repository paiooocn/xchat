/// 扩展应用（外部 API / MCP）的数据模型与**纯逻辑**。
///
/// 这里没有 IO：读写盘在 `lib/data/extension_repository.dart`，MCP 连接在
/// `lib/agent/mcp/`。设计正文见 `docs/EXTENSION_APPS_DESIGN.md`。
///
/// 三条纪律（对应设计里的 I2/I3/I7，别在别处另写一份）：
/// * 工具名清洗只有一个函数 [extensionToolModelName]（稳定：同一 server 两次
///   连接得到同名，否则历史会话 XML 里的 `toolName` 断链）；
/// * 密钥脱敏只有一个函数 [redactSecrets]（结果文本 / 审批 arguments / 日志
///   四条路径共用）；
/// * 「槽位已配置」只有一个判据 [slotValueIsConfigured]（解析成功且去空白非空）。
library;

import '../core/json_utils.dart';

// ---------------------------------------------------------------- 类型

/// 扩展应用的接入类型（E1 stdio / E2 远程 MCP / E3 HTTP API 封装，三种均已接通）。
enum ExtensionKind {
  mcpStdio,
  mcpRemote,
  httpApi;

  static ExtensionKind parse(Object? value) => switch (value?.toString()) {
        'mcpRemote' => ExtensionKind.mcpRemote,
        'httpApi' => ExtensionKind.httpApi,
        _ => ExtensionKind.mcpStdio,
      };

  String get wire => name;

  String get label => switch (this) {
        ExtensionKind.mcpStdio => 'MCP · 本机进程',
        ExtensionKind.mcpRemote => 'MCP · 远程服务',
        ExtensionKind.httpApi => 'HTTP API 封装',
      };

  /// 是否已接通（E2 起三种都接通；保留该 getter 供「类型未接通」占位逻辑使用）。
  bool get isImplemented => true;

  /// 需要 spawn 子进程 ⇒ Android / iOS 上不可用（移动端只走远程 / 封装类型）。
  bool get needsSubprocess => this == ExtensionKind.mcpStdio;

  /// HTTP API 封装：模型每次调用 = 一次 HTTP 请求（没有长连接）。
  bool get isHttpApi => this == ExtensionKind.httpApi;
}

/// 运行状态（列表徽标与详情状态条共用同一口径）。
enum ExtensionStatus {
  disabled,
  unsupported,
  missingSlots,
  ready,
  connecting,
  running,
  error;

  String get label => switch (this) {
        ExtensionStatus.disabled => '已停用',
        ExtensionStatus.unsupported => '本机不可用',
        ExtensionStatus.missingSlots => '缺密钥',
        ExtensionStatus.ready => '就绪',
        ExtensionStatus.connecting => '连接中',
        ExtensionStatus.running => '运行中',
        ExtensionStatus.error => '失败',
      };
}

// ---------------------------------------------------------------- 槽位

/// 一个**具名环境变量**槽位。`isSecret` 决定是否掩码、能否有默认值。
class EnvSlot {
  EnvSlot({
    required this.name,
    this.label = '',
    this.help = '',
    this.isSecret = true,
    this.required = true,
    this.defaultValue = '',
  });

  String name;
  String label;
  String help;

  /// 密钥槽位：恒掩码显示、不允许默认值（I4）。
  bool isSecret;

  /// 必需：未解析 ⇒ 整个扩展的工具**不注入会话**（宁可不给模型）。
  bool required;

  /// 仅非密钥槽位可有默认值（I7 之外的唯一"隐式值"来源）。
  String defaultValue;

  /// 变量名合法性：POSIX 环境变量名形状。
  bool get hasValidName => RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name);

  /// 生效默认值：密钥项一律无默认值（防止把密钥写进可导出的定义文件）。
  String get effectiveDefault => isSecret ? '' : defaultValue.trim();

  EnvSlot copyWith({
    String? name,
    String? label,
    String? help,
    bool? isSecret,
    bool? required,
    String? defaultValue,
  }) =>
      EnvSlot(
        name: name ?? this.name,
        label: label ?? this.label,
        help: help ?? this.help,
        isSecret: isSecret ?? this.isSecret,
        required: required ?? this.required,
        defaultValue: defaultValue ?? this.defaultValue,
      );

  Map<String, Object?> toJson() => pruneNulls(<String, Object?>{
        'name': name.trim(),
        if (label.trim().isNotEmpty) 'label': label.trim(),
        if (help.trim().isNotEmpty) 'help': help.trim(),
        'secret': isSecret,
        'required': required,
        if (effectiveDefault.isNotEmpty) 'default': effectiveDefault,
      });

  static EnvSlot? fromJson(Object? value) {
    final json = asMap(value);
    final name = (asString(json['name']) ?? '').trim();
    if (name.isEmpty) return null;
    final isSecret = asBool(json['secret'], fallback: true);
    return EnvSlot(
      name: name,
      label: asString(json['label']) ?? '',
      help: asString(json['help']) ?? '',
      isSecret: isSecret,
      required: asBool(json['required'], fallback: true),
      // 密钥项的默认值即使被写进文件也**不采信**（同上）。
      defaultValue: isSecret ? '' : (asString(json['default']) ?? ''),
    );
  }
}

/// 「已配置」的唯一判据：解析到值且去空白后非空（I7）。
/// 空串 / 纯空白一律按缺失处理 —— 绝不静默替换成空串继续调用。
bool slotValueIsConfigured(String? value) => value != null && value.trim().isNotEmpty;

// ---------------------------------------------------------------- HTTP API 封装参数

/// HTTP 参数位置（设计 §4.5：path / query / body）。
const String kHttpParamPath = 'path';
const String kHttpParamQuery = 'query';
const String kHttpParamBody = 'body';
const List<String> kHttpParamLocations = <String>[
  kHttpParamPath,
  kHttpParamQuery,
  kHttpParamBody,
];

/// HTTP 参数类型（生成 JSON Schema 用）。
/// `object` / `array` 用于 body 里的嵌套结构（如 `input: {messages: [...]}`）——
/// 必须保持 JSON 对象/数组原样发出，不能序列化成字符串。
const List<String> kHttpParamTypes = <String>[
  'string',
  'integer',
  'number',
  'boolean',
  'object',
  'array',
];

/// 该参数类型是嵌套的 JSON 容器（对象 / 数组）。
bool isJsonContainerParamType(String type) => type == 'object' || type == 'array';

/// 支持的 HTTP 方法（固定列表，模型不能改）。
const List<String> kHttpMethods = <String>['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'];

/// HTTP API 封装的执行方式（每个接口选一种）：
/// * [kExtExecHttp]：宿主按参数表直接构建并发出 HTTP 请求（默认）；
/// * [kExtExecPreprocess]：先跑 Python 预处理脚本，把模型参数变换成参数表取值，
///   再由宿主统一校验 / allowlist / 发请求；
/// * [kExtExecScript]：由 Python 脚本完成整个调用（可多步 / 轮询，用 `xchat_api` helper）。
const String kExtExecHttp = 'http';
const String kExtExecPreprocess = 'preprocess';
const String kExtExecScript = 'script';
const List<String> kExtExecModes = <String>[
  kExtExecHttp,
  kExtExecPreprocess,
  kExtExecScript,
];

String extExecLabel(String mode) => switch (mode) {
      kExtExecPreprocess => '预处理脚本 + 宿主请求',
      kExtExecScript => 'Python 脚本直调',
      _ => '直接 HTTP',
    };

/// HTTP API 封装的一个**已声明的参数位**（模型只能填这里声明过的参数，I6）。
class HttpParamSpec {
  HttpParamSpec({
    required this.name,
    this.location = kHttpParamQuery,
    this.type = 'string',
    this.required = true,
    this.description = '',
    this.enumValues = const <String>[],
  });

  /// 参数名 = JSON Schema 属性名 = 模板里的 `{name}` 占位。
  String name;

  /// [kHttpParamPath] / [kHttpParamQuery] / [kHttpParamBody]。
  String location;

  /// [kHttpParamTypes] 之一。
  String type;

  bool required;
  String description;

  /// 非空即为枚举约束（取值必须命中）。
  List<String> enumValues;

  bool get hasValidName => RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name);
  bool get isPath => location == kHttpParamPath;
  bool get isBody => location == kHttpParamBody;

  HttpParamSpec copyWith({
    String? name,
    String? location,
    String? type,
    bool? required,
    String? description,
    List<String>? enumValues,
  }) =>
      HttpParamSpec(
        name: name ?? this.name,
        location: location ?? this.location,
        type: type ?? this.type,
        required: required ?? this.required,
        description: description ?? this.description,
        enumValues: enumValues ?? this.enumValues,
      );

  Map<String, Object?> toJson() => pruneNulls(<String, Object?>{
        'name': name.trim(),
        'in': location,
        'type': type,
        'required': required,
        if (description.trim().isNotEmpty) 'description': description.trim(),
        if (enumValues.isNotEmpty) 'enum': enumValues,
      });

  static HttpParamSpec? fromJson(Object? value) {
    final json = asMap(value);
    final name = (asString(json['name']) ?? '').trim();
    if (name.isEmpty) return null;
    final location = asString(json['in']) ?? kHttpParamQuery;
    final type = asString(json['type']) ?? 'string';
    return HttpParamSpec(
      name: name,
      location: kHttpParamLocations.contains(location) ? location : kHttpParamQuery,
      type: kHttpParamTypes.contains(type) ? type : 'string',
      required: asBool(json['required'], fallback: true),
      description: asString(json['description']) ?? '',
      enumValues: asStringList(json['enum']),
    );
  }
}

// ---------------------------------------------------------------- 工具

/// 扩展暴露给 Agent 的一个工具（MCP tool 或 REST 接口）。
class ExtensionToolState {
  ExtensionToolState({
    required this.name,
    this.description = '',
    Map<String, Object?>? inputSchema,
    this.enabled = false,
    this.approvalLevel,
    this.gone = false,
    this.strippedFields = const <String>[],
    this.calls = 0,
    this.custom = false,
    this.httpMethod = 'GET',
    this.urlTemplate = '',
    List<HttpParamSpec>? params,
    this.bodyTemplate = '',
    List<String>? imageResultPaths,
    this.execMode = kExtExecHttp,
    this.scriptFile = '',
    this.preprocess = '',
    this.suggestScript = false,
  })  : inputSchema = inputSchema ?? const <String, Object?>{},
        params = params ?? <HttpParamSpec>[],
        imageResultPaths = imageResultPaths ?? <String>[];

  /// server 侧原名（模型看到的是 [ExtensionApp.modelToolName] 清洗后的名字）。
  /// HTTP 封装的接口名由用户在编辑器里改，所以不是 final。
  String name;

  /// 说明：默认取 server 原文，用户可覆写（覆写后同步清单不覆盖它）。
  String description;

  /// 原始 inputSchema（存档用；发给模型前还要过一次 [stripSecretFields]）。
  Map<String, Object?> inputSchema;

  bool enabled;

  /// `null` = 用扩展的 [ExtensionApp.approvalDefault]。
  int? approvalLevel;

  /// server 已不再上报该工具：保留名字与记录供历史会话对齐，**不静默删除**。
  bool gone;

  /// I2：从模型可见 schema 里剔除掉的鉴权字段名（可复现"密钥不是参数"）。
  List<String> strippedFields;

  int calls;

  /// 说明被用户覆写过：同步工具清单时**不**用 server 原文覆盖它。
  bool custom;

  /// HTTP API 封装：方法 / URL 模板 / 参数表 / 固定 body 模板。
  /// （MCP 工具这些字段恒为默认值，只有 `urlTemplate` 非空才是 HTTP 接口。）
  String httpMethod;
  String urlTemplate;
  List<HttpParamSpec> params;
  String bodyTemplate;

  /// HTTP API 封装：响应 JSON 里图片结果的字段路径（可空 = 自动识别常见图片字段；
  /// 支持 `output.choices[].message.content[].image` 这种数组展开写法）。
  /// 命中后宿主自动下载到沙箱 `downloads/` 并挂成工具消息的图像附件。
  List<String> imageResultPaths;

  /// HTTP API 封装：执行方式（[kExtExecHttp] / [kExtExecPreprocess] / [kExtExecScript]）。
  String execMode;

  /// 脚本文件名（相对 `extensions/scripts/<appId>/`；空 = 按工具名派生）。
  String scriptFile;

  /// 预处理/脚本说明（人写或从接口文档导入；会拼进发给模型的说明里）。
  String preprocess;

  /// **不落盘**：导入时启发式判断「该接口建议用脚本执行」（只在导入预览里显示徽标）。
  bool suggestScript;

  /// 该工具是不是一个 HTTP 接口定义。
  bool get isHttpEndpoint => urlTemplate.trim().isNotEmpty;

  /// 该接口是否由脚本执行（预处理或脚本直调）。
  bool get isScripted =>
      execMode == kExtExecPreprocess || execMode == kExtExecScript;

  ExtensionToolState copyWith({
    String? name,
    String? description,
    Map<String, Object?>? inputSchema,
    bool? enabled,
    int? approvalLevel,
    bool? gone,
    List<String>? strippedFields,
    int? calls,
    bool? custom,
    String? httpMethod,
    String? urlTemplate,
    List<HttpParamSpec>? params,
    String? bodyTemplate,
    List<String>? imageResultPaths,
    String? execMode,
    String? scriptFile,
    String? preprocess,
    bool? suggestScript,
  }) =>
      ExtensionToolState(
        name: name ?? this.name,
        description: description ?? this.description,
        inputSchema: inputSchema ?? this.inputSchema,
        enabled: enabled ?? this.enabled,
        approvalLevel: approvalLevel ?? this.approvalLevel,
        gone: gone ?? this.gone,
        strippedFields: strippedFields ?? this.strippedFields,
        calls: calls ?? this.calls,
        custom: custom ?? this.custom,
        httpMethod: httpMethod ?? this.httpMethod,
        urlTemplate: urlTemplate ?? this.urlTemplate,
        params: params ?? this.params,
        bodyTemplate: bodyTemplate ?? this.bodyTemplate,
        imageResultPaths: imageResultPaths ?? this.imageResultPaths,
        execMode: execMode ?? this.execMode,
        scriptFile: scriptFile ?? this.scriptFile,
        preprocess: preprocess ?? this.preprocess,
        suggestScript: suggestScript ?? this.suggestScript,
      );

  Map<String, Object?> toJson() => pruneNulls(<String, Object?>{
        'name': name,
        if (description.isNotEmpty) 'description': description,
        if (custom) 'custom': true,
        if (inputSchema.isNotEmpty) 'input_schema': inputSchema,
        'enabled': enabled,
        'approval': approvalLevel,
        if (gone) 'gone': true,
        if (strippedFields.isNotEmpty) 'stripped': strippedFields,
        if (calls > 0) 'calls': calls,
        if (_hasHttpFields) 'method': httpMethod.trim().toUpperCase(),
        if (_hasHttpFields) 'url': urlTemplate.trim(),
        if (params.isNotEmpty) 'params': params.map((param) => param.toJson()).toList(),
        if (bodyTemplate.trim().isNotEmpty) 'body': bodyTemplate.trim(),
        if (imageResultPaths.isNotEmpty)
          'image_paths': imageResultPaths
              .map((path) => path.trim())
              .where((path) => path.isNotEmpty)
              .toList(),
        if (execMode != kExtExecHttp) 'exec': execMode,
        if (scriptFile.trim().isNotEmpty) 'script': scriptFile.trim(),
        if (preprocess.trim().isNotEmpty) 'preprocess': preprocess.trim(),
      });

  /// 是否有 HTTP 封装字段需要落盘（MCP 工具恒为 false ⇒ 旧文件字节不变）。
  bool get _hasHttpFields =>
      urlTemplate.trim().isNotEmpty ||
      params.isNotEmpty ||
      bodyTemplate.trim().isNotEmpty ||
      imageResultPaths.isNotEmpty ||
      execMode != kExtExecHttp ||
      scriptFile.trim().isNotEmpty ||
      preprocess.trim().isNotEmpty ||
      httpMethod.trim().toUpperCase() != 'GET';

  static ExtensionToolState? fromJson(Object? value) {
    final json = asMap(value);
    final name = (asString(json['name']) ?? '').trim();
    if (name.isEmpty) return null;
    final approval = asInt(json['approval']);
    return ExtensionToolState(
      name: name,
      description: asString(json['description']) ?? '',
      inputSchema: asMap(json['input_schema']),
      enabled: asBool(json['enabled']),
      approvalLevel: approval?.clamp(0, 3),
      gone: asBool(json['gone']),
      strippedFields: asStringList(json['stripped']),
      calls: asInt(json['calls']) ?? 0,
      custom: asBool(json['custom']),
      httpMethod: (asString(json['method']) ?? 'GET').trim().toUpperCase(),
      urlTemplate: asString(json['url']) ?? '',
      params: <HttpParamSpec>[
        for (final entry in asList(json['params'])) ?HttpParamSpec.fromJson(entry),
      ],
      bodyTemplate: asString(json['body']) ?? '',
      imageResultPaths: asStringList(json['image_paths']),
      execMode: kExtExecModes.contains(asString(json['exec']))
          ? asString(json['exec'])!
          : kExtExecHttp,
      scriptFile: asString(json['script']) ?? '',
      preprocess: asString(json['preprocess']) ?? '',
    );
  }
}

// ---------------------------------------------------------------- 扩展

/// 一个扩展应用的完整定义。**这里面不允许出现任何密钥值**
/// （只有 `${VAR}` 引用与槽位声明；值在 vault / 系统环境变量里）。
class ExtensionApp {
  ExtensionApp({
    required this.id,
    required this.slug,
    required this.name,
    this.description = '',
    this.guide = '',
    this.kind = ExtensionKind.mcpStdio,
    this.executable = '',
    this.args = const <String>[],
    this.env = const <String, String>{},
    this.url = '',
    this.headers = const <String, String>{},
    this.workingDirectory = '',
    this.connectTimeoutSeconds = 90,
    this.callTimeoutSeconds = 60,
    this.idleRecycleMinutes = 5,
    this.keepAlive = false,
    this.approvalDefault = 2,
    this.enabled = true,
    this.slots = const <EnvSlot>[],
    this.tools = const <ExtensionToolState>[],
  });

  final String id;

  /// 工具名前缀（`<slug>__<tool>`），只含 `[a-z0-9_]`。
  String slug;
  String name;

  /// 只给人看的说明（不发给模型）。
  String description;

  /// **给模型的使用说明 / 典型流程**（会拼进每个工具的 description 发给 LLM，见
  /// [extensionToolModelDescription]；太长会截断到 [kExtGuideMaxChars]）。
  String guide;

  ExtensionKind kind;

  String executable;

  /// 参数逐项存（不做整串切分：Windows 引号歧义见 GOTCHAS 里 shell 的教训）。
  List<String> args;

  /// 额外注入子进程的变量：`VAR -> 值模板`（模板里可写 `${OTHER}`）。
  Map<String, String> env;

  /// 远程 MCP 的服务地址 / HTTP API 封装的基础地址（都可写 `${VAR}`）。
  String url;

  /// 远程 MCP 与 HTTP API 封装的请求头（值可写 `${VAR}`，如
  /// `Authorization: Bearer ${TAVILY_API_KEY}`）。**这里不许出现真值**。
  Map<String, String> headers;

  /// 空 = 跟随会话 sandbox（P12）。
  String workingDirectory;

  int connectTimeoutSeconds;
  int callTimeoutSeconds;

  /// 空闲多久回收连接（P5：默认 5 分钟；`keepAlive` 时忽略）。
  int idleRecycleMinutes;
  bool keepAlive;

  /// 扩展工具的默认审批等级（P3：默认 2 = 普通/自动都要确认）。
  int approvalDefault;
  bool enabled;

  List<EnvSlot> slots;
  List<ExtensionToolState> tools;

  // -------------------------------------------------- 派生（纯计算）

  /// 模型侧工具名（只有已启用的工具）。
  String modelToolName(String toolName) => extensionToolModelName(slug, toolName);

  /// 该扩展提供给会话的工具名（已启用且未下线）。
  List<String> get offeredModelToolNames => [
        for (final tool in tools)
          if (tool.enabled && !tool.gone) modelToolName(tool.name),
      ];

  /// 所有出现在「会被送出去」的字段里的 `${VAR}` 引用（去重、按首次出现排序）。
  List<String> get varRefs {
    final texts = <String>[
      executable,
      url,
      ...args,
      ...env.keys.map((key) => '\${$key}'),
      ...env.values,
      ...headers.values,
      for (final tool in tools) ...[
        tool.urlTemplate,
        tool.bodyTemplate,
      ],
    ];
    return scanVarRefs(texts);
  }

  /// HTTP API 封装是否至少声明了一个可用地址（基础地址或接口 URL 模板）。
  bool get hasHttpEndpoint =>
      url.trim().isNotEmpty ||
      tools.any((tool) => !tool.gone && tool.isHttpEndpoint);

  ExtensionToolState? toolByName(String toolName) {
    for (final tool in tools) {
      if (tool.name == toolName) return tool;
    }
    return null;
  }

  EnvSlot? slot(String name) {
    for (final slot in slots) {
      if (slot.name == name) return slot;
    }
    return null;
  }

  ExtensionApp copyWith({
    String? slug,
    String? name,
    String? description,
    String? guide,
    ExtensionKind? kind,
    String? executable,
    List<String>? args,
    Map<String, String>? env,
    String? url,
    Map<String, String>? headers,
    String? workingDirectory,
    int? connectTimeoutSeconds,
    int? callTimeoutSeconds,
    int? idleRecycleMinutes,
    bool? keepAlive,
    int? approvalDefault,
    bool? enabled,
    List<EnvSlot>? slots,
    List<ExtensionToolState>? tools,
  }) =>
      ExtensionApp(
        id: id,
        slug: slug ?? this.slug,
        name: name ?? this.name,
        description: description ?? this.description,
        guide: guide ?? this.guide,
        kind: kind ?? this.kind,
        executable: executable ?? this.executable,
        args: args ?? this.args,
        env: env ?? this.env,
        url: url ?? this.url,
        headers: headers ?? this.headers,
        workingDirectory: workingDirectory ?? this.workingDirectory,
        connectTimeoutSeconds: connectTimeoutSeconds ?? this.connectTimeoutSeconds,
        callTimeoutSeconds: callTimeoutSeconds ?? this.callTimeoutSeconds,
        idleRecycleMinutes: idleRecycleMinutes ?? this.idleRecycleMinutes,
        keepAlive: keepAlive ?? this.keepAlive,
        approvalDefault: approvalDefault ?? this.approvalDefault,
        enabled: enabled ?? this.enabled,
        slots: slots ?? this.slots,
        tools: tools ?? this.tools,
      );

  Map<String, Object?> toJson() => pruneNulls(<String, Object?>{
        'id': id,
        'slug': slug,
        'name': name,
        if (description.trim().isNotEmpty) 'description': description.trim(),
        if (guide.trim().isNotEmpty) 'guide': guide.trim(),
        'kind': kind.wire,
        if (executable.trim().isNotEmpty) 'executable': executable.trim(),
        'args': args,
        'env': env,
        if (url.trim().isNotEmpty) 'url': url.trim(),
        if (headers.isNotEmpty) 'headers': headers,
        if (workingDirectory.trim().isNotEmpty) 'cwd': workingDirectory.trim(),
        'connect_timeout': connectTimeoutSeconds,
        'call_timeout': callTimeoutSeconds,
        'idle_recycle': idleRecycleMinutes,
        'keep_alive': keepAlive,
        'approval_default': approvalDefault,
        'enabled': enabled,
        'slots': slots.map((slot) => slot.toJson()).toList(),
        'tools': tools.map((tool) => tool.toJson()).toList(),
      });

  static ExtensionApp? fromJson(Object? value) {
    final json = asMap(value);
    final id = (asString(json['id']) ?? '').trim();
    if (id.isEmpty) return null;
    final name = (asString(json['name']) ?? '').trim();
    return ExtensionApp(
      id: id,
      slug: sanitizeExtensionSlug(asString(json['slug']) ?? ''),
      name: name.isEmpty ? id : name,
      description: asString(json['description']) ?? '',
      guide: asString(json['guide']) ?? '',
      kind: ExtensionKind.parse(json['kind']),
      executable: asString(json['executable']) ?? '',
      args: asStringList(json['args']),
      env: <String, String>{
        for (final entry in asMap(json['env']).entries)
          if (entry.key.trim().isNotEmpty) entry.key.trim(): entry.value?.toString() ?? '',
      },
      url: asString(json['url']) ?? '',
      headers: <String, String>{
        for (final entry in asMap(json['headers']).entries)
          if (entry.key.trim().isNotEmpty) entry.key.trim(): entry.value?.toString() ?? '',
      },
      workingDirectory: asString(json['cwd']) ?? '',
      connectTimeoutSeconds: (asInt(json['connect_timeout']) ?? 90).clamp(5, 600),
      callTimeoutSeconds: (asInt(json['call_timeout']) ?? 60).clamp(5, 600),
      idleRecycleMinutes: (asInt(json['idle_recycle']) ?? 5).clamp(0, 240),
      keepAlive: asBool(json['keep_alive']),
      approvalDefault: (asInt(json['approval_default']) ?? 2).clamp(0, 3),
      enabled: asBool(json['enabled'], fallback: true),
      slots: <EnvSlot>[
        for (final entry in asList(json['slots'])) ?EnvSlot.fromJson(entry),
      ],
      tools: <ExtensionToolState>[
        for (final entry in asList(json['tools'])) ?ExtensionToolState.fromJson(entry),
      ],
    );
  }
}

// ---------------------------------------------------------------- 发给模型的说明

/// `guide` 拼进工具说明时的长度上限（每个工具都带一份，防上下文失控）。
const int kExtGuideMaxChars = 500;

/// **发给 LLM 的工具说明**（唯一出处：`ExtensionHub._makeTool` 与「查看发给 Agent 的
/// 说明」弹窗共用同一份，弹窗里看到什么模型就看到什么）。
///
/// 内容：HTTP 封装的 `HTTP <METHOD> <URL 模板>`（模板里的 `${VAR}` 只有名字、没有值）+
/// 固定 body 模板（如有）+ 用户写的工具说明 + 扩展的「使用说明 / 典型流程」（截断）+
/// 鉴权声明。**不含任何密钥值**（值只由宿主在请求头/模板里注入）。
String extensionToolModelDescription(
  ExtensionApp app,
  ExtensionToolState tool, {
  bool includeGuide = true,
}) {
  final parts = <String>[];
  if (app.kind == ExtensionKind.httpApi) {
    final template = tool.urlTemplate.trim().isEmpty
        ? app.url.trim()
        : tool.urlTemplate.trim();
    if (template.isNotEmpty) {
      final summary = template.length > 160 ? '${template.substring(0, 160)}…' : template;
      parts.add('HTTP ${tool.httpMethod.trim().toUpperCase()} $summary');
    }
    final body = tool.bodyTemplate.trim();
    if (body.isNotEmpty) {
      final clipped = body.length > 200 ? '${body.substring(0, 200)}…' : body;
      parts.add('固定 body 模板（宿主自动合并，可被同名参数覆盖）：$clipped');
    }
    if (tool.execMode == kExtExecPreprocess) {
      parts.add('执行方式：宿主先运行 Python 预处理脚本把参数变换后，再请求该接口。');
    } else if (tool.execMode == kExtExecScript) {
      parts.add('执行方式：宿主运行 Python 脚本完成该接口调用（可多步/轮询）。');
    }
    final preprocess = tool.preprocess.trim();
    if (preprocess.isNotEmpty) {
      final clipped =
          preprocess.length > 300 ? '${preprocess.substring(0, 300)}…' : preprocess;
      parts.add('预处理说明：$clipped');
    }
  }
  final desc = tool.description.trim();
  if (desc.isNotEmpty) parts.add(desc);
  final guide = includeGuide ? app.guide.trim() : '';
  if (guide.isNotEmpty) {
    final clipped = guide.length > kExtGuideMaxChars
        ? '${guide.substring(0, kExtGuideMaxChars)}…'
        : guide;
    parts.add('使用说明：$clipped');
  }
  parts.add('（扩展「${app.name}」提供，鉴权由宿主注入，不要在参数里提供密钥）');
  return parts.join('\n');
}

// ---------------------------------------------------------------- 命名

/// 工具名分隔符（P2）。
const String kExtToolSeparator = '__';

/// slug 上限：留出空间给工具名，整名仍要 ≤64。
const int kExtSlugMaxChars = 20;

/// 模型侧工具名硬上限（OpenAI 兼容 `^[a-zA-Z0-9_-]{1,64}$`）。
const int kExtToolNameMaxChars = 64;

/// 清洗 slug：小写、只留 `[a-z0-9_]`、长度截到 [kExtSlugMaxChars]。
String sanitizeExtensionSlug(String raw) {
  var out = raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_]+'), '_')
      .replaceAll(RegExp(r'_+'), '_');
  out = out.replaceAll(RegExp(r'^_+|_+$'), '');
  if (out.length > kExtSlugMaxChars) out = out.substring(0, kExtSlugMaxChars);
  return out;
}

/// 模型侧工具名：`<slug>__<tool>`，非法字符替换为 `_`，超长时**确定性截断**。
///
/// 必须稳定（同一输入永远同一输出）：历史会话 XML 里存的就是这个名字，
/// 换算法等于让老会话的工具调用记录失去对应。
String extensionToolModelName(String slug, String toolName) {
  final clean = toolName.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
  final prefix = slug.trim().isEmpty ? 'ext' : slug;
  var name = '$prefix$kExtToolSeparator$clean';
  if (name.length > kExtToolNameMaxChars) {
    // 尾部加 6 位散列，保证不同长名字不会撞成同一个。
    final hash = _fnv1a6(name);
    name = '${name.substring(0, kExtToolNameMaxChars - 7)}_$hash';
  }
  return name.replaceAll(RegExp(r'^_+|_+$'), '');
}

/// 36 进制短散列（FNV-1a 变体，只用于名字去歧义，不做安全用途）。
String _fnv1a6(String input) {
  var hash = 0x811c9dc5;
  for (final code in input.codeUnits) {
    hash = (hash ^ code) & 0xFFFFFFFF;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(36).padLeft(6, '0').substring(0, 6);
}

// ---------------------------------------------------------------- 变量引用

/// `${VAR}` 的形状（不做 shell 展开、不做嵌套、不做默认值语法）。
final RegExp kExtVarRefPattern = RegExp(r'\$\{([A-Za-z_][A-Za-z0-9_]*)\}');

/// 扫描若干文本里出现的所有 `${VAR}` 引用（去重、保持首次出现顺序）。
List<String> scanVarRefs(Iterable<String> texts) {
  final seen = <String>{};
  final out = <String>[];
  for (final text in texts) {
    for (final match in kExtVarRefPattern.allMatches(text)) {
      final name = match.group(1)!;
      if (seen.add(name)) out.add(name);
    }
  }
  return out;
}

/// 一个扩展的槽位解析结果（真实值只在内存里，别存盘、别打日志）。
class SlotResolution {
  SlotResolution({
    required this.values,
    required this.sources,
    this.missing = const <String>[],
  });

  /// 变量名 → 值（包含非密钥项）。
  final Map<String, String> values;

  /// 变量名 → 来源标签（系统环境变量 / 应用内保管库 / 默认值）。
  final Map<String, String> sources;

  /// **必需**且未解析到的变量名。非空 ⇒ 该扩展不可调用。
  final List<String> missing;

  bool get isUsable => missing.isEmpty;

  /// 只有密钥项的值（脱敏要扫的就是这一批）。
  Map<String, String> secretsFor(Iterable<String> names) => <String, String>{
        for (final entry in values.entries)
          if (names.contains(entry.key) && entry.value.trim().isNotEmpty)
            entry.key: entry.value,
      };
}

/// 槽位来源标签（与 UI 徽标一致，只有一个出处）。
const String kExtSourceSystemEnv = '系统环境变量';
const String kExtSourceVault = '应用内保管库';
const String kExtSourceDefault = '默认值';
const String kExtSourceMissing = '未解析';

/// 解析顺序：**系统环境变量 → 应用内保管库 → 槽位默认值**。
///
/// [env] 由调用方注入（测试可假造）；移动端通常为空表 ⇒ 一律落保管库。
SlotResolution resolveSlots({
  required ExtensionApp app,
  required Map<String, String> vault,
  required Map<String, String> env,
}) {
  final values = <String, String>{};
  final sources = <String, String>{};
  final missing = <String>[];
  // 已声明的槽位 + 配置里引用但没声明的变量（后者按「必需」处理：
  // 引用了就说明要用，静默留空只会换来一次难排查的外部 401）。
  final declared = <String, EnvSlot>{for (final slot in app.slots) slot.name: slot};
  final names = <String>{...app.slots.map((slot) => slot.name), ...app.varRefs};
  for (final name in names) {
    final slot = declared[name];
    if (slot != null && !slot.hasValidName) {
      // 变量名本身不合法（手改过文件）⇒ 按缺失处理，绝不拿它去注入。
      sources[name] = kExtSourceMissing;
      missing.add(name);
      continue;
    }
    final fromEnv = env[name];
    final fromVault = vault[name];
    String? value;
    String? source;
    if (slotValueIsConfigured(fromEnv)) {
      value = fromEnv!.trim();
      source = kExtSourceSystemEnv;
    } else if (slotValueIsConfigured(fromVault)) {
      value = fromVault!.trim();
      source = kExtSourceVault;
    } else if (slot != null && !slot.isSecret && slotValueIsConfigured(slot.defaultValue)) {
      // 默认值只服务非密钥项（密钥不落可导出的定义文件）。
      value = slot.defaultValue.trim();
      source = kExtSourceDefault;
    }
    if (value == null) {
      sources[name] = kExtSourceMissing;
      // 未声明的引用按「必需」处理：引用了就说明要用。
      if (slot?.required ?? true) missing.add(name);
      continue;
    }
    values[name] = value;
    sources[name] = source!;
  }
  return SlotResolution(values: values, sources: sources, missing: missing);
}

/// 把 `${VAR}` 替换成值。**任一引用解析不到就抛 [ExtensionVarMissing]**
/// （绝不留下空串，见 I7）。
String applyVarTemplate(String template, Map<String, String> values) {
  final missing = <String>[];
  final out = template.replaceAllMapped(kExtVarRefPattern, (match) {
    final name = match.group(1)!;
    final value = values[name];
    if (!slotValueIsConfigured(value)) {
      missing.add(name);
      return match.group(0)!;
    }
    return value!;
  });
  if (missing.isNotEmpty) throw ExtensionVarMissing(missing);
  return out;
}

/// 哪些引用缺值（不抛异常的探测版，给 UI 用）。
List<String> missingRefs(String template, Map<String, String> values) => [
      for (final name in scanVarRefs([template]))
        if (!slotValueIsConfigured(values[name])) name,
    ];

/// 槽位解析失败（调用侧必须翻成人话，别把异常抛给模型）。
class ExtensionVarMissing implements Exception {
  ExtensionVarMissing(this.names);

  final List<String> names;

  String get varList => names.join(' / ');

  /// 给用户看的文案（同时是工具结果里的失败说明）。
  String messageFor(String extensionName) =>
      '扩展「$extensionName」缺少环境变量 $varList，未执行调用'
      '（不会用空值继续请求）。';

  @override
  String toString() => 'ExtensionVarMissing(${names.join(', ')})';
}

// ---------------------------------------------------------------- 密钥字段

/// 名字里出现这些**词元** ⇒ 视为鉴权字段，从模型可见的 schema 中剔除（I2）。
const Set<String> kExtSecretTokens = <String>{
  'key',
  'apikey',
  'token',
  'secret',
  'password',
  'passwd',
  'credential',
  'authorization',
  'auth',
  'bearer',
  'signature',
};

/// 字段名是否"像鉴权字段"：按非字母数字切词后逐词元比对。
/// （用词元而不是 `contains`，否则 `monkey` / `keyboard` 会被误伤。）
bool isSecretLikeField(String fieldName) {
  final tokens = fieldName
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((token) => token.isNotEmpty);
  return tokens.any(kExtSecretTokens.contains);
}

/// 从 inputSchema 里剔除鉴权字段（I2）：模型看不到、也就不会去填。
///
/// 返回清洗后的 schema 与被剔除的字段名（存进 [ExtensionToolState.strippedFields]
/// 让 UI 能解释"为什么少了一个参数"）。properties / required 两处都要动。
({Map<String, Object?> schema, List<String> removed}) stripSecretFields(
  Map<String, Object?> schema,
) {
  final removed = <String>[];
  final properties = asMap(schema['properties']);
  if (properties.isEmpty) {
    return (schema: schema, removed: removed);
  }
  final kept = <String, Object?>{};
  properties.forEach((key, value) {
    if (isSecretLikeField(key)) {
      removed.add(key);
    } else {
      kept[key] = value;
    }
  });
  final next = Map<String, Object?>.of(schema);
  next['properties'] = kept;
  final required = asStringList(schema['required'])
      .where((name) => !isSecretLikeField(name))
      .toList();
  if (required.isEmpty) {
    next.remove('required');
  } else {
    next['required'] = required;
  }
  return (schema: next, removed: removed);
}

/// 模型硬要在 arguments 里塞鉴权字段时丢弃它们（I2 的第二道闸）。
Map<String, Object?> dropSecretArguments(Map<String, Object?> arguments) {
  if (arguments.isEmpty) return arguments;
  return <String, Object?>{
    for (final entry in arguments.entries)
      if (!isSecretLikeField(entry.key)) entry.key: entry.value,
  };
}

/// 说明文本里疑似含密钥（I1 的入库检查）：命中已知 secret 值才算，
/// 不做"高熵猜测"（误报会把用户搞晕）。
bool descriptionMentionsSecret(String text, Map<String, String> secrets) {
  for (final value in secrets.values) {
    if (value.length >= 16 && text.contains(value)) return true;
  }
  return false;
}

// ---------------------------------------------------------------- 脱敏 / 掩码

/// 参与脱敏的 secret 最短长度：短于它的串误伤率太高（且这类"key"通常不是真凭据）。
const int kExtRedactMinLength = 8;

/// 结果文本里的密钥替换（I3）。占位符带变量名，排查时还能对上号。
///
/// 长值先替换，避免短值是长值子串时留下残渣。
String redactSecrets(String text, Map<String, String> secrets) {
  if (text.isEmpty || secrets.isEmpty) return text;
  final entries = secrets.entries
      .where((entry) => entry.value.trim().length >= kExtRedactMinLength)
      .toList()
    ..sort((a, b) => b.value.length.compareTo(a.value.length));
  var out = text;
  for (final entry in entries) {
    if (!out.contains(entry.value)) continue;
    out = out.replaceAll(entry.value, '‹已脱敏:${entry.key}›');
  }
  return out;
}

/// 掩码显示（I4）：固定点位 + 后 4 位。永远不要把值本身交给 UI 文本组件。
String maskSecret(String value) {
  if (value.trim().isEmpty) return '——';
  final tail = value.length <= 4 ? '' : value.substring(value.length - 4);
  return '••••••••$tail';
}

// ---------------------------------------------------------------- 定义导出

/// 可安全导出/分享的扩展定义：**只有 `${VAR}` 引用，没有任何值**（I5）。
///
/// [scripts] 是 `appId → (脚本文件名 → 脚本文本)`：脚本化接口的脚本随定义一起
/// 导出（脚本本身不应含密钥；泄漏自检也会扫脚本目录）。
Map<String, Object?> extensionExportPayload(
  List<ExtensionApp> apps, {
  Map<String, Map<String, String>> scripts = const <String, Map<String, String>>{},
}) =>
    <String, Object?>{
      'version': 1,
      'note': r'不含任何密钥值；变量以 ${VAR} 引用的形式保留',
      'extensions': [
        for (final app in apps)
          <String, Object?>{
            ...app.toJson(),
            if ((scripts[app.id] ?? const <String, String>{}).isNotEmpty)
              'scripts': scripts[app.id],
          },
      ],
    };
