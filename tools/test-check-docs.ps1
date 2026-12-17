$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("aaa-d-" + [guid]::NewGuid())
$repo = Split-Path $PSScriptRoot -Parent
$script:fail = 0
function Check($Name, [bool] $Ok) { "$(if ($Ok) { 'PASS' } else { $script:fail++; 'FAIL' }) $Name" }
function Reset-Copy {
    if (Test-Path $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    $null = New-Item -ItemType Directory $root
    Copy-Item (Join-Path $repo '*.md') $root
    # tools/: only files Git knows (tracked + untracked-not-ignored). A recursive copy pulled ignored model caches
    # (tools/image 139 GB on the Windows box) into %TEMP% on every Reset-Copy (2026-12-08).
    foreach ($f in @(git -C $repo ls-files --cached --others --exclude-standard -- 'tools')) {
        $src = Join-Path $repo $f
        if (!(Test-Path -LiteralPath $src -PathType Leaf)) { continue }
        $dest = Join-Path $root $f
        $null = New-Item -ItemType Directory -Force (Split-Path $dest)
        Copy-Item -LiteralPath $src $dest
    }
    # Docs link into experiments/ and .agents/: copy their tracked Markdown too (whole folders hold GBs of venvs).
    # Without this the 'current docs are clean' check failed on every run since docs first linked experiments/.
    foreach ($f in @(git -C $repo ls-files -- 'experiments/*.md' '.agents/*.md' 'docs/*.md' '.claude/skills/*.md')) {
        $dest = Join-Path $root $f
        $null = New-Item -ItemType Directory -Force (Split-Path $dest)
        Copy-Item -LiteralPath (Join-Path $repo $f) $dest
    }
    # Also copy untracked docs/ and .claude/skills/ markdown during pre-commit runs
    foreach ($sub in 'docs', '.claude/skills') {
        $srcSub = Join-Path $repo $sub
        if (Test-Path -LiteralPath $srcSub) {
            foreach ($f in Get-ChildItem -LiteralPath $srcSub -Filter '*.md' -Recurse -File) {
                $rel = $f.FullName.Substring($repo.TrimEnd('\', '/').Length).TrimStart('\', '/')
                $dest = Join-Path $root $rel
                $null = New-Item -ItemType Directory -Force (Split-Path $dest)
                Copy-Item -LiteralPath $f.FullName $dest
            }
        }
    }
}
function Run { $out = & (Join-Path $PSScriptRoot 'check-docs.ps1') -Root $root; $out -join "`n" }
function Edit($File, $Old, $New) {
    $p = Join-Path $root $File; $t = [IO.File]::ReadAllText($p)
    if (!$t.Contains($Old)) { throw "anchor missing in ${File}: $Old" }
    [IO.File]::WriteAllText($p, $t.Replace($Old, $New))
}
try {
    Reset-Copy; Check 'current docs are clean' ((Run) -eq 'docs match the repository')
    Reset-Copy; Edit AGENTS.md '(NEXT.md)' '(NEX.md)'; Check 'broken link found' ((Run) -match 'missing link target NEX.md')
    Reset-Copy; Remove-Item "$root/tools/discover.ps1"; Check 'removed script found' ((Run) -match 'missing script tools/discover.ps1')
    Reset-Copy; Edit AGENTS.md 'run-daily.ps1 -Stage sample' 'run-daily.ps1 -Phase sample'; Check 'renamed parameter found' ((Run) -match 'no parameter -Phase')
    if ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) {   # program paths are Windows-only, skipped elsewhere
        Reset-Copy; Edit DEPENDENCIES.md 'pwsh.exe' 'gone-pwsh.exe'; Check 'missing program found' ((Run) -match 'program not found')
    }
    Reset-Copy; Add-Content -LiteralPath "$root/AGENTS.md" -Value ('x' * 4300) -Encoding UTF8; Check 'oversized AGENTS.md found' ((Run) -match 'AGENTS.md has \d+ characters')
    Reset-Copy; [IO.File]::WriteAllText("$root/tools/bad-ascii.ps1", "# test`nWrite-Output 'hi' # $([char]0x4E2D)", [Text.Encoding]::UTF8); Check 'non-ASCII in 5.1 script found' ((Run) -match 'tools/bad-ascii.ps1 contains non-ASCII')
    Reset-Copy; [IO.File]::WriteAllText("$root/tools/bad-quote.ps1", "#Requires -Version 7`nWrite-Output $([char]0x201C)hi$([char]0x201D)", [Text.Encoding]::UTF8); Check 'curly quote in ps1 found' ((Run) -match 'tools/bad-quote.ps1 contains curly quote')
    Reset-Copy; Add-Content -LiteralPath "$root/AGENTS.md" -Value '@/Users/someone/ai-radar/NEXT.md' -Encoding UTF8; Check 'absolute @import found' ((Run) -match 'AGENTS.md:\d+ absolute @import')
    Reset-Copy; Add-Content -LiteralPath "$root/docs/daily-report.md" -Value '[x](../MISSING.md)' -Encoding UTF8; Check 'broken link in docs/ found' ((Run) -match 'docs/daily-report.md:\d+ missing link target')
} finally { if (Test-Path $root) { Remove-Item -LiteralPath $root -Recurse -Force } }
if ($script:fail) { throw "$script:fail failed" }
