# P2：AI 性能分析与分频调度（2026-12-16）

基线：main `0890321`（R61-F 收口）。本节记录同图同种子同配置的
“先测量、再优化”结果；不重新导出，`team_brain_enabled` 与
`bot_decision_enabled` 仍默认 false。

## 1. 基线测量

新增默认关闭的统计钩子 `scripts/ai/AiProfile.gd` 与探针
`tools/authoring/probe_ai_perf.gd`，在真实对局中记录：

- 逐模块计时与调用次数：brain tick、感知扫描、个人决策、执行器、
  寻路/最近节点/连边查询、地图语义采样、视角、战斗、团队规划；
- 路径查询、物理射线、地图语义探针与缓存命中/未命中；
- 每物理帧墙钟耗时 P50/P95/P99/max；
- 发现目标→首次开火、受击→决策、计划变化→决策的模拟时间延迟；
- 决策切换、执行成功/失败、`plan_stale`、临时受阻点封锁/过期/释放/重复周期。

基线运行：Inferno `inferno-classic-local`，seed 1，2 回合，`t_on ct_on decision_on`
（证据 `D:\AgentGamePipeline\evidence\p2\baseline.json`）。

| 指标/回合 | R1 | R2 |
| --- | ---: | ---: |
| 胜者 | T BOMB EXPLODED | T BOMB EXPLODED |
| 帧时间 mean / P95 / P99 (ms) | 26.96 / 116.32 / 163.02 | 27.08 / 106.51 / 168.28 |
| brain tick 总耗时 (ms) | 266,555.7 | 263,069.8 |
| `decision.decide_usec` (ms) | 247,085.3 | 242,549.1 |
| 其中 `_c4_recovery_cost` (ms) | 244,128.4 | 239,188.8 |
| 路径查询 | 43,110 | 43,690 |
| `find_link` 查询 | 8,416,613 | 8,229,629 |
| 最近节点查询 | 89,791 | 88,249 |
| 感知扫描 / 射线 | 52,344 / 59,219 | 55,093 / 53,817 |
| 个人决策调用 | 51,393 | 54,484 |
| 地图语义 命中/未命中/探针 | 78,493 / 449 / 3,592 | 80,971 / 23 / 184 |
| 团队规划 tick / 改版 / route_seconds | 718 / 7 / 1,822 | 712 / 7 / 2,012 |

**热点结论（实测）**：并非效用评分本身，而是 `_decision_context()` 每次个人决策
（60 Hz）都调用 `_c4_recovery_cost()` 做完整路径权重求和：即使炸弹尚未安放、
或该 bot 不是 CT 拆弹/回防角色也一样计算。`decision.decide_usec` 占 brain tick
的 93%，其中 `_c4_recovery_cost` 占 92%；每次调用还会对路径每条边做
`find_link()`（`duplicate(true)`），单回合产生 840 万次连边查询。

其余模块基线占比很小：感知扫描约 1%，移动/寻路 resolve 约 2%，团队规划约 0.4%，
地图语义约 0.3%（共享缓存命中率 99.4%+）。

## 2. 改动

### 2.1 去掉决策上下文里无用的重复路径查询

- `_decision_context()` 仅在 `CT + BOMB_PLANTED + objective_role in [defuse, retake]`
  时计算拆弹路程；该值只用于 `defuse_possible` / `must_defuse`。
- 需要时按 `0.5 s` 且 bot 移动超过 `1 m`（或炸弹位置移动 >0.5 m）缓存。
- 直接 `_c4_recovery_cost()` API 保持原语义，供 C4 掉落回收选举与测试使用。
- 第一版优化测得的剩余 `c4_recovery_cost` 调用 354/228 次主要来自安放后双方
  bot（含 T 与不拆弹角色）仍计算；按角色过滤后降至 10/0 次。

### 2.2 多频执行与确定性相位错峰

| 层 | 频率/时机 | 说明 |
| --- | --- | --- |
| 移动、视角、战斗执行、换弹、拆装包 | 每物理帧 60 Hz | 原有逐帧执行路径不变 |
| 感知扫描 | 20 Hz（`perception_hz`, `aiPerceptionHz` 可覆盖 5–60） | 缓存 `visible/_target`；可见计时、反应计时仍逐帧累加真实 delta |
| 个人决策 | 10 Hz（`decision_hz`, `aiDecisionHz` 可覆盖 2–60） | 两次决策间复用缓存动作驱动逐帧执行，不重复 begin 任务 |
| 事件提前决策 | 新受击、计划版本变化、可见目标获得/丢失、任务结果 | 短冷却 `0.05 s` 合并事件风暴；丢失可见目标/空动作绕过冷却立即失效缓存 |
| 团队规划 | 2 Hz（0.5 s 既有节拍）+ 关键事件 | 安放/报告/阵亡调用 `request_plan_tick()`，事件冷却 `0.05 s` 防风暴 |
| 地图语义 | 按需共享静态缓存 | 保持 R61-F 行为，仅缓存命中路径 |

相位：按稳定的 bot 序号（`squad_role_index`，缺失时用 team+display_name 哈希）
对各自周期取模，CT 再偏移半个周期；间隔由 `Engine.physics_ticks_per_second`
换算，初始化后由真实物理 delta 累积推进，同一身份相位确定且可复现。

正确性约束：

- 所有计时保持真实时间：决策 dwell/avoid 每帧按 delta 递减/累加；感知记忆、
  反应时间、换弹、C4 交互、任务 timeout、受阻点寿命仍按物理帧 delta；执行器
  `tick(delta)`、`_bomb_interaction`、`_tick_engage` 不降频。
- 感知缓存只缓存“谁在可见/最后位置”，开火仍由 `BotCombatExecutor` 每次实际
  射线判定遮挡与命中；`_tick_internal` 对已死亡/失效目标立即失效可见缓存，
  `_tick_engage` 仅保留原有空目标守卫。
- 任务执行：缓存决策只在动作不变时驱动逐帧执行；动作/任务键/计划变化才
  `_executor.begin()`，不重复下发旧指令。
- 临时受阻点观测：`BotNavigationState` 新增 `blocked_point_marks`、
  `blocked_point_expiries`、`blocked_point_clears`、`blocked_repeat_cycles`，
  快照可读，探针每回合记录。

## 3. 对照验收

相同地图/种子/配置：Inferno `inferno-classic-local`，seed 1，2 回合，
`t_on ct_on decision_on`；证据 `D:\AgentGamePipeline\evidence\p2\after.json`
（基线 `baseline.json`）。

| 指标（R1 / R2） | 基线 | P2 后 | 变化 |
| --- | ---: | ---: | ---: |
| brain tick 总耗时 (ms) | 266,556 / 263,070 | 20,150 / 12,407 | **-92% / -95%** |
| 帧时间 mean (ms) | 26.96 / 27.08 | 4.73 / 3.96 | -82% / -85% |
| 帧时间 P95 (ms) | 116.32 / 106.51 | 8.87 / 7.95 | -92% / -93% |
| 帧时间 P99 (ms) | 163.02 / 168.28 | 41.05 / 14.20 | -75% / -92% |
| 帧时间 max (ms) | 562.30 / 364.11 | 129.53 / 92.88 | -77% / -74% |
| 路径查询 | 43,110 / 43,690 | 3,497 / 3,199 | -92% / -93% |
| `find_link` 查询 | 8,416,613 / 8,229,629 | 45,428 / 40,627 | -99.5% / -99.5% |
| 最近节点查询 | 89,791 / 88,249 | 9,548 / 9,436 | -89% / -89% |
| 感知扫描 / 射线 | 52,344 / 59,219；55,093 / 53,817 | 18,013 / 20,314；18,435 / 16,767 | 约 -65% |
| 个人决策调用 | 51,393 / 54,484 | 8,863 / 9,062 | -83% / -83% |
| `_c4_recovery_cost` 调用 | 51,393 / 54,484 | 10 / 0 | 消除 |
| 地图语义 命中/未命中/探针 | 78,493/449/3,592；80,971/23/184 | 78,872/464/3,712；77,001/32/256 | 基本持平 |
| 团队规划 tick / 改版 / route_calls | 718/7/1,822；712/7/2,012 | 736/7/2,404；662/5/2,165 | 2 Hz + 事件 |
| 胜者 | T BOMB EXPLODED ×2 | T BOMB EXPLODED ×2 | 一致 |
| 真实执行失败 / `plan_stale` | 0+2 / 4+6 | 0+0 / 6+2 | 失败 0 |
| 决策切换 / 任务成功 | 11+179 / 0+161 | 67+64 / 45+45 | 稳定 |
| 受阻点 封锁/过期/释放/重复 | 13+2 / 0 / 1+1 / 0 | 14+4 / 2 / 2+1 / 0 | 无重复封锁循环 |
| 发现→首枪延迟 mean (s) | 0.386 (n46) / 0.247 (n23) | 0.310 (n40) / 0.207 (n41) | 未回退 |
| 受击→决策延迟 mean (s) | 0.065 (n22) / 0.022 (n3) | 0.063 (n20) / 0.263 (n14) | 样本小，见限制 |
| 计划变化→决策延迟 mean (s) | 17.484 / 15.921（含冻结合成） | 0.210 / 0.225 | 冻结合成已剔除 |

说明：

- “发现→首枪”以模拟时间计，包含反应时间 + 瞄准获取 + 对准；P2 后不劣于基线。
- 计划变化→决策基线采样被购买冻结时间污染（最大 60 s）；P2 探针剔除冻结窗口，
  仅记录 live 期间事件，均值为 0.21–0.23 s（含 HOLD_ANGLE/行动切换的自然延迟）。
- 受击→决策在 live 内通常 ≤ 0.1 s（单元测试验证新受击下一帧即触发决策）；
  R2 出现大样本均值来自受伤发生在换弹/撤退/持角分支时，既有架构在这些状态
  结束前不评估决策（基线同样如此，只是基线 R2 仅 3 个样本）。
- 受阻点重复封锁循环观测：本轮 `blocked_repeat_cycles = 0/0`；释放 2/1 次、
  到期 0/2 次。计数器保留在快照中供后续长局观察。

## 4. 验证

- `TacticalBotTests` 54 PASS，新增：
  - `multirate_schedule_staggers_perception_and_decision`：2 s 内约 40 次感知、
    约 20 次决策，移动仍逐帧；不同序号相位不同，同一身份相位确定可复现；
  - `schedule_emergency_events_and_real_time_timers`：新受击/计划变化触发提前决策；
    每帧连续受击 20 次只产生受限决策次数（事件风暴合并）；avoid/dwell 按真实
    物理时间推进；
  - 扩展 `temporary_recovery_blockers_do_not_become_unreachable`：重复封锁/释放
    计数与 `blocked_repeat_cycles` 观测。
- `TacticalBombTests` 29 PASS（拆装包/炸弹计时未受分频影响）；
  `MainStateFlowTests` 52 PASS；`GatehouseMatchIntegrationTests` 6 PASS；
  `ClassicMovementTests` 通过；`test_bot_decision` 25 checks；
  `test_task_executor` 36 checks。
- 证据：`D:\AgentGamePipeline\evidence\p2\baseline.json`、`after.json`、
  `baseline.log`、`after.log`、`baseline-run.json`、`after-run.json`。

## 5. 限制与后续

- 2 回合单图单种子对照只证明性能与固定行为不回归，不作胜率结论。
- 拆弹路程缓存窗口 0.5 s / 1 m 理论上会让 `must_defuse` 截止判断在边界处
  最多滞后约一个窗口；`TacticalBotBombTests` 未覆盖极端时钟边界，后续可在
  真实 40 s 局中观察。
- 受击/事件发生在换弹、撤退、持角等早期返回分支时，提前决策仍要等该分支
  结束（沿用既有状态机优先级）；若后续要压到 1 帧级，需单独调整状态机而非
  继续扩大调度层。
- 地图语义共享缓存仍假设一局内静态；可破坏物/投射物失效逻辑未在本切片扩展。
- P2 后停止基础架构扩张，下一阶段进入难度、性格（战术风格）与 MLMove 式
  学习实验；不下载完整数据集、不部署大模型；保持实验开关与跨窗口资源锁。
