# 模型检查与证据复核

RootCover 的数值求解、证明复算和可行域查询使用同一套 MoonBit 区间语义。证书复核用于检查单个可靠结论，求解重放用于检查整份结果是否可复现，可行域查询经轨迹复核后解释保存的覆盖。每个入口有独立的验证范围。

## 样例一：复核几何交点

原模型 `geometry.json` 表示圆与直线相交。它应得到两个独立的根包围。以下命令在克隆目录运行，重定向使用 PowerShell 7 或支持 UTF-8 的 shell。

```text
node scripts/build.mjs
node -e "require('node:fs').mkdirSync('work', {recursive: true})"
node bin/rootcover.mjs examples/geometry.json > work/geometry-result.json
node bin/rootcover-review.mjs audit-roots examples/geometry.json work/geometry-result.json
node bin/rootcover-review.mjs verify-replay examples/geometry.json work/geometry-result.json
```

`audit-roots` 复算所列证书的预条件矩阵作用、区间映像与收缩界，也验证细化后报告的包围。输出应为 `verified_root_count: 2`，`coverage_verified: false` 表示此入口的证据只覆盖已列出的根。`verify-replay` 会完整重跑搜索，比较统计、未决区域和根报告，结果应为 `verified`。不同版本的算法或舍入细节可能导致报告不一致。

## 样例二：检查标定模型并查阅已核验区域

合成传感器的旧观测带是 `[0, 0.25]`。先查看模型的自然区间、中心形式区间、梯度方向和约束状态，再暂停到检查点或跑完统计，查询三个坐标并查看轴向覆盖。

```text
node bin/rootcover-review.mjs inspect examples/review/before.json examples/review/inspect.json
node bin/rootcover.mjs examples/review/before.json --steps 512 --checkpoint work/before.rootcover-checkpoint.json > work/before-result.json
node bin/rootcover-review.mjs query work/before.rootcover-checkpoint.json examples/review/query.json
node bin/rootcover-review.mjs audit-checkpoint work/before.rootcover-checkpoint.json work/before-result.json
```

查询 `0.125`、`0.875` 和 `1.125` 依次得到 `feasible`、`excluded` 和 `out_of_scope`。可行域阶段可能以退出码 `1` 保留边界未决，仍能核验已经完成的区域。`audit-checkpoint` 重放轨迹并与保存的结果比较，只有重放本身的计数允许变化。

投影的内集表示存在使该坐标可行的其他坐标组合，外集还包括未决盒的投影。`feasible_length` 是一维投影长度的数值界，上界为 `null` 时表示计算超出可表示的有限范围。区域查询对点或整盒给出局部结论，预算或覆盖证据不足时返回 `unknown`。关于导出数值的边界，优先保留原始 JSON。

## 样例三：比较复校前后的可行区域

把同一传感器的观测带从 `[0,0.25]` 调整到 `[0.75,1]`，为新模型保存一个检查点，再比较两套模型核验过的内盒。

```text
node bin/rootcover.mjs examples/review/after.json --steps 512 --checkpoint work/after.rootcover-checkpoint.json
node bin/rootcover-review.mjs compare work/before.rootcover-checkpoint.json work/after.rootcover-checkpoint.json examples/review/compare.json
```

旧证据中有 `removed` 单元，新证据中有 `added` 单元，每一项都含来源侧、原内盒索引、细分深度和检查过的盒。比较要求变量及顺序一致，默认使用两个初始域的交集。可设置 `focus`、`tolerance`、`max_assessments`、`max_depth` 和 `max_source_cells`。无结论的子盒保留原因，耗尽预算时标为 `unknown` 与 `budget`。比较覆盖两边已经确认的内盒，无法据此判断整个区域的集合相等或相异。

## 接口和限制

| CLI 操作 | 输入 | MoonBit 入口 |
| --- | --- | --- |
| `inspect` | 原模型，含 `version`、可选 `box` 和 `anchor` 的查询 | `inspect_model_json` |
| `audit-roots` | 原模型，求根报告 | `audit_roots_json` |
| `verify-replay` | 原模型，单次求解报告 | `verify_solve_replay_json` |
| `query` | 可行域检查点，含 `focus`、`project`、`points` 或 `boxes` 的查询 | `query_checkpoint_json` |
| `audit-checkpoint` | 可行域检查点，分步报告 | `audit_checkpoint_report_json` |
| `compare` | 旧检查点、新检查点、比较查询 | `compare_checkpoints_json` |

查询的第一个字段 `version` 为 `1`。投影使用变量名，点和盒使用模型里的轴顺序。模型检查报告中的秩是所选盒上活跃表达式堆叠 Jacobian 的界，不能从秩推出根或可行点存在。版本 `0.6.0` 保留 `0.5.x` 的求解和检查点接口。

JS 可向 `run_review` 传递 `review_json` 请求信封。各输入字段保存完整 JSON 字符串。CLI 的 `0` 表示执行成功，`2` 表示输入或证据无效，`3` 表示重放或报告比较发现差异。

```text
node --test tests/review.test.mjs
python scripts/consumer_check.py
```
