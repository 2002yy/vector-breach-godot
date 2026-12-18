# R64-A P1：规则型自然观察与注意力（2026-12-19）

基线：R64-A P0 #198 合并后的 main `9693412`（R63 冻结、保留默认关闭实验模型）。
本批只做规则侧自然观察控制器与评估，不训练/引入神经网络、不改正式 AI 默认配置、
不重新导出试玩包。

## 0. 结论摘要

1. 新增 `scripts/ai/ObservationAttentionController.gd`，把观察拆成三层：
   - **注意目标**：路径前方、左右侧翼、合法记忆点、交汇点左右扫视、开阔地后向
     检查、新发现确认；只读取合法状态，不读取场景名/未检测威胁。
   - **注意调度**：按性格/目标类型非固定时长停留，事件驱动切换（新记忆、新发现、
     路径转弯、后向检查到期、记忆衰减后的复检），侧翼交替/未检查侧压力、目标
     承诺时间与路线回正。
   - **视角执行**：最小加加速度（minimum-jerk）平滑扫视，按距离/性格限速和限时；
     到达后稳定停留，不再叠加固定正弦摆动。
2. 在 `ObservationBehaviorEnv.gd` 增加 3 个规则自然观察对照：
   `natural_calm` / `natural_balanced` / `natural_vigilant`。性格差异包含停留时长、
   前向偏置、扫视幅度/速度、记忆衰减与复检频率、交汇点扫视、后向检查间隔和静止
   观察节奏，而不只是扫描速度。
3. `observation_metrics.py` 增加观察连续性指标：fixation 段数、平均/最长 fixation
   时长（与既有角速度/加速度/加加速度、方向反转、周期集中度、覆盖/熵、记忆注意、
   检测/警戒暴露/任务成功一起评估），避免只压低周期性却变成无意义乱转。
4. 最终留出评估（**在冻结规则后使用未查看过的 seeds 84000–84019**，20 seeds × 9
   场景 = 180 回合/对照，共 720 回合 / 15.95 s，持跨窗口锁）：
   - 任务成功：`rule_default` 60.0% → `natural_calm` 75.6%、`natural_balanced`
     **88.3%**、`natural_vigilant` 87.2%；检测率 60.8% → 79.7% / 88.9% / 88.1%。
   - 自然性：周期集中度 0.522 → 0.442 / 0.393 / 0.375（静止观察 0.893 →
     0.452 / 0.384 / 0.488）；平均绝对角速度 0.63 → 0.98 / 1.13 / 1.41 rad/s；
     平均 fixation 时长 0.158 s → 0.394 / 0.405 / 0.323 s；方向反转 0.133 →
     0.103 / 0.114 / 0.133 /s；占用方位箱 3.39 → 5.24 / 5.66 / 6.26；熵 0.433 →
     0.578 / 0.607 / 0.643。
   - 缺口改善：`rear_flank` 0% → 100%（全部自然对照），`cover_peek` 0% → 75% /
     75% / 95%，`random_mix` 40% → 65% / 80% / 85%，`memory_stale` 0% → 25% /
     55% / 45%。短板：`natural_vigilant` 走廊侧翼 60%（更快更宽不保证命中短暂
     窗口），`natural_calm` 交汇点 55%（慢扫视/停留导致警戒暴露超阈值），
     `natural_balanced` / `calm` 的 `cover_peek` 仍 75%。
   - 固定步长采样下 jerk 均值显著高于正弦基线（41 / 71 / 100 rad/s³），主要来自
     短扫视加速阶段；它不直接等于画面观感，因此补了真实 Foundry Reforged 地图的
     短片抽帧核对（见 §4），正式观感验收仍留给 R64-B 实机验证。
5. 真实游戏短片验证：新增 `NaturalAttentionCapture` 视觉探针，在真实 Foundry
   Reforged 地图 `mid` 路线用自然观察控制器驱动第一人称视角（6 s、24 fps，6 次
   注意目标切换、峰值角速度 3.59 rad/s）并与 `rule_default` 固定正弦对照；证据
   视频 `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid.mp4`
   与 `rule_default_foundry_mid.mp4`（已裁掉开场加载/菜单）及接触表 PNG。该探针
   只覆盖真实地图下的视角转向与画面连续性，不含战斗/团队 AI，也不是正式游戏
   AI 集成（R64-B 范围）。
6. 当前结论：**仍不训练新神经网络**。规则自然观察已经把整体任务成功、后向/掩体/
   随机组合覆盖和自然性同时做上去，且性格可控；先进入 R64-B 验证正式游戏可选
   模式、性能与实机表现，之后再决定学习能力该投入哪里。

## 1. 三层观察控制

`ObservationAttentionController.gd` 每次 `update(delta, legal_context)` 返回
`{yaw, yaw_velocity, target_yaw, target_kind, switch_count}`。控制器只接收合法上下文：
`path_yaw`、空间类别/交汇点、idle、合法记忆（active/age_ratio/distance/point）、
自身位置、已检测数量；不接收场景名、控制名或未检测威胁位置。

### 1.1 注意目标

候选目标：`route`、`flank_left`、`flank_right`、`memory`、`rear`（仅开阔地）、
`confirm`。注意目标选择权重由性格参数、侧翼未检查时间压力、上一次偏侧惩罚、对侧
交替奖励、记忆新鲜度与接近度、交汇点权重共同决定。

- **记忆衰减**：`freshness = (1 - age_ratio)^decay_power`（calm 0.45 / balanced
  0.50 / vigilant 0.60），权重随记忆年龄平滑降低；活跃期间按性格间隔复检
  （calm 0.9–1.5 s / balanced 0.65–1.2 s / vigilant 0.45–0.9 s），低于
  `recheck_floor` 后不再复检；过期记忆完全无目标/无复检。
- **事件驱动**：新记忆出现 → 反应延迟后强制注意记忆点；新检测 → 在当前观察方向
  短暂 confirm 停留；路径方向变化 >0.45 rad → 转向新路径；进入交汇点 → 按随机
  顺序左右各扫一次；开阔地后向到期 → 强制后向检查并重置随机间隔。
- **合法回忆**：记忆点按当前自身位置重算方位并平滑跟踪；过期立即回到路径注意。

### 1.2 注意调度

- 每个目标类型按性格范围采样停留时长；扫视期间暂停停留计时，到达后开始真实停留。
- 侧翼用 `side_pressure` 与 `_side_elapsed_*` 避免长期遗漏一侧；`flank_repeat_penalty`
  和 `side_alternate_bonus` 避免原侧连续重复；路线重复权重降低，形成“看前—看侧—
  回正—看另一侧”的自然节奏，而不是随机乱转。
- 目标最短承诺时间 0.35 s；记忆复检可打断长扫视/停留，但不会打断 confirm。
- 静止观察使用较短的 `idle_dwell_scale`，使站桩观察更勤快地巡视左右；开阔地后向
  检查与交汇点扫视使用独立节奏参数，不只是改变扫描速度。

### 1.3 视角执行

`_apply_motion` 用 minimum-jerk（`smoothstep` 五次曲线）从当前 yaw 平滑扫到目标：
扫视时长 = `clamp(max(1.875 * distance / max_turn_rate, saccade_base +
distance / saccade_speed), saccade_min, saccade_max)`；到达后 yaw 稳定保持，不再有
固定正弦偏移。三档峰值角速度上限：calm 2.7 / balanced 3.6 / vigilant 4.2 rad/s。

### 1.4 性格参数（摘录）

| 性格 | 走廊/开阔/房间侧翼角 | 路线停留 | 侧翼停留 | 记忆复检 | 后向首次/间隔 | idle 停留倍率 | 峰值角速度 |
| --- | --- | --- | --- | --- | --- | ---: | ---: |
| `natural_calm` | 0.86 / 0.82 / 0.82 | 0.25–0.50 s | 0.38–0.72 s | 0.9–1.5 s，衰减 0.45 | 1.2–2.0 s / 3.0–5.0 s | 0.65 | 2.7 rad/s |
| `natural_balanced` | 0.86 / 0.88 / 0.84 | 0.22–0.45 s | 0.32–0.60 s | 0.65–1.2 s，衰减 0.50 | 0.9–1.6 s / 2.2–3.8 s | 0.60 | 3.6 rad/s |
| `natural_vigilant` | 0.90 / 0.92 / 0.88 | 0.18–0.38 s | 0.26–0.52 s | 0.45–0.9 s，衰减 0.60 | 0.55–1.05 s / 1.5–2.6 s | 0.52 | 4.2 rad/s |

（完整权重、停留、交汇点、确认、后向检查参数在控制器 `PROFILES` 中；`calm` 有
更高前向权重与更长停留，`vigilant` 更高侧翼/交汇点/后向权重与更短停留，三者
保留不同的记忆持续性与静止观察习惯。）

## 2. 评估设置

- 环境：`ObservationBehaviorEnv.gd` 现有 9 场景、110° FOV、34 m 视距、AABB 掩体
  LOS、合法记忆 TTL、威胁激活/移动/警戒暴露，与 P0 相同；本批不改场景难度/地图。
- 指标补充（`observation_metrics.py`）：`view_smoothness` 增加 `fixation_segments`、
  `mean_fixation_seconds`、`longest_fixation_seconds`，`summarize_metrics` 相应新增；
  原有平滑度/周期/覆盖/熵/记忆/检测指标保持不变。
- 调参 seeds：`64000–64004`（5 seeds/场景），仅用于开发期参数调整；在冻结配置前
  还跑过一次 `74000–74019` 对照以检查稳定性（不作为最终留出证据）。
- **最终留出 seeds：`84000–84019`**（20 seeds/场景，配置冻结后才生成），未参与
  调参。每对照 180 回合，4 对照共 720 回合约 15.95 s。诊断运行持有跨窗口锁，
  无残留服务器。

## 3. 最终留出结果（seeds 84000–84019）

整体（180 回合/对照）：

| 对照 | 任务成功 | 检测率 | 检测延迟 | 警戒暴露 | 平均角速度 | 峰值角速度 | 周期集中度 | 平均固定时长 | 反转/秒 | 占用箱/熵 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `rule_default` | 60.0% | 60.8% | 0.226 s | 0.122 s | 0.627 | 2.51 | 0.522 | 0.158 s | 0.133 | 3.39 / 0.433 |
| `natural_calm` | 75.6% | 79.7% | 0.943 s | 0.116 s | 0.980 | 2.72 | 0.442 | 0.394 s | 0.103 | 5.24 / 0.578 |
| `natural_balanced` | **88.3%** | **88.9%** | 0.735 s | **0.029 s** | 1.131 | 3.61 | 0.393 | **0.405 s** | 0.114 | 5.66 / 0.607 |
| `natural_vigilant` | 87.2% | 88.1% | **0.644 s** | 0.022 s | 1.414 | 4.18 | **0.375** | 0.323 s | 0.133 | **6.26 / 0.643** |

静止观察（idle_watch）周期集中度：`rule_default` 0.893 → 0.452 / 0.384 / 0.488；
方向占比（前向/侧向/大偏角）`rule_default` 0.643/0.329/0.029 → calm
0.441/0.438/0.121、balanced 0.352/0.467/0.181、vigilant 0.360/0.428/0.212。
补充：`rule_default` jerk 15.2；自然三档 41.2 / 70.6 / 100.2 rad/s³（10 Hz 采样下
短扫视峰值；需结合真实画面核对，见 §4）。

分场景任务成功率（20 seeds/场景）：

| 场景 | rule_default | natural_calm | natural_balanced | natural_vigilant |
| --- | ---: | ---: | ---: | ---: |
| corridor_flank | 100% | 95% | 90% | **60%** |
| open_flank | 100% | 95% | 100% | 100% |
| junction_cross | 100% | **55%** | 100% | 100% |
| memory_fresh | 100% | 70% | 95% | 100% |
| memory_stale | 0% | 25% | 55% | 45% |
| rear_flank | 0% | 100% | 100% | 100% |
| idle_watch | 100% | 100% | 100% | 100% |
| cover_peek | 0% | 75% | 75% | 95% |
| random_mix | 40% | 65% | 80% | 85% |

解读与短板：

- 自然观察整体把任务成功从 60% 提到 75.6–88.3%，主要来自后向检查、掩体短暂
  LOS 窗口后的侧向恢复、记忆复检与随机组合覆盖；同时明显降低周期集中度、提高
  方位覆盖/熵和固定观察时长，性格之间在停留/记忆/后向/交汇点习惯上有可测差异。
- `natural_balanced` 是当前最均衡候选；`natural_vigilant` 检测延迟最短、覆盖最广，
  但走廊侧翼 60% 说明“扫得更勤/更宽”会在短暂窗口上反而漏检；`natural_calm`
  前向停留更久、动作更慢，交汇点 55% 暴露慢扫视面对警戒距离的代价。
- `memory_fresh` 未达 100% 是因为记忆复检时序与威胁经过点的窗口偶发错开；这是
  规则基线诊断，不是对真实比赛胜率的结论。

## 4. 真实游戏画面短片验证

- 探针：`scripts/tests/NaturalAttentionCapture.gd` + `scenes/tests/NaturalAttentionCapture.tscn`，
  加载真实 `Foundry Reforged` 地图与 `mid` 路线，玩家/相机沿路线以 3.3 m/s 前进；
  视角分别由 `natural_balanced`（room 合法上下文）与正式 `rule_default` 驱动，其
  余游戏场景/HUD/武器观感保持项目现状。
- 采集：`--write-movie` 24 fps、6.0 s、148 帧；`natural_balanced` 记录 6 次注意目标
  切换、峰值角速度 3.59 rad/s；`rule_default` 为固定正弦（无注意目标切换）。之后
  用 ffmpeg 裁掉开场加载/菜单（前 1.5 s）得到 4.5 s 实际游戏画面 MP4。
- 证据：
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid.mp4`
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\rule_default_foundry_mid.mp4`
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid_contact.png`
  - 采集日志 `natural_mid.log` / `rule_mid.log`。
- 人工抽帧观察：真实地图下画面连续、扫视平滑转向并在目标处稳定停留，侧向/回正
  变化来自注意目标而不是固定正弦；短片只是视角行为验证，不覆盖战斗、团队、完整
  对局性能或真实玩家体验评分（正式游戏可选模式与性能验收归 R64-B）。

## 5. 测试与证据

- 环境/控制器契约：`tools/authoring/test_observation_env.gd` **37 checks** 0 失败
  （在 P0 26 项基础上增加自然观察确定性、与固定正弦差异、calm/vigilant 习惯差异、
  角速度上限、注意目标集合合法、新鲜记忆触发/过期记忆不触发注意）。
- Python 单测：`tools/tests/test_observation_env.py` **7 passed**（新增 fixation
  段/时长测试与既有非法 CLI/GD 契约）。
- 回归/工具门禁：包含 R63/R64 回归选择集的 pytest 共 **39 passed**；tooling gate
  `PYTHON_SUITES_OK gate=tooling files=33 cases=178`；ruff check/format 与
  `git diff --check` clean。
- 评估证据：
  - `D:\AgentGamePipeline\evidence\r64a\p1\holdout_natural_final.json`（最终未查看
    seeds 84000–84019，720 回合/15.95 s）
  - `D:\AgentGamePipeline\evidence\r64a\p1\holdout_natural_v1.json`（早期 74000–74019
    对照，720 回合/14.63 s）
  - `D:\AgentGamePipeline\evidence\r64a\p1\dev_natural_v9.json`（开发 seeds 64000–64004
    最终调参版本，135 回合）
  - 中间开发版本 dev_natural_v1..v8 保留作调参记录，不参与最终结论。

## 6. 限制与下一步

- 仍是轻量运动学评估（6 s 片段、20 留出 seeds/场景，无真实角色动画/物理/战斗/
  完整地图对局）；成功率为评估环境诊断，不是实战胜率或人类观感评分。
- 维持默认关闭实验模型与 R63 冻结；本批不训练神经网络、不改正式 AI、不导出试玩包。
- jerk 指标在 10 Hz 采样下对短扫视峰值敏感，不能单独当作画面流畅度结论；真实
  观感需 R64-B 实机/录像验证。
- 下一步 R64-B：把 `natural_balanced` 作为正式游戏**可选模式**接入（默认仍为现有
  规则/默认关闭），验证真实对局表现、性能/帧率、与现有 `TacticalBotBrain` 观察
  上下文对齐以及回退/开关；R65 再研究团队决策与协作策略，R66 校准难度/性格/体验。
