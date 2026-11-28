# Acceptance test for tools/feedback.ps1 and the feedback term in tools/merge-leads.ps1. Keep ASCII (5.1 and 7).
#   pwsh -NoProfile -File tools/test-feedback.ps1 ; powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-feedback.ps1
# Written by the lead before the implementation (2026-11-29 personal-agent build); do not weaken it to pass.
$ErrorActionPreference = 'Stop'
$tools = $PSScriptRoot
$fb = Join-Path $tools 'feedback.ps1'
$merge = Join-Path $tools 'merge-leads.ps1'
$script:failures = 0
$script:total = 0
function Check([string] $Name, [scriptblock] $Body) {
    $script:total++
    try { $ok = [bool](& $Body) } catch { $ok = $false; "  error: $($_.Exception.Message)" }
    if ($ok) { "PASS $Name" } else { $script:failures++; "FAIL $Name" }
}
$utf8 = [Text.UTF8Encoding]::new($false)
function New-Dir { $d = Join-Path ([IO.Path]::GetTempPath()) ('fb-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $d | Out-Null; $d }
function Read-Rows($Path) { @([IO.File]::ReadAllLines($Path, $utf8) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }) }
function Write-Shard($Dir, $Name, $Leads) {
    $t = '2026-11-28T10:00:00Z'
    [IO.File]::WriteAllText((Join-Path $Dir "discover-$Name.json"), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = $Name; since = $t; until = $t; leads = @($Leads) })), $utf8)
}
function Lead($Source, $Title, $Url) { [pscustomobject]@{ Source = $Source; TimeUtc = '2026-11-28T10:00:00Z'; Title = $Title; Url = $Url; Project = $null } }
# Chinese note built from code points so this file stays ASCII.
$zh = -join ([char[]] @(0x6709, 0x7528))

Check 'feedback.ps1 appends one UTF-8 JSON row with key, verdict, sources and note' {
    $d = New-Dir
    try {
        $p = Join-Path $d 'feedback.jsonl'
        & $fb -Url 'https://github.com/Owner/Repo?utm_source=x' -Verdict useful -Source 'HN', 'Reddit' -Note $zh -Path $p -Date '2026-11-29' | Out-Null
        & $fb -Url 'https://example.org/post/1' -Verdict unwanted -Source 'V2EX' -Path $p -Date '2026-11-29' | Out-Null
        $rows = Read-Rows $p
        $bytes = [IO.File]::ReadAllBytes($p)
        $rows.Count -eq 2 -and $rows[0].key -eq 'gh:owner/repo' -and $rows[0].verdict -eq 'useful' -and
        (@($rows[0].sources) -join ',') -eq 'HN,Reddit' -and $rows[0].note -eq $zh -and $rows[0].date -eq '2026-11-29' -and
        $rows[1].verdict -eq 'unwanted' -and $bytes[0] -ne 0xEF
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'feedback.ps1 rejects a verdict outside useful/unwanted' {
    $d = New-Dir
    try {
        $threw = $false
        try { & $fb -Url 'https://example.org/a' -Verdict maybe -Path (Join-Path $d 'f.jsonl') 2>$null | Out-Null } catch { $threw = $true }
        $threw -and !(Test-Path (Join-Path $d 'f.jsonl'))
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'feedback.ps1 without -Source copies Sources from the newest merged.json under -Runs' {
    $d = New-Dir
    try {
        $old = Join-Path $d 'runs/2026-11-27'; $new = Join-Path $d 'runs/2026-11-28'
        New-Item -ItemType Directory $old, $new | Out-Null
        $mk = { param($dir, $sources) [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ leads = @([ordered]@{ Key = 'gh:a/b'; Url = 'https://github.com/a/b'; Sources = $sources }) })), $utf8) }
        & $mk $old @('HN')
        & $mk $new @('GitHub Trending', 'Trendshift')
        foreach ($item in (Get-Item $old), (Get-Item (Join-Path $old 'merged.json'))) { $item.LastWriteTime = (Get-Date).AddDays(-2) }
        $p = Join-Path $d 'feedback.jsonl'
        & $fb -Url 'https://github.com/a/b/' -Verdict useful -Path $p -Runs (Join-Path $d 'runs') | Out-Null
        & $fb -Url 'https://example.org/never-seen' -Verdict useful -Path $p -Runs (Join-Path $d 'runs') | Out-Null
        $rows = Read-Rows $p
        (@($rows[0].sources) -join ',') -eq 'GitHub Trending,Trendshift' -and @($rows[1].sources).Count -eq 0
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'feedback.ps1 -Summary tallies per source, last verdict per key wins, adj clamped to -3..3' {
    $d = New-Dir
    try {
        $p = Join-Path $d 'feedback.jsonl'
        foreach ($i in 1..5) { & $fb -Url "https://example.org/r$i" -Verdict unwanted -Source 'Reddit' -Path $p | Out-Null }
        & $fb -Url 'https://example.org/h1' -Verdict useful -Source 'HN' -Path $p | Out-Null
        & $fb -Url 'https://example.org/h2' -Verdict unwanted -Source 'HN' -Path $p | Out-Null
        & $fb -Url 'https://example.org/h2' -Verdict useful -Source 'HN' -Path $p | Out-Null   # changed mind: now useful
        $s = @(& $fb -Summary -Path $p)
        $r = $s | Where-Object source -eq 'Reddit'; $h = $s | Where-Object source -eq 'HN'
        $r.unwanted -eq 5 -and $r.useful -eq 0 -and $r.adj -eq -3 -and $h.useful -eq 2 -and $h.unwanted -eq 0 -and $h.adj -eq 2
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'merge-leads adds a Feedback term from per-source verdicts and sinks an unwanted upstream' {
    $d = New-Dir
    try {
        Write-Shard $d 'hn' @((Lead 'HN' 'HN post about agents' 'https://example.org/hn-a'))
        Write-Shard $d 'reddit' @((Lead 'Reddit' 'Reddit post about agents' 'https://example.org/rd-a'))
        Write-Shard $d 'v2ex' @((Lead 'V2EX' 'V2EX post about agents' 'https://example.org/v2-a'), (Lead 'V2EX' 'V2EX post about agents too' 'https://example.org/v2-b'))
        $ledger = Join-Path $d 'ledger.jsonl'; [IO.File]::WriteAllText($ledger, '', $utf8)
        $base = @(& $merge -Dir $d -Ledger $ledger -Feedback '')
        $p = Join-Path $d 'feedback.jsonl'
        foreach ($i in 1..2) { & $fb -Url "https://example.org/old-hn$i" -Verdict unwanted -Source 'HN' -Path $p | Out-Null }
        foreach ($i in 1..2) { & $fb -Url "https://example.org/old-rd$i" -Verdict useful -Source 'Reddit' -Path $p | Out-Null }
        & $fb -Url 'https://example.org/v2-a' -Verdict unwanted -Source 'V2EX' -Path $p | Out-Null
        $rows = @(& $merge -Dir $d -Ledger $ledger -Feedback $p)
        $by = @{}; foreach ($r in $rows) { $by[$r.Url] = $r }
        $baseBy = @{}; foreach ($r in $base) { $baseBy[$r.Url] = $r }
        $order = @($rows | ForEach-Object Url)
        $saved = (Get-Content -Raw (Join-Path $d 'merged.json') | ConvertFrom-Json).leads
        $by['https://example.org/rd-a'].Feedback -eq 2 -and $by['https://example.org/hn-a'].Feedback -eq -2 -and
        $by['https://example.org/rd-a'].Score -eq ($baseBy['https://example.org/rd-a'].Score + 2) -and
        $by['https://example.org/hn-a'].Score -eq ($baseBy['https://example.org/hn-a'].Score - 2) -and
        $by['https://example.org/v2-a'].Feedback -le -10 -and $order[-1] -eq 'https://example.org/v2-a' -and
        $by['https://example.org/v2-b'].Feedback -eq -1 -and
        [array]::IndexOf($order, 'https://example.org/rd-a') -lt [array]::IndexOf($order, 'https://example.org/hn-a') -and
        @($saved | Where-Object { $null -ne $_.Feedback }).Count -eq 4
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'merge-leads with no feedback file keeps the old order and Feedback 0' {
    $d = New-Dir
    try {
        Write-Shard $d 'hn' @((Lead 'HN' 'Show HN: agent one' 'https://example.org/1'), (Lead 'HN' 'some news' 'https://example.org/2'))
        $ledger = Join-Path $d 'ledger.jsonl'; [IO.File]::WriteAllText($ledger, '', $utf8)
        $a = @(& $merge -Dir $d -Ledger $ledger -Feedback '')
        $b = @(& $merge -Dir $d -Ledger $ledger -Feedback (Join-Path $d 'missing.jsonl'))
        (@($a | ForEach-Object Url) -join ',') -eq (@($b | ForEach-Object Url) -join ',') -and
        @($b | Where-Object { $_.Feedback -ne 0 }).Count -eq 0
    } finally { Remove-Item -LiteralPath $d -Recurse -Force }
}

Check 'feedback.ps1 and this test are ASCII' {
    @('feedback.ps1', 'test-feedback.ps1' | Where-Object { @([IO.File]::ReadAllBytes((Join-Path $tools $_)) | Where-Object { $_ -gt 127 }).Count }).Count -eq 0
}

if ($script:failures) { throw "$script:failures of $script:total checks failed" }
"all $script:total checks passed"
