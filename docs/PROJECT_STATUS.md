# Vector Breach 当前状态

更新：2026-12-12。此文件为当前实现、优先级和交付状态的权威入口；旧任务文档及历史截图中的“当前版本/尚未实现”只对应当时提交。

空间清理（2026-10-29）：两次清理共删除10个被替代的导出/负测PCK，逻辑合计约13.55GiB；实际空间以清理收据的时间快照为准。原版资产、活动缓存、最新基线与桌面试玩包及所有日志收据保留；历史证据路径中的旧PCK可能需重建。见 [清理与保护核验](REPOSITORY_CLEANUP_2026-10-29.md)。清理后已恢复开发；旧章节中的可用空间为当时快照。

## 当前批：R61 行为基础修正（视角/注意力优先）

R60-C 已关闭（2026-12-14）：Perception / Navigation / Combat 三个职责已抽出，旧 AI 路径
保持默认关闭且行为兼容。四组开关对照（Inferno seed 1，每组 2 回合）：
旧 AI `CT/CT`、TeamBrain `CT/T`（B 点安放）、BotDecision `CT/CT`、
两者同开 `CT/CT`；四组均无 `SCRIPT ERROR`。证据
`D:\AgentGamePipeline\evidence\r60c\`，详见 `R60C_DECOUPLING_2026-12-14.md` §6。

R61 第一切片（#174，`62917eb`）：计划版本变化时按任务键判断，
无关的计划更新不再取消正在执行的任务；both 组 `plan_stale` 26/17 → 10/5、
决策切换 484/28 → 60/19。证据 `D:\AgentGamePipeline\evidence\r61\`，
见 `R61_PLAN_UPDATE_2026-12-14.md`。

R61-A（#175，`c8a80cb`）：LOS 闪烁不再重置反应计时；utility 移动任务遇到可见近敌
进入自保交火但不改任务键；携弹者最后接近段忽略动态枪声绕路。
`TacticalBotTests` 46 PASS。证据 `D:\AgentGamePipeline\evidence\r61a\`，
见 `R61A_ATTACK_COMMITMENT_2026-12-14.md`。

R61-B P0 视角切片（`r61b/view-attention`）：新增 `BotViewControl.gd`，视角与移动分离；
移动时肩部观察（±40°），合法视野/遮挡/反应时间不变。`TacticalBotTests` 48 PASS
（新增视角/移动独立、侧翼敌人只在扫描开启时可见）。自然对照（`r61b/death.json`）
修正了此前判断：两回合无安放不是携弹者被未见角度击杀，而是约剩余 42 秒时计划
`scouted_switch:A`，`objective_target` 从 B 跳到 60.3 m 外的 A，携弹者随后停在 B
点 `investigate`/`hold` 到回合结束。见 `R61B_VIEW_ATTENTION_2026-12-15.md`。

下一步（按修正路线）：先做独立 PR 的 TeamPlan 改点约束（携弹者已接近当前爆点/
到新点路程不划算时不切点），再重跑自然对照；之后 P1 地图语义、P2 决策分频；
难度、性格与神经网络实验暂缓。不重新导出，`team_brain_enabled` 与
`bot_decision_enabled` 仍默认 false。

R61-B 计划改点约束（`r61b/plan-switch`）：`_desired_t_switch()` 读取携弹者
travel，携弹者距当前点 ≤8 s 或到新点加安放余量超过剩余时间时不切点。
`TacticalBotTests` 48 PASS。自然对照：both 组 0/2 → **1/2 安放**（R2 T，B 点爆炸），
仅 TeamBrain 组 1/2 → **2/2 安放**；evidence `D:\AgentGamePipeline\evidence\r61b\`
`plan-switch*.json`，见 `R61B_PLAN_SWITCH_2026-12-15.md`。both 组 R1 仍失败
（`unreachable=8`、切换 223），需单独诊断路线/经济与 utility 避让。
R61-C P0 收尾（`r61c/p0-diagnostics`）：`plan_stale` 从 `_execution_failures` 分离；
路径为空记录原因（invalid_node/start_blocked/goal_blocked/no_route）；TeamPlan 缺当前点
travel 时不转点。新探针 `probe_decision_churn.gd`。三次 both 运行切换 21–109，
中位数间隔 2–3 s，最近两次均 T 安放获胜；`进攻队员3` 在 live 开始时
`objective|38,22` 运行期 `no_route` 每回合一次（离线同图 T→A 为 425 节点，待 P1 跟进），
末段出现真实 `blocked`。证据 `D:\AgentGamePipeline\evidence\r61c\`，见
`R61C_DIAGNOSTICS_2026-12-15.md`。R61-D P1 地图语义（`r61d/map-semantics`）：新增 `BotMapSemantics.gd`（8 向射线 +
导航连接/cover 自动采样，corridor/room/open、宽度、开放度、junction、look_yaw、
cover_near、transitioned，1.5 m 缓存）；`BotViewControl.travel` 按空间类别调整肩部
摆幅，合法情报（受击/听觉/队友报点）把观察中心偏向已知点。`TacticalBotTests` 50 PASS；
自然对照 both 组 2 回合均 T 安放获胜。证据 `D:\AgentGamePipeline\evidence\r61d\`，
见 `R61D_MAP_SEMANTICS_2026-12-15.md`。
R61-E 导航运行期缺陷（`r61e/nav-route`）：每回合固定出现的 `进攻队员3`
`objective|38,22` `no_route` 定位为出生点临时受阻点（`_reselect_blocked_route`
标记的 2 个点）切断唯一通路，并非静态图断开。修复为受阻点导致空路径时先释放
临时受阻点重查一次，仍空才报 unreachable。`TacticalBotTests` 51 PASS；1 回合
both 复测真实失败 0（此前每回合 1 次），T ELIMINATION 获胜。
证据 `D:\AgentGamePipeline\evidence\r61e\route3.json`，见 `R61E_NAV_ROUTE_2026-12-15.md`。
R61-F 地图语义缓存修正（`r61f/semantics-fix`）：缓存键加入 Y 高度分桶（2 m）；
8 向探针排除全部 `combat_actors`、`local_player` 与自身；静态语义改为按 World3D
共享缓存，个人 transition 状态独立。`TacticalBotTests` 52 PASS（新增下层 corridor/
上层 open 分键、第二实例 probe_count=0、动态角色不成墙）。
P2 AI 性能分析与分频调度（`r62/p2-scheduling`，2026-12-16）：新增默认关闭的
`AiProfile` 统计与 `probe_ai_perf.gd`。基线（Inferno seed 1 2 回合 both+decision）
显示 93% brain 耗时来自每次决策重复调用 `_c4_recovery_cost` 全路径（51k 次/回合、
840 万 `find_link`/回合）。修正为仅 CT 拆弹/回防且已安放时计算并按 0.5 s/1 m
缓存；感知 20 Hz、个人决策 10 Hz、执行 60 Hz，确定性相位错峰；受击/计划/可见性/
任务结果事件提前触发决策（0.05 s 冷却）；团队规划 0.5 s + 安放/报告/阵亡事件；
计时保持真实 elapsed；新增临时受阻点封锁/释放/重复周期观测计数器。
对照（同配置）：brain tick 266.6/263.1 s → 20.2/12.4 s（-92%/-95%），帧 P95
116/106 ms → 8.9/8.0 ms，路径查询 43k → 3.2–3.5k，`find_link` 8.3M → 4.1–4.5 万，
两回合均 T BOMB EXPLODED（与基线一致），真实执行失败 0（基线 R2 有 2 次 blocked），
受阻重复周期 0。`TacticalBotTests` 54 PASS（新增分频/相位/事件风暴/真实计时
断言）、`TacticalBombTests` 29、`MainStateFlowTests` 52、`Gatehouse` 6、
`ClassicMovement`、`test_bot_decision` 25、`test_task_executor` 36。
证据 `D:\AgentGamePipeline\evidence\p2\`，见 `P2_AI_SCHEDULING_2026-12-16.md`。
P2 收口，停止基础架构扩张；下一步进入难度/性格与 MLMove 式学习实验（不下载完整
数据集、不部署大模型；保持实验开关和跨窗口锁）。不重新导出，
`team_brain_enabled` 与 `bot_decision_enabled` 仍默认 false。

R61-B/C 统一 BotProfile（`r61g/bot-profile`，2026-12-16）：新增纯函数
`BotProfile.gd`；难度 easy/normal/hard（normal 与基础参数逐项一致），性格
assault/cautious/cooperative（连续 aggression/patience/teamwork，确定性个体差异，
难度/性格解耦），武器偏好独立配置；复用现有反应/瞄准/后坐力/战斗姿态与
BotDecision 效用/驻留参数，不改血量、伤害、移动物理和合法感知。默认仍 neutral，
record 可覆盖，已有显式字段优先。受控实验：难度首枪延迟 0.700/0.583/0.483 s，
性格支援任务 assault/cautious→objective、cooperative→support，武器偏好购买
rifle/smg/smg/sniper 独立生效。Gatehouse 3v3 seed 1 六组单回合均退出 0、无
SCRIPT ERROR/真实失败，帧时间 mean 1.34–1.54 ms、P95 2.42–3.04 ms。
`TacticalBotTests` 55 PASS、`test_bot_decision` 35 checks、`TacticalBombTests` 29、
`MainStateFlowTests` 52、`Gatehouse` 6、`ClassicMovement`、`test_task_executor` 36。
证据 `D:\AgentGamePipeline\evidence\r61g\`，见 `R61G_BOT_PROFILE_2026-12-16.md`。
菜单 UI/三图综合验收与默认启用资格留在 R61-D；R62 MLMove 预研并行。

R62-A MLMove 预研（`r62a/mlmove-research`，2026-12-16）：完成论文/项目/仓库
接口核对：10 玩家 token、4 层单头 transformer encoder（256 维 MLP 嵌入、
0/125/250 ms 时间位置、死亡掩码、仅当前状态）、97 类离散移动输出
（16 方向×3 速度×跳/不跳+停留）、5.4M 参数/21 MB、125 ms 调用缓存后
<0.5 ms/tick 摊销、规则瞄准/开火；CSKnow 123 h/17K 回合/16 Hz。
映射本项目：学习模块只替换移动意图，TeamBrain/TeamPlan/BotDecision/
TaskExecutor/ViewControl/CombatExecutor 与碰撞兜底保留；8 Hz 批量推理接入
P2 调度；最大风险是 CSKnow 全服全知输入必须掩码到合法感知，规则自博弈
蒸馏不可声称类人。本机实测（Ultra 7 255HX、RTX 5060 Laptop GPU、torch
2.12.1+cpu/numpy/onnxruntime）足以做自产轨迹与小模型离线/轻量实验；
未下载完整数据集/模型、未训练、未部署。小实验方案见
`R62A_MLMOVE_RESEARCH_2026-12-16.md`。下一片 R62-B：8 Hz 轨迹 schema
与离线小模型可行性实验（先不闭环/不默认启用）。

R61-D 产品验收（`r61d/acceptance`，2026-12-16）：修复
`CombatSandbox._build_spawn_records()` 给 combatTargets 合成
`aiReactionTime=0.34` 覆盖难度的缺陷；设置面板新增 AI 模式（经典/团队脑/
效用决策/两者同开）、难度（简单/普通/困难）与性格（关闭/三固定/混合阵容）
并持久化到 `UserSettings` `[ai]` 段，默认仍经典 AI + 普通 + 无性格。
三图（Inferno/Mirage/Dustline）× seed 1,2 × 4 组（classic/TeamBrain/
BotDecision/both）24 回合 + 难度 easy/hard 6 回合 + 性格 4 回合，共 34 回合
全部退出 0、无 SCRIPT ERROR、真实执行失败 0、profile 实际应用偏差 0；
安放完成 classic 2/6、TeamBrain 3/6、BotDecision 2/6、both 5/6（单回合/
单元，非胜率结论）；帧 mean 2.449 / P95 3.937 / P99 9.117 ms，路径查询平均
2486.8/回合，未见 P2 回退。裁定三种新 AI 组合均可作为可选模式启用，
但样本不足以设默认，下一试玩包候选保持经典默认、新 AI 可选。受控致死
决斗平均击杀耗时 easy 3.209 / normal 2.700 / hard 2.167 s。证据
`D:\AgentGamePipeline\evidence\r61d\`，见 `R61D_ACCEPTANCE_2026-12-16.md`。
随后以两批合入后的 main `6568b59` 导出下一次试玩包候选：
`D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate\candidate`
（EXE `2b9f079a…`、主 PCK `bb77e930…`/3,620,068,050 B、侧车 `c748845d…`/
1,634,192 B；步骤 0–6 通过、`SHIPPED_RADAR_READY slices=26`、
`PACKAGE_ACCEPTANCE_OK maps=3`；收据 `activation_allowed=false`，未切换桌面
入口，人工画面/完整支持载荷/真实 EXE 验收仍待发布切片；证据
`D:\AgentGamePipeline\evidence\r61d\release\`）。R62-B 独立 PR 并行。

R62-B 学习型移动小实验（`r62b/learned-move`，2026-12-16）：采集 8 Hz 合法感知
轨迹（Gatehouse 3 seed ×3 回合 = 9 回合 / 10,439 条 / ~29.5 MB），严格区分
legal/intent/motion 与审计 oracle，白名单与 oracle 不变性拒绝隐藏敌人泄漏。
按完整 seed 切分（训练 seed1+2 6,919、测试 seed3 3,520）：无参数多数基线
top1 22.16%/top5 71.99%；21,633 参数小 MLP top1 81.82%/top5 96.28%；
80,033 参数较大 MLP top1 84.80%/top5 96.90%；分布 KL 13.77→0.0079；按预设
判据跳过 ≤50 万 Transformer。ONNX Runtime CPU batch10 中位 0.014 ms、与
PyTorch 最大概率差 1.7e-5；GDScript 小模型 batch1/5/10 中位 0.55/2.80/5.58 ms
（p95 5.36/11.16 ms），与 Python 12 用例 top-match 12/12、最大差 3.7e-5。
单机器人闭环（Gatehouse seed1/2 各 2 回合 learned vs rule）：learned 4/4
T ELIMINATION、0 真实失败、每回合 1–4 次安全回退、目标存活 4/4（rule 2/4）；
帧 mean 2.47/P95 5.81/P99 11.17 ms、8 Hz 批量推理 mean 4.45/P95 7.58 ms、
路径查询未见上升；样本仅 4 回合且为规则 AI 蒸馏，不作胜率或类人结论。
学习移动默认关闭、未进 UI/未部署大模型/未下载外部数据集；随 main `6568b59`
进入 20261216 试玩候选但保持默认关闭且不改变默认行为。
证据 `D:\AgentGamePipeline\evidence\r62b\`，见
`R62B_LEARNED_MOVE_EXPERIMENT_2026-12-16.md`。`TacticalBotTests` 56 PASS、
`test_move_schema.py` 3 passed。

20261216 试玩版本发布（`release/20261216-playtest`，2026-12-16）：
完整支持载荷/元数据/导出收据经 `stage_complete_playtest.py` 补齐，并在
`6568b59` 上用 `verify_playtest_candidate.py` 通过 44 文件/26 切片/
`activation_allowed=false` 门闸。真实候选 EXE P0 验收通过：启动、三图
（Inferno/Mirage/Dustline）真实加载与雷达、购买/C4/射击/暂停返回、设置界面
（AI 模式/难度/性格/混合阵容）截图、持久化重启验证、打包运行时实际生效
（full/hard/mixed 下 5 bot reaction 0.22/aim 0.20/混合性格）、Gatehouse 连续
2 回合、死亡观战与 C4 携带状态、0 `SCRIPT ERROR`；证据
`D:\AgentGamePipeline\evidence\r61d\release\acceptance\` 与
`release-acceptance.json`，详见 `RELEASE_PLAYTEST_2026-12-16.md`。
已切换桌面普通/环境入口（旧入口同目录备份）与 `current-playable.json`
（备份 `.bak-20261216T1930`）；旧 20261213 大包按单包策略退役到
`releases\_archive\VectorBreach-playtest-20261213-retired-20261216\`（16 份收据/
日志/说明，删除 5.16GB 二进制，可按 `578cd77` 重建）；`KEEP_LIST.md` 已更新
并备份。默认保持经典 AI，新 AI 可选，学习型移动保持实验关闭；未重新导出主包。
`activation_allowed=false` 工具约束保留，人工验收以 `release_acceptance` 为准。

R62-C 强化学习快速模拟基础设施（`r62c/rl-sim-infra`，2026-12-16）：
P0 实测 headless fixed-fps 60：轻量移动训练环境 3510.9 物理帧/现实秒
（58.5× 模拟、438.9 个 8 Hz 步/秒、快重置 0.73 ms vs 重建 129.13 ms、
峰值 431 MB）；Gatehouse 真实 Main 382.1 帧/秒（6.37×、50.9 步/秒、
回合重开 571.6 ms、1.30 GB）；Inferno 经典图 160.2 帧/秒（2.67×、
21.4 步/秒、加载 14.0 s、重开 11.2 s、3.38 GB）。P1 新增
`MovementTrainingEnv.gd`（真实 TacticalActor 物理/共享 MovementPolicy、
33 动作、8 物理帧/步、合法静态观测、fast/reload reset）、持久 TCP 服务
`movement_env_server.gd` 与 Gymnasium 风格 `movement_env_client.py`。
P2 fast/reload 同 seed/动作观测·奖励·位置最大差 0.0、规则 20 seeds 两模式
100% 到达；未启动多进程并行。P3 首次 PPO（8000 步，CPU torch，无新依赖）：
held-out 40 seeds 规则 97.5%、随机 0%、R62-B 模仿 MLP 零样本 0%、
规则演示 BC warm-start 12.5%、PPO 从零 12.5%、BC warm-start+PPO **35%**
（训练 seed 63%、约 294 步/秒、墙钟 27.2 s）；仍远低于规则 AI，不作超越
或泛化结论。测试 `test_movement_env.py` 1 passed / Godot 19 checks。
证据 `D:\AgentGamePipeline\evidence\r62c\`，见
`R62C_RL_SIM_INFRA_2026-12-16.md`。默认 AI/发布包不变。

R62-D 强化学习质量与规模实验（`r62d/rl-quality`，2026-12-16，基线
`4615b10`）：P0 修正 PPO terminated/truncated 价值 bootstrap（截断
bootstrap 不跨回合传播）、当前训练环境独立拟合观测归一化（2400 步校准）、
合法观测新增 8 方向障碍探测 `obstacle_probes` 使训练特征 94→102 维
（R62-B 94 维接口/fixture 不变）、修正路径效率指标（成功效率/失败计 0/
进度/原地停留分开）、核查 BC 标签与训练/评估动作选择（标签错位 0、不同
于 R62-C 旧证据已保留）。P1 新增课程环境 L0 无障碍 / L1 单障碍 / L2 随机
障碍 / L3 真实 Gatehouse 局部裁剪（默认 r62c 对照不变），39 checks 契约
测试通过；四级规则 20 seeds 全部 100%、随机 0–10%，BC+10k PPO 可学习性
探针验证 95–100%。P2 300k 步 ×3 独立种子 ×（从零/BC warm-start）staged
课程（4 环境）：BC warm-start 10k 验证均值 92.1% vs 从零 12.5%，100k 后
两者均接近规则上限（验证 97.5–100%；最终测试贪心 98.96% vs 99.17%
（规则 100%），随机采样 99.79% vs 100%；规则仍 0 受阻/更高路径效率）。
100k→300k 已平台，按预设判据**不扩到 100 万步**。P3：1/2/4 环境并发步进
325.8/864.3/1769.6 步/现实秒（2.65×/5.43×），4 环境服务器峰值私有内存
约 1.73 GB（约 432 MB/环境）；修复 headless fixed-fps 空闲忙等导致 PPO
更新阶段抢 CPU（反向 51 ms→约 1.6–1.8 ms），P2 采用 4 环境端到端
702–1022 步/秒。测试 `test_movement_env` 39 checks、`pytest` 14 passed、
fast/reload 等价性通过；重型锁串行、无残留、0 `SCRIPT ERROR`。证据
`D:\AgentGamePipeline\evidence\r62d\`，见
`R62D_RL_QUALITY_SCALE_2026-12-16.md`（PR #190 合并 `9f4ba9d`）。默认 AI/
发布包不变。

R62-E 模型规模对照（`r62e/model-scale`，2026-12-16/17，基线 `9f4ba9d`）：
同 R62-D P2 环境/课程/300k 步/奖励/验证·测试种子/超参，仅改 MLP 隐层，
比较小型 96×96（102 维策略 22,401 参数）、中型 256×256（100,641）、大型
512×512（332,321），3 种子 ×（BC warm-start / scratch），共 18 run
（小型复用 R62-D，新跑 12 个 run 全部成功、0 SCRIPT ERROR、无残留）。
早期学习效率：从零 PPO 10k 验证均值小型 12.5% → 中型 66.67% / 大型
55.42%（100k 三者 98.75–100%）；BC 演示拟合 CE 0.664→0.531→0.431、
准确率 72.0%→77.0%→81.4%，BC 10k 验证大型 95.42% / 小型 92.08% / 中型
83.33%。最终 300k 全部平台（最终验证 99.17–99.58%）：最终测试贪心小型
98.96/99.17%、中型 99.59/98.96%、大型 99.17/99.17%（BC/scratch；规则
100%），随机采样 99.59–100%，差异仅 1–3 个测试回合量级，无可靠单调优势；
规则仍 0 受阻/更高路径效率。成本：update 累计小型 26–27 s → 中型 60–61 s
→ 大型 124–125 s（约 4.6–4.8×），大型墙钟约 +22–37%，端到端 666–685
步/秒（小型/中型约 831–911）；策略权重仅 89.6 KB/402.6 KB/1.33 MB，
瓶颈是环境步进与 CPU PPO 更新。结论：该简单移动课程小型已足够，不盲目
扩百万参数；更复杂任务优先从中型验证。测试 pytest 15 passed（参数表核对）
/ Godot 39 checks；证据 `D:\AgentGamePipeline\evidence\r62e\`，见
`R62E_MODEL_SCALE_2026-12-16.md`。正式 AI/发布包不变。

R62-F 真实地图迁移与混合导航（`r62f/real-map-hybrid`，2026-12-16/17，基线
`01197b8`）：P0 新增 `RealMapTrainingEnv.gd`，复用真实地图碰撞（
Gatehouse 真实盒体、经典地图 collision cache/trimesh）、authored 导航图
（Gatehouse routes 39 点/48 边；Inferno 7,619/8,392；Mirage 6,082/6,654；
Dustline 4,046/7,290）与 `TacticalActor` 物理，L4 Gatehouse 多连接区域、
L5 经典局部多楼层、L6 动态障碍+共存角色、L7 完整地图；无表现层 setup
Mirage 0.42 s/106 MB、Dustline 1.49 s/163 MB、Inferno 6.51 s/775 MB；
4 环境混合任务 819.2 步/现实秒、峰值私有内存 2.13 GB（约 532 MB/环境）。
**发现并修复既有 TCP 服务器空闲物理漂移/少帧缺陷**：修复前 idle 0.5 s
漂 7.985 m、服务器每步少 1 帧（150 vs 133 步）；新增高优先级
`FrameNotifier`（`RealMapTrainingEnv` + `MovementTrainingEnv`）并在
process_frame 冻结 actor/companions，修复后 idle 无漂移、直接/服务器规则
路径一致（Gatehouse L4 133 步、Mirage L5 83 步）；历史 R62-C/D/E 服务器
证据保留但记录同源缺陷，未在本批重跑。P1 零样本：规则 9 任务×3 seeds
100% 到达（127 步/16.9 s，效率 0.996）；现有 R62-D/E 纯学习局部仅
18.5–33.3%；hybrid 零样本 96.3–100% 但 219–286 步/效率 0.74–0.85/回退
12.5–23.8%。P2 小型 96×96/中型 256×256 各 3 seed，Gatehouse+Mirage 训练
（L4 Gatehouse、L5/L6/L7 Mirage，BC 3000 步 + PPO 100k，reward-scale
0.01），验证 Gatehouse L5/L6 留出区域、最终留出 Inferno+Dustline：6 run
全部成功（236–265 s、399–424 步/秒、训练成功率 95.2–97.2%）；验证均
100% 到达（规则 92.25 步/效率 0.945；小型 BC 104.2→PPO 100.4、效率
0.879→0.907；中型 BC 96.4→PPO 104.2、0.920→0.898，PPO 增益不稳定）。
最终留出 18 回合/策略：规则 94.4%（仅 Inferno L6 动态 1/3 失败）；
hybrid 零样本均 88.9%（293–317 步/效率 0.59–0.66/回退 32–36%）；训练
hybrid 小型 92.6%（211 步/效率 0.821/回退步 25.5%）、中型 94.4%（225 步/
0.779/20.0%）；纯学习局部训练后仅 25.9–33.3%；**未找到神经网络稳定优于
规则 AI 的具体场景**，动态 L6 是共同短板，学习型不能替代全局寻路。
P3：核对 102 维训练与 94 维运行时差异（运行时缺 obstacle_probes 生产者、
`LearnedMovePolicy` 仅接受 94 维）；102 维模型 GDScript 纯推理 batch1 中位
0.47/2.28 ms（small/medium），ONNX Runtime CPU 单线程约 0.015–0.018 ms，
特征 parity 0.0、logit 差 3–9e-5；端到端 4 任务 GDScript 140/105 步/秒 vs
Python+ONNX 163.6/165.4 步/秒（环境物理 5.5–6.1 ms/步为主瓶颈）。
测试 pytest 16 passed、Godot 39+17 checks、ruff clean；证据
`D:\AgentGamePipeline\evidence\r62f\`（含失败对照 p2_failed_server_toggle、
pre_server_fix），见 `R62F_REAL_MAP_HYBRID_2026-12-16.md`。正式 AI/试玩包
不变；下一优先为动态角色 L6 避让/恢复与受历史服务器缺陷影响对照的重测。

R63-A P2/P3 个人行为价值学习（`r63a/behavior-value`，2026-12-17，基线
`d8431b2`）：`BehaviorSelectionEnv` 增加 5 个受控场景（open_objective/
engage_dilemma/retreat_low_health/reload_window/hidden_report）+ `scenario`
reset（默认向后兼容），固定 `aiLocalAvoidance="legacy"` 隔离 P1 运行时变化，
reset 等待物理帧同步后刷新合法感知并修正新 actor 弹匣被 reset_actor 重置的
问题。P2 诊断（5 seed×6 场景=30 回合）：合法候选覆盖 objective/hold 100%、
engage 36.7%、investigate 33.3%、reload 28.2%、retreat 20.3%、support/save
0%（每决策仅 2–5 个合法候选）；规则“选择 vs 实际执行”不一致 31.1%（BC 策略
15.8%）；连续执行时长中位 4 步、P90 8、max 12；单步回报 mean .884/std 2.675，
回合回报 mean 5.22/std 11.54；规则演示只选 objective/engage/retreat，解释
R62-G BC 策略塌缩 objective。反事实采集（同初始状态各合法候选执行 1 个 0.5 s
高层步后规则继续）：train/val/test seeds 2000–2011/50000–50004/60000–60009
×6 场景 = 72/30/60 初始状态（239/101/198 候选记录），同状态 feature 差 0.0；
受控场景候选价值差明显（engage_dilemma objective -25 vs engage 0；reload_window
objective -2 vs engage +23；hidden_report objective -3 vs hold +19 等）。P3
监督小型 MLP（48→64→32→1，**5,249 参数**）预测反事实优势：train MSE 18.57
vs 94.99 均值基线（最佳候选命中 68.1%），val 58.0 vs 121.8（56.7%）。留出
测试（60 回合）：规则 46.7%/回报 6.15/死亡 53.3%；改进规则手写启发式 41.7%/
4.46；网络价值 46.7%/8.93/死亡 25%；**规则+学习修正（λ=5）58.3%/9.54/死亡
31.7%/击杀 48.3%**；随机 26.7%/1.96；全部非法动作率 0%（验证集规则 53.3%/
7.74 → 规则+学习 63.3%/10.66）。增益主要集中在受控 reload_window（规则 0%→
学习 100%）与低血量死亡下降；默认随机片段测试持平 50%、hidden_report 未
改善、验证默认片段 100%→80%；样本仅 60 回合、单模型/种子，故**暂不做 PPO
微调与正式运行时集成**，保持实验默认关闭与 5,249 参数不扩量；证据
`D:\AgentGamePipeline\evidence\r63a\p2\`、`p3\`，见
`R63A_PERSONAL_BEHAVIOR_VALUE_2026-12-17.md`。pytest 25 passed（含
`test_behavior_env.gd` 27 checks），ruff clean；未改正式 AI/未导出。

R63-B 个人行为价值学习与泛化（`r63b/behavior-generalization`，2026-12-17/
18，基线 main `36caa49`，含已合并的 #194 `6741c56` 与 #195 `36caa49`）：
P0 #194/#195 精确 Head CI 全绿后按序合并。P1 `BehaviorSelectionEnv` 增加 4 个
简化地图变体 `arena_a/b/c/d`（掩体差异）及 `support_fight` / `save_gun` /
`task_interrupt` / `intel_change` / 随机组合 `dynamic_mix`（TeamBrain 支援
计划、eco+低血 save、objective 被中断（实测 TaskExecutor interruptions）、
step 1 注入合法情报改变候选掩码）；`test_behavior_env.gd` 42 checks 验证
上下文标志/候选掩码/TaskExecutor/地图/动态组合/默认模式自保覆盖一致性；
诊断 55 回合（arena_a）support 合法 21.7%、save 9.8%、2–7 合法候选、情报
掩码变化 61、TaskExecutor 中断 max2、规则选择/执行不一致 29.1%。P2 反事实
数据：池 994 状态（训练 576 / 验证 110 / 测试 308）→按规则失败/低回报优先
+对照筛选采集 **960 状态（560/100/300，共 3,458 候选记录）**；地图切分
训练 arena_a+b、验证 arena_c、测试未见 arena_d；场景训练 9 族（不含
intel_change/default）、验证/测试 11 族；support 覆盖 88/14/43、save
86/15/42；同状态 feature 差 0.0、规则候选 vs 基线回报不一致 0、受控执行
意图一致率 100%；采集耗时 382/80/219 s。P3 保持 5,249 参数 MLP、3 seed：
在线测试 arena_d 55 回合/模式：规则 29.1%/回报 2.79/死亡 67.3%；修正规则
36.4%/3.84/63.6%；纯学习 27.3%/3.10/35.2%（种子 38.2/38.2/5.5%，s2 塌缩
hold）；规则+学习 **43.6%/6.00/53.3%**；低置信回退 43.0%/5.93/54.5%；随机
18.2%/0.15；非法动作率均 0。离线遗憾（测试 300 状态）规则 8.79/top 33.7%
→纯学习 2.26/63.3%、规则+学习 4.79/53.7%、回退 4.78/53.1%（验证 100
状态同方向）。但在线收益集中于受控 reload_window（0→100%）与 task_interrupt
（规则 0→学习 100%，修正规则已 100%）；hidden_report 40→13.3%、未见
intel_change 20→0%（最差场景 -40pp）；自然随机 default 持平 20%/回报
-1.01→-0.88，dynamic_mix 成功 40→46.7% 但回报 9.38→5.65。**未满足自然
随机/陌生场景稳定收益门槛，不进入正式运行时实验、不集成正式 AI、不改默认
配置、不做大规模 PPO、不重新导出**；保留默认关闭的 3 个监督基线与数据。
测试：pytest 选择集 25 passed（行为环境 42 checks）、tooling gate 164 cases、
16 个 Godot 场景全 PASS、ruff clean。证据
`D:\AgentGamePipeline\evidence\r63b\`，见
`R63B_BEHAVIOR_GENERALIZATION_2026-12-17.md`。

R63-C 序贯行为价值学习（`r63c/sequential-value`，2026-12-18，基线 main
`a47ac6e`，即 #196 合并提交；#196 精确 Head CI 全绿后合并，main merge CI Tests
`50107186565` 通过）：P0 `diagnose_sequential_gap.py` 对比单次/连续/每 2、3 步
介入：复现 r63b_s2 纯学习 hold 塌缩（连续 5.4%/hold 52.3%/最长 6.47 步，单次
45.5%，periodic_3 **49.1%**），连续 s0 rule+learning 41.8% 低于单次 47.3%/
periodic_3 45.5%，并复现 hidden_report/intel_change 0%、dynamic_mix 退化；
环境新增 `task_mode="scenario"` 任务级成功/奖励（objective/support/investigate/
save，受控任务场景对敌方压力做可达成调整，默认 objective 保持 R63-B 兼容）、
8 维合法历史特征（时间/任务进度/停滞/重复动作/hold/情报时效）与 RoundManager
时间钉定（中途回放特征差 0.0）；`test_behavior_env.gd` 42→**66 checks**。P1
DAgger 式中间状态采集（规则+学习轨迹、自然随机 55%/50%/50%、测试未见 arena_d
与 intel_change）：训练/验证/测试 **240/60/120 状态、890/196/390 候选记录**，
同时记录 rule-cont 与 policy-cont 反事实，回放历史差 0.0、掩码不一致 0。P2
保持 64→32 小模型、3 种子：单步基线 48→64→32→1（5,249 参数，rule-cont 目标），
序贯模型 56→64→32→1（5,761 参数，+8 历史特征，policy-cont 目标）；验证集
（arena_c）单步命中仅 18–30%、序贯 52–53%；验证集校准 margin 后最终留出测试
（arena_d 未见、seeds 60000–60004、55 回合/模式/模型）：规则 41.8%/回报 2.73/
死亡 38.2%；修正规则 49.1%/4.16；单步组 40.0–41.8%/2.48–2.80 无实质增益；纯学习
连续仍 hold 塌缩（单步 15.8%/hold 76.6%，序贯 18.8%/hold 66.0%）；**序贯
periodic_2/key_event/key_event_fallback/fallback 均 49.1%/回报 4.50–4.58/死亡
30.3–30.9%，3 种子一致，最差场景 Δ成功 0pp**；key_event_fallback 实际改选步
仅 1.4%，key_event 触发 4.23 步/回合（连续 9.48 步/回合）。增益集中在受控
task_interrupt（规则 20%→序贯 100%，序贯第 1 步学出提前 engage +6.24~+6.38
优势）；自然随机 dynamic_mix 成功持平/回报 -0.8~-1.9、default 成功持平/回报
+0.06~+0.12，未见 intel_change 与 hidden_report 仍 0%，periodic_3 save_gun
退化 -20pp。**判定（2026-12-18 用户更正）：序贯学习解决了纯网络连续决策不稳定，
但未证明神经网络相对规则/修正规则有不可替代价值——序贯低频与修正规则成功率
同为 49.1%（回报 4.50–4.58 vs 4.16），自然随机场景无稳定优势，增益集中在受控
task_interrupt（修正规则同样 100%）。冻结 R63：保留默认关闭实验模型，暂停
个人行为网络的数据/参数/训练扩展；不集成正式 AI、不改默认、不导出、不做大
规模 PPO。转入 R64-A 注意力与观察行为（先建规则基线与观察行为评估环境，再决定
是否引入神经网络）。** 测试：pytest 选择集 **32 passed**、tooling gate
**32 files/171 cases**、16 Godot 场景全 PASS、ruff clean。证据
`D:\AgentGamePipeline\evidence\r63c\`（p0/p1/p2），见
`R63C_SEQUENTIAL_VALUE_2026-12-18.md`。

R64-A P0 注意力与观察行为评估环境（`r64a/attention-observation`，2026-12-18，
基线 R63-C #197 合并后的 main `794d855`；R63 冻结、保留默认关闭实验模型）：新增轻量确定性
`scripts/training/ObservationBehaviorEnv.gd`，复用正式 `BotViewControl` 规则基线
（`rule_default`）与 `rule_no_scan` 负对照；实现 110° FOV / 34 m 视距、AABB 掩体
LOS、威胁激活/移动/警戒暴露、合法记忆事件 TTL、24 维合法观测（不含未检测威胁）
及 9 场景（corridor_flank / open_flank / junction_cross / memory_fresh /
memory_stale / rear_flank / idle_watch / cover_peek / random_mix）；新增
`observation_env_server.gd` / `observation_env_client.py`、`observation_metrics.py`、
`diagnose_observation_behavior.py`。规则基线诊断（4 对照×45 回合 = 180 回合 /
4.33 s）：默认规则任务成功 60.0% / 检测率 61.1% / 检测延迟 0.23 s / 警戒暴露
0.15 s；平均 |yaw_rate| 0.63 rad/s、|accel| 1.79、|jerk| 16.65，**周期集中度
0.516**（idle 0.893 机械重复）、占用 3.44/12 方位箱、熵 0.441、前向/侧向/大偏角
63.9%/32.5%/3.6%；观察习惯/性格参数对照 rule_calm(0.45/0.95) 66.7%/周期 0.781、
rule_alert(0.95/2.15) 40.0%/周期 0.787，无扫描对照 51.1%/周期 0.131/占用 1.53
且走廊/开阔侧向检测 0%（默认 100%）；基线缺口：rear_flank 0%（无后向检查）、
cover_peek 默认 0% vs 无扫描 100%（机械扫描在短暂 LOS 窗口转向别处）、
memory_fresh 注意获得 100% 延迟 0.1 s 而 memory_stale 0%（走廊内丢失侧向威胁）、
idle 扫描不受 scan_enabled/习惯参数影响。
**P0 只建规则基线和评估环境，不训练/引入神经网络、不改正式 AI、不导出。**
审查修正：观测移除 scenario/control 标签（仅 info 保留）、复核 24 维特征无隐藏
威胁泄漏；非法场景/对照在环境与诊断脚本均被拒绝且按环境返回标签校验统计。测试：
`test_observation_env.gd` 26 checks、`test_observation_env.py` 6 passed、回归
pytest 38 passed、tooling gate 33 files/177 cases、ruff clean。证据
`D:\AgentGamePipeline\evidence\r64a\p0\observation_baseline.json`，见
`R64A_ATTENTION_OBSERVATION_2026-12-18.md`。下一步 R64-A P1 在规则侧实现事件/
记忆时效驱动、停留/扫视与后向检查等自然观察候选，再决定是否值得引入 NN。

R64-A P1 规则型自然观察与注意力（`r64a/p1-natural-attention`，2026-12-19，基线
R64-A P0 #198 合并后的 main `9693412`；R63 冻结、保留默认关闭实验模型）：新增
`scripts/ai/ObservationAttentionController.gd` 三层控制器（注意目标：路径/左右
侧翼/合法记忆/交汇点左右扫视/开阔地后向检查/新发现确认；注意调度：非固定停留、
记忆新鲜度衰减与复检、侧翼交替与未检查侧压力、事件驱动切换、路径回正；视角执行：
带停止距离制动的加速度/角速度限速平滑扫视与连续目标跟踪），不读场景名/未检测威胁。
审查修复：`reset()` 清空 `_rear_side`/`_target_side`/`_idle_mode`/`_junction_pending`/
`_prev_junction` 等全部回合状态；扫视中改目标保持连续状态并按 2.7/3.6/4.2 rad/s
上限推进，不再瞬间跳变。环境新增 `natural_calm` / `natural_balanced` /
`natural_vigilant` 三档性格习惯参数对照；`observation_metrics.py` 增加 fixation
段数/平均/最长时长连续性指标。审查修复后**不调参**在最终留出（未查看 seeds
84000–84019，20 seeds×9 场景，180 回合/对照，共 720 回合 / 14.26 s）复测：任务
成功 `rule_default` 60.0% → calm **84.4%** / balanced **83.9%** / vigilant
**86.7%**；周期集中度 0.522 → 0.413/0.374/0.362（idle 0.893 →
0.405/0.461/0.487）；平均 fixation 时长 0.158 s → 0.370/0.371/0.328 s；占用方位
箱 3.39 → 5.13/6.27/6.64；熵 0.433 → 0.580/0.628/0.651；rear_flank 0% → 100%，
cover_peek 0% → 80/80/100%，random_mix 40% → 60/65/75%，memory_stale 0% →
45/40/30%，junction_cross 全部 100%。短板：vigilant 走廊 75%、calm/balanced
memory_fresh 80%/90%、calm/balanced random_mix 60%/65% 与 cover_peek 80%。
真实 Foundry Reforged `mid` 路线 6 s 视角短片（修复后重录 natural_balanced，
峰值角速度 3.60 rad/s vs 固定正弦）取证于
`D:\AgentGamePipeline\evidence\r64a\p1\video\`。**仍不训练新神经网络、不改正式
AI 默认配置、不导出试玩包**；下一步 R64-B 把自然观察作为正式游戏可选模式接入并
验证实机表现/性能。测试：`test_observation_env.gd` 42 checks（新增连续
junction/open 顺序隔离与三档动态改向限速）、`test_observation_env.py` 7 passed、
回归选择集 39 passed、tooling gate 33 files/178 cases、ruff/format/`git diff --check`
clean。证据 `D:\AgentGamePipeline\evidence\r64a\p1\holdout_natural_fixed.json`
（修复后最终；修复前 `holdout_natural_final.json` 保留），见
`R64A_P1_NATURAL_ATTENTION_2026-12-19.md`。

R64-B 自然观察接入正式游戏可选模式（`r64b/formal-observation-mode`，2026-12-19，
基线 R64-A P1 #199 合并后的 main `d892f16`；R63 冻结；默认经典 AI 不变）：新增
`bot_observation_mode`（默认 `off`）贯通 `GameState` / `UserSettings [ai]
observation_mode` / `StartMenu`（关闭、跟随性格、自然·平静/均衡/警觉）；
`BotProfile` 新增观察模式与风格解析，`auto` 复用现有性格映射（谨慎→平静、突击→
警觉、协作/中性→均衡），避免重复配置。`BotViewControl` 保持单 owner：自然模式
接管 travel/idle，`look_at` 战斗瞄准最高优先并在结束后 `sync_yaw` 连续接回；
`TacticalBotBrain._view_context` 提供合法空间与记忆时效；自然模式静止存活时兜底
idle 观察，战斗目标优先标志阻止 RETREAT 等路径覆盖瞄准。测试：`TacticalBotTests`
58 PASS（含观察风格映射、自动性格、移动/任务、合法侧翼感知、静止观察、战斗瞄准
优先）、`MainStateFlowTests` 53 PASS（UI/持久化/非法回退）、MatchLifecycle 13、
Gatehouse 6、TacticalBomb 29、R64-A 环境契约 42 checks、Python 选择集 39 passed、
tooling gate 33 files/178 cases、ruff/format/`git diff --check` clean。三图同配置
A/B（经典 t_off/ct_off/decision_off、normal、无性格、seed1、每格 1 回合，off vs
balanced，共 6 回合）：planted 均 1/3，balanced T/CT 1/2 vs off 2/1，真实执行
失败均 0；帧均值/P95/P99 3.417/6.633/9.911 vs 4.102/7.899/11.927 ms（小样本，
不作性能优化结论，仅确认无回退）；视角平均/最大角速度 1.024/5.866 vs
1.460/15.585 rad/s、fixation 占比 .434→.485、自然目标占比 route .78 / 侧翼合计
.107 / rear .041 / memory .039。真实 Dustline Depths 5v5 第一人称观战录像
（off/balanced 同配置 seed1，8 s 实际对局，裁掉加载）取证于
`D:\AgentGamePipeline\evidence\r64b\video\`。#200 审查修复：`analyze_r64b.py`
对缺失的逐回合观察占比键按 0 计入平均（新增 `test_analyze_r64b.py`），用既有
原始数据重算 `summary.json`，未重跑比赛；精确 Head CI 全绿、审查解决后已合并
main `cd27e17`（PR #200，main 合并 CI `51554371065` success）。**不改默认 AI、
不训练神经网络、不导出试玩包**；下一步 R65 团队决策与协作，R66 难度/性格/体验
校准。证据 `D:\AgentGamePipeline\evidence\r64b\`，见
`R64B_FORMAL_OBSERVATION_2026-12-19.md`。

R65-A 团队协作诊断与规则修正（`r65a/team-collaboration`，2026-12-24，基线 main
`cd27e17`；仅使用既有 `TeamBrain`/`TeamPlan`/`BotDecision`/`TacticalBotBrain`，
不引入 MARL、不新建训练环境、默认经典 AI 不变）：在 `probe_ai_perf.gd` 增加
`team_brain_enabled` 时的 10 Hz `team_diagnostics`（计划版本/原因/订单时间线、
逐 bot 团队订单与个人 objective 冲突、携弹者/支援/安放转换），新增
`tools/ai/analyze_r65_team.py` 与单测。修改前 4 组×3 图×seeds1,2（24 回合）
暴露：TeamBrain 模式 12–13.9% 订单冲突（全部 T，follow-carrier 覆盖 diversion
目标）、携弹者本地报点转点覆盖团队计划（full 臂 636/418 冲突）、安放后 T 仍发
支援/转点（安放后变化 4–6 次）、携弹者死亡/新携弹者无 plant 订单（carrier 冲突
833/309/60）、战术支援与战略冷却叠加（最小间隔 0.2–2.3 s）、支援者死亡任务滞留、
计划版本广播重置未变 bot 受阻计时。修正：`TeamPlan` 自有 `attack_site`、安放后
T 冻结并清理临时支援、`_desired_carrier_reconcile()` 紧急接替且非携弹者死亡不
bump 计划、支援启动/到期/取消纳入共享 4 s 发布冷却并提前清理死亡支援者；
`CombatSandbox` 对 T/CT 都传 `phase=planted` 且使用计划 attack_site；
`TacticalBotBrain` 仅在订单真正变化时重置受阻/计划延迟、计划有效时禁止个人报点
改点、T diversion 不被 follow-carrier 覆盖。首轮修正后同矩阵 24 回合四组订单冲突全部 0；PR #201 已合并 main `31a8f12`
（main CI `51620001766` success）。盲审
`cd27e17..31a8f12` 发现并修复：携弹者接替时 `support_fight` 临时任务覆盖新
`plant` 订单（最长 8 s）；探针漏掉阵亡释放 bot 导致 by_team/by_personality 不完整；
`carrier_without_plant_order_samples` 未按携弹者本人订单判定；`_base_orders`
字典引用原地改写；文档回防时间/分组口径。修复后同矩阵 `after_review/`：四组订单
冲突仍为 0，per-bot active 之和与 round-level 完全一致（75787/77904/79440/78324），
carrier 残留 6/3/0/0（仅拾起 C4 到下一 0.5 s 计划 tick 的短暂窗口），安放后 T
变化仅 `support_cancelled`，CT 首次回防计划 10 Hz 采样下 0.0–0.1 s（21 个安放
回合中 20 个 0.0 s、1 个 0.1 s，组均值 0.00–0.02 s），planted 率 5/6、5/6、5/6、
4/6（不作胜率结论）；经典默认 AI 6 回合对照 6/6 exit 0 且无 SCRIPT ERROR。
盲审修复 PR #202 已合并 main `c1859c7`（main CI `51645395452` success）。
`TacticalBotTests` 59 PASS、MainStateFlow 53、MatchLifecycle 13、Gatehouse 6、
TacticalBomb 29、R64-A 环境 42 checks、Python 选择集 12 passed、tooling gate
`files=35 cases=183`、ruff/format/`git diff --check` clean。**不改默认 AI、不训练
神经网络、不导出试玩包**；下一步 R66 难度/性格/玩家体验校准。证据
`D:\AgentGamePipeline\evidence\r65a\`（`baseline/`、`after_final/`、`after_review/`、
`classic_control/`），见 `R65A_TEAM_COLLABORATION_2026-12-24.md`。

R66-A 难度、性格与玩家体验基线诊断（`r66a/experience-calibration`，2026-12-25，
基线 main `c1859c7`；不改默认 AI、不改难度/性格参数、不训练神经网络、不导出
试玩包）：新增 `tools/ai/analyze_r66_experience.py` 与单测（按完整配置分组汇总
时长/帧 P95/射击命中伤害击杀/执行失败/视角/团队/性格表现），`probe_ai_perf.gd`
补齐阵亡释放 bot 的 `combat.by_shooter` 统计（基线 18 回合逐回合 bot 射击和与
round combat 完全一致、0 SCRIPT ERROR）。完整对局基线 3 图 × seeds1,2 ×
easy/normal/hard（full 模式 + mixed 性格，每格 1 回合，共 18 回合，证据
`D:\AgentGamePipeline\evidence\r66a\baseline\`）：三档 planted 均 5/6、胜者 T5/CT1、
平均时长约 160 s、超时各 1/6；hard 每回合伤害 609.5、击杀 4.83、命中率 0.781
明显高于 normal（477.5/3.50/0.704）和 easy（484.0/3.33/0.692）；easy 与 normal
在完整对局聚合中几乎重合（需扩大样本后 R66-B 再定是否调参）。性格分组：assault
射击量最高，cautious 命中率 0.918–1.0 但射击量较低，cooperative 每 bot 击杀
0.111–0.222、命中率 0.50–0.63 偏被动；mixed 的 54 个 bot 分布为 assault 30 /
cautious 15 / cooperative 9，队伍均衡性待 R66-B 对照。团队订单冲突全 0、carrier
残留 0/1/2，R65-A 修正无回退。有限样本（每难度 6 回合、每格 1 回合）只作基线
诊断，不作难度平衡/胜率/体验验收结论。见
`R66A_EXPERIENCE_BASELINE_2026-12-25.md`。

R66-B 难度、性格与体验校准采样（`r66b/experience-calibration`，2026-12-25，
基线 main `94d659b`；不改默认 AI、不改难度/性格参数、不训练神经网络、不导出
试玩包）：新增 `tools/ai/run_r66b_calibration.py`（55 格可恢复完整对局矩阵、
heavy lock）与 `tools/ai/analyze_r66b.py`（难度 bootstrap 95% CI、固定/混合
性格逐 bot 战斗与支援指标、mixed 分配观测+哈希复算），证据
`D:\AgentGamePipeline\evidence\r66b\`（55/55 exit_code=0、0 行 SCRIPT ERROR）。
难度：3 图 × seeds1–3 × easy/normal/hard（每档 9 回合，full+mixed）easy/normal
均 8/9 安放、T8/CT1，伤害 556.0/615.67/646.33、击杀 4.11/4.78/4.89、命中率
0.755/0.753/0.720；easy→normal 伤害 CI [-61.7,191.7]、normal→hard 伤害 CI
[-74.0,139.3]，仅 easy→hard 射击差 CI [0.11,21.56] 刚不跨 0；BotDecision 关
对照（每档 6 回合）easy/normal 均 T 6/0 安放 1.0、伤害 562/600 CI
[-129.5,179]。结论：R66-A “hard 明显更高”仅部分复现，easy/normal 无可检测
差异；本批不盲调难度参数。性格固定组（normal、每组 4 回合/36 bot）：assault
射击 6.97/伤害 66.2/击杀 0.47、cautious 6.33/54.3/0.36、cooperative
6.42/54.2/0.36、neutral 6.89/57.4/0.44；cooperative 与 cautious 重合，
R66-A “cooperative 偏被动”未复现（固定组无此现象；mixed 按实际性格的排序与
固定组不一致，受槽位/种子混杂，不作因果结论）；support_fight 占比四组
0.009–0.011 相近，基础 support 指令占比由 T 2 号槽位固定持有，不能当性格
支援倾向。mixed 分配：seeds1–3 共 27 唯一 (seed,actor_key) 为 assault13/
cautious8/cooperative6，每 seed 均含三性格（5/3/1、5/2/2、3/3/3）；同算法
100 种子/900 bot 为 297/323/280 近均匀，R66-A 30/15/9 来自 2 seed 重复计数；
5/100 种子缺一原型、无单性格阵容，本批不改分配算法。口径限制：探针为 CT
待机玩家槽（T5 活动 bot vs CT4 bot），52/55 回合 T 胜只作同口径相对比较，
不作 5v5 平衡结论。下一步 R67 综合验收、默认模式选择与试玩包发布。见
`R66B_CALIBRATION_2026-12-25.md`。PR #206 已合并 main `3fa714b`
（exact-head `15e238d` Tests run `51777174361` success；main push Tests run
`51781298710` success）。

R67 综合验收与 20261225 试玩包候选（`r67/release-acceptance`，2026-12-25，
基线 main `3fa714b`）：默认模式裁决为**保持经典 AI**（normal/off/观察 off/
学习型移动关闭；新 AI 团队脑/效用决策/full 仍可选），依据 R61-D 与 2026-12-16
发布时结论及 R66-B 探针口径限制（CT 待机槽，无经典 vs 新 AI 真人对照），本批
不切换默认。候选包
`D:\VectorBreach\releases\VectorBreach-playtest-20261225-candidate\candidate`
（EXE `2b9f079a…`/109,071,360 B、主 PCK `b9be212a…`/3,620,369,203 B、雷达侧车
`8ee52192…`/1,634,192 B），由 `3fa714b` 经 7 步标准导出（`SHIPPED_RADAR_RECEIPTS_OK`、
`SHIPPED_RADAR_READY slices=26`、`PACKAGE_ACCEPTANCE_OK maps=3`），
`stage_complete_playtest.py --stage` 补齐 44 文件支持载荷，`verify_playtest_candidate.py`
通过（44 文件、26 切片、`activation_allowed=false`）。打包探针：
`runtime_default_classic.json` 验证默认 classic/normal/off、5 bot neutral/normal/
reaction .34/aim .30/utility=false、C4 carried、双回合 T ELIMINATION、观战 active；
`runtime_full_hard_mixed.json` 验证 full/hard/mixed 实际应用到 5 bot
（reaction .22/aim .20/assault×3+cautious+cooperative/utility=true）、双回合 CT
TIME、观战 active；两份日志 0 SCRIPT ERROR。真实 EXE 烟雾：`exe/main_menu.png`、
`exe/settings_panel.png` 已人工查看，菜单渲染与设置面板正常、默认显示经典 AI/
普通、退出码 0；用户 `settings.cfg` 已恢复（SHA 一致）。证据
`D:\AgentGamePipeline\evidence\r67\`（总表 `release-acceptance.json`）。文档 PR #207
已合并 main `dabfa48`（exact-head `5c842db` Tests run `51783322607` success；
main push Tests run `51790672951` success）。用户确认
“新包完全可玩后退役旧版”；在三图真实 EXE 实机进入/开火/暂停（`inferno2_live.png`、
`inferno2_fire.png` 弹药 12→11、`inferno2_pause.png`、`dustline_live.png`、
`mirage_live.png` 等已人工查看）后已执行激活：两个桌面入口备份
`*.before-release-20261225T2124.bak` 后切换到新包；`current-playable.json`
备份 `bak-20261225T2124` 并更新（current/retired_packages/evidence/release_acceptance）；
旧 20261216 包 17 份小文件归档到
`releases\_archive\VectorBreach-playtest-20261216-retired-20261225\`（含
RETIRED.json/ARCHIVE_MANIFEST.json），删除旧包 57 文件/5,539,827,671 B；KEEP_LIST
备份 `KEEP_LIST.md.bak-20261225` 并只更新 VectorBreach 一行；`activation_allowed=false`
工具语义保留。限制：真实 EXE GUI 覆盖主菜单/设置/选图/三图实机进入/Inferno 开火
与暂停，未完成整场 5v5、全部购买项与 18 场/逐图 70% FPS/真人多局试玩；菜单页脚
旧文案“试玩 2026.10”仍在。见 `R67_RELEASE_ACCEPTANCE_2026-12-25.md`。

历史切片子代理盲审与修复（`review-fixes/r63a-r64b`，2026-12-25，基线 main
`83c8fd1`）：两个只读盲审子代理分别审 R63-A 运行时局部避让和 R64-A/B 自然观察
接入，均未发现 High。已修：R63-A stuck 计数按 60 Hz 累积到 999/等待期间仍累计、
停止/队伍订单变化不清理、缓存不校验期望方向、`avoidance_maneuver` 停止后陈旧；
先应用 crouch link 姿态再避让并以 preserve-stance 等待；R64 新 legal memory 绕过
反应延迟并留下 `_pending_intel`、memory 扫视期间停留计时递减导致远/后向 memory
未到达就被切走、训练环境 manual yaw override 不同步 attention、无来源伤害将旧
位置当新鲜合法记忆。文档明确运行时 direct 0.55 m/无 0.95 m 加分是性能取舍而非
训练环境逐项等价，并澄清 0.35 s 非全局最短承诺、confirm 例外、自然角速度上限
不约束经典战斗 `look_at`。新回归：`TacticalBotTestRunner` **61 PASS**（新增
自然观察记忆/伤害与 avoidance 状态/姿态两项）；`MainStateFlow` 53、`MatchLifecycle`
13、`Gatehouse` 6、`TacticalBomb` 29；`test_observation_env.gd` 45 checks；Python
选择集 14 passed；tooling gate `files=36 cases=185`；ruff/format/`git diff --check`
clean。R63A/R64A/R64B 旧探针/留出/A-B 数值为修复前留档，未重跑；多 bot 拥堵压力
探针与局中切换模式热更新仍未做。见 `REVIEW_FIXES_2026-12-25.md`。

游戏基本框架与快速模拟环境子代理盲审修复（`review-fixes/core-and-env`，
2026-12-25，基线 main `42a8199`）：两个只读盲审分别审查核心对局生命周期与当前
快速模拟/训练环境契约（附有界地图加载检查）。已修核心：暂停/回合结束冻结
GrenadeProjectile 与 FireArea 伤害并阻止赛果阶段伤害（High）；`Main` 终局分支
提前清理 `_clear_round_drops()`；丢枪/死亡/观战/重开取消开镜；CombatSandbox
团队计划只在 LIVE/BOMB_PLANTED 推进；PlayerController/TacticalActor 暂停冻结
物理；ROUND_END 禁止目标交互/C4 拾取；保留“暂停期间装备恢复 tick”以守现有
MainStateFlow 契约。已修环境：BehaviorSelectionEnv 隐藏敌人距离特征只在 visible
时计算（High 观测泄露）；RealMapTrainingEnv 加载失败不再 ready、显式 mixed
布局生效、经典地图走 ClassicMatchLayout 校验；BehaviorSelectionEnv 拒绝非法
scenario/map/task_mode；ObservationBehaviorEnv 手动 yaw override 仍推进路线移动。
未改：CT0 免费拆弹钳（待确认平衡合同）、classic 异步重载竞态（未复现）、
结束后再 step 语义/动作越界/Behavior＆Observation timing contract 覆盖缺口。
验证：TacticalBot 61、MainStateFlow 53、MatchLifecycle 13、Gatehouse 6、
TacticalBomb 30（新增暂停冻结）、behavior env 70 checks、observation env 46
checks、real_map env 29 checks、tooling gate `files=36 cases=185`。PR #205 已合并
main `94d659b`（squash；exact-head `eb5f46d` CI run `51761497413`/`51761497398`
全绿，含 smoke 冻结修复 `_paused_freeze`；main push CI run `51766790741`
success）。见 `REVIEW_FIXES_CORE_SIM_2026-12-25.md`。

R62-G 训练可信度修复与学习方向调整（`r62g/credibility-behavior`，2026-12-17，（`r62g/credibility-behavior`，2026-12-17，
基线 `1ff40c1`，PR #192 已合并）：R62-C/D/E 文档加服务器时序缺陷历史标注
（原始证据保留）。P0 `verify_timing_contract.py` 在 movement/real_map 真实
TCP 服务器验证 8 帧核算（12 步 1.6 s）、0/5/50/500/2000 ms 间隔、2 s 空闲、
3 s PPO 更新暂停、4 环境交错调度，全部 max_obs_diff=0.0、max_position_diff=0.0
通过；`test_movement_env.gd` 42 checks、`test_real_map_env.gd` 24 checks。
按用户决定只重跑 R62-D 小模型关键对照（96×96、L0–L3 staged、100k 步×3 seed×
BC/从零，修复版服务器）：规则验证 100%，BC warm-start 10k 验证 **92.5%** vs
从零 **19.2%**，100k 均 **99.17%**；最终测试贪心 **99.79%** vs **99.17%**，
随机采样均 **100%**；原“BC 早期样本效率优势、100k 收敛到规则上限”结论仍成立；
未重跑 300k/18 组规模实验。P1 L6 动态避让：新增 4 类独立布局族 + `varied`
seed 抖动（保留 `legacy` 复现）与确定性改进规则（全方向净空 + 侧向迟滞 +
慢速绕行/等待）；4 地图 L6 varied 旧规则 90%→改进规则 **95%**（步数
144.5→106.5、效率 .844→.947、受阻秒 8.29→1.23）；留出 Inferno+Dustline L6
varied 旧规则 90%→改进规则 **100%**（步数 139.1→72.7、效率 .827→.999、受阻
秒 8.15→0.07、最长受阻 37.3→0.3 步），4 个显式布局族均全面更优。L6 varied
BC+PPO 50k 小型策略 3 seeds 验证 100% 到达但步数/效率未超规则；留出地图
“改进规则+学习局部恢复”3 seed 均值 100%/71.6 步/效率 .997/恢复激活 0.4 次，
改进规则本身 100%/72.7 步/.999/0 次——学习恢复无明确增益，**按预设判据不
保留**；hybrid 仍 101–127 步/效率 .67–.83。保留确定性改进规则，不加入正式 AI。
P2 分层行为选择有限实验：新增 `BehaviorSelectionEnv.gd`（有限非完整对局：
单机器人+单敌人、真实 `TacticalBotBrain` 执行既有 `TeamBrain` 计划、
`BotDecision` 8 个合法候选、`TaskExecutor`/`BotNavigationModel`/
`BotCombatExecutor`，不重新学习基础操作）+ default-off 行为覆盖钩子；40 维
合法特征（不含隐藏敌方血量/存活）+ 合法掩码 mask PPO/BC+PPO（64×64，策略
7,304 参数）；规则验证 60%/测试 42.5%，随机 20%/12.5%，BC+PPO 验证 55%/
测试 42.5%，从零 PPO 验证 55%/测试 40%，所有评估非法动作率 0%，策略泛化到
未见 seed 但未超规则，BC/从零均收敛到确定性 objective 策略（检查点 1024/
2048/4096 验证持平，PPO 饱和）。测试 pytest **21 passed**、Godot 42+24+23
checks、ruff 通过；重型运行均持跨窗口锁、无残留服务器。证据
`D:\AgentGamePipeline\evidence\r62g\`（`p0\`、`p1\`、`p2\main`；早期 42 维
泄漏特征运行隔离在 `p2\main_pre_legal_fix`/`trial_pre_legal_fix` 不作结论），
见 `R62G_CREDIBILITY_BEHAVIOR_2026-12-17.md`。正式 AI 默认/20261216 试玩包
不变；下一步按用户路线进入 R63 个人行为价值学习（默认关闭、独立 PR、先规则
基线），不再扩量通用移动模型。**#193 Linux CI 修复**：首轮 Tests 失败根因是
经典本地地图 JSON 被 `.gitignore` 忽略（CI 无数据）+ 旧环境对缺失地图伪造
零长度任务假成功；已让未知/缺失地图返回 `setup_error`/`map_ready=false` 并
安全截断，契约主路径改用 tracked Gatehouse、Mirage 检查按数据可用性条件运行
并验证缺失分支，`test_real_map_env.gd` 27 checks、`test_real_map_env.py` 断言
无 `SCRIPT ERROR`。

R63-A P1 正式运行时局部避让回收（`r63a/runtime-avoidance`，2026-12-17，基线
`d8431b2`）：新增 `GameState.local_avoidance_mode`（默认 `improved`）与记录
`aiLocalAvoidance` 逐角色覆盖，保留 `legacy`；`TacticalBotBrain._move_toward_impl`
接入 R62-G 改进避让（16 方向净空、侧向迟滞、慢速绕行/等待，直接前进 1 次
0.55 m 探查、遇阻扫描缓存 3 ticks 控性能）；快照新增模式/避让动作/激活计数。
`TacticalBotTestRunner` **57 tests PASS**（新增双模式脱困/字段契约）。受控
动态队友窄走廊探针 4 相位：legacy/improved 均 4/4 完成、平均 118 帧/受阻
2 帧，improved 4/4 均触发避让；平均帧成本 690 vs 684 µs（+0.9%），P95
1004 vs 976 µs。完整地图真实经典 AI 1 回合/图：Gatehouse/Inferno/Dustline
结果一致（T ELIMINATION / T BOMB EXPLODED / T ELIMINATION），Mirage 回合
结果不同（CT TIME→T BOMB EXPLODED，合法行为差异）；帧均值 Inferno -3%、
Gatehouse +3.7%、Mirage +6.6%（帧数 10490→9676）、Dustline +4.4%，无
`SCRIPT ERROR`。证据 `D:\AgentGamePipeline\evidence\r63a\p1\`，见
`R63A_RUNTIME_AVOIDANCE_2026-12-17.md`；未改发布包/导出。

## 前批：R60-C 职责解耦（已关闭，2026-12-14）

第一切片：任务身份（`avoid_key`、`plan_stale` 不耗预算、换目标更新 `task_key`）。
第二切片：新增 `BotPerception.gd`，统一可见目标扫描、视线/烟雾/闪光判定与记忆
（目标、最后已知位置、听觉、受击、危险、队友报点）；brain 只保留薄兼容包装与协调。
快照只暴露当前可见敌人的身份/距离，目标消失即复位；危险记忆沿用 `danger_memory_seconds`。
第三切片：新增 `BotNavigationState.gd`，接管路线进度、受阻航点、局部恢复预算与失败反馈；
brain 保留寻路与移动执行，战略目标仍归 brain/TeamPlan。
第四切片：新增 `BotCombatExecutor.gd`，接管武器运行态、射击/换弹/换枪执行；brain 保留瞄准、
姿态与目标选择，战斗执行不改战略目标。
`test_bot_decision` 25 项检查、`test_task_executor` 32 项、`TacticalBotTests` 44 PASS、
`TacticalBombTests` 29 PASS、`MainStateFlowTests` 52 PASS、
`GatehouseMatchIntegrationTests` 6 PASS。见 `R60C_DECOUPLING_2026-12-14.md`。

合并链：R60-B #168 `0b24a96`；#169 `e5d2efc`；Perception #170 `dd92c0c`；
Navigation #171 `faa9b5a`；Combat #172 `38fc659`。

## 前批：R60-B 行为执行与任务反馈（2026-12-14）

基线 R60-A Draft `5e6c059`。审查 6 项已修正：支援按计划目标执行（不再回退原地）、回防结合
路线耗时/剩余时间/拆弹时长、区分受阻冷却与累计时长、决策意图/执行行为/结果分离、hold 不再
巡逻、非法紧急中断不误报。

新增 `scripts/ai/TaskExecutor.gd`：成功/失败/中断/恢复、显式失败原因、计划版本过期取消、
连续失败有界避让（3 次后 30 s）。第二轮审查修正：失败次数绑定任务键（行为 + 目标）、
结束事件只消费一次、TeamPlan 生效时受阻只上报不改爆点。四组开关对照：旧 AI / 仅 TeamBrain /
仅 BotDecision / 两者同开；决策切换与实际行为切换分别统计。受控 20 + 30 项、
`TacticalBotTests` 40 PASS。默认关闭，未重新导出。见 `R60B_TASK_FEEDBACK_2026-12-14.md`。

下一步：R60-C 职责解耦与旧逻辑精简。

## 前批：R60-A 个人效用决策（2026-12-14）

基线 main `a4b7ba6`。新增 `scripts/ai/BotDecision.gd`（规则过滤 → 相对评分 → dwell/切换阈值 →
紧急中断），`TacticalBotBrain` 增加 `utility_decisions` 与独立效用分发；开关
`GameState.bot_decision_enabled` 默认 false，旧固定优先级链保持出厂行为。

第一批：交战 vs 团队任务、支援 vs 守点、换弹、撤退、保枪、回防紧迫度、路线受阻重选信号。
受控场景 16 项断言通过；Inferno 种子 1、TeamBrain 关闭、2 回合对照：off 0 次决策切换、
两回合 CT TIME；on 16/19 次切换、第 2 回合 A 点安放并拆包。样本小，不作强弱结论。
见 `R60A_BOT_DECISION_2026-12-14.md`。

发布门禁固化：导出流程新增第 6 步（`PACKAGE_ACCEPTANCE_OK maps=3`），要求真实主 PCK +
侧车的三图 derived radar ready、静态合批组数 > 0、AI 移动默认值 > 0、无 SCRIPT ERROR。

下一步：R60-B 任务执行、中断、恢复与失败反馈（已完成，见上）。

## 前批：R59 发布收口（2026-12-14）

基线 main `4773e88`；发布修复 `578cd77`（`r59c/release-pipeline`）。

发布 `R59C_RELEASE_2026-12-13.md`：atlas 把作者侧 `.import`（Godot 在导入/导出时重写的
生成文件）当成冻结身份，第 1 步在项目被打开过后必然失败，第 4 步 shipped 修正永远跑不到。
现按作者资产 / 编译资源 / 发布资源三种身份分开；导出新增 `--resume`（复用已导出主 PCK）
与工具哈希。出厂包三图探针又暴露 shipped-only 缺陷：`Script.get_property_default_value()`
在 `.gdc` 里对 `@export` 返回 null，AI 每个导航 tick 报 Nil to float；改为从
`PlayerController` 实例读取默认值后重新完整导出一次。

包：`D:\VectorBreach\releases\VectorBreach-playtest-20261213-candidate\candidate`
（EXE `2b9f079a…`，主 PCK `2b03e853…` / 3,619,870,930 B，侧车 `c748845d…` / 1,634,192 B）。
44 文件门禁、26 切片挂载、真实 EXE 启动、三图 derived radar ready（9/9/8）与静态合批
非零组数（891/511/503）均通过；`activation_allowed=false`，人工画面验收仍待做。
TeamBrain 默认关闭，移动 `Current`，T/CT 实验开关保留。
旧包 20261212 归档到 `releases\_archive\VectorBreach-playtest-20261212-retired-20261214` 后
回收二进制（5.41 GB）。

下一步：R60-A 个人效用决策（解决固定行为优先级与行为竞争），不再新增 R59 子批次。

## 前批：R59-B 战斗协作与策略验收（2026-12-13）

基线 `c4b8867`（R59-A 已合并，`team_brain_enabled` 默认关闭）。

R59-B 支援 `R59B_SUPPORT_2026-12-13.md`：TeamPlan 增加临时战术层——依据合法报点/交战状态、
路径耗时与站点覆盖选 **1 名**非交战者支援，最长 8 s、冷却 6 s，到期或取消后恢复原战略任务；
不会全队支援，也不会抽空站点。探针同视线支臂实测支援者 0.47 s 后加入交火；
60° 支臂任务下发但无视线、未开火。

早期回合对照 `R59B_NATURAL_ACCEPTANCE_2026-12-13.md`（三图 × 开关 × 种子 1/2，共 12 局，
跑到首次安放或 240 s）：关闭时 6/6 选 A；打开后 Dustline/Inferno 出现 B 并完成安放，
Mirage 仍选 A；CT 初始分点 12/12 为 A2/B2；安放时计划版本 1–3，无频繁重规划；
安放完成 off 1/6、on 4/6（样本太小，不作强弱结论）。

R58 后续：`R58_D_FIREFIGHT_RETAKE_2026-12-13.md`（2v2 交火回防，CT 胜 `BOMB DEFUSED`）、
`R58_E_C4_RECOVERY_2026-12-13.md`（掉落真实触发，另一名 T 队员 22.82 s 回收）、
`R58_F_SUPPORT_LATENCY_2026-12-13.md`（旧支援 20 s 内从未接敌）。

未完成：整场多回合自然比赛对照、Modern CS 当前源码三图移动资格、新试玩包。
移动资格状态见 `R59B_MOVEMENT_QUALIFICATION_STATUS_2026-12-13.md`：旧证据基于 `b0378218`，
之后移动代码仍有变更，且旧资格本身 `release_ready=false`；不借用，默认继续 `current`。

## 前批：R58 / R59-A（2026-12-13）

R58：静态批次正式配置（Inferno 32 m / Mirage 32 m / Dustline 16 m，代码内 `LEVEL_CELLS`）；
CT 回防根因 `R58_B1_RETAKE_ROOT_CAUSE_2026-12-12.md`（复现场景是位置 + 40 秒计时，非导航缺陷，
不推广到全部 12 回合）；T 方只打 A 的机制 `R58_B2_SITE_CHOICE_2026-12-12.md`（A 点无人防守，
不是选点 bug）；动态实验 `R58_C_AI_EXPERIMENTS_2026-12-13.md`（有/无敌人轨迹逐帧一致，
不构成交战回防验收）。

R59-A `R59A_TEAM_PLAN_AUTHORITY_2026-12-13.md`（已合并 #161，开关默认关闭）：T 用导航路径耗时
选点；CT 独立种子分点；安放前按真实报点/队友死亡补点；安放后按路径时间 + 拆弹 + 余量分成
回防/保枪。Inferno 受控实测 3/1 → 2 条报点后 1 人补成 2/2（v2）→ 30 s 安放后 2 人回防、2 人保枪（v3）。


R58-D `R58_D_FIREFIGHT_RETAKE_2026-12-13.md`：真实交火回防（2v2，CT 从 18 m 进场）——
11 s 接敌、CT 中弹后清点、27 s 开始拆包、CT 胜 `BOMB DEFUSED`；`far` 臂（66 m）再次确认
“回防起点 + 时间账”才是失败原因。

R58-E `R58_E_C4_RECOVERY_2026-12-13.md`：C4 掉落事件在真实对局中触发，另一名 T 队员
22.82 s 后回收（受控 20 m 掉落，回收者从 22.8 m 走到 1.8 m 拾取半径）；首次把落点传进
几何体时回收者卡在 6.06 m，改到导航节点后完成——掉落点必须在可走网络上。

R58-F `R58_F_SUPPORT_LATENCY_2026-12-13.md`：三个方位下支援队友 20 s 内**从未接敌**
（全程无视线、停在 OBJECTIVE），因此没有可报告的“支援延迟”数字；它跟随的是携弹者的
目标点，不是携弹者正在打的交火。这是负面测量，不是 0 延迟。

## 前批：R57 性能、交付契约与客观实验（2026-12-12）

基线 `7a45a30`；T0 收口提交 `167dad5`（单包 + 雷达侧车修正 + R55-I/R56 结论）。本批拆成四个
**独立 Draft PR，均未合并**，生产默认与发布包字节未变：

| PR | 内容 | 关键结论 |
| --- | --- | --- |
| #152 | T0：状态与证据索引 | 单包 `20261212`，侧车 `f7c1b039…`，旧包归档 |
| #154 | A：静态批次 | 加载期整树不可见导致生产合并 0 组；修正后推荐 Inferno 32 m / Mirage 32 m / Dustline 16 m，慢场景 +29–100%，生产默认仍为 0（关） |
| #153 | B：导出/交付契约 | 回执改为从出厂主 PCK 重建，成为强制第 5 步；真包 26 切片 + 7 个负向对照全部按预期 |
| #155 | C：移动与 AI 实验 | Current 空中可加速到满速（+5.1 m/s），Classic 系锁 30 u/s；AI 首枪延迟随 reaction 单调（0.033/0.333/1.183 s），移动靶命中差 50% |
| #156 | D：试玩验收 | 3 个套件 29/12/52 PASS；连续两场整场 `exit=0`；12 个安放回合 0 次拆弹交互、全部打 A |

报告：[R57 静态批次](R57_BATCHING_2026-12-12.md)、[R57 导出契约](R57_EXPORT_CONTRACT_2026-12-12.md)、
[R57 移动与 AI](R57_MOVEMENT_AI_2026-12-12.md)、[R57 试玩验收](R57_PLAYTEST_CHECKS_2026-12-12.md)。

证据：`D:\AgentGamePipeline\evidence\r57-20261212`（260 文件 / 417.9 MB；整场轨迹约 130 MB）。

下一片（待授权）：①在两场整场基础上定位“CT 不拆弹、T 只打 A”的根因；②三图移动路线 + 人工
盲测，决定是否切换 `modern_cs`；③A 批的批次开关在真机包上验收后再决定是否开启。

## 前批：R56 原版机制研究、客观验收与单版本交付（2026-12-12）

基线 `7a45a30dd0fe9ce5221f60f602a445e1c2033113`。当前唯一试玩包 `D:\VectorBreach\releases\VectorBreach-playtest-20261212-candidate\candidate\VectorBreach.exe`；桌面普通/环境入口与 `current-playable.json` 已指向它，`activation_allowed=false`。

R55 导出附包存在身份缺陷：收据 `shipped_import_sha256` 绑定作者冻结 `.import`，不是主 PCK 的 remap stub，三图 derived radar 实际 `source_identity_mismatch`。已按 R49 的 `build_shipped_radar_receipts.gd` 从实际主 PCK 重建附包（`f7c1b039…`），三图 `ready`、26 切片通过；主 PCK/EXE 未变。详见 `R55I_IDENTITY_2026-12-12.md`。

20261031 旧包已按单版本策略回收；逻辑 5.16 GiB，D 实测 +4.53 GB（9.39 → 13.92）；收据/哈希/说明归档在 `releases\_archive\VectorBreach-playtest-20261031-retired-20261212\`。回退按 Git `0a2968a` 重建，不保证二进制逐字节相同。

R56 固定视角性能基线（实际发布 PCK，Godot 4.7.1/Vulkan/RTX 5060 Laptop，1600×900，冻结阶段）：Dust 出生 386 FPS / A 点 98；Mirage 出生 144 / A 点 208；Inferno 出生 70 / A 点 305。帧时间与 draw calls/objects 同向，GPU 利用率约 21–43%，瓶颈方向是 CPU 提交/可见性，不是 GPU 光栅。历史 16 m 合批实验（2026-10-18）Inferno 83.83→119.58、Mirage 进攻 95.29→154.63，是下一批首选优化候选，但需重新验证自定义通道兼容性与显存/图元代价。

已知限制：PresentMon 逐帧采集需管理员；真实 EXE 的 1% low/CPU/GPU 帧时间尚未采集。R55 的 C4 安装/拆除、AI 闪光、雷达楼层、死亡观战、设置/帮助、可选环境入口、连续三图仍待人工验收；未归因的 `-1` 退出仍开放。

完整报告：[R56 研究与性能](R56_RESEARCH_2026-12-12.md)、[R55-I 身份审计](R55I_IDENTITY_2026-12-12.md)。下一片：先做 16 m 合批的当前头复验（含 1% low、显存、三图多视角），再决定是否进入生产；随后移动盲测 A/B 与动态 AI 难度实验。

## 当前批：R51 交互归属、UI输入及雷达修复

基线586b052（#147），分支fix/objective-owner-lifetime，本批自10月31日延续至11月1日。修复RoundManager/AI/Main具体actor与C4弱引用归属：死亡、释放、掉弹、回合结束取消占用；旧owner不能抢占、推进或取消新owner，接替按自己的kit重新计时。AI正常交互不再禁止本地掩护移动、开火和武器管理，本地自己交互仍受限。UI关闭后需经过松键帧才接受新的射击/开镜/交互，避免就绪点击和按住输入透传。

雷达失去合法视野后冻结最后可见位置及朝向，TTL到期清除；死亡观战的中心、高度、脚底、楼层参考和朝向统一取有效队友，切人重置楼层采样，不重复重载地图；修复北向自身和队友箭头方向。真实墙面遮挡、移动隐藏敌人、观战切人及3D forward数学回归通过。实际Vulkan八方向诊断图已查看，视觉PASS，仅覆盖雷达方向组件，不替代实际三图/普通EXE/70%FPS。

真实伤害owner测试旧版8断言失败、新版通过；Main实际掩护动作旧红/新绿。最终TacticalBomb29项及owner/UI/雷达定向检查无ERROR；Python629项通过，新增GDS格式及逐函数lint差分无新问题。完整原生运行在Main52项中仅旧C4提示断言失败：测试直接调用交互函数，缺UI关闭后的松键观察；只修测试时间线并定向重跑该项，再续跑未执行套件，未重复已通过全套。最终组合覆盖与日志/源指纹以本批delivery为准，不宣称原始中断日志包含RUN_ALL_OK。

R50的18场/182回合仍是修复前基线：47TIME中5个末样本无活T AI且静止人类T仍活，42个仍有活T AI；75爆炸末样本均有活CT AI。18场共5个安装owner残留候选按采样限制留证，不把每次TIME或爆炸都归因同一缺陷。R51尚未重跑最新整场矩阵，连续人工三图、M4/M5和70%FPS仍未通过。

Current、原地图/资源、用户设置及四份既有脏导入保持；原生import额外生成的旧作者脚本UID逐项记录、未混入提交。桌面预览runtime0a2968a未更新。本批[任务与验收](TASK_OBJECTIVE_INPUT_RADAR_2026-11-01.md)，证据D:/AgentGamePipeline/evidence/r51-20261031/，精确提交/PR/CI首查见delivery.json。不等CI、不合并；代理额度耗尽后主进程完成，未冒称并行代理仍运行。

下一片：新生产版本受影响比赛重验，优先原5个owner残留风险窗口及Mirage转点/回收时限，补连续死亡观战和雷达楼层/信息规则，再按发布门闸生成匹配源码的新包。不得沿用旧18场给R51背书。

## 前批：R50 冻结18场、182回合与交互缺陷复现

基线09592b7（#146），分支test/frozen-match-matrix。三路完成整场/依赖资格、输入时序与风险窗口、雷达及拆弹规则审查。未改生产、Current、原资源/地图；桌面20261031预览/runtime0a2968a保持，未重导大包。不等CI、不合并。

权威三图×双方×1701/1702/1703共18场、182回合完整结束；另6场Dust早期观察原样保留，总24场。初始tracked-only指纹漏原图依赖，已补21文件（level/manifest/raw/import/compiled/cache及receipt×3）并补跑原六场，不事后追写冻结证据。最终matrix-authoritative绑定18次实际启动/完成时间、源/设置、依赖前后、真实引擎及原始trace/log SHA；独立分析18/18完成资格通过。源树与原资源依赖保持。

Dust 67回合：55歼灭/5超时/4拆弹/3爆炸；Mirage64回合：29超时/35爆炸；Inferno51回合：13超时/1拆弹/37爆炸。最长活局掉弹采样跨度62/52/16秒，最长死亡活动等待108/34/11秒。死亡等待不等于UI卡死；掉弹期间行进、交战/死亡和拾取结局分别留证。静止人类+9AI有偏差，固定种子不是确定性回放，不能据次数宣布平衡通过。

轨迹完整门闸另为false：MirageCT1702、InfernoCT1702/1703各有一处跨Round End→新Live的120帧间隔（漏一秒采样）；原样保留、不补造。该限制不抹掉比赛完成，也不能称逐秒全覆盖。Python629项及Ruff/格式/Pyright通过，新作者GDS格式/lint与轻量运行通过；无生产改变，沿用R49原生16套件，不重复全套。

已复现规则缺陷：最小真实Brain/RoundManager函数中拆弹者模拟死亡后占用残留、进度停1秒、队友不能接替而炸弹钟继续；真实Dust/Inferno安装AI死亡后也观察到owner=ai/进度冻结与新carrier并存。不是把所有TIME都归因同一缺陷。Main全局交互禁本地移动/射击/换弹有源码链，实际输入待复验。就绪Button同帧just_pressed残留已复现，但Main完整因果待验。雷达失视野TTL仍实时追踪、观战取死玩家姿态、北向缺真实朝向为源码确认/运行时待修。

整场出现观战Camera3D插值warning，连续观战仍待验。主机暂停/调度异常影响wall，未放宽1200秒预算、未将wall当FPS；临时SYSTEM_REQUIRED已释放，无电源方案/屏常亮修改。114旧工具、四脏导入及用户设置保持。证据D:/AgentGamePipeline/evidence/r50-20261031/delivery.json；详见[TASK_FROZEN_MATCH_MATRIX](TASK_FROZEN_MATCH_MATRIX_2026-10-31.md)、[交互诊断](TASK_DEAD_DEFUSER_AUDIT_2026-10-31.md)及[待修总表](CURRENT_PENDING.md)。

下一片先修具体actor交互归属/死亡与C4转移清理，再并行就绪输入门闸及雷达最后可见/观战参考姿态。真实伤害全链和回归先行；生产改变后的比赛证据分版本记录。人工连续三图、M4/M5与逐图70%FPS仍未放行。

## 前批：R49 雷达身份修复、可见底图与新版试玩入口

基线 `49d99a3`（#145），分支 `fix/shipped-radar-identity`。修复R48实际导出雷达阻塞：新data-only builder从实际主PCK重新绑定shipped import与compiled字节，保留原atlas/纹理及严格核验的layout收据；主包三图没有同名radar identity，新增显式拒绝重复拥有者，保持replace_files=false。未改export_presets、原地图/纹理/布局/导航或正式Current。

RadarAtlas同时修raw/compiled共存合同：raw无export收据保留原作者import严格路径；有收据必须完整验证source/author import/atlas/level/shipped import/remap/compiled。保留raw时同时哈希原raw与compiled，任一篡改仍拒绝，完成时复查import，旧generation结果不串图。14项真实文件旧版红/新版绿，数据包优先级反例、新GDS格式/lint及独立只读审查通过。原生16套件RUN_ALL_OK、Python607项通过；后续只有作者guard/文档与发布元数据变化，不重复完整游戏套件。

一次新正常主包导出，runtime源码 `0a2968a045c127cb7eca8db60f8e4504a3a0ac18`；原四步导出的中间雷达包仅作输入，新增生成步骤替换为实际字节绑定的最终附包并通过产品26切片CPU检查。完整44项载荷/新metadata门闸通过，不使用代码覆盖层、不删除raw支持逃避校验。新包发布时同盘移动而非再复制整包，实际交付三件SHA与前后源指纹见本批export receipt/delivery。

实际普通/可选EXE三图开局共12张有效购买/战斗截图已查看，底图全部恢复；可选Inferno首次22秒图仍加载，不算购买页通过，仅该项延长等待补拍后通过。三图raw支持共存的实际PCK Vulkan检查全部atlas ready，8+9+9层及当前正确选层通过；同姿态仅隐藏底图、保留grid/markers对照有约59%–90%内圆像素贡献，不是地图覆盖率/原引擎等价或FPS。诊断冻结下观战HUD文字可能滞后，只接受手臂绑定和雷达证据，不代替连续观战流程。所有测试进程已结束，设置保持。

已按用户既有新试玩版/清旧包要求发布本地预览：`D:/VectorBreach/releases/VectorBreach-playtest-20261031-candidate`。桌面3Dgame内普通/环境两个CMD仅替换目标路径，同目录时间戳备份保留；新位置两个headless短启动及完整文件门闸通过。metadata明确仅本地试玩预览，正式18场/连续人工三图/70%FPS仍未通过，未将文件门闸自动升级为完整验收。旧20261026桌面包保留回退。

新预览通过后，按原收据复核并只删除R42、R47两份过期测试主PCK，逻辑合计7,240,997,492字节（约6.74GiB）；当前预览、旧桌面回退、原资源、支持载荷、日志及收据保留，旧候选目录留SUPERSEDED标记。114份旧工具和四份既有脏导入保持。实际删除/空间快照、发布备份、验证及提交/PR/CI首查见 `D:/AgentGamePipeline/evidence/r49-20261031/delivery.json`。

见 [raw/compiled合同](TASK_RADAR_RAW_COMPILED_2026-10-31.md)、[发货收据](TASK_SHIPPED_RADAR_RECEIPTS_2026-10-31.md)、[可见底图](TASK_RADAR_VISIBLE_BASEMAP_2026-10-31.md)。下一片冻结生产树跑正式18场并分析C4战斗/回收策略，继续人工三图、楼层切换/标记规则和固定条件性能；M4未验收/M5冻结、AI难度及原引擎效果等价仍待完成。自动窗口测试就绪后手枪12→11是既有旁项，待真人复核点击透传，尚未定因。不等CI，不合并。

## 前批：R48 完整候选、实际双入口与雷达阻塞

基线 `56b6046`（#144），分支 `build/complete-playtest-support`。三路并行完成完整支持载荷与新metadata、实际双入口/GPU、最新C4等待分段；不改生产行为、原版资源/几何或Current，不重导大主包、不切换桌面入口。

新候选保留R47三件runtime（源码756ef174），补齐约1.81GB支持文件、三图bundle及原Dust视觉GLB，44项文件清单加新build-info。35份附包builder中间文件按路径/SHA收据移到证据保存。修掉复制旧试玩说明的问题，新说明标真实runtime及未验事项，未继承旧成绩/桌面路径；后续又写入本批已确认雷达问题。原严格verify门闸在真实runtime提交的稀疏worktree通过：320份生产文件逐字节匹配export receipt，40份仅按记录SHA还原Git规范化前的LF/CRLF，runtime Git索引/工作树无改动。没有将后续文档HEAD冒充二进制来源。

实际普通EXE及可选环境EXE三图均完成菜单→购买→就绪→战斗，自有PID/HWND消息与PrintWindow截图不抢前台，12张开始/战斗图已查看。新实际PCK诊断Vulkan另完成三图角色、玩家和真实死亡后观战手臂绑定，六图已查看；诊断宿主与普通EXE证据分别标注，非原引擎等价或70%帧率验收。用户设置保持。

**新包雷达验收NO-GO**：实际双入口三图等约11秒仍无可读底图；诊断Mirage/Inferno为source_identity_mismatch、layer=-1/count0。隔离实际PCK/附包CPU只读核实三图：地图/atlas字段匹配、compiled碰撞SHA正确，但export_identity的shipped_import_sha与新PCK实际import字节不符，导出身份校验全部false。当前不是简单配色问题。完整文件门闸通过不能替代该运行时门闸，未删支持资源或弱化校验放行；下一片优先修雷达导出收据、主/附包优先级与raw共存合同。

C4最长43采样（42秒跨度）已精确拆段：前19样本旧owner有战斗/观察/撤退，距弹约5m；后24样本新owner全OBJECTIVE，采样行进下界31.246m、距弹16.961→2.201m，下一采样已拾取。无证据支持42秒全静止或末段拾取失败；原分钟级事件仍未闭环。本批无确定新生产缺陷，不按总等待秒数强制换人/无视敌人。

新工具/定向及Python607项、Ruff/格式/Pyright通过；无生产改变，复用R47原生16套件RUN_ALL_OK，不重复全套。109份旧工具、四份原有脏导入、设置及旧桌面完整包保持。新完整候选在`D:/AgentGamePipeline/evidence/r47-20261030/release/normal-export/candidate`，包含已知雷达阻塞，未激活。提交/PR/CI首查、最终哈希/验收边界见`D:/AgentGamePipeline/evidence/r48-20261030/delivery.json`。

见 [完整支持](TASK_COMPLETE_SUPPORT_2026-10-30.md)、[双入口](TASK_NEW_PACK_DUAL_ENTRY_2026-10-30.md)、[C4分段](TASK_C4_WAIT_SEGMENTS_2026-10-30.md)、[雷达身份](TASK_RADAR_EXPORTED_IDENTITY_2026-10-30.md)。不等CI、不合并。下一片修雷达实际导出身份并重新验显示，再冻结正式18场矩阵；连续人工三图、Movement-4/5、AI难度与逐图70%FPS仍待完成。

## 前批：R47 C4路线成本、最新整场与正常候选导出

基线 `97709f8`（#143），分支 `fix/c4-route-cost`。三路并行：冻结Mirage真实路径比较、闪光/回收整场采样、正常导出工具及实际候选。原资产、几何、导航数据、正式Current参数及拾取范围保持；桌面入口未切换。

独立规则缺口已红绿复现并修复：原新租约只按欧氏距离选人，近4m但绕路76.15成本者压过远8m但成本8.15者。新选举按候选实际图路径、起止连接及既有危险/通行权重比较，无路INF，所有候选使用同一掉弹目标，避免刷新时序差异；有效租约不重评不反复换人。原近距/无图规则保持，图成本不是胶囊可通行证明或预计秒数。独立只读审查无确定P0/P1；新增定向入口、原接替/拾取及全套28项炸弹AI回归通过。

原Mirage五个冻结时刻、15条查询全连通：初段静态路径owner93.99m、另外两人87.42/79.98m，末段owner11.00m反而最短。缺原选举瞬间/danger/封点，只能证明直线距离与路程不同，不能认定原一分钟事件根因。最新成本候选Mirage CT/1702整场合格，12回合5:7、1409.05模拟秒；源指纹/设置保持，零ERROR，最长Live活T掉弹43采样（约42秒跨度），仍未关闭长等待。捕获3个活AI受闪逐秒样本，不能据相邻shots判断逐发因果。内存压力使wall544.896秒偏慢，不是FPS基准；未加跑其余两图或冒充18场。

已一次正常Windows导出实际候选：EXE109071360、主PCK3620525914、统一雷达/layout附包1634192字节；运行时源码提交 `756ef174`（包含本批C4修复，后续作者工具/文档提交不追写成包源码）。收据绑定导出前后源码及实际三件SHA。附包初次在源码宿主目录看到原GLB，被旧builder身份断言正确拦截；隔离cwd后仅重试小附包成功，132字节失败件及日志保留，没有重复3.6GB主导出。新wrapper已修隔离宿主和ERROR后及时终止自有进程，真实挂死反例回归通过。实际普通EXE headless三帧启动退出0、设置保持、无ERROR；不是菜单操作/三图开局/可选环境GPU验收。

原生16套件RUN_ALL_OK通过；Python完整回归及静态最终结果见 `D:/AgentGamePipeline/evidence/r47-20261030/delivery.json`。导出包装修复只复核Python/静态，不重复无生产变化的原生套件。105份旧工具、四份原有脏导入、设置及旧桌面完整包保持。新标准三件尚缺完整support/新metadata与双入口验收，不能直接覆盖桌面；原Dust视觉GLB等旧支持载荷继续保留。

见 [成本选举修复](TASK_C4_ROUTE_SELECTION_2026-10-30.md)、[冻结图比较](TASK_C4_ROUTE_COSTS_2026-10-30.md)、[最新整场](TASK_MATCH_FLASH_OBSERVATION_2026-10-30.md)、[真实导出](TASK_EXPORT_RECEIPT_2026-10-30.md)。提交/PR/CI首查及最终验证见本批delivery.json。不等CI、不合并。下一片补齐新包完整支持清单/metadata并验证普通EXE双入口，再继续最长掉弹实际通道和冻结比赛矩阵；Movement-4/5、连续人工三图及逐图70%FPS仍待验。

## 前批：R46 AI闪光、C4实际决策链与新包门闸

基线 `5887573`（#142），分支 `feat/ai-flash-recovery-audit`。三路并行：AI闪光共享规则、C4租约/全路径只读诊断、完整试玩候选门闸。不改原资产、地图几何、导航数据、正式Current参数；不导出大包、不切换桌面入口。

闪光现在按玩家/AI实际眼位、朝向、18m距离和世界遮挡计算，保留现有玩家曝光/衰减函数。自闪及友方闪光不随友伤开关关闭；AI强度大于0.05时暂停视觉感知和射击，撤退也只瞄最后已知位置，避免追踪敌人实时位置。声音、记忆和移动继续，尚非原版CS效果等价或渐进准确度模型。旧投掷物同fixture红退出1，新版绿退出0；墙阻挡、自闪、缓存射击、重叠、到期、重置、方向/距离及撤退记忆有定向证据。初始Godot exclude属性数组副本造成自遮挡，已改完整RID数组赋值。

C4诊断记录真实租约、状态、目标、速度、完整导航路径及进度。Mirage CT/1702到达9回合2:7，但作者脚本已释放目标读取错误导致部分记录缺失，qualified_complete=false，不计正式18场。仍完整连续的32个逐秒掉弹采样中，回收者始终OBJECTIVE，路径130节点逐步下降，实际行进58.85m、距C4从28.41降至3.688m；此段是复杂绕行，不能认定静止或战斗锁住租约。原R45约一分钟段未复现，未修改生产C4规则。作者缺键和失效对象错误保留，已修安全读取并通过真实已释放Node有界回归，未第三次跑整场；下一次必要采样仍需验证新工具零错误。

新包门闸绑定已提交HEAD、生产源码摘要、实际导出收据、三件新artifact和完整冻结support清单，拒绝旧metadata、缺载荷、篡改/额外文件及未绑定bundle依赖。生产工作树/索引WIP也拒绝，不能给旧包补当前标签。10项定向测试通过；只是收据/文件一致性，activation_allowed=false，不替代真实导出、普通EXE双入口或人工验收。尚未生成新标准包，旧完整支持文件继续保留。

验证：原生16套件RUN_ALL_OK、Python592项、新工具静态检查及既有GD无新增lint债务通过。完整原生后只整理声明/测试格式与定向入口顺序，无生产行为再变；对应定向复核见本机证据 `D:/AgentGamePipeline/evidence/r46-20261030/delivery.json`。102份旧工具、四份原有脏导入、用户设置和旧桌面包保持。见 [AI闪光](TASK_AI_FLASH_RULES_2026-10-30.md)、[C4诊断](TASK_C4_RECOVERY_TRACE_2026-10-30.md)、[新包门闸](TASK_PLAYTEST_CANDIDATE_GATE_2026-10-30.md)。不等CI、不合并。下一片比较回收候选的实际可达路长及绕行必要性，再冻结比赛/正常导出候选；18场、连续人工三图、Movement-4/5和逐图70%FPS仍未放行。

## 前批：R45 C4局部通道、材质采样与可选环境GPU

基线 `85cc0f3`（#141），分支 `fix/c4-final-approach`。三路推进C4末段接近、链网多姿态采样、实际包可选环境Vulkan。两个子代理执行中断后由根代理完成测试/安全反例与GPU配套定位。本批不修改原资源/几何、导航数据、玩家Current、拾取半径或正式材质，不导出新大主包、不改桌面入口。

C4两个冻结末段位置在原Mirage碰撞上重建：向上0.82m与原坐标选择相同节点/路径，暂排除此处错层。直线2.381/2.457m，对应新查询折线含起止连接5.033/3.955m；完整胶囊横移和脚底支撑可行，非原历史下一节点/路径复原。新增仅C4回收者3m内的局部直达，须站姿、低高差、完整体积无阻挡、离散脚底近水平支持；缓存0.25秒并绑定走廊/目标，偏离、回合重置等失效，每次直达再次扫掠。失败回退原导航，未扩大普遍2.2m规则。

同一真实物理拾取fixture，旧AI退出1，新候选30帧内拾取、退出0；墙/低顶/无地面/高度差/蹲姿/缓存偏离和重置均有反例。TacticalBombTests26项、原生16套件RUN_ALL_OK、Python582项、新GDS格式/lint及旧GD无新增lint债务通过。独立只读审查无确定阻塞缺陷，保留0.2m离散中心支持和固定静态地面缓存边界。

最新冻结源码Mirage CT/1702整场通过，10回合3:7，1138.617模拟秒/269.235秒wall，source+harness+设置保持。本次仍有61个逐秒活局掉弹采样（第7回合，剩66.2→6.2秒），约一分钟，不能宣布原长延迟闭环。R44的50样本在另一回合，不能把差异当严格因果比较。本批只证实局部通道与拾取改善，下一步需记录真实回收租约持有人、状态/目标、完整路径和进度，查较长上游等待；正式18场矩阵仍未完成。

链网9个离散相机姿态/27图，保持产品光照与原纹理/scissor0.5，比较关闭/A2C0.25/隐藏。固定ROI相对hidden的阈上像素贡献减少约9.5%–13.9%，不是几何覆盖率或原引擎等价，未启用正式候选；连续运动、三角UV对齐及原客户端参考仍缺。

实际R42主PCK/雷达附包+旧bundle在诊断Vulkan宿主中三图配置、角色、玩家手臂和真实死亡后第一人称观战手臂绑定全部通过，六图已查看，进程均退出0。Dust初始拒绝源于诊断漏带旧完整清单本来保留的313MB原视觉GLB，原对齐SHA校验正确拒绝；补齐经旧build-info及alignment双SHA核验的原字节后通过，不是GPU上传损坏。临时数据桥接包已按哈希清理，保留原载荷和日志。实际子viewport1600×900/MSAA0、root MSAA1；只是旧包兼容性，不含本轮AI、不等于普通新EXE或原引擎画质/70%FPS验收。

按用户要求重整CURRENT_PENDING为当前总表，删重复批次摘要及“雷达没有真实底图”等旧表述，保留可玩性、规则/效果等价、UI/观战、性能和新包的实际门闸；历史证据继续在PROJECT_STATUS和任务文档。99份旧工具、四份原有脏导入、设置及旧桌面包哈希保持。

见 [C4末段](TASK_C4_FINAL_APPROACH_2026-10-29.md)、[材质采样](TASK_MATERIAL_SAMPLING_2026-10-29.md)、[可选环境GPU](TASK_OPTIONAL_ENV_VULKAN_2026-10-29.md)、[当前待查总表](CURRENT_PENDING.md)。本机证据/提交/PR/CI首查：`D:/AgentGamePipeline/evidence/c4-approach-20261029/delivery.json`。不等CI、不合并、不更新桌面包；下一片优先上游回收状态/路径进度复现，并冻结候选做正式矩阵和普通EXE双入口交付验证。Movement-4未验收/Movement-5冻结、连续人工三图、逐图70%FPS仍待完成。

## 前批：R44 回收任务修复、材质核对与可选入口

基线 `fdba4e3`（#140），分支 `fix/dropped-c4-recovery`。三路并行：回收任务规则修复、Dust遮棚原材质定位、实际标准包可选入口预检。只改AI回收规则及对应测试；地图/导航数据、拾取半径、Current移动、原版资产和正式材质未变，未导出新大包或改桌面入口。

已修复独立可复现的回收任务缺口：近处但图不连通的活T不能再仅凭距离占有任务；旧回收者报告不可达/受阻时允许连通队友接替。保留无导航图/近距原行为，稳定有效任务不重复A*；无候选时由C4共享约0.5秒重试冷却。回收说明改为实际回收C4，避免旧跟随文案。最终fixture在旧AI下两个关键断言失败，在新AI下TacticalBombTests24/24通过，含真实移动拾取，失败日志/源码还原哈希保留。

**纠正R43原事件描述：Mirage是回收延迟约71秒，非全回合无人回收。** 原16620帧剩3.18秒已由T5拾取，随后超时；route_points是巡逻路线，最近T末段实际仍有3个导航节点。此次独立任务修复不等于原事件根因闭环。冻结修复后同地图/CT/1702再跑一整场：14回合含加时、6:8，source+harness/settings身份稳定；新样本最长活局掉弹为50个逐秒样本（第6回合，剩52.38→3.38秒），仍偏长。旧样本71个样本在第3回合，不能把跨回合差异或同seed当完全相同输入的因果证明。R43三图样本属于修复前版本，不计本头正式18场矩阵。

Dust遮棚浅色骨架已由逐材质隐藏截图定位为dust_awning_fabric_frame_01；原PNG是RGB、原VMAT/glTF不透明，运行时transparency0匹配，排除骨架Alpha丢失。原纹理包含锈斑/孔点，不删除原网格或补伪Alpha。共面重复、远距过滤及链网运动/多距离alpha AA仍待验证，未修改正式材质。

R42实际标准EXE用三图绝对bundle路径进入controlled-game，headless短启动退出0、无ERROR，设置保持；隔离挂实际产品主包/附包，用产品输入合同验证三图五类环境输入大小/SHA/VPK/依赖通过。首次作者probe误引Main/autoload失败保留，最终与实际EXE独立证据通过。尚未验GPU上传、角色/第一人称与死亡观战手臂效果，R42包不含本轮AI修复，不能激活为R44新包。

验证：Python582项、原生16套件RUN_ALL_OK、AI定向24项及旧AI最终fixture反证；新增GDS格式/lint通过，既有AI/测试lint差量无新增债务；独立AI增量审查未发现确定阻塞缺陷。全套期间只对新增长行换行，未改行为，无需重复全套。97份旧工具、原有四脏导入、设置与桌面包哈希保持，65份生成作者UID归档。见 [回收修复](TASK_C4_RECOVERY_2026-10-29.md)、[遮棚核对](TASK_DUST_AWNING_2026-10-29.md)、[可选入口](TASK_OPTIONAL_RELEASE_ENTRY_2026-10-29.md)。提交/PR/CI首查：`D:/AgentGamePipeline/evidence/c4-recovery-20261029/delivery.json`。

下一片冻结掉弹末段角色/实际下一节点与路径，对比C4原位置及向上0.82m目标的图投影、胶囊通道/地面与拾取范围，定位长回收延迟；并行继续材质多距离与可选入口Vulkan验收。18场正式矩阵、连续人工三图、逐图70%FPS仍待验；M4未验收/M5冻结，不等CI、不合并、不替换桌面包。

## 前批：R43 材质原通道、交付合同与三图完整样本

基线 `19291ac`（#139），分支 `fix/dust-surface-release-audit`。三路并行完成材质归因、交付范围核对、最新源码整场样本。本批只新增作者工具/测试/文档，生产脚本、配置、Current、原资产及几何未变，未再次导出或替换桌面试玩包。

Dust II右门的点状层已定位到原链网材质，并在Godot内部截图复现，排除Windows截图独有问题。原GLB保存的VMAT启用Alpha Test、阈值0.5、边缘强度1；原RGBA纹理Alpha0–255，运行时裁切阈值同为0.5，但alpha AA关闭。已保留原参数、纹理SHA、Alpha直方图及小图，完成仅链网alpha-to-coverage edge0.25/0.4候选截图。源EdgeStrength不能直接映射到Godot edge；单距离静帧不足选定参数，未启用正式材质。遮棚细点仍待具体材质/重叠面/采样核验。

实际最新生产源码三图各完成一场真实规则自动样本：Dust II T/1701，12回合5:7；Mirage CT/1702，14回合含2加时6:8；Inferno T/1703，8回合1:7，共34回合。源码及实际harness前后指纹、设置哈希保持，暂停恢复/换边/结算门闸通过。另保留120秒未完成样本，未计完整。这里是新增三场，不冒充原固定种子18场矩阵验收；静止人类/headless不替代人工手感或Vulkan帧率。

**P1待复现候选：Mirage第3回合掉弹71秒无人回收。** R44补充：此为当时待核表述，原剩约3秒时已回收；route_points也不是实际导航路径。当前裁定见上方R44。 全段Live，T仍3–4人存活，均非携弹；末最近约2.38m，路线点0，记录无可达路线/局部往返，最终CT TIME。跟随携弹队友的理由也可能是未更新的显示状态，不能单凭该字符串认定实际执行跟随。必须冻结掉弹与角色/碰撞状态，核查真实可达性、回收者租约和路径失败后接替；不以欧氏距离当可达证据。三图钱范围合法不证明无滚雪球；观战Camera3D插值warning及超时比例继续列观察。

交付只读核验：最新标准三件包缺旧可选环境入口、三图candidate-inputs、说明和新元数据，不能直接覆盖旧完整试玩包。新工具逐文件绑定两边哈希，要求EXE/主PCK/雷达PCK三件齐全，缺新主包不能静默沿用旧包；4项门闸测试通过。保守计划44项共5,539,096,805字节，支持载荷1,807,919,675字节；只生成计划，stage_allowed=false，未复制多GB包或变更桌面入口，旧支持文件未当垃圾删除。

Python582项、新Python Ruff F/格式/Pyright、新GDS格式/lint通过；无生产变化，复用R41原生16套件结果。92份旧工具、原有四脏导入、用户设置、桌面包哈希保持，未遗留测试进程。见 [Dust材质归因](TASK_DUST_SURFACE_PIXELS_2026-10-29.md)、[交付范围](TASK_RELEASE_SCOPE_2026-10-29.md)、[三图整场证据](TASK_MATCH_BATCH_READINESS_2026-10-29.md)。提交/PR/CI首查及证据：`D:/AgentGamePipeline/evidence/dust-release-audit-20261029/delivery.json`。

下一片先复现Mirage掉弹回收与路径失败接替，再修具体规则并回归；并行继续链网多距离/运动采样和遮棚定位、可选环境入口新包验收。18场正式矩阵、连续人工三图、逐图70%FPS仍待完成。M4未验收/M5冻结；不等CI、不合并、不更新试玩入口。

## 前批：R42 标准新包、图形边界与碰撞分块评估

基线 `0b98bc9`（#138），分支 `build/standard-release-map-check`。三路并行完成标准导出、图形开局取证与原三角分块实验。本批仅新增作者工具和文档，无生产脚本、配置、地图或资产变更。

一次正常Windows Desktop release导出：EXE109,071,360字节、主PCK3,620,471,578字节、统一雷达/布局资产附包1,634,192字节。未使用诊断主场景或代码覆盖层。实际新PCK的产品RadarAtlas隔离检查三图26切片通过，附包绑定实际compiled collision身份；这不等于正常菜单三图开局通过。用户提供前台时段后，实际标准EXE三图正常菜单→开始→购买→就绪→战斗的六张截图已查看，通过短时开局验收。此前焦点失败保留；Mirage最终图改用自有窗口PrintWindow。桌面试玩包未替换，完整比赛与画质性能尚未放行。

Inferno最大wood碰撞的1,438,118个原三角按重心分13块，索引、绕序及原序位级重建完全一致。64对射线/胶囊布尔查询相同；不证明接缝、法线或实际Player求解等价。最大挂接1682.696→569.549ms，但分桶+创建+挂接合计1994.989ms，高于原1682.696ms，因此不接入正式碰撞。后续若评估预烘焙分块，必须另验缓存身份、总加载与实际玩家接缝路线。

Python575项通过；新Python Ruff F/格式/Pyright、新GDS格式/lint通过；独立只读审查未发现确定阻塞缺陷。生产树未变，复用R41原生16套件RUN_ALL_OK，不重复全套。89份旧工具、四份原有脏导入、设置与桌面包哈希核验保持，61份新生成作者UID已归档。先前清理释放约10GiB，本次仅保留一次新标准导出；当前D盘约9.4GiB可用，新包开局补验后，旧R40大PCK按独立哈希收据清理，原始资产、日志和桌面包保留。

见 [标准导出](TASK_STANDARD_RELEASE_MAP_CHECK_2026-10-29.md)、[图形验收边界](TASK_STANDARD_RELEASE_GRAPHICAL_2026-10-29.md)、[原三角分块](TASK_EXACT_TRIANGLE_SPLIT_2026-10-29.md)。提交/PR/CI首查及产物哈希：本机 `D:/AgentGamePipeline/evidence/standard-release-20261029/delivery.json`。

下一步优先排查Dust II截图细面的点状像素，再完成候选包交付范围核对与替换试玩包；三图完整比赛/人工手感/性能验证继续推进。18场完整比赛、连续人工三图、逐图70%FPS继续待验；M4未验收/M5冻结，Current与原版几何保持。不等CI、不合并、不替换桌面试玩包。

## 前批：R41 导出路网身份修复与release候选开局

基线 `1730994`（#137），分支 `fix/exported-layout-identity`。ClassicMatchLayout原字节存在时继续严格原sha校验，不会因错误而回退；原字节缺失时，新ExportedLayoutIdentity绑定原冻结清单/来源sha/关卡sha、实际remap、导入sidecar和compiled collision字节。input_stamps纳入实际验证文件，原路线/几何/布局内容不改。实际PCK导出身份24检查、原字节严格路径6检查通过，统一固定雷达附包包含三份layout收据及原雷达数据，无产品脚本/碰撞重复。

实际release二进制组装候选三图最终均EXIT0：editor=false、game_started=true、load_failed=false、雷达ready；Dust4.052s/Mirage1.658s/Inferno10.519s。诊断loader在_init先挂实际产品PCK和两个精确身份脚本覆盖层，使用原路径remap解决旧compiled preload缓存；生产bootstrap自动挂统一固定附包，无手工第三layout包或门闸绕过。两份源码sha逐一匹配，用户设置字节未变。此证明实际release引擎+实际旧PCK+本次修复的组装候选；尚非最终重新标准导出/UI/完整比赛验收。初期_enter_tree太晚、release assert剥离及脚本别名缓存失败均保留。

Inferno缓存HIT49的碰撞节点分析：wood_001含1,438,118三角，shape赋值29.22ms，挂接2039.727ms；concrete_002含714,175三角，挂接602.995ms；前两项占全部49mesh挂接3037.099ms的88.5%。另测未缓存wood创建1586.928ms且faces与缓存完全相同，该成本不能加到实际缓存命中路径。测量区间包括树通知和物理注册，未冒称C++内部归因。保留原三角的空间分块仅为后续独立候选提案，未改正式碰撞。

Python575项、原生16套件RUN_ALL_OK、新文件格式/lint及既有ClassicMatchLayout无新增lint债务通过。85份旧工具、四脏导入、设置和旧包保持，生成作者UID归档。见 [导出身份合同](TASK_EXPORTED_LAYOUT_IDENTITY_2026-10-29.md)、[release开局](TASK_EXPORTED_MAIN_ACCEPTANCE_2026-10-29.md)、[mesh耗时](TASK_COLLISION_MESH_COST_2026-10-29.md)。证据/提交/PR/CI首查：本机 `D:/AgentGamePipeline/evidence/exported-layout-20261029/delivery.json`。

下一步最终标准导出三图图形开局与统一附包交付，再独立评估保留原三角的碰撞分块峰值与接缝/支撑语义。18场完整比赛、人工三图和70%FPS继续待验；M4未验收/M5冻结，Current/原资源几何保持，不等CI、不合并、不替换桌面试玩包。

## 前批：R40 自动挂载与真实包开局阻塞

基线 `dea0af0`（#136），分支 `feat/radar-pack-bootstrap`。新增首个autoload，实际导出运行时自动检查EXE旁固定VectorBreach-radar.pck；源码/编辑器跳过，缺失/坏头回退，以replace_files=false禁止覆盖主包已有资源。定向正负与禁止覆盖检查通过；标准产品PCK+附包三图26切片通过。一次新标准release导出已完成；实际release EXE副本配极小诊断主项目证明editor=false、生产autoload自动mounted及三图26切片，最终日志无ERROR。模板禁用路径覆盖，初期--script超时/--main-pack失败及诊断cache缺失错误保留。该诊断启动不等于正常产品Main成功，不更新桌面试玩包。

**发布阻塞P1**：实际产品PCK的三图Main均被ClassicMatchLayout正确拒绝。manifest存在、raw collision GLB缺失，input_stamps对原文件open失败且load_authored原sha为空，不能满足冻结路网身份；compiled remap有效及雷达收据通过不能代替该独立合同。headless按设计隐藏经典选图，探针明确注入完整选项后走真实start，并未绕过布局门闸。三图最终拒绝收据/预期EXIT2已保存，不能宣布新包可玩。

Inferno真实Main加载分段单次11.11秒：visual_scene4.64s、collision_shapes3.78s，约76%；最大单mesh原子碰撞工作1.60s。碰撞缓存已命中，材质修复最高148ms非主要瓶颈。未冒险改原几何或碰撞规则。

完整Python575项、原生16套件RUN_ALL_OK、新GDS格式/lint通过；82份旧工具、四脏导入、用户设置和旧包保持。见 [自动挂载](TASK_RADAR_BOOTSTRAP_2026-10-29.md)、[包内开局阻塞](TASK_PACKAGED_MAIN_2026-10-29.md)、[加载分段](TASK_LOADING_PHASES_2026-10-29.md)。提交/PR/CI首查及产物在本机 `D:/AgentGamePipeline/evidence/radar-bootstrap-20261029/delivery.json`。

下一批P1先为ClassicMatchLayout建立绑定实际导出碰撞字节的身份合同，保留原冻结清单/原路线/原几何和拒绝门闸，再验证真实EXE三图开局；之后再拆解最大碰撞mesh与视觉等待。18完整比赛、人工三图和70%FPS仍待验，M4未验收/M5冻结，不等CI、不合并、不放行候选。

## 前批：R39 标准主PCK、碰撞依赖与Main开局

基线 `98d170c`（#135），分支 `build/radar-final-pack`。本批仅新增三份作者工具及文档，未改运行时/preset/资产。实际标准Windows主PCK为3,620,438,302字节，针对该PCK导出字节生成资产附包1,631,716字节；不重复产品脚本、原GLB或compiled collision。空项目挂载两包，以产品导出的RadarAtlas验证三图26切片通过。EXE自动挂载附包尚未接入，不能算正式发布整合完成。

实际主PCK空项目隔离加载三图碰撞场景，无本地源回退、无缺依赖错误；mesh50/39/49，shape35/39/49，32条射线分别命中32/32/30。按Graybox相同mesh fallback生成碰撞，不替代完整地图导航/全游戏验收。

真实Main正常选图/开始流程三图Vulkan通过，选图均未加载；开局到game_started4570.695/2704.548/10138.460ms，到雷达绘制4582.673/2742.066/10201.704ms（晚11.978/37.518/63.244ms），来源校验在加载期间完成且代次稳定。截图在真实ready关闭购买页后已查看。计时不含引擎启动、本地碰撞缓存存在，非冷启动/GPU时间戳/FPS。未注入失败取消E2E。

Python575项、新GDS格式/lint及保护核验通过；无生产变更，复用R38最终原生16套件结果。79份旧工具、四脏导入、设置和旧包保持，生成UID归档。见 [最终PCK](TASK_RADAR_FINAL_PACK_2026-10-29.md)、[碰撞依赖](TASK_COLLISION_PACK_DEPENDENCIES_2026-10-29.md)、[Main开局](TASK_MAIN_RADAR_STARTUP_2026-10-29.md)。提交/PR/CI首查及产物哈希在本机 `D:/AgentGamePipeline/evidence/radar-final-pack-20261029/delivery.json`。

下一步附包自动挂载、主PCK真实开局及Inferno主要加载阶段分解；实际EXE/人工三图/18完整比赛/70%FPS继续待验。Current/原资产几何保持，M4未验收/M5冻结，不等CI、不合并、不替换桌面包。

## 前批：R38 导出身份、预热与首次落地复核

基线 `e0bd468`（#134），分支 `feat/radar-export-identity`。原GLB存在仍严格核对原sha/import；原字节在导出包缺失时，新增构建收据绑定原来源/import/关卡/atlas、实际remap与compiled collision字节sha。资产构建器不放产品脚本或原GLB；隔离实际PCK三图26切片通过，缺碰撞/缺收据/陈旧compiled哈希均拒绝。包135,447,680字节（此前359,490,460），雷达/收据附加约1.65MB；最终主包应复用已有compiled collision，不能直接再附135MB。完整compiled scene依赖实例化、真实最终导出生成收据及EXE验收仍待完成。

实际开局加载前启动同一RadarDisplay校验，加载完成确认序号，失败取消；选图不触发。根整合审查发现Main加载期间旧快照会覆盖预热的P1，已修复待预热仅接受地图+序号双匹配快照，校验中/ready后/同图旧序号/错图同序号均回归。Inferno独立HUD Vulkan单次配对首次可见730.472→254.639ms，ready710.408→0.822ms；不是完整Main开局/GPU或总启动验收。

按原首落门闸复核三图Current60Hz各一个冻结样本：首落水平误差0.793/1.214/0.277m、支撑射线3/1/4，1.6m半径与0.18m高度容差内通过。纠正R37以180tick末尾位置判断到达的歧义；不替代三方案双频/M4/人工验收。

雷达176项及预热生命周期定向通过，最终Python575项/原生16套件与静态结果、提交/PR/CI首查见本机 `D:/AgentGamePipeline/evidence/radar-export-identity-20261028/delivery.json`。初版原生通过后因修复旧快照生产行为再次执行最终全套，保留两份日志；纯identity函数抽取及早期mutablemanifest回归均记录边界。74份旧工具、四脏导入、设置/旧包保持；test_real_radar属于明确授权更新。

见 [导出身份](TASK_RADAR_EXPORT_IDENTITY_2026-10-28.md)、[预热](TASK_RADAR_PREWARM_2026-10-28.md)、[首次落地](TASK_PLAYER_RADAR_ARRIVAL_2026-10-28.md)。下一步最终主PCK导出/依赖与Main完整开局可见时间验证，随后整场AI/经济/观战回归；18场完整比赛、连续人工三图和70%FPS仍待验。M4未验收/M5冻结，Current/原资产几何不改，不等CI、不合并、不发包。

## 前批：R37 完整玩家楼层、Vulkan延迟与隔离打包

基线 `f8cda2d`（#133），分支 `test/radar-player-package`。本批仅新增作者探针与文档，未修改运行时代码、配置或资产。完整Player沿既有冻结输入获得三图各180帧/共540帧60Hz轨迹，每图一次起跳、最终着地，层号Dust2–3/Mirage4–5/Inferno5–6；末尾水平目标距离1.147/0.450/1.274m，未使用原首落资格门闸，不认定路线到达/M4/人工验收。

实际Vulkan绘制墙钟测量：首次底图164.178/134.445/809.322ms，来源校验139.594/103.435/783.098ms；相邻冷层26.528/29.848/24.075ms，缓存8.226/8.901/4.899ms，最大HUDupdate2.258/3.024/2.683ms。三图最终截图已查看。此为CPU墙钟到frame_post_draw，不是GPU时间戳或70%FPS，探针高度切换不等同实走。

隔离空项目挂载实际诊断PCK，三图26切片通过，缺片负例拒绝；39文件/359,490,460字节主要为原碰撞GLB。诊断包含用于验证的脚本，禁止直接附入正式产品；标准导出仍未证明保留原GLB/PNG/.import字节身份，需正式整合方案，不能只加PNG过滤或重复附加359MB。

Python575项、全部新脚本格式/lint通过；本批无运行时或基础设施配置变更，复用R36原生16套件结果，不重复完整原生。71份旧工具、四脏导入、设置/旧包保持，初始解析/控制未开启与Vulkan低层初轮证据保留。见 [玩家轨迹](TASK_PLAYER_RADAR_ROUTES_2026-10-28.md)、[Vulkan测量](TASK_RADAR_VULKAN_TIMING_2026-10-28.md)、[打包](TASK_RADAR_PACKAGE_2026-10-28.md)。提交/PR/CI首查：本机 `D:/AgentGamePipeline/evidence/radar-player-package-20261028/delivery.json`。

下一步：正式资源包身份/重复原GLB成本方案与首次校验等待优化，复核完整Player的输入/到达门闸。完整三图人工、18场比赛与70%FPS继续待验，M4未验收/M5冻结；Current/原版资产几何不改，不等CI、不合并、不发包。

## 前批：R36 雷达异步切层与低顶/楼层证据

基线 `a1d090d`（#132），分支 `perf/radar-layer-streaming`。PNG读盘/哈希/解码移至单个后台worker；主线程仅创建纹理，保留两张缓存，generation与request serial拒绝过期地图/切片结果。171条原生定向检查通过；三图headless首次请求最高237/96/83µs，主线程poll与纹理创建最高452/489/476µs，缓存最高46/16/11µs；不等同GPU帧预算通过。Mirage Vulkan截图已查看；作者探针修正为同时等待来源与异步纹理就绪。

新增实际低顶物理回归12条，AI合计371检查通过：低顶下拒绝站起并保留限速/脚底，移除后恢复站立。现有实现有效，未修改TacticalActor。三图原碰撞胶囊探针仅4条轨迹：Mirage两条到达，其中一条楼层4→5；Inferno两条阻挡/部分到达，Dust II限定采样无有效边。没有完整Player台阶逻辑，明确不认定三图实走通过。

完整Python575项、静态检查及原生16套件最终记录见本机 `D:/AgentGamePipeline/evidence/radar-layer-streaming-20261028/delivery.json`。68份旧工具、四脏导入、设置和旧包保持；两份原雷达作者工具是明确授权的异步合同适配。见 [异步切层](TASK_RADAR_STREAM_2026-10-28.md)、[楼层探针](TASK_RADAR_FLOOR_ROUTES_2026-10-28.md)、[低顶回归](TASK_AI_LOWTOP_2026-10-28.md)。不等CI、不合并、不发包。

下一步：使用完整Player与冻结有效路线补Dust/Inferno楼层证据，验证真实GPU切层帧时间、首次可见延迟及打包PNG；人工手感、AI复杂路线/难度、18场完整比赛、连续人工三图及逐图70%FPS继续待验。Current参数/原资产几何保持，M4未验收/M5冻结。

## 前批：R35 雷达重载、AI蹲姿交战与跳高归因

基线 `eda13b6`（#131），分支 `fix/radar-ai-transition`。真实地图加载序号接入雷达，同ID重载清空纹理/楼层并重新校验，generation隔离旧异步证明；133条定向检查通过，Mirage Vulkan HUD截图已查看。26张底图headless冷切层最高Dust II48.426ms/Mirage14.713ms/Inferno19.109ms，缓存命中最高38/17/17µs；同步冷解码仍有卡顿风险，不能算GPU帧预算或70%FPS验收。

AI真实夹具复现4条失败后修复路线蹲姿残留：在战斗计时器更新后、移动之前同步姿态，保留显式战斗蹲；359条定向检查和TacticalBot35项通过。12条既有真实跳跃轨迹的离线分析，预测双频普通跳高差21.4028/28.5739/32.4556mm，与实测差异不足0.002mm；主要来自现有起跳/重力离散积分顺序。下降贴地捷径单列，未改Player/参数或启用新候选。

完整Python575项及静态检查通过；原生16套件最终状态、提交/PR/精确HEAD CI首查见本机 `D:/AgentGamePipeline/evidence/radar-ai-transition-20261028/delivery.json`。旧工具、四份脏导入、用户设置和旧包保留。见 [雷达重载](TASK_RADAR_CACHE_2026-10-28.md)、[AI蹲姿](TASK_AI_CROUCH_TRANSITION_2026-10-28.md)、[跳高归因](TASK_JUMP_RATE_ANALYSIS_2026-10-28.md)。不等CI、不合并、不发包。

下一步：优先处理雷达冷解码卡顿并实走楼层边界；AI低顶站起/复杂路线仍待验。人工评分、Movement-4验收/Movement-5、最新头18场完整比赛、连续三图与逐图70%FPS继续待验，正式Current与原版资产几何保持。

## 前批：R34 玩家实测、三图真实雷达、AI共享限速

基线 `4bd2291`（#130），分支 `feat/movement-radar-ai`。三路独立实现：真实Player/WeaponSystem完成三方案×九动作×60/120Hz的54份测量；三图从原碰撞几何生成26张1536²高度切片，v4保留低亮全高度道路参照、突出当前层，脚底校准/空中保持起跳层/缺失回退；AI接入共用枪型、姿态、镜态限速与受击/水域修正，并修复quiet路线进入交战后的静步状态残留。正式Current、Player参数、原版地图几何与旧包保持。

完整普通Python **575项**、静态检查通过；原生16套件前9套落盘通过，中断后仅补跑后7套，最终结果见本机交付收据。定向AI351、雷达116检查通过；Mirage/Inferno v4 Vulkan HUD截图已人工查看。60份旧工具、四份既有脏导入、用户设置和试玩包哈希保护。证据及PR/精确HEAD CI首查记录：`D:/AgentGamePipeline/evidence/movement-three-lanes-20261028/delivery.json`，不等CI、不合并、不发包。

见 [玩家实测](TASK_MOVEMENT_FEEL_MEASURE_2026-10-28.md)、[真实雷达](TASK_REAL_RADAR_2026-10-28.md)、[AI共享限速](TASK_AI_SHARED_MOVEMENT_2026-10-28.md)。60/120Hz普通跳高仍差21–33mm，不能视为频率等价验收；人工评分、雷达三图实走/切层性能、AI完整运动/难度及旧蹲姿路线状态调查仍待完成。Movement-4未验收、Movement-5冻结；最新头18场完整比赛、连续人工三图和70%FPS仍待验。下一批先做雷达实走与切层预算、AI蹲姿转换复现，玩家参数留待人工裁定。

## 前批：Movement-4 R33 真实武器上下文与双频采样

基线 `2e2d804`（#129），分支 `audit/movement-weapon-observation`。新增独立作者武器观察入口，复用真实WeaponSystem/TacticalEquipment，记录AWP镜/非镜、AK、刀、最终限速、FOV和实际速度；Current保持原样，不修改正式参数或几何。严格收据审核补齐全会话帧序、时钟、重试/切点和频率。

审计补跑旧入口15份收据，6份60Hz通过、9份120Hz含启动60Hz样本被拒绝；旧宽门闸结果不算严格双频通过。新入口在创建玩家前完成3个稳定物理tick预热，运行中频率不符立即退出。新包三图×三方案×60/120Hz共**18场技术冒烟**全部通过，含真实移动/起跳、6种AWP镜/姿态组合及AWP→AK→刀→AWP；这不是18场比赛。

完整普通Python **559项**、原生全套 `RUN_ALL_OK`、真实武器188检查及静态检查通过；Mirage Modern/120Hz Vulkan原图窗口与公共启动器通过，截图已查看。53份旧工具、四脏导入、设置和包保持；本机 `movement-weapon-observation-20261028/` 保存失败、新矩阵和最终交付。导入新生成UID独立归档，不混入提交。

见 [R33结果与入口](TASK_MOVEMENT_WEAPON_OBSERVATION_2026-10-28.md)。新入口提供S4真实上下文，但九格人工仍pending；旧移动入口S4仍blocked。**Movement-4未验收、Movement-5冻结。** 下一步九格人工对照并记录偏好；AI/最新头18场比赛/连续人工三图/70%FPS仍待验。原图/正式Current/包不改，不等CI、不合并、不发包。

## 前批：Movement-4 R32 最新资格与人工观察入口

基线 `666fb39`（#128），分支 `audit/movement-current-acceptance`。重新执行原来源验证器，冻结15个三图类别/45份正式方案参考，另保留1个历史站点：动作15/15，9类跳跃通路、6类走路对照；不是整图覆盖率。修复 native/queued 同轨迹对照混用歧义和空首落证据门闸，保留原输入与旧失败。

新增作者人工观察入口和九份冻结地图/方案清单，启动前复算来源；方案固定，采集实际位置/速度，人工评分全待填，开镜另受完整武器场景阻塞。完整普通Python **537项**及新文件静态检查通过。原生运行结果、提交/PR/CI首查见本机 `movement-current-acceptance-20261028/`。47份旧工具、四脏导入、设置和旧包保留。

见 [本批合同与边界](TASK_MOVEMENT_CURRENT_REGISTRY_2026-10-28.md)、[观察入口](TASK_MOVEMENT_CURRENT_OBSERVATION_2026-10-27.md)、[人工评分合同](TASK_MOVEMENT_HUMAN_ACCEPTANCE_2026-10-27.md)。**Movement-4未验收、Movement-5冻结。** 下一步按九场合同实际试玩，不再重复已闭环助跑搜索。正式Current/原图/包不改，不等CI、不合并、不发包；人工/AI/18场/连续三图/70%FPS待验。

## 前批：Movement-4 R31 Inferno三方案通路与支撑边界

基线 `a0c40e6`（#127），分支 `audit/movement-clear-boundary`。并行完成Inferno原rise_03/04有界输入和作者候选物理边界。93次有效回放后，rise_03同原起点/目标/几何的Legacy、Modern、Current均取得双频真实助跑/首次落地/身体通道/配对控制资格，动作15/15、通路8/15→9/15。Current按序选择0.25s反向制动，不改原半径、正式参数或旧失败。

真实陡面、低顶台沿姿态/失支撑、开关与环境回退124条原生断言通过；完整Python **516项**、Python格式/F/Pyright零错误及GDScript检查通过。新增测试接入现有CI发现模式；派生收据误入来源哈希的问题已修复，原资格与回放保持。四脏导入/设置/39份旧来源/包保持。见 [R31结果与后续](TASK_MOVEMENT_CLEAR_BOUNDARY_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-clear-boundary-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片汇总最新有效三图选点/输入/资格和人工观察入口，不再重复已闭环助跑搜索。正式默认/原图/旧失败/试玩包不改；原机人工手感、候选更广接触、AI/18场/连续三图/70%FPS待验，不等CI、不合并、不发包。

## 前批：Movement-4 R30 原目标新输入与实际链身体查询

基线 `11b2362`（#126），分支 `audit/movement-support-input-chain`。并行完成Mirage真实支撑候选的新输入18次回放和Inferno完整胶囊链查询。Mirage三种预声明时序6/6首次支撑落入原目标，12控制均未到，最小新输入余量约179mm；与旧Dust II/Inferno组合的新版本6/6，原冻结输入4/6失败及采用NO-GO保持，正式默认不改。

Inferno78条实际段+70比较弦最终748查询（另748格式化前证据保留），57实际段清空、21重叠，两路线仍unproven；内部转向未消除旧非清空帧，停止重复这两条接触路径。完整Python **497项**、新原生8断言、Python格式/F/Pyright零错误、三份GDScript检查通过；四脏导入/设置/32份旧来源/包保持。见 [R30整合结果](TASK_MOVEMENT_SUPPORT_INPUT_CHAIN_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-support-input-chain-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 动作15/15、通路8/15保持；下一片对原已有清楚通道的Inferno rise_03/04冻结有界三方案输入，不改目标或原图。新作者输入集通过不等于全局采用，原机/人工、AI/18场/连续三图/70%FPS待验；不等CI、不合并、不发包。

## 前批：Movement-4 R29 真实贴地支撑、Legacy助跑与滑动链

基线 `4e9152b`（#125），分支 `audit/movement-snap-support-slide`。并行完成真实引擎支撑作者修复、Legacy提前起跳、Inferno内部滑动记录，共53次玩法回放。支撑/落地事件同帧一致，Mirage双频首落差21.677→0.00382mm、Inferno15.587→0.11446mm；但Mirage原输入两频首落超原半径约24.54mm，候选4/6首落，正式采用仍NO-GO。原输入/目标/正式参数均不改。

Legacy0.15s起跳双频动作/通道/首落/控制通过，复算同几何Current+Modern报告后Mirage助跑三方案闭环，动作15/15、通路7/15→8/15。Inferno两条新回放与原轨迹相同，起跳至首落70/70帧API位移链闭合，未获得完整几何资格。完整Python **485项**、新原生夹具36断言、Python格式/F/Pyright零错误、七份GDScript检查通过；四脏导入/设置/旧来源/包保持。见 [R29整合结果](TASK_MOVEMENT_SNAP_SUPPORT_SLIDE_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-snap-support-slide-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片为真实支撑后的Mirage单列原目标新输入版本，Inferno检查已闭合空中链的完整身体与恢复范围；Legacy助跑不再列缺项。正式默认/原图不改，不等CI、不合并、不发包；原机/人工、AI/18场/连续三图/70%FPS待验。

## 前批：Movement-4 R28 贴地状态、实际通道与分方案助跑

基线 `602e0bc`（#124），分支 `audit/movement-contact-observed-routes`。三线并行：Mirage新8组有效查询定位同刻custom snap后grounded到下一物理帧才更新，解释首落1/120s记录差，未改正式snap或原半径；Inferno两条实际阶段折线76段、233次完整胶囊查询仍未证明清空。原始重叠查询和计数修正前证据保留，不把查询算比赛或玩法通过。

新增33次有效助跑回放，Mirage Modern新输入两频满足动作/通道/首落/控制；同路线已有Current+Modern通过，Legacy仍失败，延后起跳在约0.216667s先碰台阶而失速。动作15/15、通路7/15保持，垂直候选采用仍NO-GO。完整Python **466项**、格式/F/Pyright零错误、四份GDScript检查通过；四脏导入、设置、旧来源和包保持。见 [R28结果与待修](TASK_MOVEMENT_CONTACT_OBSERVED_ROUTES_2026-10-27.md)；最终PR/提交/CI首查见本机`movement-contact-observed-routes-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片做独立作者snap支撑/落地事件一致性候选，Legacy验证碰台阶前起跳窗口，Inferno补内部滑动路径证据，不再重复同一查询矩阵。正式Current/Modern和原图不改；不等CI、不合并、不发包，人工/原机、AI/18场/连续三图/70%FPS待验。

## 前批：Movement-4 R27 垂直积分候选与真实助跑路线

基线 `3caa475e`（#123），分支 `audit/movement-vertical-runup`。并行实现独立Modern垂直kick/drift/kick作者候选、36次三图双频对照与54次有效助跑回放。26原生断言通过，18条baseline物理/输入轨迹保持；共时刻自由飞行高度差由约25mm降到约0.05mm，三图首落差均缩小，但Mirage120目标首落失败，候选仅5/6首落，采用NO-GO。正式Current/Modern与原图不改。

Mirage新路线Current双频真实助跑/通道/目标首落及配对控制通过，Legacy/Modern失败；Inferno无合格选择。动作15/15、通路7/15保持。首版18次缺timeline的无效尝试保留，新v2结果不覆盖。完整Python **445项**、Python格式/F和Pyright零错误、四份GDScript格式/lint通过；四脏导入、设置、旧探针和包保持。见 [R27结果与限制](TASK_MOVEMENT_VERTICAL_RUNUP_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-vertical-runup-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片聚焦Mirage120首落回归与Inferno实际轨迹身体扫掠，再分解Mirage两候选方案助跑失败；不以自由飞行改善放行地图。人工/原机、AI/18场/连续三图/70%FPS待验；不等CI、不合并、不发包。

## 前批：Movement-4 R26 候选生命周期、跨类别和助跑验证

基线 `628a9908`（#122），分支 `audit/movement-parallel-followthrough`。并行完成120次跨类别和90次两图助跑回放；V2修复作者候选开关/方案切换等生命周期缓存，原生22断言通过，原R25探针保留。三图10点候选20/20起跳和首落，双频落点差6点改善、4点相同、0点增大；60条baseline逐值保持，控制仍22/40到达。残余蹲跳水平差主要随离散垂直/贴地导致的首落时间差，未改跳跃/重力。

两图6个助跑动作组通过双频门槛，动作覆盖15/15；Mirage路线仍未证明、Inferno直路仍被墙阻挡，必须跳跃通路仍7/15。复核补来源地图绑定和双频助跑路线资格撤权。最终Python **426项**、Python格式/F及Pyright零错误、四份GDScript格式/lint通过。四份原脏导入、设置、原证据及现有包保持。见 [R26整合结果](TASK_MOVEMENT_PARALLEL_FOLLOWTHROUGH_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-parallel-followthrough-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一批补真实可行的两图助跑路线，并单列垂直积分候选合同，不重复已闭环动作矩阵。Current/正式Modern/原图不改，不等CI、不合并、不发包；人工/原机/完整路线、AI/18场/连续三图/70%FPS待验。

## 前批：Movement-4 R25 并行候选、边缘闭环和CI修复

基线 `ef5427c`（#121），分支 `audit/movement-parallel-completion`。本轮并行三条结果线：Modern作者候选、三图边缘缺项、CI发现修复；原生因内存峰值错峰。新增90次作者玩法回放、8项水平/高度因素查询和原生7断言。定位起跳前约14.11mm水平差，独立Modern地面积分候选使首落差Inferno **0.511456→0.046539m**、Dust II **0.076008→0.061895m**、Mirage **0.173328→0.086705m**；候选6/6首落、12控制均未到，18基线逐值不变。候选有碰撞改速缓存作废保护，只在作者runner启用，正式Current/Modern不替换。

边缘54次补齐配对控制及6份当前几何身体通道，18跳跃基线逐值不变；no_jump18/18、站立walk4/18到达，9组walk_only。现有14点/42组归为24qualified+18walk_only、无未分类组，仍动作13/15、通路7/15，不把已选语料当完整地图验收。CI纯重命名接入此前漏掉12项。统一Python **402**（新增17）、静态/Pyright 0错误、GDScript格式/lint/原生夹具通过，原证据/四个脏导入/设置/包保持。见 [本批整合结果](TASK_MOVEMENT_PARALLEL_COMPLETION_2026-10-27.md)；最终提交/PR/CI首查见本机`movement-parallel-completion-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一批两线并行：Modern候选跨其他合格类别和残余落点差复核；Mirage/Inferno助跑类别补齐。三图边缘控制/新通道、CI发现缺口已关闭，不再反复列待补。正式默认/原图不改、不等CI、不合并、不发包；人工/原机/完整路线、AI/18场/连续三图/70%FPS待验。

## 前批：Movement-4 R24 共时刻状态和步长交叉查询

基线 `3bc2c2d`（#120），分支 `audit/crouch-motion-factorial`。固定7/60s碰前状态，位置来源×速度来源×单1/60或双1/120共8格：60Hz位置4格都命中，120Hz位置4格都未命中；该窗口内仅细分步长不能消除接触。约14.32mm位置差是当前关键状态因素，水平/高度分量尚未拆开。查询为空中1.2m capsule自由飞行、首次接触即停，不算玩法/路线通过。

绑定原碰撞组shape0及19242三角形数组哈希，接触邻域有18737/18741两个相互垂直候选面，距边缘约0.0268mm；Jolt ray face_index=-1，未冒充唯一face。R23“斜面”应收窄为斜向接触法线，当前候选是竖直/水平面边缘邻域。补几何观测前后同8格命中/比例一致，共16项查询执行、0场玩法回放。Python **385**（新增11）、静态/Pyright 0错误、GDScript格式/lint/运行、原来源/四个脏导入/设置/包保持通过。见 [R24方法与限制](TASK_CROUCH_MOTION_FACTORIAL_2026-10-27.md)，提交/PR/CI首查在本机`crouch-motion-factorial-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结，碰撞未修。** 下一片交叉位置水平/高度因素，并回算起跑/起跳共时刻位置差来源，再评估独立Modern离散步进候选；Current/原图不改，不等CI、不合并、不发包。覆盖13/15动作、7/15通路保持，其余地图/AI/整场/原机人工/精度/70%FPS门槛仍待完成。

## 前批：Movement-4 R23 Inferno Modern早期侧碰归因

基线 `aa36df2`（#119），分支 `audit/crouch-frequency-contact`。定位R22约0.5115m首落差：60Hz在0.116667–0.133333s物理区间接触原npcclip/playerclip碰撞组近竖直斜面，水平1.856740→0.917110m/s，120Hz同空中段无该侧碰；接触平面水平投影误差约6.52e-8m/s。按物理步结束时刻对齐，主要速度分叉前已有约14mm位置离散差，不声称此前全轨迹相同。碰后速度高于Modern空气投影上限0.762m/s，现有规则不再补速，记录吻合。

冻结四阶段对照双档8次，baseline完整物理/输入与R22相同；no_pre/no_try仍差0.511456m，no_snap反增至0.589565m且早期侧碰保留，排除自定义台阶/贴地是唯一原因。两档原首落同组同高度，但具体三角面及入射状态/步长各自贡献仍未知，碰撞未修。Python **374**（新增11）、静态/Pyright 0错误、原来源/四个脏导入/设置/包保持通过。详见 [R23归因与限制](TASK_CROUCH_FREQUENCY_CONTACT_2026-10-27.md)，最终提交/PR/CI首查在本机`crouch-frequency-contact-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片从冻结碰前状态对同一原碰撞做1/60与两次1/120有界查询，绑定shape/face并拆开入射状态和步长因素；先证明来源，再评估独立修复候选。Current/原图不改，不等CI、不合并、不发包。覆盖13/15动作、7/15通路保持，边缘/两图助跑、原机/人工/精度/完整路线、AI/18场/三图/70%FPS仍待完成。

## 前批：Movement-4 R22 三图预排队蹲跳和站立对照

基线 `22f63ca`（#118），分支 `audit/queued-crouch-three-map`。沿用R4原几何/三方案有效输入，先冻结27条jump/no_jump/站立walk时间线再跑双档54次：18/18实际起跳、空中蹲伏和首落通过，36次控制均未到；站立walk全程1.8m。完整InputMap、预排队实际帧步进、姿态/胶囊和原几何身份均核对。合并R21后动作13/15、必须跳跃脚本通路7/15，剩余动作类别为Mirage/Inferno run_up。

首落位置仍有频率差，Inferno Modern为约0.5115m，不能用18/18通过代替精度等价。固定1.2m通道也不证明必须蹲伏或完整姿态转换扫掠。Python **363**（新增12）、静态/Pyright 0错误、双档回算及原文件/四个脏导入/设置/包保持通过。见 [R22结果与限制](TASK_QUEUED_CROUCH_THREE_MAP_2026-10-27.md)，最终提交/PR/CI首查在本机`queued-crouch-three-map-20261027/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片先用本次接触/支撑/阶段轨迹定位Inferno Modern约0.512m首落差，再补边缘配对控制/两图新通道和Mirage/Inferno助跑。Current/原图不改，不等CI、不合并、不发包；原机/人工、精度/完整路线、AI/18场/连续三图/70%FPS仍待完成。

## 前批：Movement-4 R21 身体通道回接与早期蹲跳核查

基线 `9dffb7e`（#117），分支 `audit/movement-corridor-provenance`。重验R20的528条记录、R1的30份逐点通道及R4的48条旧试验；三图普通点9组回接完整通道并改判walk_only，Mirage边缘3组补回通道但制动控制不配对，Dust II/Inferno边缘6组因几何不同拒绝借用。11点/33组现为15 qualified_jump、9 walk_only、9 route_unproven；动作10/15、必须跳跃通路4/15不变。

早期三图蹲跳确有18/18首落、Dust II助跑6/6首落和24条无跳未到记录；缺当前预排队时序/帧步进证据与站立walk，不计当前类别覆盖。普通Python **351**（新增13）、静态检查/Pyright 0错误、冻结回算及原来源/四个脏导入/设置/包保持通过。原R20索引/人工入口不回写。详见 [R21通道与历史核查](TASK_MOVEMENT_CORRIDOR_PROVENANCE_2026-10-26.md)，最终提交/PR/CI首查在本机`movement-corridor-provenance-20261026/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片沿用R4原几何/各方案有效输入补三图蹲跳的当前预排队jump/no_jump/站立walk双档证据，先冻结矩阵再跑；不调Current、不改原图、不等CI、不合并、不发包。边缘配对控制/两图新通道、Mirage/Inferno助跑、精度/原机/完整路线、AI/18场/人工三图/70%FPS仍待完成。

## 前批：Movement-4 R20 逐点资格、类别覆盖与人工观察

基线 `1d83166`（#116），分支 `audit/movement-evidence-coverage`。复核16组来源/48份清单报告的 **528条旧试验**，整理11点、33组三方案记录；同一冻结点/目标才能合并覆盖，源和控制独立绑定SHA。当前索引 **动作10/15、必须跳跃的脚本通路4/15**，5点/15组三方案脚本通路门槛通过。普通/边缘18组不借摘要补资格；边缘原不跳走落已观察，但旧向前控制与新制动输入不配对，保持route_unproven。缺本索引有效组合的是三图蹲跳和Mirage/Inferno助跑，不把旧实验或Ctrl键重命名凑覆盖。

已生成三图原生作者窗口入口、11点人工观察清单及33行反馈模板，最终本机索引`movement-evidence-bank-20261026/v2/`。观察器仅补蹲伏/静步/前后支撑/胶囊高度只读采样，smoke专用Ctrl/Shift自动验证；三图逻辑+Mirage Vulkan窗口通过，4次自动会话均human_review=pending，人工评分未填。普通Python **338**（新增13）、格式/lint/编译、Pyright 0错误、索引回算和原来源/四个脏导入/设置/试玩包保持通过。仅作者工具/测试/文档，正式玩法/参数/原图/资产/UI/包不改。详见 [R20索引与缺口](TASK_MOVEMENT_EVIDENCE_BANK_2026-10-26.md)；最终提交/PR/CI首查在本机`movement-evidence-bank-20261026/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片先回接普通/边缘原资格通道凭据，核对剩余蹲跳/助跑类别，真实缺项才补试验；人工窗口已准备。精度/频率差异、完整通路、原机/人工、AI规则/难度、18场、连续三图和70%FPS继续待验。Current默认及10月26日整合包保持，不等CI、不合并、不发包。

## 前批：Movement-4 R19 Modern短制动与碰撞组

基线 `5310bbb`（#115），分支 `audit/modern-short-brake-window`。冻结Modern反向16.7/33.3/50/66.7/83.3ms及原向前/0.1s两控制，三图双档 **42次真实起跳、16次新首落**；33.3ms和50ms各 **6/6** 落入原1.6m半径/0.18m高度范围，不算精度或稳定停住通过。12条旧控制轨迹/碰撞组与R18一致，42条改变前含起跳前缀与基线一致，全矩阵先锁定，不作选择/保留样本声明。

较高面已绑定到原RuntimeCollision组/法线/高度：旧0.1s反向的Dust II/Inferno接触高度近初始支撑，Mirage为高约0.10m的plaster碰撞组；具体视觉道具/三角面身份未确认。Inferno16.7ms与66.7ms仍有双档首落差异，完整保留。普通Python **325**（新增13）、格式/lint/编译、Pyright 0错误、R18全部旧结果及源证据/四个脏导入/设置/试玩EXE/PCK保持通过。仅作者Python/测试/文档，不改正式参数/原图/资产/UI或包。详见 [R19结果与限制](TASK_MODERN_SHORT_BRAKE_2026-10-26.md)，交付/PR/CI首查见本机`modern-short-brake-window-20261026/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片汇总三方案有效输入及类别覆盖，回接逐点动作/通路资格，准备原生窗口人工观察；复用现有矩阵。精度/频率差异、完整通路、原机/人工、AI规则/难度、18场、连续三图和70%FPS继续待验。Current默认及10月26日整合包保持，不等CI、不合并、不发包。

## 前批：Movement-4 R18 起跳后制动与原目标首落

基线 `eef7ad0`（#114），分支 `audit/edge-landing-controls`。三图原R17锚点同刻起跳后1/60秒才改按键，冻结原向前/松键/反向0.1s/反向0.3s/持续反向五输入，三方案双档 **90次实图、90次真实起跳**；全部改变前前缀含起跳与基线一致，18条完整基线与R17逐值相同。Current持续反向与Legacy反向0.1s各三图双档 **6/6首落**，合计12次；原目标半径1.6m/高度容差0.18m不变，不算精度/稳定停住/必须跳跃通路验收。

松键0/18；Modern全部0/30，反向输入落在比目标高0.631–0.859m的接触面，身份及细时长待核对。保留全部失败和R17原0/58，不调正式参数。普通Python **312**（新增14）、格式/lint/编译、Pyright 0错误、原R17结果/四个脏导入/设置及现有试玩EXE/PCK保持通过。仅作者Python/测试/文档，不更新试玩包或重跑完整原生/比赛/渲染。详见 [R18结果与范围](TASK_EDGE_LANDING_CONTROLS_2026-10-26.md)，最终提交/PR/CI首查在本机`edge-landing-controls-20261026/delivery.json`。

**Movement-4未验收、Movement-5冻结。** 下一片冻结Modern小于0.1s的反向制动窗口并核对接触面；Current正式默认及10月26日整合包保持。原机/人工、精度/完整通路、AI共享规则/难度、18场、连续三图和70%FPS继续待验。不等CI、不合并、不发包。

## 前批：2026-10-26 整合试玩候选与旧包清理

分支 `integrate/playtest-20261026`，运行时固定 `c9b6d86`（#113，main `598cde1` 后43次提交）。远端main实查仍为598cde1；本轮开始时33个PR在审，不等待CI、不合并或关闭在审分支。当前普通/环境桌面入口已切换到 `D:/VectorBreach/releases/VectorBreach-playtest-20261026-candidate/`。独立干净副本构建，四个原用户脏导入不参与打包；正式Current保持，Movement-5不增菜单，环境仍显式可选。

完整原生16套件 **RUN_ALL_OK**（224项及15组移动检查）、Python **298**、GdUnit **2/2**、四类资源检查通过。实PCK三图双入口 **6个Vulkan流程/126 PNG**、碰撞缓存命中、普通Current断言及实际EXE普通/环境GUI与headless启动退出通过。74个变化GDScript相对main无新增lint/格式债务；已有1006条lint诊断和16个格式债务保留。本批只更新文档/交付证据，不重跑已通过整套。

新包 **5.153GiB**，旧包 **5.155GiB**，小约1.74MB。PCK3.368GiB、可选环境输入1.032GiB、旁置原地图/碰撞校验资源0.652GiB、EXE0.102GiB。旧5.15GiB包和约10GiB临时构建副本已删除，旧版本元数据/入口备份留档；主仓库、原版资源、审计证据、四个脏导入及用户设置保持。详见 [发布/清理说明](RELEASE_PLAYTEST_2026-10-26.md)、[待修清单](CURRENT_PENDING.md)、[无坐标交付摘要](evidence/playtest-integration-20261026/summary.json)；最终提交/PR/CI首查见本机 `playable-integration-20261026/delivery.json`。

**这是未合并的本地整合试玩候选。Movement-4未验收、Movement-5冻结。** 下一片仍先核对三图0/58首落偏移与减速/停止对照，再接AI共用规则/拥堵/难度。冷加载/角色效果/地图环境另一线继续；最新头18场、连续人工三图和逐图70%FPS尚未完成。

## 前批：Movement-4 R17 三图台沿起跳采样边界

基线 `30bf0ef`（#112），分支 `audit/three-map-edge-lip-window`。使用三图已证实走落的原点，以各方案原60Hz首次支撑终止为锚点，冻结-2/-1/0/+1/+2参考帧起跳及共享不跳/静步控制，总锁后回放 **126次**。三图/三方案/双档 **18/18组夹住起跳/拒绝边界**：58次有支撑起跳、32次空中请求被拒；90条请求前轨迹与同档控制、18条60Hz控制与原报告逐值一致。四组120Hz最后成功请求比60Hz晚16.7ms，保留差异，未判等价。

**起跳58次的原目标合格首落/受支撑到达均0/58**；32次到达全来自请求被拒后的走落。原目标是走落低处点，本轮向前输入不能算跳跃通路通过。仅局部采样边界观察，不升级正式资格。普通Python **298**（新增13）、格式/lint/编译、Pyright 0错误、实图及R16旧结果/源证据/四个脏导入/设置保持通过。只改作者Python/测试/文档，正式移动/原图/资产/UI/探针不改。详见 [R17分维结果](TASK_THREE_MAP_EDGE_LIP_2026-10-26.md)；提交/PR/CI首查见本机`three-map-edge-lip-window-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** 下一片核对真实首落偏移并冻结原低处目标的减速/停止输入对照，区分走落终点与有效跳跃落点；新落点另起版本，不回写0/58。完整出生点通路、原机/人工、更细台沿窗口、精度门槛、18场、连续三图和70%FPS继续待验。

## 前批：Movement-4 R16 地面接近余量与新输入

基线 `d8a87c0`（#111），分支 `audit/navigation-ingress-margin`。独立冻结“经过地面检查区到真实起跳至少0.05s、其间持续有支撑”的作者路线准则，复用R15原90次60Hz探索、不重跑；排除已进入旧120Hz的九个输入，只以60Hz按序选择新路线并锁定v2。三方案/双档 **18次新回放，6/6连续接近+余量+稳定登台通过，控制到达0/12**。实测60/120余量：Current83.3/66.7ms、Legacy66.7/58.3ms、Modern66.7/50.0ms；Modern120恰好达到门槛，未验更广窗口。九条新60Hz轨迹与原探索逐值一致，旧R15全部结果重新验证逐值不变、整体门闸仍false。

普通Python **285**（新增13）、格式/lint/编译、Pyright 0错误、实图回放及原证据/四个脏导入/设置保持通过。只改作者Python/测试/文档，不改正式移动/原图/资产/UI/探针。详见 [R16策略与结果](TASK_NAVIGATION_INGRESS_MARGIN_2026-10-26.md)；提交/PR/CI首查见本机`navigation-ingress-margin-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** 下一片冻结三图台沿前后起跳时间线及负对照，按真实支撑/起跳/首落/到达分维验；本批局部地面余量不替代台沿窗口、完整出生点通路或原版手感。原机/人工、精度门槛、18场、连续三图和70%FPS继续待验。

## 前批：Movement-4 R15 Dust II 导航接近与连续登台

基线 `f452f31`（#110），分支 `audit/dust2-navigation-ingress`。从原导航点2947（旧起点后约1.2m）连续前进、通过旧起点0.12m地面检查区并登台，同一角色不中途放置。三方案有限输入与三模式 **90次60Hz探索**，按序选择/锁定后 **18次双档回放**。上表面稳定到达6/6、控制到达0/12，但**连续接近+登台只有5/6，三方案整体门闸false**：Modern/120起跳前最后地面样本距检查点0.148451m，进入0.12m范围时已经起跳；Current/Legacy双档均通过。保留失败，不放宽门槛/重选已见120Hz结果。

九条所选60Hz轨迹与探索逐值一致。修复作者验证器将接近扫掠误绑定上表面的问题，原报告复用；普通Python **272**（新增12）、格式/lint/编译、Pyright 0错误、实图执行及R14原证据/四个脏导入/设置保持通过。只改作者工具/测试/文档，正式移动/原图/资产/UI不改。详见 [R15结果与Modern失败](TASK_DUST2_NAVIGATION_INGRESS_2026-10-26.md)；提交/PR/CI首查见本机`dust2-navigation-ingress-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** 下一片先冻结接近完成至起跳的最小时间余量，使用60Hz证据产生新版本选择并回放新输入；原Modern失败保持。出生点完整通路、三图台沿窗口、原机/人工、精度门槛、18场、连续三图和70%FPS继续待验。

## 前批：Movement-4 R14 Dust II 局部登台路线

基线 `b7bf28e`（#109），分支 `audit/dust2-surface-ingress`。冻结从R13原低处走落点回到原上表面的路线，身体通道/目标容差保持；三方案、起跳/前进/姿态有限网格及三模式 **108次探索**。12次第0帧跳跃延迟到tick1，按原严格时序门槛拒绝并保留；其余96次有效，不重跑整批。只用60Hz按序选路、锁定后回放三方案/双档 **18次**，**6/6跳跃有支撑到达并稳定停住至少0.1s，12次控制均未到**；九条60Hz输入/物理轨迹与探索逐值一致。

仅证明冻结低处起点到表面的局部登台，出生点/完整导航接近仍`unproven`，正式通路未重验，不回写R13的旧资格。普通Python **260**（新增13）、格式/lint/编译、Pyright 0错误、实图执行及旧证据/四个脏导入/设置保持通过。只改作者工具/测试/文档，不改正式移动/原图/资产/UI，不重复完整原生/比赛/渲染。详见 [R14结果与拒绝记录](TASK_DUST2_SURFACE_INGRESS_2026-10-26.md)；提交/PR/CI首查见本机`dust2-surface-ingress-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** 下一片从已有导航点冻结接近低处起点并衔接登台，再补三图台沿时机窗口；原机/人工、精度门槛、18场、连续三图和70%FPS继续待验。

## 前批：Movement-4 R13 Dust II 表面种子与走落实测

基线 `8f62f46`（#108），分支 `audit/dust2-surface-edge-seeds`。新增作者几何探针，按目标点/旧调查锚点周围固定偏移投射线，并把低处目标射线起点设为表面上方0.15m；原站立胶囊/水平通道门槛不变。**20列采样得到8个几何候选**，冻结后Current/60三个模式 **24次探索**均有起跳与走落上下文，按原序选`drop_00`并锁定，再三方案/两档 **18次回放，6/6起跳与走落通过**。Current/60三模式轨迹与探索一致，R12旧60次结果除验证器源码SHA外逐值保持。

此证据从候选表面放置角色开始，**正常路线登台可达性仍为unproven**；不据此宣称道具身份、正式跳点/通路、台沿时机或原版手感通过。普通Python **247**（新增7）、格式/lint/编译、Pyright 0错误、新GDScript实图执行及旧证据/四个脏导入/用户设置保持通过。原移动参数/地图/资产/UI不改，不重复完整原生/比赛/渲染。详见 [R13结果](TASK_DUST2_SURFACE_EDGES_2026-10-26.md)；提交/PR/CI首查见本机 `dust2-surface-edge-seeds-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** 下一片先证明Dust II新表面的正常登台路线：冻结邻近地面起点、身体通道及原生输入，再看三方案/双档；可达后再补三图真实台沿时机窗口。原机/人工、残差门槛、18场、连续三图和70%FPS继续待验。

## 前批：Movement-4 R12 边缘候选替换与失败保留

基线 `08e7ec6`（#107），分支 `audit/edge-drop-candidate-revision`。从原调查冻结 Dust II 6、Inferno 8 条不同起点/方向候选，Current/60 跳跃、不跳、静步 **42次探索**，按原顺序选择首个实际走落且起跳成立者。两图选择/未选择一并锁定后，Inferno `drop_02` 的三方案/两档 **18次回放**，**6/6动作与走落上下文通过**；Current/60三个模式完整物理轨迹与探索保持。不改正式玩家/原几何，不回写旧记录。

Dust II 六条候选均不成立，明确锁定空选择，未生成120Hz通过记录。另加几何探针在 **1012个导航采样点**检查水平站立胶囊通道：913处起点有空间、3个低处候选、水平通道全阻断，0个新候选；仅有界搜索失败，不代表整图无边缘。普通 Python **240**（新增9）、格式/lint/编译、Pyright 0错误和R11原证据/脏导入/设置保持通过。详见 [R12结果](TASK_EDGE_DROP_REVISION_2026-10-26.md)；提交/PR/CI首查见本机 `edge-drop-candidate-revision-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结。** Inferno与前批Mirage现有走落上下文仍不等于台沿时机或通路资格。下一片优先从Dust II可达高台/道具表面附近补充几何采样种子，避免仅靠导航点与旧候选；找到真实走落后再冻台沿时间线。原机/人工、精度门槛、18场和70%FPS继续待验。

## 前批：Movement-4 R11 普通/边缘动作实图矩阵

基线 `f3d27e3`（#106），分支 `audit/ordinary-edge-action-matrix`。冻结早期三图原普通/边缘点，原坐标/几何/目标不改，原地跳及原边缘输入经受控原生前置队列，三方案/双档与不跳/静步配对 **108 次**。真实起跳 **36/36**，普通原地双档动作 **9/9 组**；边缘走落上下文只有 Mirage **3/9 组**成立。Dust II/Inferno 不跳对照全程有支撑，保留为边缘覆盖缺口，不能用起跳成功补数。Mirage Current 控制离地约0.25/0.267s，跳跃在0.1s；**未验收台沿起跳时机窗口**，也不更新原通路资格。

补普通原地的阳性对照时修复作者 `outcomes()` 将 `walk` 误按跳跃评分的问题，`walk`/`no_jump` 同按非跳控制重算；正式玩家不变。普通 Python **231**（新增9）、原R9 **144次结果逐值不变**、格式/Ruff F/编译、Pyright 0错误及原证据/四个脏导入/设置保持通过。无生产/地图/UI改动，不重复完整原生、比赛或渲染。详见 [R11 结果与失败](TASK_ORDINARY_EDGE_ACTIONS_2026-10-26.md)；提交/PR/CI首查见本机 `ordinary-edge-action-matrix-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结。** 下一片为 Dust II/Inferno 找到可实际走落的边界候选，保留旧候选和失败；再冻结接近真实台沿的起跳时间线，区分边缘上下文与时机窗口。原机/人工、残差裁定、18场及70%FPS继续待验。

## 前批：Movement-4 R10 动作与通路分维门闸

基线 `bbc8b9e`（#105），分支 `audit/movement-action-route-gates`。新增独立证据验证器，将真实起跳/原生输入消费与身体通道/首落/走路对照分开输出；从原始轨迹重算，不相信到达总数或类别名。复核 R9 原 **144 次**，四条路线/三方案的 **24 次动作检查通过、12/12 双档通路通过**；未新增实图运行。实际引擎计数、无效/非有限轨迹、跳跃污染走路对照均有拒绝检查。

四点全部属于 `critical_landing`，只覆盖三图 **3/15 类别**；普通/边缘动作仍缺专门输入与实测，不能用这四点补数。普通 Python **222**（新增14）、格式/Ruff F/编译、Pyright 0错误及原证据/四个脏导入/设置保持通过。只改作者 Python、测试和文档，不重复完整原生/比赛/渲染。直接 unittest 全发现曾误载 Blender 专用 `bpy` 脚本，失败日志保留；改按既有普通 Python 范围排除该独立 Blender 脚本后全通过。详见 [R10 结果](TASK_MOVEMENT_DIMENSION_GATES_2026-10-26.md)；精确提交/PR/CI 首查见本机 `movement-action-route-gates-20261026/delivery.json`。不等CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结。** 下一片冻结普通原地和边缘起跳的专用输入，使用现有受控前置队列采集三图/三方案/双档动作证据，独立保留路线资格；不改原地图几何和正式手感。残差允许范围、原机/人工、18场与70%FPS继续待验。

## 前批：Movement-4 R9 三图前置输入与比例边界

基线 `13d4663`（#104），分支 `audit/queued-input-three-map-boundary`。R5/R6 四条三图目标路线按原输入扩前置原生队列，三方案/两档 **24/24 首落**、走路对照48次未到；配对历史入口72条完整轨迹逐值保持，共144次。实际过程/物理计数证明同频率采样无内联回退，残余首落差0.0068–0.1179m、时刻最大差0.0417s，未判等价。见 [R9 边界与结果](TASK_QUEUED_THREE_MAP_BOUNDARY_2026-10-26.md)。

平地五组循环比率验证60/60、120/120支持，30/60、120/60、60/120不支持。高处理比率有诊断位移记录覆盖（原生事件未丢），低处理比率有未准备物理步；严格实图模式依实际计数写拒绝凭据并退出2，不生成完整报告。普通Python **208**（新增12）、五组边界CI接线、格式/静态/导入/YAML及保持检查通过。未改正式玩家/规则/地图/UI，不重复完整原生/比赛/渲染；精确头CI首查见本机 `queued-input-three-map-boundary-20261026/delivery.json`，不等CI、不合并/发包。

**Movement-4未验收、Movement-5冻结**。下一片以已固定口径接回动作与通路两个维度的门闸，普通/边缘起跳和身体通路分开验；允许误差、原机/人工、18场及70%FPS继续待验。

## 前批：Movement-4 R8 阶段诊断与输入投递相位

基线 `38831db`（#103），分支 `audit/landing-stage-causality`。只读分阶段插桩和关闭对照表明，预/后抬阶不改变本轮首落，关闭贴地仍有 1.096m 差异。00 在首次贴地前已分歧；原物理内投递导致两档实际起跳不同。新增立即消费反事实及物理前真实 InputMap 队列，4 条完整轨迹交叉吻合，00 首落差 **1.022→0.070m**，01 **0.256→0.179m**，证明输入投递相位是重要因素。见 [R8 因果范围与限制](TASK_LANDING_STAGE_CAUSALITY_2026-10-26.md)。

三套探针 **128 次**、108 条基线与 R7 逐值一致；普通 Python **196**（新增18）、格式/lint/静态/导入和保持检查通过。新队列仅为固定循环比例的受控诊断，未替换旧入口或正式玩家，残差未判等价。未改规则/参数/地图/UI，不重复完整原生/比赛/渲染，精确头 CI 首查见本机 `landing-stage-causality-20261026/delivery.json`；不等 CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结**。下一片以独立前置原生队列扩三图点位复核，明确不同处理/物理循环比例边界，再接普通/边缘起跳与通路门闸；原机/人工、18 场及 70% FPS 仍待验。

## 前批：Movement-4 R7 Inferno 首落与冻结输入对照

基线 `190f04d`（#102），分支 `audit/inferno-runup-landing-controls`。Vulkan 实景与轨迹定位：原 Modern Inferno 首落越过喷泉池沿，落在池内低约 0.22m 的面；原容差 0.18m 不改。冻结三种新输入与原基线，24 次 60 Hz 后按顺序选择，原已知分歧基线不可选；00 用空中反向减速，01 用提前起跳，再验证新输入 120 Hz。所选三方案共 **36 次、12/12 首落**、走路 24 次未到，Current/Legacy 与 R6 逐值一致；旧失败不回写。见 [R7 结果与限制](TASK_INFERNO_RUNUP_CONTROLS_2026-10-26.md)。

**到达不等于频率一致性。** Modern 00 两档首落相差 **1.022m / 0.125s**，接触法线为斜面/平面，继续列为碰撞/离散步进待验；不是算法修复。普通 Python **178**（新增14）、格式/静态/身份与字节保持通过，未改玩家/参数/原图/UI，不重复完整原生或比赛。精确提交/PR/CI 首查见本机 `inferno-runup-landing-controls-20261026/delivery.json`；不等 CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结**。下一片核对 00 的真实斜面接触、贴地/台阶及输入消费；保留差异，不靠容差/几何凑通过。边缘覆盖、正式门闸、人工/原机、18 场与 70% FPS 仍待验。

## 前批：Movement-4 R6 三方案矩阵与助跑差异

基线 `99c49f4`（#101），分支 `audit/tactical-jump-profile-matrix`。R5 四条新路线补齐三方案/两档：**24/24 首落**、走路对照 48 次未到，Current 轨迹与 R5 逐值一致。为 Mirage/Inferno 另冻 3 条后移 1.2m 的助跑起点，重新计算身体通道，三方案 **15/18 首落**：Current/Legacy 各 6/6、Modern 3/6，走路对照 36 次未到。详见 [R6 结果与失败线索](TASK_TACTICAL_JUMP_PROFILE_MATRIX_2026-10-25.md)。

Modern 三次 Inferno 失败均为首落脚底低于目标约 0.221–0.222m，超过原 0.18m 门槛，后续也未到；一条有 60 成功/120 失败。起跳后蹲伏的实际消费间隔为 16.7/25.0ms，最高点足够高，下一片核对台沿/较低落面与输入时序，不据此直接认定算法缺陷。原四点及新助跑各自的 Current 参考轨迹保持；不同起点不混比。

最终矩阵 **126 次**，另列 Current 助跑参考 18 和几何控制 12；普通 Python **164**、新增 11 项、格式/静态/身份保持通过。正式规则/参数/原图/UI 不改，不重复完整原生/比赛/渲染；CI 首查见本机 `tactical-jump-profile-matrix-20261025/delivery.json`。不等 CI、不合并/发包。**Movement-4 未验收、Movement-5 冻结**；Modern 阻塞、边缘覆盖、人工/原机、18 场及 70% FPS 继续待验。

## 前批：Movement-4 R5 类别覆盖、新候选与窗口观察

基线 `3a421bd`（#100），分支 `audit/tactical-jump-coverage`。原普通/关键点均为 walk_only，边缘点为隔墙或可走下，不能按类别名宣称跳跃能力通过。本轮基于原几何补目标附近 **4 条不同路线**（Dust II 1、Mirage 1、Inferno 2），Current 参考两档 **8/8 首落**，无跳/站立静步 **16 次均未到**，身体胶囊通道通过；总 **24 次**。新点的 Legacy/Modern 尚待验证，不回写旧凭据或正式门闸。详见 [R5 覆盖与操作说明](TASK_TACTICAL_JUMP_COVERAGE_2026-10-25.md)。

每图目标附近 128 节点的有界搜索未找到符合规则的跨缺口候选，保留为缺口；不宣称整图不存在。新增独立窗口观察入口，加载原地图、显示无碰撞目标标记，支持重试/切点/切方案/保存；逻辑冒烟及 Mirage A 区 Vulkan/Forward+ 图已核看，输出始终 human_review=pending。普通 Python **153**、新增策略回归 **11**、格式/lint/静态/导入及保持检查通过；正式规则/参数/资产不改，不重跑完整原生/比赛。CI 首查见本机 `tactical-jump-coverage-20261025/delivery.json`，不等 CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结**。下一片补四条新路线另外两方案矩阵，再定位真正的边缘/助跑替代候选；原生窗口人工、原机、最新头 18 场、连续人工三图及逐图 70% FPS 仍待完成。

## 前批：Movement-4 R4 合法助跑与三图首落输入

基线 `41225db`（#99），分支 `audit/native-jump-candidates`。四个原合格点的新冻结键输入，三方案/两档 **24/24 精确首落通过**，另 **24 次配对无跳均未到**。Mirage 原起点紧靠台沿，延长预蹲 W 不能有效助跑；保留 v1 失败，另冻后退 0.15s/前进 0.20s 后起跳蹲伏的合法路线，原目标、半径、碰撞不改。只用 60 Hz 选择，冻结全图选择锁后再做未参与选择的 120 Hz 回放。详见 [R4 记录](TASK_NATIVE_JUMP_CANDIDATES_2026-10-25.md)。

探索含失败共 **66 次**，所选验证 **48 次**；旧 20/24 与 R3 2/12 不回写，不同输入不能横向当作手感调优成绩。修复作者工具对 Dust II 缺省导航清单的访问，沿用已有默认路径及冻结哈希；正式玩家/三方案规则参数/原图不变。普通 Python **142**（新增拒绝证据 13）、格式/lint/静态/实图身份和保持检查通过；工具范围不重跑完整原生。PR/精确头 CI 首查见本机 `native-jump-candidates-20261025/delivery.json`，不等 CI、不合并/发包。

**Movement-4 未验收、Movement-5 冻结**。下一片列三图关键跳点类别缺口，基于真实原几何补候选及身体通道/走路资格，准备原生窗口和人工观察；四点通过不能代替完整三图或原版手感验收。

## 前批：Movement-4 R3 各方案路线与键鼠事件

基线 `1e8d345`（#98），分支 `audit/native-route-keyboard`。作者工具经真实 InputMap 的键/鼠标事件进入现有玩家处理与采样；分别为三方案发现并冻结路线，关闭反馈后，60/120 Hz 的无跳/静步对照 **12/12** 受原碰撞支撑到达。另有 12 次原跳跃输入、6 次按键合同，共 **30 次**；15 次 60 Hz 重复的输入/物理轨迹逐值一致。详见 [R3 输入证据](TASK_NATIVE_ROUTE_KEYBOARD_2026-10-25.md)。

修正了 headless 测试窗口将鼠标位移放大 25 倍的夹具问题，未改正式配置；空格边沿下一 tick 消费的 **16.7/8.3 ms** 延迟显式保留。Mirage 两点原生键输入的首落点 **2/12**，后续到达 12/12；该子集和输入层不同，不与旧三图 20/24 比较或回写。实际事件仍为合成，不能视为 OS/真人验收。普通 Python **129**、新增拒绝证据 **15**、60/120 Hz 平地输入合同、格式/lint/静态/导入通过；生产代码未改，不重复完整原生。既有四个脏导入及设置保持。

新 PR/精确头 CI 首查见本机 `native-route-keyboard-20261025/delivery.json`；不等 CI、不合并/发包。**Movement-4 未验收、Movement-5 冻结**。下一片分开 Mirage 精确首落与平台进位目标，冻结合法输入候选，再扩到另两图和原生窗口/人工复核。

## 前批：Movement-4 R2 Mirage 通路与 Modern 起步修复

基线 `f73eda69`（#96），分支 `audit/mirage-route-input-diagnostics`。只修 Modern 可选候选地面加速参考，不改其速度上限/摩擦数值、Current 默认和参数或 Legacy 模型；原地图资产不变。找到确定的 Modern 蹲行停滞：姿态后的加速约 10.2121 小于停止摩擦 10.5664，60/120 Hz 困在 0.1702/0.0851 m/s。分离武器加速参考后两档均可达原上限 **1.85674 m/s**，开镜/受击/水体限速仍保留。详见 [R2 归因与证据](TASK_MIRAGE_ROUTE_INPUTS_2026-10-25.md)。

Mirage 阶梯绕行的 Current 录制输入经冻结、关闭反馈后双档不跳回放到达；原直跳也能首落后走入目标，不能再把圈外首落点一概叫“通路不存在”。修复前后 **72 次**输入/姿态对照与三图 **24 次**合格子集回放通过记录校验；所测 Current/Legacy 完整轨迹逐值保持，三图原首落点成绩仍 **20/24**，不以“后来到达”回写旧 52/90 或 20/24。输入夹具不等于原生键鼠/人工试玩，研究 schema 3 不放行正式门闸。

完整原生 **224 + 15 组**、60/120 Hz 定向各 15 组、Python **114**、GdUnit **2/2**、资源合同/格式/无新增 lint 与保持检查通过；只跑一次完整原生。新 PR/精确头 CI 首查见本机 `mirage-route-inputs-20261025/delivery.json`；不等待 CI、不提前合并/发包。**Movement-4 未验收、Movement-5 继续冻结**；下一片分开精确首落与平台进位目标，补各候选有效操控、三图覆盖和原生键鼠/真人复核。

## 前批：Movement-4 R1 点位资格与逐点门闸

增量 `c65649d0` → 本批（仍在 #96 分支 `audit/three-map-movement-points`，PR 基线仍为 #95 的 `b0378218`）。两条 P1 的修复已实现：完整身体胶囊通道扫掠；schema-2 逐点哈希/状态/证据/对照校验，禁止 complete 布尔放行。原 15 候选经 **80 次新对照**分为 **4 qualified_jump / 7 walk_only / 3 blocked_direct_route / 1 route_unproven**。旧 90 次保留；4 个合格点另冻 v2，三方案/两档新跑 **24 次、20 次到目标**，其余 4 次为 Mirage 预蹲的 Legacy/Modern。见 [R1 修复与证据](TASK_MOVEMENT_4_R1_2026-10-25.md)。Current 参数、正式代码与原图资产未改。

门闸专项 **25**、普通 Python **105**、三个身体通道反例、格式/lint/导入及保持检查通过；真实语料因 blocked/unproven 和未达标项正确拒绝放行。#95 精确 `b0378218` 的 Tests **40189968249**、Windows **40189968302** 已成功（临时 CI 草稿 #97 已关闭未合并），#95 仍待审。#96 新头 CI 首查和两个评论线程待复核状态见本机 `movement-4-r1-20261025/delivery.json`；不等待 CI、不代审查者关闭线程。**Movement-4 尚未验收、Movement-5 继续冻结**。下一片先证实 Mirage 助跑的合法路线，再归因合格预蹲点候选差异，不调默认/改图凑通过。

## 前批：Movement-4 三图冻结跳点首轮采样

基线 `b0378218b9ee1a8e51b609bf8e200b9f058a5502`（#95），分支 `audit/three-map-movement-points`。仅添加只读作者工具及证据，不改正式玩家、方案参数、原版资产或地图几何。三图各 5 类候选，三方案 × 60/120 Hz 共 **90 次**，起点均有效且真正离地，**52/90** 到冻结目标；三图每档分别 **11/15、7/15、8/15**。达标/未达标跨频率无变化，Inferno Modern 助跑有一项失败原因分类变化。完整轨迹、原碰撞支撑、冻结身份与 **3 次 Vulkan / 30 PNG** 已核对，见 [本批记录](TASK_THREE_MAP_MOVEMENT_POINTS_2026-10-25.md)。坐标/派生布局留在本机证据，不提交 Git。

**Movement-4 尚未通过**：截图确认 Dust II/Inferno 边界候选朝向墙面，落差射线不能证明通道成立；Mirage 助跑也需不跳跃对照。38 次未到目标不能全部算移动缺陷。下一片先补点位通道资格、走路/不跳对照，再归因真实碰撞/输入/候选模型问题，保留本清单并另建有版本对照；不改图或正式默认参数凑通过。Movement-5 不提前发包，最新头 18 场、人工连续三图与逐图 70% FPS 继续待验。作者工具用实图矩阵、重复与身份拒绝检查，不重复未变生产基线的完整套件；最终验证/提交/PR/CI 首查与保持见本机 `three-map-movement-points-20261025/delivery.json`。

## 前批：Movement-1～3 经典移动规则重建

基线 `71b3a8d638de875d51dfc6a7a71e7ae7a2abb6e3`（#94），分支 `feature/classic-movement-models`。按用户裁定建立 Current / Legacy 1.6 / Modern CS 三方案 API；Current 仍为默认，现有数值不调，修复蹲行 tagging 绕过及起跳帧继续地面摩擦两个规则问题。统一实际枪型/镜头/姿态/受击/水体速度入口，识别刀/手雷/C4 与收起枪械的状态差异；候选 ground/air 分开，空中限制方向投影。GO 与 CS2 只共享已核实武器参考，Modern 跳跃明确采用 CS2 快照，不能声称 GO/subtick/疲劳等价。见 [实施合同与证据](TASK_CLASSIC_MOVEMENT_1_3_2026-10-25.md)。

60/120 Hz 每档 13 组定向检查、7 对时间线与 9 对响应轨迹比较及重复 60 Hz 逐值复现通过；原生事件的一个 tick 缓冲与求解分开记录，允许离散误差和实际差值公开保留。最终完整原生 **224 + 新增 13 组移动检查**（含原移动 7/7）、Python **80**、GdUnit **2/2**、新文件格式/lint、既有文件无新增 lint 与资源合同通过；四个脏导入和用户设置字节保持。提交/PR/CI 首查见本机 `classic-movement-models-20261025/delivery.json`。不等待 CI，不提前合并/发包。下一片 Movement-4 冻结三图真实跳点坐标、输入、落点和碰撞证据；通过后才进入 Movement-5 可切换试玩。原图/原材质资产硬约束与最新头 18 场/人工连续三图/逐图 70% FPS 均保留。

## 前批：玩家手感复核与多版本基线

工作分支 `audit/player-movement-baselines`，基于 `6855feed4f52bfae03a9a06ff7b449a8fd123cb2`（#93）。按用户决定先分别调研 CS 1.6 / CS:GO / CS2，由后续实测选择，**未改正式玩家/AI 参数**。真实 Player + Jolt 60/120 Hz 测量与既有移动定向回归 **7/7** 通过；60 Hz 手枪/主武器/刀约 **6.20 / 5.828 / 6.448 m/s**，站跳升高 **1.3706 m**、指令至落地 **1.000 秒**。发现武器仅按槽位限速、缺开镜差异、蹲行绕过受击减速、空中限速与跳跃时序不等价；旧测试通过不能称经典实现等价。详见 [实测、版本数据与下一片](PLAYER_MOVEMENT_AUDIT_2026-10-25.md) 和 [待完成总表](CURRENT_PENDING.md)。审计工具/文档变更只做定向与格式检查，不重复完整游戏套件。

2026-10-25 本次查询：main 仍为 `598cde1`，#93 OPEN；最后试玩包仍为 2026-10-24 包。最新头 18 场、连续人工三图、逐图 70% FPS 仍未完成。下一片先消除输入采样相位歧义并补武器/姿态与跳点夹具，再准备可回退手感候选；不等待 CI，不提前选定默认、合并或更新包。

## 前批：AI 路线速度与交火机动节奏

基线 `1ee029f197efc27de0c574421813411da72c9647`（#92），分支 `feature/bot-motion-pace`。默认移动基速 4.35 → 5.4 m/s；精确路径仍保留 0.72 倍，目标最高 4.0 m/s（默认约 3.89），蹲行目标最高 2.2，交火横移目标最高 2.6。默认横移间隔 0.9 → 1.8 秒，首次横移按各机器人随机流错开；仍保留横移、停步射击与墙体阻挡。三图全部 SourceNav 链接都带 precise，因此保留节点到达精度并重新核对路径速度上限，不改冻结地图/导航数据。详见 [本批记录](TASK_BOT_MOTION_PACE_2026-10-25.md)。不等待新 CI，不提前合并或更新试玩包；复杂拥堵/守点扫描、统一武器/姿态规则、难度分级、最新头整场/人工三图/70% FPS 继续待验。

最终候选完整原生 **224**、Python **80**、GdUnit **2/2**、资源合同/格式/无新增 lint、三图 **3 次 Vulkan / 12 PNG** 与运动数据通过。平地两秒位移约 **8.21 → 10.04 m**；固定八秒交火横移 **6 → 4**、反向 **5 → 3**。三图隔离运动水平峰值约 **3.92 / 4.04 / 4.00 m/s**，不是稳态 FPS 或完整比赛结论。初次完整通过日志保留，修正真实精确路径策略后完整重验；未为仅修断言重跑整套。原资产、四个脏导入与设置保持。提交/PR/CI 首查见本机 `bot-motion-pace-20261025/delivery.json`；下一片检查拥堵/转角与武器姿态速度，再接难度配置。

## 前批：死亡观战面板与队友列表

基线 `2580d4ba0626eff7bc0e8ec351f9c54b413e6aab`（#91），分支 `feature/spectator-panel-roster`。底部观战面板分层显示当前目标/视角、血甲/武器/弹药、存活队友及选中态；数字键 1–4 直接切换当前列表，保留鼠标/滚轮/括号与空格。列表沿用同队、同视口、未死亡/未退役过滤，不采集敌人；仅补名称/血量，避免为列表重复构造 AI 完整调试快照。残局、C4 等待、普通回合与末局赛果提示分开，观战时隐藏旧的重复目标大字；暂停与帮助页禁切。详见 [本批记录](TASK_SPECTATOR_PANEL_ROSTER_2026-10-25.md)。不等待新 CI，不提前合并或更新试玩包；真实死亡等待/人工验收、AI 运动与难度、最新头整场及 70% FPS 仍待完成。

最终候选完整原生 **223**、Python **80**、GdUnit **2/2**、资源合同/格式/无新增 lint 与三图 **3 次 Vulkan / 24 PNG** 通过，包含 720p 长名/独立血量、残局、无队友和普通/末局/摘要。首轮完整通过后，截图发现实际零宽血量列及旧末局脚注冲突，修复真实显示逻辑后重验最终候选；两次完整日志均保留，未因仅修改断言重复完整套件。原资产、四个脏导入和用户设置保持。提交/PR/CI 首查见本机 `spectator-panel-roster-20261025/delivery.json`；下一片量化并修复 AI 运动摆动与移速。

## 前批：C4 世界爆炸与结算顺序

基线 `b8c4f1ee168129d0e15db702de5144880e6af1ef`（#90），分支 `feature/c4-explosion-presentation`。补爆点火光、软边烟尘、短时照明与程序空间爆炸音效，停止旧蜂鸣并隐藏消耗后的 C4。引爆先锁定回合胜利，再对玩家与机器人处理原范围/遮挡公式的伤害，最后发布回合结算，避免爆炸伤亡触发的歼灭覆盖胜负或被末局记录漏掉。结果面板延后 1.25 秒，原五秒回合结束间隔保留；效果随回合/离开地图释放。详见 [本批记录](TASK_C4_EXPLOSION_PRESENTATION_2026-10-25.md)。不等待 CI，不提前合并或更新试玩包；专用安装播报、原版效果/声学等价、观战界面、最新头整场/人工三图/70% FPS 仍单列。

最终本机完整原生 **222**（只跑一次，`RUN_ALL_OK`）、Python **80**、GdUnit **2/2**、资源合同/格式/无新增 lint 通过；最终三图 **3 次 Vulkan / 30 PNG** 与实际生成 WAV 数值检查通过。音频 30,869 个样本中 1 个峰值限幅（约 0.0032%），真实试听和原版等价仍待验。原资产、四个脏导入和用户设置保持。提交/PR/CI 首查见本机 `c4-explosion-presentation-20261025/delivery.json`；下一片接死亡观战信息层级与队友列表。

## 前批：C4 安装成功提示

基线 `552fcfd253ca2083c7393f1a7dbfc6e3c9e845d0`（#89），分支 `feature/c4-planted-announcement`。安装真正完成后由 RoundManager 发出携带回合序号的单次事件；双方存活玩家和死亡观战共用顶部短时横幅，分别提示保护/拆除 C4。未完成、取消、重复安装和暂停恢复不误报/重播；横幅消退后保留原持续 C4 状态，结算、热身、重建清除。详见 [本批记录](TASK_C4_PLANTED_ANNOUNCEMENT_2026-10-25.md)。不等待新 CI，不提前合并或更新试玩包；音效、爆炸表现、观战面板和整场/人工三图/70% FPS 仍待验。

最终本机完整原生 **219**（只跑一次，`RUN_ALL_OK`）、Python **80**、GdUnit **2/2**、资源合同/格式/无新增 lint 通过；三图 **3 次 Vulkan / 18 PNG** 覆盖双方存活/观战及横幅消退，720p 与顶部计时不重叠。原脏导入与用户设置保持；提交/PR/CI 首查见本机 `c4-planted-announcement-20261025/delivery.json`。下一片接 C4 世界爆炸效果和末局结算时序，再整理观战面板。

## 前批：加载阶段与失败反馈

基线 `0b46ebcd990c40f199d93314734e21e5c0255cc9`（#88；Tests `40116863338`、Windows 导出/冒烟 `40116863269` 已成功），分支 `feature/loading-progress-feedback`。现有菜单增加五阶段状态与真实场景/队伍计数；成功清除，失败提供地图/对局数据恢复建议及重试，换图不留旧错误。无估算百分比；场景阶段先让出首帧并保留代次检查。详见 [本批记录](TASK_LOADING_PROGRESS_FEEDBACK_2026-10-25.md) 和本机 `loading-progress-feedback-20261025/audit.json` / `delivery.json`。冷 Jolt、整场/人工三图/70% FPS 仍单列，试玩包未覆盖；下一片接 C4 全员/观战安装成功提示与取消边界。

最终原生 **217**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同、三图双入口 **6 次 Vulkan / 144 PNG** 通过；三图均捕获五个真实阶段。另两次 UI 探针补实际对局数据失败分支与 **1280×720** 状态检查，**10 PNG**，总计 **154 PNG**。原生完整只跑一次，原有四个脏导入和用户设置字节保持。

## 前批：冻结路网后台校验

基线 `1fc63bc80e055522c9db32349379714510b3d244`（#87），分支 `feature/background-layout-verification`。前头 Windows 导出/冒烟 `40114441378` 已成功，Tests `40114441372` 首查仍运行，未等待。冻结路网每次仍独立核对碰撞/关卡 SHA，把文件与 JSON 工作放到现有串行工作池，交接复核文件状态；Main 增加 load_count 边界，防止新加载尚未完成时旧布局结果被发布。详见 [本批记录](TASK_BACKGROUND_LAYOUT_VERIFICATION_2026-10-25.md) 和本机 `background-layout-verification-20261025/audit.json` / `delivery.json`。不改变冻结路网、几何、物理设置或已验收试玩包。

最终原生 **217**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同、普通/候选 **6 次成功 Vulkan / 129 PNG**、最小 PCK 输入校验探针通过。Inferno 普通入口后台核验约 **724–739 ms**，等待期主循环最大间隔约 **5.5–5.9 ms**，不代表整场最长帧或总加载提速。候选首轮探针错过短暂上传窗口，改为准备回调内确认上传并立即切图后，仅重跑候选三图；完整原生和普通三图结果保留。原脏导入与用户设置保持。下一片先收口冷加载阶段进度/失败提示；冷 Jolt、整场/人工三图/70% FPS 仍待验。

## 前批：主视觉源场景存活期

基线 `4b26440e67304e7b80b25ce53a8f011a816005e0`（#86；Tests `40099809465`、Windows 导出/冒烟 `40099809455` 已成功），分支 `feature/map-visual-scene-lifetime`。主视觉实例持有其原 PackedScene；同图替换时用局部引用跨过旧节点销毁与后台读取，新实例接管后释放临时引用。切图不保留旧图源场景，专用碰撞源不增加保留，原节点/材质仍逐实例创建。详见 [本批记录](TASK_MAP_VISUAL_LIFETIME_2026-10-25.md) 和本机 `map-visual-lifetime-20261025/audit.json` / `delivery.json`。冷加载、最长帧与内存/显存仍待验；试玩包未覆盖。

最终原生 **217**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同、普通/候选 **6 次 Vulkan / 129 PNG** 通过。三图菜单暖重开约 **1.36 / 0.76 / 3.04 秒**，主视觉源读取命中缓存、同源引用与切图释放验证通过；这些不是冷加载或稳态 FPS 结论。四个既有脏导入与用户设置字节保持。下一片核对碰撞/布局重复校验的边界与可安全复用数据，保留原始输入重新校验；最新头整场/人工三图/70% FPS 继续待验。

## 前批：同图重开复用原碰撞形状

基线 `5432c8ba5cc858cc09a88719cd163863ea4d44f6`（#85；Tests `40096863660`、Windows 导出/冒烟 `40096863676` 已成功），分支 `feature/warm-collision-shape-lease`。仅当前关卡持有已验证形状，同图异步重开复用其已构建的 Jolt 几何；每次文件校验、身份/节点/变换检查继续执行。形状修改失效，实际切图、同步加载和退出释放。详见 [本批记录](TASK_WARM_COLLISION_LEASE_2026-10-24.md)，最终验证/提交/PR/CI 见本机 `warm-collision-reuse-20261024/audit.json` / `delivery.json`。首次冷加载仍阻塞，试玩包未覆盖。

最终本机原生 **217**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同、三图真实物理 **123 形状 / 3,265,932 三角面 / 11,725 射线 / 1,467 胶囊**、双入口 **6 次 Vulkan / 129 PNG** 通过。三图实际菜单暖重开和切图清理通过；Inferno 物理探针注册工作量约 **3,174 → 3.38 ms**，只覆盖同图注册；完整暖开局仍约 **8.59 秒**，主视觉资源等待约 **5.03 秒**，下一片先查其存活期与复用。原资产、四个脏导入和用户设置保持；最新头整场/人工试玩/70% FPS 仍待验。

## 前批：碰撞文件后台校验与 Jolt 定位

基线已提交 `5ef3d32d72b07df05496dea107aea05788effc44`（#84；Tests `40092648783`、Windows 导出/冒烟 `40092648780` 全成功），分支 `feature/background-collision-verification`。分段探针确认大网格耗时在 Jolt 接入形状，树外组装仅转移耗时，未作为优化发布。本片把独立文件哈希移到后台工作池；每次加载重新校验原源、导入、缓存字节身份，主线程消费前复核文件状态及缓存/导入哈希，节点/变换/形状仍按原规则验证。未改变物理线程设置、几何或资源。取消结果丢弃，任务由会话拥有者完成回收。详见 [本批记录](TASK_BACKGROUND_COLLISION_VERIFICATION_2026-10-24.md)，最终验证/提交/PR/CI 见本机 `collision-backend-preparation-20261024/delivery.json`。试玩包未覆盖，Jolt 单网格约两秒的阻塞仍单列。

最终本机验证：原生 **216**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同通过；真实三图 **123 形状、3,265,932 三角面、11,725 射线、1,467 胶囊** 一致，普通/候选 **6 次 Vulkan、126 PNG** 通过。Inferno 文件校验后台约 699 ms、等待最大主循环间隔约 11.5 ms；主线程缓存消费约 244 ms、单网格约 1.5 秒仍未解决。四个脏导入及用户设置逐字节保持。

## 前批：专用碰撞层分帧注册

基于已提交 `767f7d32a8e9e52f76a2dff5fd23341bd8b67051`（#83；Tests `40081728126`、Windows 导出/冒烟 `40081728141` 全成功），分支 `feature/staged-collision-registration`。仅异步开局的专用碰撞层按原网格逐个注册、让出主循环帧，缓存验证和形状不改；同步 API 与视觉层自建碰撞路径保持同步。缓存校验/读取与单个大网格仍可能阻塞，不宣称总加载或最长帧达标。主视觉后台读取须等专用碰撞全部完成，过期代次/销毁停止旧注册。工作与验证见 [本批记录](TASK_STAGED_COLLISION_REGISTRATION_2026-10-24.md)，最终提交、PR/CI 见本机 `staged-collision-registration-20261024/delivery.json`。现有试玩包未覆盖。

本机最终验证：原生 **215**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同通过；真实三图 **123 形状、3,265,932 三角面、11,725 射线、1,467 胶囊** 对照一致，双入口 **6 次 Vulkan、126 PNG** 通过。注册窗口最大采样间隔约 Dust II 306 ms、Mirage 80 ms、Inferno 1,918 ms；大网格和校验仍阻塞，整体加载/FPS 未验收。

## 前批：地图视觉资源后台读取

基线已提交 `1c7be484198c8dd24706f9d64387064cdc658ce7`（#82；Tests `40077149926`、Windows 导出/冒烟 `40077149929` 全成功），分支 `feature/threaded-map-visual-read`。仅点击开始后，先执行原碰撞构建/释放网格，再后台读取主视觉场景；实例化、材质和覆盖层仍在主线程。串行服务合并同路径请求、排空已销毁调用者的请求，过期代次不能覆盖新地图；同步 load_level API 保留。等待期间 Warmup、game_started=false。三图读取期最大主循环采样间隔约 16–69 ms，不覆盖其他阻塞阶段。详见 [本批记录](TASK_THREADED_MAP_VISUAL_READ_2026-10-24.md)；最终验证、提交、PR/CI 见本机 `threaded-map-visual-read-20261024/delivery.json`。试玩包未覆盖，整体最长帧与 70% FPS 未验收。

本机最终验证：完整原生 **214**、Python **80**、GdUnit **2/2**、格式/无新增 lint/资源合同通过；三图普通/候选 **6 次 Vulkan、126 PNG** 通过，失败收尾修复未改变成功路径，复用其画面检查。原生失败令牌释放/同路径重试聚焦通过，四个既有脏导入与用户设置逐字节保持。

## 前批：外观场景存活期

基于已提交 `75dda9d3cf3f5b47d9f1761d2e8346b7248d97ab`（#81；Tests `40074824735` 和手动完整 Windows 导出/冒烟 `40074878721` 已成功；普通 PR Windows 曾跳过，不算该项通过证据），分支 `feature/appearance-scene-lifetime`。实测六角色专用材质暖处理约 1 ms，资源读取才是主要部分，未按最初假设修改 shader。角色/第一人称手臂与原版装备实例持有自己的源 PackedScene，旧阵容源资源仅临时保留到新阵容就绪，最后持有者销毁后释放，无应用级常驻缓存。最终原生 213、Python 80、GdUnit 2/2、格式/无新增 lint/资源合同和三图双入口 6 次 Vulkan（126 PNG）通过，独立工厂后续 16/16 次缓存命中及参数隔离通过。工作范围、回归/交付头与 CI 首次快照见 [本批记录](TASK_APPEARANCE_SCENE_LIFETIME_2026-10-24.md) 和本机 `appearance-scene-lifetime-20261024/delivery.json`。试玩包仍为 main `598cde1` 的已验收版本；本片未覆盖。冷读、上传及整体加载/帧率仍待验。

## 前批：角色路网准备复用

基于已提交 `eca9a6d7ed5f027e10cadf413e0c464af31effc7`（#80，当前 Tests `40073238664`、Windows `40073238667` 已成功；本批不等待远端审查或 CI），分支 `feature/actor-navigation-preparation`。每次阵容准备只解析/归一化一次路网，拓扑逐层只读，AI 分别拥有 AStar、封路与动态危险状态。无跨地图静态缓存，不共用可变寻路实例。此前单角色测量中，外观安装暖态约 125–141 ms，其余配置约 54–60 ms，本片先消除重复路网解析。完整原生 212、Python 80、GdUnit 2/2、格式/无新增 lint/资源合同、三图双入口 6 次 Vulkan（126 PNG）已通过。验证、提交、PR/CI 及限制见本机 `actor-navigation-preparation-20261024/delivery.json` 与 [本批记录](TASK_ACTOR_NAVIGATION_PREPARATION_2026-10-24.md)。试玩包仍为 main `598cde1` 的已验收版本。

## 前批：开局角色分帧生成

基线 main `598cde156cf9de6a99e88045d5f71849e06f906c`（#79 已合并，main push Tests `40071323710` 已成功）。分支 `feature/staged-opening-actors`。开始后按角色让出帧，完整阵容前停用 AI/动画；轮次重置和训练补员保留同步行为。增加生成工作量、单角色最大工作时间与让帧数，旧加载被替换后拒绝继续发布。完整原生 211、Python 80、GdUnit 2/2、三图普通/候选六次 Vulkan（126 PNG）及格式/无新增 lint/资源合同通过。验证、交付头及 CI 首次快照见本机 `staged-opening-actors-20261024/delivery.json`，详见 [本批记录](TASK_STAGED_OPENING_ACTORS_2026-10-24.md)。地图资源/碰撞/材质同步阶段、单角色实例化以及候选包上传仍会阻塞；未宣称最长帧或总加载时间达标。

当时已验证试玩版为 `D:/VectorBreach/releases/VectorBreach-playtest-20261024/`，源码组合等同 main `598cde1`；普通入口和显式角色环境入口均已发布，完整原生 211、实包三图双入口与实际 EXE 已通过。四个原有脏导入保留。该旧包已在2026-10-26整合候选通过后清理；当前入口以本文顶部为准。下面整合阶段记载为历史过程，最终发布结果见 `playable-cleanup-20261024/delivery.json`。

## 历史：2026-10-24 main、PR 与试玩包整合

- **本片整理仓库并整合新试玩版**：基线 main `bbfd904fd26636106acc1de4c43c7d7fab69eb70`，整合 #75 / #77 / #78 的已提交头，分支 `integrate/playable-cleanup-20261024`。最终 PR/main 头、实际发布状态及验证见本机 `D:/AgentGamePipeline/evidence/playable-cleanup-20261024/delivery.json` / `audit.json`，详见 [发布说明](RELEASE_PLAYTEST_2026-10-24.md)。不在候选阶段预写已合并。
- 新目标包 `D:/VectorBreach/releases/VectorBreach-playtest-20261024/`：普通 Main 与独立 `角色环境候选.cmd` 双入口；前者保持正常对局，后者按图接全身和玩家/观战手臂环境。源码组合、实包与实际 EXE 验证后才更新桌面入口；旧 #63 包保留到新包通过。包的完整目录、候选输入与缓存须一起保留，正式画质/70% FPS 未验收。
- 整合修正旧阵容 `detach_ms`/延迟释放标注，并把加载开始回调与 JSON 读取分开；另修 PCK 导入重映射导致的缓存身份不符，使用旁置原字节校验。三图实包缓存命中和三角面/射线/胶囊一致性以本片最终收据为准，首轮失败证据保留。
- 36 个确认已合入旧主线的本地分支已保留恢复引用后整理，未合并/有独有提交/被工作树占用的分支保留，远端未批量删除；原资产、原证据、`.godot` 与四个原有脏 `.import` 不清理。生成报告仅在归档后移除，实际清理和入口更新记录在交付目录。
- 后续顺序：场景/角色加载和最长帧/内存 → C4/观战 → AI 运动/难度 → 图形地图补全 → 最新头 18 场、连续人工三图与 70% FPS。光追保持最后独立评估。以下各批历史状态仅描述当时提交。

- **本批续修 #75**：玩家与动态观战第一人称手臂加入环境候选，换外观/销毁先解绑；补查普通 PBR 袖子遗漏，增加限定原角色手臂的适配和参数保留；同时开启受控子视口 3D 音频监听以修复代码审查项。默认 Main、#63 试玩包未启用候选；见 [手臂任务](TASK_FIRST_PERSON_ENVIRONMENT_2026-10-24.md)，最终本机验证与当前头/CI 首次快照在 `D:/AgentGamePipeline/evidence/first-person-environment-20261023/audit.json` / `delivery.json`。
- 本片三图六套手臂开关/恢复及玩家/观战生命周期实际候选流程通过，共 **84 PNG**；按原 GLB 核对每套全部 **4–6 个原表面**接入（无独立袖子的两套为四个），关闭恢复原覆盖和精确像素，FBI 蓝袖色调读回与原参数一致。此项只验接线、参数保留和回退；亮度/光泽及完整材质观感仍需同原引擎参考，不是正式画质/稳态帧率验收。
- 续修完整原生 **208**（不包含 #76 的新增懒加载用例）、Python 非 Blender **80**、GdUnit **2/2**、导入/资源合同/格式/lint 无新增错误通过，18 原模型 SHA256 不变。并行验证曾发生 Vulkan/图片内存分配失败，最终改为串行完整回归并保留失败日志；这不是内存性能已修的证据。
- 待接入与待修重新排序为：**手臂/入口收口 → 实际加载性能 → C4/观战 → AI 运动/难度/规则 → 图形与地图补全 → 最新头整场、连续试玩、70% FPS 及发布**；光追最后独立评估。眼球时序、远距后照明/雾/平均色、Source 2 per-view/切线等价、默认启用和旧包升级仍是独立缺口，见 [完整规划](DEVELOPMENT_ORDER_2026-10-24.md)。
- #76 独立片曾验证启动/选卡零关卡加载、开始一次与失败回退，暖开始约 9–24 秒；当时未组合 #75。合并与本批组合进展见本文顶部，旧证据在本机 `lobby-lazy-load-20261023/`，不能替代组合头。

- **#74 已合入 main `bfc7ba5dbe4e0739f2781a4a45faf05104f37cfe`**；精确头 `38cee770e413892bd0492246a88a829cb3a6996c` 的 Tests `39925209809`、Windows export/smoke `39925209839` 全成功、审查项已解决且 CLEAN。本片 `feat/controlled-game-viewport-20261023` 从已合并基线继续，不等 CI。
- #75 原批新增 `scenes/ControlledGame.tscn` 显式候选入口：实际 Main/菜单/HUD 置于受控子视口，手动单次转发输入和安全调整尺寸；按地图就绪代次加载私有包，角色外观替换/阵容重建时撤销与重绑。新增删除前材质覆盖清理和观战过期/跨视口目标保护。当时手臂环境未接线，续修见本文顶部。证据及执行入口见 [原批记录](TASK_CONTROLLED_GAME_VIEWPORT_2026-10-23.md)。原批验证和 PR/CI 首次快照在 `D:/AgentGamePipeline/evidence/controlled-game-viewport-20261023/audit.json` / `delivery.json`，不能替代续修头。
- 三图实际候选游戏流程通过，含子视口原生 1280×720 重建后的点击/转向及恢复、外观/阵容重绑、死亡观战和上传期间切图取消，共 **27 PNG**。完整原生 **208**、Python **80**、GdUnit **2/2**、静态导入/资源合同通过，18 原模型哈希不变；规范脚本格式/lint 通过，五个旧脚本无新增 lint 问题。不是人工比赛或稳态 FPS 验收。
- #74 续修：旧头 `03ab625343246d3ad172936f0466c22af9be4ccf` 的 Tests `39920566997`、Windows export/smoke `39920566998` 已成功，但发现跨视口角色绑定审查项，不能据此合并。本批已修 `attach_character` 的现场边界，三图双视口拒绝前后材质身份不变、像素差 **0**；原角色/回退全回归，共 **579 PNG**。完整原生 **208**、Python **80**、GdUnit **2/2**、格式/lint/静态导入/资源合同通过，18 原模型哈希不变。新头提交/CI 首次快照见本机 `character-viewport-boundary-20261023/delivery.json`，不等待新 CI。该头当时未接游戏入口，后续进展见本文顶部；见 [续修记录](TASK_CHARACTER_VIEWPORT_BOUNDARY_2026-10-23.md)。
- **#73 已合入 main `8f2dc7e8181a231df1f286bce8e68510a994ad7d`**；精确头 `4504306af964811b338364e99894c4f5805978c4` 的 Tests `39914919499`、Windows export/smoke `39914919468` 全成功且 CLEAN。main push Tests `39916850404` 也已成功。本片从已合并基线继续，不等待新 CI。
- 当前片 `feat/character-runtime-inputs-20261023` 将三图原反射/LPV/SH/BRDF/对齐收据收敛为可重定位私有输入包，新增场景级输入拥有者，整组成功后才发布；错误地图/哈希、旧上传取消、视觉根移出和退出均撤销候选、恢复原材质。该片未改 Main/Actor 和根视口，后续显式入口见本文顶部；见 [本片记录](TASK_CHARACTER_RUNTIME_INPUTS_2026-10-23.md)。三包约 **1.1 GB**，不算加载性能优化，试玩包未更新。
- 本片整包路径三图 **72** 组角色对照、**18** 组墙体遮挡、**24** 组 hair/眼球跟随及原数值回归通过；错误哈希/地图和拥有者退出后的画面严格像素差 **0**。共 **573 PNG**。完整原生 **208**、Python 非 Blender **80**、GdUnit **2/2**、格式/lint/导入/三类资源合同通过，18 原模型哈希不变。收据：本机 `D:/AgentGamePipeline/evidence/character-runtime-inputs-20261023/audit.json` / `delivery.json`。

- **#72 已合入 main `dab100fac67610f30e8551c8ff9862db131f3592`**；精确头 `98f61fba635fab5b8fb3c74bcb2efed7e0d4366d` 的 Tests `39831294276`、Windows export/smoke `39831294129` 全成功且 CLEAN。本片从这个已合并基线继续，不等待新 CI。
- #73 增加子视口拥有者：自动同步环境开关、真实窗口缩放提交安全重建事务、尺寸合并/取消、分辨率/MSAA 重建、退出卸载和过时代次拒绝；冷启动/重建首帧为中性回退，后续恢复当前 SSAO。根 Window 视口明确拒绝；正常游戏入口和试玩包未改，见 [前片记录](TASK_CHARACTER_SSAO_LIFECYCLE_2026-10-23.md)。
- #73 实际子视口三图 **72** 组角色 SSAO 对照、**18** 组墙体遮挡、**24** 组 hair/眼球跟随及原数值回归通过，关闭/卸载严格像素差 **0**；生命周期 **69 PNG**、能量隔离 **31 PNG**、三图 **558 PNG**，共 **658 PNG**。完整原生 **208**、Python 非 Blender **75**、GdUnit **2/2**、格式/lint/导入/三类资源合同通过，18 原模型哈希不变。收据：本机 `D:/AgentGamePipeline/evidence/character-ssao-lifecycle-20261023/audit.json` / `delivery.json`。不能替代正常对局、根视口或 70% FPS 验收。

- **#71 已合入 main `d21ba4240d8ff5a4e85ca1cbfe97284a2b56ab6a`**；精确头 `12c989b1617c6106aaed83d304bdaf29d6f9c0bb` 的 Tests `39826106691`、Windows export/smoke `39826106732` 全成功且 CLEAN。本批开发未等待 CI，结果就绪后整合已合并基线。
- #72 接实际 Godot SSAO 纹理，只衰减候选间接漫反射/镜面反射，不重复材质 AO，也不修改直接光或原自发光。当时仅有显式暂停/重建流程；后续拥有者见本文顶部，原引擎遮蔽/per-view 和正式集成仍待完成，见 [前片记录](TASK_CHARACTER_SSAO_2026-10-23.md)。普通游戏和唯一试玩包未启用候选。
- #72 整合 #71 后三图 **72** 组角色 SSAO 对照、**18** 组墙体遮挡、**24** 组 hair/眼球跟随及原数值回归通过；关闭/卸载均严格像素差 **0**。隔离直接光/原自发光保持零差，移动第一帧与暂停重建/销毁通过；共 **589 PNG**。完整原生 **208**、Python 非 Blender **75**、GdUnit **2/2**、格式/lint/导入/三类资源合同通过，18 原模型哈希不变。收据：本机 `D:/AgentGamePipeline/evidence/character-ssao-20261023/audit.json` / `delivery.json`；Dust II 基线天空紫黑外露物件单列待查。

- **#70 已合入 main `76337b0c291463ac4b7049f14ea807eb02c93b3e`**；精确头 `cd6f82b6b2905080c1c5969cd211bedca4015691` 的 Tests `39774191397`、Windows export/smoke `39774191440` 全成功。main push Tests `39822146971` 首次快照运行中，本片不等待。
- #71 修复候选的未归一化 TBN 与 normal strength 向量混合；独立 **216** 组数值和六角色 **48** 组实际动作/强度/尺度对照通过，新重建与引擎光照阶段法线全部像素误差为 **0**。当时 SSAO 仅复现缺口，后续实际合成见本文顶部，见 [前片记录](TASK_CHARACTER_NORMAL_FRAME_2026-10-23.md)。普通游戏与试玩包未启用候选。
- #71 完整原生 **208**、Python 非 Blender **75**、GdUnit **2/2**、格式/lint/导入/资源合同通过，18 原模型哈希不变；三图 72 组关闭/卸载仍全部严格零，24 组 hair/眼球跟随、18 组墙体遮挡及原采样/布料数值回归通过。共 **635 PNG**，收据见本机 `D:/AgentGamePipeline/evidence/character-normal-frame-20261023/audit.json` / `delivery.json`。该证据中的 SSAO 仅为边界复现，不替代本片合成证据。

- **#69 已合入 main `5be8fc4b08f808ad8ae25f894d48edb6887e721c`**；精确头 `311442ae6a37b1643a09cdce974502fe899a0fc0` 的 Tests `39742846832`、Windows export/smoke `39742846581` 全成功。main push Tests `39771031078` 首次快照运行中，当前独立片不等待。
- #70 将关闭操作改为恢复原材质绑定，新增材质副本/原 shader/零输出消融，三图关闭要求收紧为严格零，见 [前片记录](TASK_CHARACTER_ENVIRONMENT_TOGGLE_2026-10-22.md)。
- #70 三图 **72/72** 组关闭与卸载均为像素误差 **0**，18 组墙体遮挡及旧数值/hair 回归通过；**486** 张三图截图、**12** 张消融截图。完整原生 **208**、Python 非 Blender **71**、GdUnit **2/2**、格式/lint/资源合同通过，18 原模型哈希不变，详见本机 `D:/AgentGamePipeline/evidence/character-environment-toggle-20261022/audit.json` / `delivery.json`。绑定级关闭已修，原 shader uniform 置零仍只是保留副本的诊断方式。

- **#68 已合入 main `3bba8518f8a5cceb743838fd2f164f204569d88b`**；精确头 `d38b6782ba1f2ad6e910499f0f62814044cead46` 的 Tests `39737778623`、Windows export/smoke `39737778775` 全成功。main push Tests `39739136299` 首次快照运行中；新片独立开发，不等待 CI。
- #69 将 LPV 的四次重复选取收敛为一次六向读取，并扩展六角色皮肤/布料受控候选，加入原布料间接能量与部分遮罩方向规则，见 [前片记录](TASK_CHARACTER_PROBE_CUBE_2026-10-22.md)。
- #69 三图 **14986** 组新旧采样对照、**243** 组布料/金属/AO/方向数值在三图分别通过；**72** 组全身候选、**24** 组 hair 回归、**18** 组墙体遮挡、**486 PNG**。完整原生 **208**、Python 非 Blender **71**、GdUnit **2/2**、格式/lint/资源合同通过，18 原模型哈希不变。其关闭残差的后续处理见本文顶部；详见本机 `D:/AgentGamePipeline/evidence/character-probe-cube-20261022/audit.json` / `delivery.json`。

- **#67 已合入 main `bd480eac0304878e3c78a3d59af82bfd1da1d13a`**；精确 PR 头 `09617cd9af5069fd36549028919defca4e1f1e34` 的 Tests `39651349173`、Windows export/smoke `39651349226` 全成功。main push Tests `39733653675` 首次快照运行中，本片不等待 CI。
- #68 核实原动态探针组合，接入六轴 SH 回退、RGB 软法线和 hair 间接能量分配；三图新增 **210** 组数值与隔离阶段检查、**24** 个角色组合、**156 PNG**，见 [前片记录](TASK_CHARACTER_INDIRECT_ENERGY_2026-10-22.md)。SH 仍是由原光实体推导的查看器候选，未冒充原引擎 per-view 绑定。
- #68 完整原生 **208**、Python 非 Blender **66**、GdUnit **2/2**、格式/lint/资源规则通过，18 原模型哈希不变；24 张关闭新模式的图与 #67 逐像素相同。错误类型溯源字段的校验异常已修复并回归，收据见本机 `D:/AgentGamePipeline/evidence/character-indirect-energy-20261022/audit.json` / `delivery.json`。

- **#66 已合入 main `5ea8c034a48f097dff54aaf4be2a789279680ed5`**；精确 PR 头 `cee5323` 的 Tests `39644309614`、Windows export/smoke `39644309674` 全成功。该 main push Tests `39645959880` 首次查询运行中；此为历史快照，当前基线见上方。
- #67 恢复三图 **217 组原 radiance SH** 和原 **64×64×3 BRDF 表**，将归一化/BRDF/发丝环境第二瓣接到两种原 hair 材质的受控角色候选；三图 **868** 组数值与 **24** 组角色近远景/姿势对照，关闭候选误差为零，见 [前片记录](TASK_CHARACTER_REFLECTION_NORMALIZATION_2026-10-22.md)。普通角色材质、正式对局和试玩包尚未启用；后续间接能量进展见本文顶部。
- #67 本机完整原生 **208**、Python 非 Blender **62**、GdUnit **2/2**、格式/lint/资源规则通过；三图 **102 PNG**，18 原模型哈希不变。精确提交/PR/CI 与保留的四个导入状态见本机 `D:/AgentGamePipeline/evidence/character-reflection-normalization-20261022/delivery.json`。

- **#65 已合入 main `a00f81958a9a640083a5762a00f61efc07880e37`**；精确 PR 头 `69fc7e3` 的 Tests `39601697845`、Windows export/smoke `39601697868` 全成功。合并后 main push Tests `39641681474` 首次查询仍运行；此为当时快照，后续 #66 状态见上方。
- #66 完成三图原反射数组的游戏空间选择/盒投影/重叠混合，**2140 条** CPU/GPU 签名检查（含 480 条重叠）、分数 mip 对照与三图移动反射表面截图通过，见 [运行时记录](TASK_CHARACTER_REFLECTION_RUNTIME_2026-10-22.md)。该片仍为显式诊断，后续角色绑定见本文顶部。
- #66 本机完整原生 **208**、Python 非 Blender **57**、GdUnit **2/2**、格式/lint/资源规则通过；18 原模型哈希不变。其交付收据在本机 `D:/AgentGamePipeline/evidence/character-reflection-runtime-20261022/delivery.json`。

- **#64 已合入 main `290da7628575dc6e2ed679d44dd3f4148d6d7b30`**；眼球远距修正精确 PR 头 `d7f460d` 的 Tests `39595482197`、Windows export/smoke `39595482274` 成功，审查的分支内导数问题已修复。后续片段均独立验证，未沿用这些结果代替新头 CI。

- **#63 已合入 main `7ce895b8253a3dd61948b60527eb6c149629e661`**，包含 #57–#62 全部头；#57–#59 标记已合并，#60–#62 已关闭且保留分支。PR 精确头 `a85d7b5` 的 Tests `39590862440` 与 Windows export/smoke `39590862424` 成功；该 main 精确头的 push Tests `39591520517` 也已成功，单独核验，不沿用 PR 结果冒充。详见 [主线整合记录](RELEASE_MAIN_PLAYABLE_2026-10-21.md) 及其交付收据。
- #55 精确头 `af80048b4f3b21fcc7134fdd064d6f786795377d` 的 Tests `39419830963`、Windows Export / smoke `39419830823` 成功；合并后 main 精确头 `4bd98c1` 的 push Tests **39421373322 成功**（含 Blender 重建与正式原生检查），不是用 PR 绿色结果冒充 main 结果。
- **已验证当前包**：`D:/VectorBreach/releases/VectorBreach-main-20261021/VectorBreach.exe`，导出头 `a85d7b5` 与 **#63 合并提交**的 Git tree 相同；不含后续 #64 眼球修正或本片反射输入。须整体保留目录；旧 `VectorBreach-character-special-20261020` 包保留回退。原探针合成仍只在独立诊断入口启用。
- 桌面 `C:/Users/Zhang/Desktop/3Dgame/启动当前游戏.cmd` 已指向新包；原入口/说明备份后缀 `.before-main-lighting-20261021-192756.bak`。用户设置在包验收后逐字节恢复。
- 按用户“保留最新版”清理了 12 份旧构建，共 39,315,066,527 字节（36.62 GiB）。源码、原版参考资源、测试截图/日志、旧构建的 JSON/TXT 元数据和工具保留；清理清单和收据在 `D:/AgentGamePipeline/evidence/release-consolidation-20261020/`。

## 已有实现与验证边界

| 范围 | 当前已有 | 不能据此声称 |
| --- | --- | --- |
| 三图材质 | 原版三图、贴花 Alpha/偏移、工具面隐藏、三种 Mod2x 与源混合/阴影规则；保留原纹理与 VMAT | 所有区域/资源/渲染规则均等价或逐图 70% FPS 已通过 |
| AI 与武器经济 | 补枪/协同/转点/残局策略、AWP/MP9/Nova/燃烧瓶、预算购买与掉枪拾枪 | 所有路径、炸弹任务、难度、整场平衡已通过 |
| 观战与界面 | 队友双视角/切人及状态、战术大厅、地图卡片、三标签帮助、可展开购买帮助与 FPS | 最新试玩指出的观战视觉与死亡等待问题已修复 |
| 战斗反馈 | 真实击杀/归因、独立队伍消息、默认关闭且按回合冻结的持久化友伤开关 | C4 全员提示/爆炸表现已完整实现 |
| 角色 | 布料/皮肤/各向异性直接光、逆反射、发丝直接光、三套眼球近景与骨骼跟随；18 原模型哈希不变，专用绑定 40/63 | Source 2 环境、软法线、蒙皮切线、发丝环境瓣、眼球远距过滤或距离对比度已完全复现 |

最新已交付头验证：完整原生 **207 项**、Python 非 Blender **48 项**、GdUnit **2/2**；独立 PCK 三图各 **141 条角色检查 / 432 姿势 / 213 PNG**，正常三图连续流程 **15 张**、EXE headless 与 Vulkan smoke。18 原模型哈希不变；半透明合成重复绘制已修。详细证据和哈希见主线整合收据。自动化与局部画面通过不能代替完整人工验收。

历史已完成 **18 场 / 191 回合**自动比赛（跨两个修复头）；不是“18 场从未做”，也不是最新 main 同头全验收。仍有 22 个 Mirage/Inferno 路线候选、AI 运动观感、死亡等待和经济/双方平衡待复验。见 [比赛记录](TASK_MATCH_AI_ECONOMY_SPECTATOR_UI_2026-10-19.md)。

## 当前开发与待修顺序

完整清单见 [当前待修项](CURRENT_PENDING.md)，当前包见 [2026-10-26整合试玩](RELEASE_PLAYTEST_2026-10-26.md)。

1. 玩家Movement-4首落/通路与原机/人工手感，保持Current默认；Movement-5冻结。
2. AI共用移动/武器/姿态规则、拥堵/转角和难度，验证经济、拆弹、死亡等待。加载、C4全员提示/爆炸与观战面板已实现并进候选包，继续真实比赛体验验收。
3. 画质性能线：冷加载最长帧/峰值内存，角色与手臂/眼球/发丝/法线的原引擎对照，三图材质/天空/雾；环境仍显式可选。
4. 真实底图雷达、天空/高抛投掷边界、闪光AI/玩家一致性、共享烟雾与体积雾。RT保持最后的独立研究项。
5. 最新头18场、三图连续人工比赛及逐图70%FPS，未通过前不宣称复刻或正式发布完成。

## 前序片段历史证据（下列包/PR 状态仅对应当时）

以下保留开发记录，不作为当前 main、包或缺口状态；当前以本文顶部和 CURRENT_PENDING 为准。

远距对比度本片已完成原数值规则及后照明开发原型，Forward+ Vulkan 26 项解析数值与 9 项阶段检查通过。原型未附加到游戏材质，真实平均反照率/方向光照输入仍待接入，未更新唯一试玩包；详见 [本片任务](TASK_DISTANCE_CONTRAST_2026-10-20.md)。

续片已将 Mirage/Inferno 的原 LPV 数据接入受控运行时诊断：从实际视觉根节点取得 Source→游戏变换、验证地图身份/浮点图集哈希，逐片元选取并混合最多四个探针；73 原出生点的 **438** 组六向校验、**12** 组实际移动表面校验通过。两图六角色共 **120 张**原版背景下的基线/双向/移动截图已记录，诊断显示纯辐照度，不冒充最终角色着色。新增适配器边界测试已纳入 Windows/Linux 全套：本片原生 **207**、Python 非 Blender **31**、GdUnit **2/2** 通过。仍缺 Dust II 原包、SH1 缺省光照、雾/平均色绑定、最终角色合成与性能；实际对局未开启、试玩包未覆盖。详见 [运行时探针记录](TASK_MAP_PROBE_RUNTIME_2026-10-21.md)。

Dust II 本片已按旧 19.2 GLB 的 `(y,z,x)` 轴向及原资源哈希建立显式对齐合同，不改地图/碰撞。**180 组六向 HDR + 6 组移动表面、52 项角色合成**通过，保存 **110 PNG**；Mirage **204 项/60 PNG** 回归通过。原模型哈希不变。本片完整原生 **207**、Python 非 Blender **31**、GdUnit **2/2**、格式/lint、导入与 diff 检查通过。源雾实体与平均色又补充了原数据/开源查看器依据，但不将其算作原引擎属性绑定已证实。详见 [Dust II 运行时核验](TASK_DUST2_PROBE_RUNTIME_2026-10-21.md)。

## 工作树与固定约束

整合复核发现半透明源不在不透明屏幕纹理中，合成会重复淡出并混入背景。续修令 `transparency > 0` 时退出辅助合成，恢复不透明后再启用；动作 probe 增加 0.25/0.65/1.0 三档对照。历史 129 条/177 PNG 结果属于修复前头；新头及包内结果以交付收据为准。正式 release EXE 禁止场景覆盖，独立诊断明确要求本机 Godot 4.7.1 编辑器运行时加载 PCK，不声称 EXE 自带可切换诊断。

动作续片修复无形变网格不跟随透明度/层/裁剪与距离可见性，以及完全透明时的合成残留。新 probe 在真实地图背景、透视相机下检查六角色六类既有动作，每片段 12 个姿势、近远对照及三方淡出对照；不再仅用隔离背景静态 T pose。详细结果、失败修正、原输入证据边界和下一片见 [动作与淡出记录](TASK_CHARACTER_COMPOSITE_MOTION_2026-10-21.md)，本片未启用到正式对局，未更新试玩包。

本片三图各 **129 条检查 / 432 个姿势 / 177 PNG** 均通过；原生 **207**、Python **31**、GdUnit **2/2**、格式/lint、导入及 diff 检查通过。远距为真实地图下约 19.94–28.59m 透视对照，保持显式候选输入；不等价原引擎同灯光/多人遮挡/逐图 70% FPS 已通过。

角色续片 [#60](https://github.com/2002yy/vector-breach-godot/pull/60) 已将双向 LPV 接到照明后的原角色纹理合成，保留实时原材质、逐表面蒙皮与形变；两图各 **52 项 GPU 检查/50 PNG** 通过并查看六角色对照，18 原模型哈希不变。远景用隔离背景及正交相机验证，不能算实战远距/性能通过。平均色仍是候选，雾修改量仅显式诊断常量。Dust II 经当前匿名 manifest 成功恢复，与现用旧原包 SHA256 完全相同，43 探针/30 出生点照明输入已提取；世界坐标/GPU/角色合成仍待验收，无需手机或账号认证。本片未启用到实际对局，未覆盖试玩包；详见 [后照明合成记录](TASK_CHARACTER_PROBE_COMPOSITE_2026-10-21.md)。

本片完整原生 **207 项 / RUN_ALL_OK**、Python 非 Blender **31 项**、GdUnit **2/2**、GDScript 格式/lint、Godot 导入及 diff 检查通过。私有证据与提交/PR/CI 收据在 `D:/AgentGamePipeline/evidence/character-probe-composite-20261021/`，不把本机通过算作 CI/正式可玩验收。

#60 以 #59 分支为 base，当前 workflow 仅匹配 main，因此创建后单次查询无 CI run；待转为 main base 后须在当时精确头运行 CI/复审，当前未合并。

四个既有 `.import` 状态改动继续保留，不纳入功能提交：hand_equipment、c4_device、buy/pistol、buy/rifle。原版资源仅在本机忽略目录，不公开再分发。

`data/levels/*.json` 的碰撞拓扑、路网与语义体积保持权威；视觉/材质修复不得改变冻结碰撞、比赛规则、共享玩家移动规则或命中模型。原冻结赛制、完整比赛/资产验收定义继续有效，详见 [整理前状态与冻结契约](history/PROJECT_STATUS_BEFORE_CONSOLIDATION_2026-10-20.md)；该文件中的旧包/旧优先级描述是历史记录，不作为当前入口。

未承诺独立外部复审或人工美术签核已经完成。后续新实现须按自身精确提交重新验证，不沿用旧头绿色结果。

R67 收尾补充（20261225b，2026-12-25 晚）：页脚修正 `试玩 2026.10` →
`试玩 2026.12`（PR #209 合并 main `ee1298b6`），重导
`D:\VectorBreach\releases\VectorBreach-playtest-20261225b-candidate\candidate`
（EXE `2b9f079a…`、主 PCK `676b9647…`/3,620,369,203 B、雷达 `8ee52192…`；
44 文件/26 切片门闸通过）。打包探针默认经典与 full/hard/mixed 两回合均通过
（0 错误、设置恢复）；真实 EXE 主菜单已显示“试玩 2026.12”，Inferno 实机进入
HUD/雷达/C4；候选 PCK 整场 5v5 Inferno T seed1701 自然结束 8 回合 7:1，
暂停恢复/结算菜单/主场景检查通过、0 错误行（挂载雷达侧车；约 320s wall）。
已备份并切换桌面入口/current-playable 到 20261225b，旧 20261225 包归档到
`releases\_archive\VectorBreach-playtest-20261225-retired-20261225b\`（旧包
94 文件/5,677,217,948 B 删除），KEEP_LIST 备份 `KEEP_LIST.md.bak-20261225T2241`
并更新 VectorBreach 行；验收总表 `D:\AgentGamePipeline\evidence\r67b\release-acceptance.json`。
仍未关闭：18 场矩阵未重跑（仅 1 场完整自然结束）、逐图 70% FPS 未达标/未重认证
（历史 Mirage 进攻与 Inferno 防守部分视角低于 105 FPS 目标）、真人多局试玩评分
未做；购买流程由 MainStateFlow 53 PASS 覆盖。见 `R67_RELEASE_ACCEPTANCE_2026-12-25.md` §8。
