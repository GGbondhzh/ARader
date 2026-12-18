# 给下一位 agent

## 现在

- 2026-12-18 转向 **AGY（Google Antigravity）、Meta Muse、Claude（Claude Code）进阶用法**：日报默认采移除 HF Daily Papers、GitHub Trending、Trendshift、skills.sh、Juejin；`tools/feeds.json` 扩充官方与工程博主 RSS 并透传 `FeedKind`；`merge-leads` 分层加权核心词、免除官方发布词误罚；`triage-leads` 聚焦进阶用法与可信度分级。第一次真实跑完新版 `sample + finish` 后，在这里记结果。
- 12-17 去掉 GPU 节点与旧仓库名：粗分只剩 codex / claude / agy；本机若设过 `AAA_*_EXE`，改名为 `RADAR_*_EXE`。
- 采样截止在 ai-atlas `state/last-sample.json`。12-11 起 HF 当天 400 不算失败、HN/Reddit 请求统一重试；看最近几天 `sample-summary.json` 是否还 partial。
- 待用户决定：X 数据先用免费 RSS/AIHOT 观察命中率，后续是否上官方 X API（按量付费、每日上限），见 ai-atlas `topics/x-data-source.md`。

## 队列

1. **AIHOT 复查。** 3 天 `merged.json` 里 AIHOT 独占条数、进前 12 几条。
2. **迁移卡片复核。** ai-atlas 里 `needs_review: true` 的卡按其 MAINTAINING「每周整理」派给小模型复核。
3. **跟踪。** 排序只在改 Score 时复测（ai-atlas `experiments/rank-signal/`）。

## 已知缺口

- B 站字幕要登录；抖音搜索页验证码不绕过；微博、知乎免登录不可用；linux.do 只手动看。
- 采集上限：HN 每词 5 页×200 条（`-HNPageBudget`）；Reddit 每版块 20 页；同仓库不同子目录技能共用一个 `gh:` 键；窗口左闭右开。
