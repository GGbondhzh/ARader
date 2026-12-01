# Platform helpers shared by the tools so one code base runs on Windows and macOS. Keep ASCII (5.1 and 7).
# Dot-source it:  . (Join-Path $PSScriptRoot 'platform.ps1')
# Every Windows-vs-Mac difference goes here instead of into each script (2026-12-01, see experiments/cross-platform/RESULT.md).
#   Get-AaaPlatform          'windows' | 'mac' | 'linux'; $env:AAA_PLATFORM overrides it so tests can walk the Mac branches on Windows
#   Get-AaaAgentExe <name>   full path of the claude / codex / agy CLI, or $null
#   New-AaaDirLink / Get-AaaLinkTarget   junction on Windows, symbolic link elsewhere
# Mac branches were written without a Mac; first real Mac run 2026-12-01, results in CATALOG.md and experiments/cross-platform/RESULT.md.

function Get-AaaPlatform {
    if ($env:AAA_PLATFORM) { return $env:AAA_PLATFORM }
    if ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) { return 'windows' }
    if ($IsMacOS) { return 'mac' }
    return 'linux'
}

function Get-AaaAgentExe([string] $Name) {
    $os = Get-AaaPlatform
    $candidates = @()
    switch ($Name) {
        'claude' {
            # The native installer puts claude in ~/.local/bin, which is often not on PATH.
            if ($os -eq 'windows') { $candidates += Join-Path $HOME '.local\bin\claude.exe' }
            else { $candidates += Join-Path $HOME '.local/bin/claude' }
        }
        'codex' {
            if ($os -eq 'windows' -and $env:LOCALAPPDATA) {
                $hit = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\bin\*\codex.exe') -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($hit) { $candidates += $hit.FullName }
            } elseif ($os -eq 'mac') {
                # Official script (chatgpt.com/codex/install.sh) links ~/.local/bin/codex, not on launchd's PATH (2026-12-02).
                $candidates += Join-Path $HOME '.local/bin/codex'
                $candidates += '/Applications/Codex.app/Contents/Resources/codex'
            }
        }
        'agy' {
            # Official script (antigravity.google/cli/install.sh) installs ~/.local/bin/agy on macOS; brew uses PATH.
            # Only when PATH has none, so a test's fake agy on PATH still wins over the real one.
            if ($os -eq 'mac' -and !(Get-Command agy -CommandType Application -ErrorAction SilentlyContinue)) { $candidates += Join-Path $HOME '.local/bin/agy' }
        }
    }
    foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c } }
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function New-AaaDirLink([string] $Path, [string] $Target) {
    $type = if ((Get-AaaPlatform) -eq 'windows') { 'Junction' } else { 'SymbolicLink' }
    $null = New-Item -ItemType $type -Path $Path -Target $Target
}

# Target of a directory link we could have made (junction or symlink), as a full path without a trailing separator; else $null.
function Get-AaaLinkTarget($Item) {
    if (!$Item -or $Item.LinkType -notin 'Junction', 'SymbolicLink') { return $null }
    $t = [string] (@($Item.Target)[0])
    if (![IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path $Item.FullName -Parent) $t }
    return [IO.Path]::GetFullPath($t).TrimEnd('\', '/')
}
