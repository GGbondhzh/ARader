# ai-radar

每天从 HN、Reddit、V2EX、掘金、GitHub Trending、Hugging Face、YouTube、RSS（含 AIHOT）等来源采集 AI / agent 技术动态，去重、打分、用低档模型粗分，交给 agent 写中文日报。

结果写进公开知识仓库 [ai-atlas](https://github.com/zihaohe1206-cloud/ai-atlas)（分层索引，agent 逐层读）。本仓库只放代码。

```sh
git clone https://github.com/zihaohe1206-cloud/ai-radar
git clone https://github.com/zihaohe1206-cloud/ai-atlas     # 放在同一个父目录，或设 AI_ATLAS
pwsh -NoProfile -File ai-radar/tools/run-daily.ps1 -Stage sample
# agent 按打印的任务写日报和当天卡片
pwsh -NoProfile -File ai-radar/tools/run-daily.ps1 -Stage finish
```

| 想做什么 | 看哪里 |
| --- | --- |
| 让 agent 接手 | [AGENTS.md](AGENTS.md) |
| 加来源、改排序、修采集 | [MAINTAINING.md](MAINTAINING.md) |
| 搜索与判断的规则 | [METHOD.md](METHOD.md) |
| 下一步做什么 | [NEXT.md](NEXT.md) |
| 日报怎么写 | [docs/daily-report.md](docs/daily-report.md) |

依赖：PowerShell 7（多数脚本也兼容 Windows PowerShell 5.1）、Python 3（ai-atlas 索引脚本）、可选 yt-dlp（YouTube）、可选 codex / claude / agy CLI（粗分）。2026-12-17 之前的历史来自 [AAA](https://github.com/zihaohe1206-cloud/AAA)。
