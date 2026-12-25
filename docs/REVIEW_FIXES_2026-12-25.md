# 历史切片子代理盲审与修复（2026-12-25）

针对 R63-A 运行时局部避让和 R64-A/R64-B 自然观察正式接入，启动两个独立只读
子代理盲审当前 main `83c8fd1`（工作树分支 `review-fixes/r63a-r64b`）。两者均未发现
High 级缺陷；本批修复已确认的 Medium 问题和必要的 Low/文档口径，不改默认 AI 开关、
不训练神经网络、不导出试玩包。

## 1. R63-A 运行时局部避让

盲审确认：

- **Medium — stuck 计数陈旧**：`_avoidance_stuck_ticks` 按 60 Hz 持续累加到 999，
  等待时虽然完全封死仍累积；解阻后即使路已畅通，仍长时间 0.6× 慢速并每 4 tick
  做 16 方向扫描；`_stop`/队伍命令变化不清理。已修：`_stop` 默认与队伍订单真实
  变化时清理 avoidance 瞬时状态；等待分支保留 wait 缓存与姿态，但等待期间不累计
  stuck；实际位移达标直接把 stuck 归零，按 60 Hz 封顶 120 tick；缓存键加入目标方向
  扇区。
- **Medium — 运行时规则并非训练环境逐项等价**：运行时 direct 仅查 0.55 m，
  没有 R62-G 训练环境的 0.95 m direct 前瞻和 0.95 m 扫描加分。保留该性能取舍，
  在 R63A 文档顶部和实现说明中明确区分，不再用旧 R62-G 证据宣称完全等价；
  如恢复 0.95 m 需重新跑 L6/全图 A/B。
- **Medium（条件性）— 蹲伏导航边顺序**：避让净空探查原本发生在设置 crouch 之前，
  wait 又通过 `_stop` 清掉 crouch，低顶 `crouch:true` 边存在入口永久 wait 风险。
  已改为先应用当前边的 `crouch/walking` 姿态再做探查；wait 使用 preserve-stance
  停止。tracked 地图没有 crouch 边，因此仍是条件性修复。
- **Low — 诊断/测试**：`_stop` 重置 `avoidance_maneuver="direct"`；新增
  `runtime_avoidance_transient_reset_and_stance` 覆盖 stop 复位、保姿停止、方向
  变化缓存失效、实际移动清零 stuck。

未修复/残余风险：`local_avoidance_mode` 仍只在 `configure()` 读取，局中直接修改
GameState 不热切换已有 bot（按回合配置/测试使用）；多 bot 全员拥堵的最坏查询预算
未做压力探针；R63-A 原动态队友探针/全图性能 A/B 未重跑，旧数值为修复前留档。

## 2. R64-A / R64-B 自然观察与正式接入

盲审确认：

- **Medium — 新记忆绕过反应延迟并留下过期 `_pending_intel`**：新记忆刚出现时
  `memory_recheck_due==0` 会在同一 update 直接切到 memory，且 `_pending_intel`
  在 target 已是 memory 时永不清除，离开 memory 后立刻被再次拉回；pending memory
  也可打断 confirm。已修：新记忆激活当步不进入 recheck 分支，pending memory 触发
  条件排除 confirm，重检强制 memory 时清除 pending。
- **Medium — 记忆扫视期间停留计时仍递减**：远/后向 memory 在到达前就被切走。
  已修：`_dwell_remaining` 仅在 `not _saccade_active` 时递减，memory 也必须
  `_arrived()` 后才允许 `_choose_next`；新增 `natural_observation_memory_and_damage_intel`
  回归覆盖新记忆反应延迟、pending 清理、后向 memory 停留。
- **Low — 训练/评估环境 manual yaw override 不同步控制器**：已修
  `ObservationBehaviorEnv.step(override_yaw)` 在 natural 模式下调用 `sync_yaw`，
  且 override 步不报告人为巨大自然转身率；`test_observation_env.gd` 增加 3 条断言
  （45 checks）。
- **Low — 无来源伤害污染合法记忆**：`BotPerception.note_damage` 增加
  `damage_source_legal`，环境/友军无来源伤害不再把旧 `last_known_position` 当作
  新鲜合法注意点；`_legal_attention_point` 与 `_view_context` 的 age_ratio 均已
  使用该标志。
- **Low — 测试清理**：`_test_natural_observation_mode` 恢复 `GameState.player_team`。
- **文档口径**：修正“全局最短承诺 0.35 s”“所有目标切换均不重置速度（confirm
  例外）”等表述；明确自然模式角速度上限仅约束观察控制器，战斗 `look_at` 保留
  经典瞄准时长，所以 R64B A/B 的 10 Hz max 包含战斗段；R64A/R64B 旧 A/B/留出
  数值是修复前留档，本次未重跑完整 A/B 或 720 回合留出。

## 3. 验证

- `TacticalBotTestRunner.tscn`：**61 tests PASS**（新增 2 个回归：自然观察记忆/
  伤害合法性与 avoidance 瞬时状态/姿态）。
- `MainStateFlowTestRunner`：53 PASS；`MatchLifecycle` 13；`GatehouseMatchIntegration`
  6；`TacticalBomb` 29。
- `test_observation_env.gd`：`OBSERVATION_ENV_TEST_OK checks=45 failures=0`。
- Python 选择集 14 passed；tooling gate `files=36 cases=185`；ruff/format/`git diff --check`
  clean。
- 未重新导出试玩包；默认经典 AI 路径未改变开关/默认值；R65/R66 已有证据为本次
  修复前留档，不冒充修复后复测。
