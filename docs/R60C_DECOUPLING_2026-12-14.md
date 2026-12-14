# R60-C：职责解耦与任务身份（2026-12-14，第一切片）

基线：R60-B PR #168（head `fc8dbc0`，默认关闭）。本切片先处理 R60-B 审查遗留的两个任务身份
问题，再按职责逐步拆分；不重新导出，不引入神经网络，不扩大整场实验规模。

## 0. 结论

1. **避让按任务身份而不是行为名**：`avoid_key` = 行为 + 目标；`objective|A` 失败不会误伤
   `objective|B`。同类行为切换目标时，`_decide()` 比较 `task_key` 并正确更新执行器身份。
2. **计划变更不消耗失败预算**：`TaskExecutor.fail("plan_stale")` 只报告过期，不增加
   `_failure_counts`；正常 TeamPlan 更新不会把任务推向 30 s 避让。
3. 旧 AI 路径未改；`bot_decision_enabled` 仍默认 false。

## 1. 本切片改动

| 文件 | 改动 |
| --- | --- |
| `scripts/ai/BotDecision.gd` | 避让条件改为 `avoid_key` + `action_keys`：只有同一任务键的候选才降分/禁用 |
| `scripts/ai/TaskExecutor.gd` | `fail()` 对 `plan_stale` 不累计失败；真实失败仍按任务键累计 |
| `scripts/ai/TacticalBotBrain.gd` | `_decision_avoid_key` 取代行为名；`_action_keys()` 提供候选身份；`begin()` 在目标变化时更新 `task_key` |
| `tools/authoring/test_bot_decision.gd` | 新增“另一目标保留自己的预算”断言 |
| `tools/authoring/test_task_executor.gd` | 新增“计划变更不消耗失败预算”断言 |

## 2. 职责边界（本批确认，后续切片执行）

| 模块 | 职责 | 现状 |
| --- | --- | --- |
| Perception | 可见/声音/报点、记忆、合法情报 | 仍在 `TacticalBotBrain`，下一步抽出只读快照 |
| TeamPlan | 团队战略、任务分配、转点决策 | 已是独立模块；导航受阻通过 `team_navigation_blocked` 上报 |
| BotDecision | 个人效用选择 | 独立纯函数模块 |
| TaskExecutor | 任务生命周期、结果反馈、重试预算 | 独立模块 |
| Navigation | 寻路、移动、受阻恢复 | `BotNavigationModel` + brain 内恢复逻辑；后续只保留接口 |
| Combat | 瞄准、射击、武器管理 | brain 内 `_tick_engage`/武器切换；后续抽出执行器 |

原则：先消除双写和重复决策，再删重复代码；不为文件数或行数做机械拆分。旧 AI 关闭路径保持
行为兼容。

## 3. 验证

- `test_bot_decision.gd`：22 项断言。
- `test_task_executor.gd`：32 项断言。
- `TacticalBotTests`：40 PASS（含支援执行、hold 不巡逻、计划受阻不改爆点）。
- 四组开关对照留到 R60-C 收尾统一执行，不在每个切片扩大实验矩阵。

## 4. 限制

- 本切片只做任务身份与计划预算修正，尚未迁移 Perception/Navigation/Combat。
- 真实比赛证据仍沿用 R60-B 的四组数据；本切片的行为变化只在失败避让与计划过期路径。
- 默认关闭，未重新导出。

## 5. 下一步

1. Perception 只读快照：把可见/声音/报点/记忆从 tick 中抽出，brain 只消费快照。
2. Navigation 受阻恢复：把 `_reselect_blocked_route` 的恢复策略收到导航模块，brain 只读结果。
3. Combat 执行器：把瞄准/射击/武器切换从 brain 移出，保持旧 AI 兼容。
4. 收尾：四组开关对照 + 删除确认不再使用的重复逻辑，然后进入 R61。
