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

## 3. Perception 切片（第二次提交）

新增 `scripts/ai/BotPerception.gd`，统一感知与合法情报：

| 归属 | 内容 |
| --- | --- |
| 世界查询 | 可见目标扫描（`scan()`）、视线/烟雾/FOV/闪光判定（`_can_see()`） |
| 记忆 | 目标 id/距离、可见/失去视线时间、最后已知位置、听觉、受击、危险事件、队友报点 |
| 只读快照 | `snapshot()`；`TacticalBotBrain.get_snapshot()` 新增 `perception` 字段 |

`TacticalBotBrain` 只保留协调与薄兼容包装（`_can_see`、`_find_local_target`、
`_tick_teammate_reports`），现有测试/探针无需改写；旧 AI 行为不变。

审查修正（同一 PR）：

- 快照只暴露当前可见敌人的身份与距离；不可见目标仍供旧 AI 内部追踪，但不再作为合法情报
  出现在 `snapshot()` 里。目标消失时 `target_distance` 立即复位为 `INF`。
- `danger_memory_seconds` 的配置语义保留：听觉/受击危险记忆使用 brain 的可调值，不再固定 5 s。

测试：`TacticalBotTests` 42 PASS（新增 `perception_snapshot_and_memory`、
`perception_hides_unseen_target`），`TacticalBombTests` 29 PASS，`ClassicMovement` 通过。

## 4. Navigation 切片（第三次提交）

新增 `scripts/ai/BotNavigationState.gd`，接管每个 bot 的导航运行态：

| 归属 | 内容 |
| --- | --- |
| 路线进度 | 复用 `BotRouteProgress`，由导航态持有、观察与重置 |
| 受阻检测 | 记录停滞航点（12 s）、累计当前任务的受阻时间 |
| 局部恢复 | 三次改路预算、3 s 让出冷却、`note_stalled()` 标记并拒绝坏点 |
| 失败反馈 | `is_blocked()` / `unreachable` / `replans` 供决策层读取 |

`TacticalBotBrain` 保留寻路（`BotNavigationModel`）、路径解析与移动执行；战略目标
（爆点、转点、`team_navigation_blocked`）仍在 brain/TeamPlan。测试与探针沿用的
`_route_progress`、`_route_blocked_seconds`、`_navigation_unreachable` 改为转发属性，
存储只在导航态中，行为与旧实现一致。

测试：`TacticalBotTests` 43 PASS（新增 `navigation_state_recovery_budget`），
`TacticalBombTests` 29 PASS，`ClassicMovement` 通过。

## 5. Combat 切片（第四次提交）

新增 `scripts/ai/BotCombatExecutor.gd`，接管战斗执行：

| 归属 | 内容 |
| --- | --- |
| 武器运行态 | 弹匣/备弹/持有、当前武器、换枪装备锁 |
| 射击 | 单发/连发节奏、后坐力补偿、散布、射线与近战命中、事件回传 |
| 换弹 | 换弹计时与备弹扣减 |
| 边界 | 只执行 brain 给出的武器/射击意图，不改 `objective_target`、队伍指令或导航目标 |

`TacticalBotBrain` 保留瞄准、姿态/闪避、目标选择与状态机；`_tick_engage` 只调用执行器。
弹药耗尽分支去掉重复的副武器判断，统一由 `_update_weapon_selection` 决策、执行器执行。
测试/探针沿用的弹药与武器字段保留为转发属性，存储只在执行器中。

测试：`TacticalBotTests` 44 PASS（新增 `combat_executor_state`）、`TacticalBombTests` 29 PASS、
`MainStateFlowTests` 52 PASS、`GatehouseMatchIntegrationTests` 6 PASS、`ClassicMovement` 通过。

## 6. 四组开关对照（收尾）

`tools/authoring/probe_match_rounds.gd`，Inferno（`inferno-classic-local`），seed 1，
每组 2 回合，CT 侧为静止人类；计数器是全部 bot 的合计。证据：
`D:\AgentGamePipeline\evidence\r60c\{old,team,decision,both}.json`。

| 组 | 开关 | 回合结果 | 安放 | 执行失败 | 中断/恢复 | 墙钟 |
| --- | --- | --- | --- | --- | --- | --- |
| 旧 AI | 全关 | CT / CT（TIME） | 无 | 无 | 0/0 | 119.5 s |
| TeamBrain | 双方开 | CT / T（BOMB EXPLODED） | 第 2 回合 B 点 | 无 | 0/0 | 118.8 s |
| BotDecision | decision_on | CT / CT（TIME） | 无 | unreachable 2 / 2 | 5/5、7/7 | 334.7 s |
| 两者 | 双方开 + decision_on | CT / CT（TIME） | 无 | plan_stale 26 / 17，unreachable 3 / 2 | 5/4、1/1 | 407.1 s |

四组均无 `SCRIPT ERROR`，重锁等待 0 s，退出码 0。解读：

- 旧 AI 行为兼容：两回合仍是 TIME，与 R60-B 的旧 AI 基线一致。
- TeamBrain 单独可完成安放并赢下回合，说明计划层与新导航/战斗执行协作正常。
- BotDecision 单独会记录决策与失败反馈（unreachable），但不能替代团队计划完成安放。
- 两者同开时计划更新频繁（plan_stale），2 回合内未安放。这是"计划更新打断个人任务"
  的行为摩擦，属于 R61 首先要调的策略/节奏问题，不是 R60-C 的架构阻塞；2 回合样本
  只用于兼容与协作检查，不作为胜率结论。

## 7. 验证

- `test_bot_decision.gd`：25 项检查，0 失败。
- `test_task_executor.gd`：32 项断言。
- `TacticalBotTests`：44 PASS（感知边界、快照与记忆、导航恢复预算、战斗执行器）。
- `TacticalBombTests`：29 PASS；`MainStateFlowTests` 52 PASS；`GatehouseMatchIntegrationTests` 6 PASS；`ClassicMovement` 通过。

## 8. 限制

- Perception、Navigation、Combat 已迁移；重复的副武器判断已删除，剩余薄包装是测试/探针
  仍在使用的兼容层，不做机械删除。
- 四组对照是小样本兼容检查，不是胜率或平衡结论。
- 默认关闭，未重新导出；出厂包仍是 20261213 版本。

## 9. 下一步

1. 进入 R61：难度、性格与战术风格。先用两者同开的 `plan_stale` 摩擦做第一个可测切片。
