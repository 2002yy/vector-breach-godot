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

## 3. 为什么先不接线

接线要改 `CombatSandbox._assign_bomb_roles` 的分配，并需要一次真实对局验证“分点真的变了、
没有全队扎堆、没有频繁转点”。本批只剩少量预算，按项目规则不能只凭单测就宣称行为改善，
所以把接线与对局验证放到 R59-A 第二步。

## 4. 第二步（明确范围）

1. `CombatSandbox` 在 `team_brain_enabled` 时用 TeamBrain 计算 T 进攻点与 CT 分点；
   关闭时完全走旧逻辑。
2. CT 轮转接进 `_tick_ct_side_objective`：依据队友报点、队友死亡与 `should_rotate` 决定。
3. 对局验收（少量高区分力场景）：进攻点多样性、两侧都有人、轮转时机、是否扎堆。
4. 旧/新对照：同一地图同一种子跑两遍，分别开关。

## 5. 限制

- 效用里的“路线距离”目前是直线距离，不是导航路径代价；接入后应换成 `_navigation` 的路由
  成本，否则绕墙场景会低估。
- 轮转函数只看时间账，不看“另一侧是否已经没人守”，后者要在接线时由团队状态提供。
- 没有难度分级、没有学习成分，符合本阶段范围。
