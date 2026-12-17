# R62-D：强化学习质量与规模实验（2026-12-16）

> **历史证据可信度标注（R62-G，2026-12-17，证据原文未改写）**：R62-F 发现并
> 修复了 TCP 服务器空闲物理漂移与每步少一帧缺陷（修复前 idle 0.5 s 角色漂移
> 7.985 m，服务器每步 8 帧实际少 1 帧）。本文件的 P2 课程规模实验、验证/测试
> 数据与 R62-E 复用的小型数据均来自修复前的 `movement_env_server.gd`/环境实现，
> 可能受影响；原始证据保留在 `evidence\r62d\` 不覆盖。R62-G P0 已在修复版上
> 重新验证固定物理帧契约并重跑小型模型从零 vs BC warm-start 关键对照（100k
> 步，3 seeds），结果与当前结论是否一致见
> `R62G_CREDIBILITY_BEHAVIOR_2026-12-17.md`。

基线：main `4615b10`（R62-C 已合入；20261216 试玩包保持不变）。本批只做
RL 训练基础修正、课程环境、规模对照与并行吞吐实验：**不扩大网络、不做完整
对局自博弈、不修改正式 AI 默认配置、不重新导出试玩包**；所有重型运行通过
跨窗口重型锁，沿用真实角色物理与固定物理步长（1/60），观测只含合法静态信息。

## 0. 结论摘要

1. **P0 修正训练基础**：修正 PPO 的 terminated/truncated 价值 bootstrap（超时
   截断用截断状态价值 bootstrap 但不跨回合传播 GAE）；观测归一化改为在当前
   训练环境独立拟合（2400 步校准，不再沿用 R62-B 的旧归一化）；合法观测新增
   8 方向障碍探测距离 `obstacle_probes`，训练特征从 94 维扩为 **102 维**（原
   R62-B 94 维接口与对应 fixture 保持不变）；修正路径效率指标（成功率、移动
   进度、成功到达效率、失败计 0 效率、原地停留率分开）；核查并记录 BC 标签、
   策略熵及训练/评估动作选择差异。旧 R62-C 证据保留在 `evidence\r62c\`。
2. **P1 课程环境落地**：新增 `L0`（无障碍）、`L1`（单障碍）、`L2`（随机障碍）、
   `L3`（真实 Gatehouse 局部裁剪）四级，复用真实 `TacticalActor` 物理/碰撞与
   共享 `MovementPolicy`；默认 `r62c` 保持旧布局作为对照。四级规则基线验证
   20 seeds 全部 100% 到达，随机策略 0–10%；每级先做 BC warm-start + 10k PPO
   可学习性探针，再进入 P2 规模实验。
3. **P2 规模实验（300k 步 ×3 独立种子 ×从零/BC warm-start）**：
   两套初始化在 100k 步都已接近规则 AI 上限（验证集 97.5–100%），300k 步
   最终验证 98.75–100%、独立测试集贪心 98.12–100%（规则测试基线 100%）。
   BC warm-start 提前到 3000 步规则演示就达到验证 93.75–97.5%，10k 步时
   验证均值 92.1% vs 从零 12.5%（学习效率优势明显）；但 100k 步后从零
   PPO 追平（验证 97.5–100%），100k→300k 基本平台/噪声级，因此**不扩到
   100 万步**。规则 AI 仍保持 100% 到达与更高路径效率/0 受阻，不能宣称
   全面超越规则 AI。
4. **P3 并行吞吐**：最终空闲退避修正后，1/2/4 个轻量环境并发步进实测
   **约 326 / 864 / 1770 步/现实秒**（1k 步/环境；相对 1 个约 2.65× / 5.43×），
   4 环境服务器峰值私有内存合计 **约 1.73 GB**（约 432 MB/环境），Python
   进程约 631 MB，远低于完整地图单进程 1.3–3.4 GB。另发现并修复
   headless fixed-fps 服务器空闲忙等导致 PPO 更新阶段被抢 CPU（单个小批量
   反向 51 ms→约 1.6–1.8 ms，10k 步训练 update 时间约 8.6 s→约 0.7 s），
   随后固定使用 **4 环境** 跑 P2，不启动完整地图多进程、不扩大并行到无依据
   的数量。
5. 训练结果仍是以规则演示/规则基线为参照的小型移动控制实验；继续以接近
   规则 AI 的移动可靠性为目标，不宣称超越规则 AI 或类人行为。下一项
   模型规模对照实验（96×96 / 256×256 / 512×512）在独立切片中按相同环境、
   步数、奖励与测试种子追加，不阻塞本批结论。

## 1. P0：训练基础修正

### 1.1 PPO terminated/truncated 与价值 bootstrap

旧 R62-C 脚本把 `terminated or truncated` 合并为 `done`，GAE 用
`nonterminal = 1 - done`，导致 120 步超时截断既不 bootstrap 截断状态价值，
又与真正到达终点不可区分。R62-D 在 `tools/ai/rl_metrics.py`
（`compute_gae`）中分开处理：

- `terminated`（到达目标）：下一价值为 0，GAE 链在此停止；
- `truncated`（时间上限）：在 reset 之前用当前价值网络计算截断状态
  `V(next_obs)` 作为 bootstrap，但 GAE 链仍在此停止（下一观测属于新回合，
  不能把新回合的 advantage 连进来）；
- rollout 内非终止步：继续使用下一存储价值，rollout 最后一步使用当前观测
  `V(obs)`（除非该步已 done）。

`tools/tests/test_rl_quality.py` 覆盖了 terminated、truncated、截断打断
GAE 链与非终止连续链四种情形。

### 1.2 训练环境独立观测归一化

`calibrate_normalization()` 在每个训练运行开始时只在**当前训练环境**收集
2400 步（默认 `--norm-steps 2400`）观测：一半回合用规则策略走路径、一半混合
随机动作覆盖偏离路径状态；按特征维计算 mean/std，近零方差维度 std 设为 1.0。
归一化参数随策略权重一起保存，并在每个 summary 中记录
`normalization.source = "training_env_calibration"`、校准步数/回合/seed/levels。
新 PPO 策略不再使用 R62-B 数据集的归一化参数；`--bc-model` 仅保留为可选旧
94 维模仿模型零样本对照，且使用其自身归一化。

### 1.3 保留各方向障碍探测距离

`MovementTrainingEnv.observe()` 在合法观测中新增顶层字段
`obstacle_probes`：从角色位置上方 0.5 m 向 8 个水平方向（角度 `0..2π`，
`x=cos, z=sin`）各发一条 3 m 射线（`collide_with_areas=false`，排除角色自身），
保留每条射线的实际距离（`[0, 3]`，0.001 精度）。`map_semantics` 原有空间摘要
保持不变以兼容现有特征与运行时。

`tools/ai/move_schema.py`：
- `LEGAL_KEYS` 增加可选 `obstacle_probes` 并校验长度 8、数值类型；
- 原 `extract_features()` 与 `FEATURE_DIM=94` 保持逐字节不变（R62-B fixture
  与 `LearnedMovePolicy.gd` 不受影响）；
- 新增 `extract_training_features()`：附加 8 个 `clamp(distance/3.0, 0, 1)`
  探测特征，`TRAINING_FEATURE_DIM=102`；`MovementEnvClient` 返回 102 维。
- `tools/tests/test_move_schema.py` 与 `tools/tests/test_rl_quality.py` 验证
  维度、归一化、白名单拒绝非法 probes。

### 1.4 路径效率/进度/原地停留指标

旧指标 `min(1, initial_distance / path_length)` 对原地不动（path_length≈0）
会给出 100%，且不区分失败。R62-D 的 `episode_metrics()` /
`summarize_episodes()` 分别报告：

- `success_rate`（到达成功）与 `timeout_rate`；
- `mean_progress = mean((initial_distance - final_distance) / initial_distance)`
  （可负，反映实际靠近/远离）；
- `mean_path_efficiency_success`：仅对到达回合计算
  `min(1, initial_distance / path_length)`；
- `mean_path_efficiency_failed_zero`：失败回合计 0 的保守全回合均值；
- `stay_action_rate`（动作 0 比例）与 `stationary_step_rate`
  （单步水平位移 < 0.02 m 比例）；
- `blocked_step_rate` / `blocked_steps_per_episode`、`collision_step_rate`、
  `mean_path_length`、`mean_final_distance`、动作分布与行为熵。

测试固定“原地不动 120 步”记录：`efficiency=None`、两种效率均为 0、
progress 0、stay/stationary rate 1.0。

### 1.5 行为克隆标签、熵与动作选择核查

BC warm-start 从规则策略 `action=-1` 演示采集（levels 逐回合轮换），记录并
核查有效动作标签：`label_action_vs_rule_mismatches=0`、
`label_stay_count=0`、`label_unique_count=16`、标签熵约 2.7、演示策略熵
约 0.6–1.0、训练集拟合准确率约 0.68–0.76、完整数据集 CE 与各轮 loss 均
保存在 summary 的 `warmstart` 中。训练与评估动作选择差异显式记录：
训练固定用 Categorical 随机采样并记录每一步 logprob 与熵；验证集默认
argmax 贪心评估；最终测试同时报告贪心与随机采样两种动作选择结果
（`final_test_greedy` / `final_test_stochastic`），summary 标注
`train_action_selection=stochastic`、`eval_action_selection_default=greedy`。

### 1.6 旧证据保留

`D:\AgentGamePipeline\evidence\r62c\` 全部保留不覆盖；R62-D 证据写入
`D:\AgentGamePipeline\evidence\r62d\`。环境默认 `reset(seed, mode)` 仍为
`r62c` 旧固定 4 障碍布局，R62-C 契约测试与外部 fast/reload 等价性检查在
新代码上重新通过（见 §5）。

## 2. P1：课程环境（L0–L3）

`scripts/training/MovementTrainingEnv.gd` 新增 `reset(seed, mode, level)`，
默认 `r62c`；所有级别复用同一场景、角色池与 14 个障碍物槽位池（只改位置/
尺寸，不重建角色或场景），依然使用真实 `TacticalActor` 物理/碰撞与共享
`MovementPolicy`，物理步长与动作空间（33）不变。各布局均由 seed 确定性生成，
起点/目标从同一合法网格点按 seed 选择。

| 级别 | 环境 | 生成方式 |
| --- | --- | --- |
| `r62c` | 旧固定 4 障碍场地（对照，默认） | 原 R62-C `OBSTACLES` |
| `L0` | 无障碍移动 | 仅四周边界墙 |
| `L1` | 单障碍绕行 | 每 seed 1 个随机盒（中心 ±3.2 m，边长 1.5–3.2 m，高 1.6–2.4 m） |
| `L2` | 随机多障碍 | 每 seed 4 个互不重叠盒（中心 ±6 m，边长 1.5–2.8 m，最小间隙 0.9 m） |
| `L3` | 真实地图局部场景 | 读取 `res://data/levels/gatehouse.json` 的真实 `walls/covers/obstacles/floors/stairs` 盒体；按 seed 选择局部裁剪中心 `(0,-4)/(-4,-6)/(4,4)`，半边长 10.5 m，裁剪边界处截断盒体并保留真实高度，按原坐标平移到场地 |

契约测试 `tools/authoring/test_movement_env.gd` 扩展到 **39 checks**：
合法观测键白名单（含 `obstacle_probes`）、8 个探测距离范围、L0/L1/L2/L3
确定性重复 reset 一致、障碍数量（0/1/4/L3≥1）、每级 seed 5 规则策略到达、
以及 L2 随机布局 fast/reload 物理位置等价（<0.01 m）。
外部服务等价性 `tools/ai/verify_env_parity.py` 在 `r62c` 上重新通过：
5 个 seed ×15 动作观测最大差 0.0、位置最大差 0.0、奖励最大差 0.05
（受阻阈值边界，容差 0.06）；规则策略 20 held-out seeds fast/reload 均
100% 到达（平均回报均 28.7394）。

### 2.1 每级规则基线与可学习性探针（先验证再增加复杂度）

固定验证集 20 seeds/level（50000–50019）与独立测试集 20 seeds/level
（60000–60019）；每级用 1 个训练 seed（`--seed 101 --run-index 0`）、
4 环境、3000 步规则演示 BC warm-start（20 epochs）+ 10k 步 PPO 评估可学习性。
规则基线验证集 20 seeds 全部 **100%** 到达；随机策略约 **0–10%**。
以下为最终代码重跑数据（与 P2 的 40 seeds/level 测试集不同，测试集为
60000–60019；证据 `evidence\r62d\p1_probe_final\`）：

| 级别 | 规则验证成功率 / 回报 | 随机验证 | BC warm-start 验证（PPO 前） | 10k PPO 验证 | 最终验证 | 最终测试贪心 | 最终测试随机采样 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| L0 无障碍 | 100% / 28.99 | 10% | 90% | 95% | 95% | 100% | 100% |
| L1 单障碍 | 100% / 31.36 | 5% | 95% | 100% | 100% | 97.5% | 100% |
| L2 随机障碍 | 100% / 25.91 | 5% | 100% | 100% | 100% | 95% | 100% |
| L3 真实 Gatehouse 局部 | 100% / 29.41 | 0% | 95% | 100% | 100% | 100% | 100% |

- 每级仅 1 个训练 seed（`--seed 101 --run-index 0`）、4 环境、10k 步墙钟
  10.1–10.4 s、吞吐约 984–1018 步/秒（含评估）；BC warm-start 采集
  144–173 回合/3000 步，标签熵 2.68–2.73，标签 `action_vs_rule` 不一致 0、
  stay 标签 0，演示拟合准确率 0.68–0.76，演示策略熵 0.61–0.97。
- 每级规则基线 100% 可解、随机近 0，BC+PPO 均表现为可学习（验证 95–100%）；
  在 L1/L2 测试集上贪心动作偶发受阻（受阻率 14.3%/11.7%，测试效率
  0.91/0.79），随机采样动作均达到 100%——说明局部障碍角落存在贪心循环，
  计入 §3.3 的动作选择差异与后续改进项，不隐藏。
- 结论：四级课程环境均通过规则基线与可学习性验证后，才用于 §3 的规模实验。

## 3. P2：课程规模实验（10k/100k/300k 步 ×3 种子）

### 3.1 设置

- 基线：main `4615b10`；策略/价值仍为小型 MLP，隐层 `[96,96]`、输出 33，
  输入 102 维（策略 22,401 参数，价值网络 19,297 参数；对比 R62-C 94 维
  输入口径策略 21,633 参数）。
- 课程：`L0,L1,L2,L3` 顺序 staged，按步数比例 10% / 20% / 30% / 40%
  （300k 名额对应 30k / 60k / 90k / 120k 步；实际每 run 301,056 步，因
  rollout 2048 步对齐产生最后 1 个更新块）。每个 env 的训练 seed 独立
  （`1000 + run_index×200000 + env×30000 + episode`），演示 seed
  `700000 + run_index×20000`，归一化校准 seed `900000 + run_index×20000`；
  固定验证 seed `50000–50019`/level，固定最终测试 seed `60000–60039`/level；
  三者互不重叠。
- 超参：PPO rollout 2048 总步（4 env × 512）、4 epochs、minibatch 128、
  lr 3e-4、gamma 0.99、GAE lambda 0.95、clip 0.2、entropy 0.01；CPU torch
  单线程，无新依赖。BC warm-start：3000 步规则演示（levels 逐回合轮换，
  145–166 回合）、20 epochs、lr 1e-3。
- 3 个独立训练 seed：`--seed 101/102/103` + `--run-index 0/1/2`（网络初始化、
  随机动作采样、演示/训练/校准 seed 流均不同）；对比 `scratch` 与 `bc`。

### 3.2 结果（3 seed；每级验证 20 回合 → 验证集 80 回合；最终测试 40 回合/级 → 160 回合）

| 策略 | 10k 验证成功率（3 seed） | 100k 验证 | 300k 验证 | 最终验证 | 最终测试贪心（每 seed / 均值） | 最终测试随机采样均值 |
| --- | ---: | ---: | ---: | ---: | --- | ---: |
| 规则 AI（基线） | — | — | — | 100% | 100% | — |
| 随机策略（基线） | — | — | — | 5.0–6.25% | 2.5% | — |
| 从零 PPO | 11.25 / 18.75 / 7.5%（均值 12.5%） | 98.75 / 97.5 / 100%（98.75%） | 98.75 / 98.75 / 100%（99.17%） | 98.75 / 98.75 / 100%（99.17%） | 98.12 / 99.38 / 100%（99.17%） | 100% |
| BC warm-start + PPO | 88.75 / 90.0 / 97.5%（均值 92.08%） | 100 / 100 / 100%（100%） | 100 / 100 / 100%（100%） | 100 / 100 / 98.75%（99.58%） | 99.38 / 98.12 / 99.38%（98.96%） | 99.79% |

分级别最终测试贪心（3 seed 均值）：BC warm-start `L0 100% / L1 100% /
L2 95.83% / L3 100%`；从零 `L0 100% / L1 99.17% / L2 97.5% / L3 100%`。
两套策略的剩余失败都集中在随机障碍 L2（局部受阻），L0/L1/L3 已基本满额；
L2 随机采样测试：从零 100%，BC warm-start 3 seed 均值 99.17%（单个回合
仍可能失败），提示最终差异主要是贪心动作在狭窄障碍角落的局部循环，而非
任务整体失败。

10k 验证分级别（3 seed 均值）：BC warm-start `L0 90% / L1 93.3% /
L2 90% / L3 95%`；从零 `L0 10% / L1 11.7% / L2 16.7% / L3 11.7%`。
虽然 10k 时课程只推进到 L0（前 10% 步数），BC warm-start 因演示覆盖全部
四级已有较高起点，从零则仅在 L0 学到部分方向控制并少量迁移到其余级别。

### 3.3 行为指标（最终测试贪心，3 seed 均值；括号内为随机采样）

| 指标 | BC warm-start + PPO | 从零 PPO | 规则 AI |
| --- | ---: | ---: | ---: |
| 成功率 | 98.96%（99.79%） | 99.17%（100%） | 100% |
| 平均回报 | 28.421（28.600） | 28.469（28.656） | 28.554 |
| 平均步数 | 12.83（12.77） | 13.94（13.12） | 18.20 |
| 平均进度 | 0.9475（0.9493） | 0.9485（0.9499） | — |
| 成功路径效率 | 0.9623（0.9513） | 0.9758（0.9485） | 0.9849（失败计 0） |
| 保守效率（失败计 0） | 0.9527（0.9493） | 0.9678（0.9485） | 0.9849 |
| 受阻步率 | 6.58%（1.96%） | 4.24%（0.39%） | 0% |
| 原地停留率 | 6.57%（1.89%） | 4.04%（0.30%） | 0% |
| 评估动作分布熵 | 2.61（2.79） | 2.30（2.58） | — |
| 训练末尾策略熵（PPO loss 报告） | 0.87 | 1.08 | — |

- **接近规则基线但非全面超越**：PPO 到达可靠性已接近规则（测试
  98–100% vs 规则 100%），但规则仍保持 0 受阻且路径效率更高（0.985 vs
  0.95–0.98）；PPO 平均决策步数反而更少（约 13 vs 18），属于动作空间与
  控制方式差异，不能据此宣称更强导航或泛化。
- **BC 标签/熵核查**：所有 BC run 的 `label_action_vs_rule_mismatches=0`、
  `label_stay_count=0`、`label_unique_count=16`、标签熵 2.72–2.74、
  演示策略熵 0.68–0.88、标签拟合准确率 0.71–0.73、完整演示 CE 0.60–0.74；
  没有发现标签错位或 stay 塌缩。训练动作选择为随机采样（训练末尾策略熵
  0.87–1.08），验证/最终测试默认贪心；最终测试随机采样显著降低受阻率
  （BC 6.6%→2.0%、scratch 4.2%→0.4%），两种选择均完整记录。
- **学习效率 vs 最终效果**：BC warm-start 在 10k 步验证均值 92.1%，
  比从零（12.5%）高约 79.6 个百分点；到 100k 步从零追到 98.75%、
  BC 100%，300k 两者都在 98.75–100% 平台。BC warm-start 的优势主要是
  **早期样本效率**，不是最终任务上限；最终测试两者均值差 0.2 个百分点
  （<0.5 个 160 回合计），统计上不构成可靠差异。
- **是否扩到 100 万步**：按预设判据“根据学习曲线决定是否扩至 100 万步，
  不机械消耗训练预算”，100k→300k 验证均值 BC 100%→100%、从零
  98.75%→99.17%（+0.42 个百分点，接近 80 回合评估噪声），奖励/成功率已
  饱和在规则基线附近，**决定不扩到 100 万步**，也不为追平规则而盲目
  加步数；保留现有 300k 证据与 3 seed 逐 run summary。
- **训练吞吐与资源**：6 个 300k 步 run 墙钟 294.6–428.9 s（BC
  294.6/303.8/417.5 s；从零 302.1/379.1/428.9 s），端到端
  702–1022 步/现实秒（含初始化、验证/测试评估与系统负载波动；平均约 850
  步/秒）。重型锁全程串行，运行后残留 movement 服务器 0，所有日志
  `SCRIPT ERROR` 0。

## 4. P3：并行吞吐与训练吞吐

工具：`tools/ai/benchmark_multi_env.py`（同一重型锁内依次测量 1/2/4 个独立
headless Godot `--fixed-fps 60` 环境服务器，规则动作 + 到达/截断后 fast reset，
每环境固定 1000 步，并发线程驱动；psutil 读取进程树峰值私有内存）。
证据：`D:\AgentGamePipeline\evidence\r62d\env-parallel-throughput.json`。

| 并发环境数 | 总步数 | 实际墙钟 | 步/现实秒 | 相对 1 环境 | 服务器峰值私有内存合计（约/环境） | 服务器工作集合计 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1000 | 3.069 s | 325.8 | 1.00× | 433.0 MB（433.0） | 443.7 MB |
| 2 | 2000 | 2.314 s | 864.3 | 2.65× | 864.7 MB（432.4） | 886.9 MB |
| 4 | 4000 | 2.260 s | 1769.6 | 5.43× | 1731.1 MB（432.8） | 1776.4 MB |

- 每环境约 432 MB，4 环境合计约 1.73 GB；Python（含 torch，单进程）自身
  私有约 631 MB；运行前系统 commit headroom 约 5.8–6.0 GB，重型锁
  `need_gb=1.2+0.5×envs`（4 环境=3.2 GB）通过。未启动任何完整地图进程。
- 并行有明确收益（2 环境约 2.65×、4 环境约 5.43×，单环境约 3.07 ms/步 →
  4 环境每环境约 2.26 ms/步），因此 P2 采用 **4 环境**；未扩大网络、未改变
  固定物理步长与合法观测。4 环境相对更多环境是否继续收益未作为本批目标，
  按实测内存/收益止步于 4。
- **空闲忙等发现与修复（本批重要基础设施修复）**：headless `--fixed-fps 60`
  的 SceneTree 服务器在没有请求时全速空转，每个空闲服务器消耗约 400% CPU，
  使同一时刻的 PPO 小批量反向从约 1.6–1.8 ms 恶化到 **51 ms**（10k 步训练
  update 累计约 8.6 s）。`movement_env_server.gd` 增加自适应空闲等待
  （先自旋 30 帧保证回合间隙低延迟，之后 `OS.delay_msec(2)` 让出 CPU）后，
  空闲 CPU 大降、反向恢复到约 1.6–1.8 ms，10k 步 update 降至约 0.7 s；
  最终并发步进吞吐为约 1.77k 步/秒。随后 P2 端到端训练吞吐 **702–1022
  步/现实秒**（均值约 850，含验证/测试评估与初始化，见各 run summary），
  单步时间分解见 summary `training.timing`（env_step / policy_select / update /
  checkpoint_eval / reset）。

## 5. 测试与证据

- 环境契约：`godot --headless --fixed-fps 60 --path <repo> --script
  tools/authoring/test_movement_env.gd` → `MOVEMENT_ENV_TEST_OK checks=39
  failures=0`（含四级布局、探测距离、规则到达、L2 fast/reload 等价）。
- Python：`pytest tools/tests/test_rl_quality.py tools/tests/test_move_schema.py
  tools/tests/test_movement_env.py -q` → **14 passed**（P0 probe/归一化/
  截断 bootstrap/指标/课程测试 + R62-B schema/fixture 不变 + Godot 环境测试）。
- fast/reload 等价性：`tools/ai/verify_env_parity.py
  evidence\r62d\env-parity.json` → max_obs_diff 0.0、max_reward_diff 0.05、
  max_position_diff 0.0、passed=true；规则 20 held-out seeds fast/reload 均
  100% 到达（平均回报均 28.7394）。
- 脚本自检：`py tools/ai/move_schema.py` → `MOVE_SCHEMA_OK dim=94 actions=33`；
  `train_rl_movement.py` 的新训练特征/客户端为 102 维，R62-B 运行时 94 维不变。
- 代码质量：`ruff check` 通过（提交前执行）；运行日志 `SCRIPT ERROR` 0，
  运行结束后残留 movement Godot 服务器 0，所有重型运行持有跨窗口重型锁。

### 证据目录

- `D:\AgentGamePipeline\evidence\r62d\env-parallel-throughput.json`：P3 1/2/4
  环境吞吐与进程树内存。
- `D:\AgentGamePipeline\evidence\r62d\env-parity.json`：外部服务 fast/reload
  等价性。
- `D:\AgentGamePipeline\evidence\r62d\p1_probe_final\`：P1 四级规则/随机基线、
  BC warm-start 与 10k PPO 可学习性探针（`summary_*.json`、`run_*.log`、
  `server_*_e*.log`）。
- `D:\AgentGamePipeline\evidence\r62d\p2\`：P2 6 个 300k run 的
  `summary_{bc,scratch}_s{0,1,2}.json`、`policy_*.json`、`run_*.log`、
  `server_*_e*.log`、`analysis.json`（`summarize_r62d.py` 输出）。
- 旧 R62-C 证据完整保留在 `D:\AgentGamePipeline\evidence\r62c\`，未覆盖。

### 复现命令（仓库根目录）

- 环境契约/单测：见 §5 第一条；Python 测试见第二条。
- 等价性：`py -3.12 tools/ai/verify_env_parity.py <out>/env-parity.json`。
- P3：`py -3.12 tools/ai/benchmark_multi_env.py --out
  evidence\r62d\env-parallel-throughput.json --steps-per-env 1000 --level L2`。
- P1 单级探针（以 L2 为例）：`py -3.12 tools/ai/train_rl_movement.py
  --levels L2 --envs 4 --steps 10000 --checkpoints 10000
  --eval-seeds-per-level 20 --rollout-steps 2048 --init-mode bc
  --warmstart-steps 3000 --warmstart-epochs 20 --tag probe_l2 --out-dir ...`。
- P2 单 run（以 bc_s0 为例）：`py -3.12 tools/ai/train_rl_movement.py
  --levels L0,L1,L2,L3 --level-mix staged --envs 4 --steps 300000
  --rollout-steps 2048 --epochs 4 --minibatch 128 --lr 3e-4 --entropy-coef 0.01
  --checkpoints 10000,100000,300000 --eval-seeds-per-level 20
  --test-seeds-per-level 40 --norm-steps 2400 --seed 101 --run-index 0
  --init-mode bc --warmstart-steps 3000 --warmstart-epochs 20 --tag bc_s0
  --out-dir evidence\r62d\p2`。
- 汇总：`py -3.12 tools/ai/summarize_r62d.py evidence\r62d\p2 --out
  evidence\r62d\p2\analysis.json`。

## 6. 限制与下一步

- 训练环境仍是静态 24×24 m 单角色移动任务，不含敌人、射击、目标/团队系统；
  L3 是 Gatehouse 真实盒体几何的局部裁剪（数据来自 `data/levels/gatehouse.json`），
  不是完整地图对局，也不替代 Gatehouse/Inferno 真实 Main 场景回归。
- 未扩展网络（策略/价值 MLP 隐层仍为 `[96, 96]`、动作 33；仅输入因探测距离
  从 94 变 102 维，策略约 22.4k 参数；价值网络约 19.3k 参数），未做完整对局
  自博弈，未改正式游戏 AI 默认值/发布包；不宣称超越规则 AI 或类人行为。
- 训练多 seed 的随机种子通过 `--seed` 与 `--run-index` 变化（网络初始化/
  采样/校准/演示/训练 seed 流独立）；固定验证/测试种子集合；更多随机 seed
  或更长训练会改变数值结论。
- 后续：300k 结果已按预设判据判定不扩到 100 万步（§3.3）；下一项为独立
  模型规模对照实验（同环境/课程/步数/奖励/测试种子比较 96×96、256×256、
  512×512 的参数量、学习效率与最终测试），不再盲目加训练步数；继续评估
  更强课程/奖励/动作空间与规则-学习混合，保持合法信息边界、默认 AI 与
  试玩包不变。
