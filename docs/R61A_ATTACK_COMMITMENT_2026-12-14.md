# R61-A：进攻承诺与任务稳定性（2026-12-14）

目标：查清 TeamBrain + BotDecision 同开时携弹者为什么无法完成安放，修复实际中断原因，
建立有限的任务承诺，而不是单纯抬高 objective 分数。

## 1. 诊断

新增 `tools/authoring/probe_attack_commitment.gd`，both 组真实比赛追踪 T 侧携弹者：

- 每次采样记录位置、到 `objective_target` 的距离、可见敌人与距离、个人决策/理由、
  候选分数、执行器状态/失败、弹药/生命、导航路径进度与受阻/不可达标记。
- 诊断运行（修复前，Inferno seed 1）：
  `D:\AgentGamePipeline\evidence\r61a\diag4.json`、`diag6.json`。

观察：

| 现象 | 证据 |
| --- | --- |
| 携弹者推进到爆点约 8 m 后停滞并最终阵亡 | `dist` 从 14.8 降到 8.1 后不再接近 3 m 安放半径，hp 100→88→阵亡 |
| 接近过程中没有任何近点任务切换 | `near_site_interruptions=0`，`action` 始终 `objective` |
| 目标在掩体边缘可见性逐帧闪烁 | `visible` 在 True/False 间反复；旧逻辑每个不可见帧就把 `visible_seconds` 清零，反复卡在 `ACQUIRE` |
| 可见近敌不会触发射击 | 候选 `objective:74` 对 `engage:56`；`objective` 分支只移动、不瞄准射击，且 dwell 阈值还会压住小幅领先的 engage |
| 路线在交火中反复绕行 | 同一段路 `path_nodes` 82→67→64→61→56→51 持续变化，路径带动态枪声危险权重重新计算 |

结论：失败原因不是"换弹/撤退/任务切换"，而是 ①LOS 闪烁重置反应计时、
②moving 任务忽略可见近敌、③最后接近阶段被动态危险权重反复绕路；最终携弹者在
8 m 处被未见方向的火力击杀。

## 2. 本切片改动

| 改动 | 说明 |
| --- | --- |
| `sight_grace_seconds = 0.25` | 短暂遮挡不再清零反应计时；只有持续失去视线超过宽限才重新索敌 |
| `self_defense_range_meters = 20.0` | utility 的 objective/support/investigate 期间，可见近敌直接进入交战执行；执行器任务键保持不变（不切任务） |
| `commitment_range_meters = 35.0` | 携弹者在最后接近段忽略动态枪声危险，不再每个枪声重算绕路；静态危险、掩体与受阻点仍生效 |

三个参数都可通过角色记录（`aiSightGraceSeconds`、`aiSelfDefenseRange`、
`aiCommitmentRange`）覆盖，便于 R61-B/C 复用。旧 AI 路径（`utility_decisions=false`）
不受影响；默认开关不变。

## 3. 验证

- `TacticalBotTests`：46 PASS（新增 `utility_objective_self_defense_keeps_task`：
  可见近敌进入 ENGAGE、实际开火，但执行器仍是 `objective` 任务；
  `attack_commitment_route`：接近段忽略动态危险，非携弹者仍避让）。
- `TacticalBombTests` 29 PASS；`MainStateFlowTests` 52 PASS；
  `GatehouseMatchIntegrationTests` 6 PASS；`ClassicMovement` 通过。
- both 组重跑（Inferno seed 1，2 回合，全部 bot 合计）：

| 指标 | 修复前（#174 后） | 本切片后 |
| --- | --- | --- |
| 决策切换（R1/R2） | 60 / 19 | 33 / 17 |
| `plan_stale`（R1/R2） | 10 / 5 | 7 / 5 |
| 执行成功（R1/R2） | 2 / 0 | 0 / 0 |
| 中断/恢复 | 3/3、3/3 | 9/9、2/2 |
| 结果 | CT / CT，无安放 | CT / CT，无安放 |

证据：`D:\AgentGamePipeline\evidence\r61a\both-commitment.json`、`diag7.json`。

## 4. 限制（仍未解决）

- 本切片后 2 回合 both 组仍无安放。`diag7` 显示携弹者同样在爆点约 8 m 处阵亡，
  且接近全程 `visible=false`：它没有看到击杀自己的防守者，自保规则没有触发。
- 因此剩余阻塞是"进点生存/交火配合"（谁先进入角度、是否等队友补枪、烟闪掩护），
  不是任务承诺或计划更新。继续堆承诺参数不会解决未见方向的一击。
- 2 回合样本只说明现象，不作胜率结论。
- 默认开关不变，未重新导出。

## 5. 下一步

1. 进点配合：携弹者接近爆点前等待/协同支援队友，或对爆点常见角度先烟闪再进；
   属于 R61-B/C 的难度/性格/战术风格范围，建议作为下一个切片。
2. 在进入难度分级前，用更长样本（如 4 回合）确认 2 回合结论不是方差。
3. 默认开启与试玩包更新仍留到 R61-D 综合验收后讨论。
