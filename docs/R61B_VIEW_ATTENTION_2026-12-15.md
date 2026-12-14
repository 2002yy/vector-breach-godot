# R61-B：独立视角与注意力（2026-12-15）

路线修正后的第一个切片。参考早期官方 CS Bot 的"移动与观察分开控制"原则，
先修视角耦合，再谈难度、性格与地图语义。

## 1. 源码对照

| 能力 | 早期官方 CS Bot（GDC 2004） | 本仓库（c8a80cb 之前） |
| --- | --- | --- |
| 视角 | 独立注意力/视角系统，移动时仍观察环境 | `_move_toward()` 每 tick 把视角对准移动方向 |
| 感知 | 受视野、遮挡、反应时间限制 | 受同样限制，但视角被移动锁死 |
| 决策频率 | 执行 30 Hz、完整思考 10 Hz（ReGameDLL `bot.h` 常量） | 感知/决策/移动都跟物理帧 |
| 地图语义 | 隐蔽点、入口等行为语义 | 导航网络只表达可达性 |

引用资料由需求方提供：官方 CS Bot GDC 2004 演讲、ReGameDLL_CS `bot.h`。
不把早期实现等同于现代 CS2 官方 AI。

## 2. 具体缺陷

- `_move_toward()` 末尾 `_aim_at(actor.global_position + direction, ...)`：移动方向
  直接写 `actor.rotation.y`，感知的 FOV/遮挡判定因此只看路线前方。
- 只有 `_move_to_or_hold()` 到位后的 `_watch_time` 小幅摆动（±37°），移动中没有任何
  侧向观察；侧翼/拐角后的敌人只能等机器人转向才可能进入合法视野。
- 这不违反视野规则，但让"看得见"完全取决于移动路径，和官方"移动与观察分开"原则相反。

## 3. 最小改动

新增 `scripts/ai/BotViewControl.gd`：

| 意图 | 行为 |
| --- | --- |
| combat | `look_at(point)`：瞄准目标，沿用原有转向速度 |
| travel | 面向路线，叠加 `sin(t * rate) * amplitude` 的肩部观察；幅度 0.70 rad（约 40°），小于半视野，路线前方始终可见 |
| idle | 到位后的原地小幅观察（沿用原 `_watch_time` 行为） |

- `_aim_at()` 改为委托 `BotViewControl.look_at()`，所有瞄准调用点不变。
- `_move_toward()` 不再写视角，改为 `_view.travel(direction, delta)`；移动仍由
  `apply_ai_navigation(direction, ...)` 执行，方向与视角互不读取。
- `_watch_yaw` 改为移动方向基准，到位后由 `_view.idle()` 使用。
- 扫描参数可通过角色记录覆盖：`aiViewScan`、`aiViewScanAmplitude`、`aiViewScanRate`。
- 合法视野、遮挡、闪光、反应时间规则未改；旧 AI 路径同样获得肩部观察（有意的行为改进，
  默认开关仍关闭）。

## 4. 受控验证

`TacticalBotTests` 48 PASS，新增：

- `view_and_movement_are_independent`：机器人沿 +X 移动时，视角与移动方向的偏差
  超过 0.25 rad，同时位置持续推进。
- `view_scan_finds_side_enemy`：侧翼敌人（移动方向约 63° 外）只有在肩部观察开启时
  才进入合法视野；关闭扫描的对照组在同样时间内始终看不到。

其余：`TacticalBombTests` 29、`MainStateFlowTests` 52、
`GatehouseMatchIntegrationTests` 6、`ClassicMovement` 通过。

## 5. 自然比赛对照与新发现

`probe_attack_commitment.gd`，both 组，Inferno seed 1，2 回合
（`D:\AgentGamePipeline\evidence\r61b\view.json`、`death.json`）：

- 两回合仍 `CT/CT`、无安放；携弹者接近到 B 点约 8 m。
- 关键发现：约剩余 42 秒时计划 `scouted_switch:A`，`objective_target` 从 B 跳到 A
  （距离 60.3 m），携弹者随即 `investigate` → `hold`，停在 B 点直到回合结束。
- 携弹者不是被打死（每回合仅 1 名 T 阵亡，且不是携弹者）；它被计划改点带走后
  没有完成安放。此前"被未见角度击杀"的判断只适用于更早的样本，不能解释这两回合。

这说明当前最直接的安放阻塞是**计划改点没有考虑携弹者已接近当前爆点**，
不是视角，也不是任务切换。视角切片仍然有效，但它不是这两回合的根因。

## 6. 下一步

1. 独立 PR：`TeamPlan._desired_t_switch()` 增加携弹者承诺/路程约束——
   携弹者已接近当前爆点、或到新爆点的路程加安放时间不划算时，不切换到另一个点；
   改点后若携弹者仍停在原点，应报告计划失败而不是静默 hold。
2. 修完后重跑 both 组自然对照，再评估视角切片对发现侧翼敌人的实际收益。
3. 之后按修正后的路线做 P1 地图语义、P2 决策分频；难度/性格暂缓。
