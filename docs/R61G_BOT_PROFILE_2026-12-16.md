# R61-B/C：统一 BotProfile、三档难度与三种性格（2026-12-16）

基线：main `4b3fceb`（P2 收口）。默认仍为普通难度 + 无性格 + 无武器偏好，
`team_brain_enabled` 与 `bot_decision_enabled` 保持默认 false；不重新导出。

## 1. 统一 BotProfile

新增纯函数模块 `scripts/ai/BotProfile.gd`（无导航/物理查询，不在 tick 中运行）：

- `BotProfile.build(difficulty, personality_mode, fixed_personality, seed, actor_key, weapon_preference)`
  返回 `difficulty / personality / aggression / patience / teamwork /
  weapon_preference / params / seed / actor_key`。
- **难度**：`easy / normal / hard`。普通档与改动前基础参数逐项相同：
  `reaction_time 0.34`、`aim_acquisition_time 0.30`、`aim_tracking_time 0.16`、
  `recoil_compensation 0.006`、`crouch_during_combat_chance 0.34`、`dodge_interval 1.8`。
  简单/困难只调反应、瞄准获取/跟踪、后坐力补偿与战斗姿态/横移间隔，不改
  地图视野距离、FOV、LOS/烟雾/闪光等合法感知规则，不改血量、伤害、移动物理。
- **性格**：`assault / cautious / cooperative` 连续参数 `aggression / patience /
  teamwork ∈ [0,1]`，每档有连续区间；同一 `(seed, actor_key)` 的取值确定可复现，
  不使用难度作为种子，因此难度与性格/个体差异解耦。`mixed` 模式按
  `(seed, actor_key)` 确定性分配原型。
- **复用现有参数**：连续参数直接映射到已有可调项与效用：
  - `self_defense_range_meters = 20 * (0.7 + 0.6 * aggression)`（8–45 m）
  - `retreat_health_ratio = 0.35 - 0.20*(aggression-0.5) - 0.10*(patience-0.5)`
  - `hold_angle_seconds = 1.25 + 1.0*(patience-0.5)`
  - `BotDecision`：engage 分数 `+(aggression-0.5)*30`；support 分数
    `+(teamwork-0.5)*24`；investigate 分数 `+(teamwork-0.5)*16`；撤退阈值使用
    `retreat_threshold`；耐心缩放切换余量与最短驻留（0.5 时为原 8.0 / 0.75 s）。
- **武器偏好**：独立于难度/性格的 `weapon_preference` 主武器有序列表；
  购买时在可负担且不超出现有半起预算上限的偏好中选择，空列表保持原分工逻辑。
- **接入**：`TacticalBotBrain.configure()` 应用配置并把 profile 暴露在快照；
  record 的 `aiDifficulty / aiPersonalityMode / aiPersonality / aiProfileSeed /
  aiWeaponPreference` 可覆盖 `GameState.bot_*`；显式 `aiReactionTime` 等记录字段
  仍优先于 profile，旧测试/探针控制不变。默认关闭时行为与参数不变。

## 2. 受控实验（参数确实改变行为）

证据 `D:\AgentGamePipeline\evidence\r61g\controlled.json`，工具
`tools/authoring/probe_bot_profile.gd`：

| 难度决斗（同一移动靶、固定 RNG） | 反应/瞄准获取 | 首枪帧 | 首枪延迟 | 总射击 |
| --- | --- | ---: | ---: | ---: |
| easy ×2 | 0.55 / 0.48 | 42 / 42 | **0.700 s** | 9 / 7 |
| normal ×2 | 0.34 / 0.30 | 35 / 35 | **0.583 s** | 9 / 10 |
| hard ×2 | 0.22 / 0.20 | 29 / 29 | **0.483 s** | 13 / 13 |

性格支援任务（真实 utility brain + support_fight 命令，同一 seed）：

| 性格 | aggression / patience / teamwork | 决策动作 | 结果 |
| --- | --- | --- | --- |
| assault | 0.86 / 0.28 / 0.25 | objective | 继续推进自己的任务 |
| cautious | 0.26 / 0.87 / 0.33 | objective | 守住原任务 |
| cooperative | 0.52 / 0.61 / 0.77 | **support** | 接受支援任务 |

同一 profile 在纯决策矩阵中：assault `far_fight→engage`、support_task→objective；
cautious 两者均 objective；cooperative `support_task→support`。

武器偏好（固定难度 normal / hard / easy 与不同性格仍独立生效）：

| 配置 | 偏好 | 购买结果 | 余额 |
| --- | --- | --- | ---: |
| 默认 | `[]` | rifle | 500 |
| hard + assault | `smg, rifle` | **smg** | 1700 |
| easy + cooperative | `smg, rifle` | **smg** | 1700 |
| normal + cautious | `sniper, rifle` | **sniper** | 250 |

## 3. 有限自然比赛验证

证据 `D:\AgentGamePipeline\evidence\r61g\natural-*.json`：Gatehouse 3v3，
seed 1，1 回合，TeamBrain + BotDecision 开（仅用于本验证，默认开关仍关）。
单回合只用于验证接入、可运行与行为指标变化，不作强度/胜率结论；三图综合
验收留 R61-D。

| 组 | 胜者/原因 | 平均/P95 帧时间 | 观察到的差异 |
| --- | --- | --- | --- |
| normal + off（对照） | T ELIMINATION | 1.54 / 3.04 ms | neutral 参数 0.5/0.5/0.5，self_defense 20 |
| easy + mixed | T ELIMINATION | 1.39 / 2.63 ms | 相同 actor_key 得同一性格与连续值，反应 0.55 |
| hard + mixed | T ELIMINATION | 1.45 / 2.92 ms | 同性格/个体值不变，反应 0.22 |
| normal + assault | T ELIMINATION | 1.43 / 2.84 ms | 三 bot aggression 0.77–0.90、self_defense 23.2–24.8 |
| normal + cautious | CT ELIMINATION | 1.37 / 2.58 ms | aggression 0.30–0.33、patience 0.70–0.87、self_defense 17.6–18.0 |
| normal + cooperative | CT ELIMINATION | 1.34 / 2.42 ms | teamwork 0.75–0.94、support 任务更常被采纳 |

- 所有自然组退出码 0、无 `SCRIPT ERROR`、无真实执行失败；帧时间保持 P2 后
  低耗时区间；未新增路径查询或 tick 内 profile 计算。
- 各组 bot 列表可能只包含回合结束时仍存活的 actor；死亡 actor 已在结算前后
  释放，因此不把列表数量当作阵容规模。

## 4. 验证

- `TacticalBotTests` **55 PASS**，新增 `bot_profile_difficulty_personality_and_weapon`：
  普通档=基础参数、难度/性格解耦、连续值区间与确定性、mixed 分配、武器偏好
  独立性、BotDecision 中性等价与性格差异、brain 接入与显式字段覆盖、真实购买。
- `test_bot_decision` **35 checks**（新增中性等价与性格/耐心/撤退阈值断言）。
- `TacticalBombTests` 29、`MainStateFlowTests` 52、
  `GatehouseMatchIntegrationTests` 6、`ClassicMovementTests` 通过、
  `test_task_executor` 36 checks。
- 拆弹边界：本切片未修改 P2 的 `_c4_recovery_cost` 与拆弹时间缓存逻辑；
  `TacticalBombTests` 重跑通过。

## 5. 限制与下一步

- 未新增难度/性格菜单 UI；本切片通过 GameState / record 配置和探针验证，
  R61-D 三图综合验收后再讨论默认启用与入口呈现。
- Gatehouse 单图单回合样本只验证接入与行为差异，不代表平衡或胜率。
- 性格连续参数区间与效用权重是首版经验配置；后续三图验收应按实际行为分布
  （接战时机、支援采纳、转点/拆弹窗口）校准，不能据单回合改参数。
- 难度/性格不改变合法感知、血量、伤害和移动物理；若后续需要更强区分度，
  优先在瞄准误差/反应/战术倾向内调，不触碰规则。

## 6. 空间与证据

- 证据：`D:\AgentGamePipeline\evidence\r61g\`（`controlled.json`、
  `natural-*.json` 及 run/log）。
- 工具：`tools/authoring/probe_bot_profile.gd`；`probe_ai_perf.gd` 增加可选
  profile 参数。
- 未重新导出试玩包。
