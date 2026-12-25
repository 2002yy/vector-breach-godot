# R66-B：难度、性格与体验校准采样与判定（2026-12-25）

基线 main `94d659b`（#205 合并后）；分支 `r66b/experience-calibration`。
本切片只做有界完整对局采样、对照与校准判定：不改默认 AI、不改难度/性格参数、
不训练神经网络、不导出试玩包。默认模式选择、真人观感验收与新版试玩包留 R67。

## 1. 方法与矩阵

- 新增 `tools/ai/run_r66b_calibration.py`：串行经 `tools/authoring/run_probe.py`
  （heavy lock/超时清理/内存采样）运行 55 个 `probe_ai_perf.gd` 完整对局单元，
  可恢复跳过已有报告。
- 新增 `tools/ai/analyze_r66b.py`：难度分组与固定种子 bootstrap 95% CI 对比、
  固定/混合性格逐 bot 战斗与支援指标、mixed 分配观测与精确哈希分析。
- 证据：`D:\AgentGamePipeline\evidence\r66b\`（55 个 `ai_perf` 报告及日志、
  `summary.json`、`r66b_analysis.json`）。55/55 exit_code=0、0 行 `SCRIPT ERROR`。
- 矩阵（每格 1 回合完整对局）：
  - 难度：3 图（inferno-classic-local / mirage-classic-local / dustline-depths）×
    seeds 1,2,3 × easy/normal/hard，full（TeamBrain + BotDecision）、mixed 性格，
    共 27 回合（每档 9）。
  - 固定性格：2 图（inferno-classic-local / dustline-depths）× seeds 1,2 × normal，
    full，fixed assault / fixed cautious / fixed cooperative / neutral（off），
    共 16 回合（每组 4 回合、36 个 bot）。
  - BotDecision 关闭对照：3 图 × seeds 1,2 × easy/normal，TeamBrain 开、
    decision off、mixed，共 12 回合（每档 6）。
- **口径限制**：`probe_ai_perf.gd` 选边 CT，本地玩家槽位无输入（观战/待机），
  因此 T 侧 5 个活动 bot 对 CT 4 个 bot + 1 个待机玩家槽。胜者、安放率与绝对
  时长受此不对等影响（本批 52/55 回合 T 胜、52/55 安放），只能用于同口径下的
  相对比较，不能当作 5v5 平衡胜率或真人体验验收。

## 2. 难度对照

### 2.1 BotDecision 开（每档 9 回合）

| 难度 | 安放率 | 胜者 T/CT | 结束后原因 | 时长均值(s) | 每回合射击 | 命中率 | 每回合伤害 | 每回合击杀 |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: |
| easy | 0.889 | 8 / 1 | 爆炸7、淘汰1、时间1 | 161.94 | 59.78 | 0.755 | 556.0 | 4.111 |
| normal | 0.889 | 8 / 1 | 爆炸8、时间1 | 162.24 | 65.78 | 0.753 | 615.67 | 4.778 |
| hard | 0.889 | 8 / 1 | 爆炸8、时间1 | 164.03 | 70.89 | 0.720 | 646.33 | 4.889 |

固定种子 bootstrap（5000 次）差值 95% CI（后者减前者）：

| 对比 | 伤害 | 击杀 | 命中率 | 时长(s) |
| --- | --- | --- | --- | --- |
| easy→normal | +59.7 [-61.7, 191.7] | +0.67 [-0.33, 1.78] | -0.003 [-0.140, 0.138] | +0.29 [-18.3, 19.4] |
| normal→hard | +30.7 [-74.0, 139.3] | +0.11 [-1.00, 1.22] | -0.032 [-0.171, 0.102] | +1.79 [-17.8, 22.5] |
| easy→hard | +90.3 [-24.3, 217.3] | +0.78 [-0.33, 2.00] | -0.035 [-0.187, 0.119] | +2.08 [-17.4, 22.6] |

只有 easy→hard 每回合射击差（+11.1，CI [0.11, 21.56]）刚刚不跨 0；伤害、
击杀、命中率、安放率（三档均 0.889）与时长均无可见分离。均值呈
easy < normal < hard 的微弱单调趋势，但效应量小于回合间方差。

### 2.2 BotDecision 关对照（每档 6 回合）

| 难度 | 安放率 | 胜者 T/CT | 时长均值(s) | 每回合射击 | 命中率 | 每回合伤害 | 每回合击杀 |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: |
| easy | 1.0 | 6 / 0 | 163.12 | 57.17 | 0.770 | 562.0 | 4.167 |
| normal | 1.0 | 6 / 0 | 163.10 | 58.00 | 0.803 | 600.0 | 4.000 |

easy→normal：伤害 +38.0 [-129.5, 179.0]、命中率 +0.033 [-0.159, 0.211]、
击杀 -0.17 [-1.33, 1.00]、时长 -0.03 [-23.4, 23.8]，同样无可见分离。

### 2.3 判定

R66-A 中“hard 伤害/击杀明显更高、easy 与 normal 几乎重合”的结论在 R66-B
更大样本中**只部分复现**：hard 的伤害/击杀均值仍最高，但 normal→hard 的
置信区间跨 0，且命中率不再更高；easy 与 normal 在开启/关闭 BotDecision
两种口径下都没有可检测差异。当前 `BotProfile` 难度参数（反应、瞄准、后坐力、
蹲伏、闪避）在完整对局聚合中只带来温和的 hard 战斗产出上升，未形成稳定的
难度档位体验分离。样本仍有限（每档 9/6 回合）、胜率口径受待机玩家槽影响；
因此**本批不依据这些数据盲调 easy/normal/hard 数值**，避免把采样噪声写成
“校准”。若 R67 真人试玩仍反馈难度档位不明显，下一步应扩大样本或用受控的
单因素探针（固定地图/站位/回合事件）定位参数效应，而不是继续堆叠混合配置。

## 3. 性格对照

### 3.1 固定性格（normal、BotDecision 开、每组 4 回合 / 36 bot）

| 性格 | 每 bot 射击 | 命中率 | 每 bot 伤害 | 每 bot 击杀 | 存活率 | 行为切换/bot（live n） | 决策切换/bot（live n） | support_fight 占比 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| assault | 6.97 | 0.669 | 66.17 | 0.472 | 0.333 | 21.91（n=22） | 3.36（n=22） | 0.009 |
| cautious | 6.33 | 0.702 | 54.33 | 0.361 | 0.361 | 30.74（n=23） | 10.70（n=23） | 0.011 |
| cooperative | 6.42 | 0.680 | 54.17 | 0.361 | 0.361 | 21.83（n=24） | 10.88（n=24） | 0.011 |
| neutral | 6.89 | 0.641 | 57.42 | 0.444 | 0.333 | 20.95（n=21） | 17.43（n=21） | 0.011 |

战斗/存活/支援统计覆盖每组 36 个 bot；切换与任务执行计数只对仍持有 live 快照的 bot 求均值（n=21–24），对局中提前释放的阵亡 bot 在 `probe_ai_perf.gd` 中只有占位零值，已排除，避免把切换次数与存活率混为一谈。

回合计（每回合 9 bot）：assault 595.5 伤害 / 4.25 击杀，cautious 489.0 / 3.25，
cooperative 487.5 / 3.25，neutral 516.8 / 4.0；四组均 4/4 安放且 T 胜。

- 固定性格下 **cooperative 不再表现为“偏被动”**：其射击、伤害、击杀与
  cautious 几乎重合（6.42 vs 6.33、54.17 vs 54.33、0.361 vs 0.361），生存率
  与 cautious 相同；assault 的射击/伤害/击杀最高，命中率略低；neutral 命中率
  最低、live 样本内决策切换最高。四组差异小且仅 4 回合/组，不能宣称显著性格
  效应。
- `support_fight` 占比四组几乎相同（0.009–0.011），没有 cooperative 更常获得
  临时支援任务的证据；但该指标由 TeamBrain 的战术支援触发，并非 BotDecision
  的 utility `support` 选择分布。基础 `support` 指令占比四组也相同
  （0.118–0.126），因为初始 squad 槽位（T 第 2 个 bot）固定拿到 support 指令，
  **不能把该占比当作性格支援倾向的因果指标**。

### 3.2 mixed 中按实际性格分组（normal、9 回合 / 81 bot）

| 实际性格 | bots | 每 bot 射击 | 命中率 | 每 bot 伤害 | 每 bot 击杀 |
| --- | ---: | ---: | ---: | ---: | ---: |
| assault | 39 | 9.54 | 0.737 | 87.85 | 0.744 |
| cautious | 24 | 4.21 | 0.703 | 37.00 | 0.250 |
| cooperative | 18 | 6.61 | 0.824 | 68.17 | 0.444 |

mixed 按实际性格的排序（assault > cooperative > cautious）与固定性格组
（assault > cautious≈cooperative）不一致，且 R66-A 中 cooperative 垫底。
原因是 mixed 里每个性格落在哪些 actor 槽位、种子与地图上并不均衡，按实际
性格汇总会混入槽位/种子/存活时间混杂；**性格因果判断以固定性格组为准**。
R66-A 的“cooperative 偏被动（0.111–0.222 击杀）”来自 9 个 mixed bot 的
小样本与槽位混杂，在 R66-B 固定组中未复现。

### 3.3 判定

不调整 `BotProfile` 性格参数，也不根据 R66-A 的小样本给 cooperative 加战斗
权重。R66-B 证据显示固定组中 cooperative 与 cautious 产出相近、assault 略高，
性格行为可区分但效应温和；若 R67 真人体验需要更鲜明的协作感，应新增按
BotDecision 动作计数的逐 bot 诊断或单独的受控行为探针后再改参数。

## 4. mixed 性格分配复核

- 观测：seeds 1–3 的 27 个唯一 `(seed, actor_key)` 分配为 assault 13 /
  cautious 8 / cooperative 6；每个种子都包含三种性格：
  - seed 1：5 / 3 / 1；seed 2：5 / 2 / 2；seed 3：3 / 3 / 3。
  - 全部 351 条 bot 观测（含 3 图、三档难度与 decision off 重复）为
    assault 177 / cautious 102 / cooperative 72。
- 哈希复算（与 `BotProfile._mixed_personality` 同算法，100 个种子 × 9 槽位
  = 900 bot）：assault 297 / cautious 323 / cooperative 280，整体接近均匀，
  不存在固定偏向 assault 的哈希偏差。
- R66-A 的 30/15/9（54 bot）来自 seeds 1,2 在 3 张地图、3 档难度上重复计数，
  实际只有 18 个唯一 `(seed, actor_key)`（10/5/3），属小样本抽样波动。
- 残余特征：100 个种子中有 5 个（seeds 7,22,39,41,57）的 9 bot 阵容只出现
  两种性格（缺一种），没有单性格阵容；最大性格占比均值 0.481。即当前纯哈希
  mixed 在大多数种子呈 4/3/2 或 3/3/3，少数种子缺一个原型。本批不改分配
  算法：它不是 30/15/9 偏差的根因，且默认 AI 不变；若后续产品要求“每局
  必须三性格齐全”，需要按阵容槽位做确定性均衡（roster-aware），留待单独
  切片评估。

## 5. 判定与后续

- R66-B 不修改任何难度/性格参数、不改默认 AI、不训练神经网络、不导出试玩包；
  更新 `R66B` 工具、单测与 `PROJECT_STATUS.md` 交接。
- 残余限制：每档 9/6 回合的完整对局样本仍小；探针含待机 CT 玩家槽，胜者/
  安放率不作 5v5 平衡结论；support 指标不能完整反映 BotDecision 支援动作；
  mixed 少数种子缺一种性格。
- 下一步：进入 R67 综合验收——默认模式选择（默认仍经典 AI/开关默认状态）、
  真人观感验收与新版试玩包发布评估；是否进一步校准难度/协作由 R67 证据决定。

## 6. 验证

- 采证：55/55 报告 exit_code=0，0 行 `SCRIPT ERROR`；`run_r66b_calibration.py`
  与 `analyze_r66b.py` 在 `D:\AgentGamePipeline\evidence\r66b\` 产出
  `summary.json` 与 `r66b_analysis.json`。
- 新增单测：`tools/tests/test_run_r66b_calibration.py`（矩阵 55 格/名称唯一/
  轴覆盖/探针参数/缓存报告校验：配置、轮数、wall-limit 与格式坏损均判失效）、
  `tools/tests/test_analyze_r66b.py`（哈希对照、bootstrap 对比、性格/支援/混合
  分配、死前 fallback、阵亡占位计数排除出切换均值）。
- tooling gate `files=38 cases=194` 通过；pytest 选择集 16 passed；ruff
  check/format 干净。
- 旧 R66-A/R65-A/R63/R64 证据未重跑，保持历史留档，不冒充本批结果。
