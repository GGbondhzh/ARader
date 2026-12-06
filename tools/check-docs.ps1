# Finds drift between the working docs and the repository. Windows PowerShell 5.1 and 7 (keep ASCII).
#   ./tools/check-docs.ps1        prints problems and exits 1 when there are any
# Checks: relative links (broken links, link checker), tools/*.ps1 paths, parameters given to those scripts, programs registered by path.
# Does not see free-text claims such as "Node works here"; re-run those commands instead.
[CmdletBinding()]
param([string] $Root)
$ErrorActionPreference = 'Stop'
if (!$Root) { $Root = Split-Path $PSScriptRoot -Parent }
$problems = @()
$docs = @('AGENTS.md', 'USER.md', 'README.md','NEXT.md', 'METHOD.md', 'CATALOG.md', 'SOURCES.md', 'DEPENDENCIES.md' |
    ForEach-Object { Join-Path $Root $_ } | Where-Object { Test-Path -LiteralPath $_ })
$docsDir = Join-Path $Root 'docs'
if (Test-Path -LiteralPath $docsDir) {
    $docs += @(Get-ChildItem -LiteralPath $docsDir -Filter '*.md' -File | ForEach-Object { $_.FullName })
}
foreach ($doc in $docs) {
    $relDoc = $doc.Substring($Root.TrimEnd('\', '/').Length).TrimStart('\', '/').Replace('\', '/')
    $docDir = Split-Path $doc -Parent
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($doc)) {
        $n++
        foreach ($m in [regex]::Matches($line, '\]\(([^)#\s]+)[^)]*\)')) {
            $target = $m.Groups[1].Value
            if ($target -match '^[a-z]+:') { continue }
            $resolved = Join-Path $docDir $target
            if (!(Test-Path -LiteralPath $resolved)) { $problems += "${relDoc}:$n missing link target $target" }
        }
        foreach ($m in [regex]::Matches($line, '(?:\./)?(tools[/\\][\w-]+\.ps1)([^`|]*)')) {
            $script = Join-Path $Root $m.Groups[1].Value
            if (!(Test-Path -LiteralPath $script)) { $problems += "${relDoc}:$n missing script $($m.Groups[1].Value)"; continue }
            # Only text inside a code span is a command; prose after the span is cut at the backtick.
            # Parsed as UTF-8 text: 5.1 misreads Chinese scripts without a BOM when it loads them itself.
            $ast = [Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText($script), [ref] $null, [ref] $null)
            $known = @(if ($ast.ParamBlock) { $ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath } })
            foreach ($p in [regex]::Matches($m.Groups[2].Value, '\s-([A-Za-z]+)')) {
                $given = $p.Groups[1].Value
                if (!@($known | Where-Object { $_ -like "$given*" })) { $problems += "${relDoc}:$n $($m.Groups[1].Value) has no parameter -$given" }
            }
        }
    }
}
# Mechanical checks migrated from AGENTS.md (2026-12-06):
# 1. tools/*.ps1 without '#Requires -Version 7' on line 1 must be pure ASCII (PS 5.1 compatibility);
#    all tools/*.ps1 must avoid Chinese curly quotes (\u201C \u201D \u2018 \u2019) that terminate PowerShell strings.
$toolsDir = Join-Path $Root 'tools'
if (Test-Path -LiteralPath $toolsDir) {
    foreach ($ps1 in Get-ChildItem -LiteralPath $toolsDir -Filter '*.ps1' -File) {
        $text = [IO.File]::ReadAllText($ps1.FullName, [Text.Encoding]::UTF8)
        $firstLine = ($text -split "`r?`n", 2)[0]
        if ($firstLine -notmatch '^\s*#Requires\s+-Version\s+7\b' -and $text -match '[^\x00-\x7F]') {
            $problems += "tools/$($ps1.Name) contains non-ASCII without '#Requires -Version 7' on line 1"
        }
        if ($text -match '[\u201C\u201D\u2018\u2019]') {
            $problems += "tools/$($ps1.Name) contains curly quote characters that break PowerShell strings"
        }
    }
}
# 2. Every skill folder under .agents/skills/ must have SKILL.md.
$skillsDir = Join-Path $Root '.agents/skills'
if (Test-Path -LiteralPath $skillsDir) {
    foreach ($sd in Get-ChildItem -LiteralPath $skillsDir -Directory) {
        if (!(Test-Path -LiteralPath (Join-Path $sd.FullName 'SKILL.md'))) {
            $problems += ".agents/skills/$($sd.Name) is missing SKILL.md"
        }
    }
}
# 3. Start-up files are shared by both machines through a public repo: an @import must be relative. 2026-12-06 an
#    edit turned '@USER.md' into '@/Users/<name>/AAA/USER.md', which breaks on Windows and leaks the local user name.
foreach ($sf in 'AGENTS.md', 'USER.md') {
    $file = Join-Path $Root $sf
    if (!(Test-Path -LiteralPath $file)) { continue }
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        $n++
        if ($line -match '(^|\s)@(/|~|[A-Za-z]:[\\/])') { $problems += "${sf}:$n absolute @import: use a path relative to the repo" }
    }
}
$deps = Join-Path $Root 'DEPENDENCIES.md'
# DEPENDENCIES.md lists Windows program paths (%LOCALAPPDATA%\...\x.exe); check them only on Windows (2026-12-01).
if ((Test-Path -LiteralPath $deps) -and ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows)) {
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($deps)) {
        $n++
        $m = [regex]::Match($line, '^\|[^|]+\|[^|]*`([^`]*\\[^`]+\.exe)`')
        if ($m.Success -and !(Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($m.Groups[1].Value)))) {
            $problems += "DEPENDENCIES.md:$n program not found $($m.Groups[1].Value)"
        }
    }
}
# Start-up files every agent loads: hard caps keep them cheap (Hermes-style). Over a cap, merge or move detail into a
# file read on demand; do not raise the cap. 2026-11-29: AGENTS.md + 3 skill blurbs cost 6,810 input tokens in a fresh
# Claude session (46,482 vs 39,672 in an empty folder); Chinese runs about one token per character.
foreach ($cap in @(@('USER.md', 1500), @('AGENTS.md', 4200))) {
    $file = Join-Path $Root $cap[0]
    if (!(Test-Path -LiteralPath $file)) { continue }
    $len = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8).Length
    if ($len -gt $cap[1]) { $problems += "$($cap[0]) has $len characters, cap is $($cap[1]): merge old entries or move detail out" }
}
if ($problems) { $problems; exit 1 }
'docs match the repository'
