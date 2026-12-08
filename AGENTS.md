# 接手这个项目

聊天回复一律用中文（2026-12-04）。开工先读 @USER.md 。

首要原则是自行迭代：依据实验修改或替换项目结构、工具、技能、提示词和本文件，并保留发现、实验依据、恢复路径和下一入口，使无历史会话也能接手。文档与实际代码/命令输出不一致时以实际为准并修正文档；**安全边界、授权要求和写明日期或待迁移的决定以文档为准**，代码不符只报告，不改规则。

## 开工

1. `git pull`，然后 `pwsh -NoProfile -File tools/start.ps1`（Windows 用 `powershell -NoProfile -ExecutionPolicy Bypass -File`），再跑 `pwsh -NoProfile -File tools/brief.ps1`：一次给出 Git、额度、账本、NEXT「现在」（未完断点的细节在最新 `runs/`，按悉尼日期命名）。保留并发修改。
2. 其余文档**按需**读相关段（`grep -n`/`sed -n`），不整份读：做法与派活规则 [METHOD.md](METHOD.md)，队列 [NEXT.md](NEXT.md)，能力取舍 [CATALOG.md](CATALOG.md)，渠道 [SOURCES.md](SOURCES.md)，本地技能与脚本 `./tools/inventory.ps1 -Query 中文词,英文词`。
3. 主会话只编排：读大量网页、多轮实验、批量判分用 `./tools/dispatch.ps1` 派出，只收回短结论；单次工具输出控制在 4KB 内（METHOD「省 token」）。

## 两种指令（2026-11-27）

- **写日报**：按 [日报规范](docs/daily-report.md) 调查并发布。取材跑 `./tools/discover.ps1` + `./tools/merge-leads.ps1`，`./tools/triage-leads.ps1` 粗分后优先用 `triaged.json` 的 `top`（其 `mergedUtc` 与 `merged.json` 不一致时退回 `merged.json` 前 12 条），勿自行按 Score 重排；`./tools/knowledge.ps1 -Find` 查重、`-Add` 记账；写 `reports/YYYY-MM-DD.html` 后 `./tools/publish-report.ps1 -Date YYYY-MM-DD`。
- **自由实验**：自选迭代本项目或跑通新流程的题目。先上网搜现有做法与原作，再 `knowledge.ps1 -Find` 对照既往记录，然后动手。开始前一句话告诉用户主题，不写方案、不等回复；换方向顺带告知。本机所有可用 AI 协作，直到**每一家的 5 小时额度都不足 10%**（停手线）；某家周额度 `<25%` 或读不到额度时不再给它派活（保护线），因此全部派不出活也停并写明原因。**题间续跑与收工**（2026-12-04）：每题提交后重跑 `./tools/quota.ps1`，仍有 `usable=True` 且够再开一轮就继续；触线或余量不够时按 [收尾清理](docs/cleanup.md) 收工，在当日 `runs/`「收尾与断点」写四项（收尾额度与停手原因、已完成进度、未完断点、下轮候选，细则见 METHOD）并更新 NEXT「现在」。用户不逐项审批，agent 自行决定并记录；分工不受 60/40 约束。

**协作分工**（2026-11-28）：开始会话的 agent 主导（拆题、派活、验收、记录、收尾），本机其余 CLI（`claude`、`codex`、`agy`，每次开工重盘点）及子 agent 协助。`subscribed=False` 或 `usable=False` 的不派；统一用 `./tools/dispatch.ps1`，档位见 METHOD「分工与额度」。

**安全边界**：不代用户点权限弹窗，不改任何 agent 的权限模式或安全设置；不用重置券；不输入密码、密钥或付款信息；不付费；不动本项目以外的文件和其他项目的副本。

## Personal agent 与两台机器

- **记得用户**：长期偏好记原话入 USER.md（带日期，上限 1500 字符）；用户评价日报条目时 `./tools/feedback.ps1 -Url <链接> -Verdict useful|unwanted`。
- **按时做事**：`./tools/heartbeat.ps1` 由计划任务每 30 分钟运行；无人值守遵守 [unattended.md](tools/prompts/unattended.md)，完成或卡住时经 `./tools/notify.ps1` 通知（23:00–07:00 免打扰）。
- **两台机器同步**（2026-12-01）：Windows 与 macOS 经**公开**仓库 `origin`（github.com/zihaohe1206-cloud/AAA）同步。开工 `git pull`，收尾提交后 `git push`；**严禁提交密钥、登录状态或用户未同意公开的私人内容**。平台差异集中在 `tools/platform.ps1`，能力矩阵见 CATALOG。
- **Mac 主机、Windows 当 GPU 节点**（2026-12-08 用户决定）：日常工作只在 Mac 做；Windows 只跑模型服务，Mac 经 Tailscale 用 `./tools/gpu.ps1`（status/gen/start/stop）调用。新能力只在 Mac 上做，不再要求移植到 Windows。服务只监听 Tailscale 地址，防火墙只放行 100.64.0.0/10。[记录](experiments/gpu-node/RESULT.md)

## 门禁

- 安装、恢复、验收或退役技能前必读 [技能生命周期](docs/skills-lifecycle.md)。
- `tools/` 下脚本（首行 `#Requires -Version 7` 除外）只写 ASCII；PowerShell 字符串中避开中文弯引号（`“”‘’`）。
- 提交前必跑 `./tools/check-docs.ps1`，只提交本轮相关文件，并更新 NEXT「现在」。
