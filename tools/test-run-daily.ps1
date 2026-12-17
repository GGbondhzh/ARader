#Requires -Version 7
# Offline test of run-daily.ps1 -Stage finish against a throwaway ai-atlas clone (needs git and python3).
#   pwsh -NoProfile -File tools/test-run-daily.ps1 [-Atlas <ai-atlas dir to clone>]
param([string] $Atlas)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'atlas.ps1')
$src = Get-AtlasRoot $Atlas
$lab = Join-Path ([IO.Path]::GetTempPath()) ('radar-daily-' + [guid]::NewGuid().ToString('N'))
$script:fail = 0
function Check($Name, [bool] $Ok) { "$(if ($Ok) { 'PASS' } else { $script:fail++; 'FAIL' }) $Name" }
$run = Join-Path $PSScriptRoot 'run-daily.ps1'
try {
    git clone -q $src $lab
    git -C $lab config user.name test; git -C $lab config user.email test@example.invalid
    $date = '2031-01-02'
    $day = Join-Path $lab 'daily/2031/01/02'
    $null = New-Item -ItemType Directory -Force (Join-Path $day 'raw')
    $html = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures/report-2026-11-24.html'))
    [IO.File]::WriteAllText((Join-Path $day 'report.html'), $html.Replace('2026-11-24', $date))
    [IO.File]::WriteAllText((Join-Path $day 'full.md'), "# $date`n")
    $card = @"
---
id: "daily/$date"
type: "daily"
title: "$date test"
status: "done"
date: "$date"
updated: "$date"
summary: "test card"
raw: ["02/full.md", "02/report.html", "02/raw/"]
---

## test
"@
    [IO.File]::WriteAllText((Join-Path $lab 'daily/2031/01/02.md'), $card)
    $add = Join-Path $day 'raw/ledger-add.jsonl'
    [IO.File]::WriteAllLines($add, @('{"url":"https://example.org/a1","source":"Test","status":"read","note":"one"}',
            '{"url":"https://example.org/a2","source":"Test","status":"parked","note":"two"}'))
    [IO.File]::WriteAllText((Join-Path $lab 'someone-else.md'), 'work in progress of another writer')

    $bad = $false
    try { & $run -Stage finish -Date $date -Atlas $lab -NoPublish | Out-Null } catch { $bad = $_.Exception.Message -match 'invalid line' }
    Check 'a bad ledger line (parked without reopen) refuses the whole import' ($bad -and !(Test-Path (Join-Path $lab 'leads/2031')))

    [IO.File]::WriteAllLines($add, @('{"url":"https://example.org/a1","source":"Test","status":"read","note":"one"}',
            '{"url":"https://example.org/a2","source":"Test","status":"parked","note":"two","reopen":"v2 ships"}'))
    $out = (& $run -Stage finish -Date $date -Atlas $lab -NoPublish) -join "`n"
    $shard = Join-Path $lab 'leads/2031/01.jsonl'
    Check 'ledger lines land in the shard of the report date' ((Test-Path $shard) -and @([IO.File]::ReadAllLines($shard)).Count -eq 2)
    Check 'imported rows carry a lead id' ((Get-Content $shard -TotalCount 1 | ConvertFrom-Json).id -match '^lead/[0-9a-f]{10}$')
    Check 'daily index lists the new day' ((Get-Content (Join-Path $lab 'daily/INDEX.md') -Raw) -match '2031-01-02 test')
    Check 'committed, not pushed' ($out -match 'committed: daily 2031-01-02 \(not pushed\)')
    $files = @(git -C $lab show --name-only --format= HEAD)
    Check 'commit holds the day, its card, the shard and indexes only' (($files -contains 'daily/2031/01/02/report.html') -and ($files -contains 'daily/2031/01/02.md') -and ($files -contains 'leads/2031/01.jsonl') -and ($files -notcontains 'someone-else.md'))
    Check 'another writer''s file stays uncommitted' (@(git -C $lab status --porcelain -- someone-else.md).Count -eq 1)
    $again = (& $run -Stage finish -Date $date -Atlas $lab -NoPublish) -join "`n"
    Check 'rerun is idempotent (no duplicate ledger rows, nothing new to commit)' (@([IO.File]::ReadAllLines($shard)).Count -eq 2 -and $again -match 'nothing new to commit')
} finally { if (Test-Path $lab) { Remove-Item -LiteralPath $lab -Recurse -Force } }
if ($script:fail) { throw "$script:fail failed" } else { 'all checks passed' }
