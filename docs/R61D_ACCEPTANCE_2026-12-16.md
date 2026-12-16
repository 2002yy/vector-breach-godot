# R61-D：三图多种子验收、玩家 AI 配置入口与启用资格（2026-12-16）

基线：main `c6cfcb3`（R61-B/C 与 R62-A 已合并）。本批不等待学习型 AI 研发；
R62-B 作为独立 PR 并行推进。默认仍为经典 AI（`team_brain_enabled=false`、
`bot_decision_enabled=false`）+ 普通难度 + 无性格；不改变血量、伤害、移动物理、
视野/合法感知规则、拆弹时间边界或 P2 缓存逻辑。

## 0. 结论摘要

1. **修复一个真实难度缺陷**：`CombatSandbox._build_spawn_records()` 曾给
   `combatTargets`（经典图的防守方/敌方模板）注入合成的 `aiReactionTime=0.34`，
   会覆盖 `GameState.bot_difficulty` 的反应时间，使困难/简单只对一侧部分生效。
   现仅当关卡记录显式含 `aiReactionTime` 时才写入；34 场自然比赛中所有存活
   bot 的实际 `reaction_time` 与 profile 参数偏差 **0**（修复前无法保证）。
2. **三图多种子有限自然比赛验收完成**：Inferno / Mirage / Dustline × seed 1,2 ×
   4 组 AI 开关（classic / TeamBrain / BotDecision / both），另有难度与性格自然组，
   共 **34 回合**（每个单元 1 回合，均有真实导出探针报告与运行收据）。
   全部退出码 0、无 `SCRIPT ERROR`、真实执行失败 **0**、受阻重复周期总数 9
   （Mirage team_brain 7、Inferno classic 2），帧时间保持 P2 后区间。
3. **玩家配置入口落地**：设置面板新增 AI 模式（经典 AI / 团队脑 / 效用决策 /
   团队脑+效用决策）、AI 难度（简单/普通/困难）、AI 性格（关闭/固定三性格/
   混合阵容），写入 `user://settings.cfg` 的 `[ai]` 段并在启动/更改时同步到
   `GameState`；非法值安全回退到默认。默认仍为经典 AI，新 AI 为显式可选模式。
4. **启用资格裁定**：三种新 AI 组合均**技术上可启用为可选模式**（无安全、规则、
   脚本或性能阻塞）；当前有限自然样本不足以支持把任一组合设为默认，因此下一次
   试玩包候选保持经典 AI 默认、新 AI 入口可选。TeamBrain 单独与 BotDecision
   单独均有行为差异与混合结果；两者同开在本轮 6 个矩阵回合中 5 回合完成安放
   （其余组合 2–3/6），需更多回合/平衡样本再讨论默认启用。

## 1. 代码与配置改动

- `scripts/combat/CombatSandbox.gd`：不再为缺省 `aiReactionTime` 的
  `combatTargets` 合成默认反应时间；显式字段仍优先（保持原有记录覆盖约定）。
- `scripts/autoload/UserSettings.gd`：新增 `ai_mode`、`bot_difficulty`、
  `bot_personality_mode`、`bot_personality`，带白名单校验与 `[ai]` 持久化；
  `apply_bot_settings_to_game_state()` 在启动和设置变化时同步 `GameState`。
  经典模式关闭两个实验开关；三个新 AI 模式分别设置 `team_brain_enabled` /
  `team_brain_t_enabled` / `team_brain_ct_enabled` / `bot_decision_enabled`。
- `scripts/ui/StartMenu.gd`：设置面板新增 `AiMode`、`BotDifficulty`、
  `BotPersonality` 控件及说明；混合阵容由 `BotProfile` 按对局种子与
  actor key 确定性分配性格。设置提示更改在下一回合/下一场生效（与友伤提示一致）。
- `scripts/Main.gd`：`_on_settings_changed()` 应用设置后同步 AI 开关到 GameState。
- `tools/authoring/probe_ai_perf.gd`：每回合记录真实 `ai_shot` 战斗统计
  （shots / hitting_shots / hits / damage / kills / headshots / by_team /
  by_shooter）、每 bot 实际生效的 profile 数值和战斗统计；安放标记按爆炸/拆除
  原因修正；保留 P2 的帧时间、查询计数与模块计时。
- `tools/authoring/probe_bot_profile.gd`：难度决斗记录命中/伤害/爆头/击杀，
  并新增真实伤害致死决斗（不重置目标血量，记录击杀耗时与命中率）。
- `tools/ai/run_r61d_acceptance.py`、`tools/ai/analyze_r61d.py`：可复现地通过
  `run_probe.py`（重型锁）运行 34 回合矩阵并汇总 `summary.json`。

## 2. 受控难度战斗表现

证据：`D:\AgentGamePipeline\evidence\r61d\controlled.json`（`probe_bot_profile.gd`，
同一移动靶、固定 RNG、每档 2 次）。

| 难度 | 反应/瞄准获取 | 首枪延迟 | 长决斗射击/命中 | 致死决斗击杀耗时（2 次） | 平均 | 伤害/击杀 |
| --- | --- | ---: | --- | --- | ---: | --- |
| easy | 0.55 / 0.48 | 0.700 s | 8/8、7/7（命中率 100%） | 2.767、3.650 s | **3.209 s** | 108 / 1 |
| normal | 0.34 / 0.30 | 0.583 s | 8/8、10/10（100%） | 2.650、2.750 s | **2.700 s** | 108 / 1 |
| hard | 0.22 / 0.20 | 0.483 s | 13/13、10/10（100%） | 2.667、1.667 s | **2.167 s** | 118 / 1 |

- 首枪延迟差保持 217 ms（easy−hard）。
- 开放场地固定移动靶中三档命中率都饱和到 100%，射击次数/击杀耗时/伤害
  更能反映实际差异；致死决斗 2 次样本方差明显，只能说明方向一致，不作平衡结论。
- 性格支援任务与决策矩阵仍与 R61G 一致：assault/cautious → objective，
  cooperative → support；武器偏好购买独立生效。

## 3. 三图多种子自然比赛矩阵

证据目录：`D:\AgentGamePipeline\evidence\r61d\`（34 份 `*.json`、
`summary.json`、`matrix.out.log`、运行收据 `*-run.json`）。
自然探针：真实 Main 场景 + 经典 5v5 地图，玩家在 CT 且静止，种子 1/2，
每组 1 回合；探针运行前设置 GameState，新 AI 组仅在本次验收打开。

### 3.1 启用资格矩阵（normal、无性格、seed 1+2，共 24 回合）

| 组 | 回合 | T/CT 胜 | 结果原因 | 安放完成 | 平均命中率 | 真实失败 | 受阻重复 |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: |
| classic | 6 | 4 / 2 | 爆炸 2、淘汰 2、时间 2 | 2/6 | 81.8% | 0 | 2 |
| TeamBrain | 6 | 3 / 3 | 爆炸 3、时间 3 | 3/6 | 71.8% | 0 | 7 |
| BotDecision | 6 | 3 / 3 | 爆炸 2、淘汰 1、时间 3 | 2/6 | 96.4% | 0 | 0 |
| 两者同开 | 6 | 5 / 1 | 爆炸 5、时间 1 | 5/6 | 81.5% | 0 | 0 |

分地图安放完成（classic / TeamBrain / BotDecision / both）：

| 地图 | classic | TeamBrain | BotDecision | both |
| --- | --- | --- | --- | --- |
| Inferno | 2/2 | 0/2 | 0/2 | 1/2 |
| Mirage | 0/2 | 1/2 | 0/2 | 2/2 |
| Dustline | 0/2（淘汰胜） | 2/2 | 2/2 | 2/2 |

- 均为单回合/单元，且玩家方为静止本地玩家，T 方 5 AI 对 CT 4 AI + 玩家，
  不能据此宣称胜率或平衡结论。只用于判断功能正确性、可运行性与相对行为。
- BotDecision 单独命中率高但接战少、安放完成低；TeamBrain 在 Mirage 出现
  7 次受阻重复周期（仍无真实执行失败）；两者同开在 6 回合中 5 次完成安放，
  是唯一在三个地图都至少出现一次安放的组合，但样本仍不足设默认。
- 所有矩阵回合的 `reaction_time`/`aim_acquisition_time` 等实际应用值与
  profile 参数一致（`profile_mismatches=0`），确认修复后难度对双方生效。

### 3.2 难度自然补充（三图 seed 1，both 开关，easy/hard）

| 难度 | 回合 | 结果 | 总射击 | 命中率 | 伤害 | 击杀 | 帧 P95 | 真实失败 |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| easy | 3 | 3× T 爆炸 | 186 | 73.1% | 1740 | 10 | 4.045 ms | 0 |
| hard | 3 | 3× T 爆炸 | 183 | 77.6% | 1857 | 13 | 3.833 ms | 0 |

单回合/图，差异只作方向记录，不作强度结论；受控致死决斗见 §2。

### 3.3 性格行为差异（Inferno seed 1，both 开关，normal）

| 性格 | 结果 | 命中率 | 射击次数 | 伤害/击杀 | 真实失败 |
| --- | --- | ---: | ---: | --- | ---: |
| assault（固定） | T 爆炸 | 78.7% | 47 | 492 / 3 | 0 |
| cautious（固定） | T 爆炸 | 84.5% | 58 | 588 / 4 | 0 |
| cooperative（固定） | T 爆炸 | 68.3% | 63 | 516 / 3 | 0 |
| mixed（混合阵容） | T 淘汰 | 94.9% | 59 | 708 / 5 | 0 |

性格的受控行为差异（支援任务接受/拒绝、决策分数、驻留切换）仍由
`controlled.json` 证明；自然组只记录行为与结果观察，单回合不作平衡结论。

## 4. P2 性能基线核对

34 回合汇总（`summary.json`）：

- 帧时间：mean **2.449 ms**、P95 **3.937 ms**、P99 **9.117 ms**；单回合最大
  P95 **6.895 ms**。矩阵四组平均 P95 分别 classic 4.009 / TeamBrain 4.027 /
  BotDecision 3.540 / both 4.093 ms，均未超出 P2 之后的低耗时区间。
- 查询计数：每回合平均路径查询 **2486.8**（矩阵 752.5–3417.8）、
  `find_link` 等价链接查询 36,174.7、地图语义探针 3027.5；没有新增高频
  路径查询或 tick 内 profile 计算。
- 本批未改 P2 的分频、`_c4_recovery_cost` 缓存/拆弹边界；`TacticalBombTests`
  29 项通过，`TacticalBotTests` 55 项、`MainStateFlowTests` 53 项、
  `MatchLifecycleTests` 13 项、`GatehouseMatchIntegrationTests` 6 项、
  `ClassicMovementTests`、`test_bot_decision` 35、`test_task_executor` 36 通过。
- 运行资源：经典图单回合私有内存峰值约 3.1 GB；全部通过跨窗口重型锁运行。

## 5. 启用资格裁定

- **TeamBrain：技术上可启用（可选实验模式）**。无脚本/规则/性能阻塞；
  但本轮 Inferno 单独 0/2 安放、Mirage 出现 7 次受阻重复周期，默认启用风险
  未被排除。下一次候选保留为玩家可选模式，不默认开启。
- **BotDecision：技术上可启用（可选实验模式）**。真实失败 0、查询最低、
  受控行为差异成立；但自然样本中接战少（射击 335）、安放 2/6，需更大样本
  验证任务完成。下一次候选保留为可选模式，不默认开启。
- **TeamBrain + BotDecision：技术上可启用（可选实验模式），本轮有限矩阵中
  相对最稳**（6 回合 5 次安放、真实失败 0、受阻重复 0）。仍只有每单元 1 回合
  且存在玩家/阵营不对称，故不据此改变默认；建议作为玩家配置入口的推荐新 AI
  组合，并在后续更大回合数/平衡样本验收后再决定是否默认。
- **经典 AI**：保持默认；下一次正式试玩包候选的默认行为不变。

## 6. 玩家配置入口

设置面板（`StartMenu._create_settings_panel`）中：

| 控件 | 选项 | 持久化/生效 |
| --- | --- | --- |
| AI 模式 | 经典 AI（原有固定行为）/ 新 AI·团队脑 / 新 AI·效用决策 / 新 AI·团队脑+效用决策 | `[ai] mode`，同步四个开关；默认 classic |
| AI 难度 | 简单 / 普通 / 困难 | `[ai] difficulty`，对双方 AI 生效；默认 normal |
| AI 性格 | 关闭 / 固定·突击 / 固定·谨慎 / 固定·协作 / 混合阵容（按种子确定性分配） | `[ai] personality_mode/personality`；默认 off/assault |

- 首次启动/重开：`UserSettings._ready()` 把持久化的 AI 配置同步到 GameState；
  探针/测试在启动后直接设置 GameState 的行为不会被覆盖。
- 对局内更改下一回合或下一场生效；非法值（模式/难度/性格）回退到安全默认。
- `MainStateFlowTests` 新增 `bot_configuration_settings_ui_and_persistence`：
  验证控件数量/默认选择、四种 AI 模式开关映射、难度/性格/混合阵容应用、
  持久化快照与非法值回退。

## 7. 限制与下一步

- 本轮是三图 × 2 种子 × 每单元 1 回合的有限验收，不是平衡或胜率结论；
  下一轮应扩大回合数、覆盖玩家参与/非静止和交换阵营，再讨论默认启用。
- 难度自然样本（每图 1 回合）方差大；受控致死决斗 n=2 方差也大，需更多
  RNG 重复或固定脚本目标再评估。
- 设置面板只做了自动化交互/状态测试，尚未做人眼视觉截图验收；下一次导出
  候选前应补一次菜单视觉检查。
- 正式试玩包候选已于 2026-12-16 以两批合入后的 main `6568b59` 导出到
  `D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate`（见 §8）；
  桌面入口未切换，`activation_allowed=false`，完整支持载荷/人工画面与真实
  EXE 验收仍待发布切片。

## 8. 下一次试玩包候选（2026-12-16 导出）

- 源码基线：`6568b5975e307c9e059ef8cb587d3454c7f7c578`（R61-D #185 + R62-B
  #186 均已合入 main）。
- 候选目录：`D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate\candidate`。
- 导出收据：`export-receipt.json`（`activation_allowed=false`、`resumed=false`）；
  证据副本 `D:\AgentGamePipeline\evidence\r61d\release\`（`export-receipt.json`、
  `acceptance.json`、`export-start.json`、`export.log`）。
- 产物：

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `VectorBreach.exe` | 109,071,360 | `2b9f079a843397d8b441b762173dc5278c658e949ab7d8a0882696387e8780bd` |
| `VectorBreach.pck` | 3,620,068,050 | `bb77e930158cabc279a43f3a0cebec174607fe546347257e9e4c8c5dff5fa729` |
| `VectorBreach-radar.pck` | 1,634,192 | `c748845dd82e02e701ed18644c94a4add01480cfd0ab6e82f612dcdbc4463b98` |

- 导出步骤 0–6 全部 exit 0：主 PCK/EXE、雷达原始包、布局描述/侧车、shipped
  收据重建、侧车挂载 `SHIPPED_RADAR_READY slices=26`、出厂包验收
  `PACKAGE_ACCEPTANCE_OK maps=3`（Inferno 891 组/4801 实例、Mirage 511/2396、
  Dustline 503/1571，derived radar 9/9/8，AI 默认移动值全为正）。
- 候选默认仍为经典 AI + 普通难度 + 无性格；设置面板已提供三种新 AI 组合与
  难度/性格/混合阵容入口。未切换桌面入口，未做人工画面验收、完整支持载荷
  元数据与真实 EXE 交互验收，`activation_allowed=false`。
