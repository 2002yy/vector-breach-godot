# R63-A P1：正式运行时局部避让候选回收（2026-12-17）

基线：main `d8431b2`（含 R62-G #193 修复；本 PR 独立，不改正式 AI 默认设置/
难度/性格、不重新导出试玩包）。本批把 R62-G 已验证的确定性改进规则从训练环境
回收为 `TacticalBotBrain` 正式运行时局部避让实现，同时保留 `legacy` 模式用于
A/B/回退。运行时实现是 R62-G 规则的性能适配版本（非逐项等价）：direct 仅探查
0.55 m、不包含训练环境的 0.95 m 前瞻与 0.95 m 净空加分；盲审修复与剩余风险见
`REVIEW_FIXES_2026-12-25.md`。

## 0. 实现摘要

- `GameState.local_avoidance_mode = "improved"`（R63-A 新增运行时开关，默认启用
  改进规则；`TacticalBotBrain` 记录的 `aiLocalAvoidance` 字段可逐角色覆盖为
  `"legacy"`/`"improved"`，缺省跟随 GameState）。
- `TacticalBotBrain._move_toward_impl` 在 `improved` 模式下：
  - 以 16 方向 0.55 m / 0.30 m 净空检查替代旧版仅前向/左右 90° 的 0.45 m 探查；
  - 维持侧向符号迟滞（40 ticks ≈0.67 s）避免左右抖动；
  - 受阻/停滞时用 0.6× 速度侧移/后退/绕行，完全封死时等待；
  - 直接前进仅在 0.55 m 净空、stuck 计数 <2 且不在等待/受阻状态时使用全速；
  - 运行时性能适配：直接前进每 tick 仅 1 次净空探查（与旧版同为 1 次），
    遇阻才做 16 方向扫描并把恢复方向缓存 3 个物理 tick（约 50 ms）再重算，
    避免 60 Hz 每帧全方向扫带来 regressions。
  - `legacy` 分支保留原 `_recovery_seconds` + `_choose_open_recovery_direction`
    与左右 90° 0.45 m 逻辑，现有行为可逐角色回退。
- `get_snapshot()` 增加 `local_avoidance_mode` / `avoidance_maneuver` /
  `avoidance_activations`（`stuck_recoveries` 同步计入改进避让激活）；
  `GameState`/记录配置接入；未改正式 AI 的经典/团队脑/效用开关。

## 1. 验证

### 1.1 单元/契约测试

- `TacticalBotTestRunner.tscn`：**57 tests PASS**（新增
  `local_avoidance_modes_both_recover_and_report`：legacy 与 improved 均从三面
  围堵脱困、`stuck_recoveries>=1`、模式/激活/动作字段正确；原有
  `blocked_bot_detects_stall_and_recovers` 在改进默认下同样通过；其余 55 项
  现有感知/决策/导航/战斗测试无回归）。
- 证据：`D:\AgentGamePipeline\evidence\r63a\p1\tactical_bot_tests.log`。

### 1.2 受控动态队友 + 性能探针

`tools/authoring/probe_runtime_local_avoidance.gd`：真实 `TacticalActor` +
`TacticalBotBrain` 走窄走廊（z=0→9，x 范围 ±1.1 m），脚本化动态队友在
z=5.5 横向穿越（4 个相位，sin 幅度 ±1.25 m，2.2 m/s）；legacy/improved
各 4 回合：

| 模式 | 完成 | 平均帧数 | 平均受阻帧 | 避让激活（每回合） | 平均帧耗时 | P95 帧耗时 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| legacy | 4/4 | 118.0 | 2.0 | 0 | 684 µs | 976 µs |
| improved | 4/4 | 118.0 | 2.0 | 1 次（4/4 回合记录到避让触发） | 690 µs | 1004 µs |

- 改进模式对动态队友触发避让并在完成后回到 direct；两种模式均完成走廊，
  帧开销约 +0.9%（平均）/ +2.9%（P95），无卡死/崩溃/脚本错误。
- 证据：`D:\AgentGamePipeline\evidence\r63a\p1\runtime_avoidance_probe.json`。

### 1.3 完整地图兼容性/性能（真实经典 AI 对局片段）

`tools/authoring/probe_ai_perf.gd`（真实 Main 场景、3v3/5v5 地图、经典 AI
`t_off ct_off decision_off`、seed 1、1 回合，legacy vs improved）：

| 地图 | 模式 | 回合结果 | 帧数 | 平均帧 ms | P95 ms | movement.move_usec | brain.tick_usec | 结果兼容性 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| Gatehouse | legacy | T ELIMINATION | 5161 | 2.032 | 3.984 | 391 | 1676 | 基准 |
| Gatehouse | improved | T ELIMINATION | 5223 | 2.108 | 4.122 | 451 | 1841 | 同结果，无错误 |
| Inferno | legacy | T BOMB EXPLODED | 11693 | 4.476 | 7.932 | 8385 | 16374 | 基准 |
| Inferno | improved | T BOMB EXPLODED | 11783 | 4.343 | 7.992 | 9422 | 16314 | 同结果，无错误 |
| Mirage | legacy | CT TIME | 10490 | 3.684 | 6.613 | 7109 | 11756 | 基准 |
| Mirage | improved | T BOMB EXPLODED | 9676 | 3.928 | 7.174 | 7247 | 11631 | 不同回合结果（合法行为差异），无错误 |
| Dustline | legacy | T ELIMINATION | 8735 | 3.462 | 6.379 | 4234 | 8166 | 基准 |
| Dustline | improved | T ELIMINATION | 9541 | 3.615 | 6.715 | 6205 | 10384 | 同结果，无错误 |

- 经典地图（Inferno/Mirage/Dustline）本地探测使用被 `.gitignore` 忽略的本机
  地图数据/`assets/local_reference`/`assets/models/dustline`（通过只读 junction
  暴露），不进入提交；CI 契约测试继续使用 tracked Gatehouse
  （`test_real_map_env.gd`）。
- 性能结论：优化后 improved 的 movement/brain 耗时与 legacy 同量级：Inferno
  均值帧时间 4.34 vs 4.48 ms（-3%）、Gatehouse +3.7%、Mirage +6.6%（但帧数
  10490→9676）、Dustline +4.4%（movement 计时 4.23→6.20 s，局部避让扫描
  有可测但有限的额外成本），远低于未优化 16 方向逐帧扫描（曾使 classic map
  movement 耗时约 2.4×）。行为结果在 Gatehouse/Inferno/Dustline 与旧规则
  一致；Mirage 回合结果不同但属合法移动决策差异（未见异常/错误）。
- 所有全图运行日志无 `SCRIPT ERROR`；各项均为单回合受控探测，不代表胜率。

## 2. 限制与后续

- 默认启用改进模式；若需回退可在角色记录传 `aiLocalAvoidance="legacy"` 或
  将 `GameState.local_avoidance_mode` 设为 `"legacy"`（未做 UI 设置）。
- 未重新导出 20261216 试玩包；未改发布包内容。探针覆盖 1 回合/图，非胜率
  结论；完整对局/多回合统计留给后续验收。
- 后续：在更大样本/动态队友真实对局中持续观察 blocked 指标与性能；若正式
  运行时表现稳定，保持默认启用。

## 3. 盲审修复（2026-12-25）

子代理只读盲审未发现 High 级缺陷，确认并修复的 Medium/Low：

- **stuck 计数陈旧**：等待/停止/到达/队伍订单真正变化时清理 avoidance 瞬时状态；
  实际位移达标直接把 `_avoidance_stuck_ticks` 归零，按 60 Hz 封顶 120 tick（不再
  累积到 999）；等待缓存期间不累计 stuck，清理后不会长期 0.6× 慢速或每 tick 全向
  扫描；wait 缓存被保留，避免等待时每帧 16 方向扫描。
- **蹲伏边顺序**：先应用当前导航边 `precise/crouch/quiet` 姿态，再做净空探查；
  wait 分支以 preserve-stance 停止，不清掉 crouch link 要求的姿态。
- **缓存**：缓存键加入目标方向扇区，方向变化立即失效。
- **诊断字段**：`_stop` 重置 `avoidance_maneuver="direct"`，不再在停止/到达后
  残留旧 sidestep/detour。
- **M2（仅文档收口）**：运行时故意保留“direct 0.55 m 单次探查、无 0.95 m 加分”
  的性能取舍，已在本文件顶部明确；若未来要恢复 0.95 m 等价规则，需要重新做
  L6/全图 A/B，而不是把旧 R62-G 证据当等价证明。
- **未改/未验证风险**：`local_avoidance_mode` 仍在 `configure()` 读取，局中直接改
  GameState 不会热切换已有 bot；多 bot 同时封死的最坏查询预算未做压力探针；
  tracked 地图没有 `crouch:true` 边，低顶 case 为条件性修复。
- 回归：`TacticalBotTestRunner` 61 PASS（新增 avoidance 瞬时状态复位/缓存失效/
  蹲伏保姿断言）；`MainStateFlow` 53、`MatchLifecycle` 13、`Gatehouse` 6、
  `TacticalBomb` 29 PASS；未重跑 R63-A 原动态探针/全图性能 A/B，原有 R63-A
  数值为修复前留档。
