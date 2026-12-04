# Shared by knowledge.ps1 and merge-leads.ps1 (dot-source). Keep ASCII: runs on Windows PowerShell 5.1 too.
# One key per upstream: arXiv/HF papers by id, GitHub by owner/repo, Reddit posts by id, YouTube by video id,
# other links by host+path+sorted query (tracking parameters dropped by exact name).
function Get-LeadKey([string] $Url) {
    $u = [uri] $Url
    if (!$u.IsAbsoluteUri -or $u.Scheme -notin 'http', 'https') { throw "Need an http(s) url: $Url" }
    $hostName = ($u.Host -replace '^www\.').ToLowerInvariant()
    $path = $u.AbsolutePath
    # Match on the parsed host and path only, so a redirect parameter cannot impersonate a paper or repo.
    if ($hostName -in 'arxiv.org', 'huggingface.co' -and $path -match '^/(?:abs|pdf|html|papers)/(\d{4}\.\d{4,5})') { return "paper:$($Matches[1])" }
    # Distinguish GitHub release tags (including tags with '/' or URL encoding) from repo keys so new releases on known tools stay unseen.
    if ($hostName -eq 'github.com' -and $path -match '^/([^/]+)/([^/]+)/releases/tag/(.+?)/?$') {
        $tag = [uri]::UnescapeDataString($Matches[3]).TrimEnd('/')
        return "gh-rel:$($Matches[1])/$($Matches[2] -replace '\.git$')@$tag".ToLowerInvariant()
    }
    if ($hostName -eq 'github.com' -and $path -match '^/([^/]+)/([^/]+)') { return "gh:$($Matches[1])/$($Matches[2] -replace '\.git$')".ToLowerInvariant() }
    if ($hostName -match '(^|\.)reddit\.com$' -and $path -match '^/r/[^/]+/comments/([a-z0-9]+)') { return "reddit:$($Matches[1])".ToLowerInvariant() }
    if ($hostName -match '(^|\.)youtube\.com$' -and $u.Query -match '[?&]v=([\w-]{11})') { return "youtube:$($Matches[1])" }   # ids are case-sensitive
    if ($hostName -eq 'youtu.be' -and $path -match '^/([\w-]{11})') { return "youtube:$($Matches[1])" }
    $query = @($u.Query.TrimStart('?') -split '&' | Where-Object { $_ -and $_ -notmatch '^(utm_[a-z]+|ref|ref_src|share|spm|fbclid|gclid|si)=' } | Sort-Object) -join '&'
    $hostName + $path.TrimEnd('/') + $(if ($query) { "?$query" })
}

# Shared engagement parser for trailing source tags (Reddit upvotes, HN/Lobsters points, GH daily stars, Trendshift rank).
function Get-LeadEngagement([string] $Title) {
    if (!$Title) { return 0.0 }
    if ($Title -match '\[r/\w+\s+(\d+)\]\s*$') { return [double]$Matches[1] }
    if ($Title -match '\[(\d+)\]\s*$') { return [double]$Matches[1] }
    if ($Title -match '\[\+(\d+)\s+stars\s+(today|this week|this month)\]') {
        $n = [double]$Matches[1]
        $d = switch ($Matches[2]) { 'today' { 1.0 } 'this week' { 7.0 } default { 30.0 } }
        return ($n / $d)
    }
    if ($Title -match '\[Trendshift\s+#(\d+)\]') { return [math]::Max(1.0, 50.0 - [double]$Matches[1]) }
    0.0
}

# Shared bare-prerelease detector: GitHub release tag with prerelease suffix and empty/boilerplate/<45-char notes.
function Test-BarePrerelease([string] $Key, [string] $Snippet) {
    if (!$Key -or $Key -notmatch '^gh-rel:[^/@#]+/[^/@#]+@(.+)$') { return $false }
    $tag = $Matches[1]
    $isPre = ($tag -match '(?i)(?:^|[-._])(alpha|beta|rc|nightly|canary|dev|pre|preview)(?:[-._]?[A-Za-z0-9])*$') -or
             ($tag -match '(?i)(?<=\d)(?:a|b|rc)\d+$')
    if (!$isPre) { return $false }
    $s = if ($Snippet) { $Snippet.Trim() } else { '' }
    if (!$s -or $s.Length -lt 45 -or $s -match '(?i)^release\s+v?[\w.-]+$') { return $true }
    $false
}
