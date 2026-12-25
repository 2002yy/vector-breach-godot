# R67 综合验收与 20261225 试玩包候选（2026-12-25）

基线 main `3fa714b`（R66-B #206 合并后）；候选运行时源码 head 同为
`3fa714b8d890fd729c1dba221f7cab5b5481eae9`。本切片完成默认模式裁决、综合验收与
新候选包 staging/门闸/打包探针/真实 EXE 烟雾；**未切换桌面入口、未改
`current-playable.json`、未退役旧包**（等待明确发布确认）。

## 1. 默认模式裁决

**20261225 候选默认仍为经典 AI**（`classic` / `normal` / 性格 `off` / 观察 `off` /
学习型移动关闭）；新 AI（团队脑、效用决策、两者同开）、难度、性格/混合阵容保持
设置面板可选。理由：

- R61-D 已有结论：新 AI 三种组合均可作为可选模式启用，但完整对局样本不足以设
  默认；R61-D 与 20261216 试玩包保持经典默认。
- R66-B 只采样了 full AI，且探针为 CT 待机玩家槽（T 5 活动 bot 对 CT 4 bot +
  待机槽），只能作同口径相对比较；未做经典 vs 新 AI 的真人观感对照，没有新证据
  足以把默认切换到新 AI。
- R67 打包验收确认：默认经典配置启动后 `team_brain_enabled=false`、
  `bot_decision_enabled=false`、5 个 bot 均 neutral/normal/utility=false；可选
  full/hard/mixed 配置真实生效。保持默认不构成产品行为变化，避免无授权改变
  玩家默认体验。

如产品后续决定把 full AI 设为默认，应作为单独的产品决策切片并补经典 vs 新 AI
的真人体验/对照证据。

## 2. 候选包

- 候选目录：`D:\VectorBreach\releases\VectorBreach-playtest-20261225-candidate\candidate`
- 导出收据：`D:\VectorBreach\releases\VectorBreach-playtest-20261225-candidate\export-receipt.json`
- 完整支持载荷：`stage_complete_playtest.py --stage` 从 20261216 完整包逐文件
  SHA 校验复制 41 份支持文件，加新三件 runtime 与新版说明，生成 `build-info.json`
  （44 文件清单 + metadata）；`delivery-plan.json` 冻结于候选根目录。
- 独立门闸：`verify_playtest_candidate.py` 于 `3fa714b` 通过：44 文件、
  26 雷达切片（Dustline 8 / Mirage 9 / Inferno 9）、`activation_allowed=false`、
  runtime source/head/receipt 全绑定；证据 `D:\AgentGamePipeline\evidence\r67\verify.log`。
- 导出过程：7/7 步 exit 0；`SHIPPED_RADAR_RECEIPTS_OK`、
  `SHIPPED_RADAR_READY slices=26`、`PACKAGE_ACCEPTANCE_OK maps=3`；
  step-0..6 日志与 `acceptance.json` 复制在 `evidence\r67\`。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `VectorBreach.exe` | 109,071,360 | `2b9f079a843397d8b441b762173dc5278c658e949ab7d8a0882696387e8780bd` |
| `VectorBreach.pck` | 3,620,369,203 | `b9be212addb396fc5451ef48a68f745369fb1fa9bbc8a1ccf2146a56d4b6dbc8` |
| `VectorBreach-radar.pck` | 1,634,192 | `8ee52192667168e5ef62e42190eb58be070bf61e3a45028c7971bbfd99ef212c` |

## 3. 综合验收结果

证据总表：`D:\AgentGamePipeline\evidence\r67\release-acceptance.json`。

| 验收项 | 结果 | 证据/观察 |
| --- | --- | --- |
| main 精确 head CI | 通过 | main `3fa714b` push Tests run `51781298710` success（#205 生产改动后的 main CI `51766790741` 也已 success；#206 仅 tools/docs） |
| 导出/雷达/打包门闸 | 通过 | export receipt 7/7；step-4/5/6 markers；`acceptance.json` |
| 支持载荷与候选一致性 | 通过 | `verify.log`：44 文件、26 切片、逐文件 SHA 与 build-info/plan/receipt 一致 |
| 打包运行时（默认经典） | 通过 | `acceptance/runtime_default_classic.json`：boot settings classic/normal/off/off，GameState 新 AI 开关全 false，5 bot neutral normal、reaction 0.34、aim 0.30、utility=false（两回合）；C4 carried；连续 2 回合 T ELIMINATION；观战 active、cycle 后仍有目标；0 SCRIPT ERROR |
| 打包运行时（full/hard/mixed） | 通过 | `acceptance/runtime_full_hard_mixed.json`：boot settings full/hard/mixed，GameState 团队脑/效用开；5 bot 实际 reaction 0.22、aim 0.20、difficulty hard、性格 assault×3/cautious/cooperative、utility=true（两回合）；连续 2 回合 CT TIME；C4 carried；观战 active/cycle 有目标；0 SCRIPT ERROR |
| 真实 EXE 三图实测（有限 GUI） | 通过 | 截图已人工查看：`exe/main_menu.png`、`exe/settings_panel.png`（默认经典/普通）、`exe/map_picker.png`；`exe/inferno2_buy.png`→`inferno2_live.png` 实机进入游玩（HUD/雷达/携带 C4/手枪 12/36），`inferno2_fire.png` 开火后弹药 12→11，`inferno2_pause.png` Esc 暂停菜单；`exe/dustline_shop_or_live.png`→`dustline_live.png` 与 `exe/mirage_shop_or_live.png`→`mirage_live.png` 经地图选择器换图后均实机进入、HUD/雷达/C4/弹药正常；全部窗口手柄关闭退出码 0 |
| 用户设置恢复 | 通过 | 探针前后 `settings.cfg` 与备份 `settings.before-r67-acceptance.cfg` SHA-256 一致（`44E3D1F1…`） |

说明：full/hard/mixed 探针同时把 `bot_observation_mode=auto` 持久化到 boot
settings，但当前 `probe_release_runtime.gd` 不输出逐 bot observation_style，
因此本验收只断言设置持久化与难度/性格/新 AI 开关生效，不断言观察风格已生效。

## 4. 发布动作（2026-12-25 已执行）

用户确认“新包完全可玩后退役旧版”；在三图真实 EXE 实机进入/开火/暂停证据齐备后执行：

- 桌面入口已切换到 20261225 包：`启动当前游戏.cmd`、`启动角色环境候选.cmd`
  同目录备份 `*.before-release-20261225T2124.bak` 后更新，均指向
  `D:\VectorBreach\releases\VectorBreach-playtest-20261225-candidate\candidate`。
- `D:\VectorBreach\releases\current-playable.json` 已更新（备份
  `current-playable.json.bak-20261225T2124`）：`current` 指向新包、
  `runtime_source_head=3fa714b…`、`runtime_source_sha256=1fee3efb…`、
  `previous_package` 为 20261216、`retired_packages` 追加 20261216 归档收据，
  `evidence`/`release_acceptance` 指向 `D:\AgentGamePipeline\evidence\r67\`。
- 旧 `D:\VectorBreach\releases\VectorBreach-playtest-20261216-candidate` 退役：
  收据/日志/build-info/delivery-plan/说明/launcher 等 17 份小文件归档到
  `D:\VectorBreach\releases\_archive\VectorBreach-playtest-20261216-retired-20261225\`
  （含 `RETIRED.json`、`ARCHIVE_MANIFEST.json` 与逐文件 SHA），随后删除旧包
  57 个文件 / 5,539,827,671 字节；旧路径不存在。
- `C:\Users\Zhang\.agent-rules\KEEP_LIST.md` 已备份 `KEEP_LIST.md.bak-20261225`
  并只更新 VectorBreach 一行（新包哈希/head、归档路径、证据路径）。
- 工具收据 `activation_allowed=false` 保持不变，人工发布验收以
  `evidence\r67\release-acceptance.json` 为准（已记录实际激活/退役动作与校验）。

## 5. 限制与残余

- 真实 EXE GUI 覆盖主菜单、设置面板、地图选择器、三图实机进入、Inferno 开火
  （12→11）与暂停；未完成整场 5v5 自然结束、全部购买项点击与逐图 70% FPS
  重认证，不能替代真人多局试玩。
- 未重新认证完整 18 场/连续人工三图/逐图 70% FPS（延续既有未决项，非本次新增
  发布门槛）。
- 菜单页脚静态旧文案“试玩 2026.10”仍在（既有非阻塞外观项）。
- 未进行真人多局试玩评分。

## 6. 交叉证据（复用，不重复跑）

- #205 核心/环境盲审修复后的聚焦原生与 Python 验证（TacticalBot 61、
  MainStateFlow 53、MatchLifecycle 13、Gatehouse 6、TacticalBomb 30、
  behavior/observation/real_map env、tooling gate 等）及 main CI 已通过；
- #206 R66-B 55 格完整对局采样与 38 files/194 cases tooling gate 已通过；
- 本切片只新增 docs 与发布证据/候选包（未改产品运行时代码），不重复跑全量 L3。

## 7. 下一步

1. 20261225 包已激活为当前试玩包，旧 20261216 已归档退役；后续以真人试玩反馈
   继续 R67 体验观察；
2. 难度/协作参数调整保持由证据驱动，不因单次试玩反馈盲目改默认；
3. 需要回退时按 `_archive` 收据与 Git 历史重建旧版。
