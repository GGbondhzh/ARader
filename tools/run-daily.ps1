#Requires -Version 7
# The one entry point a scheduler (muse, cron, launchd, a cloud agent) calls for the daily report. Keep ASCII.
#   pwsh -NoProfile -File tools/run-daily.ps1 -Stage sample   [-Date yyyy-MM-dd] [-Atlas <dir>] [-Agent codex|claude|agy|strata]
#       collect -> merge -> triage into ai-atlas daily/YYYY/MM/DD/raw/, advance state/last-sample.json when complete,
#       then print the writing task (tools/prompts/daily.md with paths filled in) for the agent that runs next.
#   pwsh -NoProfile -File tools/run-daily.ps1 -Stage finish   [-Date yyyy-MM-dd] [-Atlas <dir>] [-NoPublish] [-NoCommit]
#       import raw/ledger-add.jsonl into leads/ (all-or-nothing), publish report.html to the desktop, rebuild and check
#       the atlas indexes, commit only this day's files in ai-atlas. Never pushes: pushing stays a human decision.
# The writing step in between is done by an agent (LLM) following the printed task; this script never calls a model
# except through triage-leads.ps1. Replaces the daily part of the retired AAA heartbeat (2026-12-17).
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('sample', 'finish')] [string] $Stage,
    [string] $Date,
    [string] $Atlas,
    [ValidateSet('', 'codex', 'claude', 'agy', 'strata')] [string] $Agent = '',
    [switch] $NoPublish,
    [switch] $NoCommit,
    [DateTimeOffset] $Now = [DateTimeOffset]::UtcNow
)
$ErrorActionPreference = 'Stop'
$tools = $PSScriptRoot
$utf8 = [Text.UTF8Encoding]::new($false)
. (Join-Path $tools 'atlas.ps1')
$Atlas = Get-AtlasRoot $Atlas
if (!$Date) {   # report dates follow Sydney, as in the AAA years
    $zone = [TimeZoneInfo]::FindSystemTimeZoneById('AUS Eastern Standard Time')
    $Date = [TimeZoneInfo]::ConvertTime($Now, $zone).ToString('yyyy-MM-dd')
}
$dayDir = Get-AtlasDayDir $Atlas $Date
$rawDir = Join-Path $dayDir 'raw'
$dayRel = 'daily/{0:yyyy}/{0:MM}/{0:dd}' -f [datetime]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
$cardRel = "$dayRel.md"   # L2 card of the day
$cpFile = Join-Path $Atlas 'state/last-sample.json'
function Format-Utc($Value) { ([DateTimeOffset] $Value).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss') }

function Get-LastSampleCheckpoint {
    # state/last-sample.json plus every complete historical raw/discover-hn.json outside today's folder.
    # A folder whose sample-summary.json says complete=false is skipped so a partial day is retried, never skipped over.
    $cands = [Collections.Generic.List[object]]::new()
    if (Test-Path -LiteralPath $cpFile -PathType Leaf) {
        try { $c = Get-Content -Raw -LiteralPath $cpFile | ConvertFrom-Json; if ($c.until) { $cands.Add($c) } } catch { }
    }
    $daily = Join-Path $Atlas 'daily'
    if (Test-Path -LiteralPath $daily) {
        foreach ($f in @(Get-ChildItem -LiteralPath $daily -Filter 'discover-hn.json' -Recurse -File -ErrorAction SilentlyContinue)) {
            if ($f.FullName.StartsWith($dayDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $sib = Join-Path $f.Directory.FullName 'sample-summary.json'
            if (Test-Path -LiteralPath $sib -PathType Leaf) {
                try { if ((Get-Content -Raw -LiteralPath $sib | ConvertFrom-Json).complete -ne $true) { continue } } catch { continue }
            }
            try { $c = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json; if ($c.until) { $cands.Add($c) } } catch { }
        }
    }
    if (!$cands.Count) { return $null }
    @($cands | Sort-Object { [DateTimeOffset] $_.until })[-1]
}

if ($Stage -eq 'sample') {
    $null = New-Item -ItemType Directory -Force $rawDir
    $last = Get-LastSampleCheckpoint
    $since = if ($last) { [DateTimeOffset] $last.until } else { $Now.AddDays(-1) }
    # Cap lookback at 5 days so a long run of partial days never exceeds YouTube's 7-day filter.
    if (($Now - $since).TotalDays -gt 5) { $since = $Now.AddDays(-5) }
    $interest = if ($last -and $last.interest) { @($last.interest) } else { @('agent', 'skill', 'claude', 'codex', 'mcp') }
    Remove-Item -LiteralPath (Join-Path $rawDir 'triaged.json') -Force -ErrorAction SilentlyContinue
    & (Join-Path $tools 'discover.ps1') -Since $since -Until $Now -Interest $interest -HNStories -HNBroad -Lobsters -Feeds -V2EXWide `
        -RedditWide -YouTube -GitHubTrending -SkillsTrending -Trendshift -Juejin -OutDir $rawDir | Out-Null
    & (Join-Path $tools 'merge-leads.ps1') -Dir $rawDir -Ledger (Join-Path $Atlas 'leads') -Feedback (Join-Path $Atlas 'state/feedback.jsonl') | Out-Null
    $triageArgs = @{ Dir = $rawDir; TimeoutSec = 120 }
    if ($Agent) { $triageArgs.Agent = $Agent }
    try { & (Join-Path $tools 'triage-leads.ps1') @triageArgs | Out-Null }
    catch { Write-Warning "triage-leads.ps1 failed, the writer falls back to merged.json: $($_.Exception.Message)" }

    $incomplete = @()
    $summaryPath = Join-Path $rawDir 'sample-summary.json'
    if (Test-Path -LiteralPath $summaryPath -PathType Leaf) {
        $sum = Get-Content -Raw -LiteralPath $summaryPath | ConvertFrom-Json
        if ($sum.complete -eq $true) {
            $null = New-Item -ItemType Directory -Force (Split-Path $cpFile -Parent)
            $cp = [ordered]@{ since = $sum.since; until = $sum.until; interest = @($sum.interest); updatedUtc = [DateTimeOffset]::UtcNow.ToString('o') }
            [IO.File]::WriteAllText("$cpFile.partial", (ConvertTo-Json -InputObject $cp -Depth 5), $utf8)
            Move-Item -LiteralPath "$cpFile.partial" -Destination $cpFile -Force
        } else { $incomplete = @(@($sum.failed) + @($sum.partial) | Where-Object { $_ }) }
    }
    $task = [IO.File]::ReadAllText((Join-Path $tools 'prompts/daily.md'), $utf8).
        Replace('{DATE}', $Date).Replace('{SINCE}', (Format-Utc $since)).Replace('{UNTIL}', (Format-Utc $Now)).
        Replace('{ATLAS}', $Atlas.Replace('\', '/')).Replace('{DAY}', $dayRel).Replace('{CARD}', $cardRel)
    if ($incomplete.Count) {
        $task += "`n`n" + [regex]::Unescape('\u6CE8\u610F\uFF1A\u672C\u8F6E\u4EE5\u4E0B\u6765\u6E90\u91C7\u96C6\u672A\u5B8C\u6574\u6210\u529F\uFF08') + ($incomplete -join ', ') +
            [regex]::Unescape('\uFF09\uFF0C\u8BF7\u5728\u65E5\u62A5\u9875\u811A\u6CE8\u660E\u672A\u80FD\u6838\u5B9E\u8FD9\u4E9B\u6765\u6E90\u3002')
    }
    $task
    return
}

# ---- finish ----
$report = Join-Path $dayDir 'report.html'
if (!(Test-Path -LiteralPath $report -PathType Leaf)) { throw "no report yet: $report (run the writing task first)" }
$add = Join-Path $rawDir 'ledger-add.jsonl'
$pinned = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
if (Test-Path -LiteralPath $add -PathType Leaf) {
    $entries = @([IO.File]::ReadAllLines($add, $utf8) | Where-Object { $_.Trim() })
    # Validate every line against a disposable copy first: a bad line must not leave half the day imported.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('radar-ledger-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Force $tmp
    try {
        if (Test-Path -LiteralPath (Join-Path $Atlas 'leads')) { Copy-Item -LiteralPath (Join-Path $Atlas 'leads') -Destination $tmp -Recurse }
        $bad = @(for ($i = 0; $i -lt $entries.Count; $i++) {
                try { & (Join-Path $tools 'knowledge.ps1') -Root $tmp -Today $pinned -AddJson $entries[$i] -Idempotent | Out-Null }
                catch { "line $($i + 1): $($_.Exception.Message)" } })
        if ($bad.Count) { throw "ledger-add.jsonl has $($bad.Count) invalid line(s): $($bad -join '; ')" }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    foreach ($e in $entries) { & (Join-Path $tools 'knowledge.ps1') -Root $Atlas -Today $pinned -AddJson $e -Idempotent | Out-Null }
    "ledger: imported $($entries.Count) line(s)"
}
if (!$NoPublish) {
    $published = & (Join-Path $tools 'publish-report.ps1') -Date $Date -Atlas $Atlas
    "published: $published"
}
$py = (Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (!$py) { throw 'python3 not found: needed for ai-atlas scripts/build_index.py' }
& $py (Join-Path $Atlas 'scripts/build_index.py')
if ($LASTEXITCODE) { throw "build_index.py failed ($LASTEXITCODE): fix the card fields it names, then rerun -Stage finish" }
if (!(Test-Path -LiteralPath (Join-Path $Atlas $cardRel))) { Write-Warning "no L2 card at ${cardRel}: the writing task should have written it" }
if (!$NoCommit -and (Test-Path -LiteralPath (Join-Path $Atlas '.git'))) {
    # Only this day's material, the ledger, state and generated indexes: other writers' work in progress stays untouched.
    $paths = @($dayRel, $cardRel, 'leads', 'state', 'INDEX.md', 'index.json') + @('topics', 'daily', 'experiments', 'capabilities', 'sources', 'leads' |
        ForEach-Object { "$_/INDEX.md"; "$_/index.json"; "$_/_index" }) + @("$($dayRel.Substring(0, 13))/INDEX.md", "$($dayRel.Substring(0, 13))/index.json")
    $existing = @($paths | Select-Object -Unique | Where-Object { Test-Path -LiteralPath (Join-Path $Atlas $_) })
    git -C $Atlas add -- @existing
    if ($LASTEXITCODE) { throw 'git add failed' }
    git -C $Atlas diff --cached --quiet
    if ($LASTEXITCODE) {
        git -C $Atlas commit -q -m "daily $Date" -- @existing
        if ($LASTEXITCODE) { throw 'git commit failed' }
        "committed: daily $Date (not pushed)"
    } else { 'nothing new to commit' }
}
