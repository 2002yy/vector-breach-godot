# R60-A：个人效用决策（2026-12-14）

基线：main `a4b7ba6`（R59 发布收口）。本批新增个人决策层，**默认关闭**，旧固定优先级链保持
出厂行为；不改团队计划权威、导航、战斗、移动与交互模块。

> R60-B 修正了本文的执行接线与记录方式（支援按计划目标执行、意图/执行/结果分离、失败避让），
> 以 `R60B_TASK_FEEDBACK_2026-12-14.md` 为准；本文保留 R60-A 的决策契约与初版证据。

## 0. 结论

1. 新增 `scripts/ai/BotDecision.gd`：先按规则过滤不合法行为，再对合法行为打分，最后用
   dwell（最短驻留）与切换阈值抑制每帧改主意；紧急事件可绕过驻留。
2. `TacticalBotBrain` 增加 `utility_decisions`（由 `GameState.bot_decision_enabled` 每回合注入）
   与一个独立的效用分发分支。开关关闭时原 tick 链完全不变。
3. 第一批覆盖：交战 vs 团队任务、支援 vs 守点、换弹、撤退、保枪、回防紧迫度、路线受阻后的
   重选信号。
4. 受控场景 16 项断言通过；真实比赛对照见 §4。**不以胜率作评价指标**。

## 1. 决策契约

`BotDecision.decide(context, current, dwell)` 返回：

| 字段 | 含义 |
| --- | --- |
| `action` | 最终选择（含驻留/阈值保持） |
| `score` | 该行为的相对分 |
| `reason` | 选择依据（规则过滤或打分） |
| `switched` | 是否真的换了行为 |
| `emergency` | 触发的紧急中断（`retreat` / `engage` / 空） |
| `replan` | 路线受阻或不可达，建议重新选择 |
| `candidates` | 每个候选的 `allowed` / `score` / `reason` |

规则优先于评分：

| 行为 | 合法条件（摘要） |
| --- | --- |
| `engage` | 有可见目标；有弹药或近战距离；拆弹窗口内目标不在炸弹附近则禁止 |
| `objective` | 团队任务可用；路线受阻/不可达时降分 |
| `support` | 计划给出临时支援；非守点锚点、非携弹者、非唯一拆弹者 |
| `reload` | 弹匣 < 34%、有备弹、无近距目标（>14 m）或目标不可见、非拆弹窗口 |
| `retreat` | 生命 < 35%；拆弹窗口禁止；携弹者且剩余时间 < 20 s 禁止 |
| `save` | 复用既有经济局/生命/角色规则（`_should_save_gun()`） |
| `investigate` | 有队友报点或近期受击 |
| `hold` | 始终合法 |

评分（相对权重，非平衡结论）：任务 62、交战 55（近距 +26/+10、受击 +8、低弹 −25、低血 −15）、
支援 46（紧迫 +18、锚点 −25）、换弹 30（低弹 +22、无目标 +10）、撤退 26（极低血 +30、受击 +12）、
保枪 22、调查 18、原地 8。

稳定性：`SWITCH_MARGIN = 8`，`MIN_DWELL_SECONDS = 0.75`；紧急条件为生命 < 18% 且 1.5 s 内受击，
或 5 m 内可见目标。

## 2. 集成边界

- `TeamPlan` 仍是团队战略与任务权威；`BotDecision` 只在个人层选择当前行动。
- 个人行为不覆盖团队目标：`support` 仍走 `_tick_team_support()`，`objective` 仍走
  `_tick_bomb_objective()`；导航、交战、拆装包、换弹、撤退全部复用现有函数。
- 开关：`GameState.bot_decision_enabled`（默认 false），`configure_objective()` 每回合读取，
  因此可在同一构建里做开关对照。
- 快照新增 `utility_decisions` / `decision_action` / `decision_dwell` / `decision_switches` /
  `decision`，便于探针与回放。

## 3. 受控场景（`tools/authoring/test_bot_decision.gd`）

16 项断言：可见目标交战；拆弹窗口拒绝远距交战；低弹换弹；无备弹不换弹；低血受击撤退；
守点锚点不支援；自由队员加入支援；dwell 内不切换；dwell 到期切换；切换阈值保持当前行为；
紧急中断绕过 dwell；受阻路线要求重选且任务降分；无合法行为回退原地；远距交战让位任务。

运行：`py -3.12 -X utf8 -m unittest tools/tests/test_bot_decision.py`（Godot 不可用时跳过）。

## 4. 真实比赛对照

Inferno、种子 1、TeamBrain 关闭（隔离个人层）、静止人类在 CT、每臂 2 回合：

| 组 | 回合结果 | 安放 / 拆包 | 决策切换 | 终局行为分布 |
| --- | --- | --- | ---: | --- |
| 旧优先级（off） | CT TIME ×2 | 0 / 0 | 0 | — |
| 效用决策（on） | CT TIME；CT `BOMB DEFUSED`（A 点安放） | 1 / 1 | 16 / 19 | `objective` ×3 / ×5，`retreat` ×1 |

- 开关确实生效：off 组 0 次切换；on 组每回合 16–19 次，跨 5 名机器人，约每机器人每回合
  3–4 次，没有每帧抖动。
- on 组第 2 回合出现了安放与拆包；off 组两回合都没有安放。样本只有 2 回合，**不能**据此
  说效用层更强，只能说明行为路径确实改变了。
- 两臂均 `exit=0`，日志无 `SCRIPT ERROR`；证据 `evidence\r60a\decision-{off,on}.json`。

## 5. 限制

- 评分权重是**相对比较用**的初值，不是调参结论；本批不根据胜率调权重。
- 真实比赛样本很小，只用于确认“决策会切换、会恢复任务、不会每帧抖动”，不作强弱结论。
- 旧 AI 仍是默认；新层只在 `bot_decision_enabled=true` 时生效。
- 不引入神经网络，不拆分 `TacticalBotBrain` 文件。

## 6. 发布门禁固化

`export_playtest_receipt.py` 现在要求 7 步：0 导出、1 原始雷达包、2 布局描述、3 布局侧车、
4 出厂收据重建、5 挂载 26 切片、6 出厂包三图验收（`PACKAGE_ACCEPTANCE_OK maps=3`）。
第 6 步挂载真实主 PCK + 侧车，要求 derived radar `ready`、层数 9/9/8、静态合批组数 **> 0**、
AI 移动默认值 **> 0**、无 `SCRIPT ERROR`；失败不会写出 `export-receipt.json`。

## 7. 下一步

R60-B：任务执行、中断、恢复与失败反馈。把 `BotDecision` 的 `replan` 信号接到真实的任务重选，
并补“任务失败后回到团队计划”的恢复路径。
