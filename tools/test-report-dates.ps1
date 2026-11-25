# Exercise the real publisher against disposable desktop folders.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$fixture = [IO.File]::ReadAllText((Join-Path $repo 'reports/2026-11-24.html'))
$sample = $fixture.Replace('2026-11-24', '2026-11-25').Replace('11 月 24 日', '11 月 25 日')
$cases = [ordered]@{
    valid = $sample
    staleTitle = $sample.Replace('25 日</title>', '24 日</title>')
    staleVisibleDate = $sample.Replace('25 日 · 悉尼</time>', '24 日 · 悉尼</time>')
    staleTimeAttribute = $sample.Replace('datetime="2026-11-25"', 'datetime="2026-11-24"')
}
$lab = [IO.Directory]::CreateTempSubdirectory('aaa-date-check-').FullName
$reports = [IO.Directory]::CreateDirectory((Join-Path $lab 'reports')).FullName
$toolsDir = [IO.Directory]::CreateDirectory((Join-Path $lab 'tools')).FullName
$publisher = Join-Path $toolsDir 'publish-report.ps1'
[IO.File]::Copy((Join-Path $PSScriptRoot 'publish-report.ps1'), $publisher)
$failures = @()
foreach ($case in $cases.GetEnumerator()) {
    if ($case.Key -ne 'valid' -and $case.Value -ceq $sample) { throw "Invalid test fixture: $($case.Key)" }
    $desktop = [IO.Directory]::CreateDirectory((Join-Path $lab $case.Key)).FullName
    $latest = Join-Path $desktop 'AI 技术日报.html'
    [IO.File]::WriteAllText($latest, $fixture)
    [IO.File]::WriteAllText((Join-Path $reports '2026-11-25.html'), $case.Value)
    $published = $true
    try { $null = & $publisher -Date '2026-11-25' -DesktopPath $desktop }
    catch { $published = $false; Write-Verbose $_.Exception.Message }
    $valid = $case.Key -eq 'valid'
    $expected = if ($valid) { $sample } else { $fixture }
    $passed = ($published -eq $valid) -and ([IO.File]::ReadAllText($latest) -ceq $expected)
    [pscustomobject]@{ Case = $case.Key; Published = $published; Passed = $passed }
    if (!$passed) { $failures += $case.Key }
}
if ($failures.Count) { throw "Unexpected publication outcome: $($failures -join ', ')" }
