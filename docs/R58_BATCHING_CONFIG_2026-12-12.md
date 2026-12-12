# R58 正式静态批次配置（2026-12-12）

基线：`main` 合并 R57 后（#152 → #154）。本批把 R57 实测的批次档位转成正式配置，
**不重新导出试玩包**，发布包字节未变。

## 0. 结论

1. 批次档位从“每图 overlay manifest 里的一个键”改成**代码里的按图表**：
   Inferno 32 m、Mirage 32 m、Dustline 16 m。原因见 §1——三张原版图的关卡 JSON 与
   overlay manifest 都是不入 git 的本机资产，配置放在那里既不可评审，Dustline 又根本
   没有 overlay manifest。
2. 真实加载路径实测（三图，同进程连续切换）：批次在加载期建立，数量与 R57 决胜一致
   （Inferno 891 组/4801 源、Mirage 511/2396、Dustline 503/1571），
   上一张图的批次节点**没有残留**（`previous_batches_leaked=0`）。
3. 批次耗时占加载的比例：Inferno 2.34 s / 11.9 s、Mirage 0.42 s / 3.0 s、
   Dustline 0.61 s / 4.8 s。这是启用的真实代价，不是“白拿”的帧率。
4. 视觉：Dustline 用 16 m，强差异像素最多 0.03%（出生点约 78 个像素，集中在抗锯齿边缘）；
   32 m 在 Dustline 会稳定改变 0.13–0.27%，因此**不进配置**。32 m 的那组差异已定位到
   右侧建筑的百叶/窗板与棕榈阴影边缘，跨进程重跑逐像素一致，属于批次本身的可复现效果，
   不是相机漂移。
5. 碰撞/导航/比赛规则不受影响：批次在 `_build_runtime_collision` 之后执行，只隐藏视觉
   `MeshInstance3D`，从不触碰 `StaticBody3D`；三图 `match_active=true`，冻结路网校验通过。

## 1. 为什么不再用 manifest 当开关

R57 的候选是通过每图 `source-overlay-offset.json` 的 `static_batch_cell_m` 进入的。转正时
发现三个问题：

1. **不可评审**：`assets/local_reference/**`（含三张原版图的 manifest）和
   `data/levels/{inferno,mirage,dustline}-*.json` 都是本机原版资产，不进 git。配置写在
   那里，PR 里看不到实际生效的值。
2. **Dustline 没有这个文件**：它的视觉是烘焙的 `de_dust2_original.glb`，不是 Source2Viewer
   的 glTF 导出，因此没有 overlay manifest。为了塞一个 cell 值去伪造一份
   `exporter: Source2Viewer-CLI 20.1` 的 manifest，等于伪造导出身份——正是 R55-I 审过的
   那类问题。
3. **试过放进关卡 JSON，被冻结路网挡住**：把 `static_batch_cell_m` 写进
   `data/levels/inferno-classic-local.json` 后，启动直接报“经典地图缺少有效的本机冻结路网
   JSON”。关卡 JSON 的字节参与冻结导航基线，改它就要重建并重审基线，代价远大于收益。
   该尝试已完整回滚（见 §5）。

因此正式配置放在 `scripts/level/SourceStaticBatches.gd` 的 `LEVEL_CELLS` 常量里，按关卡 id
查表；实验用环境变量 `VB_STATIC_BATCHES=0` 在加载前关掉，不再改写任何原版资产。
`GrayboxLevel` 只传关卡 id，不再读 manifest。

## 2. 正式配置

| 地图 | cell | 依据 | 慢场景收益（R57 中位数） |
| --- | ---: | --- | --- |
| `inferno-classic-local` | 32 m | 32 m 在三图所有慢视角都优于 16 m；视觉强差异 ≤0.0018% | 出生点 103→202 FPS，B-y180 129→236 |
| `mirage-classic-local` | 32 m | 同上；视觉强差异 ≤0.0158% | A 点 131→248，B-y270 138→276 |
| `dustline-depths-original-local` | 16 m | 32 m 改变 0.13–0.27% 像素（百叶/阴影）；16 m ≤0.03% | A 点 140→193，B-y180 143→204 |

未列入表里的关卡保持不合并（`LEVEL_CELLS.get(id, 0.0)` → 0 → `apply()` 返回 `{}`）。

## 3. 真实加载与生命周期

工具：`tools/authoring/probe_production_batches.gd`（走真实开始流程：选图 →
`_on_start_pressed` → `match_active`；换图用游戏自己的“开菜单 → 回地图选择”）。
证据：`evidence\r58-batching\lifecycle.json`。

| 地图 | cell | 组数 | 合并源 | 构建 ms | 批次节点 | 顶点数 | 上批残留 | 关卡加载 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Inferno | 32 | 891 | 4801 | 2336 | 891 | 5 273 740 | 0 | 11 909 |
| Mirage | 32 | 511 | 2396 | 416 | 511 | 804 473 | 0 | 2990 |
| Dustline | 16 | 503 | 1571 | 611 | 503 | 1 668 570 | 0 | 4761 |

三图都是同一次进程里连续加载的：`previous_batches_leaked=0` 表示上一张图的批次节点在切换
后已经不在树上；每次加载的组数也与独立进程的 R57 数据一致（891/511/503），说明
**没有跨图累积**。跳过原因也有账：Inferno `material 1155 / too_large 24 / multi_surface 32 /
hidden 21 / non_uniform 3 / custom_channels 2`，Mirage `material 469 / custom_channels 47 /
too_large 2`，Dustline `too_large 124 / hidden 59 / material 419`。

## 4. 视觉核对（Dustline 是唯一需要保守的图）

| 视角 | 16 m 强差异 | 32 m 强差异 | 判定 |
| --- | ---: | ---: | --- |
| spawn | 0.0054%（约 78 px） | 0.2350% | 16 m 仅边缘；32 m 有可见变化 |
| site-a-y000 | 0.0295% | 0.2736% | 集中在右侧建筑/阴影 |
| site-a-y270 | 0.0151% | 0.1311% | 同上 |
| route / b-* | ≤0.0051% | ≤0.0067% | 无可观察差异 |

32 m 的那组差异（用户看到的 2.346% 变化 / 0.2350% 强差异）只出现在 **Dustline 出生点**
这个视角；对应物体是画面右侧建筑的**百叶窗/窗板**与**棕榈树影边缘**。原生裁切显示
c32 能看到百叶的细条，c0 是一块平的面板——即合并改变了共面几何的绘制顺序/阴影投射范围。
同一配置跨进程重跑截图**逐像素一致**（0.0000%），所以不是动画或相机漂移。

**未证实的部分（不夸大）**：机制只到“共面绘制顺序或阴影 AABB”这一层，没有做逐物体射线
定位；本批也没有对 32 m 做材质/透明/剔除的逐项退化检查，因为 **Dustline 不启用 32 m**。
Inferno/Mirage 在 32 m 下的强差异分别为 ≤0.0018% 与 ≤0.0158%，且没有出现整块材质或阴影
丢失的样本。

## 5. 回滚记录

放进关卡 JSON 的尝试已回滚：三个 `data/levels/*-local.json` 恢复原字节（不再含
`static_batch_cell_m`），随即冻结路网校验重新通过。这条记录留在文档里，避免下一个人
再试一次同一个坑。

## 6. 碰撞 / 导航 / 规则

- 调用点在 `GrayboxLevel` 的 `_build_runtime_collision(...)` 与视觉 helper 之后，只处理
  `MeshInstance3D`；`StaticBody3D`、`CollisionShape3D` 不参与。
- `GrayboxLevelTestRunner` 的 `static_batches_preserve_attributes_and_exclude_special_surfaces`
  断言“独立物理未受影响”；新增的
  `static_batches_use_builtin_cell_table_and_env_switch` 断言表驱动与环境开关。
- 三图真实加载都到 `match_active=true`，冻结导航/碰撞身份校验通过（否则开始流程会失败）。

## 7. 限制

- 本批只在源工程验证；发布包仍是 R57 导出的字节（manifest cell 0、不合并）。
  正式生效要等下一次重新导出，不在本批范围内。
- 批次构建是**加载期同步成本**：Inferno 多 2.3 s。若后续要压缩，方向是并行或分摊到
  加载进度，而不是取消批次。
- 32 m 的 Dustline 差异机制未做实证（见 §4），本批不据此改渲染参数。

## 8. 空间账

| 项 | 变化 |
| --- | --- |
| 本批证据 `evidence\r58-batching` | 6 文件 / **约 1.2 MB**（`lifecycle.json`、日志、探针配置） |
| 源码 | 4 文件 +84/−31 行 |
| 试玩包导出 | **0** |
| D 盘剩余 | 约 32.1 GB（本批净增约 1 MB） |
| C 盘剩余 | 约 41.7 GB（未新增本批文件） |

## 9. 证据索引

- 生命周期：`evidence\r58-batching\lifecycle.json`、`lifecycle.log`
- 环境开关复核：`probe-sanity.json` / `probe-sanity.out.json`（生产批次关闭后仍能进程内应用 16 m）
- 单测：`graybox-tests.log`（32 PASS）
- R57 决胜数据：`evidence\r57-20261212\def-aggregate.*`、`parity-stats.txt`
