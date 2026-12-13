# R59-C：T/CT 独立开关的整场筛查（2026-12-13）

这不是最终验收，而是按“先少量高区分力场景筛查”的要求做的 A/B/C/D 筛查：
用独立开关判断变化来自 T 方还是 CT 方，再决定是否扩到三图多种子整场。

## 1. 方法

- 地图：Inferno、Mirage、Dustline（各 1 个种子，种子 1）；
- 每组 2 个真实回合，人类玩家静止在 CT；
- `team_brain_enabled` 总开关 + `team_brain_t_enabled` / `team_brain_ct_enabled` 分侧开关；
- 探针 `tools/authoring/probe_match_rounds.gd` 按回合记录胜负、原因、安放点、计划版本/原因、
  支援任务次数、是否出现拆包；
- 证据：`D:\AgentGamePipeline\evidence\r59c-matrix\{inferno,mirage,dustline}-{A,B,C,D}.json`。

| 组 | T 方 | CT 方 |
| --- | --- | --- |
| A | 旧 | 旧 |
| B | 新 | 旧 |
| C | 旧 | 新 |
| D | 新 | 新 |

## 2. 结果（24 回合）

| 地图 | 组 | 回合 1 | 回合 2 | 安放 | 支援 |
| --- | --- | --- | --- | --- | ---: |
| Inferno | A | CT TIME | CT TIME | 无 | 0 |
| Inferno | B | CT TIME | **T 胜 BOMB EXPLODED** | B | 3 / 1 |
| Inferno | C | CT TIME | CT TIME | 无 | 0 |
| Inferno | D | CT TIME | **T 胜 BOMB EXPLODED** | B | 3 / 1 |
| Mirage | A | CT TIME | CT TIME | 无 | 0 |
| Mirage | B | CT TIME | CT TIME | 无 | 2 / 2 |
| Mirage | C | CT TIME | CT TIME | 无 | 3 / 1 |
| Mirage | D | CT TIME | CT TIME | 无 | 3 / 3 |
| Dustline | A | T ELIMINATION | T ELIMINATION | 无 | 0 |
| Dustline | B | **T BOMB EXPLODED** | **T BOMB EXPLODED** | B | 2 / 2 |
| Dustline | C | T ELIMINATION | T ELIMINATION | 无 | 1 / 1 |
| Dustline | D | **T BOMB EXPLODED** | **T BOMB EXPLODED** | B | 2 / 1 |

## 3. 能说的与不能说的

### 能说的

- **T 新 AI 让“安放”成为常规结果**：B/D 共 12 个回合里 6 次完成安放（Dustline 4/4、Inferno 2/4、
  Mirage 0/4）；旧 T 的 12 个回合 **0 次安放**。
- **胜负路径改变**：Dustline 上旧 T 靠全歼 CT 取胜，新 T 改为安放后爆炸取胜；Inferno 上旧 T
  两次都是 CT TIME，新 T 在第 2 回合翻成 T 胜。
- **支援机制在真实比赛里触发**：T 支援每回合 1–3 次，未超过每回合 3 次上限；CT 支援在 Mirage
  C/D 与 Dustline C 触发（1–3 次）。
- 24 回合没有一次拆包；计划版本单回合最多 7，没有逐帧重规划或无限支援循环。

### 不能说的

- 不能说“新 AI 整体更强”：每组 2 回合、1 个种子；Dustline 旧 T 本来也全胜，只是路径不同。
- 不能归因 CT 策略：CT 新 AI 只在部分回合触发支援，没有改变任何回合结果。
- 不能当整场验收：没有换边、经济、多回合连续性与拆包成功样本。

## 4. 本批同时修正的支援问题

- T 方复用同一套临时支援：携弹者永不被征用，站点至少留 1 人，10 s 冷却；
- 每回合最多 3 次支援任务，避免长交火无限“支援—到期—再支援”；
- 支援到期/取消后恢复原战略任务，不产生第二套决策权威。

## 5. 下一步（扩到可放行）

1. 三图 × 2 种子 × 至少 3 回合，A/B/C/D 四组；
2. 记录换边后的经济、安放/拆包与连续回合稳定性；
3. 若 T 侧差异仍只在个别回合出现，扩到整场（13 回合）再判断；
4. 通过后才讨论默认开启；未通过则保持默认关闭，先交付已验收的静态合批、雷达与 R59-A/B 成果。
