# Codex plan quota through its own local app-server. Reads limits only; never reads login files or spends reset credits.
#   ./tools/codex-quota.ps1                              remaining percent per window
#   ./tools/codex-quota.ps1 -Min5h 10 -MinWeek 25        exit 1 when either window is below its floor (check before each dispatch)
# Windows PowerShell 5.1 and 7 (keep ASCII). An unreadable quota is an error, never "enough".
[CmdletBinding()]
param([int] $Min5h = 0, [int] $MinWeek = 0, [string] $FixtureLine)
$ErrorActionPreference = 'Stop'
$line = $FixtureLine
# The app-server fetches usage from chatgpt.com; that request fails now and then (2026-12-03: 2 of 3 runs on macOS),
# so retry up to 3 times. An error reply is still unreadable, never "enough".
$lastError = $null
for ($try = 1; !$FixtureLine -and $try -le 3; $try++) {
    $line = $null
    . (Join-Path $PSScriptRoot 'platform.ps1')
    $exe = Get-AaaAgentExe codex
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
$windows = @($limits.primary, $limits.secondary | Where-Object { $_ })
if (!$windows) { throw 'Codex quota reply has no windows' }
# A floor on a window the reply does not carry is unreadable, not "enough" (2026-11-29 audit lead).
$hasWeek = @($windows | Where-Object { $_.windowDurationMins -ge 10080 }).Count -gt 0
$has5h = @($windows | Where-Object { $_.windowDurationMins -lt 10080 }).Count -gt 0
if ($MinWeek -gt 0 -and !$hasWeek) { throw 'Codex quota reply has no weekly window' }
if ($Min5h -gt 0 -and !$has5h) { throw 'Codex quota reply has no 5h window' }
$low = $false
foreach ($w in $windows) {
    $week = $w.windowDurationMins -ge 10080
    $left = 100 - $w.usedPercent
    $floor = if ($week) { $MinWeek } else { $Min5h }
    if ($left -lt $floor) { $low = $true }
    [pscustomobject]@{
        Window = if ($week) { 'week' } else { '5h' }; Remaining = $left; Floor = $floor
        ResetsAt = [DateTimeOffset]::FromUnixTimeSeconds($w.resetsAt).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    }
}
if ($low) { exit 1 }
