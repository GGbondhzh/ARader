# Remaining plan quota for every local agent CLI, in one table. Reads limits only; spends no quota, starts no turn.
#   ./tools/quota.ps1                      table: agent, window, remaining %, usable
#   ./tools/quota.ps1 -Json                same rows as JSON (for scripts)
# "usable" = 5h remaining >= -Min5h and week remaining >= -MinWeek (defaults 10 / 25, the free-experiment lines in
# METHOD.md). An agent whose quota cannot be read is not usable. Keep this file ASCII (Windows PowerShell 5.1 and 7).
[CmdletBinding()]
param([int] $Min5h = 10, [int] $MinWeek = 25, [switch] $Json)
$ErrorActionPreference = 'Stop'
$rows = New-Object System.Collections.Generic.List[object]
function Add-Row($agent, $window, $remaining) { $rows.Add([pscustomobject]@{ agent = $agent; window = $window; remaining = $remaining }) }

# Claude: headless /usage prints "Current session: N% used" and "Current week (all models): N% used".
try {
    $exe = Join-Path $HOME '.local\bin\claude.exe'
    $j = (& $exe -p '/usage' --output-format json 2>$null | Out-String) | ConvertFrom-Json   # argument, not stdin: 5.1 pipes a BOM
    if ($j.result -match 'Current session:\s*(\d+)% used') { Add-Row 'claude' '5h' (100 - [int]$Matches[1]) } else { Add-Row 'claude' '5h' $null }
    if ($j.result -match 'Current week \(all models\):\s*(\d+)% used') { Add-Row 'claude' 'week' (100 - [int]$Matches[1]) } else { Add-Row 'claude' 'week' $null }
} catch { Add-Row 'claude' '5h' $null; Add-Row 'claude' 'week' $null }

# Codex: tools/codex-quota.ps1 prints "5h <remaining> ..." and "week <remaining> ...".
try {
    $t = & (Join-Path $PSScriptRoot 'codex-quota.ps1') | Out-String   # in-process: the Codex sandbox cannot start MSIX pwsh
    foreach ($w in '5h', 'week') { if ($t -match "(?m)^$w\s+(\d+)") { Add-Row 'codex' $w ([int]$Matches[1]) } else { Add-Row 'codex' $w $null } }
} catch { Add-Row 'codex' '5h' $null; Add-Row 'codex' 'week' $null }

# Antigravity (agy): "/quota" prints tab-separated "Gemini Models<TAB>Five Hour Limit Remaining<TAB>N%<TAB>reset".
try {
    $q = & agy -p '/quota' 2>$null
    $five = $q | Where-Object { $_ -match '^Gemini Models\tFive Hour' } | Select-Object -First 1
    $week = $q | Where-Object { $_ -match '^Gemini Models\tWeekly' } | Select-Object -First 1
    Add-Row 'agy' '5h' $(if ($five -match '\t(\d+)%') { [int]$Matches[1] } else { $null })
    Add-Row 'agy' 'week' $(if ($week -match '\t(\d+)%') { [int]$Matches[1] } else { $null })
} catch { Add-Row 'agy' '5h' $null; Add-Row 'agy' 'week' $null }

$out = foreach ($g in ($rows | Group-Object agent)) {
    $h = ($g.Group | Where-Object window -eq '5h').remaining
    $w = ($g.Group | Where-Object window -eq 'week').remaining
    [pscustomobject]@{ agent = $g.Name; '5h' = $h; week = $w; usable = ($null -ne $h -and $null -ne $w -and $h -ge $Min5h -and $w -ge $MinWeek) }
}
if ($Json) { $out | ConvertTo-Json -Compress } else { $out | Format-Table -AutoSize }
