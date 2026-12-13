# R59-B：Modern CS 三图移动资格状态（2026-12-13）

结论先说：**当前源码上的三图 Modern CS 资格没有完成，因此默认移动方案继续是 `current`。**
本文记录为什么不能沿用旧证据、以及完成它需要的准确步骤，避免用“看起来差不多”代替实验。

## 1. 为什么不能借用 10 月证据

仓库里现有的对照是 `docs/evidence/three-map-movement-20261025/summary.json`，参考档案
`current@b0378218`。但 `b0378218` 之后移动相关代码仍有变更，例如：

- `d9f0d81`：分离 Modern 加速度参考与姿态速度上限；
- `2591c68`：把武器/姿态速度上限共享给战术 AI。

旧资格还明确记录 `release_ready = false`，点位资格（`point_qualification.complete`）也没完成。
把这份证据直接标到当前 head，等于把过期结论当新结论用。

## 2. 现有链路（当前源码可用）

| 步骤 | 入口 |
| --- | --- |
| 冻结地图身份/清单 | `tools/freeze_qualified_map_jumps.py` |
| 几何候选筛选 | `tools/authoring/survey_tactical_jumps.gd` |
| 60/120 Hz 轨迹采集 | `tools/authoring/capture_classic_jumps.gd`、`movement_current_observation.py` |
| 点位资格汇总 | `tools/build_map_jump_qualification.py` |
| 矩阵/轨迹分析 | `tools/jump_rate_analysis.py`、`tools/validate_map_jump_audit.py` |
| 人工观察入口 | `tools/movement_current_observation.py`（`human_review=pending` 是设计行为） |

`movement_current_observation.py` 的 `launch` 需要人工启动并分段（60 Hz 建议 45 s 一段），
不是纯自动化实验；这也意味着“无人值守跑三图”本身不成立。

## 3. 完成当前 head 资格所需的步骤

1. 对 Inferno / Mirage / Dustline 重新冻结身份与候选清单（当前源码、当前碰撞资源）。
2. 每张图在 60 Hz 与 120 Hz 各采集固定路线：急停、跳跃、台阶、斜坡、窄道、地图可达性。
3. 用 `build_map_jump_qualification.py` 生成点位收据，逐点核对 `wrong_elevation` /
   `outside_target` / `blocked_direct_route`。
4. 人工盲测 A/B（Current vs Modern CS），记录主观手感与失败样本。
5. 只有点位资格完成且没有“直接路线被墙挡住”的点，才给出默认方案建议。

## 4. 本批的建议（基于证据边界）

- **继续把 `current` 作为默认**：它是唯一有生产验证的方案；`modern_cs` 只有测试 API。
- 不因为“Modern CS 更接近 CS2 参数”就切换默认；参数接近不等于三图路线可达、急停与跳跃资格通过。
- 下一片单独执行上面的 1–4 步；在完成前，R59-B 不宣称移动方案变更。

## 5. 与其它未完成项的关系

- 整场多回合自然比赛对照：R59-B 只做到首次安放（见 `R59B_NATURAL_ACCEPTANCE_2026-12-13.md`）。
- 新试玩包：应等移动资格与整场对照都有结论后再打包，避免把未验收的移动方案带进包。
