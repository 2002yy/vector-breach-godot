# R64-A P1：规则型自然观察与注意力（2026-12-19）

基线：R64-A P0 #198 合并后的 main `9693412`（R63 冻结、保留默认关闭实验模型）。
本批只做规则侧自然观察控制器与评估，不训练/引入神经网络、不改正式 AI 默认配置、
不重新导出试玩包。审查修复后未按留出结果继续调参，仅复测并更新证据。

## 0. 结论摘要

1. 新增 `scripts/ai/ObservationAttentionController.gd`，把观察拆成三层：
   - **注意目标**：路径前方、左右侧翼、合法记忆点、交汇点左右扫视、开阔地后向
     检查、新发现确认；只读取合法状态，不读取场景名/未检测威胁。
   - **注意调度**：按性格/目标类型非固定时长停留，事件驱动切换（新记忆、新发现、
     路径转弯、后向检查到期、记忆衰减后的复检），侧翼交替/未检查侧压力、目标
     承诺时间与路线回正。
   - **视角执行**：带停止距离制动的加速度/角速度限速平滑扫视，连续目标跟踪不
     重置速度；到达后稳定停留，不再叠加固定正弦摆动。
2. 在 `ObservationBehaviorEnv.gd` 增加 3 个规则自然观察对照：
   `natural_calm` / `natural_balanced` / `natural_vigilant`。性格差异包含停留时长、
   前向偏置、扫视幅度/速度/加速度、记忆衰减与复检频率、交汇点扫视、后向检查间隔
   和静止观察节奏，而不只是扫描速度。
3. `observation_metrics.py` 增加观察连续性指标：fixation 段数、平均/最长 fixation
   时长（与既有角速度/加速度/加加速度、方向反转、周期集中度、覆盖/熵、记忆注意、
   检测/警戒暴露/任务成功一起评估），避免只压低周期性却变成无意义乱转。
4. 审查修复（#199 两项）：
   - **重置完整性**：`reset()` 清空 `_rear_side`、`_target_side`、`_idle_mode`、
     `_memory_active_now`、`_junction_pending`、`_prev_junction` 等全部回合相关状态；
     同一环境连续运行 `junction_cross` / `open_flank` / `corridor_flank` 不再受上一
     回合影响，新增顺序隔离回归。
   - **转向限速**：改为连续状态（yaw + 角速度）推进的加速度/角速度限速扫视；目标在
     扫视过程中变化时保留当前位置/速度状态并继续按限速走向新目标，不会因重设终点
     瞬间跳变。Godot 契约对三档性格测试动态改向，峰值角速度严格不超过 2.7 / 3.6 /
     4.2 rad/s。
5. 最终留出评估（**配置冻结后使用未查看过的 seeds 84000–84019**，20 seeds × 9
   场景 = 180 回合/对照，共 720 回合 / 14.26 s，持跨窗口锁；修复后仅复测，不调参）：
   - 任务成功：`rule_default` 60.0% → `natural_calm` 84.4%、`natural_balanced`
     **83.9%**、`natural_vigilant` **86.7%**；检测率 60.8% → 86.1% / 85.6% / 88.6%。
   - 自然性：周期集中度 0.522 → 0.413 / 0.374 / 0.362（静止观察 0.893 →
     0.405 / 0.461 / 0.487）；平均绝对角速度 0.63 → 1.17 / 1.41 / 1.70 rad/s；
     平均 fixation 时长 0.158 s → 0.370 / 0.371 / 0.328 s；方向反转 0.133 →
     0.097 / 0.050 / 0.117 /s；占用方位箱 3.39 → 5.13 / 6.27 / 6.64；熵 0.433 →
     0.580 / 0.628 / 0.651。
   - 缺口改善：`rear_flank` 0% → 100%（全部自然对照），`cover_peek` 0% → 80% /
     80% / 100%，`random_mix` 40% → 60% / 65% / 75%，`memory_stale` 0% → 45% /
     40% / 30%，`junction_cross` 100% → 100% / 100% / 100%。短板：`natural_calm`
     记忆新鲜 80%、`natural_balanced` 记忆新鲜 90%、`natural_vigilant` 走廊 75%，
     `calm/balanced` 随机组合 60%/65%，`cover_peek` 80%。
   - 固定步长采样下 jerk 均值高于正弦基线（63 / 98 / 138 rad/s³），主要来自更短
     的限速扫视加速阶段；它不直接等于画面观感，因此补了真实 Foundry Reforged
     地图的短片抽帧核对（见 §4），正式观感验收仍留给 R64-B 实机验证。
6. 真实游戏短片验证：新增 `NaturalAttentionCapture` 视觉探针，在真实 Foundry
   Reforged 地图 `mid` 路线用自然观察控制器驱动第一人称视角（6 s、24 fps，6 次
   注意目标切换、峰值角速度 3.60 rad/s）并与 `rule_default` 固定正弦对照；证据
   视频 `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid.mp4`
   与 `rule_default_foundry_mid.mp4`（已裁掉开场加载/菜单）及接触表 PNG。该探针
   只覆盖真实地图下的视角转向与画面连续性，不含战斗/团队 AI，也不是正式游戏
   AI 集成（R64-B 范围）。
7. 当前结论：**仍不训练新神经网络**。规则自然观察已经把整体任务成功、后向/掩体/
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
  （calm 0.4–0.8 s / balanced 0.35–0.7 s / vigilant 0.25–0.55 s），低于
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
- 0.35 s 是复检分支的切换间隔门槛，不是所有目标切换的全局最短承诺时间；常规
  停留由各目标 dwell 范围控制，新记忆/新检测/路径变化等事件可提前切换。记忆复检
  可打断长扫视/停留，但不会打断 confirm；新记忆先遵守反应延迟再成为目标（盲审修复）。
- 静止观察使用较短的 `idle_dwell_scale`，使站桩观察更勤快地巡视左右；开阔地后向
  检查与交汇点扫视使用独立节奏参数，不只是改变扫描速度。

### 1.3 视角执行

`_apply_motion` 使用连续状态（yaw + 角速度）：
- 最大角速度 `max_turn_rate`（calm 2.7 / balanced 3.6 / vigilant 4.2 rad/s）与最大
  角加速度 `max_turn_accel`（12 / 18 / 26 rad/s²）；
- 期望速度受停止距离制动 `sqrt(2 * accel * |error|)` 与近目标线性收敛限制，再经
  `move_toward` 限加速度并夹在最大角速度内；
- 除 `confirm` 外，目标在运动中变化时只更新目标并继续推进当前速度状态，不重置到
  零速度，也不会瞬间跳到新终点；`confirm` 会以当前朝向停住扫描作短暂确认；每步
  yaw 变化严格 ≤ `max_turn_rate * dt`；
- 到达死区（≤0.004 rad 且角速度 ≤0.03 rad/s）后稳定保持，不再有固定正弦偏移。

### 1.4 性格参数（与代码 `PROFILES` 一致）

| 性格 | 走廊/开阔/房间侧翼角 | 路线停留 | 侧翼停留 | 记忆复检 / 衰减 | 后向首次 / 间隔 | idle 倍率 | 峰值角速度 / 加速度 |
| --- | --- | --- | --- | --- | --- | ---: | --- |
| `natural_calm` | 0.86 / 0.82 / 0.86 | 0.25–0.50 s | 0.32–0.60 s | 0.4–0.8 s / 0.45 | 1.2–2.0 s / 3.0–5.0 s | 0.60 | 2.7 rad/s / 12 rad/s² |
| `natural_balanced` | 0.86 / 0.88 / 0.84 | 0.18–0.38 s | 0.38–0.72 s | 0.35–0.7 s / 0.50 | 0.9–1.6 s / 2.2–3.8 s | 0.65 | 3.6 rad/s / 18 rad/s² |
| `natural_vigilant` | 0.86 / 0.92 / 0.82 | 0.22–0.45 s | 0.26–0.52 s | 0.25–0.55 s / 0.60 | 0.55–1.05 s / 1.5–2.6 s | 0.52 | 4.2 rad/s / 26 rad/s² |

（交汇点角度 calm 1.0 / balanced 1.08 / vigilant 1.05；完整权重、停留、确认与
后向检查参数在控制器 `PROFILES` 中；calm 有更高前向权重与更长停留，vigilant 更高
侧翼/交汇点/后向权重与更短停留，三者保留不同的记忆持续性与静止观察习惯。）

## 2. 评估设置

- 环境：`ObservationBehaviorEnv.gd` 现有 9 场景、110° FOV、34 m 视距、AABB 掩体
  LOS、合法记忆 TTL、威胁激活/移动/警戒暴露，与 P0 相同；本批不改场景难度/地图。
- 指标补充（`observation_metrics.py`）：`view_smoothness` 增加 `fixation_segments`、
  `mean_fixation_seconds`、`longest_fixation_seconds`，`summarize_metrics` 相应新增；
  原有平滑度/周期/覆盖/熵/记忆/检测指标保持不变。
- 调参 seeds：`64000–64004`（5 seeds/场景），仅用于开发期参数调整；在冻结配置前
  还跑过一次 `74000–74019` 对照以检查稳定性（不作为最终留出证据）。
- **最终留出 seeds：`84000–84019`**（20 seeds/场景，配置冻结后才生成），未参与
  调参。审查修复后仅在该留出集复测，不用其结果继续调参。每对照 180 回合，4 对照
  共 720 回合。诊断运行持有跨窗口锁，无残留服务器。
- 修复前留出证据 `holdout_natural_final.json`（任务成功 60.0% → 75.6/88.3/87.2%）
  保留作对照；修复后最终证据 `holdout_natural_fixed.json`。

## 3. 最终留出结果（seeds 84000–84019，审查修复后复测）

整体（180 回合/对照）：

| 对照 | 任务成功 | 检测率 | 检测延迟 | 警戒暴露 | 平均角速度 | 峰值角速度 | 周期集中度 | 平均固定时长 | 反转/秒 | 占用箱/熵 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `rule_default` | 60.0% | 60.8% | 0.226 s | 0.122 s | 0.627 | 2.51 | 0.522 | 0.158 s | 0.133 | 3.39 / 0.433 |
| `natural_calm` | 84.4% | 86.1% | 0.754 s | 0.049 s | 1.173 | 2.70 | 0.413 | 0.370 s | 0.097 | 5.13 / 0.580 |
| `natural_balanced` | 83.9% | 85.6% | 0.658 s | 0.027 s | 1.408 | 3.60 | 0.374 | 0.371 s | 0.050 | 6.27 / 0.628 |
| `natural_vigilant` | **86.7%** | **88.6%** | 0.723 s | **0.025 s** | 1.702 | 4.20 | **0.362** | 0.328 s | 0.117 | **6.64 / 0.651** |

静止观察（idle_watch）周期集中度：`rule_default` 0.893 → 0.405 / 0.461 / 0.487；
方向占比（前向/侧向/大偏角）`rule_default` 0.643/0.329/0.029 → calm
0.454/0.455/0.091、balanced 0.332/0.492/0.176、vigilant 0.345/0.461/0.194。
补充：`rule_default` jerk 15.2；自然三档 63.4 / 98.4 / 138.0 rad/s³（10 Hz 采样下
短扫视峰值；需结合真实画面核对，见 §4）。

分场景任务成功率（20 seeds/场景）：

| 场景 | rule_default | natural_calm | natural_balanced | natural_vigilant |
| --- | ---: | ---: | ---: | ---: |
| corridor_flank | 100% | 95% | 80% | **75%** |
| open_flank | 100% | 100% | 100% | 100% |
| junction_cross | 100% | 100% | 100% | 100% |
| memory_fresh | 100% | 80% | 90% | 100% |
| memory_stale | 0% | 45% | 40% | 30% |
| rear_flank | 0% | 100% | 100% | 100% |
| idle_watch | 100% | 100% | 100% | 100% |
| cover_peek | 0% | 80% | 80% | 100% |
| random_mix | 40% | 60% | 65% | 75% |

解读与短板：

- 自然观察整体把任务成功从 60% 提到 83.9–86.7%，主要来自后向检查、掩体短暂
  LOS 窗口后的侧向恢复、记忆复检与随机组合覆盖；同时明显降低周期集中度、提高
  方位覆盖/熵和固定观察时长，性格之间在停留/记忆/后向/交汇点习惯上有可测差异。
- 三档自然观察在最终留出集都在 84–87%；`natural_balanced` 作为 R64-B 接入候选
  是因其速率/覆盖居中，不代表它在留出集上显著优于其他两档。
- `natural_vigilant` 走廊 75% 说明“扫得更勤/更宽/更快”仍可能错过短暂窗口；
  `natural_calm` / `natural_balanced` 记忆新鲜 80% / 90% 是复检时序与威胁经过点
  偶发错开；`random_mix` 与 `cover_peek` 仍有提升空间。这是规则基线诊断，不是
  对真实比赛胜率的结论。

## 4. 真实游戏画面短片验证

- 探针：`scripts/tests/NaturalAttentionCapture.gd` + `scenes/tests/NaturalAttentionCapture.tscn`，
  加载真实 `Foundry Reforged` 地图与 `mid` 路线，玩家/相机沿路线以 3.3 m/s 前进；
  视角分别由 `natural_balanced`（room 合法上下文）与正式 `rule_default` 驱动，其
  余游戏场景/HUD/武器观感保持项目现状。
- 采集：`--write-movie` 24 fps、6.0 s、148 帧；修复后重录 `natural_balanced` 记录
  6 次注意目标切换、峰值角速度 3.60 rad/s（等于该档上限）；`rule_default` 为固定
  正弦（无注意目标切换）。之后用 ffmpeg 裁掉开场加载/菜单（前 1.5 s）得到 4.5 s
  实际游戏画面 MP4。
- 证据：
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid.mp4`
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\rule_default_foundry_mid.mp4`
  - `D:\AgentGamePipeline\evidence\r64a\p1\video\natural_attention_foundry_mid_contact.png`
  - 采集日志 `natural_mid.log`（修复前）/ `natural_mid_fixed.log`（修复后）/
    `rule_mid.log`。
- 人工抽帧观察：真实地图下画面连续、扫视平滑转向并在目标处稳定停留，侧向/回正
  变化来自注意目标而不是固定正弦；短片只是视角行为验证，不覆盖战斗、团队、完整
  对局性能或真实玩家体验评分（正式游戏可选模式与性能验收归 R64-B）。

## 5. 测试与证据

- 环境/控制器契约：`tools/authoring/test_observation_env.gd` **42 checks** 0 失败
  （在 P0 26 项与 P1 37 项基础上增加：连续 junction/open 回合顺序隔离、三档性格
  动态改向峰值角速度不超过上限）。
- Python 单测：`tools/tests/test_observation_env.py` **7 passed**（新增 fixation
  段/时长测试与既有非法 CLI/GD 契约）。
- 回归/工具门禁：包含 R63/R64 回归选择集的 pytest 共 **39 passed**；tooling gate
  `PYTHON_SUITES_OK gate=tooling files=33 cases=178`；ruff check/format 与
  `git diff --check` clean。
- 评估证据：
  - `D:\AgentGamePipeline\evidence\r64a\p1\holdout_natural_fixed.json`（审查修复后
    最终留出 seeds 84000–84019，720 回合/14.26 s）
  - `D:\AgentGamePipeline\evidence\r64a\p1\holdout_natural_final.json`（修复前留出
    对照，720 回合/15.95 s）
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
