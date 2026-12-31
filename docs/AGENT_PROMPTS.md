# M12：智能体提示词、版本与验收

设置 → 智能体 → 系统提示词。可编辑 L1 角色或 L2 工作流；支持内置、追加和替换。可以试用按角色评估的建议追加，**点击保存才生效**。L0 边界和远程决策指令只读；工具、审批、沙盒和调用预算由程序决定。预览仅用模拟资料，估算 Token 不是账单；导入/导出不含会话、文件、记忆、密钥库或权限，分享前仍请检查定制正文。

- 资源：`assets/agent/prompts/`。清单校验 schema、版本、路径、变量、最大长度及依赖；有不兼容变更应升模块主版本。
- 组装：角色和工作流保持基线原文与条件分支。技能/记忆动态构造，状态仅限定本轮用户消息；工具作为结构化定义来自实时注册表。被授权且实际加载的新编辑工具才会附带操作说明。决策模块仅作为对应的千问 instructions，保持既有协议、置信度校验及本地回退。
- 数据根下的 `agent/prompts/` 保存当前配置、历史、任务固定源和最小诊断。任务、子会话及恢复沿用同一 pin，新任务和新全局轮读取当前配置。回退创建新记录，不改历史。替换时保留旧内置正文用于比较；不兼容定制保留原稿并回退内置。
- 任务或会话执行记录可查看角色、资源包、定制版本、组合摘要、模型、专长、技能和时间。不保存完整请求、文件或密钥。摘要仅用于定位构建结果，不授权或重放工具。

## 离线复现

```sh
XCHAT_PROMPT_EVAL_OUTPUT=/tmp/xchat-m12-eval flutter test --no-pub --concurrency=1 \
  test/agent_prompts_test.dart test/agent_prompt_settings_test.dart \
  test/agent_prompt_settings_entry_test.dart test/agent_prompt_diagnostics_test.dart \
  test/agent_prompt_eval_replay_test.dart test/agent_inventory_test.dart \
  test/agent_phases_test.dart test/agent_qianwen_routing_test.dart
python3 tool/agent_prompt_eval.py /tmp/xchat-m12-eval/baseline.json /tmp/xchat-m12-eval/candidate.json
python3 -m unittest discover -s tool -p test_agent_prompt_eval.py
```

`test/fixtures/m12/request_baseline.json` 固化原角色原文与工具上限；测试逐字比较角色、8 种工作流分支、变量、角色顺序及工具定义。集成测试用回环 HTTP 替身从应用入口实际投递、调用工具和审批、产生结果，不调用线上服务。

`eval_cases.json` 固定识别、澄清、续接、派发、执行、清点、复核、失败这 8 个场景。成对回放在真实出站请求结构上重放相同脚本响应，使用基线及建议追加两版。评分器比较成功率、工具选择、证据引用、误报、延迟及 Token；未知计量为 null。回放延迟仅是本机组装与回放耗时，不是模型延迟。**不能根据脚本回放断言真实模型效果改善。**

真实 A/B 应保持模型、输入、可用工具相同，使用两份脱敏观测文件（kind 为 local-model 或 provider）及同一比较命令。每例记录 case、真实收据状态、调用工具、经过验证的证据 ID、模型引用 ID、是否声称完成、延迟及实测用量；不保存项目正文、原始请求或凭据。真实供应商试验需独立授权，本次离线测试不发起。
