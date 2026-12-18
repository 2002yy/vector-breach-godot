# R63-C：序贯行为价值学习（2026-12-18）

基线：main `a47ac6e`（已合并 R63-B #196；含 R63-A #194/#195）。本批默认关闭、不改
正式 AI 默认配置、不扩大隐藏层（仍为 `64→32` 小型 MLP；R63-C 仅新增 8 维合法历史
特征，序贯模型输入 48→56、参数 5,249→5,761）、不做大规模 PPO、不重新导出试玩包。

## 0. 结论摘要

1. **P0 诊断确认连续介入问题**：同一 `r63b_s2` 纯学习模型在 arena_d、55 回合：
   每次介入 5.4%（hold 率 52.3%、最长 hold 6.47 步、截断 31/55）；仅首次介入
   45.5%；每 3 步介入 **49.1%**。连续介入还复现 `hidden_report`/`intel_change`
   0%、`dynamic_mix` 回报下降等退化；触发 hold 塌缩的主要是连续学习决策的分布
   偏移/惯性，而非单次价值判断（r63b_s0 rule+learning 单次/周期 45.5–47.3% vs
   连续 41.8%）。新增任务级成功标准（objective/support/investigate/save）、8 维
   合法历史特征与 RoundManager 时间钉定（回放特征差 0.0）。
2. **P1 序贯反事实数据**：从规则 + 学习策略真实轨迹采集中间关键状态，训练/验证/
   测试 = **240 / 60 / 120** 状态（**890 / 196 / 390** 候选记录），自然随机场景
   占比 **55% / 50% / 50%**，地图切分 a+b/c/d（d 未见），训练/验证排除
   `intel_change`、测试含未见 `intel_change`；每一步同时记录 rule-continuation
   与 policy-continuation 两种目标；历史特征回放差 0.0、掩码不一致 0。
3. **P2 模型对照（保留 64→32 小模型，3 独立种子）**：序贯历史模型验证集命中
   51.7–53.3%、低于均值基线 MSE；单步模型验证命中仅 18.3–30.0%。最终留出测试
   （arena_d、seeds 60000–60004、11 场景、55 回合/模式/模型）：
   - 规则 41.8% / 回报 2.73；修正规则 49.1% / 4.16；
   - 单步组各模式 40.0–41.8% / 2.48–2.80（无实质增益）；纯学习连续
     15.8–18.8%、hold 率 66–77%（仍塌缩）；
   - **序贯低频介入 `periodic_2` / `key_event` / `key_event_fallback` /
     `fallback` 均 49.1% / 回报 4.50–4.58 / 死亡 30.3–30.9%，3 种子一致，
     最差场景成功率 Δ 0pp**；`key_event_fallback` 实际改选步仅 1.4%，
     `key_event` 触发 4.23 步/回合（连续修正 9.48 步/回合）。
   - 增益集中在受控 `task_interrupt`（规则 20%→序贯 100%，序贯模型第 1 步学出
     提前 `engage`，预测优势 +6.24~+6.38）；自然随机 `dynamic_mix` 成功率持平
     且回报 -0.8~-1.9、`default` 成功率持平/回报 +0.06~+0.12，未见
     `intel_change` 仍 0%，`hidden_report` 仍 0%，`periodic_3` 在 `save_gun`
     退化 -20pp。
4. **判定（2026-12-18 用户更正口径）**：序贯学习解决了此前纯神经网络连续
   决策不稳定的问题（纯学习连续仍 hold 塌缩），但没有证明神经网络相对规则/
   修正规则有不可替代的价值：序贯低频介入与修正规则成功率同为 49.1%，仅回报略高
   （4.50–4.58 vs 4.16），且自然随机场景无稳定优势、增益集中在受控
   `task_interrupt`。因此**保留默认关闭的实验模型，冻结 R63（暂停个人行为网络
   的数据/参数/训练扩展），不集成正式 AI、不改默认配置、不重新导出、不做大规模
   PPO**；按裁定转入 R64-A 注意力与观察行为研究，先建立规则基线和观察行为
   评估环境，再决定是否引入神经网络。证据
   `D:\AgentGamePipeline\evidence\r63c\`（`p0/`、`p1/`、`p2/`）。

## 1. P0：离线与在线差异诊断

### 1.1 对照方案

`tools/ai/diagnose_sequential_gap.py` 在相同场景/种子/地图上比较：

- `rule`：原始 `BotDecision` 规则；`improved_rule`：手写诊断修正规则（基线）；
- `single_first`：仅在 episode 第 0 步由学习选择器决策，之后规则接管；
- `continuous`：每一步都由学习选择器决策（连续学习策略）；
- `periodic_2` / `periodic_3`：每 2 / 3 步学习介入一次，其余步规则接管。

每个模型比较 `rule_plus_learning` 与 `network_value` 选择器；记录每回合任务时长、
步数、进展、连续同动作/连续 hold 长度、无进展最大步数、情报时效、奖励分量与终止
原因，以及 `hidden_report`、`intel_change`、`dynamic_mix`、`default`、`save_gun`、
`support_fight` 重点场景的退化。

### 1.2 任务成功标准与任务奖励（`task_mode="scenario"`）

R63-B 的统一“到达 objective”标准对保枪/支援/调查不公平；R63-C 在环境新增
`task_mode="scenario"`（默认仍为 legacy `objective`，保证 R63-B 复现不变）：

| 任务类型 | 场景 | 成功标准 | 主要奖励塑造 |
| --- | --- | --- | --- |
| objective | open_objective / engage_dilemma / retreat_low_health / reload_window / task_interrupt / dynamic_mix / default | 到达 objective ≤2.0 m 且存活（沿用 R63-B） | objective 距离进展 −0.02/步 + 伤害项 + 成功 +5 + 击杀 +3 − 死亡 4 |
| support | support_fight | 到达 TeamBrain 支援目标 ≤2.0 m 且存活 | 支援目标距离进展 −0.02/步 + 伤害项 + 成功 +5 + 击杀 +3 − 死亡 4 |
| investigate | hidden_report / intel_change | 到达合法报点/受击情报位置 ≤2.0 m 且存活；`intel_change` 在合法定时情报事件前目标未知 | 调查目标距离进展 −0.02/步 + 伤害项 + 成功 +5 + 击杀 +3 − 死亡 4 |
| save | save_gun | 存活至 20 步（10 s）回合片段结束，或存活击杀威胁；死亡失败 | 存活 +0.08/步 −0.02/步 + 受伤 −0.05/点 + 成功 +5 + 击杀 +2 − 死亡 4 |

- 为使受控任务可达成，`task_mode="scenario"` 下仅对上述 4 个行为任务场景调整敌方
  压力：`support_fight` / `hidden_report` / `intel_change` / `save_gun` 使用手枪配置
  与更慢反应；`intel_change` 的合法报点距离更近且敌人不射击（否则 11 m 调查目标在
  1 s 内必死，无法提供可学习的任务信号）。`task_mode="objective"` 保留 R63-B 原始
  设置不变，用于 P0 复现。
- 终止条件按任务类型生效：objective/support/investigate 在到达目标、死亡或 20 步
  截断结束；save 在死亡、击杀敌人或 20 步存活截断结束（存活截断算成功）。

### 1.3 历史/时效特征与可复现性

观测保留 40 维基础特征，并新增 8 维 `history_features`（全部来自合法可观测状态，不
含隐藏敌人位置）：

0. `episode_step / 20`（已持续时间/步数）
1. `task_target_distance / 30`（当前任务目标距离）
2. `task_progress`（任务进展比例；save 为存活进度）
3. `steps_since_progress / 20`（连续无进展步数）
4. `hold_steps_total / 20`（累计 hold 步数）
5. `consecutive_chosen_steps / 20`（连续同一选择动作步数）
6. `intel_freshness`（1=本步有新情报，随步数衰减到 0；从未获得为 0）
7. `consecutive_hold_steps / 20`（连续 hold 步数）

同时修复了 `RoundManager.time_remaining` 在服务器空闲帧漂移导致的观测特征 7
（`bomb_seconds/115`）不可复现问题：环境把倒计时钉定在 `115 - _sim_time`，使同
seed/同动作前缀的中途状态回放特征最大差为 0.0，为 P1 反事实回放提供保证。

### 1.4 P0 诊断结果（arena_d、seeds 60000–60004、11 场景 = 55 回合/模式）

P0 在 `task_mode="objective"` 下运行以对齐 R63-B 口径（耗时 203.6 s；JSON 中
`other` 为 20 步截断，P0 运行后脚本补了 `truncated` 字段不影响数值）。整体：

| 方案 | 成功率 | 平均回报 | 死亡 | hold 率 | 平均最长 hold | 最大无进展步 | 平均情报时效 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 原始规则 | 32.7% | 3.39 | 63.6% | 0% | 0.00 | 1.76 | 0.53 |
| 修正规则 | 36.4% | 3.85 | 63.6% | 0% | 0.00 | 1.62 | 0.53 |
| r63b_s0 rule+learning single_first | **47.3%** | 6.77 | 49.1% | 0% | 0.00 | 1.98 | 0.43 |
| r63b_s0 rule+learning continuous | 41.8% | 5.66 | 54.5% | 0% | 0.00 | 1.76 | 0.47 |
| r63b_s0 rule+learning periodic_2 | 41.8% | 5.83 | 52.7% | 0% | 0.00 | 1.85 | 0.45 |
| r63b_s0 rule+learning periodic_3 | 45.5% | 6.43 | 49.1% | 0% | 0.00 | 1.87 | 0.44 |
| r63b_s0 network single_first | 45.5% | 7.81 | 32.7% | 7.7% | 0.80 | 3.80 | 0.28 |
| r63b_s0 network continuous | 38.2% | 5.02 | 36.4% | 16.3% | 1.73 | 4.47 | 0.34 |
| r63b_s0 network periodic_2 | 41.8% | 5.84 | 41.8% | 12.9% | 1.25 | 3.22 | 0.32 |
| **r63b_s0 network periodic_3** | **49.1%** | 7.91 | 32.7% | 9.0% | 0.84 | 3.05 | 0.30 |
| r63b_s2 rule+learning single_first | 47.3% | 6.77 | 49.1% | 0% | 0.00 | 1.98 | 0.43 |
| r63b_s2 rule+learning continuous | 41.8% | 5.57 | 54.5% | 0% | 0.00 | 1.71 | 0.48 |
| r63b_s2 rule+learning periodic_3 | 43.6% | 6.18 | 49.1% | 0% | 0.00 | 1.95 | 0.43 |
| r63b_s2 network single_first | 45.5% | 7.82 | 32.7% | 7.4% | 0.76 | 3.73 | 0.29 |
| **r63b_s2 network continuous（hold 塌缩）** | **5.4%** | **-1.05** | 38.2% | **52.3%** | **6.47** | **8.53** | 0.34 |
| r63b_s2 network periodic_2 | 14.5% | 2.23 | 41.8% | 48.7% | 5.62 | 3.40 | 0.34 |
| r63b_s2 network periodic_3 | **49.1%** | 7.58 | 32.7% | 25.6% | 1.36 | 3.40 | 0.30 |

- **复现 hold 塌缩**：r63b_s2 纯学习连续策略成功率 5.4%（截断 31/55）、hold 率
  52.3%、平均最长连续 hold 6.47 步、最大无进展 8.53 步；同模型改成 `single_first`
  即 45.5%/7.82，改成 `periodic_3` 即 49.1%/7.58、hold 率降到 25.6%/最长 1.36。
  平均奖励分量也显示连续 s2 的进展项只有 0.097（规则 4.93），任务奖励项 0.27
  （规则 1.64），说明连续的 hold 决策让进度与任务目标几乎停滞。
- **复现场景退化**：r63b_s0 rule+learning 连续策略在 `hidden_report` 40%→0%、
  `intel_change` 40%→0%、`dynamic_mix` 回报 9.4→4.3；`single_first` 在
  `hidden_report`/`intel_change` 保持 40%，说明退化来自连续学习进入训练未覆盖
  状态而非单次价值判断本身。r63b_s2 纯学习连续在 `hidden_report` 0%（80% hold）、
  `support_fight` 0%（100% hold）、`save_gun` 0%（死亡 0 但截断 20 步）、
  `open_objective` 40%（规则 100%）——连续 hold 把多类任务一起拖垮。
- 干预频率呈现 **单次/周期优于连续** 的一致方向：s0 rule+learning 连续
  41.8% < periodic_3 45.5% < single_first 47.3%；s2 network 连续 5.4% <
  periodic_2 14.5% < single_first 45.5% ≈ periodic_3 49.1%。`periodic_3` 与
  `single_first` 仍不是稳定解（`intel_change` 在多数学习模式下仍 0%），但证明
  “连续学习决策造成的分布偏移/hold 惯性”是本轮必须正面处理的问题。
- 历史与时效证据：连续学习策略的平均无进展步数更高（s0 network 4.47 vs 规则
  1.76），情报时效更低（0.28–0.34 vs 0.53，部分因为回合更长）；
  `consecutive_hold_steps`/`steps_since_progress`/`intel_freshness` 等历史特征正是
  P1/P2 要喂给序贯模型的可观测信号。

证据：`D:\AgentGamePipeline\evidence\r63c\p0\sequential_gap.json`、
`console_p0.log`。

## 2. P1：序贯数据采集（DAgger/策略迭代）

`tools/ai/collect_sequential_value.py`：

- 在规则策略与学习策略（R63-B s0 的 `rule_plus_learning` / `network_value` 选择器）
  的真实运行轨迹中收集中间状态（不只是初始状态）；按“回合失败/死亡且重复动作、
  连续 hold、无进展、与规则分歧、掩码变化、低血/受击、新情报”等关键事件分层，
  优先选取中间关键状态，并保证自然随机场景（`dynamic_mix`+`default`）占比达到
  设定目标（训练 55%、验证/测试 50%）。
- 切分：训练地图 `arena_a+arena_b`、10 个场景族（不含未见场景 `intel_change`）；
  验证地图 `arena_c`、同样 10 族；测试地图未见 `arena_d`、11 族（含 `intel_change`）。
  种子区间互不重叠。
- 对选中状态，从 `reset` 依次重放记录的动作前缀回到同一状态（校验特征/历史/掩码），
  再对每个合法候选动作执行 1 个高层步，随后分别用两种 continuation 跑完：
  - `continuation=rule`：之后规则接管 → 单步反事实价值（R63-B 口径）；
  - `continuation=policy`：之后由当前学习选择器（R63-B s0 `rule_plus_learning`）
    继续决策 → 序贯/策略迭代口径。
  记录即时/长期回报、相对规则动作的优势（两种口径分别计算）、成功/死亡/执行一致性
  与回放一致性。

### 2.1 采集结果与一致性

| 数据集 | 地图 | 场景族 | 池状态 | 选中状态（自然/中间） | 候选记录 | 耗时 | 回放特征/历史最大差 | 掩码不一致 | 规则覆盖 vs 规则步一致 | 执行一致率 |
| --- | --- | ---: | ---: | --- | ---: | ---: | --- | ---: | --- | ---: |
| 训练 `train_seq_counterfactual.json` | arena_a+b | 10（不含 intel_change） | 8,762 | 240（132=55% / 100%） | 890 | 774.5 s | 0.034* / 0.0 | 0 | 117/127（92.1%） | 63.5% |
| 验证 `val_seq_counterfactual.json` | arena_c | 10（不含 intel_change） | 1,250 | 60（30=50% / 100%） | 196 | 165.0 s | 0.0 / 0.0 | 0 | 53/57（93.0%） | 71.4% |
| 测试 `test_seq_counterfactual.json` | arena_d（未见） | 11（含未见 intel_change） | 3,694 | 120（60=50% / 100%） | 390 | 366.2 s | 0.0 / 0.0 | 0 | 87/92（94.6%） | 69.7% |

\* 训练有 1 个 `dynamic_mix` 状态（network_value 轨迹、5 个相邻步共享前缀）回放
`ammo_ratio` 差 0.034（1 发子弹）；其余 239 个状态特征差 0.0，验证/测试全部 0.0。

- **源轨迹筛查**（每源 320 / 80 / 176 回合）：
  - 训练：规则 40.9% / 回报 2.76 / 死亡 48.4%；R63-B s0 `rule_plus_learning`
    59.4% / 7.61 / 28.4%；`network_value` 54.1% / 7.89 / 19.4%。
  - 验证：规则 37.5% / 3.25；`rule_plus_learning` 57.5% / 8.03。
  - 测试（仅作为轨迹来源与反事实测试集，不作为最终在线测试）：规则 44.9% /
    3.70；`rule_plus_learning` 65.9% / 7.74。
- **选中分布**：全部 240/60/120 状态为 `step_index>0` 的中间关键状态（tier 0），
  训练场景：`dynamic_mix` 75、`default` 57、`hidden_report` 66、`retreat_low_health`
  21、`task_interrupt` 11、`support_fight` 10；候选覆盖 objective/hold 240、retreat
  139、investigate 81、engage 73、support 43、reload 42、save 32（验证/测试同样覆盖
  support/save/investigate/reload）。关键状态标志（规则动作行）：训练重复动作
  221、低血/受击 152、停滞 107、新情报 68、掩码变化 38、与规则分歧 40、连续 hold
  14。
- **两种 continuation 的目标差异**（训练集平均优势，rule vs policy）：engage
  +0.81 vs +0.31、hold +0.58 vs +0.17、investigate +0.49 vs -0.03、support
  +0.35 vs -0.09、save -1.09 vs -0.77、retreat -0.25 vs -0.15。可见政策迭代
  continuation 会改变同一候选动作的长期价值（尤其 support/investigate/hold），
  这正是单步规则接管目标与序贯目标的差别。
- **回放与执行一致性**：动作前缀回放后掩码一致率 100%，历史特征最大差 0.0；
  规则动作候选的覆盖式一步执行 + 规则继续，与源规则剩余回报在 92–95% 的检查
  状态一致；其余状态差异来自环境“高层步内强制覆盖 0.5 s vs 规则 `step(-1)` 允许
  步内切换/RETREAT 状态持续/自保覆盖”的语义差（`executed_matches_intended`
  63.5–71.4%；不一致集中在 hold/objective/engage/investigate，受持久 RETREAT
  状态、可见目标自保与状态机覆盖影响）。所有候选（含规则候选）都使用同一覆盖式
  反事实语义，因此相对优势一致，但这是反事实标签的一个已知噪声来源。

## 3. P2：学习与回退对照

- 保持现有小型 MLP（隐藏层 `64,32`；3 个独立训练种子）。
- 单步价值修正基线：40 维基础特征 + 8 维动作 one-hot（48→64→32→1，5,249 参数），
  在 P1 中间状态上以 `continuation=rule` 优势为目标训练。
- 序贯价值修正：40 维基础 + 8 维历史 + 8 维动作 one-hot（56→64→32→1，5,761
  参数），以 `continuation=policy` 优势为目标训练。
- 比较模式：原始规则；修正规则；单步价值修正模型（连续学习修正）；序贯价值修正
  模型（连续学习修正）；纯学习价值；单步先决策后规则接管；周期性介入
  （`periodic_2` / `periodic_3`）；关键事件介入（`key_event`，仅在可观测关键事件
  边沿介入：初始决策、合法候选/情报掩码变化、新低血/受击/掉血、无进展/重复动作/
  连续 hold 起点、新情报、规则动作变化；其余步由规则主导）；关键事件+验证校准
  回退（`key_event_fallback`）；每步验证校准回退（`fallback`）。
- 回退阈值只用验证集（arena_c、seeds 51000–51002）实际在线结果扫描选定，最终
  测试集（arena_d、seeds 60000–60004，含未见场景 `intel_change`）不参与调参；
  同时保存验证集离线反事实阈值扫描用于对照。

### 3.1 监督训练（3 seeds，隐藏层保持 64→32）

| 模型 | 输入 / 参数 | 目标 | train MSE / 均值基线 | train 最佳候选命中 | val MSE / 均值基线 | val 最佳候选命中 |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| `r63c_single_s0` | 48 / 5,249 | rule 继续优势 | 7.57 / 8.63 | 17.9% | 17.98 / 17.45 | 30.0% |
| `r63c_single_s1` | 48 / 5,249 | rule 继续优势 | 7.49 / 8.63 | 15.8% | 18.13 / 17.45 | 18.3% |
| `r63c_single_s2` | 48 / 5,249 | rule 继续优势 | 7.61 / 8.63 | 21.7% | 18.22 / 17.45 | 18.3% |
| `r63c_seq_s0` | 56 / 5,761 | policy 继续优势 | 3.24 / 6.01 | 43.8% | 22.83 / 23.32 | 51.7% |
| `r63c_seq_s1` | 56 / 5,761 | policy 继续优势 | 3.66 / 6.01 | 41.7% | 22.37 / 23.32 | 51.7% |
| `r63c_seq_s2` | 56 / 5,761 | policy 继续优势 | 2.86 / 6.01 | 44.2% | 21.80 / 23.32 | 53.3% |

序贯（历史特征 + policy-continuation 目标）模型在验证集上 MSE 低于均值基线、最佳候选
命中 52–53%；单步模型验证 MSE 略高于均值基线、命中仅 18–30%，显示中间状态 +
规则接续目标在验证集上泛化很差。

### 3.2 验证集回退校准（arena_c，seeds 51000–51002，仅验证集）

规则验证基线 36.7% / 回报 4.00 / 死亡 46.7%。按验证集实际在线结果扫描 confidence
margin（0.0/0.5/1.0/2.0/3.0），选择“成功率优先、回报次之、介入率更低”的阈值：

| 模型 | 选中 margin | 验证成功率 | 验证回报 | 改选步比例 |
| --- | ---: | ---: | ---: | ---: |
| `r63c_single_s0` | 0.5 | 36.7% | 4.06 | 0.45% |
| `r63c_single_s1` | 0.0 | 36.7% | 4.19 | 4.18% |
| `r63c_single_s2` | 0.0 | 36.7% | 4.33 | 5.49% |
| `r63c_seq_s0` | 0.0 | 40.0% | 6.06 | 4.36% |
| `r63c_seq_s1` | 0.0 | 40.0% | 6.08 | 4.06% |
| `r63c_seq_s2` | 2.0 | 40.0% | 6.17 | 2.58% |

测试集未参与任何阈值选择。

### 3.3 最终留出测试（arena_d 未见地图，seeds 60000–60004，11 场景 = 55 回合/模式/模型）

组汇总为 3 个独立种子的均值；`介入` = 模型实际下发动作的步数/回合，`改选` =
与规则动作不同的步数比例。最差场景 Δ 为该组所有模型在所有场景上相对规则的最差值。

| 方案 | 成功率 | objective 成功 | 平均回报 | 步数 | 死亡 | hold 率 | 最长 hold | 介入/回合 | 改选率 | 最差场景 Δ成功 | 最差场景 Δ回报 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| 原始规则 | 41.8% | 40.0% | 2.73 | 9.49 | 38.2% | 0% | 0.00 | 0 | 0% | — | — |
| 修正规则（启发式） | 49.1% | 52.7% | 4.16 | 9.64 | 30.9% | 0% | 0.00 | 0 | 7.7% | — | — |
| 随机合法 | 32.7% | 21.8% | 1.73 | 10.85 | 40.0% | 28.3% | 1.51 | 0 | 66.2% | — | — |
| 单步：连续学习修正 | 40.0% | 40.0% | 2.55 | 9.09 | 38.2% | 0% | 0.00 | 9.09 | 5.0% | -20pp (task_interrupt) | -2.61 |
| 单步：纯学习价值 | 15.8% | 0.0% | 0.21 | 14.51 | 29.7% | **76.6%** | 9.85 | 14.51 | 77.8% | -100pp (open_objective) | -18.80 |
| 单步：periodic_2 | 41.8% | 38.2% | 2.48 | 9.36 | 40.0% | 0% | 0.00 | 4.87 | 2.5% | 0pp | -2.68 (hidden_report) |
| 单步：periodic_3 | 40.0% | 41.8% | 2.62 | 9.64 | 38.2% | 0% | 0.00 | 3.45 | 1.7% | -20pp (save_gun) | -2.01 (save_gun) |
| 单步：key_event | 41.8% | 41.8% | 2.78 | 9.65 | 36.4% | 0% | 0.00 | 4.09 | 3.8% | 0pp | -0.24 (save_gun) |
| 单步：key_event_fallback | 41.8% | 41.8% | 2.80 | 9.65 | 36.4% | 0% | 0.00 | 4.09 | 1.6% | 0pp | 0.00 |
| 单步：fallback | 40.0% | 40.0% | 2.57 | 9.09 | 38.2% | 0% | 0.00 | 9.09 | 1.2% | -20pp (task_interrupt) | -2.63 |
| 序贯：连续学习修正 | **49.1%** | 45.5% | 4.53 | 9.48 | 31.5% | 0% | 0.00 | 9.48 | 6.7% | 0pp | -2.00 (dynamic_mix) |
| 序贯：纯学习价值 | 18.8% | 10.9% | 0.88 | 16.81 | 16.4% | **66.0%** | 10.35 | 16.81 | 71.6% | -100pp (open_objective) | -18.13 |
| 序贯：periodic_2 | **49.1%** | 45.5% | **4.58** | 9.58 | 30.3% | 0% | 0.00 | 5.01 | 2.8% | 0pp | -1.75 (dynamic_mix) |
| 序贯：periodic_3 | 47.3% | 46.1% | 4.38 | 9.53 | 32.7% | 0% | 0.00 | 3.42 | 3.0% | -20pp (save_gun) | -2.01 (save_gun) |
| 序贯：key_event | **49.1%** | 45.5% | 4.55 | 9.56 | 30.9% | 0% | 0.00 | 4.23 | 5.8% | 0pp | -2.03 (dynamic_mix) |
| 序贯：key_event_fallback | **49.1%** | 47.3% | 4.50 | 9.52 | 30.9% | 0% | 0.00 | 4.16 | 1.4% | 0pp | -1.77 (dynamic_mix) |
| 序贯：fallback（验证校准） | **49.1%** | 47.3% | 4.51 | 9.50 | 30.9% | 0% | 0.00 | 9.50 | 1.5% | 0pp | -1.75 (dynamic_mix) |

- **模型间一致性**：序贯组 3 个种子在连续/周期/key_event/fallback 下成功率均为
  49.1%（periodic_3 47.3%），平均回报 4.28–4.88；单步组各模式 40.0–41.8%、
  回报 2.48–2.73，均不优于规则。连续纯学习（无规则加权）在两组仍分别有
  76.6%/66.0% hold 率、最长 hold 9.85/10.35 步，成功率降到 15.8%/18.8%。
- **分场景**（序贯组 vs 规则，成功率/回报）：
  - `task_interrupt`：规则 20.0% / 0.68（死亡 80%）→ 序贯模型各低频/连续修正
    100% / 21.18（死亡 0%）；单步模型连续修正 0% / -1.93，periodic_3/key_event
    仍 20% / 0.68。序贯模型在 `task_interrupt` 第 1 步学习到提前 `engage`
    （预测优势 +6.24~+6.38），避免了规则接管 objective 后被中断击杀。
  - `save_gun`：规则 80% / 3.96 → 序贯连续/key_event/fallback 80% / 3.96–4.07，
    periodic_3 60% / 1.96（退化 -20pp/-2.0）；单步组同样。
  - `dynamic_mix`（自然随机）：规则 40% / 9.36 → 序贯连续 40% / 7.48、periodic_2
    40% / 8.55、periodic_3 40% / 8.43、key_event 40% / 8.15、key_event_fallback
    40% / 8.24、fallback 40% / 8.23（成功率持平，回报 -0.81~-1.88）；单步组
    40% / 9.36–9.38 持平。
  - `default`（自然随机）：全部方案 20% 成功；序贯回报 -0.88~-0.94 vs 规则 -1.01
    （+0.06~+0.12），单步 -1.01 持平。
  - `intel_change`（未见场景）：所有方案任务成功率 0%、回报约 -8.53~-8.54，无增益
    也无退化；`hidden_report` 所有方案任务成功率 0%（任务目标改为到达 8 m 外报点后
    规则/模型均未做到），序贯连续回报 -10.06 略好于规则 -11.30。
  - `open_objective`/`engage_dilemma`/`support_fight` 所有方案保持 100% 成功；
    `retreat_low_health`/`reload_window` 规则与模型均 0%（受控场景原有天花板）。

### 3.4 离线决策遗憾（测试 120 个中间状态）

| 方案 | policy-cont 均值遗憾 / top-choice | rule-cont 均值遗憾 / top-choice | 改选率（policy / rule） |
| --- | --- | --- | --- |
| 原始规则 | 1.49 / 69.2% | 2.41 / 65.8% | 0% / 0% |
| 修正规则 | 1.30 / 75.8% | 1.12 / 81.7% | 31.7% / 31.7% |
| 单步：network_value | 0.97 / 64.7% | 1.93 / 63.6% | 83.1% / 83.1% |
| 单步：rule_plus_learning | 1.17 / 72.5% | 2.20 / 70.8% | 21.7% / 21.7% |
| 单步：fallback | 1.20 / 71.4% | 2.22 / 69.7% | 11.1% / 11.1% |
| 序贯：network_value | 0.98 / 73.6% | 1.16 / 75.0% | 65.0% / 65.0% |
| 序贯：rule_plus_learning | **1.04 / 75.8%** | 1.33 / 78.3% | 31.4% / 31.4% |
| 序贯：fallback | 1.29 / 70.8% | 2.02 / 69.5% | 9.4% / 9.4% |

序贯模型在两个口径下的离线遗憾均明显低于规则（policy-cont 1.49→1.04，rule-cont
2.41→1.33），且优于单步模型；序贯纯网络 policy-cont 遗憾最低（0.98）但在线连续
纯网络仍塌缩到 hold。验证集离线扫描同样显示 margin 0–0.5 的序贯 fallback 有更低
遗憾与更高成功，测试集只使用验证集选中的 margin。

### 3.5 判定（按 2026-12-18 用户更正）

- **序贯学习解决的是“连续决策不稳定”，不是证明神经网络具有不可替代价值。**
  序贯历史模型在未见地图 `arena_d` + 全部 11 场景（含未见 `intel_change`）的
  3 个独立种子上，`periodic_2` / `key_event` / `key_event_fallback` / `fallback`
  成功率均为 **49.1%**（规则 41.8%），平均回报 4.50–4.58（规则 2.73），死亡率
  30.3–30.9%（规则 38.2%），最差场景成功率 Δ 均为 **0pp**；`key_event` 触发
  4.23 步/回合（连续修正 9.48 步/回合），`key_event_fallback` 实际改选步比例
  仅 1.4%。连续纯学习（无规则分数保护）仍塌缩到 66–77% hold、成功率 15.8–18.8%，
  但序贯连续修正（规则主导 + 学习修正）本身已不再塌缩；低频介入在保持同样
  成功率的同时把网络实际改选比例压到 1.4–5.8%。
- **相对修正规则没有不可替代性**：修正规则已达 49.1% 成功率 / 4.16 回报，
  序贯低频介入成功率相同，仅回报略高（+0.34~+0.42）且自然随机场景无明显优势：
  `dynamic_mix` 成功率持平且回报下降，`default` 仅回报 +0.06~+0.12，未见
  `intel_change` 仍 0%，`hidden_report` 仍 0%，`save_gun` 在 periodic_3 退化
  -20pp；增益集中在受控 `task_interrupt`（规则 20%→序贯 100%），而手写修正
  规则在该场景同样 100%。单步模型组（48 维、rule-cont 目标）在相同测试上
  40.0–41.8% / 回报 2.48–2.80，基本等同规则。
- **决定：冻结 R63，暂停个人行为网络扩展。** 保留默认关闭的序贯小型模型与
  低频介入记录作为实验资产；不再追加个人行为网络的数据、参数或训练步数，
  **不集成正式 AI、不改默认配置、不重新导出试玩包、不做大规模 PPO/不扩量**。
  按用户裁定转入 **R64-A 注意力与观察行为**：先建立规则基线和观察行为评估环境
  （有限感知注意力、移动中观察方向、记忆时效、连续自然视角运动、观察习惯/性格），
  评价同时看任务表现与“自然、可信对手”表现，再决定是否值得引入神经网络。

## 4. 测试与证据

- Godot 环境契约：`tools/authoring/test_behavior_env.gd` **66 checks** 0 失败
  （原 42 + 历史特征/任务成功标准/任务奖励/task_mode 向后兼容/中途回放 24 项）。
- Python 选择集：`pytest tools/tests/test_behavior_value.py tools/tests/test_r63c_tools.py
  tools/tests/test_behavior_env.py tools/tests/test_rl_quality.py tools/tests/test_move_schema.py
  tools/tests/test_movement_env.py tools/tests/test_real_map_env.py -q` →
  **32 passed**；tooling gate：`py -X utf8 tools/run_python_test_suites.py --gate tooling`
  → `PYTHON_SUITES_OK gate=tooling files=32 cases=171`。
- 16 个 Godot 测试场景全部 PASS（LevelDataLoader、WeaponSystem、Graybox、HitFeedback、
  TacticalBot、TacticalBomb、MatchLifecycle、CombatEvents、Gatehouse、MainStateFlow、
  AudioAsset、C4Device、PerformanceBudget、SourceProbe、SourceReflection、
  ClassicMovement）；ruff check/format 与 `git diff --check` 通过。
- 重型运行均持跨窗口锁；P0/P1/P2 进程 exit=0、无残留 `behavior_env_server`；日志
  无 `SCRIPT ERROR`。P0 203.6 s；P1 774.5/165.0/366.2 s；P2 训练 6 模型约 25 s，
  验证集校准 201 s，最终测试 619 s。
- 证据：`D:\AgentGamePipeline\evidence\r63c\`：
  - `p0/sequential_gap.json`、`console_p0.log`
  - `p1/train_seq_counterfactual.json`、`val_seq_counterfactual.json`、
    `test_seq_counterfactual.json`、`console_{train,val,test}.log`
  - `p2/value_r63c_{single,seq}_s{0,1,2}.json`、`summary_*.json`、
    `calibration.json`、`eval_test.json`、`analysis.json`、`console_*.log`

## 5. 限制与下一步

- 仍是有限非完整对局片段（单机器人+单敌人、简化掩体竞技场、无完整经济/C4/多智能体）；
  `dynamic_mix` 为随机组合片段，不等同真实比赛分布；`task_mode="scenario"` 对 4 个
  行为任务场景调整了敌方压力以保证任务可达成，结论需在完整对局中复核。
- 模型仍为小型监督/序贯价值基线，不做大规模 PPO；只有序贯价值学习在自然随机与
  陌生场景取得稳定收益，才考虑有限 PPO 微调；否则按路线调整暂停个人行为网络，
  转向注意力或团队策略研究。本批不集成正式 AI、不改默认配置、不重新导出。
