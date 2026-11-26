# Publish the dated project copy to the Windows desktop. Run with PowerShell 7.
[CmdletBinding()]
param(
    [string] $Date = ([TimeZoneInfo]::ConvertTimeBySystemTimeZoneId(
        [DateTimeOffset]::UtcNow, 'AUS Eastern Standard Time').ToString('yyyy-MM-dd')),
    [string] $DesktopPath = [Environment]::GetFolderPath('DesktopDirectory')
)

$ErrorActionPreference = 'Stop'
$issue = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)  # DateOnly needs .NET 6; keep 5.1 working
$reports = Join-Path (Split-Path $PSScriptRoot -Parent) 'reports'
$source = Join-Path $reports "$Date.html"
$desktop = (Get-Item -LiteralPath $DesktopPath).FullName
$latest = Join-Path $desktop ([regex]::Unescape('AI \u6280\u672F\u65E5\u62A5.html'))
$marker = '<meta name="aaa-daily-report" content="(\d{4}-\d{2}-\d{2})">'

# .NET hashing instead of Get-FileHash: in the Codex sandbox Windows PowerShell 5.1 cannot load the Utility module
# function (2026-11-27). Same uppercase hex as Get-FileHash, so archived "-<hash>" names stay comparable.
function Get-Sha256([string] $Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try { ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '') } finally { $stream.Dispose(); $sha.Dispose() }
}
function Read-ReportDate([string] $Path) {
    $body = [IO.File]::ReadAllText($Path)
    $match = [regex]::Match($body, $marker)
    if (!$match.Success) { throw "Unrecognized report file: $Path" }
    return $match.Groups[1].Value
}

function Assert-DisplayedIssue([string] $Path, [datetime] $IssueDate) {
    $html = [IO.File]::ReadAllText($Path)
    $iso = $IssueDate.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $chinese = "$($IssueDate.Year)\s*\u5E74\s*0?$($IssueDate.Month)\s*\u6708\s*0?$($IssueDate.Day)\s*\u65E5"
    $expected = "(?<!\d)(?:$iso|$chinese)(?!\d)"
    $title = [regex]::Match($html, '(?is)<title\b[^>]*>(.*?)</title>').Groups[1].Value
    $time = [regex]::Match($html, "(?is)<time\b[^>]*?\sdatetime\s*=\s*[`"']$iso[`"'][^>]*>(.*?)</time>")
    $visibleDate = [Net.WebUtility]::HtmlDecode(($time.Groups[1].Value -replace '<[^>]*>', ''))
    if ([Net.WebUtility]::HtmlDecode($title) -notmatch $expected -or $visibleDate -notmatch $expected) {
        throw "The report title and displayed time must both contain the issue date $iso."
    }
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
    Assert-DisplayedIssue $temp $issue
    if ([IO.File]::Exists($latest)) {
        $oldDate = Read-ReportDate $latest
        if ($oldDate -gt $Date) { throw 'A newer issue is already on the desktop.' }
        $oldHash = (Get-Sha256 $latest)
        if ($oldHash -eq (Get-Sha256 $temp)) { return $latest }
        $archive = Join-Path $reports "$oldDate.html"
        if ([IO.File]::Exists($archive) -and (Get-Sha256 $archive) -ne $oldHash) {
            $archive = Join-Path $reports ("$oldDate-" + [regex]::Unescape('\u684C\u9762\u7559\u5B58') + "-$oldHash.html")
        }
        if (![IO.File]::Exists($archive)) { [IO.File]::Copy($latest, $archive) }
        if ((Get-Sha256 $archive) -ne $oldHash) { throw 'Archive verification failed.' }
        # Move(src, dst, overwrite) needs .NET Core 3; Replace also works on 5.1. [NullString]: $null would arrive as "".
        [IO.File]::Replace($temp, $latest, [NullString]::Value)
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
