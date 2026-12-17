# Run from the repository root (Windows PowerShell 5.1 or PowerShell 7). Generated 2026-11-27 by Codex following pstack
# create-formal-verification-skill (cursor/plugins @ b7b93c36); adopted after independent mutants (experiments/pstack-fv/RESULT.md).
[CmdletBinding()]
param([switch] $BreakArchiveCheck)

$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
# Scratch lives in the ignored repo .tmp/: the Codex sandbox cannot write the user TEMP.
$experiment = [IO.Path]::GetFullPath((Join-Path $repo '.tmp'))
[void] [IO.Directory]::CreateDirectory($experiment)
$source = Join-Path $repo 'tools/publish-report.ps1'
$labName = 'scratch-report-publication-' + [guid]::NewGuid().ToString('N')
$lab = Join-Path $experiment $labName
$desktopName = [regex]::Unescape('AI \u6280\u672F\u65E5\u62A5.html')
$date = '2026-11-27'
# 2026-12-17 ai-radar: reports live in ai-atlas daily/YYYY/MM/DD/report.html; a displaced desktop copy returns to its own
# day folder, or beside it as report-desktop-kept-<hash>.html when that folder already holds different bytes.
function Get-DayPath([string] $IssueDate) { 'atlas/daily/' + $IssueDate.Replace('-', '/') }
$candidatePath = "$(Get-DayPath $date)/report.html"
$desktopPath = "desktop/$desktopName"

function New-Report([string] $IssueDate, [string] $Revision) {
    [Text.Encoding]::UTF8.GetBytes(@"
<!doctype html>
<meta name="aaa-daily-report" content="$IssueDate">
<title>Issue $IssueDate</title>
<time datetime="$IssueDate">$IssueDate</time>
<p>$Revision</p>
"@)
}

function Get-Digest([byte[]] $Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Compare-FileSet([string] $Directory, [hashtable] $Expected) {
    foreach ($path in $Expected.Keys) {
        $fullPath = Join-Path $Directory $path
        if (![IO.File]::Exists($fullPath)) {
            "missing $path"
        } elseif ([Convert]::ToBase64String([IO.File]::ReadAllBytes($fullPath)) -cne
                  [Convert]::ToBase64String($Expected[$path])) {
            "wrong bytes in $path"
        }
    }
    foreach ($folder in 'atlas', 'desktop') {
        foreach ($file in [IO.Directory]::GetFiles((Join-Path $Directory $folder), '*', [IO.SearchOption]::AllDirectories)) {
            $path = $file.Substring($Directory.TrimEnd('\', '/').Length + 1).Replace('\', '/')
            if (!$Expected.ContainsKey($path)) { "unexpected file $path" }
        }
    }
}

[void] [IO.Directory]::CreateDirectory($lab)
$caseCount = 0
$failedCalls = 0
$slots = 'absent', 'previous-bytes', 'conflicting-bytes'
[byte[]] $candidate = New-Report $date 'candidate'
try {
    foreach ($relationship in 'empty-desktop', 'older', 'same-date-revision', 'identical', 'newer') {
        $oldDate = switch ($relationship) {
            'older' { '2026-11-26' }
            'newer' { '2026-11-28' }
            default { $date }
        }
        [byte[]] $previous = if ($relationship -eq 'identical') { $candidate } else { New-Report $oldDate 'previous desktop bytes' }
        [byte[]] $conflict = New-Report $oldDate 'different archived bytes'
        $primaryPath = "$(Get-DayPath $oldDate)/report.html"
        $alternatePath = "$(Get-DayPath $oldDate)/report-desktop-kept-$(Get-Digest $previous).html"
        $primarySlots = switch ($relationship) {
            'empty-desktop' { 'absent' }
            'same-date-revision' { 'conflicting-bytes' }
            'identical' { 'previous-bytes' }
            default { $slots }
        }
        $alternateSlots = if ($relationship -eq 'empty-desktop') { 'absent' } else { $slots }

        foreach ($primary in $primarySlots) {
            foreach ($alternate in $alternateSlots) {
                $caseCount++
                $case = Join-Path $lab "case-$caseCount"
                foreach ($folder in 'tools', 'atlas', 'desktop') {
                    [void] [IO.Directory]::CreateDirectory((Join-Path $case $folder))
                }
                $publisher = Join-Path $case 'tools/publish-report.ps1'
                [IO.File]::Copy($source, $publisher)
                [IO.File]::Copy((Join-Path $repo 'tools/atlas.ps1'), (Join-Path $case 'tools/atlas.ps1'))
                if ($BreakArchiveCheck) {
                    $guard = 'if ((Get-Sha256 $archive) -ne $oldHash) { throw ''Archive verification failed.'' }'
                    $code = [IO.File]::ReadAllText($publisher)
                    if ([regex]::Matches($code, [regex]::Escape($guard)).Count -ne 1) {
                        throw 'Mutation anchor changed. Locate the archive verification guard before repeating the mutation.'
                    }
                    [IO.File]::WriteAllText($publisher, $code.Replace($guard, '# Deliberately skip archive verification.'))
                }

                $initial = @{ $candidatePath = $candidate }
                if ($relationship -ne 'empty-desktop') { $initial[$desktopPath] = $previous }
                if ($primaryPath -ne $candidatePath -and $primary -ne 'absent') {
                    $initial[$primaryPath] = if ($primary -eq 'previous-bytes') { $previous } else { $conflict }
                }
                if ($alternate -ne 'absent') {
                    $initial[$alternatePath] = if ($alternate -eq 'previous-bytes') { $previous } else { $conflict }
                }
                foreach ($path in $initial.Keys) {
                    [void] [IO.Directory]::CreateDirectory((Split-Path (Join-Path $case $path) -Parent))
                    [IO.File]::WriteAllBytes((Join-Path $case $path), $initial[$path])
                }

                $expected = $initial.Clone()
                $expectedError = $null
                if ($relationship -eq 'newer') {
                    $expectedError = 'A newer issue is already on the desktop.'
                } elseif ($relationship -in 'older', 'same-date-revision') {
                    if ($primary -eq 'conflicting-bytes' -and $alternate -eq 'conflicting-bytes') {
                        $expectedError = 'Archive verification failed.'
                    } else {
                        $archivePath = if ($primary -eq 'conflicting-bytes') { $alternatePath } else { $primaryPath }
                        $expected[$archivePath] = $previous
                    }
                }
                if (!$expectedError) { $expected[$desktopPath] = $candidate }

                foreach ($attempt in 1, 2) {
                    $errorMessage = $null
                    $result = $null
                    try { $result = & $publisher -Date $date -DesktopPath (Join-Path $case 'desktop') -Atlas (Join-Path $case 'atlas') }
                    catch { $errorMessage = $_.Exception.Message }
                    $problems = @(Compare-FileSet $case $expected)
                    if ($errorMessage -cne $expectedError) {
                        $actual = if ($errorMessage) { $errorMessage } else { 'success' }
                        $wanted = if ($expectedError) { $expectedError } else { 'success' }
                        $problems += "expected [$wanted], got [$actual]"
                    } elseif (!$expectedError -and $result -cne (Join-Path $case $desktopPath)) {
                        $problems += 'wrong returned desktop path'
                    }
                    if ($problems.Count) {
                        $failedCalls++
                        Write-Output "FAIL $relationship, primary=$primary, alternate=$alternate, call=$attempt"
                        Write-Output "  $($problems -join ' | ')"
                    }
                }
            }
        }
    }
} finally {
    $resolvedLab = [IO.Path]::GetFullPath($lab)
    if ([IO.Path]::GetDirectoryName($resolvedLab) -ne $experiment -or
        [IO.Path]::GetFileName($resolvedLab) -cne $labName) {
        throw "Unexpected scratch path: $resolvedLab"
    }
    [IO.Directory]::Delete($resolvedLab, $true)
}

$variant = if ($BreakArchiveCheck) { 'archive-check removed' } else { 'unmodified' }
Write-Output "$variant publisher on PowerShell $($PSVersionTable.PSVersion): $caseCount states, $($caseCount * 2) calls, $failedCalls failed."
if ($failedCalls) { exit 1 }
