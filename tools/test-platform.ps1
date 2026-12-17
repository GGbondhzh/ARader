# Checks tools/platform.ps1 and the Mac branches of notify.ps1 / schedule.ps1. Keep ASCII (5.1 and 7).
#   pwsh -NoProfile -File tools/test-platform.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-platform.ps1
# On Windows the Mac branches are walked with AAA_PLATFORM=mac and -DryRun: that proves the text they would hand to
# osascript / launchd, not that macOS accepts it. A real Mac run is still needed (CATALOG.md).
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'platform.ps1')
$fail = 0
function Check([string] $Name, [bool] $Ok) { if ($Ok) { "ok   $Name" } else { "FAIL $Name"; $script:fail++ } }


$saved = $env:AAA_PLATFORM
try {
    $env:AAA_PLATFORM = ''
    $native = Get-AaaPlatform
    Check 'native platform detected' ($native -in 'windows', 'mac', 'linux')
    $env:AAA_PLATFORM = 'mac'
    Check 'AAA_PLATFORM overrides detection' ((Get-AaaPlatform) -eq 'mac')
    $env:AAA_PLATFORM = ''

    foreach ($a in 'claude', 'codex', 'agy') {
        $p = Get-AaaAgentExe $a
        Check "agent $a resolves to an existing file or null ($p)" ((!$p) -or (Test-Path -LiteralPath $p -PathType Leaf))
    }
    Check 'unknown agent is null' ($null -eq (Get-AaaAgentExe 'no-such-agent-xyz'))

    $lab = Join-Path ([IO.Path]::GetTempPath()) ('aaa-platform-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Force (Join-Path $lab 'src/one')
    try {
        New-AaaDirLink (Join-Path $lab 'link') (Join-Path $lab 'src/one')
        $item = Get-Item -LiteralPath (Join-Path $lab 'link') -Force
        Check 'dir link round-trips through Get-AaaLinkTarget' ((Get-AaaLinkTarget $item) -eq [IO.Path]::GetFullPath((Join-Path $lab 'src/one')))
        Check 'plain directory has no link target' ($null -eq (Get-AaaLinkTarget (Get-Item -LiteralPath (Join-Path $lab 'src'))))
    } finally {
        $l = Join-Path $lab 'link'; if (Test-Path -LiteralPath $l) { [IO.Directory]::Delete($l) }
        Remove-Item -LiteralPath $lab -Recurse -Force
    }

    # notify.ps1 and schedule.ps1 (heartbeat) stayed in the AAA archive on 2026-12-17; their checks went with them.
} finally { $env:AAA_PLATFORM = $saved }

if ($fail) { "$fail failed"; exit 1 } else { 'all passed' }
