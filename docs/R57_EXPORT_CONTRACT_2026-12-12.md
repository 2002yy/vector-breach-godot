# R57 导出/交付契约修复（2026-12-12）

基线：生产 `7a45a30`；本分支从 R57-T0 收口提交 `167dad5` 起做。只改导出与交付校验，
**未重新导出多 GB 试玩包**，主 PCK 与 EXE 字节未动。

## 0. 结论

1. R49 的“按出厂 PCK 重建雷达回执”从一次性人工修正升级为**导出流程的强制第 5 步**：
   侧车只允许由 `build_shipped_radar_receipts.gd build --main-pack` 生成，成功后才替换
   候选包里的 `VectorBreach-radar.pck`。
2. 校验门把雷达回执绑定到**实际出厂字节**：主 PCK 中的 `.import`、编译资源、关卡 JSON、
   侧车 atlas 与切片纹理，全部按 SHA-256 与成员存在性核对；作者侧 `.import` 不再能
   冒充身份来源。
3. 真包正向对照通过（26 切片：8/9/9）；7 个负向对照全部被拒，且报错信息与预期一致
   （R55 作者身份、主包篡夺身份、编译哈希过期、atlas 篡改、切片数回退、纹理缺失、
   源身份漂移）。
4. 既有断言强度未降低：主 PCK 不得拥有身份、每图切片数、总数 26、atlas/编译/关卡
   哈希全部保留；没有通过恢复作者文件或放宽比较来“修绿”。

## 1. 根因

R49 之前的回执生成器读的是**作者侧** `assets/local_reference/radar/<level>/v4/*.import`，
而出厂主 PCK 里保存的是导出器写出的约 177/178 字节 remap stub，不是作者原始的
1074 字节文件。两者 SHA-256 不同，于是回执声明的 `shipped_import_sha256` 在出厂包中
找不到对应字节——回执“看起来正确”，实际指向不存在的身份。

修正方式不是改 hash、也不是把作者文件塞回包里，而是**从出厂主 PCK 流式读出真实成员**，
用它重建侧车。主 PCK、EXE、关卡数据均保持原字节。

## 2. 强制导出流程（6 步）

`tools/authoring/export_playtest_receipt.py` 现在要求恰好 6 步，缺一即失败：

| # | 动作 | 必需标记 |
| --- | --- | --- |
| 0 | Godot `--export-pack` 主 PCK + EXE | 退出码 0、无 `SCRIPT ERROR`/`ERROR:` |
| 1 | 原始雷达包导出 | 同上 |
| 2 | `prepare_radar_export_layout.py` 生成布局 | 同上 |
| 3 | `build_radar_export_pack.gd` 构建布局侧车 | 同上 |
| 4 | `build_shipped_radar_receipts.gd build --main-pack` 重建出厂回执 | `SHIPPED_RADAR_RECEIPTS_OK` |
| 5 | 同脚本 `check`，挂载主 PCK + 修正侧车逐图验证 | `SHIPPED_RADAR_READY slices=26` |

- 第 4 步产物写入 `radar-shipped.pck`，**只有标记出现且退出码为 0 才 `os.replace` 成
  `candidate/VectorBreach-radar.pck`**；失败时原侧车与日志都保留，便于定位。
- 第 5 步的检查转储写到 `<目的地>/shipped-check.inspection.json`，**不写入
  `candidate/`**，避免污染候选包清单。
- 每步日志保留在目的地目录；`collect()` 继续校验导出前后源快照一致，防止边导出边改源。

## 3. 交付校验门

新增 `tools/authoring/pck_read.py`：无 Godot 依赖的 v4 PCK 流式读取器，支持
`has/read/sha256`，只为读取成员与哈希，不解析资源语义。

`verify_playtest_candidate.py` 新增 `verify_radar_identity(main, side)` 并接入 `verify()`：

| 检查 | 目的 |
| --- | --- |
| 主 PCK **不得**包含 `export_identity.json` | 身份只能由侧车拥有，防止旧流程把回执写进主包 |
| 侧车必须包含三图 `export_identity.json` + `atlas.json` | 侧车完整性 |
| `identity.schema == 1` | 头字段契约（图名由读取目录绑定，回执本身不带 `level`） |
| `identity.atlas_sha256 == 侧车 atlas 实际哈希` | atlas 未被替换 |
| `source` 为 `res://` 路径且对应 `.import` 在主 PCK 中 | 身份指向真实出厂文件 |
| `main.sha256(source.import) == identity.shipped_import_sha256` | R55 回归核心：必须是出厂 `.import`，不是作者文件 |
| `compiled` 在主 PCK 中且哈希一致 | 编译资源未被掉包 |
| `main.sha256(data/levels/<level>.json) == identity.level_sha256` | 关卡数据绑定 |
| `identity.source_import_sha256 == atlas.source_import_sha256` | 冻结源身份未漂移 |
| 每图切片数 8/9/9，总数 26，切片纹理全部存在 | 交付完整性 |

`verify()` 的返回值新增 `radar_slices` 与 `radar_levels` 摘要；原有文件清单、运行时源
指纹、`activation_allowed=False` 等约束保持不变。

## 4. 证据（真包，非构造样例）

- 正向：保留的 20261212 单包
  （`D:\VectorBreach\releases\VectorBreach-playtest-20261212-candidate\candidate`）
  通过，26 切片，逐图 8/9/9。日志：`evidence\r57-20261212\t2-gate-real.log`。
- 负向（同一真包字节上做最小篡改/替换，全部按预期拒绝）：

| 对照 | 实际拒绝信息 |
| --- | --- |
| R55 作者侧身份 | `Radar receipt is not the exported .import: inferno-classic-local` |
| 主包篡夺身份 | `Main pack must not own radar identity: inferno-classic-local` |
| 编译回执过期 | `Radar compiled hash mismatch: inferno-classic-local` |
| 侧车 atlas 篡改 | `Radar atlas hash mismatch: inferno-classic-local` |
| 切片数回退 | `Radar slice count: inferno-classic-local` |
| 切片纹理缺失 | `Radar slice texture missing: assets/local_reference/radar/inferno-classic-local/v4/layer-00.png` |
| 冻结源身份漂移 | `Radar frozen source identity drift: inferno-classic-local` |

- 单元/回归：`ruff` 全绿；`pytest tools/tests/test_verify_playtest_candidate.py
  tools/tests/test_export_playtest_receipt.py tools/tests/test_source_overlay_offsets.py`
  **29 passed**（含假雷达 fixture 与 7 个负向对照、6 步导出与标记断言）。

## 5. 限制

- 校验门证明的是“回执与出厂字节一致、侧车可挂载”，不证明实际 EXE 可玩、CI 通过或
  导出溯源；`limits` 字段保留原表述。
- 本批没有重新导出试玩包；强制流程在下次正式导出时才作用于产物，现有 20261212
  包只是被校验，未被改写。
- 真机逐帧帧时间（PresentMon）仍未采集，与本题无关但同属未覆盖项。

## 6. 空间账

| 项 | 变化 |
| --- | --- |
| 源码/测试 | 4 个文件 +279/−7 行；新增 `pck_read.py` 3.9 KB |
| 本批证据（`r57-20261212`） | 226 个文件 / **279.3 MB**（含本批新增 4 KB 日志，其余为 T1 截图） |
| 试玩包 | 91 个文件 / **5.29 GB**，未重新导出、未修改 |
| D 盘剩余 | **13.61 GB**（本批净增约 4 KB） |
| C 盘剩余 | **60.75 GB**（临时文件未外溢） |
