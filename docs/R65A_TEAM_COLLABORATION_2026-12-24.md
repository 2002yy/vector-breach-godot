# R65-A：团队协作诊断与规则修正（2026-12-24）

基线 `cd27e17`（R64-B #200 已合并）；分支 `r65a/team-collaboration`。范围不变：
只使用既有 `TeamBrain` / `TeamPlan` / `BotDecision` / `TacticalBotBrain`，不重建团队
AI，不引入多智能体强化学习，不新建训练环境；默认经典 AI（`team_brain_enabled`
关闭）不变，不训练神经网络，不导出试玩包。

## 1. 完整比赛诊断方法

- `tools/authoring/probe_ai_perf.gd` 在 `team_brain_enabled` 时新增 10 Hz
  `team_diagnostics` 采样：T/CT 计划版本、原因、订单时间线；逐存活 bot 的团队订单
  role/site/target 与个人 objective role/site/target 一致性；C4 携带者、支援任务、
  安放转换时刻。
- `tools/ai/analyze_r65_team.py` 汇总 `summary.json`；`tools/tests/test_analyze_r65_team.py`
  覆盖聚合与“无回防转换不计为快速回防”。
- 完整对局矩阵（每阶段 24 回合）：3 张正式地图（inferno-classic-local /
  mirage-classic-local / dustline-depths）× seeds 1,2 × 4 组开关（每格 1 回合，
  normal 难度，improved local avoidance，观察模式 off）：
  - `team_p0`：TeamBrain 开、BotDecision 关、无性格；
  - `full_p0`：TeamBrain + BotDecision 开、无性格；
  - `team_mixed`：TeamBrain 开、BotDecision 关、混合性格；
  - `full_mixed`：TeamBrain + BotDecision 开、混合性格。
- 证据：`D:\AgentGamePipeline\evidence\r65a\baseline\`（修改前）与
  `D:\AgentGamePipeline\evidence\r65a\after_final\`（修改后）；两组均 24/24 exit 0、
  无 SCRIPT ERROR。

## 2. 修改前暴露的问题

整体指标（`baseline/summary.json`）：

| 组 | 回合 | 安放率 | 胜者 T/CT | 计划变更/回合 T/CT | 变化后置 T 次数 | 订单冲突率 | 冲突样本 kinds | carrier 冲突样本 | 支援样本 |
| --- | ---: | ---: | --- | --- | ---: | ---: | --- | ---: | ---: |
| team_p0 | 6 | 1.000 | 6 / 0 | 3.00 / 3.50 | 4 | 0.139 | site 11325 / target 11325 | 833 | 982 |
| team_mixed | 6 | 0.833 | 5 / 1 | 3.33 / 4.00 | 6 | 0.120 | site 9489 / target 9489 | 309 | 1074 |
| full_p0 | 6 | 0.833 | 5 / 1 | 2.67 / 4.17 | 4 | 0.008 | site 636 / target 636 | 0 | 1073 |
| full_mixed | 6 | 0.500 | 3 / 3 | 3.50 / 3.33 | 4 | 0.005 | site 418 / target 418 | 60 | 1157 |

暴露出的具体规则问题：

1. **团队计划与个人任务冲突（主要）**：`TacticalBotBrain._tick_team_support` 在
   `time_remaining < 80` 时让所有非携弹 T 跟随携弹者，直接覆盖 `objective_target`
   与 `plant_site_label`；TeamBrain 模式下 T 的 diversion bot 因此离开计划佯动点。
   基线团队模式冲突全部来自 T（T 冲突率 team_p0 25.1% / team_mixed 22.3%，CT 0）。
   例：dustline-depths team_p0 s1，三个 diversion bot 各有 744–827 个冲突采样。
2. **携弹者在计划有效时仍按个人报点转点**：`_tick_t_side_objective` 的“目标爆点收到
   敌情，携弹转点”分支没有检查 `team_order_active`，会用 `alternate_site_target`
   覆盖团队计划目标；full 臂中剩余 site/target 冲突（636/418 及 carrier 冲突 60）
   即来自此，且 mirage full_mixed s2 发生过 support_fight 0.2 s 后 scouted_switch
   与携弹者本地改点的叠加。
3. **安放后 T 计划仍继续**：`CombatSandbox._tick_team_plan` 只为 CT 传入
   `phase="planted"`，T 继续按 live 跑 `_update_tactical` / `_desired_t_switch`；
   基线 T 安放后计划变化 4–6 次（support_fight/support_expired），出现“炸弹已安放
   又分配临时支援任务”的无序调整。
4. **原携弹者死亡/新携弹者接手**：`TeamPlan` 不把新携弹者的个人订单改成 plant，
   `attack_site` 又由携弹者的 `plant_site_label` 反推；基线 `carrier_conflict_samples`
   / `carrier_without_plant_order_samples` 为 833（team_p0）、309（team_mixed）、60
   （full_mixed）。例如 mirage full_mixed s2 计划切 B 后新携弹者仍拿旧订单。
5. **计划变更叠加过快**：战术支援层不受战略 `REPLAN_COOLDOWN_S` 约束，且启动/到期
   不更新 `_last_change_at`；基线最小计划间隔 T 0.2 s（full_mixed，support_fight
   → scouted_switch）、CT 0.5–2.3 s（如 reinforce 后紧接 support_fight/expired）。
6. **支援者死亡后临时任务滞留**：`_update_tactical` 只在 8 s 到期时清除临时任务；
   mirage full_mixed s2 支援 bot 阵亡后仍拖到 `support_expired` 才恢复。
7. **计划版本变化重置无关 bot**：`apply_team_order` 对每个收到同一计划新版本的 bot
   都清零 `blocked_total_seconds` / `team_navigation_blocked`，即使该 bot 的
   role/site/target 完全没变，导致无关 bot 的受阻证据和恢复计时被计划搭便车重置。

## 3. 规则修正（仅 TeamPlan / CombatSandbox / TacticalBotBrain）

- `scripts/ai/TeamPlan.gd`
  - 计划自有 `attack_site`（初始由 plant 订单确定，只有被接受的 scouted switch 才更新），
    `CombatSandbox` 不再从携弹者当前 `plant_site_label` 反推战略目标。
  - 任意团队 `phase=="planted"`：CT 走回防/保枪划分；T 冻结战略订单，只清理一次临时
    支援任务，不再发新支援/转点。
  - 新增 `_desired_carrier_reconcile()`：存活携弹者没有 plant 订单或站点不符时，
    立即（不受普通冷却阻挡）将活着的携弹者设为计划 plant、其余活人 plant 降级为
    support/diversion，并清掉死亡携弹者的旧订单；普通非携弹者死亡不触发计划版本。
  - 共享发布冷却：support_fight 启动、到期、取消都更新 `_last_change_at`；新支援任务
    必须等待战略变更冷却结束，战略变更也继续受 4 s 冷却；被打断的支援任务返回
    `support_cancelled`；支援者已不在存活成员中时提前清理，不等 8 s。
- `scripts/combat/CombatSandbox.gd`
  - 安放阶段对 T/CT 都传 `phase="planted"`；T 的 context attack_site 取计划自有值。
- `scripts/ai/TacticalBotBrain.gd`
  - `apply_team_order` 只在 role/site/target 真正变化时重置受阻状态与计划响应时间；
    同一计划版本广播给未变成员不再清掉其受阻/恢复证据。
  - T 携弹者在 `team_order_active` 时禁用个人报点转点，目标改点权归 TeamPlan。
  - T 的 `_tick_team_support`：计划有效时 diversion 不再跟随携弹者；support 仅在
    携弹者计划站点一致时跟随，避免覆盖计划目标/站点。
- 新增 `TacticalBotTestRunner.gd` 用例
  `team_plan_post_plant_carrier_and_shared_orders`：覆盖安放后冻结与支援取消、携弹者
  重新指派且保留计划攻击点、非携弹者死亡不 bump 计划、支援者死亡取消、计划广播
  不重置未变订单的受阻计时；另补充 scouted switch 更新计划 attack_site 的断言。

## 4. 修改后完整比赛复测

同一 24 回合矩阵、同 seeds/地图/开关，重新跑完整对局（`after_final/`，24/24 exit 0、
无 SCRIPT ERROR）：

| 组 | 回合 | 安放率 | 胜者 T/CT | 计划变更/回合 T/CT | 变化后置 T | 订单冲突率 | carrier 冲突样本/支援样本 | 最小间隔 T/CT |
| --- | ---: | ---: | --- | --- | ---: | ---: | --- | --- |
| team_p0 | 6 | 1.000 | 6 / 0 | 2.33 / 3.67 | 0 | 0.000 | 12 / 760 | 0.5 / 1.4 |
| team_mixed | 6 | 0.833 | 5 / 1 | 2.50 / 4.17 | 0 | 0.000 | 0 / 848 | 1.6 / 0.8 |
| full_p0 | 6 | 0.833 | 5 / 1 | 3.00 / 4.50 | 2 | 0.000 | 2 / 1025 | 0.2 / 1.5 |
| full_mixed | 6 | 0.833 | 5 / 1 | 2.83 / 3.83 | 1 | 0.000 | 0 / 913 | 0.2 / 4.0 |

- 订单冲突：四组 `order_conflict_samples` 全部为 0（修改前 11325/9489/636/418），
  role/site/target mismatch 全部为 0；按性格分组 assault/cautious/cooperative 的
  冲突率全部为 0。
- 计划权威：T 安放后计划变更只剩安放瞬间的一次 `support_cancelled`（full 组
  1–2 次；team 组 0 次），不再有安放后 support_fight/scouted_switch；CT 安放后
  回防/保枪划分保持及时（各安放回合首次回防计划均在 ≤0.03 s 内发布）。
- 携弹者接替：`carrier_conflict_samples` 由 833/309/60 降到 12/0/2/0；残留仅
  发生在拾起 C4 到下一次 0.5 s 计划 tick 之间的短暂窗口（例如 mirage team_p0
  s1/s2 各 3/9 个采样），订单冲突仍为 0。
- 变更频率：战略改点/增援继续受 4 s 冷却；支援启动也进入共享冷却，不再出现
  support_fight 0.2 s 后紧跟 scouted_switch，或 reinforce 后紧接 support_fight
  的叠加。残留的短间隔仅来自自动支援到期/取消（含支援者死亡、安放取消）和
  携弹者死亡后的紧急 carrier_reassigned，属清理/紧急重指派而非来回改点。
- 任务完成（有限样本，仅作方向参考，不作胜率结论）：team_p0 6/6 安放、team_mixed
  5/6、full_p0 5/6、full_mixed 5/6（修改前 full_mixed 3/6）；full 臂仍有个别
  `blocked` 执行失败（after_final full_p0 5、full_mixed 5 回合累计；baseline 4/2），
  属于个人导航/路线受阻，不把它们归因于团队计划或宣称已消除。

## 5. 局部验证与限制

- `TacticalBotTestRunner.tscn`：**59 tests PASS**（新增 1 个综合回归用例，覆盖
  安放后冻结、携弹者重指派、非携弹者死亡不 bump 计划、支援者死亡取消、计划广播
  不重置未变订单的受阻计时）；`MainStateFlow` 53、`MatchLifecycle` 13、
  `GatehouseMatchIntegration` 6、`TacticalBomb` 29 PASS；R64-A 环境契约 42 checks
  0 失败；Python 选择集 10 passed；tooling gate `files=35 cases=181`；ruff
  check/format 与 `git diff --check` clean。
- 完整对局样本为每格 1 回合、seeds 1–2，共 24 回合/阶段；只用于暴露规则冲突和
  验证本轮修正方向，**不作胜率、平衡或性能结论**。
- 新携弹者从拾起 C4 到下一次 0.5 s 计划 tick 之间仍有短暂旧订单窗口；残留
  `carrier_conflict_samples` 仅来自该窗口，未改变 plan authority。
- 剩余快速计划间隔主要是支援任务到期/取消（自动清理）和携弹者死亡后的紧急重指派，
  战略改点/增援仍受 4 s 冷却；未引入新训练环境或学习模型。
- 下一步：R66 难度/性格/玩家体验校准；默认 AI 不变，不重新导出试玩包。
