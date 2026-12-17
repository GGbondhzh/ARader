#Requires -Version 7
# One-call session start for every agent (Claude, agy, codex): prints a short state brief (target <= 1.5 KB) so a
# session does not open METHOD/CATALOG/NEXT/runs just to orient itself. Read the rest only when a task needs it.
#   pwsh -NoProfile -File tools/brief.ps1            git of both repos, quota, ledger line, the "now" block of NEXT.md
#   pwsh -NoProfile -File tools/brief.ps1 -NoQuota   skip the quota probes (offline, tests)
# Why: experiments/overhaul-1208/RESULT.md (startup reading was ~25K tokens of docs; this brief is ~0.5K).
[CmdletBinding()]
param([string] $Root, [string] $Atlas, [switch] $NoQuota)
$ErrorActionPreference = 'Continue'
if (!$Root) { $Root = Split-Path $PSScriptRoot -Parent }
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$st = @(git -C $Root status -sb --porcelain 2>$null)
$head = if ($st) { $st[0] } else { '## ?' }
$dirty = [math]::Max(0, $st.Count - 1)
"git: $($head.TrimStart('#', ' ')) | changed $dirty"
git -C $Root log -n 3 --format='  %h %s' 2>$null | ForEach-Object { if ($_.Length -gt 90) { $_.Substring(0, 90) } else { $_ } }

if (!$NoQuota) {
    try {
        $q = (& (Join-Path $PSScriptRoot 'quota.ps1') -NoAgyTier -Json 2>$null | Out-String) | ConvertFrom-Json
        $parts = foreach ($a in $q) {
            if ($a.usable) { "$($a.agent) 5h=$($a.'5h') wk=$($a.week)" } else { "$($a.agent) off($($a.why))" }
        }
        "quota: $($parts -join ' | ')"
    } catch { "quota: unreadable ($($_.Exception.Message))" }
}

. (Join-Path $PSScriptRoot 'atlas.ps1')
$atlasDir = try { Get-AtlasRoot $Atlas } catch { $null }
if ($atlasDir) {
    $ast = @(git -C $atlasDir status -sb --porcelain 2>$null)
    "atlas: $atlasDir | $(if ($ast) { $ast[0].TrimStart('#', ' ') } else { 'not a git repo' }) | changed $([math]::Max(0, $ast.Count - 1)) | read INDEX.md first"
    $k = @(& (Join-Path $PSScriptRoot 'knowledge.ps1') -Root $atlasDir 2>$null)
    if ($k) { $k[0] }
    $follow = $k | Where-Object { $_ -match '^(to follow|due for another look)' }
    if ($follow) { "  " + ($follow -join '; ') }
} else { 'atlas: not found (clone ai-atlas next to ai-radar or set AI_ATLAS)' }

$next = Join-Path $Root 'NEXT.md'
if (Test-Path -LiteralPath $next) {
    $lines = Get-Content -LiteralPath $next -Encoding utf8
    $i = [array]::FindIndex($lines, [Predicate[string]] { param($l) $l -like '## *' })
    if ($i -ge 0) {
        $j = $i + 1
        while ($j -lt $lines.Count -and $lines[$j] -notlike '## *') { $j++ }
        $lines[$i..($j - 1)] | Where-Object { $_.Trim() }
    }
}
