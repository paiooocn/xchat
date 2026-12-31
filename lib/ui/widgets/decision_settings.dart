import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../agent/workspace/qianwen_decision.dart';
import '../../models/decision_config.dart';
import '../../state/app_state.dart';

class DecisionSettings extends StatelessWidget {
  const DecisionSettings({super.key});
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cfg = app.config.decision;
    final service = cfg.resolve(app.config.providers);
    return ListTile(
      leading: const Icon(Icons.account_tree_outlined),
      title: const Text('智能体决策模型'),
      subtitle: Text(
        cfg.enabled && service != null
            ? '本地优先 · ${service.name} · decision-model'
            : '本地路由 · 聊天模型派发任务',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () =>
          showDialog<void>(context: context, builder: (_) => _Settings(app)),
    );
  }
}

class _Settings extends StatefulWidget {
  const _Settings(this.app);
  final AppState app;
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  AppState get app => widget.app;
  late final initial = app.config.decision;
  late String? id = initial.resolve(app.config.providers)?.id;
  late bool enabled = initial.enabled && id != null, tools = initial.tools;
  late bool focused = initial.focused;
  late int seconds = initial.seconds,
      projects = initial.maxProjects,
      capabilities = initial.maxTools;
  late double threshold = initial.threshold, price = initial.price;
  final form = GlobalKey<FormState>();
  bool busy = false;
  String status = '';
  @override
  void initState() {
    super.initState();
    app.decisionUsage.load();
  }

  DecisionConfig get config => DecisionConfig(
    enabled: enabled,
    providerId: id ?? '',
    tools: tools,
    focused: focused,
    seconds: seconds,
    threshold: threshold,
    price: price,
    maxProjects: projects,
    maxTools: capabilities,
  );
  Future<void> run(bool probe) async {
    if (!form.currentState!.validate()) return;
    final cfg = config;
    final provider = cfg.resolve(app.config.providers);
    if (probe || enabled) {
      try {
        if (provider == null || provider.apiKey.trim().isEmpty) {
          throw const DecisionFailure('请选择已配置密钥的服务');
        }
        QianwenDecision.endpoint(provider.baseUrl);
      } on DecisionFailure catch (e) {
        setState(() => status = e.message);
        return;
      }
    }
    setState(() {
      busy = true;
      status = '';
    });
    try {
      if (probe) {
        final q = QianwenDecision(
          provider!,
          timeout: Duration(seconds: seconds),
        );
        final watch = Stopwatch()..start();
        var ok = false;
        try {
          await q.probe();
          ok = true;
          status = '连接成功 · ${watch.elapsedMilliseconds} ms';
        } finally {
          await app.decisionUsage.record(
            success: ok,
            ms: watch.elapsedMilliseconds,
            tokens: q.tokens,
            probe: true,
          );
        }
      } else {
        final old = app.config.decision;
        app.config.decision = cfg;
        try {
          await app.saveConfig();
        } catch (_) {
          app.config.decision = old;
          rethrow;
        }
        if (mounted) Navigator.pop(context);
      }
    } on DecisionFailure catch (e) {
      status = e.message;
    } catch (_) {
      status = '操作失败，请检查服务和本地配置';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(
    String label,
    num value,
    num min,
    num max,
    void Function(num) update,
  ) {
    return TextFormField(
      initialValue: value.toString(),
      decoration: InputDecoration(labelText: label),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onChanged: (s) {
        final n = num.tryParse(s);
        if (n != null && n.isFinite) update(n);
      },
      validator: (s) {
        final n = num.tryParse(s ?? '');
        return n == null ||
                !n.isFinite ||
                n < min ||
                n > max ||
                value is int && n is! int
            ? '请输入 $min 至 $max 的有效数值'
            : null;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final usage = app.decisionUsage;
    final provider = config.resolve(app.config.providers);
    return AlertDialog(
      title: const Text('智能体决策模型'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: AbsorbPointer(
          absorbing: busy,
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用千问远程决策'),
                  value: enabled,
                  onChanged: (v) => setState(() => enabled = v),
                ),
                const Text(
                  '本地优先。开启后，项目不明确时可发送本轮请求、候选项目名称、任务及能力摘要。请勿在请求中填写密钥。失败时回退到本地路由和工作模型。',
                ),
                DropdownButtonFormField<String>(
                  initialValue: id,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '决策服务'),
                  items: [
                    for (final s in app.config.providers)
                      DropdownMenuItem(
                        value: s.id,
                        child: Text(s.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    id = v;
                    status = '';
                  }),
                ),
                Text(
                  provider == null
                      ? '请先在模型服务中添加千问服务'
                      : 'decision-model · ${Uri.tryParse(provider.baseUrl)?.host ?? ""}',
                ),
                const Text('测试连接会向所选服务发送固定样本，即使远程决策未开启。'),
                OutlinedButton(
                  onPressed: busy || provider == null ? null : () => run(true),
                  child: const Text('测试决策连接'),
                ),
                if (busy) const LinearProgressIndicator(),
                if (status.isNotEmpty) Text(status),
                ExpansionTile(
                  title: const Text('高级设置'),
                  maintainState: true,
                  children: [
                    SwitchListTile(
                      title: const Text('由千问选择各工作阶段的能力'),
                      subtitle: const Text(
                        '每阶段发送任务目标、阶段、能力标识及候选摘要，包括第三方技能、脚本路径及已启用的 MCP 和 HTTP API 工具。调用仍需通过权限检查。',
                      ),
                      value: tools,
                      onChanged: (v) => setState(() => tools = v),
                    ),
                    SwitchListTile(
                      title: const Text('已关注项目使用千问辅助匹配任务'),
                      subtitle: const Text(
                        '有候选任务时发送本轮请求和任务简表。专长、工具和技能只在工作会话中筛选。',
                      ),
                      value: focused,
                      onChanged: (v) => setState(() => focused = v),
                    ),
                    field('超时（秒）', seconds, 1, 30, (v) => seconds = v.toInt()),
                    field(
                      '最低置信度',
                      threshold,
                      .8,
                      1,
                      (v) => threshold = v.toDouble(),
                    ),
                    field(
                      '候选项目上限',
                      projects,
                      1,
                      100,
                      (v) => projects = v.toInt(),
                    ),
                    field(
                      '候选能力上限',
                      capabilities,
                      1,
                      60,
                      (v) => capabilities = v.toInt(),
                    ),
                    field(
                      '输入估价（元 / 百万 Token）',
                      price,
                      0,
                      100000,
                      (v) => setState(() => price = v.toDouble()),
                    ),
                  ],
                ),
                ListenableBuilder(
                  listenable: usage,
                  builder: (_, child) {
                    final n = usage['requests'];
                    return Text(
                      usage.unavailable
                          ? '本地用量统计不可用'
                          : '本机累计请求 $n 次（含测试 ${usage["tests"]} 次）· 成功 ${usage["success"]} · 回退 ${usage["fallback"]}\n平均耗时 ${n == 0 ? 0 : usage["ms"] ~/ n} ms · 已知输入 ${usage["tokens"]} Token · 用量未知 ${usage["unknown"]} 次\n按当前单价估算已知输入 ¥${(usage["tokens"] * price / 1000000).toStringAsFixed(6)}',
                    );
                  },
                ),
                TextButton(
                  onPressed: busy ? null : usage.clear,
                  child: const Text('清空本机统计'),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: busy ? null : () => run(false),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
