# Public discovery feeds. Returns objects; no account or local state required.
# -Interest 'agent','video gen' looks at the whole window (HN: newest 1000) and gives two thirds of each
# source's slots to titles where a word starts with one of these; the rest stays newest-first, unfiltered.
# With powershell -File, pass one comma-separated string.
# -YouTube (needs yt-dlp) adds YouTube search: each -YouTubeQuery phrase is searched with YouTube's
# upload-date filter (today when the window is <= 2 days, else this week), then exact upload times are fetched and
# cut to the window. All YouTube slots are query-matched; the unfiltered share comes from the other sources.
# Costs about 2-3 s per returned video (2026-11-27: 6 videos in 15 s).
# -GitHubTrending adds GitHub's trend snapshots (monthly covered 10/19 repos in the 2026-11-29 check); sample daily to build history.
# -SkillsTrending adds skills.sh 24h trending skills (covered 10/10 top skills in the 2026-11-29 check); sample once daily.
# -Trendshift adds the daily homepage snapshot (5/5 repos in the 2026-11-29 check); sample once daily to build history.
# -Juejin adds the juejin.cn AI hot list (20 Chinese developer articles, no login; 2026-12-11 check); sample once daily.
# -Sources selects an exact list of sources (canonical names, shard slugs, or switch names; comma-separated or array)
# instead of the default three plus switches; useful for single-source retries or targeted sampling.
[CmdletBinding()]
param(
    [DateTimeOffset] $Until = [DateTimeOffset]::UtcNow,
    [DateTimeOffset] $Since = $Until.AddDays(-1),
    [ValidateRange(1, 100)] [int] $Limit = 12,
    [string[]] $Interest = @(),
    [switch] $YouTube,
    # YouTube search phrases. Kept separate from -Interest: single prefix words like 'search' pull unrelated
    # videos (2026-11-27: a family vlog), while title-prefix matching suits the other feeds.
    [string[]] $YouTubeQuery = @('claude code', 'google antigravity', 'meta muse', 'claude code workflow'),
    # -HNStories adds ordinary HN stories found by keyword relevance (points >= 3), not only Show HN.
    # 2026-11-27 against last30days, 7-day window: 6 queries found all 6 of its HN-based leads, which had 4-13 points
    # and never reach the front page. About 36 stories a day; newest first within -Limit.
    [switch] $HNStories,
    [string[]] $HNQuery = @('claude code', 'antigravity', 'meta muse', 'muse spark', 'claude agent', 'MCP'),
    # -Reddit reads the public Arctic Shift archive (no account; Reddit itself answered 403 to last30days on 2026-11-27).
    # The archive rate-limits bursts ("Timeout. Maybe slow down a bit"), so requests are spaced 1 s apart.
    [switch] $Reddit,
    [string[]] $Subreddit = @('ClaudeCode', 'ClaudeAI', 'google_antigravity', 'GoogleGeminiAI'),
    # Also write each source's leads to <OutDir>/discover-<source>.json as soon as that source succeeds.
    # A failed source leaves its previous shard untouched; merge with tools/merge-leads.ps1.
    [string] $OutDir = '',
    # Maximum Algolia pages to fetch per ordinary HN keyword.
    [ValidateRange(1, 2147483647)] [int] $HNPageBudget = 5,
    [switch] $GitHubTrending,
    [string[]] $GitHubTrendingSince = @('daily','weekly','monthly'),
    [switch] $SkillsTrending,
    [switch] $Trendshift,
    [switch] $Juejin,
    [string] $JuejinCategory = '6809637773935378440',   # juejin.cn category 'AI' (rengong zhineng)
    # Open-ended wide-recall switches (2026-12-04 open-discovery experiment; no hardcoded product keywords).
    [switch] $HNBroad,
    [int] $HNBroadMinPoints = 10,
    [switch] $Lobsters,
    [switch] $Feeds,
    [string] $FeedsFile = (Join-Path $PSScriptRoot 'feeds.json'),
    [switch] $V2EXWide,
    [switch] $RedditWide,
    [switch] $NoHF,
    [string[]] $Sources = @()
)

$ErrorActionPreference = 'Stop'
if ($Since -ge $Until) { throw 'Since must be earlier than Until.' }
$start = $Since.ToUniversalTime()
$end = $Until.ToUniversalTime()
$snapshotSources = 'GitHub Trending', 'skills.sh Trending', 'Trendshift', 'Juejin'   # kept in page order, fetch-time stamps

# Waits before each retry of a JSON feed request. The 2026-12-02..11 launchd log shows timeouts, "Connection refused"
# (hn.algolia.com, arctic-shift) and arctic-shift 422 that a short retry (one at 1 s, or 4 s + 8 s) did not outlast.
$feedRetryDelaySec = 5, 15, 30
$feedHostDown = @{}   # host -> $true after it exhausted every retry; later requests try once until it answers again
function Get-HttpStatus($ErrorRecord) {
    # PowerShell 7 HttpResponseMessage and 5.1 HttpWebResponse both expose StatusCode; network errors and timeouts give 0.
    $response = $ErrorRecord.Exception.Response
    if ($response -and $response.PSObject.Properties['StatusCode']) { return [int] $response.StatusCode }
    0
}
function Read-Feed([string] $Uri) {
    # Retry only what can clear by itself (network error, timeout, 408, 422, 429, 5xx); a 400/404 is final.
    $feedHost = ([uri] $Uri).Host
    $delays = if ($feedHostDown[$feedHost]) { @() } else { @($feedRetryDelaySec) }
    for ($try = 0; ; $try++) {
        try {
            $result = Read-FeedOnce $Uri
            $feedHostDown.Remove($feedHost)
            return $result
        } catch {
            $status = Get-HttpStatus $_
            $transient = $status -eq 0 -or $status -in 408, 422, 429 -or $status -ge 500
            if (!$transient -or $try -ge $delays.Count) {
                if ($transient) { $feedHostDown[$feedHost] = $true }
                throw
            }
            Start-Sleep -Seconds $delays[$try]
        }
    }
}
function Read-FeedOnce([string] $Uri) {
    # Windows PowerShell lacks HTTP retries and guesses a legacy encoding for JSON without a charset.
    if ($PSVersionTable.PSVersion.Major -eq 5) {
        $response = Invoke-WebRequest -Uri $Uri -TimeoutSec 15 -UseBasicParsing
        $reader = [IO.StreamReader]::new($response.RawContentStream, [Text.Encoding]::UTF8)
        try { return ConvertFrom-Json -InputObject $reader.ReadToEnd() }
        finally { $reader.Dispose() }
    }
    Invoke-RestMethod -Uri $Uri -TimeoutSec 15 -MaximumRetryCount 1 -RetryIntervalSec 1
}

function ConvertFrom-TrendingHtml([string] $Html) {
    foreach ($row in [regex]::Matches($Html, '(?is)<article\b[^>]*\bclass="[^"]*\bBox-row\b[^"]*"[^>]*>(.*?)</article>')) {
        $body = $row.Groups[1].Value
        $repo = [regex]::Match($body, '(?is)<h2\b[^>]*>\s*<a\b[^>]*\bhref="/([a-z0-9-]+/[a-z0-9_.-]+)"')
        $stars = [regex]::Match($body, '(?is)>\s*([0-9][0-9,]*)\s+stars?\s+(today|this week|this month)\s*</span>')
        if (!$repo.Success -or !$stars.Success) { continue }
        $description = [regex]::Match($body, '(?is)<p\b[^>]*>(.*?)</p>').Groups[1].Value -replace '<[^>]*>', ''
        $description = [Net.WebUtility]::HtmlDecode($description) -replace '\s+', ' '
        [pscustomobject]@{
            Repo = $repo.Groups[1].Value
            Description = $description.Trim()
            Stars = [long] ($stars.Groups[1].Value -replace ',', '')
            Period = $stars.Groups[2].Value
        }
    }
}

function ConvertFrom-SkillsTrendingHtml([string] $Html) {
    $marker = '\"initialSkills\":['
    $idx = $Html.IndexOf($marker, [StringComparison]::Ordinal)
    if ($idx -lt 0) { throw 'initialSkills not found in HTML' }
    $startIdx = $idx + $marker.Length - 1
    $depth = 0
    $inString = $false
    $endIdx = -1
    for ($i = $startIdx; $i -lt $Html.Length; $i++) {
        $ch = $Html[$i]
        if (!$inString) {
            if ($ch -eq '[') { $depth++ }
            elseif ($ch -eq ']') {
                $depth--
                if ($depth -eq 0) { $endIdx = $i; break }
            } elseif ($ch -eq '\' -and ($i + 1) -lt $Html.Length -and $Html[$i + 1] -eq '"') {
                $inString = $true
                $i++
            }
        } else {
            if ($ch -eq '\' -and ($i + 1) -lt $Html.Length) {
                $next = $Html[$i + 1]
                if ($next -eq '\' -and ($i + 3) -lt $Html.Length -and $Html[$i + 2] -eq '\' -and ($Html[$i + 3] -eq '"' -or $Html[$i + 3] -eq '\')) {
                    $i += 3
                } elseif ($next -eq '"') {
                    $inString = $false
                    $i++
                } else {
                    $i++
                }
            } elseif ($ch -eq '"') {
                break
            }
        }
    }
    if ($endIdx -lt 0) { throw 'initialSkills array not terminated' }
    $raw = $Html.Substring($startIdx, $endIdx - $startIdx + 1)
    $json = (ConvertFrom-Json -InputObject ('{"v":"' + $raw + '"}')).v
    $skills = @(foreach ($item in (ConvertFrom-Json -InputObject $json)) { $item })
    if (!$skills.Count) { throw 'No skills parsed from initialSkills' }
    $skills
}

function ConvertFrom-TrendshiftHtml([string] $Html) {
    $rows = @(foreach ($scriptTag in [regex]::Matches($Html, '(?is)<script\b[^>]*\btype="application/ld\+json"[^>]*>(.*?)</script>')) {
        # Other ld+json blocks on the page may be empty, broken or arrays; skip them instead of failing the source.
        $raw = $scriptTag.Groups[1].Value
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        try { $nodes = @(ConvertFrom-Json -InputObject $raw | ForEach-Object { $_ }) } catch { continue }
        foreach ($list in $nodes) {
        if ($list.'@type' -ne 'ItemList' -or $list.url -notin 'https://trendshift.io', 'https://trendshift.io/') { continue }
        foreach ($entry in $list.itemListElement) {
            if ($entry.'@type' -ne 'ListItem' -or $entry.item.'@type' -ne 'SoftwareSourceCode' -or
                $entry.position -notmatch '^[1-9][0-9]*$' -or $entry.item.name -notmatch '^[a-z0-9-]+/[a-z0-9_.-]+$') { continue }
            $project = "https://github.com/$($entry.item.name)"
            $url = if ($entry.url -match '^https://trendshift\.io/repositories/[0-9]+$') { $entry.url } else { $project }
            [pscustomobject]@{
                Repo = $entry.item.name
                Rank = [int]$entry.position
                Description = ([string]$entry.item.description -replace '\s+', ' ').Trim()
                Url = $url
                Project = $project
            }
        }
        }
    })
    if (!$rows.Count) { throw 'No repository rows parsed from the Trendshift homepage ItemList' }
    $rows | Sort-Object Rank
}

function Clean-Snippet([string] $Text, [int] $MaxLen = 350) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $s = ($Text -replace '<[^>]+>', ' ')
    $s = [Net.WebUtility]::HtmlDecode($s) -replace '\s+', ' '
    $s = $s.Trim()
    if ($s.Length -gt $MaxLen) {
        $cut = $MaxLen
        if ($cut -gt 0 -and [char]::IsHighSurrogate($s[$cut - 1])) { $cut-- }
        $s = $s.Substring(0, $cut) + '...'
    }
    $s
}

function Parse-FeedDate([string] $Raw) {
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $s = $Raw.Trim()
    $tzMap = @{
        'EST' = '-0500'; 'EDT' = '-0400'; 'CST' = '-0600'; 'CDT' = '-0500'
        'MST' = '-0700'; 'MDT' = '-0600'; 'PST' = '-0800'; 'PDT' = '-0700'
        'GMT' = '+0000'; 'UTC' = '+0000'; 'UT'  = '+0000'
    }
    if ($s -match '\s+([A-Z]{2,3})$' -and $tzMap.ContainsKey($Matches[1])) {
        $s = $s.Substring(0, $s.Length - $Matches[1].Length) + $tzMap[$Matches[1]]
    }
    try { return [DateTimeOffset]::Parse($s, [cultureinfo]::InvariantCulture) } catch { return $null }
}

function New-Lead($Source, [DateTimeOffset] $Time, $Title, $Url, $Project, [string] $Snippet = '', [string] $FeedKind = '') {
    if ($Time -ge $start -and $Time -lt $end -and $Title -and $Url) {
        $format = 'yyyy-MM-ddTHH:mm:ssZ'
        if ($Source -in $snapshotSources -and [DateTimeOffset]::FromUnixTimeSeconds($Time.ToUnixTimeSeconds()) -lt $start) {
            $format = 'yyyy-MM-ddTHH:mm:ss.fffffffZ'
        }
        $obj = [pscustomobject]@{
            Source = $Source
            TimeUtc = $Time.UtcDateTime.ToString($format)
            Title = $Title
            Url = $Url
            Project = $Project
        }
        if ($Snippet) { $obj | Add-Member -NotePropertyName Snippet -NotePropertyValue $Snippet }
        if ($FeedKind) { $obj | Add-Member -NotePropertyName FeedKind -NotePropertyValue $FeedKind }
        $obj
    }
}

$terms = @($Interest -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) })
$wanted = '(?<![a-z0-9])(?:' + ($terms -join '|') + ')'
# -Limit is per source per day: a 7-day window keeps 7x as many, so older days are not crowded out by the newest
# (2026-11-27: Harny, a 4-point Show HN from day 5 of a week, fell outside a flat 12). Kept in $take because
# assigning past 100 to the validated -Limit parameter throws.
$take = $Limit * [int][math]::Max(1, [math]::Ceiling(($end - $start).TotalDays))
$pool = if ($terms) { 1000 } else { [math]::Min(1000, $take) }
$successfulFeeds = 0
$succeededSources = [Collections.Generic.List[string]]::new()
$partialSources = [Collections.Generic.List[string]]::new()
$partialNotes = [Collections.Generic.List[string]]::new()   # why a source is partial (kept in sample-summary.json)
$failedSources = [Collections.Generic.List[string]]::new()
# LINQ's stable sort preserves API order for equal timestamps on both PowerShell versions.
$byTime = [Func[object,string]] { param($lead) $lead.TimeUtc }
$sourceMap = @{
    'show hn'            = 'Show HN'
    'show-hn'            = 'Show HN'
    'showhn'             = 'Show HN'
    'hf daily papers'    = 'HF Daily Papers'
    'hf-daily-papers'    = 'HF Daily Papers'
    'hf'                 = 'HF Daily Papers'
    'v2ex'               = 'V2EX'
    'hn'                 = 'HN'
    'hnstories'          = 'HN'
    'hn-stories'         = 'HN'
    'reddit'             = 'Reddit'
    'youtube'            = 'YouTube'
    'github trending'    = 'GitHub Trending'
    'github-trending'    = 'GitHub Trending'
    'githubtrending'     = 'GitHub Trending'
    'skills.sh trending' = 'skills.sh Trending'
    'skills-sh-trending' = 'skills.sh Trending'
    'skills-trending'    = 'skills.sh Trending'
    'skillstrending'     = 'skills.sh Trending'
    'skills.sh'          = 'skills.sh Trending'
    'trendshift'         = 'Trendshift'
    'juejin'             = 'Juejin'
    'hn broad'           = 'HN Broad'
    'hn-broad'           = 'HN Broad'
    'hnbroad'            = 'HN Broad'
    'lobsters'           = 'Lobsters'
    'feeds'              = 'Feeds'
    'rss'                = 'Feeds'
}
if ($PSBoundParameters.ContainsKey('Sources')) {
    if ($HNStories -or $Reddit -or $YouTube -or $GitHubTrending -or $SkillsTrending -or $Trendshift -or $Juejin -or $HNBroad -or $Lobsters -or $Feeds) {
        throw 'Do not combine -Sources with source switches (-HNStories, -Reddit, -YouTube, -GitHubTrending, -SkillsTrending, -Trendshift, -Juejin, -HNBroad, -Lobsters, -Feeds).'
    }
    $requested = @($Sources | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if (!$requested.Count) {
        throw 'Sources is empty; give one or more of: Show HN, HF Daily Papers, V2EX, HN, HN Broad, Reddit, YouTube, Lobsters, Feeds, GitHub Trending, skills.sh Trending, Trendshift, Juejin.'
    }
    $selectedList = [Collections.Generic.List[string]]::new()
    $seenSources = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($token in $requested) {
        $key = ($token.ToLowerInvariant() -replace '\s+', ' ')
        if (!$sourceMap.ContainsKey($key)) {
            throw "Unknown source '$token'. Valid sources: Show HN, HF Daily Papers, V2EX, HN, HN Broad, Reddit, YouTube, Lobsters, Feeds, GitHub Trending, skills.sh Trending, Trendshift, Juejin."
        }
        $canonical = $sourceMap[$key]
        if ($seenSources.Add($canonical)) { $selectedList.Add($canonical) }
    }
    $selectedSources = $selectedList.ToArray()
} else {
    $selectedSources = if ($NoHF) { @('Show HN', 'V2EX') } else { @('Show HN', 'HF Daily Papers', 'V2EX') }
    if ($HNStories) { $selectedSources += 'HN' }
    if ($HNBroad) { $selectedSources += 'HN Broad' }
    if ($Reddit -or $RedditWide) { $selectedSources += 'Reddit' }
    if ($YouTube) { $selectedSources += 'YouTube' }
    if ($Lobsters) { $selectedSources += 'Lobsters' }
    if ($Feeds) { $selectedSources += 'Feeds' }
    if ($GitHubTrending) { $selectedSources += 'GitHub Trending' }
    if ($SkillsTrending) { $selectedSources += 'skills.sh Trending' }
    if ($Trendshift) { $selectedSources += 'Trendshift' }
    if ($Juejin) { $selectedSources += 'Juejin' }
}
foreach ($source in $selectedSources) {
    $partOk = 0; $partFail = 0   # sub-requests (HF days, HN pages, Reddit pages): one failing keeps the rest
    try {
        $leads = switch ($source) {
            'Show HN' {
                $filter = "created_at_i>=$($start.ToUnixTimeSeconds()),created_at_i<$($end.ToUnixTimeSeconds() + 1)"
                $uri = 'https://hn.algolia.com/api/v1/search_by_date?tags=show_hn&numericFilters=' + [uri]::EscapeDataString($filter)
                $result = Read-Feed "$uri&hitsPerPage=$pool"
                foreach ($item in $result.hits) {
                    $time = [DateTimeOffset]::FromUnixTimeSeconds($item.created_at_i)
                    New-Lead $source $time $item.title "https://news.ycombinator.com/item?id=$($item.objectID)" $item.url
                }
            }
            'HF Daily Papers' {
                # This feed dates discovery by community submission, separately from publication.
                for ($day = $end.UtcDateTime.Date; $day -ge $start.UtcDateTime.Date; $day = $day.AddDays(-1)) {
                    try { $papers = Read-Feed "https://huggingface.co/api/daily_papers?date=$($day.ToString('yyyy-MM-dd'))" } catch {
                        # Before HF opens today's page it answers 400 for that date (2026-12-04/09/11 runs at 01-03 UTC; the
                        # 12-10 run at 04:00 UTC got 15 papers). Anything submitted later is after Until and lands in the next window.
                        if ($day -eq $end.UtcDateTime.Date -and (Get-HttpStatus $_) -eq 400) { continue }
                        $msg = "$source $($day.ToString('yyyy-MM-dd')) failed: $($_.Exception.Message)"
                        Write-Warning $msg; $partialNotes.Add($msg); $partFail++; continue
                    }; $partOk++
                    foreach ($entry in $papers) {
                        $paper = $entry.paper
                        if (!$paper.submittedOnDailyAt -or !$paper.id) { continue }
                        New-Lead $source $paper.submittedOnDailyAt $paper.title "https://huggingface.co/papers/$($paper.id)" $paper.githubRepo
                    }
                }
            }
            'V2EX' {
                $v2Endpoints = if ($V2EXWide) {
                    @(
                        'https://www.v2ex.com/api/topics/show.json?node_name=create',
                        'https://www.v2ex.com/api/topics/latest.json',
                        'https://www.v2ex.com/api/topics/show.json?node_name=programmer'
                    )
                } else {
                    @('https://www.v2ex.com/api/topics/show.json?node_name=create')
                }
                $v2Seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($ep in $v2Endpoints) {
                    try { $topics = Read-Feed $ep } catch {
                        if (!$V2EXWide) { throw }
                        $msg = "$source $ep failed: $($_.Exception.Message)"; Write-Warning $msg; $partialNotes.Add($msg); $partFail++; continue
                    }
                    $partOk++
                    foreach ($topic in $topics) {
                        if (!$topic.url -or !$v2Seen.Add([string]$topic.url)) { continue }
                        $time = [DateTimeOffset]::FromUnixTimeSeconds($topic.created)
                        $snip = if ($topic.PSObject.Properties['content']) { Clean-Snippet ([string]$topic.content) 300 } else { '' }
                        New-Lead $source $time $topic.title $topic.url $null $snip
                    }
                }
            }
            'HN Broad' {
                $filter = "created_at_i>=$($start.ToUnixTimeSeconds()),created_at_i<$($end.ToUnixTimeSeconds() + 1),points>=$HNBroadMinPoints"
                $uri = 'https://hn.algolia.com/api/v1/search_by_date?tags=story&hitsPerPage=120&numericFilters=' + [uri]::EscapeDataString($filter)
                $pages = 1
                $seenBroad = @{}
                for ($page = 0; $page -lt $pages -and $page -lt $HNPageBudget; $page++) {
                    try { $result = Read-Feed "$uri&page=$page" } catch {
                        $partFail++
                        $msg = "$source page $page failed: $($_.Exception.Message)"
                        Write-Warning $msg; $partialNotes.Add($msg)
                        continue
                    }
                    $partOk++
                    if ($result.PSObject.Properties['nbPages'] -and $result.nbPages) { $pages = [int]$result.nbPages }
                    foreach ($item in $result.hits) {
                        if ($seenBroad[$item.objectID]) { continue }
                        $seenBroad[$item.objectID] = 1
                        $time = [DateTimeOffset]::FromUnixTimeSeconds($item.created_at_i)
                        $snip = if ($item.PSObject.Properties['story_text']) { Clean-Snippet ([string]$item.story_text) 300 } else { '' }
                        New-Lead $source $time "$($item.title) [$($item.points)]" "https://news.ycombinator.com/item?id=$($item.objectID)" $item.url $snip
                    }
                }
                if ($pages -gt $HNPageBudget) {
                    Write-Warning "$source coverage reached page budget $HNPageBudget of $pages available pages."
                }
            }
            'Lobsters' {
                $items = Read-Feed 'https://lobste.rs/t/ai.json'
                foreach ($it in $items) {
                    if (!$it.created_at -or !$it.comments_url) { continue }
                    $time = [DateTimeOffset]$it.created_at
                    $ext = if ($it.url -and $it.url -ne $it.comments_url) { $it.url } else { $null }
                    $snip = if ($it.PSObject.Properties['description_plain']) { Clean-Snippet ([string]$it.description_plain) 300 } else { '' }
                    New-Lead $source $time "$($it.title) [$($it.score)]" $it.comments_url $ext $snip
                }
            }
            'Feeds' {
                if (!(Test-Path -LiteralPath $FeedsFile)) { throw "FeedsFile not found: $FeedsFile" }
                # ForEach-Object unrolls: on 5.1 ConvertFrom-Json emits the whole array as one object (2026-12-08).
                $feedList = @(ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($FeedsFile, [Text.Encoding]::UTF8)) | ForEach-Object { $_ })
                $xmlSettings = New-Object Xml.XmlReaderSettings
                $xmlSettings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
                $xmlSettings.XmlResolver = $null
                foreach ($f in $feedList) {
                    if (!$f.url -or !$f.name) { continue }
                    try {
                        $resp = Invoke-WebRequest -Uri $f.url -TimeoutSec 15 -UseBasicParsing -UserAgent 'AAA-Discovery/1.0'
                        $reader = [IO.StreamReader]::new($resp.RawContentStream, [Text.Encoding]::UTF8)
                        try { $xmlText = $reader.ReadToEnd() } finally { $reader.Dispose() }
                        $sr = New-Object IO.StringReader($xmlText)
                        $xr = [Xml.XmlReader]::Create($sr, $xmlSettings)
                        $xmlDoc = New-Object Xml.XmlDocument
                        try { $xmlDoc.Load($xr) } finally { $xr.Dispose(); $sr.Dispose() }
                    } catch {
                        Write-Warning "$source '$($f.name)' failed: $($_.Exception.Message)"
                        $partFail++
                        continue
                    }
                    $partOk++
                    $ns = New-Object Xml.XmlNamespaceManager($xmlDoc.NameTable)
                    $ns.AddNamespace('atom', 'http://www.w3.org/2005/Atom')
                    $entries = $xmlDoc.SelectNodes('//atom:entry', $ns)
                    if ($entries -and $entries.Count -gt 0) {
                        foreach ($e in $entries) {
                            $tNode = $e.SelectSingleNode('atom:title', $ns)
                            $lNode = $e.SelectSingleNode('atom:link[@rel="alternate"]', $ns)
                            if (!$lNode) { $lNode = $e.SelectSingleNode('atom:link', $ns) }
                            # Prefer published over updated so minor edits to old posts/releases do not resurface as new leads.
                            $dNode = $e.SelectSingleNode('atom:published', $ns)
                            if (!$dNode) { $dNode = $e.SelectSingleNode('atom:updated', $ns) }
                            if (!$tNode -or !$lNode -or !$dNode) { continue }
                            $link = $lNode.GetAttribute('href')
                            if (!$link) { continue }
                            $time = Parse-FeedDate $dNode.InnerText
                            if ($null -eq $time) { continue }
                            $sNode = $e.SelectSingleNode('atom:summary', $ns)
                            if (!$sNode) { $sNode = $e.SelectSingleNode('atom:content', $ns) }
                            $snip = if ($sNode) { Clean-Snippet $sNode.InnerText 350 } else { '' }
                            New-Lead $source $time "[$($f.name)] $($tNode.InnerText.Trim())" $link.Trim() $link.Trim() $snip ([string]$f.kind)
                        }
                    } else {
                        foreach ($item in $xmlDoc.SelectNodes('//item')) {
                            $tNode = $item.SelectSingleNode('title')
                            $lNode = $item.SelectSingleNode('link')
                            $dNode = $item.SelectSingleNode('pubDate')
                            if (!$tNode -or !$lNode -or !$dNode) { continue }
                            $titleText = $tNode.InnerText.Trim()
                            $linkText = $lNode.InnerText.Trim()
                            if (!$titleText -or !$linkText) { continue }
                            $time = Parse-FeedDate $dNode.InnerText
                            if ($null -eq $time) { continue }
                            $descNode = $item.SelectSingleNode('description')
                            $snip = if ($descNode) { Clean-Snippet $descNode.InnerText 350 } else { '' }
                            # linkFrom=description: aggregator feeds (AIHOT) link to their own page; use the first
                            # off-site link in the description so the lead dedupes against the original post or repo.
                            if ($f.linkFrom -eq 'description' -and $descNode) {
                                $feedHost = ([uri] $f.url).Host
                                foreach ($m in [regex]::Matches($descNode.InnerText, 'href="(https?://[^"]+)"')) {
                                    $cand = $m.Groups[1].Value
                                    try { if (([uri] $cand).Host -ne $feedHost) { $linkText = $cand; break } } catch { }
                                }
                            }
                            New-Lead $source $time "[$($f.name)] $titleText" $linkText $linkText $snip ([string]$f.kind)
                        }
                    }
                }
                # Individual external blogs in feeds.json are best-effort: keep complete=true as long as at least one feed succeeded.
                if ($partOk -gt 0 -and $partFail -gt 0) { $partFail = 0 }
            }
            'HN' {
                $filter = "created_at_i>=$($start.ToUnixTimeSeconds()),created_at_i<$($end.ToUnixTimeSeconds() + 1),points>=3"
                $seenHn = @{}
                foreach ($q in @($HNQuery -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
                    $uri = 'https://hn.algolia.com/api/v1/search?tags=story&hitsPerPage=200&query=' + [uri]::EscapeDataString($q) +
                        '&numericFilters=' + [uri]::EscapeDataString($filter)
                    $pages = 1   # The first successful page reports how many pages are available.
                    for ($page = 0; $page -lt $pages -and $page -lt $HNPageBudget; $page++) {
                        try {
                            $result = Read-Feed "$uri&page=$page"
                        } catch {
                            $partFail++
                            $msg = "$source query '$q' page $page failed: $($_.Exception.Message)"
                            Write-Warning $msg; $partialNotes.Add($msg)
                            continue
                        }
                        $partOk++
                        $pages = [int] $result.nbPages
                        foreach ($item in $result.hits) {
                            if ($seenHn[$item.objectID]) { continue }
                            $seenHn[$item.objectID] = 1
                            New-Lead $source ([DateTimeOffset]::FromUnixTimeSeconds($item.created_at_i)) "$($item.title) [$($item.points)]" "https://news.ycombinator.com/item?id=$($item.objectID)" $item.url
                        }
                    }
                    if ($pages -gt $HNPageBudget) {
                        $partFail++
                        $msg = "$source query '$q' coverage is incomplete: page budget $HNPageBudget of $pages available pages."
                        Write-Warning $msg; $partialNotes.Add($msg)
                    }
                }
            }
            'Reddit' {
                # Each subreddit gets an equal share. With -RedditWide, keep both top-score and substantive text/link posts
                # (2026-11-27 reddit-weight and 2026-12-04 open-discovery showed hands-on experience posts often have low upvotes).
                $subInput = if ($RedditWide -and !$PSBoundParameters.ContainsKey('Subreddit')) {
                    @('ClaudeCode', 'ClaudeAI', 'google_antigravity', 'GoogleGeminiAI', 'AI_Agents')
                } else { $Subreddit }
                $winDays = [int][math]::Max(1, [math]::Ceiling(($end - $start).TotalDays))
                $subs = @($subInput -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                $share = [math]::Max(1, [math]::Floor($take / $subs.Count))
                $maxPages = if ($RedditWide) { [math]::Min(20, 4 * $winDays) } else { 20 }
                $topVoteShare = 5 * $winDays
                $substantiveShare = 8 * $winDays
                foreach ($sr in $subs) {
                    $before = $end.ToUnixTimeSeconds() + 1
                    $mine = [Collections.Generic.List[object]]::new()
                    for ($page = 0; $page -lt $maxPages; $page++) {
                        Start-Sleep -Seconds 1
                        $uri = "https://arctic-shift.photon-reddit.com/api/posts/search?subreddit=$sr&after=$($start.ToUnixTimeSeconds())&before=$before&limit=100&sort=desc&fields=id,title,selftext,url,created_utc,score,num_comments"
                        # arctic-shift answers 422 now and then for a query that works later (2026-12-08: r/AI_Agents page 0,
                        # r/ClaudeAI page 4; 12-10 r/LocalLLaMA page 0 still failed after 4 s + 8 s). Read-Feed retries it.
                        $posts = $null; $err = $null
                        try { $posts = @((Read-Feed $uri).data) } catch { $err = $_.Exception.Message }
                        if ($err) { Write-Warning "$source r/$sr page $page failed: $err"; $partialNotes.Add("$source r/$sr page ${page}: $err"); $partFail++; break }; $partOk++
                        foreach ($p in $posts) { if ($p) { $mine.Add($p) } }
                        if ($posts.Count -lt 100) { break }
                        $before = [long]$posts[-1].created_utc
                    }
                    $selectedPosts = if ($RedditWide) {
                        $seenPid = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                        $hybrid = [Collections.Generic.List[object]]::new()
                        foreach ($p in @($mine | Sort-Object { [int]$_.score } -Descending | Select-Object -First $topVoteShare)) {
                            if ($seenPid.Add([string]$p.id)) { $hybrid.Add($p) }
                        }
                        foreach ($p in @($mine | Where-Object {
                            !$seenPid.Contains([string]$_.id) -and (
                                ($_.selftext -and ([string]$_.selftext).Trim().Length -ge 200) -or
                                ($_.url -and $_.url -notmatch '^https?://([a-z]+\.)?(reddit\.com|redd\.it)/')
                            )
                        } | Select-Object -First $substantiveShare)) {
                            if ($seenPid.Add([string]$p.id)) { $hybrid.Add($p) }
                        }
                        @($hybrid)
                    } else {
                        @($mine | Sort-Object { [int]$_.score } -Descending | Select-Object -First $share)
                    }
                    foreach ($p in $selectedPosts) {
                        $permalink = "https://www.reddit.com/r/$sr/comments/$($p.id)/"  # permalink is not a valid archive field
                        $external = if ($p.url -and $p.url -notmatch '^https?://([a-z]+\.)?(reddit\.com|redd\.it)/') { $p.url }
                        $snip = if ($p.PSObject.Properties['selftext']) { Clean-Snippet ([string]$p.selftext) 380 } else { '' }
                        New-Lead $source ([DateTimeOffset]::FromUnixTimeSeconds([long]$p.created_utc)) "$($p.title) [r/$sr $($p.score)]" $permalink $external $snip
                    }
                }
            }
            'GitHub Trending' {
                $repos = @{}
                # Compare and rank by stars per day of the period: raw monthly counts dwarf daily ones and would crowd out
                # today's newcomers (and dedup must use the same measure, or a repo hot today loses to its monthly row).
                $days = @{ 'today' = 1; 'this week' = 7; 'this month' = 30 }
                $periods = @($GitHubTrendingSince -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
                if (!$periods.Count) { throw 'GitHubTrendingSince is empty; give daily, weekly and/or monthly' }
                foreach ($period in $periods) {
                    try {
                        if ($period -notin 'daily', 'weekly', 'monthly') { throw 'Expected daily, weekly, or monthly' }
                        $response = Invoke-WebRequest -Uri "https://github.com/trending?since=$period" -TimeoutSec 15 -UseBasicParsing
                        $time = [DateTimeOffset]::UtcNow
                        if ($time -ge $end) { $time = $end.AddTicks(-1) }
                        if ($time -lt $start) { $time = $start }
                        $reader = [IO.StreamReader]::new($response.RawContentStream, [Text.Encoding]::UTF8)
                        try { $rows = @(ConvertFrom-TrendingHtml $reader.ReadToEnd()) }
                        finally { $reader.Dispose() }
                        if (!$rows.Count) { throw 'No repository rows parsed' }
                    } catch {
                        $partFail++
                        Write-Warning "$source $period failed: $($_.Exception.Message)"
                        continue
                    }
                    $partOk++
                    foreach ($row in $rows) {
                        if (!$repos.ContainsKey($row.Repo) -or ($row.Stars / $days[$row.Period]) -gt ($repos[$row.Repo].Stars / $days[$repos[$row.Repo].Period])) {
                            $repos[$row.Repo] = $row
                            $row | Add-Member -NotePropertyName Time -NotePropertyValue $time
                        }
                    }
                }
                foreach ($row in ($repos.Values | Sort-Object -Property @{ Expression = { $_.Stars / $days[$_.Period] }; Descending = $true }, Repo)) {
                    $url = "https://github.com/$($row.Repo)"
                    $title = $row.Repo
                    if ($row.Description) { $title += ": $($row.Description)" }
                    New-Lead $source $row.Time "$title [+$($row.Stars) stars $($row.Period)]" $url $url
                }
            }
            'skills.sh Trending' {
                $response = Invoke-WebRequest -Uri 'https://www.skills.sh/trending' -TimeoutSec 15 -UseBasicParsing
                $time = [DateTimeOffset]::UtcNow
                if ($time -ge $end) { $time = $end.AddTicks(-1) }
                if ($time -lt $start) { $time = $start }
                $reader = [IO.StreamReader]::new($response.RawContentStream, [Text.Encoding]::UTF8)
                try { $skills = @(ConvertFrom-SkillsTrendingHtml $reader.ReadToEnd()) }
                finally { $reader.Dispose() }
                $bySource = [ordered]@{}
                foreach ($skill in $skills) {
                    if (!$skill.source -or !$skill.skillId) { continue }
                    $src = [string]$skill.source
                    if (!$bySource.Contains($src)) {
                        $bySource[$src] = [pscustomobject]@{
                            Source = $src
                            SkillId = [string]$skill.skillId
                            Installs = [long]$skill.installs
                            Count = 1
                        }
                    } else {
                        $bySource[$src].Count++
                    }
                }
                if (!$bySource.Count) { throw 'initialSkills had no rows with source and skillId' }
                foreach ($entry in $bySource.Values) {
                    $more = if ($entry.Count -gt 1) { ", +$($entry.Count - 1) more" } else { '' }
                    $title = "$($entry.SkillId) ($($entry.Source)) [$($entry.Installs) installs 24h$more]"
                    $url = "https://www.skills.sh/$($entry.Source)/$($entry.SkillId)"
                    $project = if ($entry.Source -match '^[a-z0-9-]+/[a-z0-9_.-]+$') { "https://github.com/$($entry.Source)" } else { $null }
                    New-Lead $source $time $title $url $project
                }
            }
            'Trendshift' {
                $response = Invoke-WebRequest -Uri 'https://trendshift.io/' -TimeoutSec 15 -UseBasicParsing
                $time = [DateTimeOffset]::UtcNow
                if ($time -ge $end) { $time = $end.AddTicks(-1) }
                if ($time -lt $start) { $time = $start }
                $reader = [IO.StreamReader]::new($response.RawContentStream, [Text.Encoding]::UTF8)
                try { $rows = @(ConvertFrom-TrendshiftHtml $reader.ReadToEnd()) }
                finally { $reader.Dispose() }
                foreach ($row in $rows) {
                    $title = $row.Repo
                    if ($row.Description) { $title += ": $($row.Description)" }
                    New-Lead $source $time "$title [Trendshift #$($row.Rank)]" $row.Url $row.Project
                }
            }
            'Juejin' {
                # Hot list of one juejin.cn category: open JSON GET, no cookie (2026-12-11). The list has no publish
                # time (ctime is 0), so it is a snapshot stamped at fetch time and kept in rank order.
                if ($JuejinCategory -notmatch '^[0-9]+$') { throw "JuejinCategory must be digits: $JuejinCategory" }
                $result = Read-Feed "https://api.juejin.cn/content_api/v1/content/article_rank?category_id=$JuejinCategory&type=hot"
                if ($result.err_no -ne 0) { throw "juejin err_no $($result.err_no): $($result.err_msg)" }
                $time = [DateTimeOffset]::UtcNow
                if ($time -ge $end) { $time = $end.AddTicks(-1) }
                if ($time -lt $start) { $time = $start }
                $rank = 0; $rows = 0
                foreach ($entry in @($result.data)) {
                    $rank++
                    $id = [string]$entry.content.content_id
                    $title = ([string]$entry.content.title -replace '\s+', ' ').Trim()
                    if ($id -notmatch '^[0-9]+$' -or !$title) { continue }
                    $rows++
                    $author = ([string]$entry.author.name -replace '\s+', ' ').Trim()
                    $snippet = Clean-Snippet ([string]$entry.content.brief)
                    if ($author) { $title += " ($author)" }
                    New-Lead $source $time "$title [Juejin #$rank]" "https://juejin.cn/post/$id" $null $snippet
                }
                if (!$rows) { throw 'No articles parsed from the juejin hot list' }
            }
            'YouTube' {
                if (!(Get-Command yt-dlp -ErrorAction SilentlyContinue)) { throw 'yt-dlp not on PATH; see DEPENDENCIES.md' }
                # Windows PowerShell 5.1 turns redirected native stderr (yt-dlp warnings) into errors; Stop would abort.
                $ErrorActionPreference = 'Continue'
                # YouTube's filters are relative to now (today / this week); an older window would be searched as today.
                $age = ([DateTimeOffset]::UtcNow - $start).TotalDays
                if ($age -gt 7) { $ErrorActionPreference = 'Stop'; throw "window starts $([math]::Round($age)) days ago; YouTube filters only reach 7 days back" }
                $filter = if ($age -le 1) { 'EgIIAg%3D%3D' } else { 'EgIIAw%3D%3D' }  # today / this week
                $queries = @($YouTubeQuery -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                $per = [math]::Max(2, [math]::Ceiling($take / $queries.Count))
                $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)   # video ids are case-sensitive
                $searchOk = 0
                $ids = foreach ($q in $queries) {
                    $u = "https://www.youtube.com/results?search_query=$([uri]::EscapeDataString($q))&sp=$filter"
                    $found = @(yt-dlp $u --flat-playlist --playlist-end $per --print '%(id)s' 2>$null)
                    if ($LASTEXITCODE -eq 0 -or $found.Count) { $searchOk++; $partOk++ } else { $partFail++; $msg = "$source search '$q' failed (yt-dlp exit $LASTEXITCODE)"; Write-Warning $msg; $partialNotes.Add($msg) }
                    foreach ($id in $found) { if ($id -match '^[\w-]{11}$' -and $seen.Add($id)) { $id } }
                }
                if (!$searchOk) { $ErrorActionPreference = 'Stop'; throw 'every YouTube search failed' }
                if ($ids) {
                    $urls = @($ids | ForEach-Object { "https://www.youtube.com/watch?v=$_" })
                    $sep = [char]31  # unit separator: channel names and titles can contain '|'
                    $lines = @(yt-dlp --skip-download --no-playlist --ignore-errors --print "%(timestamp)s$sep%(id)s$sep%(channel)s$sep%(title)s" @urls 2>$null)
                    if ($LASTEXITCODE -ne 0 -or $lines.Count -lt $urls.Count) {
                        $partFail++; $partialNotes.Add("$source metadata: $($lines.Count) of $($urls.Count) videos read (yt-dlp exit $LASTEXITCODE)")
                    }
                    foreach ($line in $lines) {
                        $ts, $id, $ch, $title = $line -split $sep, 4
                        if ($ts -notmatch '^\d+$') { continue }
                        New-Lead $source ([DateTimeOffset]::FromUnixTimeSeconds([long]$ts)) "$title ($ch)" "https://www.youtube.com/watch?v=$id" $null
                    }
                }
                $global:LASTEXITCODE = 0
                $ErrorActionPreference = 'Stop'
            }
        }
        if ($partFail -and !$partOk) { throw "all $partFail requests failed" }
        $picked = @(if ($leads) {
            $sorted = if ($source -in $snapshotSources) { @($leads) }
                else { @([Linq.Enumerable]::OrderByDescending([object[]] $leads, $byTime)) }
            # Open-ended feeds (HN Broad, Lobsters, Feeds, V2EXWide, RedditWide) keep a wider pool without keyword prefix truncation.
            $isWideSource = ($source -in 'HN Broad', 'Lobsters', 'Feeds') -or ($source -eq 'V2EX' -and $V2EXWide) -or ($source -eq 'Reddit' -and $RedditWide)
            $cap = if ($source -eq 'Reddit' -and $RedditWide) { [math]::Max($take, $sorted.Count) }
                   elseif ($isWideSource) { [math]::Max($take, 60) }
                   else { $take }
            if ($terms -and !$isWideSource) {
                $match = @($sorted | Where-Object Title -match $wanted | Select-Object -First ([math]::Floor($cap * 2 / 3)))
                $rest = @($sorted | Where-Object { $_ -notin $match } | Select-Object -First ($cap - $match.Count))
                $sorted | Where-Object { $_ -in $match -or $_ -in $rest }
            } else { $sorted | Select-Object -First $cap }
        })
        if ($OutDir) {
            if (!(Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
            $OutDir = (Resolve-Path -LiteralPath $OutDir).Path   # [IO.File] resolves relative paths against the process directory
            $slug = ($source.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
            $shard = Join-Path $OutDir "discover-$slug.json"
            # A later run into the same folder (e.g. a second sample the same day) adds to the shard instead of
            # replacing it: union by Url, window widened. 2026-11-27: a rerun had wiped the morning's shards.
            $all = @($picked); $from = $start; $to = $end
            if (Test-Path -LiteralPath $shard) {
                $text = [IO.File]::ReadAllText($shard, [Text.Encoding]::UTF8)
                $old = if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $text | ConvertFrom-Json -DateKind String } else { $text | ConvertFrom-Json }   # -DateKind: 7.5+
                $all += @($old.leads | Where-Object { $_ })
                if ([DateTimeOffset]::Parse([string]$old.since) -lt $from) { $from = [DateTimeOffset]::Parse([string]$old.since) }
                if ([DateTimeOffset]::Parse([string]$old.until) -gt $to) { $to = [DateTimeOffset]::Parse([string]$old.until) }
            }
            $have = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)   # new first, so a lead keeps its newest copy
            $all = @($all | Where-Object { $have.Add([string] $_.Url) })
            $doc = [ordered]@{
                source = $source; since = $from.ToUniversalTime().ToString('o'); until = $to.ToUniversalTime().ToString('o')
                fetchedUtc = [DateTimeOffset]::UtcNow.ToString('o'); interest = @($Interest); leads = $all
            }
            # Write then rename so a crash never leaves a half shard.
            [IO.File]::WriteAllText("$shard.partial", (ConvertTo-Json -InputObject $doc -Depth 5), [Text.UTF8Encoding]::new($false))
            Move-Item -LiteralPath "$shard.partial" -Destination $shard -Force
        }
        $picked
        $successfulFeeds++
        if ($partFail -gt 0) { $partialSources.Add($source) } else { $succeededSources.Add($source) }
    } catch {
        $global:LASTEXITCODE = 0
        $failedSources.Add($source)
        Write-Warning "$source unavailable: $($_.Exception.Message)"
    }
}
if ($OutDir) {
    if (!(Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
    $OutDir = (Resolve-Path -LiteralPath $OutDir).Path
    # Named sample-summary.json (not discover-*.json) so merge-leads.ps1 never mistakes it for a source shard.
    # Written even when all feeds fail so an earlier complete=true summary is never left stale.
    # When -Sources targets specific feeds, merge into an existing summary instead of erasing unrelated failures,
    # and never mark a targeted run into an empty folder as complete.
    $summaryPath = Join-Path $OutDir 'sample-summary.json'
    $isTargeted = $PSBoundParameters.ContainsKey('Sources')
    $sumSince = $start
    $sumUntil = $end
    $sumSucceeded = @($succeededSources)
    $sumPartial = @($partialSources)
    $sumFailed = @($failedSources)
    $sumNotes = @($partialNotes)
    $sumTargeted = $isTargeted
    if ($isTargeted -and (Test-Path -LiteralPath $summaryPath)) {
        try {
            $oldText = [IO.File]::ReadAllText($summaryPath, [Text.Encoding]::UTF8)
            $oldSum = if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $oldText | ConvertFrom-Json -DateKind String } else { $oldText | ConvertFrom-Json }
            $retried = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($s in $selectedSources) { [void]$retried.Add($s) }
            $keep = { param($arr) @($arr | Where-Object { $_ -and !$retried.Contains([string]$_) } | ForEach-Object { [string]$_ }) }
            $sumSucceeded = @(@(& $keep $oldSum.succeeded) + @($succeededSources) | Select-Object -Unique)
            $sumPartial = @(@(& $keep $oldSum.partial) + @($partialSources) | Select-Object -Unique)
            $sumFailed = @(@(& $keep $oldSum.failed) + @($failedSources) | Select-Object -Unique)
            # Notes start with the source name; keep those of sources this targeted run did not retry.
            # Longest name wins so a 'HN Broad ...' note is not taken for HN's.
            $allSourceNames = @($sourceMap.Values | Select-Object -Unique | Sort-Object Length -Descending)
            $sumNotes = @(@($oldSum.partialNotes | Where-Object {
                $n = [string]$_
                $owner = @($allSourceNames | Where-Object { $n.StartsWith("$_ ") })[0]
                $n -and !($owner -and $retried.Contains($owner))
            }) + @($partialNotes))
            if ($oldSum.since) {
                $oldSince = [DateTimeOffset]::Parse([string]$oldSum.since)
                if ($oldSince -lt $sumSince) { $sumSince = $oldSince }
            }
            if ($oldSum.until) {
                $oldUntil = [DateTimeOffset]::Parse([string]$oldSum.until)
                if ($oldUntil -gt $sumUntil) { $sumUntil = $oldUntil }
            }
            $sumTargeted = [bool]$oldSum.targeted
        } catch {
            $sumTargeted = $true
        }
    }
    $summaryDoc = [ordered]@{
        since = $sumSince.ToUniversalTime().ToString('o'); until = $sumUntil.ToUniversalTime().ToString('o')
        fetchedUtc = [DateTimeOffset]::UtcNow.ToString('o'); interest = @($Interest)
        succeeded = @($sumSucceeded); partial = @($sumPartial); failed = @($sumFailed)
        partialNotes = @($sumNotes | Select-Object -First 20)
        targeted = $sumTargeted
        complete = (!$sumTargeted -and $sumSucceeded.Count -gt 0 -and $sumFailed.Count -eq 0 -and $sumPartial.Count -eq 0)
    }
    [IO.File]::WriteAllText("$summaryPath.partial", (ConvertTo-Json -InputObject $summaryDoc -Depth 5), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath "$summaryPath.partial" -Destination $summaryPath -Force
}
if (!$successfulFeeds) { throw 'All feeds failed. Retry or open the source sites directly.' }
# Clear any leftover native tool exit code (e.g., failed yt-dlp on YouTube) when other feeds succeeded (2026-12-03 heartbeat stall fix).
$global:LASTEXITCODE = 0
