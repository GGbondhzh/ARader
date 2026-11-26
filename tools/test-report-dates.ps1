# Exercise the real publisher against disposable desktop folders.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$fixture = [IO.File]::ReadAllText((Join-Path $repo 'reports/2026-11-24.html'))
$sample = $fixture.Replace('2026-11-24', '2026-11-25').Replace([regex]::Unescape('11 \u6708 24 \u65E5'), [regex]::Unescape('11 \u6708 25 \u65E5'))
$cases = [ordered]@{
    valid = $sample
    staleTitle = $sample.Replace([regex]::Unescape('25 \u65E5</title>'), [regex]::Unescape('24 \u65E5</title>'))
    staleVisibleDate = $sample.Replace([regex]::Unescape('25 \u65E5 \u00B7 \u6089\u5C3C</time>'), [regex]::Unescape('24 \u65E5 \u00B7 \u6089\u5C3C</time>'))
    staleTimeAttribute = $sample.Replace('datetime="2026-11-25"', 'datetime="2026-11-24"')
}
$lab = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('aaa-date-check-' + [guid]::NewGuid().ToString('N')))).FullName  # CreateTempSubdirectory needs .NET 7; 5.1 runs on .NET Framework
$reports = [IO.Directory]::CreateDirectory((Join-Path $lab 'reports')).FullName
$toolsDir = [IO.Directory]::CreateDirectory((Join-Path $lab 'tools')).FullName
$publisher = Join-Path $toolsDir 'publish-report.ps1'
[IO.File]::Copy((Join-Path $PSScriptRoot 'publish-report.ps1'), $publisher)
$failures = @()
foreach ($case in $cases.GetEnumerator()) {
    if ($case.Key -ne 'valid' -and $case.Value -ceq $sample) { throw "Invalid test fixture: $($case.Key)" }
    $desktop = [IO.Directory]::CreateDirectory((Join-Path $lab $case.Key)).FullName
    $latest = Join-Path $desktop ([regex]::Unescape('AI \u6280\u672F\u65E5\u62A5.html'))
    [IO.File]::WriteAllText($latest, $fixture)
    [IO.File]::WriteAllText((Join-Path $reports '2026-11-25.html'), $case.Value)
    $published = $true; $why = ''
    try { $null = & $publisher -Date '2026-11-25' -DesktopPath $desktop }
    catch { $published = $false; $why = $_.Exception.Message; Write-Verbose $why }
    $valid = $case.Key -eq 'valid'
    $expected = if ($valid) { $sample } else { $fixture }
    # A stale case must be refused by the date check itself, not by an unrelated error (2026-11-27: on 5.1 a missing
    # [DateOnly] type made every case "refuse", so stale cases passed falsely).
    $rightReason = $valid -or $why -match 'issue date'
    $passed = ($published -eq $valid) -and $rightReason -and ([IO.File]::ReadAllText($latest) -ceq $expected)
    [pscustomobject]@{ Case = $case.Key; Published = $published; Passed = $passed; Reason = $why }
    if (!$passed) { $failures += "$($case.Key) [$why]" }
}
if ($failures.Count) { throw "Unexpected publication outcome: $($failures -join ', ')" }
