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
    [string[]] $YouTubeQuery = @('claude code', 'codex cli', 'AI agent skills', 'MCP server'),
    # -HNStories adds ordinary HN stories found by keyword relevance (points >= 3), not only Show HN.
    # 2026-11-27 against last30days, 7-day window: 6 queries found all 6 of its HN-based leads, which had 4-13 points
    # and never reach the front page. About 36 stories a day; newest first within -Limit.
    [switch] $HNStories,
    [string[]] $HNQuery = @('coding agent', 'AI agents', 'claude code', 'codex', 'MCP', 'agent skills'),
    # -Reddit reads the public Arctic Shift archive (no account; Reddit itself answered 403 to last30days on 2026-11-27).
    # The archive rate-limits bursts ("Timeout. Maybe slow down a bit"), so requests are spaced 1 s apart.
    [switch] $Reddit,
    [string[]] $Subreddit = @('LocalLLaMA', 'ClaudeAI', 'ChatGPTCoding', 'ClaudeCode'),
    # Also write each source's leads to <OutDir>/discover-<source>.json as soon as that source succeeds.
    # A failed source leaves its previous shard untouched; merge with tools/merge-leads.ps1.
    [string] $OutDir = '',
    # Maximum Algolia pages to fetch per ordinary HN keyword.
    [ValidateRange(1, 2147483647)] [int] $HNPageBudget = 5,
    [switch] $GitHubTrending,
    [string[]] $GitHubTrendingSince = @('daily','weekly','monthly'),
    [switch] $SkillsTrending,
    [switch] $Trendshift,
    [string[]] $Sources = @()
)

$ErrorActionPreference = 'Stop'
if ($Since -ge $Until) { throw 'Since must be earlier than Until.' }
$start = $Since.ToUniversalTime()
$end = $Until.ToUniversalTime()
$snapshotSources = 'GitHub Trending', 'skills.sh Trending', 'Trendshift'   # kept in page order, fetch-time stamps

function Read-Feed([string] $Uri) {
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
        try { $nodes = @(ConvertFrom-Json -InputObject $raw) } catch { continue }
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

function New-Lead($Source, [DateTimeOffset] $Time, $Title, $Url, $Project) {
    if ($Time -ge $start -and $Time -lt $end -and $Title -and $Url) {
        $format = 'yyyy-MM-ddTHH:mm:ssZ'
        if ($Source -in $snapshotSources -and [DateTimeOffset]::FromUnixTimeSeconds($Time.ToUnixTimeSeconds()) -lt $start) {
            $format = 'yyyy-MM-ddTHH:mm:ss.fffffffZ'
        }
        [pscustomobject]@{
            Source = $Source
            TimeUtc = $Time.UtcDateTime.ToString($format)
            Title = $Title
            Url = $Url
            Project = $Project
        }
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
}
if ($PSBoundParameters.ContainsKey('Sources')) {
    if ($HNStories -or $Reddit -or $YouTube -or $GitHubTrending -or $SkillsTrending -or $Trendshift) {
        throw 'Do not combine -Sources with source switches (-HNStories, -Reddit, -YouTube, -GitHubTrending, -SkillsTrending, -Trendshift).'
    }
    $requested = @($Sources | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if (!$requested.Count) {
        throw 'Sources is empty; give one or more of: Show HN, HF Daily Papers, V2EX, HN, Reddit, YouTube, GitHub Trending, skills.sh Trending, Trendshift.'
    }
    $selectedList = [Collections.Generic.List[string]]::new()
    $seenSources = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($token in $requested) {
        $key = ($token.ToLowerInvariant() -replace '\s+', ' ')
        if (!$sourceMap.ContainsKey($key)) {
            throw "Unknown source '$token'. Valid sources: Show HN, HF Daily Papers, V2EX, HN, Reddit, YouTube, GitHub Trending, skills.sh Trending, Trendshift."
        }
        $canonical = $sourceMap[$key]
        if ($seenSources.Add($canonical)) { $selectedList.Add($canonical) }
    }
    $selectedSources = $selectedList.ToArray()
} else {
    $selectedSources = @('Show HN', 'HF Daily Papers', 'V2EX')
    if ($HNStories) { $selectedSources += 'HN' }
    if ($Reddit) { $selectedSources += 'Reddit' }
    if ($YouTube) { $selectedSources += 'YouTube' }
    if ($GitHubTrending) { $selectedSources += 'GitHub Trending' }
    if ($SkillsTrending) { $selectedSources += 'skills.sh Trending' }
    if ($Trendshift) { $selectedSources += 'Trendshift' }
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
                    try { $papers = Read-Feed "https://huggingface.co/api/daily_papers?date=$($day.ToString('yyyy-MM-dd'))" } catch { Write-Warning "$source $($day.ToString('yyyy-MM-dd')) failed: $($_.Exception.Message)"; $partFail++; continue }; $partOk++
                    foreach ($entry in $papers) {
                        $paper = $entry.paper
                        if (!$paper.submittedOnDailyAt -or !$paper.id) { continue }
                        New-Lead $source $paper.submittedOnDailyAt $paper.title "https://huggingface.co/papers/$($paper.id)" $paper.githubRepo
                    }
                }
            }
            'V2EX' {
                $topics = Read-Feed 'https://www.v2ex.com/api/topics/show.json?node_name=create'
                foreach ($topic in $topics) {
                    $time = [DateTimeOffset]::FromUnixTimeSeconds($topic.created)
                    New-Lead $source $time $topic.title $topic.url $null
                }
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
                            Write-Warning "$source query '$q' page $page failed: $($_.Exception.Message)"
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
                        Write-Warning "$source query '$q' coverage is incomplete: page budget $HNPageBudget of $pages available pages."
                    }
                }
            }
            'Reddit' {
                # Each subreddit gets an equal share, filled by upvotes, not recency: r/ClaudeAI posts ~370 a day, so a
                # newest-first cap covered one day of a 7-day window, and its memes outvoted r/LocalLLaMA releases
                # (2026-11-27: GigaChat 4 was #12 of 700 by upvotes, outside the newest 84).
                $subs = @($Subreddit -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                $share = [math]::Max(1, [math]::Floor($take / $subs.Count))
                foreach ($sr in $subs) {
                    $before = $end.ToUnixTimeSeconds() + 1
                    $mine = [Collections.Generic.List[object]]::new()
                    for ($page = 0; $page -lt 20; $page++) {
                        Start-Sleep -Seconds 1
                        $uri = "https://arctic-shift.photon-reddit.com/api/posts/search?subreddit=$sr&after=$($start.ToUnixTimeSeconds())&before=$before&limit=100&sort=desc&fields=id,title,url,created_utc,score,num_comments"
                        try { $posts = @((Read-Feed $uri).data) } catch { Write-Warning "$source r/$sr page $page failed: $($_.Exception.Message)"; $partFail++; break }; $partOk++
                        foreach ($p in $posts) { if ($p) { $mine.Add($p) } }
                        if ($posts.Count -lt 100) { break }
                        $before = [long]$posts[-1].created_utc
                    }
                    foreach ($p in @($mine | Sort-Object { [int]$_.score } -Descending | Select-Object -First $share)) {
                        $permalink = "https://www.reddit.com/r/$sr/comments/$($p.id)/"  # permalink is not a valid archive field
                        $external = if ($p.url -and $p.url -notmatch '^https?://([a-z]+\.)?(reddit\.com|redd\.it)/') { $p.url }
                        New-Lead $source ([DateTimeOffset]::FromUnixTimeSeconds([long]$p.created_utc)) "$($p.title) [r/$sr $($p.score)]" $permalink $external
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
                    if ($LASTEXITCODE -eq 0 -or $found.Count) { $searchOk++; $partOk++ } else { $partFail++; Write-Warning "$source search '$q' failed (yt-dlp exit $LASTEXITCODE)" }
                    foreach ($id in $found) { if ($id -match '^[\w-]{11}$' -and $seen.Add($id)) { $id } }
                }
                if (!$searchOk) { $ErrorActionPreference = 'Stop'; throw 'every YouTube search failed' }
                if ($ids) {
                    $urls = @($ids | ForEach-Object { "https://www.youtube.com/watch?v=$_" })
                    $sep = [char]31  # unit separator: channel names and titles can contain '|'
                    $lines = @(yt-dlp --skip-download --no-playlist --ignore-errors --print "%(timestamp)s$sep%(id)s$sep%(channel)s$sep%(title)s" @urls 2>$null)
                    if ($LASTEXITCODE -ne 0 -or $lines.Count -lt $urls.Count) { $partFail++ }
                    foreach ($line in $lines) {
                        $ts, $id, $ch, $title = $line -split $sep, 4
                        if ($ts -notmatch '^\d+$') { continue }
                        New-Lead $source ([DateTimeOffset]::FromUnixTimeSeconds([long]$ts)) "$title ($ch)" "https://www.youtube.com/watch?v=$id" $null
                    }
                }
                $ErrorActionPreference = 'Stop'
            }
        }
        if ($partFail -and !$partOk) { throw "all $partFail requests failed" }
        $picked = @(if ($leads) {
            $sorted = if ($source -in $snapshotSources) { @($leads) }
                else { @([Linq.Enumerable]::OrderByDescending([object[]] $leads, $byTime)) }
            if ($terms) {
                $match = @($sorted | Where-Object Title -match $wanted | Select-Object -First ([math]::Floor($take * 2 / 3)))
                $rest = @($sorted | Where-Object { $_ -notin $match } | Select-Object -First ($take - $match.Count))
                $sorted | Where-Object { $_ -in $match -or $_ -in $rest }
            } else { $sorted | Select-Object -First $take }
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
        targeted = $sumTargeted
        complete = (!$sumTargeted -and $sumSucceeded.Count -gt 0 -and $sumFailed.Count -eq 0 -and $sumPartial.Count -eq 0)
    }
    [IO.File]::WriteAllText("$summaryPath.partial", (ConvertTo-Json -InputObject $summaryDoc -Depth 5), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath "$summaryPath.partial" -Destination $summaryPath -Force
}
if (!$successfulFeeds) { throw 'All feeds failed. Retry or open the source sites directly.' }
