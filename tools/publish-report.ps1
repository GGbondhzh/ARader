# Publish the dated project copy to the Windows desktop. Run with PowerShell 7.
[CmdletBinding()]
param(
    [string] $Date = ([TimeZoneInfo]::ConvertTimeBySystemTimeZoneId(
        [DateTimeOffset]::UtcNow, 'AUS Eastern Standard Time').ToString('yyyy-MM-dd')),
    [string] $DesktopPath = [Environment]::GetFolderPath('DesktopDirectory')
)

$ErrorActionPreference = 'Stop'
$null = [DateOnly]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
$reports = Join-Path (Split-Path $PSScriptRoot -Parent) 'reports'
$source = Join-Path $reports "$Date.html"
$desktop = (Get-Item -LiteralPath $DesktopPath).FullName
$latest = Join-Path $desktop 'AI 技术日报.html'
$marker = '<meta name="aaa-daily-report" content="(\d{4}-\d{2}-\d{2})">'

function Read-ReportDate([string] $Path) {
    $body = [IO.File]::ReadAllText($Path)
    $match = [regex]::Match($body, $marker)
    if (!$match.Success) { throw "Unrecognized report file: $Path" }
    return $match.Groups[1].Value
}

$lock = [Threading.Mutex]::new($false, 'Local\AAA-DailyReport-Publish')
$locked = $false
$temp = Join-Path $desktop ('.aaa-report-' + [guid]::NewGuid() + '.tmp')
try {
    try { $locked = $lock.WaitOne(15000) }
    catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another report is being published.' }
    [IO.File]::Copy($source, $temp)
    if ((Read-ReportDate $temp) -ne $Date) { throw 'Filename and issue date differ.' }
    if ([IO.File]::Exists($latest)) {
        $oldDate = Read-ReportDate $latest
        if ($oldDate -gt $Date) { throw 'A newer issue is already on the desktop.' }
        $oldHash = (Get-FileHash -LiteralPath $latest).Hash
        if ($oldHash -eq (Get-FileHash -LiteralPath $temp).Hash) { return $latest }
        $archive = Join-Path $reports "$oldDate.html"
        if ([IO.File]::Exists($archive) -and (Get-FileHash -LiteralPath $archive).Hash -ne $oldHash) {
            $archive = Join-Path $reports "$oldDate-桌面留存-$oldHash.html"
        }
        if (![IO.File]::Exists($archive)) { [IO.File]::Copy($latest, $archive) }
        if ((Get-FileHash -LiteralPath $archive).Hash -ne $oldHash) { throw 'Archive verification failed.' }
        [IO.File]::Move($temp, $latest, $true)
    } else {
        [IO.File]::Move($temp, $latest)
    }
    return $latest
} finally {
    try { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    finally {
        if ($locked) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}
