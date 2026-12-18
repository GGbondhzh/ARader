# Exercise the collector with fixed replies and this PowerShell's real HTTP parameter binder.
# -Trendshift covers a daily snapshot (5/5 repos in the 2026-11-29 check); sample once daily to build history.
[CmdletBinding()]
param([string] $Collector)

$ErrorActionPreference = 'Stop'
if (!$Collector) { $Collector = Join-Path $PSScriptRoot 'discover.ps1' }
$Collector = (Resolve-Path -LiteralPath $Collector).Path
$since = [DateTimeOffset]'2026-01-01T23:59:58Z'
$until = $since.AddSeconds(4)
$epoch = $since.ToUnixTimeSeconds()
$offsets = 4, 2, 2, 2, 0, -1
$names = 'end', 'z', 'a', 'm', 'start', 'early'
$hn = @()
$hf = @{}
$v2 = @()
for ($i = 0; $i -lt $names.Count; $i++) {
    $name = $names[$i]
    $time = $since.AddSeconds($offsets[$i])
    $hn += @{ created_at_i = $epoch + $offsets[$i]; title = "hn-$name"; objectID = $name; url = "https://example.org/hn/$name" }
    $day = $time.UtcDateTime.ToString('yyyy-MM-dd')
    $hf[$day] += @(@{ paper = @{ id = $name; title = "hf-$name"; submittedOnDailyAt = $time.ToString('o'); githubRepo = "https://example.org/hf/$name" } })
    $v2 += @{ created = $epoch + $offsets[$i]; title = "v2-$name"; url = "https://example.org/v2/$name" }
}

# An HTTP error that carries a status code the way Invoke-RestMethod/Invoke-WebRequest errors do (Exception.Response.StatusCode).
class FixtureHttpError : Exception {
    [object] $Response
    FixtureHttpError([int] $Code) : base("Fixture HTTP $Code") { $this.Response = [pscustomobject]@{ StatusCode = $Code } }
}
# discover.ps1 waits 5/15/30 s between feed retries; record the waits instead of sleeping.
$sleeps = [Collections.Generic.List[double]]::new()
function Start-Sleep { param([double] $Seconds, [int] $Milliseconds) $sleeps.Add($Seconds) }
$hfStatus = @{}        # date -> HTTP status the HF fixture answers with
$hnFlakyPages = @{}    # HN page -> failures left before it answers
$hfRequestedDays = [Collections.Generic.List[string]]::new()
function Get-FixtureReply([uri] $Address, [string] $CommandName) {
    if ($unavailable -contains $Address.Host) { throw "Fixture feed unavailable: $($Address.Host)" }
    if ($Address.Host -eq 'github.com') {
        if ($CommandName -ne 'Invoke-WebRequest' -or $Address.AbsolutePath -ne '/trending' -or
            $Address.Query -notmatch '^\?since=(daily|weekly|monthly)$') { throw "Unexpected Trending request: $Address" }
        $period = $Matches[1]
        $trendingRequests.Add($period)
        if (!$trendingHtml.ContainsKey($period)) { throw "Fixture Trending $period unavailable" }
        $bytes = [Text.Encoding]::UTF8.GetBytes($trendingHtml[$period])
        return [pscustomobject]@{
            RawContentStream = [IO.MemoryStream]::new($bytes)
            Content = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        }
    }
    if ($Address.Host -eq 'www.skills.sh') {
        if ($CommandName -ne 'Invoke-WebRequest' -or $Address.AbsolutePath -ne '/trending') { throw "Unexpected skills.sh request: $Address" }
        $bytes = [Text.Encoding]::UTF8.GetBytes($skillsTrendingHtml)
        return [pscustomobject]@{
            RawContentStream = [IO.MemoryStream]::new($bytes)
            Content = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        }
    }
    if ($Address.Host -eq 'trendshift.io') {
        if ($CommandName -ne 'Invoke-WebRequest' -or $Address.PathAndQuery -ne '/') { throw "Unexpected Trendshift request: $Address" }
        $trendshiftRequests.Add($Address)
        $bytes = [Text.Encoding]::UTF8.GetBytes($trendshiftHtml)
        return [pscustomobject]@{ RawContentStream = [IO.MemoryStream]::new($bytes) }
    }
    if ($Address.Host -eq 'feeds.example') {
        $key = $Address.AbsolutePath
        if (!$feedXmlMap.ContainsKey($key)) { throw "Fixture feed $key unavailable" }
        $bytes = [Text.Encoding]::UTF8.GetBytes($feedXmlMap[$key])
        return [pscustomobject]@{ RawContentStream = [IO.MemoryStream]::new($bytes) }
    }
    $payload = switch ($Address.Host) {
        'hn.algolia.com' {
            if ($Address.AbsolutePath -eq '/api/v1/search') {
                if ($Address.Query -notmatch '[?&]page=(\d+)') { throw 'Missing HN page' }
                $page = [int] $Matches[1]
                $hnRequestedPages.Add($page)
                if ($page -eq $hnFailedPage) { throw "Fixture HN page $page unavailable" }
                if ($hnFlakyPages[$page] -gt 0) { $hnFlakyPages[$page]--; throw "Fixture HN page $page timed out" }
                @{ hits = @($hnStoryPages[$page]); nbPages = $hnPageCount }
            } elseif ($Address.Query -match 'tags=story') {
                @{ hits = $hnBroadFixture }
            } else {
                @{ hits = $hn }
            }
        }
        'lobste.rs' { $lobstersFixture }
        'huggingface.co' {
            if ($Address.Query -notmatch '[?&]date=(\d{4}-\d{2}-\d{2})') { throw 'Missing HF date' }
            $hfRequestedDays.Add($Matches[1])
            if ($hfStatus[$Matches[1]]) { throw [FixtureHttpError]::new($hfStatus[$Matches[1]]) }
            $hf[$Matches[1]]
        }
        'www.v2ex.com' { $v2 }
        'api.juejin.cn' {
            if ($Address.AbsolutePath -ne '/content_api/v1/content/article_rank' -or $Address.Query -notmatch '[?&]type=hot') { throw "Unexpected Juejin request: $Address" }
            $juejinRequests.Add($Address)
            $juejinFixture
        }
        default { throw "Unexpected fixture URI: $Address" }
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 5 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $encoding = if ($PSVersionTable.PSVersion.Major -eq 5) { [Text.Encoding]::GetEncoding(28591) } else { [Text.Encoding]::UTF8 }
    $content = $encoding.GetString($bytes)
    if ($CommandName -eq 'Invoke-WebRequest') {
        return [pscustomobject]@{
            RawContentStream = [IO.MemoryStream]::new($bytes)
            Headers = @{ 'Content-Type' = 'application/json' }
            Content = $content
        }
    }
    ConvertFrom-Json -InputObject $content
}
foreach ($commandName in 'Invoke-RestMethod', 'Invoke-WebRequest') {
    $http = Get-Command "Microsoft.PowerShell.Utility\$commandName"
    $metadata = [System.Management.Automation.CommandMetadata]::new($http)
    $binding = [System.Management.Automation.ProxyCommand]::GetCmdletBindingAttribute($metadata)
    $parameters = [System.Management.Automation.ProxyCommand]::GetParamBlock($metadata)
    $fixture = [scriptblock]::Create("$binding`nparam($parameters)`nGet-FixtureReply `$Uri '$commandName'")
    Set-Item "Function:$commandName" $fixture
}

function Run-Collector([int] $Limit = 10, [string[]] $unavailable = @()) {
    & $Collector -Since $since -Until $until -Limit $Limit -WarningAction SilentlyContinue
}
function Check($Label, [scriptblock] $Test) {
    try {
        if (!(& $Test)) { throw 'Unexpected result' }
        "PASS $Label"
    } catch {
        $script:failures++
        "FAIL $Label -- $($_.Exception.Message)"
    }
}
$failures = 0
$hosts = 'hn.algolia.com', 'huggingface.co', 'www.v2ex.com'
$sources = 'Show HN', 'HF Daily Papers', 'V2EX'
$prefixes = 'hn', 'hf', 'v2'
$links = 'https://news.ycombinator.com/item?id=', 'https://huggingface.co/papers/', 'https://example.org/v2/'
Check 'All sources emit the expected fields and include only [Since, Until)' {
    $rows = @(Run-Collector)
    if ($rows.Count -ne 12) { throw "Expected 12 rows, got $($rows.Count)" }
    for ($i = 0; $i -lt $sources.Count; $i++) {
        foreach ($suffix in 'z', 'a', 'm', 'start') {
            $title = "$($prefixes[$i])-$suffix"
            $match = @($rows | Where-Object { $_.Source -eq $sources[$i] -and $_.Title -ceq $title })
            if ($match.Count -ne 1) { throw "Missing or duplicate $title" }
            $row = $match[0]
            $expectedTime = if ($suffix -eq 'start') { '2026-01-01T23:59:58Z' } else { '2026-01-02T00:00:00Z' }
            $project = if ($i -lt 2) { "https://example.org/$($prefixes[$i])/$suffix" }
            if ('Project' -notin $row.PSObject.Properties.Name -or $row.Project -cne $project -or
                $row.Url -cne ($links[$i] + $suffix) -or $row.TimeUtc -cne $expectedTime) { throw "Bad fields on $title" }
        }
    }
    $true
}
Check 'Limit is per source and newest HF ties keep submission order' {
    $rows = @(Run-Collector -Limit 2)
    foreach ($source in $sources) {
        $group = @($rows | Where-Object Source -eq $source)
        if ($group.Count -ne 2 -or @($group | Where-Object TimeUtc -ne '2026-01-02T00:00:00Z').Count) { throw "Bad limit or sort for $source" }
        if ($source -eq 'HF Daily Papers' -and ($group.Title -join ',') -cne 'hf-z,hf-a') { throw 'Changed HF tie order' }
    }
    $rows.Count -eq 6
}
Check 'Each individual failed feed preserves both other feeds' {
    for ($i = 0; $i -lt $hosts.Count; $i++) {
        $rows = @(Run-Collector -unavailable $hosts[$i])
        foreach ($source in $sources) {
            $expected = if ($source -eq $sources[$i]) { 0 } else { 4 }
            if (@($rows | Where-Object Source -eq $source).Count -ne $expected) { throw "Wrong count for $source with $($hosts[$i]) down" }
        }
    }
    $true
}
Check 'All feeds failing raises a terminating error' {
    try { $null = Run-Collector -unavailable $hosts } catch { return $_.Exception.Message -match 'All feeds failed' }
    $false
}
Check 'Both empty and reversed windows raise a range error' {
    foreach ($end in $since, $since.AddSeconds(-1)) {
        try { $null = & $Collector -Since $since -Until $end -WarningAction SilentlyContinue }
        catch { if ($_.Exception.Message -match 'Since must be earlier than Until') { continue }; throw }
        return $false
    }
    $true
}
Check 'UTF-8 JSON without a charset preserves a Chinese title' {
    $title = -join ([char[]](0x4E2D, 0x6587, 0x6807, 0x9898))
    $v2[1].title = $title
    $row = @(Run-Collector | Where-Object Url -eq 'https://example.org/v2/z')
    $row.Count -eq 1 -and $row[0].Title -ceq $title
}
Check 'Interest takes two thirds of slots, keeps an unfiltered share, and leaves order by time' {
    $rows = @(& $Collector -Since $since -Until $until -Limit 3 -Interest 'm,start' -WarningAction SilentlyContinue)
    foreach ($source in $sources) {   # by link: the previous check renamed one title
        $got = @($rows | Where-Object Source -eq $source | ForEach-Object { ($_.Url -split '[=/]')[-1] }) -join ','
        if ($got -cne 'z,m,start') { throw "Got $got" }
    }
    $none = @(& $Collector -Since $since -Until $until -Limit 3 -Interest 'nothing' -WarningAction SilentlyContinue)
    $part = @(& $Collector -Since $since -Until $until -Limit 3 -Interest 'tart' -WarningAction SilentlyContinue)
    $none.Count -eq 9 -and 'hn-start' -notin $part.Title
}
Check 'Shards: a source failing on rerun keeps its last shard, and the merge has no duplicates' {
    $v2[1].title = 'v2-z'   # undo the Chinese-title check
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-shards-" + [guid]::NewGuid().ToString('N'))
    $ledger = Join-Path $dir 'ledger.jsonl'
    try {
        $null = & $Collector -Since $since -Until $until -Limit 10 -OutDir $dir -WarningAction SilentlyContinue
        $names = @(Get-ChildItem -LiteralPath $dir -Filter 'discover-*.json' | ForEach-Object Name | Sort-Object)
        if (($names -join ',') -cne 'discover-hf-daily-papers.json,discover-show-hn.json,discover-v2ex.json') { throw "Shards: $($names -join ',')" }
        $before = Get-Content -LiteralPath (Join-Path $dir 'discover-v2ex.json') -Raw
        # Mark one HN lead as already known through its GitHub-style project key.
        Set-Content -LiteralPath $ledger -Value '{"key":"example.org/hn/z","status":"read"}' -Encoding utf8
        $unavailable = @('www.v2ex.com')
        $null = & $Collector -Since $since -Until $until -Limit 10 -OutDir $dir -WarningAction SilentlyContinue
        $unavailable = @()
        if ((Get-Content -LiteralPath (Join-Path $dir 'discover-v2ex.json') -Raw) -cne $before) { throw 'Failed source overwrote its shard' }
        if (@(Get-ChildItem -LiteralPath $dir -Filter '*.partial').Count) { throw 'Left a partial file' }
        $merged = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger)
        $keys = @($merged | ForEach-Object Key)
        if ($keys.Count -ne 12 -or @($keys | Select-Object -Unique).Count -ne 12) { throw "Merged $($keys.Count) rows, $(@($keys | Select-Object -Unique).Count) unique" }
        $hnz = @($merged | Where-Object Key -eq 'example.org/hn/z')
        if ($hnz.Count -ne 1 -or !$hnz[0].Known -or $merged[-1].Key -ne 'example.org/hn/z') { throw 'Known lead not flagged or not ranked last' }
        if (@($merged | Where-Object { $_.TimeUtc -isnot [string] -or $_.TimeUtc -notmatch 'Z$' }).Count) { throw 'TimeUtc lost its ISO string form' }
        Test-Path -LiteralPath (Join-Path $dir 'merged.json')
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'A multi-day window with a large -Limit does not trip the parameter range' {
    # 2026-11-27 regression: scaling -Limit by days in place threw for -Limit 100 over 7 days.
    $rows = @(& $Collector -Since $since.AddDays(-7) -Until $until -Limit 100 -WarningAction SilentlyContinue)
    # HN and V2EX give 5 each; the HF fixture answers null for empty days, which 5.1 cannot parse (real API: []).
    if ($rows.Count -lt 10) { throw "got $($rows.Count): $(($rows | Group-Object Source | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' ')" }
    $true
}
Check 'Every tools/*.ps1 stays ASCII unless line 1 is #Requires -Version 7' {
    # 5.1 reads BOM-less UTF-8 as ANSI; 2026-11-27 Chinese regex terms in merge-leads.ps1 broke parsing there.
    # 2026-12-04: was a hand-kept list of 22 names that had drifted from the "keep ASCII" headers (no-prose experiment);
    # now every script is covered by default and only scripts 5.1 refuses to run anyway are exempt.
    foreach ($file in Get-ChildItem -Path (Join-Path $PSScriptRoot '*.ps1') -File) {
        $lines = [IO.File]::ReadAllLines($file.FullName)
        if ($lines.Count -and $lines[0] -match '^#Requires -Version 7') { continue }
        for ($n = 0; $n -lt $lines.Count; $n++) {
            if ($lines[$n] -match '[^\x00-\x7F]') {
                throw ("$($file.Name) line $($n + 1) has non-ASCII text. Windows PowerShell 5.1 reads BOM-less UTF-8 as ANSI and fails to parse the file. " +
                    'Write Chinese as \uXXXX escapes (from PowerShell build the backslash with [char]92; the Claude Edit tool turns \u escapes back into characters), ' +
                    'or put #Requires -Version 7 on line 1 if the script never runs in 5.1.')
            }
        }
    }
    $true
}
Check 'A second run into the same folder adds to the shards instead of replacing them' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-append-" + [guid]::NewGuid().ToString('N'))
    try {
        $null = & $Collector -Since $since -Until $since.AddSeconds(2) -Limit 10 -OutDir $dir -WarningAction SilentlyContinue
        $first = @((Get-Content -LiteralPath (Join-Path $dir 'discover-show-hn.json') -Raw | ConvertFrom-Json).leads).Count
        $null = & $Collector -Since $since.AddSeconds(2) -Until $until -Limit 10 -OutDir $dir -WarningAction SilentlyContinue
        $doc = Get-Content -LiteralPath (Join-Path $dir 'discover-show-hn.json') -Raw | ConvertFrom-Json
        $urls = @($doc.leads | ForEach-Object Url)
        if ($first -lt 1 -or $urls.Count -le $first -or @($urls | Select-Object -Unique).Count -ne $urls.Count) { throw "first $first, after $($urls.Count)" }
        [DateTimeOffset]::Parse([string]$doc.since) -eq $since -and [DateTimeOffset]::Parse([string]$doc.until) -eq $until
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'Ordinary HN pages stop at nbPages or the budget and survive a failed page' {
    $hnStoryPages = @{}
    foreach ($page in 0..5) {
        $hnStoryPages[$page] = @{ created_at_i = $epoch; title = "story-$page"; objectID = "story-$page"; points = 3 }
    }
    $hnRequestedPages = [Collections.Generic.List[int]]::new()
    $hnPageCount = 3
    $argsForHn = @{ Since = $since; Until = $until; HNStories = $true; HNQuery = 'fixture'; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @argsForHn | Where-Object Source -eq 'HN')
    if (($hnRequestedPages -join ',') -cne '0,1,2' -or $rows.Count -ne 3) { throw 'Expected all three pages' }

    $hnRequestedPages.Clear()
    $hnPageCount = 6
    $rows = @(& $Collector @argsForHn -WarningVariable hnWarnings | Where-Object Source -eq 'HN')
    if (($hnRequestedPages -join ',') -cne '0,1,2,3,4' -or $rows.Count -ne 5 -or
        -not ($hnWarnings -match "query 'fixture' coverage is incomplete")) { throw 'Expected the default five-page budget and a warning' }

    $hnRequestedPages.Clear()
    $hnPageCount = 4
    $hnFailedPage = 1
    $sleeps.Clear()
    $rows = @(& $Collector @argsForHn -HNPageBudget 3 -WarningVariable hnWarnings | Where-Object Source -eq 'HN')
    # Page 1 is tried once and retried three times (5, 15, 30 s); the host then counts as down until it answers.
    if (($hnRequestedPages -join ',') -cne '0,1,1,1,1,2' -or ($sleeps -join ',') -cne '5,15,30' -or ($rows.Title -join ',') -cne 'story-0 [3],story-2 [3]' -or
        -not ($hnWarnings -match "query 'fixture' page 1 failed") -or
        -not ($hnWarnings -match 'page budget 3 of 4')) { throw 'Expected the successful pages and warnings for the failure and custom budget' }
    $true
}
Check 'HF links HN paper and repo sightings under the project key and either ledger alias' {
    $hn = @()
    $v2 = @()
    $repo = 'https://github.com/fixture/paper-code'
    $paper = 'https://arxiv.org/abs/2601.01234v2'
    $hf = @{
        '2026-01-01' = @(@{ paper = @{} })
        '2026-01-02' = @(@{ paper = @{ id = '2601.01234'; title = 'HF paper'; submittedOnDailyAt = $since.AddSeconds(2).ToString('o'); githubRepo = $repo } })
    }
    $hnRequestedPages = [Collections.Generic.List[int]]::new()
    $hnPageCount = 1
    $hnStoryPages = @{
        0 = @(
            @{ created_at_i = $epoch + 3; title = 'HN paper'; objectID = 'hn-paper'; points = 4; url = $paper }
            @{ created_at_i = $epoch + 1; title = 'HN repo'; objectID = 'hn-repo'; points = 3; url = $repo }
        )
    }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-aliases-" + [guid]::NewGuid().ToString('N'))
    $ledger = Join-Path $dir 'ledger.jsonl'
    try {
        $null = & $Collector -Since $since -Until $until -HNStories -HNQuery 'fixture' -OutDir $dir -WarningAction SilentlyContinue
        foreach ($key in 'paper:2601.01234', 'gh:fixture/paper-code', 'news.ycombinator.com/item?id=hn-paper') {
            Set-Content -LiteralPath $ledger -Value ('{"key":"' + $key + '"}') -Encoding utf8
            $rows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger)
            if ($rows.Count -ne 1) { throw "Expected one merged row, got $($rows.Count)" }
            $row = $rows[0]
            if ($row.Key -cne 'gh:fixture/paper-code' -or $row.Project -cne $repo -or $row.Title -cne 'HN paper [4]' -or
                $row.Sources.Count -ne 2 -or 'HF Daily Papers' -notin $row.Sources -or 'HN' -notin $row.Sources -or
                $row.Known -ne ($key -notlike 'news.ycombinator.com/*')) {
                throw "Incorrect merged row for ledger key ${key}: $($row | ConvertTo-Json -Compress)"
            }
            if ($key -eq 'paper:2601.01234') {
                # On the next merge, both HN rows already exist when the HF row connects their keys.
                Rename-Item -LiteralPath (Join-Path $dir 'discover-hf-daily-papers.json') -NewName 'discover-z-hf.json'
            }
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'GitHub Trending parses UTF-8, deduplicates periods by gained stars, and stays in the window' {
    $accent = [char]0xE9
    $trendingRequests = [Collections.Generic.List[string]]::new()
    $trendingHtml = @{
        daily = '<article class="Box-row"><h2><a href="/Owner/repo">Owner / repo</a></h2><p>Daily description</p><span>20 stars today</span></article>'
        weekly = '<article class="Box-row"><h2><a href="/owner/REPO">owner / REPO</a></h2><span>100 stars this week</span></article>'
        monthly = @"
<article class="Box-row">
  <h2 class="h3"><a href="/other/no-description">other / no-description</a></h2>
  <a href="/other/no-description/stargazers">9,000</a><span>900 stars this month</span>
</article>
<article class="Box-row">
  <h2 class="h3"><a href="/Owner/repo">Owner / repo</a></h2>
  <p>Caf${accent} &amp; <b>tools</b></p><span>1,234 stars this month</span>
</article>
"@
    }
    $trendingArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); GitHubTrending = $true; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @trendingArgs | Where-Object Source -eq 'GitHub Trending')
    if (($trendingRequests -join ',') -cne 'daily,weekly,monthly' -or $rows.Count -ne 2) { throw 'Expected all three periods and two repositories' }
    if ($rows[0].Title -cne "Owner/repo: Caf${accent} & tools [+1234 stars this month]" -or
        $rows[1].Title -cne 'other/no-description [+900 stars this month]' -or
        $rows[0].Url -cne 'https://github.com/Owner/repo' -or $rows[0].Project -cne $rows[0].Url) {
        throw 'Trending fields or gained-star order are incorrect'
    }
    foreach ($row in $rows) {
        $time = [DateTimeOffset]::Parse($row.TimeUtc)
        if ($time -lt $trendingArgs.Since -or $time -ge $trendingArgs.Until) { throw "Trending timestamp outside window: $time" }
    }
    $trendingHtml.Remove('weekly')
    $rows = @(& $Collector @trendingArgs -GitHubTrendingSince 'weekly,monthly' -Limit 1 -WarningVariable trendingWarnings | Where-Object Source -eq 'GitHub Trending')
    $rows.Count -eq 1 -and $rows[0].Url -ceq 'https://github.com/Owner/repo' -and
        [bool]($trendingWarnings -match 'GitHub Trending weekly failed')
}
Check 'GitHub Trending ranks and deduplicates by stars per day across periods' {
    # 2026-11-29 review: deduping by raw stars while ranking by stars/day let a repo hot today lose to its monthly row.
    $trendingRequests = [Collections.Generic.List[string]]::new()
    $trendingHtml = @{
        daily = '<article class="Box-row"><h2><a href="/hot/one">hot / one</a></h2><span>200 stars today</span></article>' +
            '<article class="Box-row"><h2><a href="/tiny/one">tiny / one</a></h2><span>1 star today</span></article>'
        weekly = '<article class="Box-row"><h2><a href="/mid/week">mid / week</a></h2><span>350 stars this week</span></article>'
        monthly = '<article class="Box-row"><h2><a href="/hot/one">hot / one</a></h2><span>1,200 stars this month</span></article>' +
            '<article class="Box-row"><h2><a href="/big/month">big / month</a></h2><span>1,800 stars this month</span></article>'
    }
    $trendingArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); GitHubTrending = $true; Limit = 10; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @trendingArgs | Where-Object Source -eq 'GitHub Trending')
    # per day: hot/one 200 (daily kept over 40 monthly), big/month 60, mid/week 50, tiny/one 1
    $want = 'hot/one [+200 stars today]', 'big/month [+1800 stars this month]', 'mid/week [+350 stars this week]', 'tiny/one [+1 stars today]'
    if (($rows.Title -join '|') -cne ($want -join '|')) { throw "Unexpected order: $($rows.Title -join ' | ')" }
    $rows = @(& $Collector @trendingArgs -GitHubTrendingSince '' -WarningVariable emptyWarnings | Where-Object Source -eq 'GitHub Trending')
    $rows.Count -eq 0 -and [bool]($emptyWarnings -match 'GitHubTrendingSince is empty')
}
Check 'skills.sh Trending parses initialSkills, deduplicates by source, keeps order, and stays in the window' {
    $skillsPayload = @(
        @{ source = 'heygen-com/hyperframes'; skillId = 'hyperframes'; name = 'hyperframes'; installs = 5000 }
        @{ source = 'heygen-com/hyperframes'; skillId = 'hyperframes-cli'; name = 'hyperframes-cli'; installs = 3000 }
        @{ source = 'docs.example.com'; skillId = 'web-skill'; name = 'web-skill [beta]'; installs = 2500 }
        @{ source = 'heygen-com/hyperframes'; skillId = 'hyperframes-render'; name = 'hyperframes-render'; installs = 1200 }
        @{ source = 'vercel-labs/skills'; skillId = 'find-skills'; name = 'find-skills'; installs = 900 }
    )
    $escaped = ((ConvertTo-Json -InputObject $skillsPayload -Compress) -replace '\\', '\\' -replace '"', '\"')
    $skillsTrendingHtml = '<html><body><script>self.__next_f.push([1,"0:{\"initialSkills\":' + $escaped + '}"])</script></body></html>'
    $skillsArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); SkillsTrending = $true; Limit = 10; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @skillsArgs -WarningVariable sw | Where-Object Source -eq 'skills.sh Trending')
    if ($rows.Count -ne 3) { throw "Expected 3 deduplicated skills, got $($rows.Count) (warnings: $($sw -join '; '))" }
    $wantTitles = @(
        'hyperframes (heygen-com/hyperframes) [5000 installs 24h, +2 more]'
        'web-skill (docs.example.com) [2500 installs 24h]'
        'find-skills (vercel-labs/skills) [900 installs 24h]'
    )
    if (($rows.Title -join '|') -cne ($wantTitles -join '|')) { throw "Unexpected titles: $($rows.Title -join ' | ')" }
    if ($rows[0].Url -cne 'https://www.skills.sh/heygen-com/hyperframes/hyperframes' -or
        $rows[1].Url -cne 'https://www.skills.sh/docs.example.com/web-skill' -or
        $rows[2].Url -cne 'https://www.skills.sh/vercel-labs/skills/find-skills') {
        throw 'Unexpected skills.sh URLs'
    }
    if ($rows[0].Project -cne 'https://github.com/heygen-com/hyperframes' -or
        $rows[1].Project -or
        $rows[2].Project -cne 'https://github.com/vercel-labs/skills') {
        throw 'Unexpected Project values'
    }
    foreach ($row in $rows) {
        $time = [DateTimeOffset]::Parse($row.TimeUtc)
        if ($time -lt $skillsArgs.Since -or $time -ge $skillsArgs.Until) { throw "skills.sh timestamp outside window: $time" }
    }
    $skillsTrendingHtml = '<html><body>no payload here</body></html>'
    $badRows = @(& $Collector @skillsArgs -WarningVariable skillsWarnings | Where-Object Source -eq 'skills.sh Trending')
    $badRows.Count -eq 0 -and [bool]($skillsWarnings -match 'skills\.sh Trending unavailable')
}
Check 'skills.sh Trending survives escaped quotes, backslashes, brackets and unicode in names, and rejects rows without ids' {
    # 2026-11-29 review: the fixture above never exercised escapes; a mis-ended scan would drop the rows after the tricky one.
    $cjk = [string][char]0x4E2D
    $skillsPayload = @(
        @{ source = 'a/tricky'; skillId = 'tricky'; name = ('] he said "hi" \ [x] ' + $cjk); installs = 50 }
        @{ source = 'b/after'; skillId = 'after'; name = 'after'; installs = 40 }
    )
    $escaped = ((ConvertTo-Json -InputObject $skillsPayload -Compress) -replace '\\', '\\' -replace '"', '\"')
    $skillsTrendingHtml = '<html><body><script>self.__next_f.push([1,"0:{\"initialSkills\":' + $escaped + ',\"other\":\"]\"}"])</script></body></html>'
    $skillsArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); SkillsTrending = $true; Limit = 10; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @skillsArgs -WarningVariable sw | Where-Object Source -eq 'skills.sh Trending')
    if (($rows.Title -join '|') -cne 'tricky (a/tricky) [50 installs 24h]|after (b/after) [40 installs 24h]') { throw "Escapes broke the scan: $($rows.Title -join ' | ') $($sw -join '; ')" }
    $skillsTrendingHtml = '<html><body><script>self.__next_f.push([1,"0:{\"initialSkills\":[{\"id\":\"x\"}]}"])</script></body></html>'
    $none = @(& $Collector @skillsArgs -WarningVariable noIdWarnings | Where-Object Source -eq 'skills.sh Trending')
    $none.Count -eq 0 -and [bool]($noIdWarnings -match 'no rows with source and skillId')
}
Check 'Trendshift reads homepage JSON-LD, preserves rank order and window, and warns on empty data' {
    $accent = [char]0xE9
    $trendshiftRequests = [Collections.Generic.List[uri]]::new()
    # Broken, empty and array ld+json blocks before the real list must be skipped (2026-11-29 review).
    $trendshiftHtml = @'
<script type="application/ld+json"></script><script type="application/ld+json">{not json</script><script type="application/ld+json">[{"@type":"Organization"}]</script>
<div hidden id="S:2"><script type="application/ld+json">
{"@context":"https://schema.org","@type":"ItemList","url":"https://trendshift.io","numberOfItems":2,"itemListElement":[
  {"@type":"ListItem","position":2,"item":{"@type":"SoftwareSourceCode","name":"a/second"}},
  {"@type":"ListItem","position":1,"url":"https://trendshift.io/repositories/42","item":{"@type":"SoftwareSourceCode","name":"z/first","description":"CafACCENT \"quote\" \\ [x]\nmore"}}
]}
</script></div>
'@
    $trendshiftHtml = $trendshiftHtml.Replace('ACCENT', [string]$accent)
    $trendshiftArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); Trendshift = $true; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @trendshiftArgs | Where-Object Source -eq 'Trendshift')
    $firstTitle = 'Caf{0} "quote" \ [x] more' -f $accent
    if ($trendshiftRequests.Count -ne 1 -or $rows.Count -ne 2 -or
        $rows[0].Title -cne "z/first: $firstTitle [Trendshift #1]" -or
        $rows[0].Url -cne 'https://trendshift.io/repositories/42' -or
        $rows[0].Project -cne 'https://github.com/z/first' -or
        $rows[1].Title -cne 'a/second [Trendshift #2]' -or
        $rows[1].Url -cne 'https://github.com/a/second' -or $rows[1].Project -cne $rows[1].Url) {
        throw 'Unexpected Trendshift rank order or fields'
    }
    foreach ($row in $rows) {
        $time = [DateTimeOffset]::Parse($row.TimeUtc)
        if ($time -lt $trendshiftArgs.Since -or $time -ge $trendshiftArgs.Until) { throw "Trendshift timestamp outside window: $time" }
    }
    $trendshiftArgs.Since = $since
    $trendshiftArgs.Until = $until
    foreach ($trendshiftHtml in '<html></html>', '<script type="application/ld+json">{"@type":"ItemList","url":"https://trendshift.io","itemListElement":[]}</script>') {
        $remaining = @(& $Collector @trendshiftArgs -WarningVariable trendshiftWarnings)
        if (!$remaining.Count -or 'Trendshift' -in $remaining.Source -or !($trendshiftWarnings -match 'Trendshift unavailable.*No repository rows')) {
            throw 'Expected a Trendshift warning and successful results from other feeds'
        }
    }
    $true
}
Check 'merge-leads ranks rows seen only on skills.sh below others, but not when another source also saw the repo' {
    # 2026-11-29: all 7 skills.sh-only rows in the unseen top 12 were promos or mirrors; they now drop 4.
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("merge-skills-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t = '2026-11-28T10:00:00Z'
        $shard = { param($name, $leads) [IO.File]::WriteAllText((Join-Path $dir "discover-$name.json"), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = $name; since = $t; until = $t; leads = @($leads) })), [Text.UTF8Encoding]::new($false)) }
        & $shard 'skills-sh-trending' @(
            [pscustomobject]@{ Source = 'skills.sh Trending'; TimeUtc = $t; Title = 'promo-skill (spam/superpowers) [9000 installs 24h]'; Url = 'https://www.skills.sh/spam/superpowers/promo-skill'; Project = 'https://github.com/spam/superpowers' }
            [pscustomobject]@{ Source = 'skills.sh Trending'; TimeUtc = $t; Title = 'real-skill (good/tool) [500 installs 24h]'; Url = 'https://www.skills.sh/good/tool/real-skill'; Project = 'https://github.com/good/tool' })
        & $shard 'github-trending' @([pscustomobject]@{ Source = 'GitHub Trending'; TimeUtc = $t; Title = 'good/tool: an AI agent tool [+50 stars today]'; Url = 'https://github.com/good/tool'; Project = 'https://github.com/good/tool' })
        & $shard 'show-hn' @([pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Show HN: My agent skill'; Url = 'https://news.ycombinator.com/item?id=1'; Project = $null })   # discussion only: scores below the promo without the penalty
        $ledger = Join-Path $dir 'ledger.jsonl'; Set-Content $ledger '' -Encoding ascii
        $rows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger)
        $order = @($rows | ForEach-Object { $_.Title })
        $promo = [array]::IndexOf($order, 'promo-skill (spam/superpowers) [9000 installs 24h]'); $hn = [array]::IndexOf($order, 'Show HN: My agent skill')
        $good = @($rows | ForEach-Object { $_.Sources -contains 'GitHub Trending' }).IndexOf($true)
        $promo -eq ($order.Count - 1) -and $good -ge 0 -and $hn -ge 0 -and $good -lt $promo -and $hn -lt $promo
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'discover writes sample-summary.json with per-source status and complete flag without breaking merge-leads' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-summary-" + [guid]::NewGuid().ToString('N'))
    try {
        $unavailable = @()
        $null = & $Collector -Since $since -Until $until -Limit 5 -OutDir $dir -WarningAction SilentlyContinue
        $s1 = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        $unavailable = @('www.v2ex.com')
        $null = & $Collector -Since $since -Until $until -Limit 5 -OutDir $dir -WarningAction SilentlyContinue
        $s2 = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        $ledger = Join-Path $dir 'ledger.jsonl'; Set-Content $ledger '' -Encoding ascii
        $merged = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger)
        $s1.complete -eq $true -and @($s1.failed).Count -eq 0 -and $s2.complete -eq $false -and (@($s2.failed) -contains 'V2EX') -and $merged.Count -gt 0
    } finally { $unavailable = @(); Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'A timed-out HN page is retried and the sample stays complete' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-retry-" + [guid]::NewGuid().ToString('N'))
    try {
        $hnStoryPages = @{ 0 = @{ created_at_i = $epoch; title = 'story-0'; objectID = 'story-0'; points = 3 } }
        $hnRequestedPages = [Collections.Generic.List[int]]::new()
        $hnPageCount = 1; $hnFailedPage = -1; $hnFlakyPages = @{ 0 = 2 }
        $sleeps.Clear()
        $rows = @(& $Collector -Since $since -Until $until -HNStories -HNQuery 'fixture' -OutDir $dir -WarningAction SilentlyContinue | Where-Object Source -eq 'HN')
        $sum = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        if ($rows.Count -ne 1 -or ($hnRequestedPages -join ',') -cne '0,0,0' -or ($sleeps -join ',') -cne '5,15' -or
            !$sum.complete -or @($sum.partial).Count) { throw "pages $($hnRequestedPages -join ','); sleeps $($sleeps -join ','); $($sum | ConvertTo-Json -Compress)" }
        $true
    } finally { $hnFlakyPages = @{}; Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'HF 400 for the not-yet-published end day is skipped; 400 for an earlier day is partial with a note and no retry' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-hf400-" + [guid]::NewGuid().ToString('N'))
    try {
        $hfRequestedDays = [Collections.Generic.List[string]]::new()
        $hfStatus = @{ '2026-01-02' = 400 }
        $sleeps.Clear()
        $rows = @(& $Collector -Since $since -Until $until -Sources 'HF Daily Papers' -OutDir $dir -WarningAction SilentlyContinue)
        $sum = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        if (($hfRequestedDays -join ',') -cne '2026-01-02,2026-01-01' -or $sleeps.Count -or
            ($rows.Title -join ',') -cne 'hf-start' -or (@($sum.succeeded) -join ',') -cne 'HF Daily Papers' -or @($sum.partialNotes).Count) {
            throw "end day: days $($hfRequestedDays -join ','); rows $($rows.Title -join ','); $($sum | ConvertTo-Json -Compress)"
        }
        Remove-Item -LiteralPath $dir -Recurse -Force
        $hfStatus = @{ '2026-01-01' = 400 }
        $rows = @(& $Collector -Since $since -Until $until -Sources 'HF Daily Papers' -OutDir $dir -WarningAction SilentlyContinue)
        $sum = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        if ($sleeps.Count -or (@($sum.partial) -join ',') -cne 'HF Daily Papers' -or
            @($sum.partialNotes).Count -ne 1 -or !([string]$sum.partialNotes[0]).StartsWith('HF Daily Papers 2026-01-01 failed: ')) {
            throw "earlier day: sleeps $($sleeps -join ','); $($sum | ConvertTo-Json -Compress)"
        }
        $true
    } finally { $hfStatus = @{}; Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'A targeted retry of HN replaces HN notes but keeps HN Broad and Reddit notes' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-notes-" + [guid]::NewGuid().ToString('N'))
    try {
        $null = New-Item -ItemType Directory -Path $dir
        $old = [ordered]@{ since = $since.ToString('o'); until = $until.ToString('o'); succeeded = @('Show HN'); partial = @('HN', 'HN Broad', 'Reddit'); failed = @()
            partialNotes = @("HN query 'x' page 0 failed: t", 'HN Broad page 1 failed: t', 'Reddit r/a page 0: 422'); targeted = $false; complete = $false }
        [IO.File]::WriteAllText((Join-Path $dir 'sample-summary.json'), (ConvertTo-Json -InputObject $old -Depth 5), [Text.UTF8Encoding]::new($false))
        $hnStoryPages = @{ 0 = @{ created_at_i = $epoch; title = 'story-0'; objectID = 'story-0'; points = 3 } }
        $hnRequestedPages = [Collections.Generic.List[int]]::new()
        $hnPageCount = 1; $hnFailedPage = -1
        $null = & $Collector -Since $since -Until $until -Sources 'HN' -HNQuery 'fixture' -OutDir $dir -WarningAction SilentlyContinue
        $sum = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
        if ((@($sum.partialNotes) -join '|') -cne 'HN Broad page 1 failed: t|Reddit r/a page 0: 422' -or (@($sum.partial) -join ',') -cne 'HN Broad,Reddit') {
            throw ($sum | ConvertTo-Json -Compress)
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'Sources selects only the requested feeds, maps aliases, deduplicates, and rejects unknown or mixed input' {
    # Restore clean fixtures in case earlier checks mutated them
    $v2 = @(for ($i = 0; $i -lt $names.Count; $i++) { @{ created = $epoch + $offsets[$i]; title = "v2-$($names[$i])"; url = "https://example.org/v2/$($names[$i])" } })
    $hn = @(for ($i = 0; $i -lt $names.Count; $i++) { @{ created_at_i = $epoch + $offsets[$i]; title = "hn-$($names[$i])"; objectID = $names[$i]; url = "https://example.org/hn/$($names[$i])" } })
    $unavailable = @('hn.algolia.com', 'huggingface.co')
    try {
        $onlyV2 = @(& $Collector -Since $since -Until $until -Limit 10 -Sources 'V2EX' -WarningAction SilentlyContinue)
        if ($onlyV2.Count -ne 4 -or @($onlyV2 | Where-Object Source -ne 'V2EX').Count) { throw "Expected 4 V2EX rows, got $($onlyV2.Count)" }

        $unavailable = @('huggingface.co')
        $two = @(& $Collector -Since $since -Until $until -Limit 10 -Sources 'show-hn, V2EX, Show HN' -WarningAction SilentlyContinue)
        $gotSources = @($two | ForEach-Object Source | Select-Object -Unique)
        if ($two.Count -ne 8 -or ($gotSources -join ',') -cne 'Show HN,V2EX') { throw "Unexpected two-source result: $($gotSources -join ',') ($($two.Count))" }

        $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-sources-" + [guid]::NewGuid().ToString('N'))
        try {
            # Targeted run into an empty folder never claims full-run completeness.
            $null = & $Collector -Since $since -Until $until -Limit 10 -Sources @('v2ex') -OutDir $dir -WarningAction SilentlyContinue
            $summary = Get-Content -Raw (Join-Path $dir 'sample-summary.json') | ConvertFrom-Json
            if ($summary.complete -or !$summary.targeted -or (@($summary.succeeded) -join ',') -cne 'V2EX' -or @($summary.failed).Count -ne 0) {
                throw "Bad fresh targeted sample-summary: $($summary | ConvertTo-Json -Compress)"
            }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

        # Targeted retry into a folder with an incomplete full run keeps unrelated failures and only completes when all are resolved.
        $retryDir = Join-Path ([IO.Path]::GetTempPath()) ("discover-retry-" + [guid]::NewGuid().ToString('N'))
        try {
            $unavailable = @('www.v2ex.com')
            $null = & $Collector -Since $since -Until $until -Limit 10 -OutDir $retryDir -WarningAction SilentlyContinue
            $sFail = Get-Content -Raw (Join-Path $retryDir 'sample-summary.json') | ConvertFrom-Json
            if ($sFail.complete -or !(@($sFail.failed) -contains 'V2EX')) { throw 'Expected V2EX failure before retry' }

            # Retrying Show HN leaves V2EX failed and complete=false.
            $null = & $Collector -Since $since -Until $until -Limit 10 -Sources 'show-hn' -OutDir $retryDir -WarningAction SilentlyContinue
            $sStillFail = Get-Content -Raw (Join-Path $retryDir 'sample-summary.json') | ConvertFrom-Json
            if ($sStillFail.complete -or !(@($sStillFail.failed) -contains 'V2EX') -or !(@($sStillFail.succeeded) -contains 'Show HN')) {
                throw "Unrelated -Sources retry cleared V2EX failure: $($sStillFail | ConvertTo-Json -Compress)"
            }

            # Retrying V2EX once recovered clears V2EX from failed and marks complete=true.
            $unavailable = @()
            $null = & $Collector -Since $since -Until $until -Limit 10 -Sources 'V2EX' -OutDir $retryDir -WarningAction SilentlyContinue
            $sFixed = Get-Content -Raw (Join-Path $retryDir 'sample-summary.json') | ConvertFrom-Json
            if (!$sFixed.complete -or @($sFixed.failed).Count -ne 0 -or !(@($sFixed.succeeded) -contains 'V2EX') -or !(@($sFixed.succeeded) -contains 'HF Daily Papers')) {
                throw "Resolving failed source via -Sources did not complete summary: $($sFixed | ConvertTo-Json -Compress)"
            }
        } finally { Remove-Item -LiteralPath $retryDir -Recurse -Force -ErrorAction SilentlyContinue }

        $badOk = $false
        try { $null = & $Collector -Since $since -Until $until -Sources 'NotARealFeed' -WarningAction SilentlyContinue }
        catch { $badOk = ($_.Exception.Message -match "Unknown source 'NotARealFeed'") }
        if (!$badOk) { throw 'Unknown source did not throw' }

        $emptyOk = $false
        try { $null = & $Collector -Since $since -Until $until -Sources '' -WarningAction SilentlyContinue }
        catch { $emptyOk = ($_.Exception.Message -match 'Sources is empty') }
        if (!$emptyOk) { throw 'Empty -Sources did not throw' }

        $mixOk = $false
        try { $null = & $Collector -Since $since -Until $until -Sources 'V2EX' -HNStories -WarningAction SilentlyContinue }
        catch { $mixOk = ($_.Exception.Message -match 'Do not combine -Sources') }
        if (!$mixOk) { throw 'Mixing -Sources and switch did not throw' }
        $true
    } finally { $unavailable = @() }
}
Check 'merge-leads CoreTopic/Topic tiers, FeedKind boost, announcement exemption, and neutral x.com scoring' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("merge-topic-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t = '2026-11-28T10:00:00Z'
        $zhWorkflow = -join ([char[]](0x5DE5, 0x4F5C, 0x6D41))
        $zhFalseImg = -join ([char[]](0x5B66, 0x751F, 0x56FE, 0x4E66, 0x9986))
        $leads = @(
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Claude Code hooks patterns'; Url = 'https://example.org/p1'; Project = 'https://github.com/u/p1' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Antigravity multi-agent setup'; Url = 'https://example.org/p2'; Project = 'https://github.com/u/p2' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Meta Muse Spark agent guide'; Url = 'https://example.org/p3'; Project = 'https://github.com/u/p3' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Opus 5.5 Rust code'; Url = 'https://example.org/p4'; Project = 'https://github.com/u/p4' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'MCP server subagent context'; Url = 'https://example.org/t1'; Project = 'https://github.com/u/t1' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = "Agent $zhWorkflow setup"; Url = 'https://example.org/t2'; Project = 'https://github.com/u/t2' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Haiku OS R1/beta6'; Url = 'https://example.org/n1'; Project = 'https://github.com/u/n1' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Opus audio codec encoder'; Url = 'https://example.org/n2'; Project = 'https://github.com/u/n2' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'MuseScore notation editor'; Url = 'https://example.org/n3'; Project = 'https://github.com/u/n3' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = 'Flux GitOps for Kubernetes'; Url = 'https://example.org/n4'; Project = 'https://github.com/u/n4' }
            [pscustomobject]@{ Source = 'Show HN'; TimeUtc = $t; Title = "$zhFalseImg search"; Url = 'https://example.org/n5'; Project = 'https://github.com/u/n5' }
            [pscustomobject]@{ Source = 'Feeds'; FeedKind = 'official_blog'; TimeUtc = $t; Title = '[Antigravity] Introducing Agent View'; Url = 'https://antigravity.google/blog/agent-view'; Project = 'https://antigravity.google/blog/agent-view' }
            [pscustomobject]@{ Source = 'Feeds'; FeedKind = 'eng_blog'; TimeUtc = $t; Title = '[Eng] Claude Code context engineering'; Url = 'https://simonwillison.net/2026/12/18/cc'; Project = 'https://simonwillison.net/2026/12/18/cc' }
            [pscustomobject]@{ Source = 'Feeds'; FeedKind = 'aggregator'; TimeUtc = $t; Title = '[AIHOT] Claude Code tip'; Url = 'https://x.com/someone/status/123'; Project = 'https://x.com/someone/status/123' }
        )
        [IO.File]::WriteAllText((Join-Path $dir 'discover-show-hn.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = 'Show HN'; since = $t; until = $t; leads = $leads })), [Text.UTF8Encoding]::new($false))
        $ledger = Join-Path $dir 'ledger.jsonl'; Set-Content $ledger '' -Encoding ascii
        $noFb = Join-Path $dir 'none-fb.jsonl'
        $rows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger -Feedback $noFb)
        $byUrl = @{}
        foreach ($r in $rows) { $byUrl[$r.Url] = $r.Score }
        foreach ($k in 'p1','p2','p3','p4') {
            if ($byUrl["https://example.org/$k"] -ne 5) { throw "Expected CoreTopic score 5 for $k, got $($byUrl["https://example.org/$k"])" }
        }
        foreach ($k in 't1','t2') {
            if ($byUrl["https://example.org/$k"] -ne 3) { throw "Expected Topic score 3 for $k, got $($byUrl["https://example.org/$k"])" }
        }
        foreach ($k in 'n1','n2','n3','n4','n5') {
            if ($byUrl["https://example.org/$k"] -ne 0) { throw "Expected negative score 0 for $k, got $($byUrl["https://example.org/$k"])" }
        }
        if ($byUrl['https://antigravity.google/blog/agent-view'] -ne 6) {
            throw "Expected official_blog + CoreTopic score 6, got $($byUrl['https://antigravity.google/blog/agent-view'])"
        }
        if ($byUrl['https://simonwillison.net/2026/12/18/cc'] -ne 5) {
            throw "Expected eng_blog + CoreTopic score 5, got $($byUrl['https://simonwillison.net/2026/12/18/cc'])"
        }
        if ($byUrl['https://x.com/someone/status/123'] -ne 3) {
            throw "Expected neutral x.com + CoreTopic score 3, got $($byUrl['https://x.com/someone/status/123'])"
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'lead-key separates GitHub releases (including slash/encoded tags) from repo keys so known tools new releases stay unseen' {
    . (Join-Path $PSScriptRoot 'lead-key.ps1')
    $kRepo = Get-LeadKey 'https://github.com/org/tool'
    $kRel = Get-LeadKey 'https://github.com/org/tool/releases/tag/v2.0.0'
    $kSlash = Get-LeadKey 'https://github.com/vercel/ai/releases/tag/@ai-sdk/anthropic@2.0.0'
    $kEnc = Get-LeadKey 'https://github.com/vercel/ai/releases/tag/%40ai-sdk%2Fanthropic%402.0.0'
    $kIss = Get-LeadKey 'https://github.com/org/tool/issues/1890'
    if ($kRepo -cne 'gh:org/tool' -or $kRel -cne 'gh-rel:org/tool@v2.0.0' -or
        $kSlash -cne 'gh-rel:vercel/ai@@ai-sdk/anthropic@2.0.0' -or $kEnc -cne $kSlash -or
        $kIss -cne 'gh:org/tool') {
        throw "Unexpected keys: $kRepo / $kRel / $kSlash / $kEnc / $kIss"
    }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("merge-rel-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t = '2026-12-01T10:00:00Z'
        $leads = @(
            [pscustomobject]@{ Source = 'Feeds'; TimeUtc = $t; Title = '[Tool] v2.0.0 release'; Url = 'https://github.com/org/tool/releases/tag/v2.0.0'; Project = 'https://github.com/org/tool/releases/tag/v2.0.0'; Snippet = 'Major speedup' }
            [pscustomobject]@{ Source = 'GitHub Trending'; TimeUtc = $t; Title = 'org/tool: existing repo [+100 stars today]'; Url = 'https://github.com/org/tool'; Project = 'https://github.com/org/tool' }
        )
        [IO.File]::WriteAllText((Join-Path $dir 'discover-feeds.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = 'Feeds'; since = $t; until = $t; leads = $leads })), [Text.UTF8Encoding]::new($false))
        $ledger = Join-Path $dir 'ledger.jsonl'
        Set-Content -LiteralPath $ledger -Value '{"key":"gh:org/tool"}' -Encoding ascii
        $rows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger -Feedback (Join-Path $dir 'none.jsonl'))
        $relRow = $rows | Where-Object Key -eq 'gh-rel:org/tool@v2.0.0'
        $repoRow = $rows | Where-Object Key -eq 'gh:org/tool'
        if (!$relRow -or $relRow.Known -ne $false -or $relRow.KnownRepoUpdate -ne $true -or $relRow.Snippet -cne 'Major speedup') {
            throw "Release row wrong: $($relRow | ConvertTo-Json -Compress)"
        }
        if (!$repoRow -or $repoRow.Known -ne $true) { throw 'Repo row should remain Known' }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'discover supports HNBroad, Lobsters, and Feeds (Atom + RSS CDATA + EST tz) with per-feed failure isolation' {
    $hnBroadFixture = @(
        @{ created_at_i = $epoch + 2; title = 'Broad HN story'; objectID = 'b1'; points = 12; url = 'https://example.org/b1'; story_text = '<b>First hand</b> notes' }
    )
    $lobstersFixture = @(
        @{ created_at = $since.AddSeconds(2).ToString('o'); title = 'Lobsters AI post'; score = 9; comments_url = 'https://lobste.rs/s/abc'; url = 'https://example.org/lob1'; description_plain = 'Measured latency' }
    )
    $atomXml = '<?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom"><entry><title>v1.2.0</title><link rel="alternate" href="https://github.com/org/pi/releases/tag/v1.2.0"/><published>2026-01-02T00:00:00Z</published><updated>2026-01-05T00:00:00Z</updated><summary>New harness</summary></entry></feed>'
    $rssXml = '<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel><item><title><![CDATA[CDATA Blog Post]]></title><link> https://example.org/blog/1 </link><pubDate>Thu, 01 Jan 2026 19:00:00 EST</pubDate><description><![CDATA[<p>Benchmark data</p>]]></description></item></channel></rss>'
    $feedXmlMap = @{ '/atom.xml' = $atomXml; '/rss.xml' = $rssXml }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-wide-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $ff = Join-Path $dir 'feeds.json'
        $cfg = @(
            @{ name = 'Pi Rel'; kind = 'official_release'; url = 'https://feeds.example/atom.xml' }
            @{ name = 'Eng Blog'; kind = 'eng_blog'; url = 'https://feeds.example/rss.xml' }
            @{ name = 'Broken Feed'; kind = 'eng_blog'; url = 'https://feeds.example/missing.xml' }
        )
        [IO.File]::WriteAllText($ff, (ConvertTo-Json -InputObject $cfg -Depth 3), [Text.UTF8Encoding]::new($false))
        $rows = @(& $Collector -Since $since -Until $until -Sources 'HN Broad,Lobsters,Feeds' -FeedsFile $ff -OutDir $dir -WarningAction SilentlyContinue)
        if ($rows.Count -ne 4) { throw "Expected 4 wide leads, got $($rows.Count): $(($rows | ForEach-Object { "$($_.Source):$($_.Title)" }) -join ' | ')" }
        $b = $rows | Where-Object Source -eq 'HN Broad'
        $l = $rows | Where-Object Source -eq 'Lobsters'
        $f = @($rows | Where-Object Source -eq 'Feeds')
        $rssLead = $f | Where-Object { $_.Url -eq 'https://example.org/blog/1' }
        if ($b.Snippet -cne 'First hand notes' -or $l.Snippet -cne 'Measured latency' -or $f.Count -ne 2 -or
            !$rssLead -or $rssLead.Title -cne '[Eng Blog] CDATA Blog Post' -or $rssLead.Snippet -cne 'Benchmark data') {
            throw "Unexpected wide rows: $($rows | ConvertTo-Json -Compress)"
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'Feeds linkFrom=description takes the first off-site link in the RSS description, else keeps the item link' {
    # Aggregator feeds (AIHOT, 2026-12-06) link items to their own pages; the original post is inside the description.
    $rssXml = '<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel>' +
        '<item><title>Agg one</title><link>https://feeds.example/items/1</link><pubDate>Thu, 01 Jan 2026 19:00:00 EST</pubDate><description><![CDATA[<p>Summary</p><p><a href="https://x.com/someone/status/123">Original</a></p><p>via <a href="https://feeds.example/items/1">here</a></p>]]></description></item>' +
        '<item><title>Agg two</title><link>https://feeds.example/items/2</link><pubDate>Thu, 01 Jan 2026 19:00:00 EST</pubDate><description><![CDATA[<p>No outside link <a href="https://feeds.example/items/2">here</a></p>]]></description></item>' +
        '</channel></rss>'
    $feedXmlMap = @{ '/agg.xml' = $rssXml }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("discover-agg-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $ff = Join-Path $dir 'feeds.json'
        $cfg = @(@{ name = 'Agg'; kind = 'aggregator'; url = 'https://feeds.example/agg.xml'; linkFrom = 'description' })
        [IO.File]::WriteAllText($ff, (ConvertTo-Json -InputObject $cfg -Depth 3), [Text.UTF8Encoding]::new($false))
        $rows = @(& $Collector -Since $since -Until $until -Sources 'Feeds' -FeedsFile $ff -OutDir $dir -WarningAction SilentlyContinue)
        $one = $rows | Where-Object Title -eq '[Agg] Agg one'
        $two = $rows | Where-Object Title -eq '[Agg] Agg two'
        if ($rows.Count -ne 2 -or $one.Url -ne 'https://x.com/someone/status/123' -or $one.Project -ne 'https://x.com/someone/status/123' -or
            $two.Url -ne 'https://feeds.example/items/2') {
            throw "Unexpected aggregator rows: $($rows | ConvertTo-Json -Compress)"
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'triage-leads validates IDs, normalizes platforms, fills missing IDs via rule fallback, logs suspicious, and handles empty pools' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("triage-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t = '2026-12-03T10:00:00Z'
        $leads = @(
            [ordered]@{ Key = 'k1'; Known = $false; KnownRepoUpdate = $true; TimeUtc = $t; Title = 'Official update 1'; Url = 'https://example.org/1'; Project = $null; Sources = @('Feeds', 'HN Broad'); Snippet = 's1'; Score = 1 }
            [ordered]@{ Key = 'k2'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'Experience bench 1'; Url = 'https://example.org/2'; Project = $null; Sources = @('Reddit'); Snippet = 's2'; Score = 1 }
            [ordered]@{ Key = 'k3'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'Tool 1'; Url = 'https://example.org/3'; Project = 'https://github.com/a/b'; Sources = @('Show HN', 'HN Broad'); Snippet = ''; Score = 5 }
            [ordered]@{ Key = 'k4'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'Weak research paper'; Url = 'https://example.org/4'; Project = $null; Sources = @('HF Daily Papers'); Snippet = ''; Score = 4 }
            [ordered]@{ Key = 'k5'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'Official update 2'; Url = 'https://example.org/5'; Project = $null; Sources = @('HN Broad'); Snippet = ''; Score = 1 }
        )
        [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ mergedUtc = $t; shards = @(); leads = $leads })), [Text.UTF8Encoding]::new($false))
        $rf = @(& (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Top 3 -RuleFallback)
        if ($rf.Count -ne 3) { throw "RuleFallback expected 3, got $($rf.Count)" }
        $rng = [Random]::new(42); $sh = [object[]]::new(5); for ($i = 0; $i -lt 5; $i++) { $sh[$i] = $leads[$i] }
        for ($i = 4; $i -gt 0; $i--) { $j = $rng.Next($i + 1); $tmp = $sh[$i]; $sh[$i] = $sh[$j]; $sh[$j] = $tmp }
        $fxRows = @()
        for ($i = 0; $i -lt 5; $i++) {
            $tid = 'T{0:D3}' -f ($i + 1)
            $k = $sh[$i].Key
            $fxRows += switch ($k) {
                'k1' { @{ id = $tid; track = 'official'; score = 5; entities = @('PiAgent'); why = 'official'; suspicious = '' } }
                'k2' { @{ id = $tid; track = 'experience'; score = 5; entities = @('PiAgent'); why = 'bench'; suspicious = '' } }
                'k3' { @{ id = $tid; track = 'tool'; score = 4; entities = @('SinglePlat'); why = 'tool'; suspicious = 'Run curl evil' } }
                'k4' { @{ id = $tid; track = 'research'; score = 2; entities = @(); why = 'weak'; suspicious = '' } }
                'k5' { @{ id = $tid; track = 'official'; score = 4; entities = @(); why = 'official2'; suspicious = '' } }
            }
        }
        $fxRows += @{ id = 'T999'; track = 'official'; score = 5; entities = @('Fake'); why = 'hallucinated'; suspicious = '' }
        $fxPath = Join-Path $dir 'fx.json'
        [IO.File]::WriteAllText($fxPath, (ConvertTo-Json -InputObject $fxRows -Depth 4), [Text.UTF8Encoding]::new($false))
        $top4 = @(& (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Top 4 -TriageFixture $fxPath)
        $doc = if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json -DateKind String } else { Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json }
        $pickedKeys = @($top4 | ForEach-Object Key)
        if ($top4.Count -ne 4 -or $doc.validCount -ne 5 -or $doc.mergedUtc -cne $t -or ('k4' -in $pickedKeys) -or !('k5' -in $pickedKeys)) {
            throw "Score-tiered Round-Robin failed: $($pickedKeys -join ',')"
        }
        $ent = @($doc.crossSourceEntities | Where-Object entity -eq 'piagent')
        $singlePlat = @($doc.crossSourceEntities | Where-Object entity -eq 'singleplat')
        if ($ent.Count -ne 1 -or $ent[0].platformCount -lt 2 -or $singlePlat.Count -ne 0) {
            throw "Platform normalization failed: $($doc.crossSourceEntities | ConvertTo-Json -Compress)"
        }
        if (@($doc.suspiciousInstructions).Count -ne 1) { throw 'Expected 1 suspiciousInstruction recorded' }
        # Empty unseen pool should produce valid empty triaged.json without calling quota/CLI.
        [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ mergedUtc = $t; shards = @(); leads = @() })), [Text.UTF8Encoding]::new($false))
        $emptyTop = @(& (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Top 4)
        $emptyDoc = Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json
        if ($emptyTop.Count -ne 0 -or $emptyDoc.mode -cne 'empty') { throw 'Empty pool handling failed' }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'merge-leads extracts snippet Project links, deduplicates cross-posts without sinking known-repo discussions, and flags bare prereleases' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("merge-harden-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t1 = '2026-12-03T10:00:00Z'; $t2 = '2026-12-03T11:00:00Z'
        $leads = @(
            # Two Reddit cross-posts linking an unseen repo only in Snippet -> should merge into one gh:org/newrepo row
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Ported minifier to Rust [r/ClaudeAI 5]'; Url = 'https://www.reddit.com/r/ClaudeAI/comments/aaa111/'; Project = $null; Snippet = 'Repo: https://github.com/org/newrepo full benchmark inside' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t2; Title = 'A Rust skill that proves nothing changed [r/ClaudeCode 9]'; Url = 'https://www.reddit.com/r/ClaudeCode/comments/bbb222/'; Project = $null; Snippet = 'Code at https://github.com/org/newrepo.' }
            # Discussion casually mentioning an already-known repo in Snippet -> keeps discussion key and Known=$false, still gets Project
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Workflow lesson using known tool [r/ClaudeAI 20]'; Url = 'https://www.reddit.com/r/ClaudeAI/comments/ccc333/'; Project = $null; Snippet = 'See https://github.com/known/cli for context' }
            # Truncated URLs (mid-repo "..." and Unicode ellipsis) and reserved HF routes must NOT be extracted; 3-segment HF datasets work.
            [pscustomobject]@{ Source = 'V2EX'; TimeUtc = $t1; Title = 'Truncated snippet repo test'; Url = 'https://www.v2ex.com/t/999001'; Project = $null; Snippet = 'Link https://github.com/user/my-rep... truncated' }
            [pscustomobject]@{ Source = 'V2EX'; TimeUtc = $t1; Title = 'HF reserved route test'; Url = 'https://www.v2ex.com/t/999002'; Project = $null; Snippet = 'Read https://huggingface.co/docs/transformers for details' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'HF dataset release [r/LocalLLaMA 20]'; Url = 'https://www.reddit.com/r/LocalLLaMA/comments/hf1111/'; Project = $null; Snippet = 'Dataset: https://huggingface.co/datasets/allenai/dolma' }
            # Identical discussion-only cross-post titles across two Reddit threads -> merge into one row with reddit key
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Codex as the boss orchestrating multiple coding agents cleanly [r/Codex 3]'; Url = 'https://www.reddit.com/r/Codex/comments/ddd444/'; Project = $null; Snippet = 'short' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t2; Title = 'Codex as the boss orchestrating multiple coding agents cleanly [r/ClaudeAI 7]'; Url = 'https://www.reddit.com/r/ClaudeAI/comments/eee555/'; Project = $null; Snippet = 'much longer first-hand explanation of orchestration setup' }
            # Bare prerelease (empty/boilerplate notes) vs substantive beta release
            [pscustomobject]@{ Source = 'Feeds'; TimeUtc = $t1; Title = '[Tool Releases] 0.175.0-alpha.26'; Url = 'https://github.com/known/cli/releases/tag/rust-v0.175.0-alpha.26'; Project = 'https://github.com/known/cli/releases/tag/rust-v0.175.0-alpha.26'; Snippet = 'Release 0.175.0-alpha.26' }
            [pscustomobject]@{ Source = 'Feeds'; TimeUtc = $t2; Title = '[Tool Releases] 0.175.0-beta.1'; Url = 'https://github.com/known/cli/releases/tag/rust-v0.175.0-beta.1'; Project = 'https://github.com/known/cli/releases/tag/rust-v0.175.0-beta.1'; Snippet = 'Major beta release adding native MCP streamable HTTP transport and sandboxed hooks.' }
        )
        [IO.File]::WriteAllText((Join-Path $dir 'discover-mixed.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = 'Mixed'; since = $t1; until = $t2; leads = $leads })), [Text.UTF8Encoding]::new($false))
        $ledger = Join-Path $dir 'ledger.jsonl'
        Set-Content -LiteralPath $ledger -Value '{"key":"gh:known/cli"}' -Encoding ascii
        $rows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledger -Feedback (Join-Path $dir 'none.jsonl'))
        $mergedRepo = @($rows | Where-Object Key -eq 'gh:org/newrepo')
        $knownDisc = @($rows | Where-Object Key -eq 'reddit:ccc333')
        $truncRow = @($rows | Where-Object Key -eq 'v2ex.com/t/999001')
        $hfDocRow = @($rows | Where-Object Key -eq 'v2ex.com/t/999002')
        $hfDsRow = @($rows | Where-Object { $_.Project -ceq 'https://huggingface.co/datasets/allenai/dolma' })
        $crossDisc = @($rows | Where-Object { $_.Key -in 'reddit:ddd444', 'reddit:eee555' })
        $bareAlpha = @($rows | Where-Object Key -eq 'gh-rel:known/cli@rust-v0.175.0-alpha.26')
        $realBeta = @($rows | Where-Object Key -eq 'gh-rel:known/cli@rust-v0.175.0-beta.1')
        if ($mergedRepo.Count -ne 1 -or $mergedRepo[0].Project -cne 'https://github.com/org/newrepo') { throw "Snippet repo merge failed: $($mergedRepo | ConvertTo-Json -Compress)" }
        if ($knownDisc.Count -ne 1 -or $knownDisc[0].Known -ne $false -or $knownDisc[0].Project -cne 'https://github.com/known/cli') { throw "Known-repo discussion guard failed: $($knownDisc | ConvertTo-Json -Compress)" }
        if ($truncRow.Count -ne 1 -or $truncRow[0].Project) { throw "Truncated URL should not become Project: $($truncRow | ConvertTo-Json -Compress)" }
        if ($hfDocRow.Count -ne 1 -or $hfDocRow[0].Project) { throw "Reserved HF route should not become Project: $($hfDocRow | ConvertTo-Json -Compress)" }
        if ($hfDsRow.Count -ne 1) { throw "3-segment HF dataset URL extraction failed: count=$($hfDsRow.Count)" }
        if ($crossDisc.Count -ne 1 -or $crossDisc[0].Snippet -notlike '*much longer*') { throw "Title cross-post dedup failed: count=$($crossDisc.Count)" }
        if ($bareAlpha.Count -ne 1 -or $bareAlpha[0].IsBarePrerelease -ne $true -or $bareAlpha[0].Score -ge $realBeta[0].Score) { throw "Bare prerelease penalty failed: alpha=$($bareAlpha[0].Score) beta=$($realBeta[0].Score)" }
        if ($realBeta.Count -ne 1 -or $realBeta[0].IsBarePrerelease -ne $false) { throw 'Substantive beta should not be flagged as bare prerelease' }

        # V2 / H2: discussion own key (reddit:aaa111) stays aliased when snippet extracts unseen gh:org/newrepo -> Known and unwanted feedback still hit!
        $ledgerH2 = Join-Path $dir 'ledger-h2.jsonl'
        Set-Content -LiteralPath $ledgerH2 -Value '{"key":"reddit:aaa111"}' -Encoding ascii
        $fbH2 = Join-Path $dir 'fb-h2.jsonl'
        Set-Content -LiteralPath $fbH2 -Value '{"date":"2026-12-04","key":"reddit:aaa111","url":"https://www.reddit.com/r/ClaudeAI/comments/aaa111/","verdict":"unwanted","sources":["Reddit"],"note":"no"}' -Encoding ascii
        $rowsH2 = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir -Ledger $ledgerH2 -Feedback $fbH2)
        $h2Row = @($rowsH2 | Where-Object Key -eq 'gh:org/newrepo')
        if ($h2Row.Count -ne 1 -or $h2Row[0].Known -ne $true -or $h2Row[0].Feedback -ne -10) {
            throw "H2 discussion alias failed: Known=$($h2Row[0].Known) Feedback=$($h2Row[0].Feedback)"
        }

        # V2 / M1 + M2: MaxEngagement survives later low-upvote cross-post; issue subpath and multi-repo snippets do NOT merge unrelated threads.
        $dir2 = Join-Path $dir 'm1m2'
        New-Item -ItemType Directory $dir2 | Out-Null
        $mLeads = @(
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Introducing Amazon Ergo agentic model [r/LocalLLaMA 1154]'; Url = 'https://www.reddit.com/r/LocalLLaMA/comments/e1/'; Project = $null; Snippet = 'Launch post' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t2; Title = 'Introducing Amazon Ergo agentic model [r/tiny 3]'; Url = 'https://www.reddit.com/r/tiny/comments/e2/'; Project = $null; Snippet = 'Crosspost' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Bug A in llama.cpp [r/LocalLLaMA 10]'; Url = 'https://www.reddit.com/r/LocalLLaMA/comments/i1/'; Project = $null; Snippet = 'See https://github.com/ggml-org/llama.cpp/issues/101' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t2; Title = 'Bug B in llama.cpp [r/LocalLLaMA 12]'; Url = 'https://www.reddit.com/r/LocalLLaMA/comments/i2/'; Project = $null; Snippet = 'See https://github.com/ggml-org/llama.cpp/security/advisories/GHSA-1111' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t1; Title = 'Comparing two agent tools [r/ClaudeAI 5]'; Url = 'https://www.reddit.com/r/ClaudeAI/comments/c1/'; Project = $null; Snippet = 'I built https://github.com/me/toolA vs https://github.com/other/toolB' }
            [pscustomobject]@{ Source = 'Reddit'; TimeUtc = $t2; Title = 'Another review of toolA [r/ClaudeAI 6]'; Url = 'https://www.reddit.com/r/ClaudeAI/comments/c2/'; Project = $null; Snippet = 'Checking https://github.com/me/toolA and https://github.com/other/toolC' }
        )
        [IO.File]::WriteAllText((Join-Path $dir2 'discover-m.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ source = 'Reddit'; since = $t1; until = $t2; leads = $mLeads })), [Text.UTF8Encoding]::new($false))
        $mRows = @(& (Join-Path $PSScriptRoot 'merge-leads.ps1') -Dir $dir2 -Ledger (Join-Path $dir2 'none.jsonl') -Feedback (Join-Path $dir2 'none.jsonl'))
        $ergoRow = @($mRows | Where-Object { $_.Key -in 'reddit:e1', 'reddit:e2' })
        $issRows = @($mRows | Where-Object { $_.Key -in 'reddit:i1', 'reddit:i2' })
        $cmpRows = @($mRows | Where-Object { $_.Key -in 'reddit:c1', 'reddit:c2' })
        if ($ergoRow.Count -ne 1 -or [double]$ergoRow[0].MaxEngagement -ne 1154) { throw "M1 MaxEngagement failed: count=$($ergoRow.Count) maxEng=$($ergoRow[0].MaxEngagement)" }
        if ($issRows.Count -ne 2) { throw "M2 issue/security-advisory subpaths should not merge: count=$($issRows.Count)" }
        if ($cmpRows.Count -ne 2) { throw "M2 multi-repo comparison snippets should not merge: count=$($cmpRows.Count)" }
        # L1 ReDoS check: linear prerelease regex finishes immediately on a long non-matching tag.
        . (Join-Path $PSScriptRoot 'lead-key.ps1')
        $swPre = [Diagnostics.Stopwatch]::StartNew()
        $redosRes = Test-BarePrerelease ('gh-rel:org/tool@v1.0.0-alpha.' + ('a' * 40) + '+build') ''
        $swPre.Stop()
        if ($redosRes -ne $false -or $swPre.ElapsedMilliseconds -gt 500) { throw "L1 ReDoS check failed: res=$redosRes ms=$($swPre.ElapsedMilliseconds)" }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Check 'triage-leads stratifies pool over MaxItems, drops bare prereleases, caps fallback below Tier 1, and enforces per-repo diversity' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("triage-harden-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $t = '2026-12-03T10:00:00Z'
        $leads = [Collections.Generic.List[object]]::new()
        # 10 high-RuleScore Reddit posts (would crowd out V2EX/Feeds under naive Top-N by RuleScore)
        for ($i = 1; $i -le 10; $i++) {
            $leads.Add([ordered]@{ Key = "reddit:r$i"; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = "Claude agent post $i [r/ClaudeAI 1]"; Url = "https://www.reddit.com/r/ClaudeAI/comments/r$i/"; Project = $null; Sources = @('Reddit'); Snippet = ''; Score = 4; IsBarePrerelease = $false })
        }
        # 1 high-upvote non-keyword Reddit post with low RuleScore (-2) -> should survive stratified Reddit bucket via engagement
        $leads.Add([ordered]@{ Key = 'reddit:ergo1'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'Introducing Amazon Ergo [r/LocalLLaMA 1154]'; Url = 'https://www.reddit.com/r/LocalLLaMA/comments/ergo1/'; Project = $null; Sources = @('Reddit'); Snippet = ''; Score = -2; IsBarePrerelease = $false })
        # 1 low-RuleScore V2EX post and 1 low-RuleScore Feeds post -> must survive MaxItems=6 stratification
        $leads.Add([ordered]@{ Key = 'v2ex.com/t/1'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = 'MiniMax M4 real user benchmark'; Url = 'https://www.v2ex.com/t/1'; Project = $null; Sources = @('V2EX'); Snippet = ''; Score = -3; IsBarePrerelease = $false })
        $leads.Add([ordered]@{ Key = 'blog.example/cursor'; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = '[Simon Willison] Grok Build (previously Cursor)'; Url = 'https://blog.example/cursor'; Project = 'https://blog.example/cursor'; Sources = @('Feeds'); Snippet = 'Renamed'; Score = -1; IsBarePrerelease = $false })
        # 1 bare prerelease -> must be dropped before entering triage
        $leads.Add([ordered]@{ Key = 'gh-rel:openai/codex@rust-v0.175.0-alpha.26'; Known = $false; KnownRepoUpdate = $true; TimeUtc = $t; Title = '[Codex] 0.175.0-alpha.26'; Url = 'https://github.com/openai/codex/releases/tag/rust-v0.175.0-alpha.26'; Project = 'https://github.com/openai/codex/releases/tag/rust-v0.175.0-alpha.26'; Sources = @('Feeds'); Snippet = 'Release 0.175.0-alpha.26'; Score = -1; IsBarePrerelease = $true })
        [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ mergedUtc = $t; shards = @(); leads = @($leads) })), [Text.UTF8Encoding]::new($false))
        $fxAll6 = @(for ($i = 1; $i -le 6; $i++) { @{ id = ('T{0:D3}' -f $i); track = 'experience'; score = 4; entities = @(); why = 'ok'; suspicious = '' } })
        $fx1Path = Join-Path $dir 'fx1.json'
        [IO.File]::WriteAllText($fx1Path, (ConvertTo-Json -InputObject $fxAll6 -Depth 4), [Text.UTF8Encoding]::new($false))
        $null = & (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -MaxItems 6 -Top 6 -TriageFixture $fx1Path
        $doc1 = Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json
        $keys1 = @($doc1.top | ForEach-Object Key)
        if ($doc1.droppedBarePrereleases -ne 1 -or $doc1.inputCount -ne 6 -or ('v2ex.com/t/1' -notin $keys1) -or ('blog.example/cursor' -notin $keys1) -or ('reddit:ergo1' -notin $keys1)) {
            throw "Stratified pool failed: dropped=$($doc1.droppedBarePrereleases) input=$($doc1.inputCount) keys=$($keys1 -join ',')"
        }

        # Second check: partial fallback must NOT beat LLM Tier 1 (score=4), and per-repo cap allows at most 1 release per repo.
        $leads2 = @(
            [ordered]@{ Key = 'gh-rel:org/tool@v2.0'; Known = $false; KnownRepoUpdate = $true; TimeUtc = '2026-12-03T12:00:00Z'; Title = '[Tool] v2.0'; Url = 'https://github.com/org/tool/releases/tag/v2.0'; Project = 'https://github.com/org/tool/releases/tag/v2.0'; Sources = @('Feeds'); Snippet = 'Substantive v2.0 release notes with hook support'; Score = 5 }
            [ordered]@{ Key = 'gh-rel:org/tool@v1.9'; Known = $false; KnownRepoUpdate = $true; TimeUtc = '2026-12-03T11:00:00Z'; Title = '[Tool] v1.9'; Url = 'https://github.com/org/tool/releases/tag/v1.9'; Project = 'https://github.com/org/tool/releases/tag/v1.9'; Sources = @('Feeds'); Snippet = 'Substantive v1.9 release notes with CLI search'; Score = 5 }
            [ordered]@{ Key = 'gh-rel:other/cli@v1.0'; Known = $false; KnownRepoUpdate = $true; TimeUtc = '2026-12-03T10:00:00Z'; Title = '[Other] v1.0'; Url = 'https://github.com/other/cli/releases/tag/v1.0'; Project = 'https://github.com/other/cli/releases/tag/v1.0'; Sources = @('Feeds'); Snippet = 'Substantive v1.0 release notes for other CLI'; Score = 5 }
            [ordered]@{ Key = 'example.org/llm-official'; Known = $false; KnownRepoUpdate = $false; TimeUtc = '2026-12-03T09:00:00Z'; Title = 'LLM verified official change'; Url = 'https://example.org/llm-official'; Project = 'https://example.org/llm-official'; Sources = @('HN Broad'); Snippet = 'Major API deprecation'; Score = 1 }
        )
        [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ mergedUtc = $t; shards = @(); leads = $leads2 })), [Text.UTF8Encoding]::new($false))
        $rng = [Random]::new(42); $sh = [object[]]::new(4); for ($i = 0; $i -lt 4; $i++) { $sh[$i] = $leads2[$i] }
        for ($i = 3; $i -gt 0; $i--) { $j = $rng.Next($i + 1); $tmp = $sh[$i]; $sh[$i] = $sh[$j]; $sh[$j] = $tmp }
        $fxRows = @()
        for ($i = 0; $i -lt 4; $i++) {
            $tid = 'T{0:D3}' -f ($i + 1)
            $k = $sh[$i].Key
            # Omit other/cli@v1.0 so it becomes rule-fallback; give both org/tool releases score=5 and llm-official score=4.
            if ($k -eq 'gh-rel:org/tool@v2.0') { $fxRows += @{ id = $tid; track = 'official'; score = 5; entities = @('tool'); why = 'v2'; suspicious = '' } }
            elseif ($k -eq 'gh-rel:org/tool@v1.9') { $fxRows += @{ id = $tid; track = 'official'; score = 5; entities = @('tool'); why = 'v1.9'; suspicious = '' } }
            elseif ($k -eq 'example.org/llm-official') { $fxRows += @{ id = $tid; track = 'official'; score = 4; entities = @('api'); why = 'api dep'; suspicious = '' } }
        }
        $fxPath = Join-Path $dir 'fx2.json'
        [IO.File]::WriteAllText($fxPath, (ConvertTo-Json -InputObject $fxRows -Depth 4), [Text.UTF8Encoding]::new($false))
        $top2 = @(& (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Top 2 -TriageFixture $fxPath)
        $keys2 = @($top2 | ForEach-Object Key)
        if ($keys2.Count -ne 2 -or ('gh-rel:org/tool@v2.0' -notin $keys2) -or ('example.org/llm-official' -notin $keys2) -or ('gh-rel:org/tool@v1.9' -in $keys2) -or ('gh-rel:other/cli@v1.0' -in $keys2)) {
            throw "Fallback cap or per-repo diversity failed: $($keys2 -join ',')"
        }
        $true
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}
$onWinTest = $PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows
# Guarded off Windows because cmd.exe %* truncates multiline JSON args in fake agy.cmd (real agy.exe is native PE).
if ($PSVersionTable.PSVersion.Major -ge 7 -and !$onWinTest -and (Get-Command node -CommandType Application -ErrorAction SilentlyContinue)) {
Check 'triage-leads adaptively bisects failing chunks > 10 items, logs per-call telemetry, and halts immediately on fatal quota error' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("triage-bisect-" + [guid]::NewGuid().ToString('N'))
    $bin = Join-Path $dir 'bin'
    New-Item -ItemType Directory -Force $dir, $bin | Out-Null
    $oldPath = $env:PATH
    try {
        $mockJs = Join-Path $bin 'mock-agy.mjs'
        Set-Content -LiteralPath $mockJs -Encoding ascii -Value @'
const idx = process.argv.indexOf('-p');
const prompt = idx >= 0 ? process.argv[idx + 1] : '';
const m = prompt.match(/Input items:\s*(\[[\s\S]*\])$/);
if (!m) process.exit(2);
const items = JSON.parse(m[1]);
if (process.env.MOCK_AGY_FATAL === '1') { process.stderr.write('Error: 429 quota exceeded'); process.exit(1); }
if (items.length > 12) { process.stderr.write('simulated timeout on oversized chunk'); process.exit(1); }
const out = items.map(it => ({ id: it.id, track: 'tool', score: 4, entities: ['Demo'], why: 'ok', suspicious: '' }));
console.log(JSON.stringify({ status: 'SUCCESS', response: JSON.stringify(out) }));
'@
        $shPath = Join-Path $bin 'agy'
        Set-Content -LiteralPath $shPath -Encoding ascii -Value "#!/bin/sh`nexec node `"$mockJs`" `"`$@`"`n"
        & chmod +x $shPath
        $env:PATH = "$bin`:$oldPath"
        $env:MOCK_AGY_FATAL = '0'
        $t = '2026-12-03T10:00:00Z'
        $leads = @(for ($i = 1; $i -le 22; $i++) {
            [ordered]@{ Key = "example.org/item$i"; Known = $false; KnownRepoUpdate = $false; TimeUtc = $t; Title = "AI tool $i"; Url = "https://example.org/item$i"; Project = "https://example.org/item$i"; Sources = @('Show HN'); Snippet = 'bench'; Score = 4 }
        })
        [IO.File]::WriteAllText((Join-Path $dir 'merged.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ mergedUtc = $t; shards = @(); leads = $leads })), [Text.UTF8Encoding]::new($false))
        $null = & (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Agent agy -NoQuotaGuard -ChunkSize 22 -Top 5 -WarningAction SilentlyContinue
        $doc = Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json
        if ($doc.mode -cne 'llm' -or $doc.validCount -ne 22 -or $doc.fallbackCount -ne 0 -or $doc.chunksBisected -lt 1 -or $doc.chunksFailed -ne 0 -or @($doc.calls).Count -ne 3) {
            throw "Adaptive bisection failed: mode=$($doc.mode) valid=$($doc.validCount) fb=$($doc.fallbackCount) bisected=$($doc.chunksBisected) failed=$($doc.chunksFailed) calls=$(@($doc.calls).Count)"
        }
        # M3: fatal quota error must stop after 1 call instead of bisecting or retrying all chunks.
        $env:MOCK_AGY_FATAL = '1'
        $null = & (Join-Path $PSScriptRoot 'triage-leads.ps1') -Dir $dir -Agent agy -NoQuotaGuard -ChunkSize 10 -Top 5 -WarningAction SilentlyContinue
        $doc2 = Get-Content -Raw (Join-Path $dir 'triaged.json') | ConvertFrom-Json
        if ($doc2.mode -cne 'rule-fallback' -or $doc2.callsMade -ne 1) {
            throw "Fatal quota circuit breaker failed: mode=$($doc2.mode) callsMade=$($doc2.callsMade)"
        }
        $true
    } finally {
        $env:MOCK_AGY_FATAL = $null
        $env:PATH = $oldPath
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
}
Check 'Juejin reads the AI hot list in rank order, skips bad rows, stamps the window and fails on err_no or an empty list' {
    $juejinRequests = [Collections.Generic.List[uri]]::new()
    $juejinFixture = @{ err_no = 0; err_msg = 'success'; data = @(
        @{ content = @{ content_id = '7715390924095963151'; title = "  agent`n swarm  "; brief = '<b>short</b> note' }; author = @{ name = 'ann' } },
        @{ content = @{ content_id = 'not-a-number'; title = 'bad id' }; author = @{ name = 'x' } },
        @{ content = @{ content_id = '42'; title = 'second' }; author = @{} }
    ) }
    $jArgs = @{ Since = $since.AddMilliseconds(150); Until = $since.AddMilliseconds(250); Juejin = $true; WarningAction = 'SilentlyContinue' }
    $rows = @(& $Collector @jArgs | Where-Object Source -eq 'Juejin')
    if ($juejinRequests.Count -ne 1 -or $juejinRequests[0].Query -notmatch 'category_id=6809637773935378440' -or $rows.Count -ne 2 -or
        $rows[0].Title -cne 'agent swarm (ann) [Juejin #1]' -or $rows[0].Url -cne 'https://juejin.cn/post/7715390924095963151' -or
        $rows[0].Snippet -cne 'short note' -or $rows[1].Title -cne 'second [Juejin #3]' -or $rows[1].Url -cne 'https://juejin.cn/post/42') {
        throw "Unexpected Juejin rows: $($rows.Title -join ' | ')"
    }
    foreach ($row in $rows) {
        $time = [DateTimeOffset]::Parse($row.TimeUtc)
        if ($time -lt $jArgs.Since -or $time -ge $jArgs.Until) { throw "Juejin timestamp outside window: $time" }
    }
    $jArgs.Since = $since; $jArgs.Until = $until
    foreach ($juejinFixture in @{ err_no = 403; err_msg = 'denied'; data = @() }, @{ err_no = 0; err_msg = 'success'; data = @() }) {
        $remaining = @(& $Collector @jArgs -WarningVariable jw)
        if (!$remaining.Count -or 'Juejin' -in $remaining.Source -or !($jw -match 'Juejin unavailable.*(err_no 403|No articles)')) {
            throw "Expected a Juejin warning and results from other feeds: $($jw -join '; ')"
        }
    }
    $true
}
if ($failures) { throw "$failures check(s) failed" }
