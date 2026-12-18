# 变更记录

最新在上，每条一行。

- 2026-12-18 聚焦 AGY、Meta Muse、Claude 进阶用法与高可信免费来源：扩充官方/工程博主 RSS 并透传 `FeedKind`，日报采样移除泛榜（HF/GitHub/Trendshift/skills.sh/Juejin），优化 `merge-leads` 分层加权与 `triage-leads` 语义粗分。
- 2026-12-17 删除 GPU 节点脚本 gpu.ps1 及 `-Agent strata`（triage-leads、run-daily）；旧仓库名前缀改掉：`Get-Aaa*`/`New-Aaa*` 改为 `Get-Radar*`/`New-Radar*`，环境变量 `AAA_PLATFORM`、`AAA_*_EXE` 改为 `RADAR_PLATFORM`、`RADAR_*_EXE`。日报 `<meta name="aaa-daily-report">` 标记不变（ai-atlas 里已发布的日报靠它识别）。
- 2026-12-17 拆为独立的搜索仓库（保留这些文件的历史）。数据改为读写 ai-atlas（`tools/atlas.ps1`）：账本按月分片、日报在 `daily/YYYY/MM/DD/`、反馈在 `state/`；新增 `run-daily.ps1` 取代心跳的日报部分；心跳、生图、视频、小红书、飞书、旅行等运行时工具不再随本仓库提供。
