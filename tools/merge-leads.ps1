# Merge, deduplicate, and rank per-source shards (discover-*.json from discover.ps1 -OutDir) into one scored list.
#   ./tools/merge-leads.ps1 -Dir <ai-atlas>/daily/2026/11/27/raw   # writes merged.json there and returns rows
# One row per upstream (shared Project or Url keys); the newest sighting wins, all sources are kept.
# Known = any identity key is in the ledger (-Ledger: a .jsonl file or a folder of shards; default ai-atlas leads/). Order: new before known, then Score (below), then newest.
# Score favours author-original links and first-hand titles. 2026-11-27 blind test on 250 HN stories, 12-item budget,
# two judges who opened the pages: Score 15/15 points vs newest 10/11 vs HN points 9/8
# (experiments/rank-signal). Runs on PowerShell 5.1 and 7.
# Feedback adds source adjustments (sum capped at +/-3), or -10 for an unwanted identity.
# 2026-11-29 personal agent: inspired by Linger Dreaming, using only explicit report feedback to steer ranking.
# Pass -Feedback '' to disable it; default ai-atlas state/feedback.jsonl.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Dir,
    [string] $Ledger = '',
    # Titles matching this get +2, others -2 (empty string turns it off). Added after the head-to-head showed
    # off-topic Show HN repos (budget apps, games) filling the top 12. Expanded 2026-11-29 after blind A/B on 4 shard
    # sets (Claude 7:3, Codex 8:3, 0 false positives across 354 leads). Keep ASCII (\uXXXX for Chinese).
    [string] $Topic = '(?i)(?<![a-z0-9])(ai|llms?|gpt|chatgpt|openai|anthropic|deepseek|agents?|agentic|claude|codex|copilot|cursor|windsurf|antigravity|agy|kiro|mcp|skills?|prompts?|rag|tokens?|inference|models?|gemini|qwen\d*(?:vl|coder|math|omni)?|llama\d*|whisper|ollama|vibe[- ]?cod\w*|coding assistant|opencode|mistral|(?:claude[- ]?)?(?:opus|sonnet|haiku)[- ]?\d|claude[- ]?(?:opus|sonnet|haiku)|kimi|diffusion|(?-i:LoRA)|lora[- ]?(?:train\w*|adapter\w*|fine[- ]?tun\w*)|comfyui|flux(?:\.\d+|\d+|[- ]?(?:\d+|dev|schnell|pro|kontext|klein))|krea|image[- ]?(?:gen\w*|edit\w*)|video[- ]?gen\w*|fine[- ]?tun\w*|quantiz\w*|gguf|vllm|sglang|evals?)(?![a-z0-9])|\u6A21\u578B|\u667A\u80FD\u4F53|\u63D0\u793A\u8BCD|\u7F16\u7A0B|\u6587\u751F\u56FE|\u56FE\u751F\u56FE|\u751F\u56FE(?:\u6A21\u578B|\u5DE5\u5177)|\u89C6\u9891\u751F\u6210',   # Chinese terms escaped: 5.1 reads BOM-less files as ANSI
    [string] $Feedback
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lead-key.ps1')
. (Join-Path $PSScriptRoot 'feedback-state.ps1')
. (Join-Path $PSScriptRoot 'atlas.ps1')
if (!$Ledger -or !$PSBoundParameters.ContainsKey('Feedback')) { $atlas = Get-AtlasRoot }
if (!$Ledger) { $Ledger = Join-Path $atlas 'leads' }
if (!$PSBoundParameters.ContainsKey('Feedback')) { $Feedback = Join-Path $atlas 'state/feedback.jsonl' }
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

# Extract a canonical GitHub/arXiv/HuggingFace URL from a discussion snippet when Project is missing.
# Rejects truncated URLs (e.g. "..." or Unicode ellipsis) and non-repo GitHub/HuggingFace routes.
# Returns @{ Url; Mergeable } where Mergeable=$false for issue/PR/blob subpaths or multi-repo comparison snippets.
$ghReserved = '^(settings|orgs|topics|sponsors|features|marketplace|explore|login|signup|issues|pulls|notifications|about|pricing|enterprise|security|site|collections|events|trending|search|apps|new|codespaces)$'
$hfReserved = '^(papers|datasets|spaces|collections|docs|settings|login|join|models|pricing|enterprise|tasks|organizations|blog|posts|hub)$'
function Extract-SnippetProject([string] $Snippet) {
    if (!$Snippet) { return $null }
    $rx = 'https?://(?:github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[^\s)\]"'']+)?|arxiv\.org/(?:abs|pdf|html)/\d{4}\.\d{4,5}|huggingface\.co/(?:papers/\d{4}\.\d{4,5}|(?:datasets|spaces)/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))'
    $found = [Collections.Generic.List[object]]::new()
    $distinctKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($m in [regex]::Matches($Snippet, $rx, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
        $raw = $m.Value
        if ($raw.Contains('..')) { continue }
        $after = $m.Index + $m.Length
        if ($after -lt $Snippet.Length -and $Snippet[$after] -eq [char]0x2026) { continue }
        $cand = $raw.TrimEnd('.', ',', ';', ':', '!', '?', ')', ']', '"', "'")
        if ($cand.Contains('..') -or $cand.EndsWith('/')) { continue }
        $isSubpath = $false
        if ($cand -match '(?i)^https?://github\.com/([^/]+)/([^/]+)(/.*)?$') {
            $owner = $Matches[1]; $repo = $Matches[2]; $rest = [string]$Matches[3]
            if ($owner -match $ghReserved -or $repo -match '^\.+$') { continue }
            if ($rest -and $rest -notmatch '(?i)^/releases/tag/[^/]') { $isSubpath = $true }
        } elseif ($cand -match '(?i)^https?://huggingface\.co/([^/]+)/([^/]+)$') {
            if ($Matches[1] -match $hfReserved -and !($Matches[1] -ieq 'papers' -and $Matches[2] -match '^\d{4}\.\d{4,5}$')) { continue }
        }
        $ck = Get-IdentityKey $cand
        if (!$ck) { continue }
        [void]$distinctKeys.Add($ck)
        $found.Add([pscustomobject]@{ Url = $cand; Key = $ck; IsSubpath = $isSubpath })
    }
    if ($found.Count -eq 0) { return $null }
    $first = $found[0]
    $mergeable = (!$first.IsSubpath) -and ($distinctKeys.Count -eq 1)
    [pscustomobject]@{ Url = $first.Url; Key = $first.Key; Mergeable = $mergeable }
}

# Normalized title key for deduplicating cross-posted discussion-only threads (no external project link).
# Excludes generic recurring community thread titles to avoid false merges across unrelated discussions.
$genericTitleRx = '(?i)\b(weekly|daily|monthly|megathread|self[- ]?promotion|showcase thread|what is the best|what are your|how do you use|anyone else)\b'
function Get-DiscussionTitleKey([string] $Title) {
    if (!$Title -or $Title -match $genericTitleRx) { return $null }
    $t = ($Title -replace '\s*\[(?:r/\w+\s+\d+|\d+|\+\d+\s+stars\s+[^\]]+|(?:Trendshift|Juejin)\s+#\d+|\d+\s+installs[^\]]*)\]\s*$', '').ToLowerInvariant()
    $t = ([regex]::Replace($t, '[^a-z0-9\u4e00-\u9fff]+', ' ')).Trim()
    if ($t.Length -lt 24) { return $null }
    "title:$t"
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
$ledgerFiles = if (Test-Path -LiteralPath $Ledger -PathType Container) { @(Get-ChildItem -LiteralPath $Ledger -Recurse -File -Filter '*.jsonl' | ForEach-Object FullName) }
    elseif (Test-Path -LiteralPath $Ledger -PathType Leaf) { @($Ledger) } else { @() }
foreach ($ledgerFile in $ledgerFiles) {
    foreach ($line in [IO.File]::ReadAllLines($ledgerFile)) {
        if (!$line.Trim()) { continue }
        $r = $line | ConvertFrom-Json
        if ($r.key) { [void] $known.Add([string] $r.key) }
        if ($r.url) { try { [void] $known.Add((Get-LeadKey ([string] $r.url))) } catch { } }
    }
}

$shards = @(Get-ChildItem -LiteralPath $Dir -Filter 'discover-*.json' | Sort-Object Name)
if (!$shards) { throw "No discover-*.json shards in $Dir" }
$byKey = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$byTitle = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$sightings = [Collections.Generic.List[object]]::new()
$meta = foreach ($s in $shards) {
    $text = [IO.File]::ReadAllText($s.FullName, [Text.Encoding]::UTF8)
    $doc = Read-Json $text
    foreach ($lead in @($doc.leads)) {
        if (!$lead) { continue }
        $leadSnip = if ($lead.PSObject.Properties['Snippet'] -and $lead.Snippet) { [string]$lead.Snippet } else { '' }
        $effProject = $lead.Project
        $projectKey = Get-IdentityKey $lead.Project
        $urlKey = Get-IdentityKey $lead.Url
        $discSelfKey = $null
        try { if ($lead.Url) { $discSelfKey = Get-LeadKey ([string]$lead.Url) } } catch { }
        $fromSnippet = $false
        if (!$projectKey -and !$urlKey -and $leadSnip) {
            $snipInfo = Extract-SnippetProject $leadSnip
            if ($snipInfo) {
                $effProject = $snipInfo.Url
                $fromSnippet = $true
                # Only merge on snippet-extracted repo keys when unseen, single-repo, and not an issue/PR/blob subpath.
                if ($snipInfo.Mergeable -and !$known.Contains($snipInfo.Key)) { $projectKey = $snipInfo.Key }
            }
        }
        $keys = [Collections.Generic.List[string]]::new()
        if ($projectKey) { $keys.Add($projectKey) }
        if ($urlKey -and !$keys.Contains($urlKey)) { $keys.Add($urlKey) }
        $isDiscussionOnly = ($keys.Count -eq 0)
        # For discussion-only or snippet-extracted rows, keep the discussion's own key as an alias so ledger (Known) and feedback (unwanted) still match.
        if (($isDiscussionOnly -or $fromSnippet) -and $discSelfKey -and !$keys.Contains($discSelfKey)) { $keys.Add($discSelfKey) }
        $leadTimeDto = $null
        try { $leadTimeDto = [DateTimeOffset]::Parse([string]$lead.TimeUtc, [Globalization.CultureInfo]::InvariantCulture) } catch { }
        $titleKey = if ($isDiscussionOnly) { Get-DiscussionTitleKey ([string]$lead.Title) } else { $null }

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
                    if (!$group.Keys.Contains($alias)) { $group.Keys.Add($alias) }
                }
                foreach ($tk in $match.TitleKeys) {
                    $byTitle[$tk] = $group
                    if (!$group.TitleKeys.Contains($tk)) { $group.TitleKeys.Add($tk) }
                }
            }
        }
        if ($titleKey -and $byTitle.ContainsKey($titleKey)) {
            $tMatch = $byTitle[$titleKey]
            $within24h = $true
            if ($null -ne $leadTimeDto -and $null -ne $tMatch.FirstTimeDto) {
                $within24h = ([math]::Abs(($leadTimeDto - $tMatch.FirstTimeDto).TotalHours) -le 24.0)
            }
            if ($within24h) {
                if (!$group) {
                    $group = $tMatch
                } elseif (![object]::ReferenceEquals($group, $tMatch)) {
                    foreach ($alias in $tMatch.Keys) {
                        $byKey[$alias] = $group
                        if (!$group.Keys.Contains($alias)) { $group.Keys.Add($alias) }
                    }
                    foreach ($tk in $tMatch.TitleKeys) {
                        $byTitle[$tk] = $group
                        if (!$group.TitleKeys.Contains($tk)) { $group.TitleKeys.Add($tk) }
                    }
                }
            }
        }
        if (!$group) {
            $group = [pscustomobject]@{ Keys = [Collections.Generic.List[string]]::new(); TitleKeys = [Collections.Generic.List[string]]::new(); Row = $null; ProjectRank = 0; ProjectTime = $null; FirstTimeDto = $leadTimeDto }
        }
        foreach ($key in $keys) {
            if ($byKey.ContainsKey($key)) { continue }
            $byKey.Add($key, $group)
            $group.Keys.Add($key)
        }
        if ($titleKey) {
            $byTitle[$titleKey] = $group
            if (!$group.TitleKeys.Contains($titleKey)) { $group.TitleKeys.Add($titleKey) }
        }
        # Precedence: explicit Project+Url (3) > explicit Project (2) > snippet-extracted Project (1) > none (0).
        $projectRank = if ($lead.Project -and $projectKey) { 2 + [int]($urlKey -and $urlKey -cne $projectKey) }
            elseif ($fromSnippet -and $effProject) { 1 }
            else { 0 }
        $sightings.Add([pscustomobject]@{ Lead = $lead; Key = $keys[0]; ProjectRank = $projectRank; EffectiveProject = $effProject; MergeByProjectKey = [bool]$projectKey })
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
    $leadEng = Get-LeadEngagement ([string]$lead.Title)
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
            Snippet = $snip; MaxEngagement = $leadEng
        }
        $group.Row = $row
    } else {
        if ($lead.Source -notin $row.Sources) { $row.Sources += $lead.Source }
        if ($snip.Length -gt ([string]$row.Snippet).Length) { $row.Snippet = $snip }
        if ($leadEng -gt [double]$row.MaxEngagement) { $row.MaxEngagement = $leadEng }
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
        $row.Project = $sighting.EffectiveProject
        if ($sighting.MergeByProjectKey) { $row.Key = $sighting.Key }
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
    $isBarePre = Test-BarePrerelease ([string]$row.Key) ([string]$row.Snippet)
    if ($isBarePre) { $score -= 5 }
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
    $row | Add-Member -NotePropertyName IsBarePrerelease -NotePropertyValue $isBarePre -Force
    $row | Add-Member -NotePropertyName Feedback -NotePropertyValue $adjustment
    $row | Add-Member -NotePropertyName Score -NotePropertyValue $score -Force
}
$rows = @($merged | Sort-Object @{ Expression = 'Known'; Ascending = $true }, @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'TimeUtc'; Descending = $true })
$out = [ordered]@{ mergedUtc = [DateTimeOffset]::UtcNow.ToString('o'); shards = @($meta); leads = $rows }
$path = Join-Path $Dir 'merged.json'
[IO.File]::WriteAllText("$path.partial", (ConvertTo-Json -InputObject $out -Depth 5), [Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath "$path.partial" -Destination $path -Force
$rows
