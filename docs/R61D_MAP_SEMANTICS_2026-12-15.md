# R61-D：轻量地图语义与语义驱动视角（2026-12-15）

P1 第一切片：复用现有导航网络与物理世界射线，自动提取空间语义，并让
`BotViewControl` 用空间类别与合法情报选择观察方向，替代固定摆头。

## 1. 空间语义

新增 `scripts/ai/BotMapSemantics.gd`（按需采样，1.5 m 网格缓存，无人工标注）：

| 字段 | 来源 |
| --- | --- |
| `space_class`（corridor / room / open） | 8 向水平 3 m 射线，最窄对向宽度与开放度 |
| `width` / `openness` | 最窄对向射线距离和 / 射线平均通行度 |
| `nav_degree` / `junction` | 最近导航节点的连接数与 ≥3 判定 |
| `cover_near` | 相邻导航边是否带 `cover` 属性 |
| `look_yaw` | 最开阔射线方向 |
| `transitioned` | 与上一次采样相比空间类别是否变化 |

几何与拓扑都复用现有导航/碰撞；不重建导航网络，不改变寻路代价。

## 2. 视角控制

`BotViewControl.travel(direction, delta, context)` 不再固定幅度：

- 走廊：肩部观察幅度 0.42 rad，保留更多前方视野；
- 房间/交汇：0.62–0.70 rad；
- 开放空间：0.85 rad；
- 合法情报（近期受击、听觉记忆、队友报点）把观察中心偏向已知点
  （相对路线方向最多 ±0.95 rad），同时把摆幅压到 ≤0.35 rad。

`TacticalBotBrain._move_toward()` 传入 `_map_semantics.sample()` 与
`_legal_attention_point()`；移动方向仍不读取视角。快照新增 `space_class`。

## 3. 验证

- `TacticalBotTests` 50 PASS：
  - `map_semantics_extracts_space`：空地为 open，两侧平行墙为 corridor 且测得宽度；
  - `view_attention_uses_space_and_intel`：开放空间摆幅大于走廊；合法情报把视角
    中心偏到已知点一侧。
- `TacticalBombTests` 29；`MainStateFlowTests` 52；`GatehouseMatchIntegrationTests` 6；
  `ClassicMovement` 通过。
- 自然对照（Inferno seed 1，2 回合，both 组，证据
  `D:\AgentGamePipeline\evidence\r61d\semantics.json`）：

| 回合 | 结果 | 安放 | 切换 | 真实失败 | plan_stale |
| --- | --- | --- | --- | --- | --- |
| R1 | T，BOMB EXPLODED | B | 133 | unreachable 2 | 5 |
| R2 | T，ELIMINATION | B | 177 | unreachable 2 | 4 |

两回合均完成安放并 T 胜。

## 4. 限制

- 目前只有"空间类别 + 开阔方向 + 覆盖边"的轻量语义；尚未形成显式房间/连通区域图，
  可观察区域仍是射线近似而非完整可见多边形。
- `transitioned` 只记录类别变化，尚未驱动额外行为。
- 末段 `blocked` 与 `进攻队员3` 运行期 `no_route` 未在本切片处理。
- 默认开关不变，未重新导出。

## 5. 下一步

1. P2 决策分频：分离物理/视角（60 Hz）、感知（10–20 Hz）、个人决策（5–10 Hz）、
   团队规划（1–2 Hz + 事件），实测 CPU、延迟与稳定性。
2. 跟进 `进攻队员3` 运行期 `no_route` 与末段 `blocked`。
3. P3：在基础行为稳定后再做难度、性格与 MLMove 式学习行为研究。
