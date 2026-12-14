# R60-B：行为执行与任务反馈（2026-12-14）

基线：R60-A Draft `5e6c059` 的审查修正。本批处理审查发现的执行冲突，并补上任务执行闭环。
默认关闭，不重新导出，不引入神经网络。

## 0. 结论

1. 审查的 6 项问题全部修正；其中支援冲突改成**按计划目标执行**，不再回退到原地。
2. 第二轮审查的 3 个生命周期问题修正：失败次数绑定任务键（行为 + 目标）、任务结果只消费
   一次、TeamPlan 生效时导航受阻不再自行改爆点。
3. 新增 `scripts/ai/TaskExecutor.gd`：任务开始/执行/成功/失败/中断/恢复，失败原因显式
   （`unreachable` / `blocked` / `target_invalid` / `plan_stale` / `timeout`），失败计数按
   任务键累计，连续失败进入有界避让窗口，不会无限重试。
4. 决策意图、实际执行行为、执行结果三者分开记录：`decision_intent` / `executed_action` /
   `execution`，并单独统计 `decision_switches` 与 `behavior_switches`。
5. 联合验收 4 组开关（旧 AI / 仅 TeamBrain / 仅 BotDecision / 两者同开）完成，见 §5。

## 1. 审查修正

| 问题 | 修正 |
| --- | --- |
| 支援执行冲突 | `_tick_utility_support()`：`support_fight` 时直接移动到 `team_order_target`（计划目标），不再调用会拒绝该角色的旧支援函数；失败才回退 hold。 |
| 回防判断不准确 | `must_defuse` = CT + 已安放 + 角色 + `time_remaining > 拆弹时长 + 路线耗时 + 1.5 s`；拆弹时长按拆弹器 5 s / 10 s，路线耗时由 `_c4_recovery_cost()/move_speed` 得出。时间不够时不再禁止交战/撤退。 |
| 受阻时间语义 | `route_blocked_cooldown` 保留剩余冷却（原 `_route_blocked_seconds`）；新增累计受阻 `_blocked_total_seconds`，随冷却期间逐帧累加，任务成功或换目标时清零。决策用累计值。 |
| 行为记录不一致 | `tick()` 包一层记录 `executed_state` 与 `behavior_switches`；效用分支显式写 `executed_action`。旧战斗代码内部进入 RELOAD/RETREAT 时，执行记录与决策意图分开可见。 |
| hold 与 patrol 混淆 | 效用层 `hold` 只执行 `State.HOLD` + `_stop()`，不再回退巡逻；巡逻只属于旧优先级链。 |
| 紧急中断非法 | `emergency` 只有在该候选**合法且实际被采用**时才返回；非法时返回空串，不会误报紧急中断。 |
| 失败计数被清零 | 失败次数绑定任务键（行为 + 目标）而不是当前行为名；切换到临时行为再回来，`attempts` 从任务键恢复，仍能达到 3 次后的 30 s 避让。 |
| 任务结果重复统计 | `TaskExecutor` 把结束事件放进 pending result，大脑用 `consume_result()` 只消费一次；换弹/撤退提前返回也不会重复计数。 |
| 个人层改写战略目标 | `_reselect_blocked_route()` 在 `team_order_active` 时只置 `team_navigation_blocked` 并上报，不再修改 `objective_target` / `plant_site_label`；无计划时才允许携弹者自行转点。 |

## 2. TaskExecutor 契约

| 字段/方法 | 含义 |
| --- | --- |
| `begin(action, plan_version, task_key, timeout)` | 开始或继续任务；`task_key` = 行为 + 目标；临时行为（engage/retreat/reload/save）中断团队任务并保存 `interrupted_action` |
| `tick(delta, observed)` | 观察 `reached` / `invalid` / `unreachable` / `blocked_seconds`；超过 `timeout` → `timeout` |
| `succeed()` / `fail(reason)` | 成功清空该任务键的失败计数；失败按任务键累计 `attempts` 并记录原因 |
| `consume_result()` | 一次任务结束只返回一次 `{status, action, task_key, failure_reason, attempts}` |
| `observe_plan(version)` | 计划版本变化 → `plan_stale`，旧任务立即失效 |
| `interrupt(reason)` / resume | 显式中断与恢复（`begin` 同一任务时自动 resume） |
| `snapshot()` | `action/task_key/status/failure_reason/attempts/elapsed/timeout/interruptions/resumes` |

大脑侧：

- 每次决策后 `begin(action, version, _task_key(action), _task_timeout(action))`；同一任务不重复开始。
- 每 tick 先观察执行结果，再用 `consume_result()` 处理一次结束事件；失败 → 避让窗口
  （4 + 4×attempts 秒，3 次后 30 s），连续 2 次失败后该行为在窗口内**不合法**。
- 成功 → 清空决策，重新按团队任务选择。
- 计划版本变化 → `plan_stale`，不进入避让，立即重新决策。
- 支援/任务中断 → 保存团队任务，临时行为结束后自动恢复。
- 任务超时：objective 180 s、support/investigate 60 s、engage 45 s、reload 20 s、retreat/save 30 s。

## 3. 决策与执行分离

`TacticalBotBrain` 快照新增：

| 字段 | 含义 |
| --- | --- |
| `decision_action` / `decision_intent` | 决策层选择与意图 |
| `executed_action` / `executed_state` | 实际执行的行为与状态机状态 |
| `behavior_switches` | 实际状态切换次数（与决策切换分开） |
| `execution` | TaskExecutor 快照（状态、失败原因、尝试、中断/恢复） |
| `execution_failures` / `execution_successes` | 本回合累计执行结果 |
| `blocked_total_seconds` | 当前任务的累计受阻时长 |
| `team_navigation_blocked` | 计划任务路线受阻，等待团队层决定是否转点 |

## 4. 受控与集成测试

- `test_bot_decision.gd`：20 项断言（新增非法紧急中断、避让降分、连续失败非法）。
- `test_task_executor.gd`：30 项断言（成功、三种失败原因、计划过期、超时、显式中断/恢复、
  大脑式中断/恢复、任务键失败计数、结果只消费一次、重置）。
- `TacticalBotTestRunner`：40 项通过，新增
  `utility_support_executes_plan_target`（支援真的向计划目标移动）、
  `utility_hold_does_not_patrol`（hold 不再巡逻）与
  `team_order_blocks_route_rotation`（计划生效时受阻只上报，不改爆点；无计划对照仍可转点）。

## 5. 四组联合验收

Inferno、种子 1、静止人类 CT、每臂 2 回合：

| 组 | 回合结果 | 安放 / 拆包 | 决策切换 | 实际行为切换 | 执行失败 | 中断 / 恢复 |
| --- | --- | --- | ---: | ---: | --- | --- |
| 旧 AI | CT TIME ×2 | 0 / 0 | 0 | 未记录 | — | — |
| 仅 TeamBrain | CT TIME；T `BOMB EXPLODED`（B） | 1 / 0 | 0 | 118 / 90 | — | — |
| 仅 BotDecision | CT TIME ×2 | 0 / 0 | 17 / 13 | 73 / 71 | `unreachable` 2 / 2 | 5/5；3/3 |
| TeamBrain + BotDecision | CT TIME ×2 | 0 / 0 | 23 / 27 | 35 / 57 | `plan_stale` 10 / 13，`unreachable` 2 / 2 | 3/3；3/3 |

- 旧 AI 行沿用 R60-A 的同配置基线（`evidence\r60a\decision-off.json`）；最终探针的该臂因跨窗口
  资源锁 1800 s 超时未重跑，行为切换字段当时尚未加入。
- `plan_stale` 只出现在两者同开：TeamPlan 更新任务版本时执行器取消过期任务并立即重选，
  这是预期行为，不触发避让惩罚。
- `unreachable` 从修正前的 27 次/回合降到 2 次/回合：不可达需持续 1 s 才判失败，连续 3 次
  失败后避让 30 s。
- 决策切换与实际行为切换分别统计；两者不同（例如同一决策下状态机仍会进入 ACQUIRE/ENGAGE），
  不能把决策日志当作执行证据。
- 四组数据采集于三个生命周期修正之前；按审查要求本批只补针对性回归（任务键计数、单次结果、
  计划受阻不改爆点、超时），不重新扩大整场比赛矩阵。
- 仅 BotDecision 与两者同开在这 2 回合没有安放；仅 TeamBrain 有 1 次。样本太小，**不作强弱结论**。

## 6. 限制

- 每臂 2 回合，只验证协作、切换、恢复与失败重选，不作强弱结论；不使用胜率作指标。
- 评分权重未调整；本批只保证决策与执行一致、团队与个人不冲突、失败可恢复。
- 默认关闭（`bot_decision_enabled=false`），正式包行为不变。
- 未重新导出；发布门禁第 6 步已在上一个 PR 固化。

## 7. 下一步

R60-C：职责解耦与旧逻辑精简。先用本批的执行/失败证据确认哪些旧分支已经冗余，再逐步收敛，
不一次性拆分 `TacticalBotBrain`。
