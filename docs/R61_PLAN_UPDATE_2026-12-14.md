# R61：计划更新与行为节奏（2026-12-14，第一切片）

R60-C 收尾的四组对照里，两者同开（TeamBrain + BotDecision）出现高频 `plan_stale`：
计划每次版本变化都会取消正在执行的个人任务，即使该任务自己的目标没有移动。
支援分配、增援、支援到期都会推进版本，于是个人任务被反复打断、重新决策。

## 1. 本切片

- `TaskExecutor.observe_plan(version, current_key)`：版本变化时比较任务键。
  - 任务键不变 → 采纳新版本，任务继续运行；
  - 任务键变化 → `plan_stale`（目标真的移动）；
  - 不传 key 的旧调用保持原行为，避免破坏既有探针。
- `TacticalBotBrain` 传入 `_task_key(_executor.action)`，不再只看版本号。

## 2. 证据

Inferno（`inferno-classic-local`），seed 1，2 回合，both 组（TeamBrain + BotDecision）。
计数器为全部 bot 合计；证据 `D:\AgentGamePipeline\evidence\r61\both-plan-update*.json`。

| 指标 | 修复前 | 修复后 |
| --- | --- | --- |
| 决策切换（R1 / R2） | 484 / 28 | 60 / 19 |
| `plan_stale`（R1 / R2） | 26 / 17 | 10 / 5 |
| 执行成功（R1 / R2） | 436 / 0 | 2 / 0 |
| 中断/恢复 | 5/4、1/1 | 3/3、3/3 |
| 结果 | CT / CT，无安放 | CT / CT，无安放 |

修复前的 436 次"成功"主要来自被计划更新打断后反复完成的短任务，不是有效推进；
修复后任务能持续运行，成功次数回落到真实完成量。

- `test_task_executor.gd`：36 项检查，0 失败（新增"无关计划更新不取消任务"与
  "任务键变化仍然取消"）。
- `TacticalBotTests`：44 PASS。
- both 组重跑无 `SCRIPT ERROR`，退出码 0。

## 3. 限制

- 2 回合小样本，只用于验证节奏改善，不作为胜率结论。
- both 组仍未安放：计划更新不是唯一原因，接近爆点后的个人行为抢断仍需处理。
- 默认开关不变，未重新导出。

## 4. 下一步

1. 进攻承诺：objective 任务接近爆点时提高 hold/objective 权重，减少 reload/retreat 抢断。
2. 难度参数：反应时间、瞄准误差、视野、后坐力补偿、闪避/蹲伏。
3. 性格与战术风格：进攻性、耐心、团队倾向、武器偏好。
