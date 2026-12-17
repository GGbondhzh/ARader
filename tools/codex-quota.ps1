# Codex plan quota through its own local app-server. Reads limits only; never reads login files or spends reset credits.
#   ./tools/codex-quota.ps1                              remaining percent per window
#   ./tools/codex-quota.ps1 -Min5h 10 -MinWeek 25        exit 1 when either window is below its floor (check before each dispatch)
#   ./tools/codex-quota.ps1 -Json                        {plan, windows[]} for tools/quota.ps1
# plan is the reply's planType (plus, pro, free, ...). A free account (2026-12-03, after the user's plan lapsed) has only a
# 30-day window: it is shown as 'month' and never counted as the weekly window, so a weekly floor makes it unusable.
# Windows PowerShell 5.1 and 7 (keep ASCII). An unreadable quota is an error, never "enough".
[CmdletBinding()]
param([int] $Min5h = 0, [int] $MinWeek = 0, [string] $FixtureLine, [switch] $Json)
$ErrorActionPreference = 'Stop'
$line = $FixtureLine
# The app-server fetches usage from chatgpt.com; that request fails now and then (2026-12-03: 2 of 3 runs on macOS),
# so retry up to 3 times. An error reply is still unreadable, never "enough".
$lastError = $null
for ($try = 1; !$FixtureLine -and $try -le 3; $try++) {
    $line = $null
    . (Join-Path $PSScriptRoot 'platform.ps1')
    $exe = Get-RadarAgentExe codex
    if (!$exe) { throw 'codex CLI not found' }
    $info = New-Object Diagnostics.ProcessStartInfo $exe, 'app-server'
    $info.RedirectStandardInput = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($info)
    try {
        $p.StandardInput.WriteLine()   # 5.1 may prefix a BOM; let it spoil an empty line, not the handshake
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"quota-check","version":"0.1"}}}')
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"initialized"}')
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}')
        $p.StandardInput.Flush()
        $end = (Get-Date).AddSeconds(30)
        $read = $p.StandardOutput.ReadLineAsync()
        while ((Get-Date) -lt $end) {
            if (!$read.Wait(500)) { continue }
            if ($null -eq $read.Result) { break }
            if ($read.Result -match '"id":2\b') { $line = $read.Result; break }
            $read = $p.StandardOutput.ReadLineAsync()
        }
    } finally { if (!$p.HasExited) { $p.Kill() } }
    if ($line -and ($line | ConvertFrom-Json).error) { $lastError = ($line | ConvertFrom-Json).error.message; $line = $null }
    if ($line) { break }
    Start-Sleep -Seconds 3
}
if (!$line -and $lastError) { throw "Codex quota could not be read: $lastError" }
if (!$line) { throw 'Codex quota could not be read' }
$limits = ($line | ConvertFrom-Json).result.rateLimits
$plan = if ($limits.planType) { [string]$limits.planType } else { 'unknown' }
$windows = @($limits.primary, $limits.secondary | Where-Object { $_ })
if (!$windows) { throw "Codex quota reply has no windows (plan: $plan)" }
function Get-Kind($mins) { if ($mins -ge 40000) { 'month' } elseif ($mins -ge 10080) { 'week' } else { '5h' } }
# A floor on a window the reply does not carry is unreadable, not "enough" (2026-11-29 audit lead).
$hasWeek = @($windows | Where-Object { (Get-Kind $_.windowDurationMins) -eq 'week' }).Count -gt 0
$has5h = @($windows | Where-Object { (Get-Kind $_.windowDurationMins) -eq '5h' }).Count -gt 0
if ($Json) {
    [pscustomobject]@{ plan = $plan; windows = @($windows | ForEach-Object { [pscustomobject]@{ window = (Get-Kind $_.windowDurationMins); remaining = 100 - $_.usedPercent } }) } | ConvertTo-Json -Compress -Depth 4
    exit 0
}
if ($MinWeek -gt 0 -and !$hasWeek) { throw "Codex quota reply has no weekly window (plan: $plan)" }
if ($Min5h -gt 0 -and !$has5h) { throw "Codex quota reply has no 5h window (plan: $plan)" }
$low = $false
foreach ($w in $windows) {
    $kind = Get-Kind $w.windowDurationMins
    $left = 100 - $w.usedPercent
    $floor = switch ($kind) { 'week' { $MinWeek } '5h' { $Min5h } default { 0 } }
    if ($left -lt $floor) { $low = $true }
    [pscustomobject]@{
        Window = $kind; Remaining = $left; Floor = $floor; Plan = $plan
        ResetsAt = [DateTimeOffset]::FromUnixTimeSeconds($w.resetsAt).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    }
}
if ($low) { exit 1 }
