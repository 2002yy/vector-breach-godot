# R64-B：自然观察接入正式游戏（可选实验模式，2026-12-19）

基线：R64-A P1 #199 合并后的 main `d892f16`（R63 冻结；默认经典 AI 不变）。
本批把 R64-A 的规则型自然观察作为正式游戏的可选实验模式接入，不改默认 AI、
不训练/引入神经网络、不重新导出试玩包。

## 0. 结论摘要

- 正式 AI 新增可选观察模式 `off / auto / calm / balanced / vigilant`（默认 `off`，
  即现有固定正弦肩部扫描）。`auto` 复用现有性格系统映射：cautious→calm、
  assault→vigilant、cooperative/neutral→balanced，避免重复配置性格；也可显式指定
  三档风格。设置面板、`UserSettings [ai] observation_mode`、`GameState` 与
  `BotProfile` 贯通，非法值回退 `off`。
- 视角仍由每个 bot 唯一的 `BotViewControl` 持有：自然模式接管 travel/idle，
  `look_at` 战斗瞄准优先级最高，战斗结束后通过 `sync_yaw` 连续接回，不抢占/不跳变；
  默认 `observation_style=""` 走原固定正弦路径，经典行为保持。
- 兼容性契约：`TacticalBotTests` 58 项、`MainStateFlowTests` 53 项通过（含观察模式
  映射、自动性格映射、感知侧翼、移动/任务执行、战斗瞄准优先、静止自然观察、
  设置 UI/持久化/非法值回退）。
- 三图同配置 A/B 与真实对局录像结果见 §3/§4。

## 1. 接入设计

### 1.1 配置与性格协调（避免重复配置）

- `BotProfile.gd`
  - `OBSERVATION_MODES = ["off","auto","calm","balanced","vigilant"]`；
    `normalize_observation_mode()` 将空/`classic`/非法值统一为 `off`。
  - `resolve_observation_style(personality, mode)`：`off`→`classic`；显式
    `calm/balanced/vigilant` 直接使用；`auto` 按现有性格映射
    cautious→calm、assault→vigilant、cooperative/neutral→balanced。
  - `build(..., observation_mode)` 在 profile 写入 `observation_mode` 与
    `observation_style`；不改变难度/性格/武器既有参数。
- `GameState.gd` / `UserSettings.gd`
  - `GameState.bot_observation_mode = "off"`（新增，默认关闭）。
  - `UserSettings.bot_observation_mode` 校验白名单、写入 `user://settings.cfg`
    的 `[ai] observation_mode`，启动与设置变化时同步 `GameState`；快照包含该字段。
- `StartMenu.gd`
  - 设置面板新增「AI 观察风格」：关闭（经典固定扫描）/ 跟随性格（自动）/
    自然·平静 / 自然·均衡 / 自然·警觉；默认关闭；说明文字注明自动映射关系。
- `TacticalBotBrain.gd`
  - `_apply_bot_profile()` 读取 `aiObservationMode`（记录覆盖）或
    `GameState.bot_observation_mode`，传入 `BotProfile.build()`；快照暴露
    `observation_style` 与 `attention_target`。
  - 视角仍只有 `_view`（`BotViewControl`）一个 owner；`_view_context()` 从现有
    `BotMapSemantics` 与合法感知（damage/heard/teammate report 时效、位置）提供
    `space`、合法记忆新鲜度/距离、自身位置和已检测计数，不增加非法信息。
  - `_view_combat_priority` 在每 tick 重置；`_aim_at()` 标记战斗瞄准优先，
    `_move_toward()` / `_move_to_or_hold()` 在自然模式下不再用 travel/idle 覆盖
    同帧战斗瞄准（特别覆盖 RETREAT 中先 aim 后 move 的双写场景）；经典模式路径
    不改写。
  - 自然模式下若整 tick 没有任何视角意图（如 HOLD/PATROL 原地），在存活且回合
    可行动时由 `view.idle()` 继续自然观察，避免站桩视角冻结。

### 1.2 视角执行与单 owner 仲裁

- `BotViewControl.gd`
  - `observation_style` 为空时完全保留原 travel/idle 固定正弦与 look_at 逻辑。
  - 非空时 `travel`/`idle` 调用内部 `ObservationAttentionController`；`look_at`
    仍为最高优先级战斗瞄准，并在每次战斗瞄准后 `sync_yaw(yaw)` 同步控制器运动
    学状态（不重置 RNG/配置），战斗结束后从当前朝向平滑恢复观察。
  - `idle(base_yaw, delta, context)` 新增可选 context，旧调用保持兼容；自然模式
    使用合法空间/记忆上下文。
- `ObservationAttentionController.gd` 新增 `sync_yaw()`，只同步 yaw/角速度/目标
  为路线基线，不改变配置与调度 RNG。

## 2. 兼容性测试

- `scripts/tests/TacticalBotTestRunner.gd` 新增
  `natural_observation_mode_bridge_and_priority`（连同原测试共 **58 tests PASS**）：
  - 默认 profile 为 classic；off 即使有性格也保持 classic；auto 映射
    cautious/assault/cooperative/neutral；显式风格覆盖自动；非法值回退 classic。
  - 自然 travel 峰值角速度 ≤3.6 rad/s；战斗 look_at 后观察平滑恢复、无跳变；
    默认 profile 的 brain/view 仍为 classic。
  - 自然静止观察持续扫描、峰值角速度受限；自然模式不阻碍 support 任务移动且不产生
    执行失败；自然侧翼观察通过合法感知发现侧向敌人；auto 性格集成到 brain。
  - 可见敌人触发 ACQUIRE/ENGAGE 时 `view_mode=="combat"`、`attention_target==""`，
    战斗瞄准优先。
- `scripts/tests/MainStateFlowTestRunner.gd`（**53 tests PASS**）：设置面板新增
  `BotObservation` 控件（5 选项，默认 off）；选择 balanced 同步 GameState 并持久化
  到 UserSettings；非法观察模式回退 off；测试后恢复原设置/GameState。
- 其他回归：`MatchLifecycleTestRunner` 13 PASS、`GatehouseMatchIntegrationTestRunner`
  6 PASS、`TacticalBombTestRunner` 29 PASS；R64-A 环境契约 42 checks；Python
  observation 单测 7 passed、含 R63/R64 选择集 39 passed；tooling gate
  `PYTHON_SUITES_OK gate=tooling files=33 cases=178`；ruff check/format 与
  `git diff --check` clean。
- 正式地图 A/B 使用 `tools/authoring/probe_ai_perf.gd` 新增 `observation_mode` 参数
  与视角连续性采样（10 Hz，alive bot，按 mode/target 统计）；汇总器
  `tools/ai/analyze_r64b.py` 生成 summary.json。
- 审查修复（#200）：`analyze_r64b.py` 在聚合 `view_mode_fraction` /
  `view_target_fraction` 时按所有回合的键并集统计，某回合未出现的键计 0，避免
  稀有行为的占比虚高或各占比之和大于 1；新增 `tools/tests/test_analyze_r64b.py`
  覆盖“travel/route 一回合 + idle/flank_left 一回合”应为各 0.5。使用既有原始
  数据重跑 `analyze_r64b.py` 重新生成 `summary.json`，未重跑比赛。

## 3. 三图同配置 A/B 对照

证据：`D:\AgentGamePipeline\evidence\r64b\ab_classic\`（6 个 `ai_perf` 报告 +
`summary.json`）。配置固定为经典 AI（`t_off/ct_off/decision_off`）、normal 难度、
无性格、improved local avoidance，仅切换 `bot_observation_mode`：`off` vs
`balanced`；三张正式地图（inferno-classic-local / mirage-classic-local /
dustline-depths）× seed 1 × 每格 1 回合，共 6 回合（有限样本，只作兼容性与方向
对照，不作胜率结论）。全部 6 格 exit 0、无 SCRIPT ERROR、真实执行失败 0。

整体：

| 观察模式 | 回合 | 安放完成 | 胜者 (T/CT) | 结果原因 | 帧均值 / P95 / P99 | 视角平均/最大角速度 | fixation 占比/平均时长 | 反转/秒 |
| --- | ---: | ---: | --- | --- | --- | --- | --- | ---: |
| `off`（经典） | 3 | 1/3 | 2 / 1 | 淘汰1、爆炸1、时间1 | 4.102 / 7.899 / 11.927 ms | 1.460 / 15.585 rad/s | 0.434 / 3.225 s | 1.007 |
| `balanced`（自然） | 3 | 1/3 | 1 / 2 | 爆炸1、时间2 | 3.417 / 6.633 / 9.911 ms | 1.024 / 5.866 rad/s | 0.485 / 1.869 s | 0.823 |

分地图明细：

| 地图 | 模式 | 结果 | 安放 | 帧均值/P95 (ms) | 失败 | 视角平均/最大角速度 | fixation 占比 |
| --- | --- | --- | ---: | --- | ---: | --- | ---: |
| dustline-depths | off | T 淘汰胜 | 0 | 3.037 / 5.885 | 0 | 0.622 / 14.792 | 0.513 |
| dustline-depths | balanced | CT 时间胜 | 0 | 2.871 / 5.660 | 0 | 0.850 / 5.494 | 0.572 |
| inferno-classic-local | off | T 爆炸胜 | 1 | 5.507 / 10.682 | 0 | 1.714 / 15.643 | 0.371 |
| inferno-classic-local | balanced | T 爆炸胜 | 1 | 3.801 / 7.291 | 0 | 1.153 / 6.110 | 0.422 |
| mirage-classic-local | off | CT 时间胜 | 0 | 3.761 / 7.131 | 0 | 2.043 / 16.321 | 0.418 |
| mirage-classic-local | balanced | CT 时间胜 | 0 | 3.578 / 6.949 | 0 | 1.068 / 5.994 | 0.462 |

- 自然模式三图均实际运行且 profile style 全为 `balanced`，目标占比：route 0.78、
  flank_left 0.053、flank_right 0.054、rear 0.041、memory 0.039、confirm 0.000
  （combat/非观察由 look_at 接管）；经典模式保持原 style classic。
- 任务完成：该有限样本中 planted 均为 1/3（Inferno 均 T 爆炸）；Mirage 均 CT 时间胜；
  Dustline 一格为 T 淘汰胜、一格 CT 时间胜。样本不足，不归因平衡/胜率变化。
- 帧时间：本样本 balanced 均值/P95/P99 均低于 off（约低 16–17%），但与对局内容和
  单回合波动强相关，**不能据此宣称性能优化**；可确认的是未见性能回退。
- 视角连续性：最大角速度明显降低（15.6→5.9 rad/s），平均角速度降低，fixation
  占比提高；最长 fixation 仍约 60 s（静默/未更新视角的个别 bot 样本），因此不把
  单一 max fixation 当作验收指标；单位置 bot 视角驱动与真实对局整体仍有差异。
  注意：自然模式的 `max_turn_rate/max_turn_accel` 约束只作用于观察控制器
  （travel/idle）；战斗 `look_at` 故意保留经典瞄准时长，不受 2.7/3.6/4.2 rad/s
  观察上限约束，因此上表按 10 Hz 采样的 max 包含战斗瞄准段（盲审口径澄清）。
  盲审修复了记忆反应延迟和记忆扫视停留计时（见 `REVIEW_FIXES_2026-12-25.md`）；
  本文件三图 A/B 数值是修复前留档，未重跑。
- 局限：每格 1 回合、仅 seed 1；A/B 更完整的多回合/性能基准仍待 R66 或后续专项。

## 4. 真实对局人眼观感对照录像

- 探针：`scripts/tests/MatchObservationCapture.gd` +
  `scenes/tests/MatchObservationCapture.tscn`：真实 5v5 Dustline Depths seed 1
  对局；本地玩家由现有 `MatchSpectator` 第一人称观战一名 CT 进攻/防守 AI，录其
  实际移动、视角和 HUD；仅切换 `bot_observation_mode` off/balanced，其余配置相同。
- `--write-movie` 24 fps，每段约 9.6 s（含加载/入场；裁掉前 1.8 s 后约 8 s 实际
  对局画面）；录制日志确认 `balanced` 目标 bot style=balanced，`off` style=""。
- 证据：
  - `D:\AgentGamePipeline\evidence\r64b\video\r64b_match_balanced.mp4`
  - `D:\AgentGamePipeline\evidence\r64b\video\r64b_match_off.mp4`
  - 抽帧接触表 `r64b_match_balanced_contact.png` / `r64b_match_off_contact.png`
  - 采集日志 `match_balanced.log` / `match_off.log`（退出时 Godot 报 2 resources
    still in use 的引擎退出提示，无 SCRIPT ERROR；不影响录制内容）
- 已查看抽帧：两段均为真实地图、武器第一人称、观战 HUD 与真实 AI 移动/交战；
  balanced 与 off 的画面差异以观察视角转动为主。该录像用于人眼观感对照与留档，
  不替代真人主观体验评分；实际观感（自然度、是否晃动/呆板）仍需人工查看确认。

## 5. 限制与下一步

- 本批未改默认 AI（`bot_observation_mode="off"`）、未训练神经网络、未导出试玩包；
  classic 路径保持原固定正弦观察。
- 真实对局样本为有限种子/单回合自动化 A/B，胜负与 planted 率只作兼容性与方向参考，
  不是平衡/胜率结论；人眼观感以录像抽帧与连续观看核对，仍需玩家实机确认。
- 静默站桩自然观察依赖 brain tick 兜底；如后续有新的视角写入模块，应继续通过
  `BotViewControl` 或显式优先级标记接入，避免绕过单 owner。
- 下一步 R65 团队决策与协作策略，R66 难度/性格/体验校准；观察风格可作为 R66
  性格表现的一部分继续调校。
