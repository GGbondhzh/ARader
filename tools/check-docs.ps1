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
foreach ($doc in $docs) {
    $name = Split-Path $doc -Leaf
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($doc)) {
        $n++
        foreach ($m in [regex]::Matches($line, '\]\(([^)#\s]+)[^)]*\)')) {
            $target = $m.Groups[1].Value
            if ($target -match '^[a-z]+:') { continue }
            if (!(Test-Path -LiteralPath (Join-Path $Root $target))) { $problems += "${name}:$n missing link target $target" }
        }
        foreach ($m in [regex]::Matches($line, '(?:\./)?(tools[/\\][\w-]+\.ps1)([^`|]*)')) {
            $script = Join-Path $Root $m.Groups[1].Value
            if (!(Test-Path -LiteralPath $script)) { $problems += "${name}:$n missing script $($m.Groups[1].Value)"; continue }
            # Only text inside a code span is a command; prose after the span is cut at the backtick.
            # Parsed as UTF-8 text: 5.1 misreads Chinese scripts without a BOM when it loads them itself.
            $ast = [Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText($script), [ref] $null, [ref] $null)
            $known = @(if ($ast.ParamBlock) { $ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath } })
            foreach ($p in [regex]::Matches($m.Groups[2].Value, '\s-([A-Za-z]+)')) {
                $given = $p.Groups[1].Value
                if (!@($known | Where-Object { $_ -like "$given*" })) { $problems += "${name}:$n $($m.Groups[1].Value) has no parameter -$given" }
            }
        }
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
foreach ($cap in @(@('USER.md', 1500), @('AGENTS.md', 8000))) {
    $file = Join-Path $Root $cap[0]
    if (!(Test-Path -LiteralPath $file)) { continue }
    $len = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8).Length
    if ($len -gt $cap[1]) { $problems += "$($cap[0]) has $len characters, cap is $($cap[1]): merge old entries or move detail out" }
}
if ($problems) { $problems; exit 1 }
'docs match the repository'
