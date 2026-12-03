# Remaining plan quota for every local agent CLI, in one table. Reads limits only; spends no quota, starts no turn.
#   ./tools/quota.ps1                      table: agent, plan, 5h / week remaining %, usable
# plan: claude from `claude auth status` (subscriptionType), codex from the rate-limit reply (planType), agy has no
# plan field anywhere it exposes (2026-12-03), so 'unknown'. A codex free plan has no 5h/week window -> not usable.
#   ./tools/quota.ps1 -Json                same rows as JSON (for scripts)
#   ./tools/quota.ps1 -Agent claude -Json  query only one agent (used by tools/dispatch.ps1)
# "usable" = 5h remaining >= -Min5h and week remaining >= -MinWeek (defaults 10 / 25, the free-experiment lines in
# METHOD.md). An agent whose quota cannot be read is not usable. Keep this file ASCII (Windows PowerShell 5.1 and 7).
[CmdletBinding()]
param(
    [int] $Min5h = 10,
    [int] $MinWeek = 25,
    [ValidateSet('', 'claude', 'codex', 'agy')] [string] $Agent = '',
    [switch] $Json,
    [string] $ClaudeFixture = '',
    [string] $AgyUsageFixture = ''
)
$ErrorActionPreference = 'Stop'
$rows = New-Object System.Collections.Generic.List[object]
$plans = @{}
function Add-Row($agentName, $window, $remaining) { $rows.Add([pscustomobject]@{ agent = $agentName; window = $window; remaining = $remaining }) }

function ConvertFrom-LastJson([string] $Raw) {
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    try { return ($Raw.Trim() | ConvertFrom-Json -ErrorAction Stop) } catch { }
    $lines = @($Raw -split "`r?`n")
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $line = $lines[$i].Trim()
        if (!$line.StartsWith('{')) { continue }
        try { return ($line | ConvertFrom-Json -ErrorAction Stop) } catch { }
    }
    return $null
}

function Read-ProcessStdout([string] $FilePath, [string] $Arguments) {
    # Close stdin immediately so claude -p /usage does not wait 3s and print a stdin warning; works identically on 5.1 and 7.
    $info = New-Object Diagnostics.ProcessStartInfo $FilePath, $Arguments
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.UseShellExecute = $false
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($info)
    try {
        $p.StandardInput.Close()
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (!$p.WaitForExit(30000)) { try { $p.Kill() } catch { }; return '' }
        $outTask.Wait(5000) | Out-Null
        $errTask.Wait(1000) | Out-Null
        if ($p.ExitCode -ne 0) { return '' }
        return [string] $outTask.Result
    } finally { $p.Dispose() }
}

# Claude: headless /usage prints "Current session: N% used" and "Current week (all models): N% used".
if (!$Agent -or $Agent -eq 'claude') {
    try {
        $raw = if ($ClaudeFixture) { $ClaudeFixture } else {
            . (Join-Path $PSScriptRoot 'platform.ps1')
            $exe = Get-AaaAgentExe claude
            if (!$exe) { throw 'claude CLI not found' }
            Read-ProcessStdout $exe '-p /usage --output-format json'
        }
        $j = ConvertFrom-LastJson $raw
        $badJson = ($null -eq $j) -or ($j.PSObject.Properties['is_error'] -and $j.is_error -eq $true)
        if (!$badJson -and $j.result -match 'Current session:\s*(\d+)% used') { Add-Row 'claude' '5h' (100 - [int]$Matches[1]) } else { Add-Row 'claude' '5h' $null }
        if (!$badJson -and $j.result -match 'Current week \(all models\):\s*(\d+)% used') { Add-Row 'claude' 'week' (100 - [int]$Matches[1]) } else { Add-Row 'claude' 'week' $null }
    } catch { Add-Row 'claude' '5h' $null; Add-Row 'claude' 'week' $null }
    $plans['claude'] = 'unknown'
    if (!$ClaudeFixture) {
        try {
            $exe = Get-AaaAgentExe claude
            $a = ConvertFrom-LastJson (Read-ProcessStdout $exe 'auth status')
            if ($a -and !$a.loggedIn) { $plans['claude'] = 'logged-out' }
            elseif ($a -and $a.subscriptionType) { $plans['claude'] = [string]$a.subscriptionType }
            elseif ($a -and $a.authMethod) { $plans['claude'] = [string]$a.authMethod }
        } catch { }
    }
}

# Codex: tools/codex-quota.ps1 prints "5h <remaining> ..." and "week <remaining> ...".
if (!$Agent -or $Agent -eq 'codex') {
    try {
        $c = (& (Join-Path $PSScriptRoot 'codex-quota.ps1') -Json | Out-String) | ConvertFrom-Json   # in-process: the Codex sandbox cannot start MSIX pwsh
        $plans['codex'] = [string]$c.plan
        foreach ($w in '5h', 'week') { $hit = @($c.windows | Where-Object window -eq $w); if ($hit) { Add-Row 'codex' $w ([int]$hit[0].remaining) } else { Add-Row 'codex' $w $null } }
    } catch { Add-Row 'codex' '5h' $null; Add-Row 'codex' 'week' $null }
}

# Antigravity (agy): use exact fractions from "/usage --output-format json" (decimal Floor so 0.29*100 stays 29 and
# 0.096 floors to 9, matching dispatch.ps1's exact >= 0.10 / >= 0.25 guard). Do not fall back to rounded /quota text.
if (!$Agent -or $Agent -eq 'agy') {
    try {
        $raw = if ($AgyUsageFixture) { $AgyUsageFixture } else {
            $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            . (Join-Path $PSScriptRoot 'platform.ps1')
            $agyExe = Get-AaaAgentExe agy; if (!$agyExe) { $agyExe = 'agy' }   # Mac: ~/.local/bin is off PATH (2026-12-02)
            try { $global:LASTEXITCODE = 0; $txt = (& $agyExe -p '/usage' --output-format json 2>$null | Out-String); if ($LASTEXITCODE -ne 0) { '' } else { $txt } } finally { $ErrorActionPreference = $prevEap }
        }
        $j = ConvertFrom-LastJson $raw
        $badAgy = ($null -eq $j) -or ($j.PSObject.Properties['status'] -and $j.status -is [string] -and $j.status -ne 'SUCCESS')
        $b = if (!$badAgy) { ($j.command.data.groups | Where-Object name -eq 'Gemini Models').buckets } else { $null }
        $h5Frac = ($b | Where-Object window -eq '5h' | Select-Object -First 1).remaining_fraction
        $wkFrac = ($b | Where-Object window -eq 'weekly' | Select-Object -First 1).remaining_fraction
        $inv = [cultureinfo]::InvariantCulture
        Add-Row 'agy' '5h' $(if ($null -ne $h5Frac) { [int][decimal]::Floor([decimal]::Parse(([string]$h5Frac), $inv) * 100) } else { $null })
        Add-Row 'agy' 'week' $(if ($null -ne $wkFrac) { [int][decimal]::Floor([decimal]::Parse(([string]$wkFrac), $inv) * 100) } else { $null })
    } catch { Add-Row 'agy' '5h' $null; Add-Row 'agy' 'week' $null }
}

$out = @(foreach ($g in ($rows | Group-Object agent)) {
    $h = ($g.Group | Where-Object window -eq '5h').remaining
    $w = ($g.Group | Where-Object window -eq 'week').remaining
    $pl = if ($plans.ContainsKey($g.Name)) { $plans[$g.Name] } else { 'unknown' }
    [pscustomobject]@{ agent = $g.Name; plan = $pl; '5h' = $h; week = $w; usable = ($null -ne $h -and $null -ne $w -and $h -ge $Min5h -and $w -ge $MinWeek) }
})
if ($Json) {
    if ($Agent -and $out.Count -eq 1) { $out[0] | ConvertTo-Json -Compress }
    else { $out | ConvertTo-Json -Compress }
} else { $out | Format-Table -AutoSize }
