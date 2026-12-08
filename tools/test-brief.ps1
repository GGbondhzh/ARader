#Requires -Version 7
# Smoke test for tools/brief.ps1: runs offline (-NoQuota) on this repo and checks shape and size.
#   pwsh -NoProfile -File tools/test-brief.ps1
$ErrorActionPreference = 'Stop'
$out = @(& (Join-Path $PSScriptRoot 'brief.ps1') -NoQuota)
$text = $out -join "`n"
$bytes = [Text.Encoding]::UTF8.GetByteCount($text)
$checks = [ordered]@{
    'starts with git line'          = ($out[0] -like 'git: *')
    'has ledger line'               = [bool]($out | Where-Object { $_ -like 'ledger: *' })
    'prints the first NEXT section' = [bool]($out | Where-Object { $_ -like '## *' })
    'prints only one NEXT section'  = (@($out | Where-Object { $_ -like '## *' }).Count -eq 1)
    "under 1500 bytes ($bytes)"     = ($bytes -lt 1500)
}
$fail = 0
foreach ($k in $checks.Keys) { if ($checks[$k]) { "PASS $k" } else { "FAIL $k"; $fail++ } }
if ($fail) { exit 1 } else { 'all checks passed' }
