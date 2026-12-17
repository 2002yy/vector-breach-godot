# R63-A P2/P3：个人行为价值诊断、反事实数据与学习效用修正（2026-12-17）

基线：main `d8431b2`（R62-G #193 已合入；本批默认关闭、不改正式 AI 配置、
不重新导出试玩包、不扩大模型）。实验链路复用 R62-G 的
`BehaviorSelectionEnv` TCP 服务与既有执行系统。

## 0. 结论摘要

1. **P2 决策诊断**：现有 `BotDecision` 合法候选覆盖高度不均衡（30 回合片段中
   objective/hold 100%、engage 36.7%、investigate 33.3%、reload 28.2%、
   retreat 20.3%，**support/save 0%**；每决策只有 2–5 个合法候选）；规则实际
   执行动作与决策动作不一致率 **31.1%**（自保交火/任务覆盖），执行时长中位
   4 步（0.5 s 高层步）但 objective 可连续 12 步；奖励方差大（单步回报标准差
   2.68，回合回报标准差 11.54），且规则演示偏向 objective/engage/retreat
   （无 support/reload/investigate/hold 标签）。这解释了 R62-G 学习策略为何
   容易塌缩到 objective：原有随机片段既缺乏均衡合法候选，也缺乏清晰的行为
   价值差异。
2. **受控反事实数据**：新增 5 个受控场景（open_objective / engage_dilemma /
   retreat_low_health / reload_window / hidden_report）与 6 组
   训练/验证/测试 seed 划分，从相同初始状态分别执行每个合法候选 1 个高层步
   （0.5 s）后由规则继续，记录短期与长期结果。全量采集
   **72/30/60 个初始状态（239/101/198 条候选记录）**，同状态 feature 最大差
   **0.0**；受控场景中不同候选的长期回报差明显（如 engage_dilemma 中
   objective 约 -25 vs engage 0；reload_window 中 objective 约 -2 vs engage
   +23；hidden_report 中 objective 约 -3 vs hold +19），证明这些场景确实存在
   值得学习的决策问题。
3. **P3 监督学习效用修正**：小型 MLP（48→64→32→1，**5,249 参数**）预测候选
   反事实优势、以归一化特征监督训练：训练 MSE 18.57（均值基线 94.99）、
   训练最佳候选命中 68.1%，验证 MSE 58.0（基线 121.8）、验证命中 56.7%。
   留出测试（60 回合）比较：

   | 方案 | 成功率 | 平均回报 | 平均步数 | 自身死亡率 | 击杀率 | 非法动作率 |
   | --- | ---: | ---: | ---: | ---: | ---: | ---: |
   | 原始 BotDecision（规则） | 46.7% | 6.15 | 4.97 | 53.3% | 25.0% | 0% |
   | 改进规则评分（手写诊断启发式） | 41.7% | 4.46 | 4.58 | 58.3% | 21.7% | 0% |
   | 小型网络预测候选价值 | 46.7% | 8.93 | 11.17 | 25.0% | 66.7% | 0% |
   | **规则评分 + 学习价值修正（λ=5）** | **58.3%** | **9.54** | 8.32 | **31.7%** | **48.3%** | **0%** |
   | 随机合法基线 | 26.7% | 1.96 | 7.50 | 60.0% | 25.0% | 0% |

   验证集（30 回合，用于观察未用于调参）：规则 53.3%/回报 7.74，规则+学习
   63.3%/回报 10.66，网络价值 60.0%/回报 10.81。**规则+学习修正在该受控
   片段验证/测试集上均超过原始规则**（验证 +10.0 个百分点、测试 +11.6 个
   百分点；测试回报 +3.4、自身死亡 -21.7 个百分点）。但增益**几乎全部来自
   受控场景 reload_window（规则 0% → 学习 100%）与低血量场景死亡下降**；
   默认随机片段测试成功率持平（50% vs 50%），hidden_report 规则 30% vs
   学习 0%，且样本量仅 60 回合、单一模型/种子。
4. **集成判定**：按“只有明确超过规则基线才考虑运行时集成”的预设门槛，
   受控场景聚合结果支持继续研究，但证据集中在人为构造的 reload 缺口、
   未在默认/随机分布上取得一致收益，**本批不做正式 AI 运行时集成**；
   保持实验脚本默认关闭、模型仅 5,249 参数不扩量、**暂不进入 PPO 微调**
   （先扩大独立场景覆盖与正式决策上下文映射，再决定是否 PPO 微调/集成）。

## 1. P2：个人行为决策诊断

### 1.1 受控场景与诊断方法

`BehaviorSelectionEnv.gd` 增加可选 `scenario` 参数（默认空仍为原随机场景，
向后兼容）：`open_objective`、`engage_dilemma`、`retreat_low_health`、
`reload_window`、`hidden_report`。受控场景在 reset 时等待 2 个物理帧让新
actor 碰撞体进入物理空间、刷新一次合法感知并同步 `_target`，且关闭自保
覆盖（`aiSelfDefenseRange=0`）以便候选动作真正被执行；所有观测仍只用合法
10 米范围/视野内信息，不读取隐藏敌人血量/存活（策略输入 40 维不变）。
为保证行为价值实验变量单一，本环境显式固定 `aiLocalAvoidance="legacy"`，
不随 R63-A P1 运行时改进避让默认值变动；P1 的运行时避让单独验证，后续
R63-B 可再用改进运行时复测上下文映射。

`tools/ai/diagnose_behavior_decisions.py` 在 5 个受控场景 + 默认随机片段、
seeds 2000–2004（30 回合）上统计规则与 R62-G BC 策略
（`evidence\r62g\p2\main\policy_behavior_bc_s0.json`）；证据
`D:\AgentGamePipeline\evidence\r63a\p2\diagnostics.json`：

| 诊断项 | 规则 BotDecision | R62-G BC 策略 |
| --- | ---: | ---: |
| 到达率 | 40.0% | 56.7% |
| 总高层步数 | 177 | 311 |
| 非法动作率 | 0% | 0% |
| 选择动作 vs 实际执行动作不一致率 | **31.1%** | 15.8% |
| 合法候选 availability（objective / hold） | 100% / 100% | 100% / 100% |
| engage / investigate / reload / retreat | 36.7% / 33.3% / 28.2% / 20.3% | 28.0% / 27.0% / 14.5% / 42.1% |
| support / save | **0% / 0%** | **0% / 0%** |
| 合法候选数分布（2/3/4/5 个） | 61 / 55 / 28 / 33 | 96 / 130 / 38 / 47 |
| 选择动作分布 | objective 76.3% / engage 19.8% / retreat 4.0% | objective 48.9% / retreat 42.1% / engage 9.0% |
| 实际执行动作分布 | objective 120 / engage 15 / retreat 12 / 空 30 | objective 131 / retreat 130 / engage 7 / 空 43 |
| 连续执行时长（高层步） | 均值 4.32 / 中位 4 / P90 8 / 最大 12 | 均值 7.24 / 中位 6 / P90 20 / 最大 20 |
| 单步回报（均值 / 标准差 / 范围） | 0.884 / 2.675 / -6.14..7.48 | 1.026 / 2.168 / -6.02..7.48 |
| 回合回报（均值 / 标准差 / 范围） | 5.22 / 11.54 / -7.79..21.50 | 10.64 / 11.08 / -7.79..21.72 |
| 单步进度项 / 受伤 / 造成伤害均值 | 0.970 / 6.08 HP / 2.60 HP | 0.676 / 1.78 HP / 3.42 HP |

- **规则演示偏向**：规则只选择 objective/engage/retreat，support/save 从未
  合法，reload/investigate/hold 很少；R62-G BC warm-start 标签（512 步）为
  objective 440 / engage 53 / retreat 19、support/reload/investigate/hold
  均 0，策略熵仅 0.147。这解释了“演示拟合 95.9% 但最终几乎只选 objective”
  的现象：不是训练算法规模不足，而是训练分布和价值差异信号不足。
- **执行时长与覆盖**：合法候选少且不均衡（2–5 个），切换/执行受自保与状态机
  覆盖；reward 方差大且主要来自受伤/击杀事件，固定 objective 策略的回报
  噪声很高。

## 2. P2：反事实行为价值数据

`tools/ai/collect_counterfactual_values.py`：对每个 (scenario, seed) 初始状态，
先跑规则基线；再对每个合法初始候选**重置到同一状态**、执行该候选 1 个高层步
（0.5 s）后由规则继续至结束，记录即时奖励/状态变化与长期回报/优势。数据：

| 数据集 | seeds | 场景数 | 初始状态 | 候选记录 | 同状态 feature 最大差 |
| --- | --- | ---: | ---: | ---: | ---: |
| 训练 `train_counterfactual.json` | 2000–2011 | 6 | 72 | 239 | 0.0 |
| 验证 `val_counterfactual.json` | 50000–50004 | 6 | 30 | 101 | 0.0 |
| 测试 `test_counterfactual.json` | 60000–60009 | 6 | 60 | 198 | 0.0 |

训练集初始候选覆盖：objective 72/72、hold 72/72、engage 40/72、investigate
28/72、reload 15/72、retreat 12/72、support/save 0/72；各状态“最佳长期动作”
为 objective 24、engage 24、hold 15、retreat 8、reload 1。受控场景典型价值差：

- `engage_dilemma`：objective 约 -25 / 自身死亡，engage 0（规则基线）/到达；
- `retreat_low_health`：engage 约 -6.5，retreat 约 -3.9 或 +17（因 seed 而异），
  objective/hold 不同；
- `reload_window`：rule 选择 objective 死亡（约 -2），engage 约 +23，reload
  约 -6.5（低弹匣暴露时不如直接交战）；
- `hidden_report`：objective 约 -3（死亡），investigate 约 -5~-9，hold 可
  约 +17~-6；受控场景中 5 个场景均有 `max-min > 0.5` 的状态（另一
  open_objective 2 状态中 1 个）。

证据：`D:\AgentGamePipeline\evidence\r63a\p2\train_counterfactual.json`、
`val_counterfactual.json`、`test_counterfactual.json`、`diagnostics.json`。

## 3. P3：学习效用修正（监督学习基线）

`tools/ai/train_behavior_value.py` 在训练反事实数据上训练小型 MLP
（输入 48 = 40 维合法特征 + 8 维候选动作 one-hot；隐藏 64→32→1，5,249 参数；
MSE 目标为候选相对规则的长期优势；特征标准化写入权重 JSON）。未使用 PPO
微调；结果：

- 训练：MSE 18.57 vs 训练均值基线 94.99；最佳候选预测命中 49/72 = 68.1%
- 验证：MSE 58.00 vs 验证均值基线 121.78；最佳候选预测命中 17/30 = 56.7%

`tools/ai/eval_behavior_value.py` 在验证 seeds 50000–50004、测试 seeds
60000–60009、6 场景（5 受控 + 默认随机）上比较 5 种选择方案，λ=5.0 为
预注册默认值（未在测试集调参）；证据
`D:\AgentGamePipeline\evidence\r63a\p3\eval_val_w5.json`、
`eval_test_w5.json`、`summary_r63a_value_s0.json`：

| 方案（测试 60 回合） | 成功率 | 平均回报 | 平均步数 | 自身死亡率 | 击杀率 | 非法动作率 | 动作分布 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 原始 BotDecision | 46.7% | 6.15 | 4.97 | 53.3% | 25.0% | 0% | objective 228 / engage 69 / retreat 1 |
| 改进规则评分（手写） | 41.7% | 4.46 | 4.58 | 58.3% | 21.7% | 0% | objective 201 / engage 53 / reload 20 / retreat 1 |
| 网络预测候选价值 | 46.7% | 8.93 | 11.17 | 25.0% | 66.7% | 0% | retreat 248 / objective 225 / hold 138 / engage 59 |
| **规则 + 学习修正 λ=5** | **58.3%** | **9.54** | 8.32 | **31.7%** | **48.3%** | **0%** | objective 268 / retreat 144 / engage 87 |
| 随机合法基线 | 26.7% | 1.96 | 7.50 | 60.0% | 25.0% | 0% | — |

- 验证集（30 回合）：规则 53.3%/回报 7.74/死亡 46.7%；改进规则 46.7%/6.03/
  53.3%；网络价值 60.0%/10.81/23.3%；规则+学习 63.3%/10.66/36.7%；随机
  43.3%/5.11/53.3%。
- **分场景（测试）**：`open_objective` 规则/学习均 100%（与 open 状态；
  learning 未改变）；`engage_dilemma` 均 100%；`retreat_low_health` 规则
  0%/死亡 100%，学习 0%/死亡 70%（回报 -6.56→-6.88）；`reload_window`
  规则 **0%**，学习 **100%**（回报 -2.10→21.63）；`hidden_report` 规则
  30%/回报 2.80，学习 0%/回报 -0.27；`default` 随机片段 规则与学习均 50%
  （验证集默认片段 100%→80%）。网络预测候选价值在 retreat_low_health
  死亡从 100% 降到 10%、reload 100%，但默认片段 50%→30%，不如规则+修正
  稳定。
- **判定**：规则+学习修正在受控场景聚合上明显超过规则（验证 +10.0pp、测试
  +11.6pp，死亡显著下降），但收益集中于违规/受控的 reload 场景，默认随机
  分布无收益、hidden_report 退化；样本 60 回合、单一模型/种子，尚不足以
  证明正式运行时稳健增益。**本批不集成到正式 AI**：保留默认关闭的实验脚本
  与 5,249 参数基线；进入 R63-B 前需扩展独立场景/真实对局上下文映射、
  多 seed/更大留出集，并再决定是否 PPO 微调与可选运行时开关（仍默认关闭）。
- 违规/信息边界：策略只接收 40 维合法特征（不含隐藏敌方血量/存活），动作
  严格按 `BotDecision` 合法候选掩码；所有测试评估非法动作率 0%；未扩大模型
  （5,249 参数）、未重新导出。

## 4. 测试与证据

- `pytest tools/tests/test_behavior_value.py tools/tests/test_behavior_env.py
  tools/tests/test_rl_quality.py tools/tests/test_move_schema.py
  tools/tests/test_movement_env.py tools/tests/test_real_map_env.py -q` →
  **25 passed**（含 `test_behavior_env.gd` Godot 契约 27 checks）。
- 证据：`D:\AgentGamePipeline\evidence\r63a\p2\`（`diagnostics.json`、
  `train_counterfactual.json`、`val_counterfactual.json`、
  `test_counterfactual.json`、`trial_counterfactual.json` 仅 smoke）、
  `D:\AgentGamePipeline\evidence\r63a\p3\`（`summary_r63a_value_s0.json`、
  `value_r63a_value_s0.json`、`eval_val_w5.json`、`eval_test_w5.json`）。
- 重型运行全部持跨窗口锁、无残留服务器；旧 R62-C/D/E/F/G 证据未覆盖。
