# Checks tools/platform.ps1 and the Mac branches of notify.ps1 / schedule.ps1. Keep ASCII (5.1 and 7).
#   pwsh -NoProfile -File tools/test-platform.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-platform.ps1
# On Windows the Mac branches are walked with RADAR_PLATFORM=mac and -DryRun: that proves the text they would hand to
# osascript / launchd, not that macOS accepts it. A real Mac run is still needed (CATALOG.md).
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'platform.ps1')
$fail = 0
function Check([string] $Name, [bool] $Ok) { if ($Ok) { "ok   $Name" } else { "FAIL $Name"; $script:fail++ } }


$saved = $env:RADAR_PLATFORM
try {
    $env:RADAR_PLATFORM = ''
    $native = Get-RadarPlatform
    Check 'native platform detected' ($native -in 'windows', 'mac', 'linux')
    $env:RADAR_PLATFORM = 'mac'
    Check 'RADAR_PLATFORM overrides detection' ((Get-RadarPlatform) -eq 'mac')
    $env:RADAR_PLATFORM = ''

    foreach ($a in 'claude', 'codex', 'agy') {
        $p = Get-RadarAgentExe $a
        Check "agent $a resolves to an existing file or null ($p)" ((!$p) -or (Test-Path -LiteralPath $p -PathType Leaf))
    }
    Check 'unknown agent is null' ($null -eq (Get-RadarAgentExe 'no-such-agent-xyz'))

    $lab = Join-Path ([IO.Path]::GetTempPath()) ('radar-platform-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Force (Join-Path $lab 'src/one')
    try {
        New-RadarDirLink (Join-Path $lab 'link') (Join-Path $lab 'src/one')
        $item = Get-Item -LiteralPath (Join-Path $lab 'link') -Force
        Check 'dir link round-trips through Get-RadarLinkTarget' ((Get-RadarLinkTarget $item) -eq [IO.Path]::GetFullPath((Join-Path $lab 'src/one')))
        Check 'plain directory has no link target' ($null -eq (Get-RadarLinkTarget (Get-Item -LiteralPath (Join-Path $lab 'src'))))
    } finally {
        $l = Join-Path $lab 'link'; if (Test-Path -LiteralPath $l) { [IO.Directory]::Delete($l) }
        Remove-Item -LiteralPath $lab -Recurse -Force
    }

    # notify.ps1 and schedule.ps1 (heartbeat) left this repo on 2026-12-17; their checks went with them.
} finally { $env:RADAR_PLATFORM = $saved }

if ($fail) { "$fail failed"; exit 1 } else { 'all passed' }
