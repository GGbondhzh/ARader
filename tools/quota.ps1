# Remaining plan quota for every local agent CLI, in one table. Reads limits only; spends no quota, starts no turn.
#   ./tools/quota.ps1                      table: agent, plan, subscribed, 5h / week remaining %, usable, why
# Plan first (2026-12-04 user rule: only dispatch to agents whose paid plan is still active). plan: claude from
# `claude auth status` (subscriptionType), codex from the rate-limit reply (planType), agy has no plan field anywhere
# it exposes (2026-12-03), so it is inferred from the windows: a Gemini 5h bucket -> 'paid-5h-window', weekly only ->
# 'free' (the free tier has no 5h window), no Gemini group -> 'unknown'; then, when agy's OAuth token is readable
# (Mac keychain), loadCodeAssist paidTier.id overrides that guess (g1-pro-tier, g1-ultra-tier; free-tier -> 'free').
# -NoAgyTier skips that network call. subscribed: False for free / logged-out / API-key (pay per token) plans, True
# for a named paid plan, $null when the plan cannot be read. An agent with subscribed False is not
# usable and its quota is not queried (claude) or not trusted (codex free has only a 30-day window anyway).
#   ./tools/quota.ps1 -Json                same rows as JSON (for scripts)
#   ./tools/quota.ps1 -Agent claude -Json  query only one agent (used by tools/dispatch.ps1)
# "usable" = subscribed is not False and 5h remaining >= -Min5h and week remaining >= -MinWeek (defaults 10 / 25, the free-experiment lines in
# METHOD.md). An agent whose quota cannot be read is not usable. Keep this file ASCII (Windows PowerShell 5.1 and 7).
[CmdletBinding()]
param(
    [int] $Min5h = 10,
    [int] $MinWeek = 25,
    [ValidateSet('', 'claude', 'codex', 'agy')] [string] $Agent = '',
    [switch] $Json,
    [string] $ClaudeFixture = '',
    [string] $ClaudeAuthFixture = '',
    [string] $CodexFixture = '',
    [string] $AgyUsageFixture = '',
    [string] $AgyTierFixture = '',
    [switch] $NoAgyTier
)
$ErrorActionPreference = 'Stop'
$rows = New-Object System.Collections.Generic.List[object]
$plans = @{}
# Plans that mean no active paid subscription. Anything else non-empty and not 'unknown' counts as paid.
$freePlans = @('free', 'logged-out', 'none', 'guest', 'apikey', 'api_key', 'console', 'anthropic_api_key')
function Test-Subscribed([string] $Plan) {
    if ([string]::IsNullOrWhiteSpace($Plan) -or $Plan -eq 'unknown') { return $null }
    return -not ($freePlans -contains $Plan.ToLowerInvariant())
}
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

# Claude: plan from `claude auth status` first; then headless /usage prints "Current session: N% used" and
# "Current week (all models): N% used". Skip /usage when the plan is known to be unpaid.
if (!$Agent -or $Agent -eq 'claude') {
    $plans['claude'] = 'unknown'
    if ($ClaudeAuthFixture -or !$ClaudeFixture) {
        try {
            $authRaw = if ($ClaudeAuthFixture) { $ClaudeAuthFixture } else {
                . (Join-Path $PSScriptRoot 'platform.ps1')
                $exe = Get-RadarAgentExe claude
                Read-ProcessStdout $exe 'auth status'
            }
            $a = ConvertFrom-LastJson $authRaw
            if ($a -and !$a.loggedIn) { $plans['claude'] = 'logged-out' }
            elseif ($a -and $a.subscriptionType) { $plans['claude'] = [string]$a.subscriptionType }
            elseif ($a -and $a.authMethod -and $a.authMethod -ne 'claude.ai') { $plans['claude'] = 'apikey' }
        } catch { }
    }
    if ((Test-Subscribed $plans['claude']) -eq $false) { Add-Row 'claude' '5h' $null; Add-Row 'claude' 'week' $null }
    else {
        try {
            $raw = if ($ClaudeFixture) { $ClaudeFixture } else {
                . (Join-Path $PSScriptRoot 'platform.ps1')
                $exe = Get-RadarAgentExe claude
                if (!$exe) { throw 'claude CLI not found' }
                Read-ProcessStdout $exe '-p /usage --output-format json'
            }
            $j = ConvertFrom-LastJson $raw
            $badJson = ($null -eq $j) -or ($j.PSObject.Properties['is_error'] -and $j.is_error -eq $true)
            if (!$badJson -and $j.result -match 'Current session:\s*(\d+)% used') { Add-Row 'claude' '5h' (100 - [int]$Matches[1]) } else { Add-Row 'claude' '5h' $null }
            if (!$badJson -and $j.result -match 'Current week \(all models\):\s*(\d+)% used') { Add-Row 'claude' 'week' (100 - [int]$Matches[1]) } else { Add-Row 'claude' 'week' $null }
        } catch { Add-Row 'claude' '5h' $null; Add-Row 'claude' 'week' $null }
    }
}

# Codex: tools/codex-quota.ps1 prints "5h <remaining> ..." and "week <remaining> ...".
if (!$Agent -or $Agent -eq 'codex') {
    try {
        $cRaw = if ($CodexFixture) { $CodexFixture } else { (& (Join-Path $PSScriptRoot 'codex-quota.ps1') -Json | Out-String) }   # in-process: the Codex sandbox cannot start MSIX pwsh
        $c = $cRaw | ConvertFrom-Json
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
            $agyExe = Get-RadarAgentExe agy; if (!$agyExe) { $agyExe = 'agy' }   # Mac: ~/.local/bin is off PATH (2026-12-02)
            # agy's eligibility check sometimes fails with a network EOF (2026-12-04, 2 of 9 parallel reads): try 3 times,
            # 2 s apart, so one blip does not make agy look unusable to tools/heartbeat.ps1.
            try {
                $txt = ''
                for ($try = 1; $try -le 3; $try++) {
                    if ($try -gt 1) { Start-Sleep -Seconds 2 }
                    $global:LASTEXITCODE = 0
                    $t = (& $agyExe -p '/usage' --output-format json 2>$null | Out-String)
                    # Exit 0 is not enough: a .cmd shim can report 0 while printing {"status":"ERROR"} (2026-12-08, Windows).
                    if ($LASTEXITCODE -eq 0 -and $t.Trim()) {
                        $jt = ConvertFrom-LastJson $t
                        if ($jt -and !($jt.PSObject.Properties['status'] -and $jt.status -is [string] -and $jt.status -ne 'SUCCESS')) { $txt = $t; break }
                    }
                }
                $txt
            } finally { $ErrorActionPreference = $prevEap }
        }
        $j = ConvertFrom-LastJson $raw
        $badAgy = ($null -eq $j) -or ($j.PSObject.Properties['status'] -and $j.status -is [string] -and $j.status -ne 'SUCCESS')
        $b = if (!$badAgy) { ($j.command.data.groups | Where-Object name -eq 'Gemini Models').buckets } else { $null }
        $h5Frac = ($b | Where-Object window -eq '5h' | Select-Object -First 1).remaining_fraction
        $wkFrac = ($b | Where-Object window -eq 'weekly' | Select-Object -First 1).remaining_fraction
        # Plan proxy (2026-12-04, community captures of retrieveUserQuota, e.g. github.com/TopiCsarno/yapcap/issues/34):
        # paid Google AI plans get a Gemini 5h + weekly bucket, the free 'Antigravity Starter Quota' is weekly only.
        # No Gemini group at all (seen once on Ultra) or unreadable JSON -> plan stays unknown, not free.
        if ($null -ne $wkFrac -and $null -ne $h5Frac) { $plans['agy'] = 'paid-5h-window' }
        elseif ($null -ne $wkFrac) { $plans['agy'] = 'free' }
        # Authoritative check (2026-12-04, user agreed to using agy's token): loadCodeAssist paidTier.id, e.g.
        # g1-pro-tier / g1-ultra-tier / free-tier. currentTier is always free-tier on personal accounts, so it is ignored.
        # Any failure (no token, expired, network) keeps the window-based guess above.
        if (!$NoAgyTier) {
            $tierRaw = $AgyTierFixture
            if (!$tierRaw -and !$AgyUsageFixture) {
                . (Join-Path $PSScriptRoot 'platform.ps1')
                $tok = Get-RadarAgyAccessToken
                if ($tok) {
                    # curl, not Invoke-WebRequest: through the Mac's local proxy pwsh/python TLS handshakes to cloudcode-pa
                    # failed about 3 times in 4 while curl passed 6/6 (2026-12-04). The header goes in on stdin (-H @-)
                    # so the token never shows in the process list. The User-Agent must start with 'antigravity': with curl's
                    # own UA the reply drops currentTier/paidTier entirely (tested 2026-12-04, 4 UAs x 2 bodies).
                    $curl = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                    for ($try = 0; $curl -and $try -lt 2 -and !$tierRaw; $try++) {
                        try {
                            $out = ("Authorization: Bearer $tok" | & $curl.Source -s -f --max-time 20 -A 'antigravity/cli' -X POST -H '@-' -H 'Content-Type: application/json' -d '{}' 'https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist' 2>$null | Out-String)
                            if ($LASTEXITCODE -eq 0 -and $out -match '"paidTier"') { $tierRaw = $out }
                        } catch { }
                    }
                    $tok = $null
                }
            }
            if ($tierRaw) {
                try {
                    $paid = [string](($tierRaw | ConvertFrom-Json).paidTier.id)
                    if ($paid -eq 'free-tier') { $plans['agy'] = 'free' } elseif ($paid) { $plans['agy'] = $paid }
                } catch { }
            }
        }
        $inv = [cultureinfo]::InvariantCulture
        Add-Row 'agy' '5h' $(if ($null -ne $h5Frac) { [int][decimal]::Floor([decimal]::Parse(([string]$h5Frac), $inv) * 100) } else { $null })
        Add-Row 'agy' 'week' $(if ($null -ne $wkFrac) { [int][decimal]::Floor([decimal]::Parse(([string]$wkFrac), $inv) * 100) } else { $null })
    } catch { Add-Row 'agy' '5h' $null; Add-Row 'agy' 'week' $null }
}

$out = @(foreach ($g in ($rows | Group-Object agent)) {
    $h = ($g.Group | Where-Object window -eq '5h').remaining
    $w = ($g.Group | Where-Object window -eq 'week').remaining
    $pl = if ($plans.ContainsKey($g.Name)) { $plans[$g.Name] } else { 'unknown' }
    $sub = Test-Subscribed $pl
    $why = if ($sub -eq $false) { 'no-plan' } elseif ($null -eq $h -or $null -eq $w) { 'unreadable' } elseif ($h -lt $Min5h) { '5h-low' } elseif ($w -lt $MinWeek) { 'week-low' } else { 'ok' }
    [pscustomobject]@{ agent = $g.Name; plan = $pl; subscribed = $sub; '5h' = $h; week = $w; usable = ($why -eq 'ok'); why = $why }
})
if ($Json) {
    if ($Agent -and $out.Count -eq 1) { $out[0] | ConvertTo-Json -Compress }
    else { $out | ConvertTo-Json -Compress }
} else { $out | Format-Table -AutoSize }
