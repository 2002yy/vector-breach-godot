# R61-B：计划改点约束（2026-12-15）

P0 视角切片的自然对照发现：两回合 both 组无安放不是携弹者被击杀，而是计划在携弹者
已接近当前爆点时改点。本切片修这个直接原因。

## 1. 缺陷

`TeamPlan._desired_t_switch()` 只看：

- 剩余时间是否大于 `T_SWITCH_MIN_SECONDS`（45 s）；
- 双方情报差是否达到 `T_SWITCH_INTEL_GAP`。

它不看携弹者到当前爆点的路程，也不看到新爆点的路程是否还够安放。诊断
（`D:\AgentGamePipeline\evidence\r61b\death.json`）里：

- 约剩余 42–55 s 时，携弹者已到 B 点约 8–14 m；
- 计划发出 `scouted_switch:A`，`objective_target` 从 B 跳到 60.3 m 外的 A；
- 携弹者随后 `investigate` → `hold` 停在 B，直到回合结束，从未安放。

## 2. 最小改动

`_desired_t_switch()` 读取携弹者的 `travel` 表并增加两条约束：

| 约束 | 行为 |
| --- | --- |
| `current_travel <= T_SWITCH_COMMIT_TRAVEL_S`（8 s） | 携弹者已接近当前爆点，不切点，让它完成安放 |
| `other_travel + T_SWITCH_PLANT_BUFFER_S（8 s） > seconds_left` | 到新点加安放余量不满足剩余时间，不切点 |
| 没有 travel 数据 | 不盲目切点 |

仍保留原有限制：每回合最多一次改点、45 s 下限、情报差阈值。战略权仍归 TeamPlan；
个人层不需要再判断该不该改点。

## 3. 验证

- TeamPlan 单元断言（`TacticalBotTests > team_plan_authority_and_replanning`）：
  - 携弹者距 B 仅 4 s 路程时，情报压力不再触发 `scouted_switch`；
  - 携弹者远离 B（20 s）时，仍可切到 A，支援/佯动分配不变。
- `TacticalBotTests` 48 PASS；`TacticalBombTests` 29；`MainStateFlowTests` 52；
  `GatehouseMatchIntegrationTests` 6；`ClassicMovement` 通过。

自然对照（Inferno seed 1，2 回合，全部 bot 合计）：

| 组 | 修复前 | 本切片后 |
| --- | --- | --- |
| both（TeamBrain + BotDecision） | CT/CT，无安放 | R1 CT（TIME），R2 **T，B 点爆炸** |
| 仅 TeamBrain | 1/2 安放 | **2/2 安放，T 胜** |

证据：`D:\AgentGamePipeline\evidence\r61b\plan-switch.json`、
`plan-switch-team.json`。both 组 R2 的 T 计划事件只有 `support_fight/expired`，
不再出现 `scouted_switch`。

## 4. 限制

- both 组 R1 仍失败：`unreachable=8`、决策切换 223，需要单独诊断（路线/经济或
  utility 避让），不是改点问题。
- 2 回合样本只用于验证机制，不作胜率结论。
- 默认开关不变，未重新导出。

## 5. 下一步

1. 诊断 both 组 R1 的 `unreachable` 与高切换（携弹者路线、经济局、避让键）。
2. 之后按修正路线做 P1 地图语义、P2 决策分频；难度/性格暂缓。
