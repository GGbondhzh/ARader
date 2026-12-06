# 接手这个项目

聊天回复一律用中文（2026-12-04）。开工先读 @/Users/hzh/AAA/USER.md 。

首要原则是自行迭代：依据实验修改或替换项目结构、工具、技能、提示词和本文件，并保留发现、实验依据、恢复路径和下一入口，使无历史会话也能接手。

文档对现状的描述与实际代码/命令输出不一致时，以实际为准，说明差异并修正文档。**安全边界、授权要求和写明日期或待迁移的决定以文档为准**；发现现有代码不符合时只报告，不改规则。

## 两种指令

2026-11-27 立意：做好搜索，再用搜到的东西反哺自己（改进工具、技能、方法和 agent 用法）。今后用户只下两种指令：

- **写日报**：用本项目迭代过的检索取材，按 [日报规范](docs/daily-report.md) 完成调查并发布日报。
- **自由实验**：围绕迭代本项目或跑通新流程自选题目。选定方向后先上网搜现有做法与原作，再用 `./tools/knowledge.ps1 -Find` 对照既往记录，然后动手。开始前用一句话告诉用户初始主题，不写方案，说完即开工不等回复；中途换方向顺带告知不停下。本机所有可用 AI 协作实验，直到**每一家的 5 小时额度都不足 10%**（停手线）才停；某家周额度 `<25%` 或读不到额度时不再给它派活（保护线），若因此全部派不出活也停下并写明原因。**题间续跑与收工**（2026-12-04）：每做完一题并提交后不得直接结束对话，先重跑 `./tools/quota.ps1`，只要仍有 `usable=True` 且余量够再开一轮就继续；仅当触线或余量不够时按 [收尾清理](docs/cleanup.md) 清理无价值文件，并在当日 `runs/` 与 [NEXT.md](NEXT.md) 写清收尾额度、停手原因、未完断点及下轮入口（细则见 [METHOD.md](METHOD.md)）。用户不逐项审批，agent 自行决定并负责记录；分工不受 60/40 约束。

**协作分工**（2026-11-28，两种指令适用）：开始会话的 agent 做主导（拆题、派活、验收、记录、收尾），本机其余可用 CLI（`claude`、`codex`、`agy`，每次开工重盘点）及子 agent 协助。分配前先跑 `./tools/quota.ps1`，`subscribed=False` 或 `usable=False` 的不派；统一用 `./tools/dispatch.ps1` 派活，档位规则见 [METHOD.md](METHOD.md)「分工与额度」。

**安全边界**：不代用户点权限弹窗，不改任何 agent 的权限模式或安全设置；不用重置券；不输入密码、密钥或付款信息；不付费；不动本项目以外的文件和其他项目的副本。

## Personal agent 与两台机器

- **记得用户**：长期偏好记原话入 [USER.md](USER.md)（带日期，上限 1500 字符）；用户评价日报条目时用 `./tools/feedback.ps1 -Url <链接> -Verdict useful|unwanted` 记账。
- **按时做事**：`./tools/heartbeat.ps1` 由计划任务每 30 分钟运行；无人值守遵守 [unattended.md](tools/prompts/unattended.md)，完成或卡住时经 `./tools/notify.ps1` 通知（23:00–07:00 免打扰）。
- **两台机器同步**（2026-12-01 起）：Windows 与 macOS 经**公开**仓库 `origin`（github.com/zihaohe1206-cloud/AAA）同步。交互会话开工先 `git pull`，收尾提交后 `git push`；**严禁提交密钥、登录状态或用户未同意公开的私人内容**。平台差异集中在 `tools/platform.ps1`，能力矩阵见 [CATALOG.md](CATALOG.md)。

## 每日运行与门禁

1. **开工**：运行 `powershell -NoProfile -ExecutionPolicy Bypass -File tools/start.ps1`（macOS 直接 `pwsh`），核对 Git 工作区并保留并发修改；跑 `./tools/knowledge.ps1`，读 [METHOD.md](METHOD.md)、[NEXT.md](NEXT.md)、[CATALOG.md](CATALOG.md) 和最新 [运行记录](runs/)（按悉尼日期命名）。
2. **查库存**：用 `./tools/inventory.ps1 -Query 关键词,英文同义词` 检索本地技能与脚本，对照当前会话可用能力。
3. **发现与迭代**：跑 `./tools/discover.ps1` + `./tools/merge-leads.ps1`（取材优先 `merged.json` 前 12 条，勿自行按 Score 重排；渠道见 [SOURCES.md](SOURCES.md)），用 `./tools/knowledge.ps1 -Find` 查重并 `-Add` 记账，按 [METHOD.md](METHOD.md) 做原件实操、对照评测与去向决策。
4. **写日报**：按 [日报规范](docs/daily-report.md) 写 `reports/YYYY-MM-DD.html` 并运行 `./tools/publish-report.ps1 -Date YYYY-MM-DD`。
5. **技能与依赖**：安装、恢复、验收或退役技能前必读 [技能生命周期](docs/skills-lifecycle.md)（核心底线：装前读源码，按字节恢复并核对哈希，依赖装公共位置、禁依赖私有缓存，密钥不入库）。
6. **脚本与提交门禁**：`tools/` 下脚本（首行 `#Requires -Version 7` 除外）只写 ASCII；PowerShell 字符串中避开中文弯引号（`“”‘’`）以免截断命令。提交前必跑 `./tools/check-docs.ps1`（含断链、参数、ASCII/弯引号、文档预算检查），只提交本轮相关文件，并更新队列首项与断点。
