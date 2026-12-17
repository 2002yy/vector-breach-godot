# R63-B：个人行为价值学习与泛化（2026-12-17）

基线：main（含 R63-A #194/#195）；本批默认关闭、不改正式 AI 默认配置、不扩大
模型（保留 5,249 参数 MLP）、不做大规模 PPO、不重新导出试玩包。

## 0. 结论摘要

1. **P0 合并收口**：#194 精确 Head CI 全绿后合并为 main `6741c56`；#195
   同步 main 后重新通过 CI（Tests 9m4s）并合并为 main `36caa49`。R63-B 基线
   为 `36caa49`（含 #194 默认改进局部避让与 legacy 回退，后续继续观察完整
   对局受阻率/性能）。
2. **P1 决策场景扩展**：新增 4 个简化竞技场地图变体（`arena_a` 开放 /
   `arena_b` 双掩体 / `arena_c` 三掩体 / `arena_d` 未见四掩体），补齐
   `support_fight`、`save_gun`、`task_interrupt`、`intel_change` 场景与随机
   组合 `dynamic_mix`；验证训练环境与正式 `BotDecision` 合法候选/上下文、
   `TaskExecutor` 中断与默认模式自保覆盖的一致性。`test_behavior_env.gd`
   契约由 27 增至 **42 checks**；诊断（55 回合）合法候选覆盖 support 21.7%、
   save 9.8%，出现 2–7 个合法候选，情报变化 61 次，TaskExecutor 单回合最多
   2 次中断；受控数据 execution mismatch 0%（默认随机片段 2.2–3.3% 来自
   自保/状态机覆盖，已按规则保留）。
3. **P2 反事实数据扩大**：池 994 个独立状态（训练 576 / 验证 110 / 测试
   308），按“规则失败/低回报优先 + 普通对照”筛选后采集 **960 个状态
   （训练 560 / 验证 100 / 测试 300，共 3,458 条候选记录）**：
   - 地图切分：训练 `arena_a+b`，验证 `arena_c`，测试未见地图 `arena_d`；
   - 场景族：训练不含 `intel_change`/`default`（含 `dynamic_mix`），验证/测试
     含全部 11 族；
   - 同状态候选特征最大差 **0.0**，规则候选 vs 基线规则回报不一致 **0**，
     受控/动态组合实际执行与意图一致率 **100%**（训练），TaskExecutor 中断
     在 task_interrupt 等场景 100% 出现。
4. **P3 价值学习对照（3 独立种子，保持 5,249 参数）**：在未见地图
   `arena_d`、11 场景 ×5 seeds（55 回合/模式/模型）在线测试：
   - 规则 29.1% / 回报 2.79 / 死亡 67.3%；
   - 修正规则 36.4% / 3.84 / 63.6%；
   - 纯学习价值 27.3% / 3.10 / 35.2%（模型间不稳定：38.2%/38.2%/5.5%，
     一个种子塌缩到 hold）；
   - **规则+学习修正 43.6% / 6.00 / 53.3%**；
   - 规则+学习+低置信度回退规则 43.0% / 5.93 / 54.5%；随机 18.2% / 0.15。
   离线决策遗憾（测试 300 状态）从规则 8.79 降到纯学习 2.26、规则+学习
   4.79（top-choice 33.7%→53.7%/63.3%）。但**收益不稳定**：在线增益集中在
   受控 `reload_window`（0→100%）与 `task_interrupt`（规则 0→学习 100%，
   修正规则已 100%）；`hidden_report` 40%→13.3%、未见场景 `intel_change`
   20%→0%（最差场景 -40pp）；自然随机 `default` 持平 20%/回报略 +0.12，
   `dynamic_mix` 成功率 40→46.7% 但回报 9.38→5.65。**按预设门槛，未在自然
   随机与陌生场景取得稳定收益，本批不进入下一阶段正式运行时实验、不集成
   正式 AI、不做大规模 PPO/不扩量/不重新导出**；保留默认关闭的 3 个监督
   基线与 960 状态数据供后续序贯决策/自然分布训练与回退校准研究。

## 1. P1：扩展决策场景与一致性

`BehaviorSelectionEnv.gd` 在 R63-A 基础上：

- 增加 4 个竞技场地图变体（`arena_a` 开放、`arena_b` 双掩体、
  `arena_c` 三掩体、`arena_d` 未见地图四掩体），通过静态碰撞盒切换；`reset`
  可选 `map_id`，`dynamic_mix` 未指定时按 seed 选择地图；observation/info
  记录 `map_id`。
- 增加/补齐合法候选场景：
  - `support_fight`：TeamBrain `choose_supporter` 给出 `support_fight` 计划，
    支援目标与主目标分离，BotDecision `support` 合法且实际移动到支援目标；
  - `save_gun`：低血量 + `economy_mode="eco"` 使 BotDecision `save_gun`
    合法（保存/撤退/交战等存在价值差）；
  - `task_interrupt`：初始无可见威胁执行 objective 任务，推进后威胁进入
    12 m 内使规则切换到 engage/retreat，TaskExecutor 记录 objective 被中断
    （实测 interruptions=1）；
  - `intel_change`：初始只有 objective/hold 合法，step 1 注入合法队友报点
    （或受击情报）后 investigate 合法，验证情报变化改变合法掩码；
  - `dynamic_mix`：动态随机组合（随机血量/弹匣/备弹/敌人可见性/地图/掩体、
    35% 触发 eco+低血量 save、45% 触发 TeamBrain 支援、35% 在 step 1–2
    注入 report/damage 情报事件、隐藏敌人 45% 附初始报点），非固定场景重复。
- 一致性：
  - 环境仍直接调用真实 `TacticalBotBrain.preview_behavior()` →
    `BotDecision.decide()` 的正式上下文/候选/得分；40 维合法特征不含隐藏敌方
    血量/存活；
  - `test_behavior_env.gd` 新增上下文标志断言（support_available、
    save_gun 与正式 BotDecision 合法候选一致）、TaskExecutor 中断断言、
    情报变化掩码断言、地图/动态组合确定性断言，以及默认随机模式下自保覆盖
    断言（受控场景关闭自保覆盖以便动作执行清晰，默认随机保留
    `aiSelfDefenseRange=20`，强制 objective 时实测被自保覆盖为 engage/retreat）；
  - 环境保留 `aiLocalAvoidance="legacy"` 固定移动层变量；P1 运行时改进避让
    已在 #194 单独验证。
- 测试：`test_behavior_env.gd` 契约从 27 增至 42 checks（见 §4）。

## 2. P2：扩大反事实数据（约 1000 独立状态）

`tools/ai/collect_counterfactual_values.py` 扩展为两阶段：

1. **规则筛查**：对池中每个 (map, scenario, seed) 状态运行原始规则，按
   “失败 / 自身死亡 / 回报 ≤ 2.0” 标记为 `priority_loss`，其余为对照；
2. **候选枚举**：按预算优先保留全部 loss 状态并用确定性顺序补充 control
   对照；对每个选中状态枚举所有合法初始候选（同状态重置，执行该候选 1 个
   0.5 s 高层步后规则继续），记录即时/长期回报、相对规则优势，并校验：
   - 候选重置后的初始特征与基线最大差（应 0.0）；
   - 规则候选一次执行 + 规则继续 vs 基线规则的总回报一致性；
   - 实际执行动作与意图动作的一致性（engage 分支缺失 snapshot executed_action
     时回退 decision_action；保留原始字段）；
   - TaskExecutor 任务中断/恢复与状态统计。

**数据集切分**：训练地图 `arena_a+arena_b`、场景族 9 个（不含 `intel_change`
与 `default`，含 `dynamic_mix`）；验证地图 `arena_c`、场景族 11 个（含
`intel_change`/`default`，观察未见族/自然随机）；测试地图 **`arena_d`（未见
地图）**、场景族 11 个。训练/验证/测试 seed 互不重叠。

### 2.1 采集结果与一致性

| 数据集 | 地图 | 场景族 | 池状态 | 选中状态（loss/control） | 候选记录 | 耗时 | feature 差 / 规则回报不一致 | 执行意图一致率 |
| --- | --- | ---: | ---: | --- | ---: | ---: | --- | ---: |
| 训练 `train_counterfactual.json` | arena_a+arena_b | 9 | 576 | 560（425 / 135） | 2,064 | 382.4 s | 0.0 / 0 | 100% |
| 验证 `val_counterfactual.json` | arena_c | 11 | 110 | 100（76 / 24） | 364 | 80.1 s | 0.0 / 0 | 96.7% |
| 测试 `test_counterfactual.json` | arena_d | 11 | 308 | 300（211 / 89） | 1,030 | 219.3 s | 0.0 / 0 | 97.8% |

- 训练覆盖：objective/hold 560/560、engage 351、investigate 206、retreat 136、
  support **88**、save **86**、reload 77（此前 R63-A support/save 为 0）。
  每状态最佳长期动作：engage 196、hold 143、objective 136、retreat 69、
  support 9、save 5、reload 2；跨全部受控场景均存在 `max-min>0.5` 的状态。
- 各动作平均优势（训练，相对规则）：engage +8.34、retreat +7.32、save +6.62、
  hold +1.83、support +0.14、investigate -0.07、objective -1.97、reload -3.95；
  说明筛查确实集中到规则价值损失状态，同时保留普通对照。
- 一致性：同状态候选重置特征最大差 0.0；规则动作候选 + 规则继续与基线规则
  回报不一致 0（最大差 0.0）；受控/动态组合立即执行动作与意图 100% 一致；
  验证/测试 2.2–3.3% 差异来自 `default` 随机片段的自保/状态机覆盖（训练环境
  自有逻辑，保留为真实行为覆盖证据）；规则任务中断出现在 task_interrupt、
  reload_window、hidden_report、support_fight、intel_change、dynamic_mix 等。

证据：`D:\AgentGamePipeline\evidence\r63b\train_counterfactual.json`、
`val_counterfactual.json`、`test_counterfactual.json`、`console_*.log`、
`diagnostics.json`。

## 3. P3：价值学习对照（3 独立训练种子）

保留 5,249 参数 MLP（48→64→32→1；输入 40 维合法特征 + 8 维候选动作
one-hot；目标为候选相对规则的长期优势；每 seed 独立初始化/训练）。比较：

- 原始规则（`BotDecision`）
- 修正后的规则（`improved_rule_scores` 手写启发式，加入 support/save 上下文）
- 纯学习价值（`network_value`）
- 规则 + 学习修正（`rule_plus_learning`，λ=5.0）
- 规则 + 学习修正 + 低置信度回退规则（`rule_plus_fallback`：仅当修正动作与
  规则动作的预测优势差 ≥1.0 且预测优势为正时采用学习修正，否则回退规则）

评估：留出测试地图 `arena_d`、seeds 60000–60004 × 11 场景（55 回合/模式/模型）
的在线完成/生存/击杀/非法动作；并在测试反事实数据集上计算离线决策遗憾值
（相对每状态最佳合法候选）、top-choice 准确率、按场景族收益与最差场景退化。

### 3.1 监督训练（3 seeds，5,249 参数）

| 模型 | train MSE / 均值基线 | train 最佳候选命中 | val MSE / 均值基线 | val 最佳候选命中 |
| --- | --- | ---: | --- | ---: |
| `r63b_value_s0` | 29.37 / 97.36 | 67.3% | 44.69 / 92.65 | 53.0% |
| `r63b_value_s1` | 34.61 / 97.36 | 61.1% | 43.86 / 92.65 | 52.0% |
| `r63b_value_s2` | 29.29 / 97.36 | 65.2% | 41.99 / 92.65 | 55.0% |

### 3.2 在线测试（arena_d 未见地图；11 场景 × seeds 60000–60004 = 55 回合/模式/模型）

| 方案 | 成功率 | 平均回报 | 平均步数 | 自身死亡率 | 击杀率 | 非法动作率 | 最差场景 Δ成功 / Δ回报 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 原始规则 | 29.1% | 2.79 | 5.00 | 67.3% | 18.2% | 0% | — |
| 修正后的规则（启发式） | 36.4% | 3.84 | 4.91 | 63.6% | 25.5% | 0% | — |
| 随机合法 | 18.2% | 0.15 | 6.65 | 70.9% | 12.7% | 0% | — |
| 纯学习价值（3 seed 均值） | 27.3% | 3.10 | 11.65 | 35.2% | 42.4% | 0% | -100pp / -18.13 |
| **规则 + 学习修正（均值）** | **43.6%** | **6.00** | 5.64 | **53.3%** | 33.3% | 0% | -40pp / -7.31 |
| 规则 + 学习 + 低置信回退（均值） | 43.0% | 5.93 | 5.54 | 54.5% | 33.9% | 0% | -40pp / -7.90 |
| 纯学习各 seed | 38.2 / 38.2 / 5.5% | 5.02 / 5.34 / -1.05 | — | — | — | 0% | 种子 s2 塌缩到 hold（369 次） |
| 规则+学习各 seed | 41.8 / 47.3 / 41.8% | 5.66 / 6.78 / 5.57 | — | — | — | 0% | 模型间较稳定，但仍继承场景退化 |

### 3.3 分场景在线结果（规则 / 规则+学习 均值；成功率与回报）

| 场景 | 规则 成功 / 回报 | 规则+学习 成功 / 回报 | 说明 |
| --- | --- | --- | --- |
| open_objective | 100% / 15.47 | 100% / 15.47 | 无差异 |
| engage_dilemma | 100% / 21.18 | 100% / 21.18 | 无差异 |
| retreat_low_health | 0% / -6.57 | 0% / -6.57 | 低血量均失败（覆盖一致） |
| reload_window | 0% / -2.10 | **100% / 21.57** | 受控规则缺口，学习修正有效 |
| hidden_report | 40% / 4.35 | **13.3% / -0.52** | **退化 -26.7pp** |
| support_fight | 0% / -2.72 | 0% / -2.81 | 均失败，无显著差异 |
| save_gun | 0% / -6.57 | 0% / -6.57 | 均失败，无显著差异 |
| task_interrupt | 0% / -1.95 | **100% / 21.18** | 规则被中断；修正规则已 100% |
| intel_change（未见场景） | 20% / 1.23 | **0% / -1.67** | **退化 -20pp** |
| dynamic_mix（自然随机） | 40% / 9.38 | 46.7% / 5.65 | 成功 +6.7pp 但回报 -3.73 |
| default（自然随机） | 20% / -1.01 | 20% / -0.88 | 持平，回报仅 +0.12 |

### 3.4 离线决策遗憾（相对同状态最佳合法候选）

| 模式 | 验证 100 状态 均值遗憾 / top-choice | 测试 300 状态 均值遗憾 / top-choice | 测试成功（反事实候选）/ 相对规则改选率 |
| --- | --- | --- | --- |
| 原始规则 | 8.10 / 40.0% | 8.79 / 33.7% | 29.7% / 0% |
| 修正规则 | 6.09 / 48.0% | 7.16 / 45.3% | 38.3% / 34.0% |
| 纯学习价值（3 seed 均值） | 2.03 / 60.0% | 2.26 / 63.3% | 54.5% / 86.5% |
| 规则+学习（3 seed 均值） | 3.51 / 60.0% | 4.79 / 53.7% | 46.6% / 35.9% |
| 规则+学习+回退（均值） | 3.59 / 59.6% | 4.78 / 53.1% | 46.6% / 33.1% |

- **结论**：离线单步反事实决策上，学习价值显著降低遗憾值（纯学习测试
  8.79→2.26、top-choice 33.7%→63.3%）；但纯学习在线闭环不稳定（s2 塌缩
  到 hold，整体成功率 27.3% 低于规则），规则+学习在线聚合提升到 43.6%/
  回报 6.00 却仍存在最差场景 -40pp、未见 `intel_change` 与 `hidden_report`
  退化、自然随机 `default` 无收益、`dynamic_mix` 回报下降。低置信度回退阈值
  （1.0）没有实质改善最差场景，只把改选率从 35.9% 降到 33.1%。
- 因此**不满足“自然随机场景和陌生场景稳定收益”门槛**：不进入下一阶段
  正式运行时实验、不集成正式 AI、不改默认配置、不重新导出；保留 3 个
  5,249 参数模型与数据集作为后续序贯决策/自然分布训练/回退校准基线。
- 证据：`D:\AgentGamePipeline\evidence\r63b\p3\summary_r63b_value_s*.json`、
  `value_r63b_value_s*.json`、`eval_test.json`、`analysis.json`、
  `offline_regret_val.json`。

## 4. 测试与证据

- `pytest tools/tests/test_behavior_value.py tools/tests/test_behavior_env.py
  tools/tests/test_rl_quality.py tools/tests/test_move_schema.py
  tools/tests/test_movement_env.py tools/tests/test_real_map_env.py -q`：见
  收口记录（`test_behavior_env.gd` **42 checks**，0 失败）。
- Tooling gate：`py -X utf8 tools/run_python_test_suites.py --gate tooling` →
  `PYTHON_SUITES_OK gate=tooling files=31 cases=164`。
- 16 个 Godot 测试场景全部 PASS（含 TacticalBotTests、MainStateFlow 53、
  GatehouseMatchIntegration 6、ClassicMovement）。
- 重型采集/评估均持跨窗口锁；3 个采集进程 exit=0、无残留服务器；最终日志无
  `SCRIPT ERROR`。诊断 `D:\AgentGamePipeline\evidence\r63b\diagnostics.json`
  记录 55 回合规则/旧 BC 策略的候选覆盖、掩码变化 61、TaskExecutor 中断 max2、
  选择/执行不一致率（规则 29.1%、旧 BC 13.3%）、执行时长与奖励分布。

## 5. 限制与下一步

- 本批仍是有限非完整对局片段（单机器人+单敌人脚本场景、无 C4/经济/多智能体
  完整对局）；地图变体为简化掩体竞技场，不是完整经典地图；`dynamic_mix`
  为随机组合片段，不等同真实比赛分布。
- 模型仍为 5,249 参数监督基线，不做大规模 PPO；只有自然随机与未见场景取得
  稳定收益才考虑下一阶段正式运行时实验；本轮不集成正式 AI/不导出。
