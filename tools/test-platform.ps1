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

    $env:AAA_PLATFORM = 'mac'
    # In-process: 5.1 mangles embedded quotes when it hands arguments to a child process.
    $n = (& (Join-Path $PSScriptRoot 'notify.ps1') -Title 'Say "hi"' -Message 'a\b' -Link '/tmp/x.html' -DryRun | Out-String).Trim()
    Check 'mac notify builds an osascript line with quotes escaped' ($n -eq 'display notification "a\\b (/tmp/x.html)" with title "Say \"hi\""')

    if ($PSVersionTable.PSVersion.Major -ge 7) {
        $out = @(& (Join-Path $PSScriptRoot 'schedule.ps1') -Install -DryRun)
        $xmlText = [string] ($out | Where-Object { $_ -is [string] } | Select-Object -First 1)
        $meta = $out | Where-Object { $_ -isnot [string] } | Select-Object -First 1
        Check 'mac schedule label' ($meta.Label -eq 'com.aaa.heartbeat')
        $doc = [xml] $xmlText
        $keys = @($doc.plist.dict.key)
        Check 'mac plist parses and has the launchd keys' ((@('Label', 'ProgramArguments', 'StartInterval', 'RunAtLoad', 'EnvironmentVariables') | Where-Object { $keys -notcontains $_ }).Count -eq 0)
        Check 'mac plist ticks every 30 min' ($xmlText -match '<key>StartInterval</key><integer>1800</integer>')
        Check 'mac plist runs heartbeat.ps1' ($xmlText -match 'heartbeat\.ps1</string>')
    } else { 'skip mac schedule dry-run on 5.1 (a Mac never runs 5.1)' }
} finally { $env:AAA_PLATFORM = $saved }

if ($fail) { "$fail failed"; exit 1 } else { 'all passed' }
