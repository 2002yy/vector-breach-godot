# R61-C/P0 收尾：任务抖动与不可达诊断（2026-12-15）

限定诊断：both 组的 `unreachable` 与高切换到底来自哪里；不扩大比赛矩阵，
不调视角扫描参数，不推进难度/性格。

## 1. 改动

| 文件 | 改动 |
| --- | --- |
| `scripts/ai/TeamPlan.gd` | 转点必须同时拿到当前点与新点的 carrier travel；缺当前点数据不再被当成"已确认不可达"，直接不转点 |
| `scripts/ai/TacticalBotBrain.gd` | `plan_stale` 单独计入 `_plan_stale_count`，不再混入 `_execution_failures`；保留 `_last_execution_result` 供诊断读取；路径为空时记录原因 |
| `scripts/ai/BotNavigationState.gd` / `BotNavigationModel.gd` | `last_unreachable_reason`：`invalid_node` / `start_blocked` / `goal_blocked` / `no_route` |
| `tools/authoring/probe_decision_churn.gd` | 新诊断探针：记录每次决策切换（from/to、间隔、理由、task key、执行器/导航状态、血量/弹药）、真实失败与 `plan_stale` |
| `tools/authoring/probe_match_rounds.gd` | 单独汇总 `plan_stale` |

测试：`TacticalBotTests` 48 PASS（新增"当前点 travel 缺失不算不可达"断言）。

## 2. 诊断结果

Inferno seed 1，2 回合，both 组；证据 `D:\AgentGamePipeline\evidence\r61c\`
（`churn.json`、`churn2.json`、`churn3.json`）。

| 运行 | R1 结果 / 切换 / 真实失败 / plan_stale | R2 结果 |
| --- | --- | --- |
| churn | T BOMB / 57 / 4 unreachable + 8 混计 | T BOMB / 35 / 2 + 5 |
| churn2 | CT TIME / 109 / 5 / 7 | T BOMB / 21 / 2 / 7 |
| churn3 | T BOMB / 26 / 4 / 2 | T BOMB / 25 / 2 / 6 |

`plan-stale` 修复后的那次 223 切换/8 unreachable 属于方差；后续三次同条件运行
切换在 21–109 之间，最近两次 both 组都完成安放并 T 胜。

### 2.1 切换性质

- 切换间隔中位数 2–3 s；主要切换对是 `objective↔engage`（可见目标）与
  `objective↔support`（计划支援任务），属于正常行为，不是常驻抖动。
- 短于 1.5 s 的切换集中在真实失败之后：`unreachable` 触发 `avoid_key`，objective 被
  降分/禁用，随后 hold/investigate 与 objective 交替（例如 `objective|-1,-30` 的
  avoid 6–12 s）；`plan_stale` 不再计入失败后，churn3 没有这类成串翻转。

### 2.2 失败分类

- `plan_stale`：计划重建任务（support 开始/到期、目标更新），不是执行失败；已单独统计。
- 真实 `unreachable`：`进攻队员3` 在 live 开始（t=106.8）执行 `objective|38,22`（A 点），
  `path=0`、`detail=no_route`、距离 90.1 m，每回合必现一次。离线加载同一导航图检查
  T 出生点→A 点路径为 425 个节点，说明不是静态图断开，倾向运行期初始导航状态问题，
  待 P1 地图/导航层跟进；该 bot 未参与安放，队伍仍完成目标。
- 暂时受阻：`防守队员5`、`进攻队员2` 在末段出现 `blocked`（`blocked_seconds ≥ 4`、
  `path=0`），属于真实导航受阻，不是目标非法。
- 未出现 `invalid_node`、`start_blocked`、`goal_blocked`。

## 3. 结论与下一步

- 没有持续抖动；223 是一次性方差。真正值得跟进的是 `进攻队员3` 运行期 `no_route`
  与近期末段的 `blocked`，它们归 P1 地图/导航语义处理，不需要继续加决策权重。
- 保留固定肩部扫描，不调参数；难度、性格与 MLMove 继续暂缓。
- 下一步：P1 地图语义（空间开放度、通道/连接、可观察区域、任务区域与停留点），
  并用它驱动 `BotViewControl` 的观察方向选择。
