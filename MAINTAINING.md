# 维护与迭代

## 代码地图

| 环节 | 脚本 | 输出（ai-atlas 里） |
| --- | --- | --- |
| 入口 | `tools/run-daily.ps1 -Stage sample / finish` | 见下 |
| 采集 | `tools/discover.ps1`（每个来源一个开关，`tools/feeds.json` 管 RSS） | `daily/YYYY/MM/DD/raw/discover-*.json`、`sample-summary.json` |
| 去重打分 | `tools/merge-leads.ps1`（读 `leads/` 判断见过没有，读 `state/feedback.jsonl` 调来源分） | `raw/merged.json` |
| 粗分 | `tools/triage-leads.ps1`（经 `dispatch.ps1` 派低档模型，失败退回规则） | `raw/triaged.json` |
| 账本 | `tools/knowledge.ps1`、`tools/lead-key.ps1` | `leads/YYYY/MM.jsonl` |
| 发布 | `tools/publish-report.ps1` | 桌面「AI 技术日报.html」 |
| 路径 | `tools/atlas.ps1`（`Get-AtlasRoot` 等） | — |

## 加一个来源

1. 先 `./tools/knowledge.ps1 -Find <平台名>` 和 ai-atlas `sources/INDEX.md`，看是否试过、为什么没接。
2. 在 `discover.ps1` 加开关（或在 `feeds.json` 加一行 RSS），失败要隔离：一个来源挂了只记进 `sample-summary.json`，不影响其他来源。
3. 在 `tools/test-discover.ps1` 加离线用例（用假响应，不联网）。
4. 跑 3 天后用历史分片盲评它的条目能否进前 12（ai-atlas `experiments/x-sources-1206/` 是模板），结论写实验卡和 `sources/<slug>.md` 来源卡。
5. 进入每日采样：在 `run-daily.ps1` 的 discover 参数里加开关。

## 改排序或粗分

只在有已发生的问题时改。用同一批历史 `raw/` 分片做旧新对照，最好两家评委盲评；新版更好且无新错才合入，结论写 ai-atlas 实验卡并更新 `topics/lead-ranking.md`。

## 来源退役

连续 7 天 0 条进前 12、或持续失败两种方法都修不好：从 `run-daily.ps1` 去掉开关，代码保留；来源卡改 `parked` 或 `blocked` 并写 `reopen`。

## 测试

| 改了什么 | 跑什么 |
| --- | --- |
| discover / merge / triage | `tools/test-discover.ps1` |
| knowledge / lead-key | `tools/test-knowledge.ps1`、`tools/test-discover.ps1` |
| feedback | `tools/test-feedback.ps1` |
| publish-report | `tools/test-report-dates.ps1` + `.agents/skills/verify-report-publication/check.ps1` |
| dispatch / quota / platform | `tools/test-dispatch.ps1`、`tools/test-platform.ps1` |
| 文档 | `tools/check-docs.ps1` |

已知：`test-discover` 里「Score-tiered Round-Robin」一项在拆分前就失败（AAA 2026-12-17 基线），未修。

## 迭代原则

1. agent 可以自行改进脚本、提示词和本文件，但每次在 CHANGELOG 留一行并写依据（链接到 ai-atlas 实验卡）。
2. 改 `AGENTS.md` 的安全边界、`run-daily.ps1` 的提交范围、或任何会推送的逻辑，要用户确认。
3. 新功能先在 NEXT 记一条再做；做完把结论写回 ai-atlas。
