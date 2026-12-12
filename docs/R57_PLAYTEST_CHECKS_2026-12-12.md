# R57 试玩包验收清单（2026-12-12）

单包：`D:\VectorBreach\releases\VectorBreach-playtest-20261212-candidate\candidate`
（EXE `2b9f079a…80bd`，主 PCK `f2c53960…ae1a`，雷达侧车 `f7c1b039…596c`）。
本批**没有重新导出**，也没有改动包内任何字节。

## 0. 结论

1. 用现有工具关掉了 6 项：C4 安装/拆除/爆炸（编辑器宿主 + 真实整场）、AI 闪光（编辑器
   宿主 60 Hz + 整场 1 Hz 观察）、死亡→观战→重开、设置/帮助、雷达交付身份、可选环境入口
   的静态链路。
2. **真实 EXE 的人工操作一项都没有做**：本机没有可代替人工点击的自动化，所有“界面点得
   通、画面看得对”的结论仍为**未验证**，不能因为编辑器宿主测试通过就记为通过。
3. 连续两场整场（Inferno，CT，种子 1/2）都 `exit=0`，各 7 回合、约 1045–1050 模拟秒；
   R54 遗留的“19 次里 1 次 exit -1”**本次没有复现**，但 2 场不足以判定已消失。
4. 整场轨迹给出两个可调查事实（不是本批要修的）：12 个已安放回合里，采样到的拆弹交互为
   **0**（存活 CT 距炸弹 17.5–52.4 m）；两场共 12 次安放**全部在 A 点**。

## 1. 证据分级（这张表的“级别”列是本文件的约束）

| 级别 | 含义 | 本批能否产出 |
| --- | --- | --- |
| **真实 EXE** | 双击 `角色环境候选.cmd` 或游戏入口，人工操作 | 否（需人工） |
| **编辑器宿主·整场** | 同一套规则代码跑完整比赛，`--headless --fixed-fps 60` | 是 |
| **编辑器宿主·套件** | 单元/集成测试场景，真实节点与真实规则 | 是 |
| **静态检查** | 只读文件、哈希、路径、参数 | 是 |

## 2. 逐项结果

### 2.1 设置 / 帮助

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 启动时帮助折叠、F1 展开/折叠、设置面板不遮挡 | 套件 | PASS（`MainStateFlowTestRunner`） |
| 经典布局下 Shift 静步与设置生效 | 套件 | PASS `classic_shift_walk_and_settings_apply` |
| 角色档案/设置/原生手部 | 套件 | PASS `character_profiles_settings_and_native_hands` |
| 大堂卡片、帮助页签、相机恢复 | 套件 | PASS `lobby_card_selection_guide_tabs_and_camera_restore` |
| 真实 EXE 里点开设置/帮助 | 真实 EXE | **未验证** |

### 2.2 C4 安装 / 拆除 / 爆炸

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 携带→安放→爆炸全链 | 套件 | PASS `buy_plant_defuse_round_loop`、`c4_blast_damage_precedes_terminal_record_and_result` |
| 拆弹（含拆弹器时序） | 套件 | PASS `ct_bot_defuses_planted_bomb` |
| 携带者死亡与所有权接替 | 套件 | PASS `objective_owner_death_and_handoff` |
| 掉落/拾取/回收选举 | 套件 | PASS `c4_drop_pickup_transfers_carrier`、`distant_c4_drop_assigns_one_recoverer`、`dead_c4_recoverer_is_reassigned`、`unreachable_c4_recoverer_yields_to_connected_survivor` |
| 整场里真有安放与爆炸 | 整场 | 两场各 6 次安放、6 次爆炸（12/12 由 `BOMB EXPLODED` 结束） |
| 整场里 AI 掉落回收 | 整场 | **未覆盖**：夹具“开局按 G 丢 C4”的分支在这两场没有触发（炸弹一直 carried 到安放；第 7 回合 carried 105 s 后才 dropped） |
| 真实 EXE 里手工安放/拆除 | 真实 EXE | **未验证** |

### 2.3 AI 闪光

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 闪光共享规则与 AI 恢复 | 套件 | PASS `flash_shared_rules_and_ai_recovery`、`bot_uses_flash_in_combat` |
| 被闪期间是否停火 | 套件（60 Hz 探针） | 闪光期间 **0 发**，0.850 s 恢复，恢复后 14 发（对照 27 发） |
| 整场里闪光是否发生 | 整场（1 Hz 采样） | 发生：match1 15 段、match2 8 段，峰值致盲 0.09–0.67，状态切到 RETREAT/HOLD_ANGLE/OBJECTIVE |
| 整场里“致盲期间没开火” | 整场 | **不能判定**：1 Hz 采样无法区分“这一秒内被闪前开的枪”；该结论只由 60 Hz 探针支持 |
| 真实 EXE 里被闪 | 真实 EXE | **未验证** |

### 2.4 雷达楼层 / 敌人

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 出厂侧车与主 PCK 的身份绑定、三图 26 切片 | 静态（T2 门闸） | PASS，正向 26 切片 + 7 个负向对照全部拒绝 |
| 楼层/遮挡路线诊断 | 套件 | 本批未重跑；沿用 R51 证据 |
| 真实 EXE 里看楼层、看敌人 | 真实 EXE | **未验证** |

### 2.5 死亡 → 观战 → 重开

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 玩家死亡结束回合、伤害/标记 | 套件 | PASS `player_damage_tags_and_death_ends_round` |
| 观战名单、数字键切人、残局与终局 UI | 套件 | PASS `spectator_roster_number_keys_clutch_and_terminal_ui` |
| 新比赛重置权威、重复序列幂等 | 套件 | PASS `new_match_resets_match_authority`、`duplicate_serial_is_idempotent` |
| 整场结束必出总结菜单、清理观战 | 整场 | PASS（`summary_menu_checked`、`current_scene == main`，两场） |
| 真实 EXE 里死亡后观战并重开 | 真实 EXE | **未验证** |

### 2.6 可选环境入口

| 项 | 级别 | 结果 |
| --- | --- | --- |
| 包内 `角色环境候选.cmd` 指向包内 EXE 与三个 bundle | 静态 | 通过：三个 `candidate-inputs/*/bundle.json` 存在，EXE 为 `2b9f079a…80bd` |
| 桌面 `启动角色环境候选.cmd` / `启动当前游戏.cmd` 指向同一 EXE | 静态 | 通过（绝对路径，均指向保留包） |
| 真实启动后画面/角色环境是否正确 | 真实 EXE | **未验证** |

### 2.7 连续比赛稳定性

| 场次 | 种子 | 墙钟 | 模拟秒 | 回合 | 比分 | 退出码 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 1 | 327.8 s | 1050.4 | 7 | 0:7 | 0 |
| 2 | 2 | 317.6 s | 1045.2 | 7 | 0:7 | 0 |

两场都在同一次会话里连续跑完，没有崩溃、没有 `SCRIPT ERROR`、没有超时。R54 记录的
“19 次里 1 次 exit -1”未复现；样本只有 2 场，**不能据此宣布已解决**。

## 3. 整场轨迹给出的两个可调查事实

### 3.1 已安放回合里 CT 一次都没开始拆弹

12 个已安放回合（两场各 6）全部以 `BOMB EXPLODED` 结束；整场轨迹里
`interaction_type` 只出现 `plant`，**0 个 `defuse` 采样**。最后一个有效采样点
（爆炸前、`Bomb Planted` 状态）存活 CT 都是 2 人，距炸弹 **17.5–52.4 m**。

- 拆弹时长是 5/10 s，因此任何**持续 ≥1 s** 的拆弹都会在 1 Hz 采样里留下样本。
  0 个 `defuse` 采样只证明“没有出现过能持续到下一秒的拆弹”；**开始后不足 1 秒就被取消
  或打断的尝试无法被这套采样排除**。要区分这两种情况，需要 60 Hz 逐帧轨迹（见 §4）。
- 18–30 m 在 40 s 内完全可达，所以这不是“来不及”的距离问题。
- 原因本批**未定位**：可能是 AI 认为安放点被 4–5 名 T 守着、判定不可拆而放弃，也可能是
  目标切换/导航没有进入拆弹分支。`TacticalBombTestRunner` 里的
  `ct_bot_defuses_planted_bomb` 通过，说明夹具里这条路径存在——真实整场里没触发。

### 3.2 两场 12 次安放全部在 A 点

Inferno 上 T 侧 12/12 选 A，从未尝试 B。夹具里 `combat_sandbox_splits_t_roles_between_sites`
通过，所以分点逻辑存在；整场里没有体现。样本只有两个种子，且对手是人类缺席的 5v5，
不能据此断言“AI 只会打 A”，但这是可复现的观察。

### 3.3 第 7 回合的 TIME 失败

两场第 7 回合都是“从未安放、CT 以 TIME 获胜”，比分因此是 0:7（该回合人类玩家在
换边后的 T 侧且整回合静止，安放侧没有完成安放）。这不是计分错误：`result.json` 的
`winner_side=CT`、`player_team=T`、`opponent_score=7` 与轨迹里的 `round_ended` 事件一致。

## 4. 仍未验证（真实 EXE，必须人工）

1. 设置/帮助在真实窗口里的可读性与可操作性。
2. 手工安放、拆除、爆炸的动画/音效/交互提示。
3. 被闪光后的画面白屏、恢复曲线与操作手感。
4. 雷达楼层切换、敌人显示、C4 信息在真实画面里的可读性。
5. 死亡→观战→切人→重开的完整人工流程。
6. 环境候选入口启动后的角色/环境表现。
7. 连续三图（Inferno → Mirage → Dustline）不重启的稳定性。
8. 5v5 真人对局的手感与帧时间（PresentMon 需管理员权限，仍未采集）。

## 5. 空间账

| 项 | 变化 |
| --- | --- |
| 本批整场证据 `t4\match1`、`match2` | 8 文件 / **130.1 MB**（`trace.jsonl` + `recovery.jsonl` + `flash.jsonl` + `result.json`） |
| 套件日志 `t4\*.log` | 3 文件 / <1 MB |
| 证据目录合计 | 260 文件 / **417.9 MB** |
| 试玩包 | 91 文件 / 5.29 GB，未重新导出、未修改 |
| D 盘剩余 | **32.19 GB**（本批净增约 130 MB） |
| C 盘剩余 | 41.70 GB（C 侧占用主要是 `pagefile.sys` 的 20.9 GB，非本批文件） |

## 6. 证据索引

- 套件：`t4\TacticalBombTestRunner.log`（29 PASS）、`t4\MatchLifecycleTestRunner.log`（12 PASS）、
  `t4\MainStateFlowTestRunner.log`（52 PASS）
- 整场：`t4\match{1,2}\{trace,flash,recovery}.jsonl`、`result.json`、`match{1,2}.log`
- 归约脚本（仓库外）：`D:\VectorBreach\audit-20261211\tools\r57_match_outcomes.py`（逐回合结果）、
  `r57_match_flash.py`（闪光片段）
- 单包：`D:\VectorBreach\releases\VectorBreach-playtest-20261212-candidate\candidate`
