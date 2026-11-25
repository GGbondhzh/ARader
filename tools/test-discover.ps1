# Exercise the collector with fixed replies and this PowerShell's real HTTP parameter binder.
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

function Get-FixtureReply([uri] $Address, [string] $CommandName) {
    if ($unavailable -contains $Address.Host) { throw "Fixture feed unavailable: $($Address.Host)" }
    $payload = switch ($Address.Host) {
        'hn.algolia.com' { @{ hits = $hn } }
        'huggingface.co' {
            if ($Address.Query -notmatch '[?&]date=(\d{4}-\d{2}-\d{2})') { throw 'Missing HF date' }
            $hf[$Matches[1]]
        }
        'www.v2ex.com' { $v2 }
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
if ($failures) { throw "$failures of 7 checks failed" }
