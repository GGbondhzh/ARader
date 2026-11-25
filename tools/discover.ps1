# Public discovery feeds. Returns objects; no account or local state required.
# -Interest 'agent','video gen' looks at the whole window (HN: newest 1000) and gives two thirds of each
# source's slots to titles where a word starts with one of these; the rest stays newest-first, unfiltered.
# With powershell -File, pass one comma-separated string.
[CmdletBinding()]
param(
    [DateTimeOffset] $Until = [DateTimeOffset]::UtcNow,
    [DateTimeOffset] $Since = $Until.AddDays(-1),
    [ValidateRange(1, 100)] [int] $Limit = 12,
    [string[]] $Interest = @()
)

$ErrorActionPreference = 'Stop'
if ($Since -ge $Until) { throw 'Since must be earlier than Until.' }
$start = $Since.ToUniversalTime()
$end = $Until.ToUniversalTime()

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

function New-Lead($Source, [DateTimeOffset] $Time, $Title, $Url, $Project) {
    if ($Time -ge $start -and $Time -lt $end -and $Title -and $Url) {
        [pscustomobject]@{
            Source = $Source
            TimeUtc = $Time.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
            Title = $Title
            Url = $Url
            Project = $Project
        }
    }
}

$terms = @($Interest -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) })
$wanted = '(?<![a-z0-9])(?:' + ($terms -join '|') + ')'
$pool = if ($terms) { 1000 } else { $Limit }
$successfulFeeds = 0
# LINQ's stable sort preserves API order for equal timestamps on both PowerShell versions.
$byTime = [Func[object,string]] { param($lead) $lead.TimeUtc }
foreach ($source in 'Show HN', 'HF Daily Papers', 'V2EX') {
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
                    $papers = Read-Feed "https://huggingface.co/api/daily_papers?date=$($day.ToString('yyyy-MM-dd'))"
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
        }
        if ($leads) {
            $sorted = @([Linq.Enumerable]::OrderByDescending([object[]] $leads, $byTime))
            if ($terms) {
                $match = @($sorted | Where-Object Title -match $wanted | Select-Object -First ([math]::Floor($Limit * 2 / 3)))
                $rest = @($sorted | Where-Object { $_ -notin $match } | Select-Object -First ($Limit - $match.Count))
                $sorted | Where-Object { $_ -in $match -or $_ -in $rest }
            } else { $sorted | Select-Object -First $Limit }
        }
        $successfulFeeds++
    } catch {
        Write-Warning "$source unavailable: $($_.Exception.Message)"
    }
}
if (!$successfulFeeds) { throw 'All feeds failed. Retry or open the source sites directly.' }
