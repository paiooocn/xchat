# AGENT_DESIGN 验收检查

本次针对现有工作树逐项核对第 1–11 节及经用户确认的 M12。验证以临时数据根、本地模拟模型/扩展、受控文件系统和组件测试为主，不读取真实用户工作材料、不调用付费模型。

## 验收映射

| 设计编号 | 对应实现 | 回归入口 |
|---|---|---|
| A1 | 会话/智能体/笔记切换、草稿、范围、侧栏搜索、未读和报告定位 | `sidebar_tab_test`, `agent_panel_test`, `agent_sidebar_delivery_test` |
| A2 | 独立 XML、任务及索引、数据根迁移、损坏隔离、共享目录保护 | `agent_store_test`, `agent_workspace_storage_test`, `index_repository_test`, `shared_folder_test` |
| A3 | 外部引用与托管目录区分、快照版本、附件私有快照、目录失效及恢复 | `agent_directory_test`, `agent_workspace_storage_test`, `agent_task_attachment_test`, `agent_execution_contract_test` |
| A4 | 持久派发收据、项目隔离、补充消息、前置依赖与并发预算 | `agent_parallel_test`, `agent_task_test`, `agent_scheduling_test`, `agent_execution_contract_test` |
| A5 | 明确引用、同名澄清、限定目录和报告导出 | `agent_report_reference_test`, `agent_routing_test`, `agent_execution_contract_test` |
| A6 | 真实规范路径协调、预览审批在锁外、锁内重新校验、既有文本受限编辑 | `agent_work_files_test`, `agent_execution_contract_test` |
| A7 | 独立只读委派、限长证据回执、上下文接续、原始日志及预算继承 | `agent_child_review_test`, `agent_context_test`, `agent_request_budget_test` |
| A8 | 同一运行 ID 绑定审批、取消、中断未知效果、新步骤恢复与去重 | `agent_store_test`, `agent_scheduling_test`, `agent_coordinator_test`, `agent_execution_contract_test` |
| A9 | 决策候选校验、拒绝外发、按需能力与协议回退 | `agent_decision_test`, `agent_phase_decision_test`, `agent_qianwen_test`, `agent_qianwen_routing_test` |
| A10 | 统筹会话与后台调度独立，报告 outbox 在完整回复边界提交 | `agent_conversation_test`, `agent_execution_contract_test`, `agent_sidebar_delivery_test` |
| M12 | 集中提示词、版本、管理界面、回放和诊断 | [AGENT_PROMPTS.md](AGENT_PROMPTS.md)，`agent_prompts_test`、`agent_prompt_*_test`、`tool/test_agent_prompt_eval.py` |

上表为测试入口映射，不等于全部验收通过。

## 运行命令

```bash
env -u XCHAT_LIVE_ROOT XCHAT_PROMPT_EVAL_OUTPUT=/tmp/xchat-m12-eval \
  flutter test --no-pub -r expanded --concurrency=3 --timeout=90s
flutter analyze --no-pub
(cd packages/llm_api && dart test)
python3 -m unittest discover -s tool -p test_agent_prompt_eval.py
flutter build linux --release --no-pub
```

线上效果、真实计费、移动 OS 持久访问授权、实际读屏和跨平台构建需要相应设备及授权环境。费用上限按用户配置的每次请求预留金额计算，不是供应商计费的硬封顶；应用退出期间任务不承诺运行。暂不提供通用 shell、无限递归、无确认文件覆盖和不受约束的跨目录写入。

## 2026-12-31 实测（Linux，锁等待细节补齐前）

- `flutter analyze --no-pub`：No issues found；`git diff --check` 无问题。
- 全量 Flutter 回归：922 通过，5 跳过，0 失败；退出码 0，3 分 45 秒。使用独立临时根和模拟模型，包含实际应用界面投递、Qianwen 协议、8 场景提示词双版本回放，以及所有新增存储、附件、调度、编辑与委派测试。
- 存储专项：8/8 通过。完整测试首轮出现两处断言问题：迁移后的历史附件路径虽可回看，未登记的历史引用仍必须拒绝作为模型输入；新增侧栏搜索后需精确定位弹窗输入框并正确推进真实异步 I/O。修正断言而非放宽沙盒。新增托管项目的逻辑归档/恢复；确认时列出路径及工作记录数量，复查所有权、活动任务、版本和共享引用。成果和历史文件保留，不执行物理删除。
- 提示词独立评分器：4/4 通过；场景回放实测结果见 [agent_prompt_eval_result.json](agent_prompt_eval_result.json)。两版离线回放成功、工具选择和证据引用为 8/8，误报 0；真实 Token 未测量，线上效果不能据此推断。
- 全量中的 5 项条件性跳过：已安装 Node 路径未配置、用户本地真实 story-deslop 技能未提供、品牌图标生成器未启用（生成而非普通回归）、没有指定经过校验的本地 Node 发行版安装包、未授权真实千问和付费模型试验。其他模拟用例不依赖这些外部条件。

### 补测与构建

| 项目 | 实际结果 |
|---|---|
| 独立 `packages/llm_api` | `dart test -r expanded --concurrency=2`，67/67 通过 |
| Node 技能沙盒补测 | 使用本机 Node v24.18.0，`skill_security_test.dart` 6 通过、1 跳过；原全量所跳过的通用 Node 脚本已成功执行，隔离、显式附件及暂存写入测试通过 |
| Node 发行版安装补测 | 从 Node 官方发行站取得 v24.24.0 linux-x64 tar.gz，SHA-256 匹配项目预置值。指定临时归档运行 `node_runtime_test.dart`，3/3 通过，含实际解包及 Node/npm/npx 验证 |
| 提示词 Python 评分器 | 4/4 通过 |
| Linux Release | `flutter build linux --release --no-pub` 成功；输出 `build/linux/x64/release/bundle/xchat`（ELF x86-64），启动器动态依赖无缺失，29 个外置提示词资源与源文件完全一致 |
| Linux 真实窗口、读屏、移动及其他桌面 OS | 本次未启动真实用户应用。无 Xvfb，未为测试修改系统级软件或权限；宽窄屏组件、导航、审批、模型替身和文件操作在回归中已验证 |

原全量 5 个跳过项中，通用 Node 沙盒和官方发行版安装已分别补测通过。余下三项没有执行：真实用户安装的 story-deslop 技能（未提供该技能环境）、品牌图标生成（资源生成操作，非普通验证，不修改品牌资源）、千问与聊天模型付费线上调用（未提供本轮测试授权，真实效果/时延/计费均不能由模拟推断）。平台实际挂载、跨设备目录授权和辅助技术仍需对应环境验收。资源互斥保证读可共享、重叠写排他。第 6.2(2) 节的资源等待占用者已补齐：短期锁冲突实时显示等待资源及占用/前序任务的项目名、任务名和短 ID，统筹状态查询提供等待对象 ID；取消或收到新要求时取消未领取的锁，已领取的资源须等实际 I/O 清理。锁在进程内持有，持久的运行归属仍为 running，确保重启后标记 interrupted，不自动重放可能已产生的效果。为防止误删，托管项目归档仅隐藏入口而保留原目录，没有物理源码或成果清理功能。

第 5 节关于 managed 目录的明确约定是“默认保留成果。回收前检查归属、活动任务和共享引用，明确列出影响范围”。逻辑归档/恢复按此保留成果、不移动或永久删除用户文件。

## 第二轮最终验收（资源占用任务显示补齐后）

- 新增两个用例：`agent_scheduling_test.dart` 实测占用者识别、先到的写入排队、取消待领取锁并继续允许读共享；`agent_sidebar_delivery_test.dart` 实测持锁期间在侧栏显示占用任务，释放后消失，并验证持久运行批次仍为 running、对外状态为 waitingResource。
- 专项首轮：32 项通过、1 UI 测试失败（真实文件 I/O 与假时钟创建的 Completer 跨区导致测试 barrier 超时）；将 barrier 在真实异步区创建后，该文件复测 2/2 通过。业务断言和资源锁取消规则未减弱。
- **最终全量：926 通过、3 跳过、0 失败，3 分 42 秒，退出码 0。** 本轮已直接启用独立验证的 Node 沙盒 runtime 及官方 Node 发行版归档安装用例。跳过仅剩真实 story-deslop 技能、品牌图标生成、真实付费模型试验。
- `flutter analyze --no-pub`：No issues found，`git diff --check` 通过。Python 评分器与 llm_api 独立测试均已在本次工作中通过，后续资源锁变更不涉及它们。
- 同一最终源码重新运行 `flutter build linux --release --no-pub`，退出码 0；已重新确认 AOT libapp.so 构建时间、启动器动态依赖无缺失、29 个提示词资源与源文件一致。

后续 R6 改进工作能力下发、技能依赖及证据闭环，最新全量 942 通过、3 跳过、0 失败，详见 [能力下发专项验收](AGENT_CAPABILITY_PIPELINE.md)。
