# 任务：写 {DATE} 的日报（无人值守）

采样和合并已由外层脚本做完：候选在 `runs/{DATE}/merged.json`（账本没见过的在前，组内按 Score、时间；不要自己重排），取材优先前 12 条。采样窗口：UTC {SINCE} 至 {UNTIL}。

按 `AGENTS.md`「写给用户的每日反馈」写日报：
1. 读上一期 `reports/` 里最新的日报，避免重复；读 `NEXT.md` 队列首项里留给日报的内容。
2. 实际打开至少两种平台上的原文核实候选，区分本机结果、作者自述、待验证设想。没有值得改变做法的新证据，就写「今天没有发现值得调整的 AI 用法」并写明实际检查的范围。
3. 写 `reports/{DATE}.html`：沿用上一期的结构，日期元标签 `<meta name="aaa-daily-report" content="{DATE}">`、页面标题、`<time datetime="{DATE}">` 和其中的可见日期都改成 {DATE}。每条推荐末尾附一行可复制的纯文本反馈提示：链接取 `merged.json` 中该条的 `Project` 或 `Url`（以能命中原条目 `Key` 与来源为准，正文另附核实原文链接），例如 `<code>反馈：有用 / 不要 https://github.com/owner/repo</code>`；不要用尖括号 `<>` 包裹链接，URL 中的 `&` 必须转义为 `&amp;`；只写纯文本或 `<code>`，不加脚本、表单或外链请求，方便用户粘回聊天后用 `tools/feedback.ps1` 记录。
4. 把打开过的每条线索写进 `runs/{DATE}/ledger-add.jsonl`，一行一个 JSON：`{"url":"...","source":"...","status":"read|seen|parked|rejected","note":"英文短注"}`。`parked` 必须再带重看条件 `"reopen":"英文条件"` 或日期 `"due":"YYYY-MM-DD"`，否则导入器会拒收（2026-11-29 首次无人值守日报漏了 2 条）。外层脚本会导入账本，你不要改 `ledger.jsonl`。
5. 在 `runs/{DATE}.md` 末尾加一节「无人值守日报」：读了哪些来源、入选和落选理由、未能核实的内容。
6. 把 `NEXT.md` 开头的采样截止改成 UTC {UNTIL}。

不要运行发布脚本，外层脚本会发布到桌面并通知用户。
