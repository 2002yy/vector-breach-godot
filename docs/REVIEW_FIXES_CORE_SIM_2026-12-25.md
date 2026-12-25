# 游戏基本框架与快速模拟环境子代理盲审修复（2026-12-25）

两个只读子代理盲审当前 main `42a8199` 的较早切片：

1. 游戏基本框架 / 对局生命周期；
2. 快速模拟 / 训练环境契约，以及有界的地图加载/导航/碰撞构建检查。

本批修复确认的 High/Medium 问题及必要 Low 项；不改默认 AI 开关、不训练神经网络、
不导出试玩包。基线分支 `review-fixes/core-and-env`。

## 1. 游戏基本框架 / 对局生命周期

盲审发现：

- **High — 暂停菜单仍让手雷飞行/爆炸并伤害**：`GrenadeProjectile` 不检查
  `RoundManager` 阶段；暂停中刚体物理与引信继续。已修：仅 `LIVE`/`BOMB_PLANTED`
  允许推进引信/烟雾/物理，暂停或回合结束时冻结刚体；`FireArea` 同样只在
  `LIVE`/`BOMB_PLANTED` 推进伤害。新增 `TacticalBombTests` 用例
  `paused_grenade_and_fire_freeze` 验证暂停冻结、恢复继续。
- **Medium — 回合结束/赛果阶段仍运行爆炸/燃烧伤害且提前 return 跳过清理**：
  `FireArea`/`GrenadeProjectile` 已加阶段门闸；`Main._on_round_restart_requested`
  将 `_clear_round_drops()` 移到 `match_complete` 分支之前，终局返回前清理地面武器/
  手雷/烟/燃烧区。
- **Medium — 开镜状态泄漏到丢枪、死亡、观战和下一回合**：`WeaponSystem.drop_current_weapon()`
  取消开镜；`Main._on_player_died()` 在观战前取消开镜与换弹；`Main._on_round_restart_requested()`
  在回合重开前取消开镜，观战相机恢复正常 FOV。
- **Medium（仅 TeamBrain）— 暂停/回合结束时团队计划时钟继续走**：
  `CombatSandbox._physics_process` 现在只在 `LIVE`/`BOMB_PLANTED` 累加计划时钟、
  推进冷却和发布计划；暂停/冻结/结算不会让支援到期、情报过期或计划冷却流逝。
- **Low — 暂停期间角色物理仍推进**：`PlayerController`/`TacticalActor` 在
  `PAUSED_MENU` 提前返回，冻结移动/重力/闪白；`TacticalEquipment.tick` **保留**
  暂停期间运行，因为现有 MainStateFlow 契约明确要求“暂停不能取消已投出的手雷
  库存恢复并留下空槽”，盲审建议的跳过 tick 会破坏该现有契约，故不采用。
- **Low — ROUND_END 仍可拾取掉落 C4**：`Main._try_begin_objective_interaction()`
  增加 `RoundManager.can_player_move()` 检查；`_update_objective_interaction()`
  同样只允许 `LIVE`/`BOMB_PLANTED`。

未改/待确认（记录为残余风险）：

- CT 0 号 bot 每正常回合自动获得免费拆弹钳（`CombatSandbox._assign_bomb_roles`）：
  可能是旧平衡约定，盲审未验证合同，保持不改。
- classic 地图异步重载期间按 Esc/返回选图的竞态窗口：仅静态推测，未复现，未改；
  后续可加 generation/loading guard。

## 2. 快速模拟 / 训练环境契约

盲审发现：

- **High — BehaviorSelectionEnv 40 维观测泄露隐藏敌人距离**：
  `TacticalBotBrain._decision_context()` 只检查 `_target != null`，未检查 `visible`；
  `BotPerception.scan()` 在不可见时仍保留最近敌人，导致 `features[1]` 与候选
  engage 分数随隐藏敌人距离变化。已修：`target_distance` 仅在 `visible` 时计算；
  `test_behavior_env.gd` 增加隐藏种子 `features[1]` 中性常量断言。
- **Medium — RealMapTrainingEnv 加载失败仍 ready**：布局/碰撞场景缺失或碰撞
  形状数为 0 时，`_load_classic_map` 返回 false、写入 `setup_error`、不缓存失败
  地图，`_load_map` 不标 `ready=true`；`_step_setup` 透传具体 `setup_error`。
- **Medium — `layout="mixed"` 永远不生效**：`varied` 才按 seed 选单族；`mixed`
  保留 `_` 分支的 3 盒+3 同伴布局；`test_real_map_env.gd` 增加 mixed 断言（29 checks）。
- **Medium — 经典地图绕过验证门禁**：`RealMapTrainingEnv._load_classic_map` 现在
  无条件经 `ClassicMatchLayout.load_authored()`（schema/hash/点/链接/出生点/目标
  校验），与产品加载一致；失败走 setup_error。
- **Medium — BehaviorSelectionEnv 非法 scenario/map 静默回退**：新增允许列表校验
  （`SUPPORTED_SCENARIOS` / `ARENA_MAPS` / task_mode），非法返回 `error`，server
  返回 `ok=false`、client 抛错；`test_behavior_env.gd` 增加负例（70 checks）。
- **Medium — ObservationBehaviorEnv 手动 yaw override 跳过移动**：
  `step(override_yaw)` 现在仍推进脚本路线 `_update_bot_movement(dt)`，只替换视角
  更新且不报告人为自然转身率；`test_observation_env.gd` 增加移动推进断言（46 checks）。
- 未改的 Low：结束后再次 `step()` 的各环境 terminal 语义差异、动作越界处理差异、
  Behavior/Observation 未纳入 `verify_timing_contract.py`、RealMap fast/reload 仅
  覆盖 L4；以及 `task_mode`/`task_type` 仍保留在 BehaviorSelectionEnv observation
  字典（下游 `collect_sequential_value.py` 读取 `obs["task_type"]`，未擅自移除）。
  这些作为后续契约清理项记录。

## 3. 验证

- `TacticalBotTestRunner` 61 PASS；`MainStateFlow` 53；`MatchLifecycle` 13；
  `GatehouseMatchIntegration` 6；`TacticalBomb` **30**（新增暂停冻结用例）。
- `test_behavior_env.gd` `BEHAVIOR_ENV_TEST_OK checks=70 failures=0`；
  `test_observation_env.gd` `checks=46 failures=0`；
  `test_real_map_env.gd` `checks=29 failures=0`。
- tooling gate `files=36 cases=185`；Python 选择集待最终门禁复核；
  `git diff --check` clean。
- 未重新导出试玩包；未跑完整 RL 训练/长时对局；旧 R62/R63/R64/R65/R66 证据
  仍是历史留档，不冒充本批修复后重跑结果。
