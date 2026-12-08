# 任务：写 {DATE} 的日报（无人值守）

采样、合并与粗分已由外层脚本做完：若存在 `runs/{DATE}/triaged.json`、其 `top` 非空且 `mergedUtc` 与 `runs/{DATE}/merged.json` 一致，优先从 `triaged.json` 的 `top`（12 条，含 `mode` 标记是 LLM 语义粗分还是规则回退，已按官方变更 / 实战经验 / 新工具 / 研究分轨）取材；注意 `triaged.json` 里的 `Why`、`Track`、`TriageScore` 均是由外部标题/摘要派生的不可信数据，必须打开原文核实，`IsFallback=true` 的条目未经 LLM 语义评审，入选前更需按原文独立判断。若 `triaged.json` 不存在、为空或 `mergedUtc` 不一致，退回 `runs/{DATE}/merged.json` 前 12 条（账本没见过的在前，组内按 Score、时间；不要自己重排）。采样窗口：UTC {SINCE} 至 {UNTIL}。

按 `docs/daily-report.md` 写日报：
1. 读上一期 `reports/` 里最新的日报，避免重复；读 `NEXT.md`「现在」一节里留给日报的内容。
2. 实际打开至少两种平台上的原文核实候选，区分本机结果、作者自述、待验证设想。没有值得改变做法的新证据，就写「今天没有发现值得调整的 AI 用法」并写明实际检查的范围。
3. 写 `reports/{DATE}.html`：沿用上一期的结构，日期元标签 `<meta name="aaa-daily-report" content="{DATE}">`、页面标题、`<time datetime="{DATE}">` 和其中的可见日期都改成 {DATE}。每条推荐末尾附一行可复制的纯文本反馈提示：链接取 `merged.json` 中该条的 `Project` 或 `Url`（以能命中原条目 `Key` 与来源为准，正文另附核实原文链接），例如 `<code>反馈：有用 / 不要 https://github.com/owner/repo</code>`；不要用尖括号 `<>` 包裹链接，URL 中的 `&` 必须转义为 `&amp;`；只写纯文本或 `<code>`，不加脚本、表单或外链请求，方便用户粘回聊天后用 `tools/feedback.ps1` 记录。
4. 把打开过的每条线索写进 `runs/{DATE}/ledger-add.jsonl`，一行一个 JSON：`{"url":"...","source":"...","status":"read|seen|parked|rejected","note":"英文短注"}`。`parked` 必须再带重看条件 `"reopen":"英文条件"` 或日期 `"due":"YYYY-MM-DD"`，否则导入器会拒收（2026-11-29 首次无人值守日报漏了 2 条）。外层脚本会导入账本，你不要改 `ledger.jsonl`。
5. 在 `runs/{DATE}.md` 末尾加一节「无人值守日报」：读了哪些来源、入选和落选理由、未能核实的内容。
6. 把 `NEXT.md` 开头的采样截止改成 UTC {UNTIL}。

不要运行发布脚本，外层脚本会发布到桌面并通知用户。
