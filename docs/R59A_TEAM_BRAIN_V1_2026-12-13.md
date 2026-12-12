# R59-A：TeamBrain V1（第一步，2026-12-13）

本批只落地**决策核心**：三类团队决定写成纯函数、可单测、带独立开关。**还没有接进比赛**
（`CombatSandbox` 未调用），所以目前对实际对局零影响——这一点先写清楚，避免把“写了函数”
当成“AI 变好了”。

## 1. 已实现

`scripts/ai/TeamBrain.gd`：

| 函数 | 作用 | 规则 |
| --- | --- | --- |
| `choose_attack_site(origin, sites, rng, pressure)` | T 携弹者选 A/B | 效用 = −路线距离×0.1 − 已知敌情×12 + 0–4 m 抖动；抖动有限，避免变成硬币 |
| `support_site(site)` | 支援组去另一侧 | 佯攻/分散，不与携弹者扎堆 |
| `split_defenders(count, focus)` | CT 分点 | 交替分配，5 人得 A,B,A,B,A（3/2），任何一侧都不会空 |
| `should_rotate(my, report, seconds_left, travel, kit)` | 是否轮转 | 剩余时间 ≥ 路程 + 拆弹（5/10 s）+ 3 s 余量 |

开关：`GameState.team_brain_enabled`（默认 `false`，旧行为不变）。

## 2. 测试

`TacticalBotTestRunner.team_brain_site_choice_and_defender_split`（11 条断言）：

- 无敌情时选更近的 A；已知 4 名敌人在 A 时改选 B；单点地图保持单点。
- 5 人分点 = A,B,A,B,A；4 人 = B,A,B,A；0 人 = 空。
- 40 s / 8 s 路程 / 无拆弹器 → 轮转；12 s → 不轮转；同点 → 不轮转；有拆弹器时 30 s → 轮转。

整套 `TacticalBotTests` 36 项 PASS。

## 3. 接线与对局验证（本批完成）

`CombatSandbox._assign_bomb_roles` 在 `team_brain_enabled` 时：

- T：用 **导航路径耗时**（`TeamBrain.route_seconds`，走 bot 自己的 `_navigation.find_path`，
  不是直线距离）给 A/B 打分，选点后携弹者 + 支援去该点，其余去另一点；
- CT：用 `choose_defence_focus`（按比赛序号的独立种子，**不看 T 的选择**）+ 交替分点，
  保证两侧都有人；
- 写入 `GameState.team_plan_version` 与 `team_plan_travel_seconds`，便于对局里核对计划来源。

同一地图、同一默认种子、同一玩家阵营（CT）跑两场：

| 开关 | 计划版本 | A 预计 | B 预计 | 携弹目标 | 实际安放 |
| --- | ---: | ---: | ---: | --- | --- |
| off | 0 | — | — | A | —（旧行为） |
| on | 1 | 38.5 s | 35.5 s | **B** | **B**（第 9053 帧） |

这是“团队计划确实改变实际对局”的直接证据：路线耗时把进攻点从历史上的固定 A 换成 B，
并且炸弹真的在 B 安放了。

## 4. 仍然没有接的

- **安放后回防**（`should_rotate` 目前没有调用方）：需要在炸弹安放时由团队给存活 CT 重新
  分配目标，并区分“时间够就回防 / 不够就保枪”。
- **安放前提前轮转**：需要队友死亡与报点事件驱动，不是简单的公式。
- 二者都要求“团队计划是唯一权威”，否则会和 bot 自己的 `_tick_ct_side_objective` 打架。
  下一步先加一个“计划覆盖期间个人不得改写目标”的约束，再接轮转。

## 5. 设计裁定（回应审阅意见）

| 函数 | 本批用法 |
| --- | --- |
| `choose_attack_site_by_cost` | 初始选点；用路径耗时，不用直线距离 |
| `split_defenders` | 初始部署；动态分配留到 R59-B |
| `should_rotate` | 只用于**安放后**回防的时间账，尚未接线 |
| `support_site` | 只用于“支援去另一点”；佯攻组由 T 的第 3 人起承担，未混用 |

`choose_defence_focus` 只用比赛序号，不读取 T 的计划，避免“未感知信息”泄漏。

## 5. 限制

- 效用里的“路线距离”目前是直线距离，不是导航路径代价；接入后应换成 `_navigation` 的路由
  成本，否则绕墙场景会低估。
- 轮转函数只看时间账，不看“另一侧是否已经没人守”，后者要在接线时由团队状态提供。
- 没有难度分级、没有学习成分，符合本阶段范围。
