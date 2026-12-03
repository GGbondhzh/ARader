# Merge, deduplicate, and rank per-source shards (discover-*.json from discover.ps1 -OutDir) into one scored list.
#   ./tools/merge-leads.ps1 -Dir runs/2026-11-27            # writes merged.json there and returns rows
# One row per upstream (shared Project or Url keys); the newest sighting wins, all sources are kept.
# Known = any identity key is in ledger.jsonl. Order: new before known, then Score (below), then newest.
# Score favours author-original links and first-hand titles. 2026-11-27 blind test on 250 HN stories, 12-item budget,
# two judges who opened the pages: Score 15/15 points vs newest 10/11 vs HN points 9/8
# (experiments/rank-signal). Runs on PowerShell 5.1 and 7.
# Feedback adds source adjustments (sum capped at +/-3), or -10 for an unwanted identity.
# 2026-11-29 personal agent: inspired by Linger Dreaming, using only explicit report feedback to steer ranking.
# Pass -Feedback '' to disable it.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Dir,
    [string] $Ledger = '',
    # Titles matching this get +2, others -2 (empty string turns it off). Added after the head-to-head showed
    # off-topic Show HN repos (budget apps, games) filling the top 12. Expanded 2026-11-29 after blind A/B on 4 shard
    # sets (Claude 7:3, Codex 8:3, 0 false positives across 354 leads). Keep ASCII (\uXXXX for Chinese).
    [string] $Topic = '(?i)(?<![a-z0-9])(ai|llms?|gpt|chatgpt|openai|anthropic|deepseek|agents?|agentic|claude|codex|copilot|cursor|windsurf|antigravity|agy|kiro|mcp|skills?|prompts?|rag|tokens?|inference|models?|gemini|qwen\d*(?:vl|coder|math|omni)?|llama\d*|whisper|ollama|vibe[- ]?cod\w*|coding assistant|opencode|mistral|(?:claude[- ]?)?(?:opus|sonnet|haiku)[- ]?\d|claude[- ]?(?:opus|sonnet|haiku)|kimi|diffusion|(?-i:LoRA)|lora[- ]?(?:train\w*|adapter\w*|fine[- ]?tun\w*)|comfyui|flux(?:\.\d+|\d+|[- ]?(?:\d+|dev|schnell|pro|kontext|klein))|krea|image[- ]?(?:gen\w*|edit\w*)|video[- ]?gen\w*|fine[- ]?tun\w*|quantiz\w*|gguf|vllm|sglang|evals?)(?![a-z0-9])|\u6A21\u578B|\u667A\u80FD\u4F53|\u63D0\u793A\u8BCD|\u7F16\u7A0B|\u6587\u751F\u56FE|\u56FE\u751F\u56FE|\u751F\u56FE(?:\u6A21\u578B|\u5DE5\u5177)|\u89C6\u9891\u751F\u6210',   # Chinese terms escaped: 5.1 reads BOM-less files as ANSI
    [string] $Feedback = (Join-Path $PSScriptRoot '../feedback.jsonl')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lead-key.ps1')
. (Join-Path $PSScriptRoot 'feedback-state.ps1')
if (!$Ledger) { $Ledger = Join-Path (Split-Path $PSScriptRoot -Parent) 'ledger.jsonl' }
# [IO.File] resolves relative paths against the process directory, not the PowerShell location: make both absolute.
$Dir = (Resolve-Path -LiteralPath $Dir).Path
if (Test-Path -LiteralPath $Ledger) { $Ledger = (Resolve-Path -LiteralPath $Ledger).Path }
# -DateKind arrived in PowerShell 7.5; 7 turns ISO strings into local DateTime by default, 5.1 does not.
$dateKind = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')
function Read-Json([string] $Text) { if ($dateKind) { $Text | ConvertFrom-Json -DateKind String } else { $Text | ConvertFrom-Json } }

$news = '(^|\.)((techcrunch|theverge|bloomberg|reuters|wsj|nytimes|ft|cnbc|businessinsider|zdnet|theregister|arstechnica|wired|forbes|axios|venturebeat|siliconangle|infoq|404media|engadget|fortune|economist|bbc|theguardian|youtube|twitter|linkedin)\.[a-z]{2,}(\.[a-z]{2,})?|spectrum\.ieee\.org|x\.com)$'
$code = '(^|\.)(github\.com|gitlab\.com|codeberg\.org|huggingface\.co|arxiv\.org|sr\.ht)$'   # whole-label match: linux.com is not x.com
$discussion = '(^|\.)(news\.ycombinator\.com|v2ex\.com|reddit\.com|redd\.it|lobste\.rs)$'
function Get-IdentityKey([string] $Link) {
    if (!$Link) { return }
    try {
        if (([uri] $Link).Host -notmatch $discussion) { Get-LeadKey $Link }
    } catch { }   # An invalid link cannot supply an identity.
}

function Get-OriginalScore([string] $Title, [string] $Link) {
    $h = 0
    $hostName = ''
    if ($Link) { try { $hostName = ([uri] $Link).Host -replace '^www\.' } catch { } }
    if (!$hostName -or $hostName -match $discussion) { $h -= 1 }   # discussion page only
    elseif ($hostName -match $news) { $h -= 2 }
    elseif ($hostName -match $code) { $h += 2 }
    elseif ($hostName.Split('.').Count -le 3) { $h += 1 }                                 # small own site / blog
    if ($Title -match '(?i)^show hn') { $h += 1 }
    if ($Title -match '(?i)\b(i|we|my|our)\b|what broke|lessons|learned|how i|postmortem|benchmark|measured|tested|\bvs\.?\b|compar|experiment|study|open[- ]source|released?\b|v\d+\.\d') { $h += 1 }
    # Whole words only: 'voiceover' contains 'ceo' (2026-11-27 false penalty).
    if ($Title -match '(?i)(?<![a-z])(announc\w*|introduc\w*|launch\w*|funding|raises|acquir\w*|lawsuit|ceo|stocks?)(?![a-z])') { $h -= 1 }
    if ($Topic) { if ($Title -match $Topic) { $h += 2 } else { $h -= 2 } }
    $h
}

$known = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)   # keys are case-sensitive (YouTube ids)
if (Test-Path -LiteralPath $Ledger) {
    foreach ($line in [IO.File]::ReadAllLines($Ledger)) {
        if (!$line.Trim()) { continue }
        $r = $line | ConvertFrom-Json
        if ($r.key) { [void] $known.Add([string] $r.key) }
        if ($r.url) { try { [void] $known.Add((Get-LeadKey ([string] $r.url))) } catch { } }
    }
}

$shards = @(Get-ChildItem -LiteralPath $Dir -Filter 'discover-*.json' | Sort-Object Name)
if (!$shards) { throw "No discover-*.json shards in $Dir" }
$byKey = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$sightings = [Collections.Generic.List[object]]::new()
$meta = foreach ($s in $shards) {
    $text = [IO.File]::ReadAllText($s.FullName, [Text.Encoding]::UTF8)
    $doc = Read-Json $text
    foreach ($lead in @($doc.leads)) {
        if (!$lead) { continue }
        $projectKey = Get-IdentityKey $lead.Project
        $urlKey = Get-IdentityKey $lead.Url
        $keys = @($projectKey, $urlKey | Where-Object { $_ })
        if (!$keys.Count) { $keys = @(Get-LeadKey $lead.Url) }   # Keep discussion-only leads under their own key.

        $group = $null
        foreach ($key in $keys) {
            if (!$byKey.ContainsKey($key)) { continue }
            $match = $byKey[$key]
            if (!$group) {
                $group = $match
            } elseif (![object]::ReferenceEquals($group, $match)) {
                # A lead can connect a paper group and a repo group that were already seen separately.
                foreach ($alias in $match.Keys) {
                    $byKey[$alias] = $group
                    $group.Keys.Add($alias)
                }
            }
        }
        if (!$group) {
            $group = [pscustomobject]@{ Keys = [Collections.Generic.List[string]]::new(); Row = $null; ProjectRank = 0; ProjectTime = $null }
        }
        foreach ($key in $keys) {
            if ($byKey.ContainsKey($key)) { continue }
            $byKey.Add($key, $group)
            $group.Keys.Add($key)
        }
        # An explicit Project-to-Url relationship takes precedence over a discussion's outbound link.
        $projectRank = if ($projectKey) { 1 + [int]($urlKey -and $urlKey -cne $projectKey) } else { 0 }
        $sightings.Add([pscustomobject]@{ Lead = $lead; Key = $keys[0]; ProjectRank = $projectRank })
    }
    [pscustomobject]@{ shard = $s.Name; source = $doc.source; fetchedUtc = $doc.fetchedUtc; leads = @($doc.leads).Count }
}
$merged = foreach ($sighting in $sightings) {
    $lead = $sighting.Lead
    $group = $byKey[$sighting.Key]
    $time = $lead.TimeUtc
    if ($time -is [datetime]) { $time = $time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $row = $group.Row
    $isNew = !$row
    $snip = if ($lead.PSObject.Properties['Snippet'] -and $lead.Snippet) { [string]$lead.Snippet } else { '' }
    if ($isNew) {
        $isKnown = [bool]($group.Keys | Where-Object { $known.Contains($_) } | Select-Object -First 1)
        $knownRepoUpdate = $false
        if (!$isKnown) {
            foreach ($k in $group.Keys) {
                if ($k -match '^gh-rel:([^/@#]+/[^/@#]+)@') {
                    if ($known.Contains("gh:$($Matches[1])")) { $knownRepoUpdate = $true; break }
                }
            }
        }
        $row = [pscustomobject]@{
            Key = $sighting.Key; Known = $isKnown; KnownRepoUpdate = $knownRepoUpdate
            TimeUtc = $time; Title = $lead.Title; Url = $lead.Url; Project = $null; Sources = @($lead.Source)
            Snippet = $snip
        }
        $group.Row = $row
    } else {
        if ($lead.Source -notin $row.Sources) { $row.Sources += $lead.Source }
        if ($snip.Length -gt ([string]$row.Snippet).Length) { $row.Snippet = $snip }
        if ($time -gt $row.TimeUtc) {
            $row.TimeUtc = $time
            $row.Title = $lead.Title
            $row.Url = $lead.Url
        }
    }
    if ($sighting.ProjectRank -gt $group.ProjectRank -or
        ($sighting.ProjectRank -gt 0 -and $sighting.ProjectRank -eq $group.ProjectRank -and $time -gt $group.ProjectTime)) {
        $group.ProjectRank = $sighting.ProjectRank
        $group.ProjectTime = $time
        $row.Project = $lead.Project
        $row.Key = $sighting.Key
    }
    if ($isNew) { $row }
}
# Rows seen only on the skills.sh install chart drop 4: on 2026-11-29 all 7 such rows in the unseen top 12 were cloud-API
# promos or */superpowers mirrors (scored 0 by Codex/agy triage) and pushed first-hand posts down. Seen elsewhere too: no penalty.
$installOnly = 'skills.sh Trending'
$feedbackState = Read-FeedbackState $Feedback
foreach ($row in $merged) {
    $score = Get-OriginalScore $row.Title $(if ($row.Project) { $row.Project } else { $row.Url })
    if (@($row.Sources | Where-Object { $_ -ne $installOnly }).Count -eq 0) { $score -= 4 }
    $adjustment = 0
    foreach ($source in $row.Sources) {
        if ($source -and $feedbackState.Sources.ContainsKey($source)) {
            $adjustment += $feedbackState.Sources[$source].adj
        }
    }
    $adjustment = [math]::Max(-3, [math]::Min(3, $adjustment))
    foreach ($key in $byKey[$row.Key].Keys) {
        if ($feedbackState.Keys.ContainsKey($key) -and $feedbackState.Keys[$key].verdict -eq 'unwanted') {
            $adjustment = -10
            break
        }
        if ($key -match '^gh-rel:([^/@#]+/[^/@#]+)@') {
            $parentKey = "gh:$($Matches[1])"
            if ($feedbackState.Keys.ContainsKey($parentKey) -and $feedbackState.Keys[$parentKey].verdict -eq 'unwanted') {
                $adjustment = -10
                break
            }
        }
    }
    $score += $adjustment
    $row | Add-Member -NotePropertyName Feedback -NotePropertyValue $adjustment
    $row | Add-Member -NotePropertyName Score -NotePropertyValue $score -Force
}
$rows = @($merged | Sort-Object @{ Expression = 'Known'; Ascending = $true }, @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'TimeUtc'; Descending = $true })
$out = [ordered]@{ mergedUtc = [DateTimeOffset]::UtcNow.ToString('o'); shards = @($meta); leads = $rows }
$path = Join-Path $Dir 'merged.json'
[IO.File]::WriteAllText("$path.partial", (ConvertTo-Json -InputObject $out -Depth 5), [Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath "$path.partial" -Destination $path -Force
$rows
