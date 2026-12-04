# 受约束 QEM 简化

MoonSurface 0.3.0 源码候选提供按目标面数生成低面数网格的工作流。
适用于高低模转换和 LOD 准备。输入为 `Model`，输出为独立的
`ModelSnapshot`，附带旧 ID 到压缩后 ID 的映射。移除的顶点或面映射为 `-1`。

## 运行

```sh
moon run examples/qem_lod --target js
```

示例将闭合网格从 8 面减到 6 面，保持欧拉示性数为 2。
库调用使用 `@surface.simplify_qem(model, 6)`，返回 `output` 和
`report`。输入模型可继续使用。完整调用见 [示例源码](../examples/qem_lod/main.mbt)。

文件模式使用 `moonsurface-model/1`，把 Avocado 样例的操作替换为
`simplify_qem` 即可。以下命令在仓库目录下运行，先生成一份独立的请求。

```powershell
moon build --target js --deny-warn
$job = Get-Content -LiteralPath fixtures/real/avocado/input.json -Raw | ConvertFrom-Json
$job.operations = @(@{kind = 'simplify_qem'; target_faces = 560})
$json = $job | ConvertTo-Json -Depth 10 -Compress
[System.IO.File]::WriteAllText((Join-Path $PWD 'avocado-qem.json'), $json)
node tools/moonsurface.mjs avocado-qem.json --out avocado-lod.json
```

输出网格在 `positions` 和 `triangles`，报告在 `operations[0]`。
文件宿主只创建新输出文件。多操作任务后续使用压缩后的 ID。
[文件协议](JOB_FORMAT.md#target-face-simplification)。

## 目标与停止

`target_faces` 是面数上限。一次内部折边移除两个三角面，所以 32 面请求
降到 25 面时，达到目标的结果是 24 面。输入已满足上限时直接返回快照。
`max_attempts` 默认 100,000，每试一个候选点计一次，范围为 0 到 200,000。
过期队列项不计入尝试。

| API 停止原因 | CLI 值 | 含义 |
| --- | --- | --- |
| `TargetReached` | `target_reached` | 实际面数已不超过目标 |
| `NoLegalCandidate` | `no_legal_candidate` | 在当前网格与约束下，候选队列已耗尽 |
| `AttemptBudget` | `attempt_budget` | 尝试预算用尽，结果仍高于目标 |

报告同时给出目标面数、实际面数、成功折边数及拓扑、几何和属性拒绝数。
停止时返回已完成的合法网格。候选耗尽是当前搜索的结果，改变约束或之前的折边
顺序可能得到不同结果。

## 约束与代价

- 锁定输入模型的边界、显式特征边、锐边和 UV、材质、离散属性接缝的两端。折边复用点环、重复面、退化面、局部法线翻转和 UV 翻转检查。
- 把顶点处原始归一化面平面的平方误差累加成 quadric。每次折边合并两端的 quadric，并按代价与边 ID 排序。折边后只刷新受影响的一环候选。 [Garland 与 Heckbert 原论文](https://www.mgarland.org/files/papers/quadrics.pdf)。
- 在归一化坐标中求解三元线性系统。系数缩放后行列式不超过 `1e-12` 时，改用中点和两端点。求出的点必须位于每轴 `[-2, 2]`，且到中点的距离最多为当前边长。几何或属性检查拒绝某个点时，继续比较余下候选点。
- 将落点投影到原边以得到插值比例，并截取到两端之间。线性属性和 UV 按该比例插值，单位向量归一化，离散标签保持原值。材质按存活面继承，约束端点的面角 UV 保持原值。

`max_quadric_cost` 是已接受折边中最大的归一化平方平面误差。简化以目标面数、
局部合法性和 QEM 代价为准，最小三角角度可能下降。采样几何距离单独测量。
它与 QEM 代价均无法给出连续曲面的 Hausdorff 上界或全局自交保证。

## 实测

```sh
python -m pip install -r requirements-dev.txt
python tools/qem_verify.py
```

| 样本 | 面数 | 保留的约束边 | 最小角 | 双向采样最大距离 / 包围盒对角线 |
| --- | ---: | ---: | ---: | ---: |
| Avocado | 682 → 560 | 87 | 1.89° → 1.53° | 0.16225% |
| Suzanne | 3,936 → 3,000 | 304 | 7.78° → 2.10° | 0.05923% |
| 折面及接缝样本 | 160 → 140 | 77 | 35.26° → 8.44° | 浮点舍入量级 |

独立脚本从导出的三角面重建边及顶点连通关系，核对连通分量、边界环、欧拉示性数、
约束端点和面角 UV。非对称八面体另用 NumPy 最小二乘对照首条折边、落点和代价。
脚本同时校验约束耗尽、零预算、非法请求，以及相同输入重复运行的输出哈希。
面数、采样指标、运行环境和输入输出哈希写入 `artifacts/qem-js.json`。
全量验证通过 `tools/verify.py` 运行，包含三后端的本地源码和 ZIP 消费者。
