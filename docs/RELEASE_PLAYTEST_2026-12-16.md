# 20261216 试玩版本发布验收（P0，2026-12-16）

基线：main `9f69437`（#185 R61-D、#186 R62-B、#187 发布收据记录均已合入）；
候选运行时源码 head：`6568b5975e307c9e059ef8cb587d3454c7f7c578`。
默认 AI 为经典 AI；设置面板可选新 AI（团队脑/效用决策/两者同开）、难度与性格/
混合阵容；学习型移动保持实验关闭，不进入默认行为。

## 1. 候选与支持载荷

- 候选目录：`D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate\candidate`
- 导出收据：`D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate\export-receipt.json`
  （`activation_allowed=false` 为工具不自我认证人工/EXE 验收的固定约束，未被绕过；
  人工/真实 EXE/打包运行验证据另见 §3）
- 完整支持载荷：通过 `tools/authoring/stage_complete_playtest.py` 从旧完整包逐文件
  SHA 校验后复制 41 份支持文件，加新三件 runtime 与新版说明，生成 `build-info.json`
  （44 文件清单 + metadata）；`delivery-plan.json` 外置冻结。
- 独立门闸：`verify_playtest_candidate.py` 于 `6568b59` 运行通过：
  44 文件、26 雷达切片（Dustline 8 / Mirage 9 / Inferno 9）、
  `activation_allowed=false`、逐图 shipped import/compiled/level hash 绑定一致。
  证据：`D:\AgentGamePipeline\evidence\r61d\release\verify.log`。

产物：

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `VectorBreach.exe` | 109,071,360 | `2b9f079a843397d8b441b762173dc5278c658e949ab7d8a0882696387e8780bd` |
| `VectorBreach.pck` | 3,620,068,050 | `bb77e930158cabc279a43f3a0cebec174607fe546347257e9e4c8c5dff5fa729` |
| `VectorBreach-radar.pck` | 1,634,192 | `c748845dd82e02e701ed18644c94a4add01480cfd0ab6e82f612dcdbc4463b98` |

## 2. 新版说明与默认行为

`candidate/试玩说明.txt` 已更新：默认经典 AI；设置面板可选新 AI 模式、难度
（简单/普通/困难）、性格（关闭/固定·突击/固定·谨慎/固定·协作/混合阵容），配置持久化，
下一回合或下一场生效；学习型移动仍为实验功能默认关闭；移动保持 Current。

## 3. P0 验收事实

证据目录：`D:\AgentGamePipeline\evidence\r61d\release\acceptance\`
（截图、OCR、日志与 `release_runtime.json`）。总表：
`D:\AgentGamePipeline\evidence\r61d\release\release-acceptance.json`。

| 验收项 | 结果 | 证据/观察 |
| --- | --- | --- |
| 真实 EXE 启动与主菜单 | 通过 | `main_menu.png`、`relaunch_menu.png`；实际候选 EXE 进程映像 SHA 校验一致 |
| 设置界面截图 | 通过 | `settings_panel.png`、`settings_ai_mode_open.png`、`settings_difficulty_open.png`、`settings_personality_open.png`、`settings_full_hard_mixed.png`；四档 AI 模式、三档难度、五档性格（含混合阵容）与说明可见 |
| 配置持久化 | 通过 | 在真实 EXE 设置 `full / hard / mixed` 后写入 `settings.cfg`；关闭并重启 EXE，`relaunch_settings_persisted.png` 仍显示相同选择 |
| 实际对局生效 | 通过 | 打包 PCK + 真实持久化设置运行 `probe_release_runtime.gd`（`release_runtime.json`）：启动时 GameState 开关与设置一致；5 个 bot 的 profile 均为 hard、实际 `reaction_time=0.22`/`aim_acquisition_time=0.20`、混合性格各不相同、`utility_decisions=true`；两回合一致；0 `SCRIPT ERROR` |
| 真实 EXE 三图加载 | 通过 | Inferno：`match_inferno_freeze.png`/`match_inferno_live_12s.png`；Mirage：`match_mirage_freeze.png`；Dustline：`menu_dustline_real_selected.png`/`match_dustline_real_loaded.png`；三图均出现真实 HUD/雷达/购买或战斗画面 |
| 雷达 | 通过 | 三图真实 EXE 左上角几何雷达可见；打包验收 `step-6.log`/`acceptance.json`：Inferno 891 批组/雷达 ready/9 层、Mirage 511/ready/9、Dustline 503/ready/8 |
| C4 交互 | 通过 | `match_inferno_c4_view.png`：按 5 显示 C4 模型与携带提示；打包探针 `c4_state_initial=carried` 且两回合开始均可携带 |
| 基本战斗/射击 | 通过 | `match_basic_fire.png`：真实 EXE 点击开火后手枪弹药 12→11，HUD/准星/武器动画正常，无错误弹窗 |
| 暂停/返回选图 | 通过 | `match_pause_menu.png`、`map_select_after_return.png`、`map_picker.png`：Esc 暂停、返回选图、地图选择器正常 |
| 连续比赛 | 通过 | 打包 PCKs（真实产品 PCK + 雷达侧车）下运行 `probe_release_runtime.gd`：Gatehouse 连续 2 回合自然结束/重开（T ELIMINATION ×2，serial 1→2），每回合刷新 5 bot 并重新应用设置；0 失败/0 `SCRIPT ERROR` |
| 观战 | 通过 | 打包探针第二回合玩家阵亡后 `spectator.active=true`、有有效目标、`cycle` 后仍有目标；`release_runtime.json.spectator_check` |
| 人工设置后恢复 | 通过 | 验收前备份 `settings.before-acceptance.cfg`，验收后已还原默认 classic/normal/off；桌面入口已切到新包 |

说明：真实 EXE 人工操作覆盖菜单/设置/三图/购买页/战斗/C4/暂停；连续两回合、
观战、设置实际生效由同一打包 PCK 的 headless 运行探针验证（跳过渲染以加速，但加载
真实产品 PCK/侧车和产品脚本）。`试玩 2026.10` 菜单页脚仍是静态旧文案（非阻塞
外观项，记录为后续小修）。

## 4. 已执行发布动作

1. 桌面 `启动当前游戏.cmd` 与 `启动角色环境候选.cmd` 已更新指向
   `D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate\candidate`；
   原入口同目录备份 `*.before-release-20261216T1930.bak`。
2. `D:\VectorBreach\releases\current-playable.json` 已更新
   （`current`/`runtime_source_head`/`runtime_source_sha256`/`release_acceptance`/
   `retired_packages`），旧文件备份 `current-playable.json.bak-20261216T1930`。
   `activation_allowed=false` 保留为工具收据约束，不表示人工验收缺失；人工验收
   以 `release_acceptance` 指向的 JSON 为准。
3. 旧 `VectorBreach-playtest-20261213-candidate` 按单一试玩包策略退役：
   收据/日志/说明/旧计划归档到
   `D:\VectorBreach\releases\_archive\VectorBreach-playtest-20261213-retired-20261216\`
   （16 份小文件含 `RETIRED.json`），旧 5.16 GB 大包二进制已删除；回退可按
   `578cd77` 从 Git 历史重建。
4. `KEEP_LIST.md` 的 VectorBreach 保护条目已更新为新 20261216 包与归档位置
   （备份 `KEEP_LIST.md.bak-20261216`）；VectorBreach 当前总占用约 5.3 GB。

## 5. 工具与测试改动

- `tools/authoring/stage_complete_playtest.py`：新版试玩说明补充 AI 配置/学习移动
  实验关闭说明；其余 staging/身份校验逻辑不变。
- `tools/tests/test_stage_complete_playtest.py`：新增说明文本断言（5 tests pass）。
- `tools/authoring/probe_release_runtime.gd`：打包 PCK 真实持久化设置/两回合连续
  比赛/观战/C4 的验收入口（外部作者探针，不进入游戏包）。
- 未修改产品运行时代码；不重新导出主包。

## 6. 限制

- 真实 EXE 人工画面验收覆盖三图开局/购买/战斗/C4/暂停/设置；未进行完整 18 场
  自动比赛或逐图 70% FPS 的重新认证（延续既有未决项，不作为本次 P0 发布门槛的新增
  声明）。
- `activation_allowed=false` 的工具语义保持不变，任何自动导出工具仍不会自行激活；
  本次切换来自用户明确的 P0 发布授权与上述验收证据。
- 新 AI 模式仍为可选，默认经典 AI；学习型移动未接入发布 UI/默认路径。
