# R62-B：8 Hz 合法感知轨迹与小模型移动可行性实验（2026-12-16）

基线：main `c6cfcb3`。本批是**实验性离线+单机器人闭环可行性验证**：默认行为不变
（学习移动开关在 runtime 默认关闭、不在玩家配置 UI 暴露），不改团队战略、
任务执行、瞄准/开火、游戏规则或合法信息边界；不下载完整 CSKnow 数据集，
不部署大模型，不新增大型依赖，不重新导出试玩包。R61-D 产品验收是独立 PR。

## 0. 结论摘要

1. **数据采集/接口可行**：8 Hz 采样、跳过冻结期，3 个种子 ×3 回合（Gatehouse
   3v3，规则 AI 双方开关+混合性格教师）= **9 回合 / 10,439 条样本 / ~29.5 MB**。
   记录严格拆分 `legal`（合法感知/队友/地图语义/任务）、`intent`（移动意图）、
   `motion`（实际位移与碰撞）与独立的审计用 `oracle`；白名单校验与 oracle
   不变性测试证明训练特征不读取隐藏敌人信息。
2. **简单 MLP 足够**：按完整比赛/种子切分（训练 seed1+2 6,919 样本，测试 seed3
   3,520 样本），无参数常见动作基线 top1 **22.16%** / top5 71.99%；21,633 参数
   小型 MLP top1 **81.82%** / top5 96.28%；80,033 参数较大 MLP top1 **84.80%** /
   top5 96.90%。动作/方向/速度分布 KL 从基线的 13.77/13.81/15.52 降到
   0.0079/0.0076/0.0001（小 MLP）。按预设判据跳过 ≤50 万 Transformer。
3. **推理可行但 GDScript 有可测成本**：ONNX Runtime 在 CPU 上 batch 10 约
   0.014 ms；导出 ONNX 与 PyTorch 最大概率误差 1.7e-5，模型 JSON 390 KB /
   ONNX 85 KB（小 MLP）。Godot 纯 GDScript 小模型 batch 1/5/10 中位约
   0.55/2.80/5.58 ms（p95 0.56/5.36/11.16 ms），与 Python/ONNX 12 个用例
   最大概率差 3.7e-5、top-match 12/12。
4. **单机器人闭环可行且带安全回退**：同一规则 AI 比赛里只让 1 个 T 机器人
   （`T东侧突击手`）在 `_move_toward_impl` 内采用学习移动意图，其余团队/任务/
   战斗/合法感知不变。Gatehouse seed 1/2 各 2 回合 learned/rule 配对：
   learned 4/4 回合目标存活、0 真实执行失败、每回合触发 **1–4 次安全回退**；
   帧 P95 平均 5.81 ms、8 Hz 批量推理平均 4.45 ms/次（p95 7.58 ms、max 8.45 ms），
   路径查询未见新增。4 回合单地图样本**不能**证明胜率或优于规则 AI。
5. **规则 AI 蒸馏不是类人**：所有标签来自规则 AI 自博弈，离线高分只说明
   接口与监督学习闭环可行；不能声称类人或超越规则 AI。真正类人仍需真人轨迹/
   人工偏好/环境反馈（见 R62-A）。

## 1. 数据采集与 schema

工具：`tools/authoring/probe_move_dataset.gd`，读取辅助
`scripts/ai/BotMoveObservation.gd`，schema/特征 `tools/ai/move_schema.py`。

- 采样：真实 Main + Gatehouse 3v3，规则 AI 双方开关开（TeamBrain+BotDecision，
  normal，mixed 性格）作为教师；固定 60 Hz 物理帧，8 Hz 采样（7/8 帧交替，
  约 7.5 帧），**跳过 Freeze/回合结束静止帧**，只统计 LIVE/BOMB_PLANTED。
- 规模：seed 1/2/3 × 3 回合 = 9 回合；`gatehouse-seed1/2/3.jsonl` 分别为
  3,412 / 3,507 / 3,520 条，共 10,439 条，约 29.5 MB（<50 MB 目标）。
  依据：`D:\AgentGamePipeline\evidence\r62b\data\*.jsonl`（逐行 JSONL +
  `.meta.json` 统计）。
- 每条记录（每存活 bot 每 8 Hz）：
  - `legal` 白名单：`map_id`、`self`（位置/速度/朝向/血量/弹药/姿态/武器/
    持包/拆弹钳）、`teammates`（仅同队存活，合法队伍信息）、`perception`
    （仅 BotPerception：可见目标及其位置/距离、最后已知位置、听觉/受击计时、
    危险事件、队友报点、`visible`/`lost_sight_seconds`）、`map_semantics`
    （BotMapSemantics 的 space_class/openness/width/nav_degree/junction/
    look_yaw/cover_near/transitioned）、`task`（状态/角色/目标/决策/执行/团队
    命令/utility 开关）。**不含任何隐藏敌人的真实位置**。
  - `intent`：来自 `TacticalBotBrain` 实际发出的移动指令，编码 16 方向 ×
    slow/fast + stay = **33 动作**；同时保留原始方向/速度/比例/kind/
    crouching/walking，供审计与复核。被墙挡住仍保留原意图标签，不改写成 stay。
  - `motion`：到下一个 8 Hz 采样点的实际位移/速度/期望距离/进度比，以及碰撞
    结果（wall_frames、slide_events、max_slide_collisions、ended_on_wall、
    `blocked`）。样本中移动意图被判定 blocked 125 条；另有 159 条 intent=stay
    但实际水平位移 >0.1 m（残余滑动），验证了意图标签与实际位移必须分离。
  - `oracle`/`audit`：单独顶层审计字段（所有存活角色真实位置仅用于泄漏检查）；
    `audit.hidden_enemy_count` 等只做审计。`move_schema.validate_legal()`
    对 `legal` 做严格键白名单，出现 `oracle`/`enemies` 等额外键直接报错；
    `extract_features()` 只读 `legal`；测试验证篡改 `oracle` 特征不变。
- 特征与泄漏边界：94 维结构化数值输入（地图 one-hot 4、自身 20、任务 18、
  地图语义 11、合法感知 12、危险/报点 9、队友槽 4×5=20），不读 `oracle`、
  不读隐藏敌人。Python 与 GDScript 特征对齐由 committed fixture
  `tools/authoring/fixtures/learned_move_feature_parity.json` 与
  `TacticalBotTests` 校验（最大差 <0.0005，实测 ~6e-8）。
- 动作分布长尾（全数据）：stay(0) 3174、action17 2534、11 896、19 803、23 706、
  15 531、13 296…；33 类中仅约 20 余类出现，后续需更多回合/地图覆盖稀有动作。

## 2. 离线训练与评估

工具：`tools/ai/train_move_model.py`（CPU torch 2.12.1+cpu，NVIDIA RTX 5060
Laptop GPU 实测 `nvidia-smi` 8151 MiB 总显存 / 检查时 6407 MiB 被其他进程占用，
本轮未用 GPU；未安装 CUDA torch/大依赖）、`tools/ai/mini_onnx.py`（纯 Python
最小 ONNX IR v8 写入器，因为本机无 `onnx`/`onnxscript` 包；ONNX Runtime
1.31.1 已可用并能加载/校验该图）。

- 切分：**按完整 match/seed**，训练 `gatehouse-seed1+2`（6,919 样本 / 6 回合），
  测试 `gatehouse-seed3`（3,520 样本 / 3 回合）；无相邻帧跨集合泄漏。
  归一化 mean/std 仅由训练集拟合。
- 模型对比（同一测试集）：
  - 常见动作基线（0 参数，训练集多数类/边际分布）。
  - 小型 MLP：hidden `[96,96]`，**21,633 参数**（1 万–5 万区间）。
  - 较大 MLP：hidden `[256,192]`，**80,033 参数**（5 万–20 万区间）。
  - Transformer：按预先声明判据（best top1<0.60，或 medium 比 small 提升
    >0.03 且 top1<0.75 才尝试 ≤50 万）——结果 best top1 **0.848**、medium 提升
    **0.0298**，**未触发；未训练/未部署 Transformer**。判据与理由写入
    `offline_summary.json.transformer_decision`。

| 模型 | 参数 | Top-1 | Top-5 | 动作分布 KL/JS/L1/EMD | 方向 KL/EMD | 速度 KL/EMD | Stay 真/预测 |
| --- | ---: | ---: | ---: | --- | --- | --- | --- |
| 常见动作基线 | 0 | 0.2216 | 0.7199 | 13.77 / 0.404 / 1.56 / 12.66 | 13.81 / 6.71 | 15.52 / 0.794 | 0.2216 / 1.0 |
| 小型 MLP | 21,633 | **0.8182** | **0.9628** | 0.0079 / 0.0019 / 0.082 / 0.149 | 0.0076 / 0.078 | 0.0001 / 0.006 | 0.2216 / 0.2276 |
| 较大 MLP | 80,033 | **0.8480** | **0.9690** | 0.0069 / 0.0016 / 0.059 / 0.251 | 0.0055 / 0.127 | 0.0001 / 0.005 | 0.2216 / 0.2259 |

- 推理/大小/训练时间（CPU）：小 MLP 训练 40 epochs 约 **1.7 s**，JSON 390.5 KB /
  ONNX 85.0 KB；PyTorch CPU 延时 batch1/5/10/64 中位 0.017/0.034/0.036/0.047 ms
  （p95 0.018/0.036/0.038/0.051）；ONNX Runtime CPU 中位 0.0076/0.0086/0.0141/
  0.0335 ms（p95 0.0089/0.0094/0.0515/0.0504），ONNX 与 PyTorch 最大概率差
  **1.7e-5**。较大 MLP JSON 1,499 KB / ONNX 313 KB。
- 数据需求：同小 MLP 用 1 个训练比赛（seed1，3,412 样本，25 epochs）top1
  0.7682 / top5 0.9401；用 2 个训练比赛（6,919 样本，40 epochs）top1 0.8182 /
  top5 0.9628。说明数据量仍有价值但单比赛已能学到主要模式。
- 证据：`D:\AgentGamePipeline\evidence\r62b\models\offline_summary.json`、
  `model_small_mlp.{json,onnx}`、`model_medium_mlp.{json,onnx}`、`train.log`。

## 3. 运行时可行性与闭环验证

### 3.1 运行时策略与信息/规则边界

- `scripts/ai/LearnedMovePolicy.gd`：纯函数式 MLP 前向 + 动作编解码 +
  `legal` 94 维特征提取；默认不加载、不参与任何 tick。用 PackedFloat32Array
  扁平权重优化 GDScript 推理；与 Python/ONNX 12 用例概率最大差 **3.7e-5**、
  top-match **12/12**（`tools/authoring/test_learned_move_policy.gd` +
  `evidence\r62b\model_parity.json`）；GDScript batch 推理中位 batch1/5/10 =
  **0.554 / 2.795 / 5.582 ms**（p95 0.563 / 5.362 / 11.160 ms）。
- `scripts/ai/TacticalBotBrain.gd`：新增默认关闭的 `learned_move_enabled`
  （record `aiLearnedMove`，默认 false）与观察用 `get_move_intent()`。启用时
  只在 `_move_toward_impl` 用学习动作覆盖最终方向/速度（stay 停步），
  **不改变** `state`、任务键、TeamBrain/TeamPlan、BotDecision、TaskExecutor、
  BotViewControl、BotCombatExecutor、导航进度、碰撞/目标判定或合法感知；
  当 0.75 s 无进展（含 stay）或 `ai_motion_blocked` 时切回现有规则 steering
  并计数 `learned_fallbacks`；dodge/knife approach/yield 等仍走规则。
- 动作空间 16 方向 × 两档速度 + stay；slow=基础速度×0.6，fast=基础速度×1.0。

### 3.2 单机器人闭环与 8 Hz 批量推理

工具：`tools/authoring/probe_learned_move.gd`。真实 Gatehouse 比赛，双方开关+
混合性格规则教师；8 Hz（7.5 帧）对**所有存活 bot**构建法律观察并执行一次
`predict_batch`，只把其中一个 T 机器人（`T东侧突击手`）的预测动作送入
brain 的 opt-in 接口；仅在 LIVE/BOMB_PLANTED 阶段推理。规则对照（`rule`）
运行同一比赛/种子/探针但不应用模型动作（仍进行同步批量推理以隔离移动替换
本身的影响和测量推理开销）。团队战略/规则/合法信息边界与规则组相同。

配对结果（Gatehouse seed 1/2，各 2 回合，共 4 对回合；证据
`D:\AgentGamePipeline\evidence\r62b\closed-loop-{learned,rule}-s{1,2}.json`）：

| 指标 | learned | rule |
| --- | --- | --- |
| 结果 | 4/4 T ELIMINATION | 3 T ELIMINATION + 1 T BOMB EXPLODED |
| 目标 bot 存活到回合结束 | 4/4 | 2/4（另 2 回合死亡/释放） |
| 目标执行失败 | 0 | 0（全 bot 真实失败 0） |
| 安全回退次数/回合 | 1、2、4、4 | 0（未启用） |
| 学习指令帧数/回合 | 1571–1679 | 0 |
| 目标移动距离/回合 | 92.17–95.33 m（均 93.41） | 85.07–86.09 m（均 85.62，按存活样本） |
| 帧时间 mean / P95 / P99 平均 | 2.47 / 5.81 / 11.17 ms | 2.31 / 5.47 / 9.94 ms |
| 8 Hz 批量推理每次 mean / P95 / max | 4.45 / 7.58 / 8.45 ms | 3.56 / 7.55 / 9.18 ms |
| 路径查询/回合 | 623–1203（均 819） | 539–1031（均 744） |
| SCRIPT ERROR | 0 | 0 |

- 学习移动在真实碰撞/导航兜底下可运行，回退实际触发（无卡死无执行失败）；
  8 Hz 批量推理对 2–5 个存活 bot 的 GDScript 耗时处于 125 ms 周期预算内，
  帧 P95 约 5.8 ms，未见路径查询上升（相比 P2 后自然基线约 2.4 ms mean /
  3.9 ms P95 的差异需注意 headless 对局/探针负载不同；精确数字见上表）。
- 4 回合样本存在明显方差与单 bot/单图/静止玩家偏差，**不构成胜率、生存率或
  优于规则 AI 的结论**；仅用于验证离线→闭环接口、回退安全、批量推理与计时。

## 4. 证据与复现

- 数据：`D:\AgentGamePipeline\evidence\r62b\data\gatehouse-seed{1,2,3}.jsonl`
  （+ `.meta.json`）。
- 模型/离线评估：`D:\AgentGamePipeline\evidence\r62b\models\offline_summary.json`、
  `model_small_mlp.{json,onnx}`、`model_medium_mlp.{json,onnx}`、`train.log`。
- 闭环：`D:\AgentGamePipeline\evidence\r62b\closed-loop-{learned,rule}-s{1,2}.json`
  及 `*-run.json`/日志；一致性：`model_parity.json`。
- 复现命令（跨窗口重型锁）：
  - 采集（每 seed）：`py -3.12 tools/authoring/run_probe.py ... --script
    tools/authoring/probe_move_dataset.gd -- <out.jsonl> gatehouse <seed> 3 360`
  - 离线：`py -3.12 tools/ai/train_move_model.py --data-dir <data> --out-dir
    <models> --test-match gatehouse-seed3 --epochs 40`
  - 闭环：`run_probe.py ... --script tools/authoring/probe_learned_move.gd --
    <out.json> <models/model_small_mlp.json> gatehouse <seed> 2 learned|rule 240`
  - 运行时一致性：`godot --headless --path <repo> --script
    tools/authoring/test_learned_move_policy.gd -- <model.json> <parity.json>`

## 5. 测试

- `TacticalBotTests` **56 PASS**：新增
  `learned_move_feature_parity_override_and_fallback`（94 维特征 parity、
  16 方向×慢/快+stay 动作编解码、仅覆盖 steering 且保持 OBJECTIVE 任务、
  stay 0.75 s 触发规则回退）。
- `tools/tests/test_move_schema.py` 3 项：动作空间 round-trip、特征维度、
  oracle/隐藏信息泄漏白名单拒绝、committed fixture 特征一致。
- `tools/ai/move_schema.py` 自检通过（MOV_SCHEMA_OK dim=94 actions=33）。
- `TacticalBotTests` 既有 55 项与默认行为保持（学习移动默认关闭）。
- 其他受影响套件验证见 PR 检查记录；无重导出。

## 6. 限制与下一步

- 数据仅 Gatehouse 3v3、9 回合、单教师（规则 AI 双方开关+混合性格）；
  不能证明跨图泛化或类人移动；33 动作长尾仍有缺类，需要更多回合/地图覆盖。
- 离线准确率高是对规则 AI 的模仿；真实类人需要真人轨迹、人工偏好或环境
  奖励反馈（R62-A 已列出风险），不能将本结果表述为类人能力。
- 闭环仅单 bot、2 种子 ×2 回合、静止玩家；未做闭环行为分布/位置占据 EMD/
  任务完成率的统计推断，也未接入正式游戏配置/默认开关/导出包。
- 运行时只有 GDScript 推理路线实测（batch10 中位 5.6 ms，p95 11.2 ms）；
  若进入生产需评估 ONNX Runtime GDExtension 或更小模型，当前未安装/构建，
  勿把本实验路径当作默认发布路径。
- 下一步（如继续 R62-C/R63）：补齐多地图更多回合数据并做按比赛切分的
  held-out 泛化；在不改变合法信息/规则/团队战略前提下做更大样本公平对照；
  继续保留安全回退、默认关闭与证据收口，不让学习实验阻塞 R61-D 试玩候选。
