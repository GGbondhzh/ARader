# Merge per-source shards (discover-*.json from discover.ps1 -OutDir) into one ranked list.
#   ./tools/merge-leads.ps1 -Dir runs/2026-11-27            # writes merged.json there and returns rows
# One row per upstream (Get-LeadKey on Project, else Url); the newest sighting wins, all sources are kept.
# Known = the key is already in ledger.jsonl. New leads first, then newest first. Runs on PowerShell 5.1 and 7.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Dir,
    [string] $Ledger = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lead-key.ps1')
if (!$Ledger) { $Ledger = Join-Path (Split-Path $PSScriptRoot -Parent) 'ledger.jsonl' }

$known = @{}
if (Test-Path -LiteralPath $Ledger) {
    foreach ($line in [IO.File]::ReadAllLines($Ledger)) {
        if ($line.Trim()) { $known[[string] ($line | ConvertFrom-Json).key] = 1 }
    }
}

$shards = @(Get-ChildItem -LiteralPath $Dir -Filter 'discover-*.json' | Sort-Object Name)
if (!$shards) { throw "No discover-*.json shards in $Dir" }
$byKey = [ordered]@{}
$meta = foreach ($s in $shards) {
    $text = [IO.File]::ReadAllText($s.FullName, [Text.Encoding]::UTF8)
    # PowerShell 7 turns ISO strings into local DateTime by default, breaking string order and output format.
    $doc = if ($PSVersionTable.PSVersion.Major -ge 7) { $text | ConvertFrom-Json -DateKind String } else { $text | ConvertFrom-Json }
    foreach ($lead in @($doc.leads)) {
        if (!$lead) { continue }
        $target = if ($lead.Project) { $lead.Project } else { $lead.Url }
        try { $key = Get-LeadKey $target } catch { $key = Get-LeadKey $lead.Url }
        if ($byKey.Contains($key)) {
            $row = $byKey[$key]
            if ($lead.Source -notin $row.Sources) { $row.Sources += $lead.Source }
            if ($lead.TimeUtc -gt $row.TimeUtc) { $row.TimeUtc = $lead.TimeUtc; $row.Title = $lead.Title; $row.Url = $lead.Url }
        } else {
            $byKey[$key] = [pscustomobject]@{
                Key = $key; Known = $known.Contains($key); TimeUtc = $lead.TimeUtc; Title = $lead.Title
                Url = $lead.Url; Project = $lead.Project; Sources = @($lead.Source)
            }
        }
    }
    [pscustomobject]@{ shard = $s.Name; source = $doc.source; fetchedUtc = $doc.fetchedUtc; leads = @($doc.leads).Count }
}
$rows = @($byKey.Values | Sort-Object @{ Expression = 'Known'; Ascending = $true }, @{ Expression = 'TimeUtc'; Descending = $true })
$out = [ordered]@{ mergedUtc = [DateTimeOffset]::UtcNow.ToString('o'); shards = @($meta); leads = $rows }
$path = Join-Path $Dir 'merged.json'
[IO.File]::WriteAllText("$path.partial", (ConvertTo-Json -InputObject $out -Depth 5), [Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath "$path.partial" -Destination $path -Force
$rows
