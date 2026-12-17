# Platform helpers shared by the tools so one code base runs on Windows and macOS. Keep ASCII (5.1 and 7).
# Dot-source it:  . (Join-Path $PSScriptRoot 'platform.ps1')
# Every Windows-vs-Mac difference goes here instead of into each script (2026-12-01, see experiments/cross-platform/RESULT.md).
#   Get-RadarPlatform          'windows' | 'mac' | 'linux'; $env:RADAR_PLATFORM overrides it so tests can walk the Mac branches on Windows
#   Get-RadarAgentExe <name>   full path of the claude / codex / agy CLI, or $null
#   New-RadarDirLink / Get-RadarLinkTarget   junction on Windows, symbolic link elsewhere
#   Get-RadarAgyAccessToken    agy's OAuth access token from the OS credential store, or $null (never print or store it)
# Mac branches were written without a Mac; first real Mac run 2026-12-01, results in CATALOG.md and experiments/cross-platform/RESULT.md.

function Get-RadarPlatform {
    if ($env:RADAR_PLATFORM) { return $env:RADAR_PLATFORM }
    if ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) { return 'windows' }
    if ($IsMacOS) { return 'mac' }
    return 'linux'
}

function Get-RadarAgentExe([string] $Name) {
    $os = Get-RadarPlatform
    $candidates = @()
    # RADAR_CLAUDE_EXE / RADAR_CODEX_EXE / RADAR_AGY_EXE point at an exact file (tests use it for fakes that must win over ~/.local/bin).
    $override = [Environment]::GetEnvironmentVariable("RADAR_$($Name.ToUpperInvariant())_EXE")
    if ($override) { $candidates += $override }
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

function New-RadarDirLink([string] $Path, [string] $Target) {
    $type = if ((Get-RadarPlatform) -eq 'windows') { 'Junction' } else { 'SymbolicLink' }
    $null = New-Item -ItemType $type -Path $Path -Target $Target
}

# Target of a directory link we could have made (junction or symlink), as a full path without a trailing separator; else $null.
function Get-RadarLinkTarget($Item) {
    if (!$Item -or $Item.LinkType -notin 'Junction', 'SymbolicLink') { return $null }
    $t = [string] (@($Item.Target)[0])
    if (![IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path $Item.FullName -Parent) $t }
    return [IO.Path]::GetFullPath($t).TrimEnd('\', '/')
}

function Get-RadarAgyAccessToken {
    # agy keeps its Google OAuth token through go-keyring: service 'gemini', account 'antigravity', value
    # 'go-keyring-base64:<base64 JSON {token:{access_token,expiry,...}}>' (seen on the Mac 2026-12-04; the user agreed
    # to this read the same day). Returns the access token only while unexpired; agy itself refreshes it on its next
    # run. Windows (Credential Manager) is not implemented: returns $null so callers fall back.
    if ((Get-RadarPlatform) -ne 'mac') { return $null }
    try {
        $raw = (& security find-generic-password -s gemini -a antigravity -w 2>$null | Out-String).Trim()
        if ($raw -notmatch '^go-keyring-base64:(.+)$') { return $null }
        $j = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1])) | ConvertFrom-Json
        $t = $j.token
        if (!$t.access_token) { return $null }
        if ($t.expiry -and ([DateTimeOffset]::Parse([string]$t.expiry) -le [DateTimeOffset]::Now.AddMinutes(1))) { return $null }
        return [string]$t.access_token
    } catch { return $null }
}
