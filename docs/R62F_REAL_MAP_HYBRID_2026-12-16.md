# R62-F：真实地图迁移与混合导航（2026-12-16/17）

基线：main `01197b8`（R62-D/E 已合入；20261216 试玩包保持不变）。本批扩展
真实地图训练环境 L4–L7，比较纯规则导航、纯学习型局部移动与“全局规则寻路 +
学习型局部移动 + 受阻回退”三种方案，并在严格地图/区域切分下用小型/中型模型
做 BC warm-start + PPO 微调，最后核对 102 维训练接口与 94 维运行时差异及
GDScript/ONNX Runtime 推理成本。**不替换正式游戏 AI、不改默认配置、不重新
导出试玩包**；重型运行走跨窗口重型锁，观测只含合法信息。

## 0. 结论摘要

1. **P0 真实地图环境落地**：新增 `RealMapTrainingEnv`（L4 Gatehouse 多连接
   区域 / L5 经典地图局部多楼层 / L6 动态障碍+共存角色 / L7 完整地图），
   复用真实碰撞缓存/盒体、真实 authored 导航图与 `TacticalActor` 物理；
   无表现层 setup：Mirage 0.42 s/106 MB、Dustline 1.49 s/163 MB、Inferno
   6.51 s/775 MB、Gatehouse 约 2.5 ms 图+盒体。P0 4 环境混合任务实测
   **819.2 步/现实秒**、服务器峰值私有内存 **2.13 GB**（约 532 MB/环境），
   据此定训练预算 4 环境 ×100k 步。**发现并修复既有 TCP 服务器空闲物理
   漂移/少帧缺陷**（idle 0.5 s 漂 7.985 m；服务器 150 步 vs 直接 133 步），
   修复后 idle 无漂移且直接/服务器规则路径步数一致（133/83 步），R62-F
   P1/P2/P3 数据全部用修复版重跑。
2. **P1 零样本混合导航**：纯规则 9 任务×3 seeds **100%** 到达（127 步/
   16.9 s，效率 0.996）；现有 R62-D/E 模型的纯学习型局部移动零样本仅
   **18.5–33.3%**；全局寻路+学习局部+受阻/停滞回退（hybrid）零样本把到达
   率提到 **96.3–100%**，但平均 219–286 步、路径效率 0.74–0.85、12.5–23.8%
   步数依赖回退，明显落后规则——证明全局路径+回退能兜底，但局部策略需
   真实地图训练。
3. **P2 真实地图训练与泛化**：小型 96×96 / 中型 256×256 各 3 seed，真实
   地图 BC warm-start（3000 步）+ PPO 100k 步（训练地图 Gatehouse+Mirage，
   验证区域 Gatehouse L5/L6 留出任务，最终留出地图 Inferno + 额外未见地图
   Dustline）。6 个 run 全部完成（训练 236–265 s、399–424 步/秒、训练
   成功率 95.2–97.2%）。验证集 BC warm-start 与 PPO 后均 **100%** 到达：
   小型步数 104.2→100.4、效率 0.879→0.907；中型步数 96.4→104.2、效率
   0.920→0.898，**PPO 未表现出稳定超越 BC warm-start 的增益**。最终留出
   18 回合/策略：规则 94.4%（1/3 Inferno L6 动态失败）；hybrid 零样本均
   88.9%（293–317 步、效率 0.59–0.66、回退步 32–36%）；真实地图训练后
   小型 hybrid **92.6%**（210.7 步、效率 0.821、回退步 25.5%）、中型
   **94.4%**（225.3 步、效率 0.779、回退步 20.0%）；纯学习型局部移动即使
   训练后仍只有 **25.9–33.3%**。动态 L6/Inferno 是共同难点（规则也 1/3
   超时），本轮**尚未找到神经网络稳定优于规则 AI 的具体场景**；结论是
   继续保留规则全局规划，学习型仅作为局部改进候选，不为用神经网络而用。
4. **P3 部署可行性**：核对 102 维训练特征与 94 维运行时接口差异（运行时
   缺 `obstacle_probes` 生产者且 `LearnedMovePolicy` 拒绝非 94 维）。102 维
   模型实测 GDScript 纯推理 batch1 中位 0.47 ms（小型）/2.28 ms（中型），
   ONNX Runtime CPU 单线程约 0.015–0.018 ms（约 30–130× 快）；端到端
   4 任务真实环境：小型 GDScript 140 步/秒 vs Python+ONNX 163.6 步/秒，
   中型 105 vs 165.4 步/秒（GDScript 每步推理+特征 4.03 ms vs 原生 0.074 ms）；
   环境物理步进约 5.5–6.1 ms/步仍是主瓶颈。原生 ONNX 权重 90–403 KB、
   特征 parity 最大差 0.0、logit 最大差 3e-5–9e-5；**未替换正式 AI/试玩包**，
   仅给出部署差异与实测成本。

## 1. P0：真实地图训练环境 L4–L7

新增 `scripts/training/RealMapTrainingEnv.gd`：复用真实 `TacticalActor` 物理/
共享 `MovementPolicy`、真实地图碰撞（Gatehouse 真实盒体几何；经典地图直接
实例化现有 collision scene 并使用项目 `SourceCollisionCache` 缓存 trimesh
形状，缓存失效时回退 `mesh.create_trimesh_shape()`）和现有 authored 导航：
经典地图读取 `data/levels/match-local/*.json` 的 `navigationGraph`
（Inferno 7,619 点/8,392 边、Mirage 6,082/6,654、Dustline 4,046/7,290），
Gatehouse 使用 `CombatSandbox` 同源 routes 图（39 点/48 边）。跳过 Main/UI/
表现层；地图按需加载并在进程内缓存，非活动地图碰撞层置 0，切换地图不需
重载；快速重置复用 actor、地图与任务缓存。

| 级别 | 内容 | 实现 |
| --- | --- | --- |
| L4 | Gatehouse 多连接区域 | Gatehouse 真实盒体 + routes 图，跨路线任务（路径 12–120 m） |
| L5 | 经典地图局部区域/多楼层/复杂连接 | 经典导航图局部采样：水平 12–40 m、路径 10–75 m，优先选择 y 跨度 ≥1.2 m 的多层路径（如 Mirage seeds 路径 y 跨度 2.4–5.3 m），使用完整真实碰撞 |
| L6 | 动态障碍 + 其他角色共存 | 在 L5 路径中后段加入 2 个周期移动真实尺寸障碍盒（1.6×1.8×1.6 m）与 2 个真实 `TacticalActor` 非战斗共存角色（沿路线往返），全部使用真实物理与碰撞探测 |
| L7 | 完整地图单机器人任务 | 经典地图 `matchSpawns` 出生点→目标点（Mirage 187 m/382 航点、Dustline 135 m/182 步、Inferno 195 m/335 航点）；Gatehouse 进攻出生点→A/B 点（93 m） |

导航与观测：
- 环境在 reset 用真实 `BotNavigationModel.find_path()` 计算全局路径；`nav_mode=hybrid|rule` 时向策略提供当前路径航点目标（`task.objective_target/team_order_target`），
  到达半径 1.0 m 自动推进（最终目标 1.2 m，3D 距离防止不同楼层同 x/z 误判），
  `nav_mode=direct` 直接给最终目标无全局路径；`action=-1` 为规则局部转向
  （真实 `ai_motion_blocked(0.45 m)` 前/左/右探测，16 方向快档）。
- 合法观测与 R62-D 102 维 schema 完全一致：`map_id` 为真实地图 ID（既有
  one-hot 表支持 gatehouse/mirage/inferno/dustline）、自身状态、路径目标、
  8 方向 3 m 障碍探测 `obstacle_probes`、空间摘要；动态障碍/共存角色只通过
  真实碰撞与射线进入合法探测，不注入隐藏信息。步长固定 8 物理帧，动作空间
  33，最大 650 步；奖励 = 目标进度×2 + 航点奖励 5 + 步惩罚/受阻惩罚。
- 契约测试 `tools/authoring/test_real_map_env.gd` / `tools/tests/test_real_map_env.py`
  验证观测白名单、探测范围、同 seed 确定性、L4/L5/L6/L7 规则到达、direct
  模式单目标、fast/reload 物理位置等价。规则基线在 P1 9 个真实地图/级别任务
  ×3 seeds 上 **100% 到达**（平均 127 步/16.9 s 模拟，效率 0.995，受阻 0.38%）。

### 1.1 TCP 服务器固定物理步长修正（重要基础设施缺陷）

真实地图对照时发现并复现了既有 TCP 环境服务器（R62-C/D/E 的
`movement_env_server.gd` 与新增 `real_map_env_server.gd`）的两个时序问题：
1. 服务器等待下一次请求时仍运行 Godot 物理帧，而 `TacticalActor` 末步速度
   未清零，idle 0.5 s 可实测漂移 **7.985 m**（跨回合/跨 PPO 更新就会破坏
   固定步长语义）；2. 仅把 env 置 `PROCESS_MODE_DISABLED` 又会跳过末帧物理
   步，导致服务器每步 7 帧 vs 直接调用 8 帧（规则路径 150 步 vs 133 步）。

修复：两个环境（`RealMapTrainingEnv.gd` 与 `MovementTrainingEnv.gd`）新增
`FrameNotifier`（高 `process_physics_priority`，在物理处理完成后发信号），
`step()` 逐帧等待该信号而非 `physics_frame`，保证每步严格 8 个完整物理帧；
两个服务器在每帧 `process_frame` 顶部把 actor/companions 置
`PROCESS_MODE_DISABLED` 冻结（处理 `reset`/`step` 前恢复 `INHERIT`），
不依赖在物理回调中切换整个 env 的 `process_mode`。回归实测：idle 0.5 s
后 stay 步只出现正常减速位移（无 idle 漂移）；服务器与直接调用规则路径
步数逐项一致（Gatehouse L4 seed 50000 **133 步**、Mirage L5 seed 50000
**83 步**）；4 环境 10k 步并发压力通过；`test_movement_env.gd` 与
`test_real_map_env.gd` 通过。
失败样本保留：首次尝试在物理回调中切换整个 env `process_mode` 导致 4/6
个 100k run 出现 socket 超时/断连（已隔离到
`evidence\r62f\p2_failed_server_toggle\`），随后改为上述冻结 actor 方案
并完成全部 6 个 run；修复前旧服务器 P1/P2/P3 数据保留在
`*_pre_server_fix*`/`p2_pre_server_fix` 仅作失败对照，不用于结论。历史
R62-C/D/E 服务器证据保留但记录同源实现缺陷（见 §6）；R62-F 结论全部
使用修复后服务器重新运行（修复版 `verify_env_parity.py` 在 r62c 上
fast/reload 仍完全一致、max diff 0.0，规则 20 seeds 两模式均 90%——精确
8 帧后 r62c 旧规则局部转向暴露少量受阻种子；旧 R62-D 规则 100% 数据不再
可直接对比）。

### 1.2 地图加载与模拟吞吐（决定训练预算）

`tools/authoring/probe_real_map_setup.gd`（无表现层、真实碰撞/导航，单进程）：

| 地图 | 导航点数/边 | 碰撞 meshes | 首次 setup | 峰值私有内存 |
| --- | ---: | ---: | ---: | ---: |
| Gatehouse（真实盒体+routes） | 39 / 48 | box 盒体 | ~2.5 ms 建图 + 首次盒体构建 | ~147 MB（连同导航） |
| Mirage | 6,082 / 6,654 | 39（缓存 verified） | 418 ms | 106 MB |
| Dustline | 4,046 / 7,290 | 35（缓存回退 trimesh） | 1,486 ms | 163 MB |
| Inferno | 7,619 / 8,392 | 49（缓存 verified） | 6,509 ms | 775 MB |

`tools/ai/benchmark_real_map_env.py`（跨窗口重型锁；Gatehouse+Mirage 训练任务
混合 L4 Gatehouse、L5/L6 Mirage、L7 Gatehouse/Mirage，规则动作+回合重置）：

| 并发环境 | 总步数 | 步/现实秒 | 相对 1 环境 | 每环境 reset 时间占比 | 服务器峰值私有内存合计 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 400 | 213.3 | 1.00× | 18.9% | 531.6 MB |
| 4 | 1600 | 819.2 | 3.84× | 23.7% | 2,126.9 MB |

- 训练预算据此定为 **4 环境、100k 步/模型种子**（小型与中型模型，BC
  warm-start 3000 步 + PPO 100k 步），实测训练吞吐见 §3；未启动完整 Main
  表现层，也未扩大到未实测的环境数。地图只在进程内懒加载缓存；首次 eval
  Inferno 的 5–6 s setup 与 775 MB 只发生在最终留出地图评估进程。
- `RealMapTrainingEnv` 增加按 `map|level|seed` 的任务缓存与有界候选采样
  （每次 reset 最多 16 个候选/路径查询），重置时间从最初 ~40% 降到约
  17–22%/环境；无残留服务器、0 `SCRIPT ERROR`。

## 2. P1：混合导航对照（现有 R62-D/E 模型零样本迁移）

三种方案共用真实地图任务与同一 env/目标：
1. **rule**：全局 authored 路径 + 规则局部转向（`action=-1`）。
2. **learned_local**：`nav_mode=direct`，策略直接朝最终目标输出 33 动作，
   无全局路径、无回退。
3. **hybrid**：`nav_mode=hybrid`，全局规则路径提供局部航点目标，策略输出
   局部动作；受阻/无进展回退：连续 2 步 `blocked` 或 8 步对当前航点距离
   无 ≥0.05 m 改善则用规则转向 6 步（回退步/回合均计数）。

数据集：9 个真实任务（Gatehouse L4/L7、Mirage L5/L6/L7、Dustline L5/L7、
Inferno L5/L7）×3 seeds（50000–50002）= 27 回合/策略；模型为 R62-D 小型
BC 零样本（`r62d/p2/policy_bc_s0.json`）与 R62-E 中型 BC
（`r62e/policy_m_s0_bc.json`），均读取合法 102 维特征（真实 map_id one-hot
与探测距离存在分布偏移，符合真实零样本迁移定义）。证据
`D:\AgentGamePipeline\evidence\r62f\p1_zero_shot.json`：

| 方案/模型 | 到达率 | 平均步数 | 模拟时间 | 路径效率（失败计0） | 受阻步率 | 回退步率/回合率 | Python 推理均值 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| rule | **100%** | 127.0 | 16.9 s | **0.996** | 0.20% | 0/0 | — |
| small 零样本 learned_local | 18.5% | 538.3 | 71.8 s | 0.185 | 85.7% | 0/0 | 0.049 ms |
| medium 零样本 learned_local | 33.3% | 451.4 | 60.2 s | 0.324 | 69.4% | 0/0 | 0.062 ms |
| small 零样本 hybrid | **100%** | 219.0 | 29.2 s | 0.848 | 0.76% | 12.5% / 70.4% | 0.044 ms |
| medium 零样本 hybrid | 96.3% | 286.0 | 38.1 s | 0.740 | 1.70% | 23.8% / 88.9% | 0.067 ms |

- **纯学习型局部移动零样本迁移失败**（18.5–33.3%），大部分回合持续受阻滞留
  （受阻 69–86%），只在简单局部路线偶尔到达；不能把 L0–L3 的高成功率直接
  外推到真实地图。
- **hybrid 零样本明显更稳**（96.3–100% 到达，受延迟停滞回退兜底）但远不如
  规则：平均步数 219–286 vs 127，路径效率 0.74–0.85 vs 0.996，12.5–23.8%
  步数依赖回退且 70–89% 回合触发回退，模拟时间 29–38 s vs 16.9 s。说明
  “全局寻路 + 学习局部 + 回退”能保证到达，但未微调的局部策略质量不足，
  需 P2 训练改善步数/回退/效率。

## 3. P2：真实地图训练与泛化

### 3.1 切分与训练设置

- **严格切分**：训练地图 = Gatehouse + Mirage；训练任务 =
  `L4:gatehouse, L5:mirage, L6:mirage, L7:mirage`（每 run 4 环境均匀轮换）。
  验证区域 = Gatehouse 上未训练的任务类型与留出 seed 区域
  `L5:gatehouse, L6:gatehouse`，固定验证 seeds 50000–50009（2 任务×10 =
  20 回合/评估）。最终留出地图 = **Inferno**（训练/验证从未加载）；额外
  未见地图 = **Dustline**；最终测试任务 = Inferno/Dustline 各 L5/L6/L7，
  固定 seeds 60000–60002（6 任务×3 = 18 回合/策略）。
- **模型**：小型 `96×96`（102 维输入策略 22,401 参数）与中型 `256×256`
  （100,641 参数）；各 3 个独立 seed（`--seed 101/102/103`，
  `--run-index 0/1/2`）。
- **流程**：当前环境独立校准归一化 2400 步 → 3000 步规则演示 BC warm-start
  （20 epochs，跨训练任务循环，实际 27–29 回合）→ PPO 100k 步（实际
  100,352；4 env × rollout 512，epochs 4，minibatch 128，lr 3e-4，gamma
  0.99，GAE λ0.95，clip 0.2，entropy 0.01，**reward-scale 0.01** 防大额
  航点奖励使 value loss 压过策略梯度，value/policy 分开梯度裁剪）；
  checkpoints 10k/50k/100k。所有训练/验证均为 `nav_mode=hybrid`，验证
  评估使用与 P1 相同的受阻/停滞回退。

### 3.2 验证集（Gatehouse L5/L6 留出区域；3 seed 均值，20 回合/seed）

| 策略 | 到达率 | 平均步数 | 路径效率 | 受阻步率 | 回退步率 / 回合率 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 规则导航（同任务） | 100% | 92.25 | 0.945 | 0.22% | 0 / 0 |
| 小型 BC warm-start（PPO 前） | 100% | 104.22 | 0.879 | 1.09% | 7.57% / 50.0% |
| 小型 + PPO 100k | 100% | **100.40** | **0.907** | 0.57% | 4.47% / 41.7% |
| 中型 BC warm-start（PPO 前） | 100% | **96.42** | **0.920** | 0.72% | 4.79% / 40.0% |
| 中型 + PPO 100k | 100% | 104.17 | 0.898 | 0.50% | 6.23% / 40.0% |

checkpoints（3 seed 均值，到达率全部 100%）：

| 模型 | 10k 步数/效率/回退步率 | 50k 步数/效率/回退步率 | 100k 步数/效率/回退步率 |
| --- | --- | --- | --- |
| 小型 | 105.45 / 0.873 / 7.12% | 100.20 / 0.907 / 6.09% | 100.40 / 0.907 / 4.47% |
| 中型 | 99.65 / 0.906 / 5.07% | 101.80 / 0.903 / 5.88% | 104.17 / 0.898 / 6.23% |

- 训练过程：6 个 run 全部 exit=0、0 `SCRIPT ERROR`、无残留服务器；小型
  墙钟均值 252.4 s / **399.0 步/秒** / 训练成功率 95.2%；中型 236.5 s /
  **424.3 步/秒** / 97.2%。分解（小型/中型均值）：环境步进 188.3/177.3 s、
  policy select 16.8/12.4 s、PPO update 6.1/9.7 s、reset 15.8/15.0 s、
  checkpoint eval 22.5/20.7 s。训练末尾策略熵 1.55/1.54；BC 标签
  `label_action_vs_rule_mismatches=0`、`label_stay_count=0`、标签熵
  ~2.65、演示拟合准确率 0.624（小型）/0.744（中型）、CE 1.059/0.777
  （小型拟合较弱但验证仍 100%）。
- **PPO 微调效果有限且不稳定**：小型步数/效率/回退略改善，中型略退化；
  两模型均未超过 BC warm-start 或规则（规则 92.25 步/0.945 仍最好）。
  说明 100k PPO 微调不是自动增益；BC 演示已给主要能力，当前 PPO 设置/
  奖励塑形需继续研究。

### 3.3 最终留出地图测试（Inferno + Dustline 共 18 回合/策略）

| 方案/模型（3 seed 均值） | 到达率 | 平均步数 | 模拟时间 | 路径效率（失败计0） | 受阻步率 | 停留步率 | 回退步率 / 回合率 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 规则（同任务） | **94.4%** | **148.7** | 19.8 s | **0.908** | 21.0% | 20.6% | 0 / 0 |
| 零样本 small learned_local | 16.7% | 561.2 | 74.8 s | 0.139 | 70.7% | 68.3% | 0 / 0 |
| 零样本 medium learned_local | 11.1% | 587.6 | 78.3 s | 0.110 | 75.3% | 73.4% | 0 / 0 |
| 训练 small learned_local | 25.9% | 499.0 | 66.5 s | 0.253 | 86.5% | 84.7% | 0 / 0 |
| 训练 medium learned_local | 33.3% | 452.7 | 60.4 s | 0.330 | 86.2% | 83.1% | 0 / 0 |
| 零样本 small hybrid | 88.9% | 292.8 | 39.0 s | 0.657 | 10.9% | 10.1% | 31.9% / 88.9% |
| 零样本 medium hybrid | 88.9% | 316.9 | 42.3 s | 0.594 | 10.9% | 9.2% | 36.5% / 100% |
| 训练 small hybrid | **92.6%** | 210.7 | 28.1 s | **0.821** | 11.7% | 10.9% | 25.5% / 63.0% |
| 训练 medium hybrid | **94.4%** | 225.3 | 30.0 s | 0.779 | 11.3% | 10.8% | 20.0% / 83.3% |

- 规则唯一失败是 **Inferno L6 动态障碍+共存角色** 1/3 回合超时（受阻
  68.6%，其余任务 100%）；训练后的 hybrid 在该任务上同样为 2/3 成功
  （三种模型皆然），Dustline 全部 L5/L6/L7 及 Inferno L5/L7 训练 hybrid
  基本 100%（小型 Inferno L5 有 1/3 失败）。动态 L6 是规则与学习共同
  难点，需要专门处理动态避让/回退。
- **训练 vs 零样本 hybrid**：最终留出地图到达率小型 88.9→92.6%、中型
  88.9→94.4%；平均步数 293/317→211/225（降约 28–29%）；路径效率
  0.657/0.594→0.821/0.779；回退步率 31.9/36.5%→25.5/20.0%。说明真实
  地图 BC+PPO 微调确实改善了跨地图局部执行与兜底需求，但仍落后规则：
  步数多 42–52%，效率低 0.09–0.13，仍需 20–26% 回退步。纯学习型局部移动
  即使经过训练也仅 26–33% 到达，**不能替代全局规则寻路**。
- **神经网络的独特优势场景**：本轮没有发现神经网络稳定优于规则 AI 的
  场景；hybrid 的主要价值是把纯学习局部从 11–33% 拉到 93–94% 并减少
  零样本回退 32–36%→20–26%，但到达时间/效率仍不如规则。按你的原则，
  目前不应为用神经网络而替换规则；后续若继续，应聚焦规则本身失败或
  代价高的具体场景（如动态角色 L6 的避让与恢复、局部受阻脱困），并用
  对照证明增益。

## 4. P3：部署可行性（102 vs 94 接口与 ONNX/GDScript 成本）

### 4.1 102 维训练接口与现有 94 维运行时差异

核对代码（未修改正式运行时/默认 AI）：
- 训练/实验入口 `tools/ai/move_schema.py`：`FEATURE_DIM=94` 保持不变；
  `TRAINING_FEATURE_DIM=102` 由 `extract_training_features()` 在原 94 维后追加
  8 个 `clamp(obstacle_probes[i]/3.0, 0, 1)` 探测特征。`Extract_training_features`
  消费的 `obstacle_probes` 由训练环境合法观测直接给出（8 个 3 m 射线距离）。
- 正式运行时 `scripts/ai/LearnedMovePolicy.gd`：
  - `FEATURE_DIM := 94`（第 11 行），`configure_from_dict()` 第 97 行严格拒绝
    `input_dim != 94`，当前不能加载 102 维权重；
  - `extract_features(legal)`（第 224 行起）只读 94 维字段，不读取
    `obstacle_probes`；
  - `scripts/ai/BotMoveObservation.gd` 构造的合法 `legal` 字典（第 186–193 行）
    仅含 `map_id/self/teammates/perception/map_semantics/task`，**没有**
    `obstacle_probes` 顶层字段；`scripts/ai/BotMapSemantics.gd` 第 87–103 行
    计算 8 条射线距离，但只保留 `openness/width/look_yaw/space_class` 摘要，
    逐方向距离未对外暴露；
  - 两边 `MAP_IDS` 已一致支持 `gatehouse/inferno-classic-local/mirage-classic-local/dustline-depths`；
    R62-D/E 零样本模型在 L0–L3 训练时 `map_id="movement-arena"`（one-hot 全 0），
    真实地图观测为真实 map_id one-hot，这也是 §2 零样本分布偏移的一部分。
- 若未来以实验开关接入 102 维模型，最小改动面是：① `BotMapSemantics.sample()`
  保留并返回 8 个探测距离（或提供只读访问器）；② `BotMoveObservation` 合法
  输出补充 `obstacle_probes` 并更新白名单；③ `LearnedMovePolicy` 支持
  `FEATURE_DIM=102`（或在 `scripts/ai/` 增加实验专用类，不替换现有 94 维类）；
  ④ 更新 Python/GDScript 特征 parity fixture 与测试。默认 AI 开关与正式试玩包
  保持不变。

### 4.2 GDScript 与原生 ONNX Runtime 端到端成本

用 R62-F 训练好的 small_s0 / medium_s0 102 维策略权重，同一组 4 个真实任务
（Gatehouse L4、Mirage L5/L6/L7 seed 50000）与同一环境代码，对比：
- GDScript 实验脚本 `tools/authoring/benchmark_gs_policy_102.gd`：直接调用
  `RealMapTrainingEnv`，在引擎内完成合法特征提取（复用已验证 94 维
  `LearnedMovePolicy.extract_features` + 8 探测）与 GDScript MLP 前向；
- Python `tools/ai/benchmark_native_inference.py`：把同权重 JSON 折叠归一化
  导出为 ONNX，使用 `onnxruntime 1.31.1` CPU 单线程推理，经 TCP
  `real_map_env_server` 驱动同任务（`--gs-report` 校验特征 parity）。

特征/权重 parity：Python vs GDScript 102 维特征 **max_abs_diff 0.0**；ONNX
vs NumPy logits 最大差 small **3.05e-5**、medium **9.16e-5**，argmax 5/5
一致；ONNX 文件 90,084 B（small）/403,052 B（medium），session 创建
46.6 / 13.2 ms。

| 模型 | 推理（batch1 中位）GDScript / ONNX | batch10 中位 GDScript / ONNX | 引擎内推理+特征均摊（GDScript） | ONNX 均摊（Python 调用） | 端到端 4 任务吞吐 GDScript / Python+ONNX | 端到端步/秒 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 小型 96×96 | 0.472 ms / 0.018 ms | 5.772 ms / 0.015 ms | 1.052 ms/步 | 0.070 ms/步 | 140.0 / **163.6 步/秒** | 环境物理步进 6.07 / 6.04 ms/步 |
| 中型 256×256 | 2.276 ms / 0.015 ms | 23.224 ms / 0.033 ms | 4.028 ms/步 | 0.074 ms/步 | 105.0 / **165.4 步/秒** | 环境物理步进 5.48 / 5.97 ms/步 |

- 原生 ONNX Runtime 推理纯调用比 GDScript 快约 30–130×（batch1）/数百倍
  （batch10），使每步策略成本降到 0.07 ms 量级；GDScript 中型模型每步
  4.03 ms 已接近环境物理步进（约 5.5–6.0 ms）的 74%，端到端吞吐降约
  36%（165→105 步/秒）；小型模型端到端 +17%（164 vs 140 步/秒）。
- 端到端成本主项仍是模拟物理帧（8 帧 await + 真实碰撞/角色），不是网络
  前向；4 任务轨迹在 medium 上 GDScript/ONNX 结果完全一致，small 的
  L7 因 1e-5 级 logit 数值差在长轨迹上出现一次分支分叉（224 vs 233 步，
  均到达）——部署时需注意长时闭环对数值/动作边界的敏感性。
- 部署结论：102 维模型原生 ONNX 推理在 CPU 上成本很低，但需要解决
  §4.1 的运行时合法观测生产（8 方向探测）与原生运行时依赖/打包路径；
  本批没有替换正式 AI 或试玩包，也未实现 Windows 游戏内嵌 ONNX Runtime。

## 5. 测试与证据

- Godot 环境契约：`tools/authoring/test_movement_env.gd` 39 checks、0 失败；
  `tools/authoring/test_real_map_env.gd` 17 checks、0 失败（真实地图观测
  白名单/探测范围、同 seed 确定性、L4/L5/L6/L7 规则到达、direct 模式、
  fast/reload 位置等价 <0.1 m）。
- Python：`pytest tools/tests/test_rl_quality.py tools/tests/test_move_schema.py
  tools/tests/test_movement_env.py tools/tests/test_real_map_env.py -q` →
  **16 passed**；`ruff check` 通过。
- 服务器精确步长回归：idle 0.5 s 无漂移（修复前 7.985 m）；直接调用与
  服务器规则步数一致（L4 seed50000 133 步、L5 seed50000 83 步）；4 环境
  10k 步并发压力无错误；`verify_env_parity.py` r62c fast/reload max diff 0.0
  （规则 20 seeds 两模式均 90%，精确 8 帧后旧规则局部转向暴露少量受阻）。
- 重型运行全部经跨窗口锁，P2 6 个 run 全部 exit=0、0 `SCRIPT ERROR`、无
  残留；P3 GDScript/ONNX 基准与留出地图评估均在此后串行运行。

### 证据目录

- `D:\AgentGamePipeline\evidence\r62f\setup_*.json`、`setup_*_run.json`：
  真实地图碰撞/导航加载与内存探测。
- `env-throughput.json`：P0 1/4 环境吞吐与内存（修复版）。
- `p1_zero_shot.json`：P1 9 任务×3 seeds 零样本规则/learned_local/hybrid
  完整逐级结果；`p1_zero_holdout.json`：零样本在最终留出任务上的对照。
- `p2\summary_{small,medium}_s{0,1,2}.json`、`policy_*.json`、`run_*.log`、
  `server_*_e*.log`：P2 6 个真实地图 100k 步 run（修复版）。
- `p2_holdout.json`：3 个训练 seed × 小型/中型最终留出地图评估逐策略结果。
- `p3\gs_{small,medium}_s0.json`、`native_{small,medium}_s0.json`、
  `policy_*.onnx`、`*_run.json`：P3 GDScript/ONNX 推理与端到端成本。
- 失败/缺陷对照：`p2_failed_server_toggle\`（物理回调切换 env process_mode
  导致的超时/断连 4 run）、`p2_pre_server_fix\` / `*_pre_server_fix*`
  （修复前数据，仅保留不用于结论）。旧 R62-C/D/E 证据保留在
  `evidence\r62c\`、`evidence\r62d\`、`evidence\r62e\`。

## 6. 限制与下一步

- 真实地图任务仍是单机器人移动导航，不含敌人、射击、C4/团队战术；L6 的动态
  障碍/共存角色是非战斗移动体，不等同完整对局 AI；未开展完整对局自博弈。
- 训练地图 Gatehouse+Mirage、验证区域 Gatehouse L5/L6（未训练的任务与 seed
  区域）、最终留出地图 Inferno 严格分离；Dustline 作为额外未见地图报告。
- **历史服务器缺陷（R62-C/D/E）**：本轮发现并修复的 TCP 服务器空闲物理
  漂移/少帧问题同样存在于此前 R62-C/D/E 使用的 `movement_env_server.gd`
  实现；旧证据按原样保留、不重写，但其服务器训练/评估数值可能受 idle
  帧漂移与每步少帧影响。修复后 `verify_env_parity.py` 仍通过但 r62c 规则
  基线由 100% 变为 90%（20 seeds，精确 8 帧暴露旧规则局部转向受阻种子）；
  R62-D/E 的模型规模/课程方向性结论未在本批重跑验证，作为已知历史局限。
- 102 维训练特征与现有 94 维产品运行时不同；本批未替换产品 AI 默认配置或
  试玩包，仅提供实验环境/脚本/证据与部署成本研究。
- 本轮没有找到神经网络稳定优于规则 AI 的具体场景；PPO 100k 微调相对 BC
  warm-start 增益不稳定，动态 L6 是共同短板。后续优先：① 专门研究动态角色
  L6 的避让/恢复（规则也 1/3 失败）并用严格对照证明增益；② 若要上产品，
  先决定是否扩展运行时合法观测（补 8 方向探测）与原生 ONNX Runtime 接入
  路径；③ 重跑受历史服务器缺陷影响的 R62-D/E 关键对照（单独切片）。
