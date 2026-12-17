# R62-C：强化学习快速模拟基础设施（2026-12-16）

> **历史证据可信度标注（R62-G，2026-12-17，证据原文未改写）**：R62-F 在真实地图
> 对照中发现并修复了 `movement_env_server.gd` 的空闲物理漂移与每步少一帧缺陷
> （修复前 idle 0.5 s 角色漂移 7.985 m，服务器每步 8 帧实际少 1 帧）。本文件
> 记录的所有 TCP 服务器实验（R62-C 的 P1/P2 服务模式、R62-D/E 后续服务器训练
> 与评估）都早于该修复，可能受状态转移时序偏差影响；原始证据保留在
> `evidence\r62c\` 不覆盖。R62-F 已用修复版重跑其自身 P1/P2/P3；R62-G P0 重新
> 验证固定物理帧/空闲冻结/请求间隔/PPO 暂停/多环境调度一致性，并重跑 R62-D
> 小模型从零 vs BC warm-start 关键对照，结论见
> `R62G_CREDIBILITY_BEHAVIOR_2026-12-17.md`。

基线：main `9f69437`（R61-D / R62-B 已合入；20261216 试玩包发布独立在
`release/20261216-playtest`）。本批只做模拟测量、训练环境接口、快速重置与
首次小规模 RL 可行性实验：**不改产品默认 AI、不改现有战斗/移动规则、不扩大
网络、不下载外部数据集/模型、不引入大型依赖**；实验服务器与训练脚本均通过
跨窗口重型锁运行。

## 0. 结论摘要

1. **现有模拟吞吐差异极大**：小型受控移动环境（复用真实 TacticalActor 物理
   与共享 MovementPolicy，跳过 Main 菜单/渲染/表现层）实测 **3510.9 物理帧/现实秒、
   58.5× 模拟速度、438.9 个 8 Hz 训练步/现实秒**，私有内存峰值 431 MB；Gatehouse
   真实 Main 场景 **382.1 帧/秒 / 6.4× / 50.9 步每秒**（1.30 GB）；Inferno 完整
   经典 5v5 场景 **160.2 帧/秒 / 2.67× / 21.4 步每秒**（3.38 GB，加载 14.0 s、
   回合重开 11.2 s）。当前最优路径不是提高 `time_scale`，而是使用轻量训练场景
   + 复用已加载场景 + 快速状态重置。
2. **训练环境接口落地**：新增 `MovementTrainingEnv`（真实角色物理/碰撞、
   合法静态观测、33 动作空间、8 物理帧/步、任务奖励、reset fast/reload）与
   持久 TCP 服务 + Gymnasium 风格 Python 客户端（`reset(seed, mode)` 返回
   `(obs, info)`；`step(action)` 返回 `(obs, reward, terminated, truncated, info)`）。
   不依赖未安装的 gymnasium/stable-baselines3，无新增大依赖。
3. **快速重置已验证等价**：复用场景/角色 fast reset **0.73 ms** vs 重建角色
   reload **129.13 ms**（约 177× 快），相同 seed + 动作序列下 5 组用例
   观测/奖励/位置最大差均 **0.0**，规则策略 20 held-out seeds 两模式均
   **100%** 到达；重置耗时占 8000 步 PPO 训练墙钟仅 **0.34%**。
4. **首次 PPO 实验跑通且能看到学习效果，但远未达到规则 AI**：
   - 小型移动任务 holdout 40 seeds：随机 0%，规则 AI 97.5%，R62-B 已有模仿
     MLP **0%（零样本域偏移，卡在 stay）**；在本环境用 3000 步规则演示做
     行为克隆 warm-start 12.5%，再经 **8000 步 PPO 提升到 35%** 成功率
     （训练种子 63%，平均回报 7.63，路径效率 0.59，仍有大量受阻步）；
     从零 PPO 8000 步 12.5%、直接用 R62-B 权重初始化 PPO 0%（logits 饱和/
     熵塌缩）。训练吞吐约 **290–330 env steps/现实秒**。
   - 结论：基础设施已具备继续做受控 RL 研究的条件；当前奖励/动作空间/
     有限步数下 PPO 尚未学到接近规则 AI 的通用导航策略，不能据此宣称
     超越规则 AI 或泛化成功。
5. **P2 并行判断**：轻量环境单进程约 431 MB、约 439 步/s，已满足本轮有限
   实验；完整地图单进程峰值 3.38 GB 且 commit headroom 受限，本轮**未盲目
   启动多进程并行**。若后续需要更大 PPO 预算，优先在轻量环境做受控多环境
   （按实测内存/锁余量再决定），不先做轻量模拟器替代品（当前真实引擎轻量
   场景吞吐已足够）。

## 1. P0：现有模拟能力实测（headless + `--fixed-fps 60`）

工具：`tools/authoring/probe_sim_throughput.gd`（均通过 `run_probe.py` 重型锁）。
证据：`D:\AgentGamePipeline\evidence\r62c\throughput-{env,gatehouse,inferno}.json`
与 `*-run.json`/日志（run_probe 采样峰值内存）。CPU：Intel Core Ultra 7 255HX；
系统 commit headroom 运行前约 9–10 GB。

| 场景 | 加载/建立 | 快速重置 | 普通重置 | 物理帧/现实秒 | 模拟倍率 | 8 Hz 步/现实秒 | 帧 mean/P95 ms | 进程峰值内存 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 受控小场景 (`env`) | 1044.7 ms（含场景/角色建立） | **0.73 ms** | 129.13 ms | **3510.9** | **58.5×** | **438.9** | 步均 0.284 / P95 0.344（每 8 帧步） | 431 MB |
| Gatehouse 3v3（真实 Main） | 2296.9 ms | — | 回合重开 571.6 ms | 382.1 | 6.37× | 50.9 | 2.616 / 5.000 | 1299 MB |
| Inferno 5v5 经典图（真实 Main） | 14010.7 ms | — | 回合重开 11215.9 ms | 160.2 | 2.67× | 21.4 | 6.244 / 10.412 | 3383 MB |

主要瓶颈（真实 Main 场景细分计时）：

- Gatehouse 600 帧内 `brain.tick_usec` 369.2 ms（约 0.62 ms/帧）、
  `movement.move_usec` 182.5 ms（0.30 ms/帧）、`navigation.resolve_usec` 35.3 ms、
  路径查询仅 45 次；其余是 Main 场景/菜单/HUD/表现层与 Godot 进程循环开销。
- Inferno 300 帧内 `brain.tick_usec` 660.6 ms、`movement.move_usec` 499.7 ms、
  链接查询 2711 次；加载/重开（14.0 s / 11.2 s）与真实资产/表现层是主要成本。
- 受控小场景跳过 Main 菜单/HUD/表现层，仅保留真实 TacticalActor 物理与共享
  `MovementPolicy`/`ActorMovementPolicy`；每 8 帧决策步耗时 0.28 ms 左右，达到
  约 59× 模拟速度；这是本轮 RL 实验使用它的原因。

限制：`--fixed-fps 60` 保持物理步长 1/60，不提高 `Engine.time_scale`；结果依赖
本机当前 CPU/内存/负载；不同硬件倍率需重测。`probe_sim_throughput` 的
`training_steps_8hz` 按 7.5 帧/步折算，实际训练环境每步固定推进 8 个物理帧
（约 7.5 步/模拟秒）。

## 2. P1：训练环境接口（真实 Godot 核心，跳过表现层）

新增：

- `scripts/training/MovementTrainingEnv.gd`：
  - 复用真实 `TacticalActor.tscn` 物理/碰撞/`apply_ai_navigation` 与共享
    `MovementPolicy`（Current 移动规则），静态 24×24 场地 + 4 个障碍物 + 边界墙；
    重置只变换/重置角色状态，不重载场景资产。
  - `reset(seed, mode="fast"|"reload")`：确定性选择起点/目标；fast 复用已加载
    场景/角色，reload 销毁重建角色作普通模式对照；两者使用 `reset_actor()`
    重置角色内部状态后进入同一初始状态。
  - `step(action=-1|0..32, frames=8)`：动作空间与 R62-B 一致（0=stay，
    16 方向 × slow/fast = 32，共 33；-1 为规则基线 steering，使用真实
    `ai_motion_blocked` 绕障），每步固定推进 8 个物理帧（60 Hz 固定步长，
    不改变物理/时间语义）；返回 observation / reward / terminated / truncated /
    info。
  - 合法观测：本机位置/速度/朝向、静态目标与进度、静态地图语义（8 向真实
    射线探针的 openness/width/space_class/look_yaw 等）；无隐藏敌人/全知字段；
    观测可直接用 `tools/ai/move_schema.py` 提取为 R62-B 同一 94 维特征向量。
  - 奖励：进度 `Δdistance × 2.0`，到达（≤0.9 m）+5.0，每步 -0.01，受阻/碰撞
    额外 -0.05；max episode 120 步后 truncated（与 terminated 分离）。
- `tools/authoring/movement_env_server.gd`：headless `--fixed-fps 60` 持久
  localhost TCP 服务；一行 JSON 请求/响应；`reset`/`step`/`ping`/`close`；
  连接保持、不重复启动 Godot；单连接单环境。
- `tools/ai/movement_env_client.py`：Gymnasium 风格 `MovementEnvClient`
  （`reset(seed, mode)` → `(obs, info)`；`step(action)` →
  `(obs, reward, terminated, truncated, info)`；obs 为 94 维 float32），
  无 gymnasium 依赖（本机未安装 gymnasium/stable_baselines3；接口约定对齐，
  不假装是 gymnasium 子类）。
- 契约测试：`tools/authoring/test_movement_env.gd`（19 checks）与
  `tools/tests/test_movement_env.py`（Godot 自动发现或跳过）覆盖确定性重置、
  legal 白名单、stay、规则到达、truncated 与 terminated 区分、fast/reload 等价。
- 首次运行 smoke（`evidence/r62c/smoke-env.log`）：400 步连续 reset/step 无
  `SCRIPT ERROR`；规则 10/10 成功，随机 0/10；单环境 350+ 步/秒。

## 3. P2：快速重置、批量通信与并行评估

- 复用已加载场景的 fast reset：**0.73 ms/次**（100 次平均）vs reload
  **129.13 ms/次**（5 次平均）；差异主因 reload 实例化/配置 TacticalActor 与
  视觉资源。8000 步 PPO 训练中全部 episode reset 累计 0.09 s，仅占训练墙钟
  **0.34%**。
- 等价性验证（`tools/ai/verify_env_parity.py` +
  `evidence/r62c/env-parity.json`）：5 个 seed × 15 随机动作，fast 与 reload
  观测/奖励/位置最大差均为 **0.0**；同 20 held-out seeds 规则策略两模式均
  **100%** 到达，平均回报 28.7772 vs 28.8164（规则 steering 少量碰撞阈值差异）；
  终结/截断和任务结果一致。
- 批量通信/推理：TCP 持久连接每次请求一行 JSON；单环境实测端到端 290–330
  env steps/现实秒（含 Python 策略前向与 PPO 缓冲区开销），纯环境 438.9 步/s；
  没有每步重启进程或重复加载。
- 多环境并行评估：轻量环境单进程约 431 MB、约 0.73 ms 重置，理论上可并行
  数个，但本轮有限实验单环境足够；完整 Main 场景单进程 1.3–3.4 GB、经典图
  单次重开 11.2 s，在 9–10 GB commit headroom 下不盲目启动多进程。本轮保持
  单环境串行，重型锁覆盖服务进程；后续如需更大预算再做受控多环境 + 资源
  配额验证。当前不需要轻量模拟器替代品（真实核心轻量场景已达约 59×）。

## 4. P3：首次强化学习实验（小型移动控制，PPO）

工具：`tools/ai/train_rl_movement.py`（CPU torch，现有 torch 2.12.1+cpu；无
新依赖、无网络扩大：policy/value 均为 [94→96→96→33/1]，policy 21,633 参数；
PPO rollout 512、4 epochs、minibatch 128、gamma 0.99、GAE λ0.95、clip 0.2、
lr 2e-4、grad clip 0.5；总 8000 env steps、held-out 评估 seed 50000–50039，
训练 seed 从 1000 起，互不重叠）。每次运行独立启动一次 Godot 服务并持锁；
`--bc-model` 为 R62-B 既有模仿模型 `evidence/r62b/models/model_small_mlp.json`
（作为零样本对照与输入归一化统计来源，不训练/不修改该模型文件）。

| 策略 | held-out 成功率 | 平均回报 | 平均步数 | 路径效率 | 最终进度 | 受阻步数 | 备注 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 随机策略 | 0.0% | -0.44 | 120.0 | 0.31 | 0.07 | 161 | 无目标引导 |
| 规则 AI（`action=-1`） | **97.5%** | 26.29 | 24.8 | 0.86 | 0.94 | 25 | 真实 `ai_motion_blocked` steering 基线 |
| R62-B 模仿 MLP 零样本 | 0.0% | -2.45 | 120.0 | 1.00 | 0.005 | 922 | 域偏移：几乎全输出 stay |
| 规则演示行为克隆 warm-start（3000 步/110 回合，20 epochs，8.2 s） | 12.5% | 3.14 | 109.1 | 0.52 | 0.29 | 2235 | 监督拟合规则动作但泛化弱 |
| PPO 从零（8000 步，~26 s） | 12.5% | -7.30 | 108.9 | 0.58 | 0.24 | 1059 | 有方向行为但仍大量受阻 |
| PPO 用 R62-B 权重直接初始化（8000 步） | 0.0% | -2.44 | 120.0 | 1.00 | 0.005 | 692 | 饱和 logits/熵塌缩，仍卡 stay/前进 |
| **BC warm-start + PPO（8000 步，~27 s）** | **35.0%** | **7.63** | **92.1** | **0.59** | **0.53** | 2138 | 训练 seed 成功率 63%，平均回报 19.24（100 回合） |

- 训练吞吐：BC warm-start + PPO 8000 步墙钟 **27.25 s**、
  **293.6 步/秒**；15 次 PPO 更新；重置仅 0.093 s（0.34%）。训练曲线：
  训练成功率在 0.4–0.8 间波动（最后 20 回合 0.60），平均回报从 ~22 波动到 ~17，
  尚未稳定收敛；证据 `evidence\r62c\rl\summary_env_bc_ppo.json`（含
  `training.curve`），其他两组 `summary_bc_init.json`、`summary_scratch.json`
  与 `run-*.log`。
- 泛化与行为：held-out 40 seeds 与训练 seed 不重合；BC warm-start 后 PPO
  把 held-out 成功率从 12.5% 提升到 35%，但规则 AI 为 97.5%；仍有大量受阻步
  （平均每回合 53 步受阻，动作分布分散），路径效率 0.59 远低于规则 0.86。
  说明策略确实学到部分任务导向行为（不是单纯复现一个固定方向），但远未
  达到规则 AI 的可靠导航/绕障水平；有限步数/奖励/动作空间仍需改进。
- 本轮未做完整对局自博弈、未扩大网络、未修改正式游戏默认 AI 或发布包；
  所有 RL 证据来自新训练环境与脚本。

## 5. 测试与验证

- `tools/authoring/test_movement_env.gd`：MOVEMENT_ENV_TEST_OK checks=19 failures=0。
- `tools/tests/test_movement_env.py`：1 passed（Godot 可用时执行）。
- `py -3.12 tools/ai/move_schema.py` 原有自检通过；R62-B 既有
  `TacticalBotTests` / `test_move_schema.py` 不受本批新增脚本影响（本批未改
  产品 runtime AI/战斗/移动/导出代码）。
- 探针/训练日志均无 `SCRIPT ERROR`；所有重型运行通过 `run_probe.py` 或
  `HeavyRunLock` 跨窗口锁，进程退出后无残留。

## 6. 证据与复现

证据目录：`D:\AgentGamePipeline\evidence\r62c\`
- `throughput-{env,gatehouse,inferno}.json`、`*-run.json`、`*.log`（P0）。
- `env-parity.json`（P2 等价性）。
- `rl/summary_{bc_init,scratch,env_bc_ppo}.json`、`rl/policy_*.json`、
  `rl/run-*.log`、`rl/server_*.log`（P3）。
- `smoke-env.log`（服务协议 smoke）。

复现命令（仓库根目录）：
- P0：`py tools/authoring/run_probe.py --godot <godot> --project <repo>
  --script tools/authoring/probe_sim_throughput.gd --log ... --json ... --
  <out.json> env|gatehouse|inferno 1 600`
- 环境契约：`godot --headless --fixed-fps 60 --path <repo> --script
  tools/authoring/test_movement_env.gd`
- 等价性：`py tools/ai/verify_env_parity.py <evidence>/env-parity.json`
- PPO：`py tools/ai/train_rl_movement.py --bc-model
  <evidence>/r62b/models/model_small_mlp.json --init-mode scratch
  --warmstart-steps 3000 --warmstart-epochs 20 --steps 8000 --eval-episodes 40
  --tag env_bc_ppo --out-dir <evidence>/r62c/rl`

## 7. 限制与下一步

- P0 数字是本机当前条件下单次测量；未做多机/不同 CPU 对照；真实 Main 场景
  的加载/回合重开与表现层仍是大头，本轮不修改 Main 性能架构（避免扩张基础
  设施）。
- 训练环境是小场地移动控制任务，不是完整 CS AI；奖励为进度/到达/受阻的
  手工塑形；PPO 有限 8000 步、单环境、未调参；规则 AI 基线远高于当前 PPO，
  不能宣称超越规则 AI。
- 下一步（若继续 RL）：先固定一个奖励与评估 seed 集做更长的受控 PPO/多 seed
  对照；基于实测内存再做 1→N 轻量环境并行（不改物理步长、不提高 time_scale）；
  研究更稳健的规则/课程奖励、障碍物随机化与动作空间；保持正式游戏默认 AI、
  发布包和合法信息边界不变。
