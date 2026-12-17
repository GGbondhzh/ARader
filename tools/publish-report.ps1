# Publish ai-atlas daily/YYYY/MM/DD/report.html to the desktop as the current issue. Run with PowerShell 7.
#   ./tools/publish-report.ps1 [-Date yyyy-MM-dd] [-Atlas <ai-atlas dir>] [-DesktopPath <dir>]
[CmdletBinding()]
param(
    [string] $Date = ([TimeZoneInfo]::ConvertTimeBySystemTimeZoneId(
        [DateTimeOffset]::UtcNow, 'AUS Eastern Standard Time').ToString('yyyy-MM-dd')),
    [string] $DesktopPath = [Environment]::GetFolderPath('DesktopDirectory'),
    [string] $Atlas
)

$ErrorActionPreference = 'Stop'
$issue = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)  # DateOnly needs .NET 6; keep 5.1 working
. (Join-Path $PSScriptRoot 'atlas.ps1')
$Atlas = Get-AtlasRoot $Atlas
$source = Join-Path (Get-AtlasDayDir $Atlas $Date) 'report.html'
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
    if (!$match.Success) { throw "Unrecognized report file: $Path (needs <meta name=`"aaa-daily-report`" content=`"YYYY-MM-DD`">; copy it from the previous issue)" }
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
        throw "The report title and displayed time must both contain the issue date $iso (<title> and <time datetime=`"$iso`">visible date</time>)."
    }
}

# Offline self-contained HTML guard: refuse active content, redirects, or auto-loaded external resources
# (e.g. <img src="https://..."> exfiltrating local data when the user opens the desktop report). Keep ASCII.
function Assert-OfflineSafeHtml([string] $Path) {
    $rawHtml = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    # Strip well-formed HTML comments so literal tag mentions in comments do not false-positive; refuse unclosed comments.
    $html = [regex]::Replace($rawHtml, '(?s)<!--.*?-->', '')
    if ($html -match '<!--') {
        throw 'Unsafe offline HTML: unclosed HTML comment.'
    }
    $forbiddenTags = 'script', 'iframe', 'frame', 'frameset', 'object', 'embed', 'applet', 'base', 'link', 'form', 'portal', 'svg', 'math'
    $safeDataMedia = '^data:(?:image/(?:png|jpeg|jpg|gif|webp|avif)|video/(?:mp4|webm)|audio/(?:mpeg|mp4|ogg|wav|webm));base64,'
    $blockedAttrs = 'srcdoc', 'srcset', 'background', 'action', 'formaction', 'ping', 'data', 'xlink:href', 'manifest', 'archive', 'codebase'
    $unsafeCss = '(?i)@import|\burl\s*\(|\bimage-set\s*\(|expression\s*\(|\\[0-9a-f]'
    $styleOpens = [regex]::Matches($html, '(?is)<style\b').Count
    $styleMatches = [regex]::Matches($html, '(?is)<style\b[^>]*>(.*?)</style[\s\t\r\n]*>')
    if ($styleOpens -ne $styleMatches.Count) {
        throw 'Unsafe offline HTML: malformed or unclosed <style> block.'
    }
    foreach ($styleMatch in $styleMatches) {
        $css = [regex]::Replace($styleMatch.Groups[1].Value, '(?s)/\*.*?\*/', '')
        if ($css -match $unsafeCss) {
            throw 'Unsafe offline HTML: external or active CSS rule in <style>.'
        }
    }
    if ($html -match '(?is)<\s*(?:script|iframe|frame|frameset|object|embed|applet|base|link|form|portal|svg|math)\b') {
        throw 'Unsafe offline HTML: forbidden active or external element.'
    }
    $bodyNoStyle = [regex]::Replace($html, '(?is)<style\b[^>]*>.*?</style[\s\t\r\n]*>', '')
    $tagOpens = [regex]::Matches($bodyNoStyle, '(?is)<[a-z][a-z0-9:-]*(?=[\s/>])').Count
    $tagMatches = [regex]::Matches($bodyNoStyle, '(?is)<([a-z][a-z0-9:-]*)(?:\s((?:"[^"]*"|''[^'']*''|[^>"''])*))?\s*/?>')
    if ($tagOpens -ne $tagMatches.Count) {
        throw 'Unsafe offline HTML: malformed tag or unmatched quote.'
    }
    foreach ($tagMatch in $tagMatches) {
        $tag = $tagMatch.Groups[1].Value.ToLowerInvariant()
        if ($tag -in $forbiddenTags) {
            throw "Unsafe offline HTML: forbidden <$tag> element."
        }
        $attrText = $tagMatch.Groups[2].Value
        foreach ($attrMatch in [regex]::Matches($attrText, '(?is)([a-z][a-z0-9:_-]*)\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s"''=<>`]+))')) {
            $name = $attrMatch.Groups[1].Value.ToLowerInvariant()
            $rawVal = if ($attrMatch.Groups[2].Success) { $attrMatch.Groups[2].Value }
                elseif ($attrMatch.Groups[3].Success) { $attrMatch.Groups[3].Value }
                else { $attrMatch.Groups[4].Value }
            $val = [Net.WebUtility]::HtmlDecode($rawVal)
            $compact = ($val -replace '[\x00-\x20]+', '').ToLowerInvariant()
            if ($name -match '^on[a-z]+$') {
                throw "Unsafe offline HTML: event handler attribute $name."
            }
            if ($tag -eq 'meta' -and $name -eq 'http-equiv' -and $compact -ne 'content-security-policy') {
                throw "Unsafe offline HTML: disallowed <meta http-equiv=`"$val`">."
            }
            if ($name -in $blockedAttrs) {
                throw "Unsafe offline HTML: disallowed attribute $name on <$tag>."
            }
            if ($name -in 'src', 'poster') {
                if ($val -match '&[a-zA-Z0-9#]+;' -or $compact -notmatch $safeDataMedia) {
                    throw "Unsafe offline HTML: external or non-media $name on <$tag>."
                }
            }
            if ($name -eq 'href') {
                if ($tag -ne 'a') {
                    throw "Unsafe offline HTML: href only allowed on <a>, not <$tag>."
                }
                # Allowlist only http(s), mailto, fragment, or scheme-less relative paths; reject undecoded HTML5 entities.
                if ($compact -match '&[a-z0-9#]+;' -or $compact -notmatch '^(?:https?://|mailto:|#|(?![a-z0-9+.-]+:)(?!//))') {
                    throw "Unsafe offline HTML: disallowed href scheme on <a>."
                }
            }
            if ($name -eq 'style') {
                $inlineCss = [regex]::Replace($val, '(?s)/\*.*?\*/', '')
                if ($inlineCss -match $unsafeCss) {
                    throw "Unsafe offline HTML: external or active CSS in style attribute on <$tag>."
                }
            }
        }
    }
}

$lock = [Threading.Mutex]::new($false, 'Local\Radar-DailyReport-Publish')
$locked = $false
$temp = Join-Path $desktop ('.radar-report-' + [guid]::NewGuid() + '.tmp')
try {
    try { $locked = $lock.WaitOne(15000) }
    catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another report is being published.' }
    [IO.File]::Copy($source, $temp)
    if ((Read-ReportDate $temp) -ne $Date) { throw 'Filename and issue date differ.' }
    Assert-DisplayedIssue $temp $issue
    Assert-OfflineSafeHtml $temp
    if ([IO.File]::Exists($latest)) {
        $oldDate = Read-ReportDate $latest
        if ($oldDate -gt $Date) { throw 'A newer issue is already on the desktop.' }
        $oldHash = (Get-Sha256 $latest)
        if ($oldHash -eq (Get-Sha256 $temp)) { return $latest }
        # The displaced desktop copy goes back to its own day folder; a different copy already there is kept beside it.
        $oldDir = [IO.Directory]::CreateDirectory((Get-AtlasDayDir $Atlas $oldDate)).FullName
        $archive = Join-Path $oldDir 'report.html'
        if ([IO.File]::Exists($archive) -and (Get-Sha256 $archive) -ne $oldHash) {
            $archive = Join-Path $oldDir "report-desktop-kept-$oldHash.html"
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
