# Public discovery feeds. Returns objects; no account, keywords or local state required.
[CmdletBinding()]
param(
    [DateTimeOffset] $Until = [DateTimeOffset]::UtcNow,
    [DateTimeOffset] $Since = $Until.AddDays(-1),
    [ValidateRange(1, 100)] [int] $Limit = 12
)

$ErrorActionPreference = 'Stop'
if ($Since -ge $Until) { throw 'Since must be earlier than Until.' }
$start = $Since.ToUniversalTime()
$end = $Until.ToUniversalTime()

function Read-Feed([string] $Uri) {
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

$successfulFeeds = 0
foreach ($source in 'Show HN', 'HF Daily Papers', 'V2EX') {
    try {
        $leads = switch ($source) {
            'Show HN' {
                $filter = "created_at_i>=$($start.ToUnixTimeSeconds()),created_at_i<$($end.ToUnixTimeSeconds() + 1)"
                $uri = 'https://hn.algolia.com/api/v1/search_by_date?tags=show_hn&numericFilters=' + [uri]::EscapeDataString($filter)
                $result = Read-Feed "$uri&hitsPerPage=$Limit"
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
        $successfulFeeds++
        $leads | Where-Object { $_ } | Sort-Object -Stable -Property TimeUtc -Descending |
            Select-Object -First $Limit
    } catch {
        Write-Warning "$source unavailable: $($_.Exception.Message)"
    }
}
if (!$successfulFeeds) { throw 'All feeds failed. Retry or open the source sites directly.' }
