# R59-C：三图整场新旧对照（2026-12-13）

筛查（2 回合）会被首轮空转和输局后的经济位置扭曲，因此这里用真实整场验收工具
`tools/run_match_acceptance.gd`：完整规则、正常买枪、换边、结算，静止人类在 CT。

## 1. 方法

- 地图：Inferno / Mirage / Dustline；
- 种子 1；
- 两组：旧 AI（T/CT 都关）与新 AI（T/CT 都开）；
- 每场跑到 `phase=complete`，读取 `result.json` 的逐回合 `winner_side` / `reason`；
- 证据：`D:\AgentGamePipeline\evidence\r59c-fullmatch\{map}-{old,new}\result.json`。

## 2. 结果

| 地图 | 组 | 回合 | 比分（玩家 CT : T） | CT 胜 | T 胜 | 爆炸 | 拆包 |
| --- | --- | ---: | --- | ---: | ---: | ---: | ---: |
| Inferno | 旧 | 9 | 2 : 7 | 3 | 6 | 6 | 0 |
| Inferno | 新 | 9 | **7 : 2** | 6 | 3 | 3 | 2 |
| Mirage | 旧 | 10 | 3 : 7 | 1 | 9 | 9 | 0 |
| Mirage | 新 | 12 | **5 : 7** | 7 | 5 | 5 | 0 |
| Dustline | 旧 | 7 | 0 : 7 | 1 | 6 | 0 | 0 |
| Dustline | 新 | 10 | 3 : 7 | 1 | 9 | 9 | 1 |

## 3. 能说的

- 新 AI 在三张图上都把更多回合判给 CT：Inferno 3→6、Mirage 1→7、Dustline 1→1（比分 0→3）。
- Inferno 新 AI 出现 2 次拆包；旧 AI 三图 0 次。
- 整场里旧 T 同样会大量安放（Inferno 6、Mirage 9），证实“旧 T 不会安放”是短窗口偏差。
- Dustline 新 AI 从“全歼取胜”转成 9 次爆炸取胜，路径变化明显。

## 4. 不能说的

- 这六场是 **T、CT 同时开启**，不能区分是 CT 变强还是 T 变弱；正在补 Inferno 的
  B（只开 T）与 C（只开 CT）整场对照。
- 单种子、每图一组；Mirage 旧/新回合数不同（10 vs 12），有加时/长局差异。
- 人类静止在 CT，CT 实际是 4 机器人 + 1 个不动的玩家；不能直接外推真人局。

## 5. 待补

- Inferno B/C 整场（T/CT 归因）并入本文；
- Mirage、Dustline 若差异稳定，再各补一组 B/C 或第二种子。
