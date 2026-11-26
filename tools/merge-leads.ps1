# Merge per-source shards (discover-*.json from discover.ps1 -OutDir) into one ranked list.
#   ./tools/merge-leads.ps1 -Dir runs/2026-11-27            # writes merged.json there and returns rows
# One row per upstream (Get-LeadKey on Project, else Url); the newest sighting wins, all sources are kept.
# Known = the key is already in ledger.jsonl. Order: new before known, then Score (below), then newest.
# Score favours author-original links and first-hand titles. 2026-11-27 blind test on 250 HN stories, 12-item budget,
# two judges who opened the pages: Score 15/15 points vs newest 10/11 vs HN points 9/8
# (experiments/rank-signal). Runs on PowerShell 5.1 and 7.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Dir,
    [string] $Ledger = '',
    # Titles matching this get +2, others -2 (empty string turns it off). Added after the head-to-head showed
    # off-topic Show HN repos (budget apps, games) filling the top 12.
    [string] $Topic = '(?i)(?<![a-z0-9])(ai|llms?|gpt|chatgpt|openai|anthropic|deepseek|agents?|agentic|claude|codex|copilot|cursor|windsurf|antigravity|kiro|mcp|skills?|prompts?|rag|tokens?|inference|models?|gemini|qwen|llama|whisper|ollama|vibe[- ]?cod\w*|coding assistant)(?![a-z0-9])|\u6A21\u578B|\u667A\u80FD\u4F53|\u63D0\u793A\u8BCD|\u7F16\u7A0B'   # Chinese terms escaped: 5.1 reads BOM-less files as ANSI
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lead-key.ps1')
if (!$Ledger) { $Ledger = Join-Path (Split-Path $PSScriptRoot -Parent) 'ledger.jsonl' }
# [IO.File] resolves relative paths against the process directory, not the PowerShell location: make both absolute.
$Dir = (Resolve-Path -LiteralPath $Dir).Path
if (Test-Path -LiteralPath $Ledger) { $Ledger = (Resolve-Path -LiteralPath $Ledger).Path }
# -DateKind arrived in PowerShell 7.5; 7 turns ISO strings into local DateTime by default, 5.1 does not.
$dateKind = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')
function Read-Json([string] $Text) { if ($dateKind) { $Text | ConvertFrom-Json -DateKind String } else { $Text | ConvertFrom-Json } }

$news = '(^|\.)((techcrunch|theverge|bloomberg|reuters|wsj|nytimes|ft|cnbc|businessinsider|zdnet|theregister|arstechnica|wired|forbes|axios|venturebeat|siliconangle|infoq|404media|engadget|fortune|economist|bbc|theguardian|youtube|twitter|linkedin)\.[a-z]{2,}(\.[a-z]{2,})?|spectrum\.ieee\.org|x\.com)$'
$code = '(^|\.)(github\.com|gitlab\.com|codeberg\.org|huggingface\.co|arxiv\.org|sr\.ht)$'   # whole-label match: linux.com is not x.com
function Get-OriginalScore([string] $Title, [string] $Link) {
    $h = 0
    $hostName = ''
    if ($Link) { try { $hostName = ([uri] $Link).Host -replace '^www\.' } catch { } }
    if (!$hostName -or $hostName -match '(^|\.)(news\.ycombinator\.com|v2ex\.com|reddit\.com|redd\.it)$') { $h -= 1 }   # discussion page only
    elseif ($hostName -match $news) { $h -= 2 }
    elseif ($hostName -match $code) { $h += 2 }
    elseif ($hostName.Split('.').Count -le 3) { $h += 1 }                                 # small own site / blog
    if ($Title -match '(?i)^show hn') { $h += 1 }
    if ($Title -match '(?i)\b(i|we|my|our)\b|what broke|lessons|learned|how i|postmortem|benchmark|measured|tested|\bvs\.?\b|compar|experiment|study|open[- ]source|released?\b|v\d+\.\d') { $h += 1 }
    if ($Title -match '(?i)announc|introduc|launch|funding|raises|acquir|lawsuit|ceo|stock') { $h -= 1 }
    if ($Topic) { if ($Title -match $Topic) { $h += 2 } else { $h -= 2 } }
    $h
}

$known = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)   # keys are case-sensitive (YouTube ids)
if (Test-Path -LiteralPath $Ledger) {
    foreach ($line in [IO.File]::ReadAllLines($Ledger)) {
        if (!$line.Trim()) { continue }; $r = $line | ConvertFrom-Json; $k = [string] $r.key; if ($r.url) { try { $k = Get-LeadKey ([string] $r.url) } catch { } }; [void] $known.Add($k)   # recomputed like knowledge.ps1
    }
}

$shards = @(Get-ChildItem -LiteralPath $Dir -Filter 'discover-*.json' | Sort-Object Name)
if (!$shards) { throw "No discover-*.json shards in $Dir" }
$byKey = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
$meta = foreach ($s in $shards) {
    $text = [IO.File]::ReadAllText($s.FullName, [Text.Encoding]::UTF8)
    $doc = Read-Json $text
    foreach ($lead in @($doc.leads)) {
        if (!$lead) { continue }
        $target = if ($lead.Project) { $lead.Project } else { $lead.Url }
        try { $key = Get-LeadKey $target } catch { $key = Get-LeadKey $lead.Url }
        if ($byKey.Contains($key)) {
            $row = $byKey[$key]
            if ($lead.Source -notin $row.Sources) { $row.Sources += $lead.Source }
            if ($lead.TimeUtc -gt $row.TimeUtc) { $row.TimeUtc = $lead.TimeUtc; $row.Title = $lead.Title; $row.Url = $lead.Url; if ($lead.Project) { $row.Project = $lead.Project } }
        } else {
            $byKey[$key] = [pscustomobject]@{
                Key = $key; Known = $known.Contains($key); TimeUtc = $lead.TimeUtc; Title = $lead.Title
                Url = $lead.Url; Project = $lead.Project; Sources = @($lead.Source)
            }
        }
    }
    [pscustomobject]@{ shard = $s.Name; source = $doc.source; fetchedUtc = $doc.fetchedUtc; leads = @($doc.leads).Count }
}
foreach ($row in $byKey.Values) {
    $row | Add-Member -NotePropertyName Score -NotePropertyValue (Get-OriginalScore $row.Title $(if ($row.Project) { $row.Project } else { $row.Url })) -Force
}
$rows = @($byKey.Values | Sort-Object @{ Expression = 'Known'; Ascending = $true }, @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'TimeUtc'; Descending = $true })
$out = [ordered]@{ mergedUtc = [DateTimeOffset]::UtcNow.ToString('o'); shards = @($meta); leads = $rows }
$path = Join-Path $Dir 'merged.json'
[IO.File]::WriteAllText("$path.partial", (ConvertTo-Json -InputObject $out -Depth 5), [Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath "$path.partial" -Destination $path -Force
$rows
