# Runs on Windows PowerShell 5.1 and 7 (keep ASCII): the Codex write sandbox could not start pwsh.
# What is known, what is pending, where to look next. Data: ai-atlas leads/YYYY/MM.jsonl (append-only, last row per key wins).
#   -Root is the ai-atlas folder (default: tools/atlas.ps1 Get-AtlasRoot).
#   ./tools/knowledge.ps1                          brief for the start of a run
#   ./tools/knowledge.ps1 -Find video,render       ledger + notes + local skills
#   ./tools/knowledge.ps1 -Plan 10                 split a review budget over sources
#   ./tools/knowledge.ps1 -Add @{url='..';source='V2EX';status='read';note='..'}
#   ./tools/knowledge.ps1 -AddJson '{"url":"..","source":"V2EX","status":"read","note":".."}'  # cross-process / sandbox (or -AddJson - via stdin)
[CmdletBinding(DefaultParameterSetName = 'Brief')]
param(
    [Parameter(ParameterSetName = 'Find', Mandatory)] [string[]] $Find,
    [Parameter(ParameterSetName = 'Plan', Mandatory)] [ValidateRange(1, 200)] [int] $Plan,
    [Parameter(ParameterSetName = 'Add', Mandatory)] [hashtable] $Add,
    [Parameter(ParameterSetName = 'AddJson', Mandatory)] [string] $AddJson,
    [switch] $DryRun,
    [switch] $Idempotent,
    [string] $Root,
    [datetime] $Today = (Get-Date)
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'atlas.ps1')
$Root = Get-AtlasRoot $Root   # 5.1 -File leaves it empty in param()
$file = Get-AtlasLedgerShard $Root $Today   # new rows go to the shard of the run date
$statuses = 'seen', 'read', 'tried', 'adopted', 'parked', 'rejected', 'blocked'

. (Join-Path $PSScriptRoot 'lead-key.ps1')   # Get-LeadKey

$n = 0
$rows = @(foreach ($shard in Get-AtlasLedgerFiles $Root) {
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($shard)) {
        $n++
        if ($line.Trim()) { try { $line | ConvertFrom-Json } catch { throw "$shard line $n is not valid JSON" } }
    }
})
$latest = [ordered]@{}
$i = 0
# Keys are recomputed from url on load so rule changes in lead-key.ps1 (2026-11-27: YouTube/Reddit ids) keep old
# rows and their via links matching; the stored key is only a fallback for rows without a url.
foreach ($r in $rows) {
    $r | Add-Member -NotePropertyName seq -NotePropertyValue ($i++) -Force
    if ($r.url) { try { $r.key = Get-LeadKey ([string] $r.url) } catch { } }
    $v = [string] $r.via   # stored as a key; old generic keys look like host/path
    if ($v -match '^https?://') { try { $r.via = Get-LeadKey $v } catch { } }
    elseif ($v -match '^[a-z0-9.-]+\.[a-z]{2,}/' ) { try { $r.via = Get-LeadKey "https://$v" } catch { } }
    $latest[[string] $r.key] = $r
}

# Useful = changed a decision. One entry plus everything it led to (via) counts once, so following links never costs the source.
# Last 10 finished entries per source; smoothing covers small samples.
function Get-SourceScore {
    $chains = @{}
    foreach ($r in $latest.Values) {
        $rootKey = [string] $r.key; $hops = 0
        while ($latest.Contains($rootKey) -and $latest[$rootKey].via -and $hops -lt 10) { $rootKey = [string] $latest[$rootKey].via; $hops++ }
        if (!$chains.ContainsKey($rootKey)) { $chains[$rootKey] = @() }
        $chains[$rootKey] += $r
    }
    $finished = @(foreach ($c in $chains.Values) {
        $done = @($c | Where-Object status -ne 'seen')
        if ($done) {
            $first = $c | Sort-Object seq | Select-Object -First 1
            [pscustomobject]@{ source = $first.source; date = ($done.date | Sort-Object | Select-Object -Last 1); seq = ($done.seq | Measure-Object -Maximum).Maximum
                changed = [bool] @($done | Where-Object changed).Count; status = $(if (@($done | Where-Object status -ne 'blocked').Count) { 'read' } else { 'blocked' }) }
        }
    })
    foreach ($g in $latest.Values | Group-Object source) {
        $recent = @($finished | Where-Object source -eq $g.Name | Sort-Object date, seq | Select-Object -Last 10)
        $useful = @($recent | Where-Object changed).Count
        [pscustomobject]@{
            Source = $g.Name; Reviewed = $recent.Count; Useful = $useful
            Blocked = @($recent | Where-Object status -eq 'blocked').Count
            Weight = [math]::Round(($useful + 1) / ($recent.Count + 2), 2)
            Last = ($g.Group.date | Sort-Object | Select-Object -Last 1)
        }
    }
}

if ($PSCmdlet.ParameterSetName -eq 'AddJson') {
    $raw = if ($AddJson -eq '-') { [Console]::In.ReadToEnd() } else { $AddJson }
    $trimmed = if ($null -eq $raw) { '' } else { $raw.Trim() }
    if (!$trimmed) { throw 'AddJson is empty; expected a JSON object.' }
    try { $obj = $trimmed | ConvertFrom-Json } catch { throw "AddJson is not valid JSON: $($_.Exception.Message)" }
    if (!$trimmed.StartsWith('{') -or $null -eq $obj -or $obj -isnot [pscustomobject]) { throw 'AddJson must be a JSON object.' }
    $Add = @{}
    foreach ($p in $obj.PSObject.Properties) { $Add[$p.Name] = $p.Value }
}

switch ($PSCmdlet.ParameterSetName) {
    { $_ -in 'Add', 'AddJson' } {
        $extra = @($Add.Keys | Where-Object { $_ -notin 'url', 'source', 'via', 'status', 'note', 'changed', 'reopen', 'due', 'method' })
        if ($extra) { throw "Unknown fields: $($extra -join ', ')" }
        if ($Add.status -notin $statuses) { throw "status must be one of: $($statuses -join ', ')" }
        if (!$Add.note) { throw 'note required: what was learned, or why it was not.' }
        if ($Add.status -in 'parked', 'blocked' -and !$Add.reopen -and !$Add.due) { throw "$($Add.status) needs reopen (condition) or due (date)." }
        if ($Add.status -eq 'blocked' -and !$Add.method) { throw 'blocked needs method (what approach failed).' }
        if ($Add.due) { $null = [datetime]::ParseExact($Add.due, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture) }
        $key = Get-LeadKey $Add.url
        $source = $Add.source
        $viaKey = $null
        if ($Add.via) {                       # credit goes to the entry that led here
            # Agents copy keys from merged.json (e.g. reddit:1ye5kfq); a canonical key is accepted as-is. 2026-12-07: two
            # unattended dailies never shipped because via='reddit:<id>' failed the URL check three ticks in a row.
            $viaKey = if ([string]$Add.via -match '^(paper|gh|gh-rel|reddit|youtube):\S+$') { ([string]$Add.via).Trim() } else { Get-LeadKey $Add.via }
            if (!$latest.Contains($viaKey)) { throw "via is not in the ledger yet: $viaKey" }
            $source = $latest[$viaKey].source
        }
        if ($latest.Contains($key)) {
            $source = $latest[$key].source    # first discoverer keeps the credit
            if (!$viaKey) { $viaKey = $latest[$key].via }
        }
        if (!$source) { throw 'source or via required.' }
        $row = [ordered]@{ id = (Get-AtlasLeadId $key); date = $Today.ToString('yyyy-MM-dd'); key = $key; url = $Add.url; source = $source; via = $viaKey
            status = $Add.status; changed = $Add.changed; note = $Add.note; reopen = $Add.reopen; due = $Add.due; method = $Add.method }
        $out = [ordered]@{}
        foreach ($k in $row.Keys) { if ($row[$k]) { $out[$k] = $row[$k] } }
        if ($Idempotent -and $rows.Count) {
            # Compare full normalized record fields (excluding seq) so legitimate updates (e.g. reopen v1 -> v2) are kept.
            $sameFields = 'date', 'key', 'url', 'source', 'via', 'status', 'changed', 'note', 'reopen', 'due', 'method'
            $isDup = $false
            foreach ($prev in $rows) {
                $matchAll = $true
                foreach ($f in $sameFields) {
                    $pv = if ($prev.PSObject.Properties[$f]) { [string] $prev.$f } else { '' }
                    $nv = if ($out.Contains($f)) { [string] $out[$f] } else { '' }
                    if ($pv -cne $nv) { $matchAll = $false; break }
                }
                if ($matchAll) { $isDup = $true; break }
            }
            if ($isDup) { return [pscustomobject] $out }
        }
        if (!$DryRun) {
            $null = New-Item -ItemType Directory -Force (Split-Path $file -Parent)
            $prefix = ''
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                $fi = Get-Item -LiteralPath $file
                if ($fi.Length -gt 0) {
                    $fs = [IO.FileStream]::new($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
                    try { $fs.Seek(-1, [IO.SeekOrigin]::End) | Out-Null; if ($fs.ReadByte() -ne 10) { $prefix = "`n" } } finally { $fs.Dispose() }
                }
            }
            [IO.File]::AppendAllText($file, ($prefix + ($out | ConvertTo-Json -Compress) + "`n"))
        }
        [pscustomobject] $out
    }
    'Plan' {
        $all = @(Get-SourceScore)
        # A source nobody has managed to read competes only for the explore share.
        $scores = @($all | Where-Object { $_.Reviewed -eq 0 -or $_.Blocked -lt $_.Reviewed })
        $shut = @($all | Where-Object { $_.Reviewed -and $_.Blocked -eq $_.Reviewed } | ForEach-Object Source)
        $explore = [int][math]::Max(1, [math]::Round($Plan / 5))
        $known = $Plan - $explore
        $sum = ($scores | Measure-Object Weight -Sum).Sum
        $parts = @(foreach ($s in $scores) {
            $exact = $known * $s.Weight / $sum
            [pscustomobject]@{ Source = $s.Source; Slots = [int][math]::Floor($exact); Rest = $exact - [math]::Floor($exact); Weight = $s.Weight; Reviewed = $s.Reviewed; Last = $s.Last }
        })
        if ($parts) {
            $left = $known - ($parts | Measure-Object Slots -Sum).Sum
            # Ties go to the source looked at longest ago.
            if ($left) { $parts | Sort-Object @{ e = 'Rest'; Descending = $true }, Last, Source | Select-Object -First $left | ForEach-Object { $_.Slots++ } }
        } else { $explore = $Plan }
        $parts | Where-Object Slots | Sort-Object @{ e = 'Slots'; Descending = $true }, Source | Select-Object Source, Slots, Weight, Reviewed
        $stale = @($scores | Where-Object { $_.Last -and [datetime] $_.Last -lt $Today.AddDays(-14) } | Sort-Object Last | Select-Object -First 5 -ExpandProperty Source)
        $label = '(new source' + $(if ($shut) { ', or another way into: ' + (($shut | Select-Object -First 5) -join ', ') }) + $(if ($stale) { ', or idle 14+ days: ' + ($stale -join ', ') }) + ')'
        [pscustomobject]@{ Source = $label; Slots = $explore; Weight = $null; Reviewed = 0 }
    }
    'Find' {
        $findTerms = @($Find | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if (!$findTerms.Count) { return }
        $pattern = ($findTerms | ForEach-Object { [regex]::Escape($_) }) -join '|'
        $rootPrefix = $Root.TrimEnd('\', '/').Length + 1
        $latest.Values | Where-Object { "$($_.key) $($_.source) $($_.note) $($_.reopen) $($_.changed)" -match $pattern } |
            ForEach-Object { "ledger  [$($_.status)] $($_.key) | $($_.note)" + $(if ($_.reopen) { " | reopen: $($_.reopen)" }) }
        $expRoot = Join-Path $Root 'experiments'
        # Cards (L2) first, then full results (L3): a hit in a card is usually enough to answer.
        $results = @(if (Test-Path -LiteralPath $expRoot -PathType Container) {
            Get-ChildItem -LiteralPath $expRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
                foreach ($f in 'CARD.md', 'RESULT.md') { $p = Join-Path $_.FullName $f; if (Test-Path -LiteralPath $p -PathType Leaf) { $p } } }
        })
        if ($results) {
            Select-String -LiteralPath $results -Pattern $pattern -Encoding UTF8 | Select-Object -First 15 | ForEach-Object {
                $t = $_.Line.Trim(); if ($t.Length -gt 140) { $t = $t.Substring(0, 140) + '...' }
                "result  $($_.Path.Substring($rootPrefix)):$($_.LineNumber) $t" }
        }
        $docs = @(foreach ($d in 'topics', 'capabilities', 'sources') {
                $p = Join-Path $Root $d
                if (Test-Path -LiteralPath $p) { Get-ChildItem -LiteralPath $p -Filter *.md -File | Where-Object Name -ne 'INDEX.md' | Sort-Object Name | ForEach-Object FullName } }) +
            @(Get-ChildItem (Join-Path $Root 'daily') -Filter 'full.md' -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | ForEach-Object FullName)
        $docs = @($docs | Where-Object { Test-Path -LiteralPath $_ })
        if ($docs) {
            Select-String -LiteralPath $docs -Pattern $pattern -Encoding UTF8 | Select-Object -First 15 | ForEach-Object {
                $t = $_.Line.Trim(); if ($t.Length -gt 140) { $t = $t.Substring(0, 140) + '...' }
                "note    $($_.Path.Substring($rootPrefix)):$($_.LineNumber) $t" }
        }
    }
    'Brief' {
        $day = $Today.ToString('yyyy-MM-dd')
        "ledger: $($latest.Count) leads; " + (($latest.Values | Group-Object status | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')
        'sources (weight = useful share, smoothed; top 12):'
        Get-SourceScore | Sort-Object @{ e = 'Weight'; Descending = $true }, Source | Select-Object -First 12 | ForEach-Object { "  $($_.Weight)  $($_.Source)  reviewed $($_.Reviewed) useful $($_.Useful) blocked $($_.Blocked) last $($_.Last)" }
        $seen = @($latest.Values | Where-Object status -eq 'seen')
        "to follow ($($seen.Count), oldest 8):"; $seen | Select-Object -First 8 | ForEach-Object { "  $($_.url) | $($_.note)" }
        $due = @($latest.Values | Where-Object { $_.due -and $_.due -le $day })
        "due for another look ($($due.Count), oldest 8):"; $due | Sort-Object due | Select-Object -First 8 | ForEach-Object { "  $($_.url) | $($_.note)" }
        $stuck = @($rows | Where-Object { $_.status -eq 'blocked' -and $_.method } | Group-Object key, method |
            Where-Object { $_.Count -ge 2 -and $latest[[string] $_.Group[0].key].status -eq 'blocked' })
        "change method (same method blocked twice): $($stuck.Count)"; $stuck | Select-Object -First 8 | ForEach-Object { "  $($_.Name)" }
        'machine:'
        $gpu = Get-Command nvidia-smi -ErrorAction SilentlyContinue
        if ($gpu) { "  gpu $(& $gpu.Source --query-gpu=name,memory.total,memory.free --format=csv,noheader)" } else { '  gpu: nvidia-smi not found' }
        "  disk free $([math]::Round(([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Root))).AvailableFreeSpace / 1GB)) GB"
        foreach ($t in 'git', 'node', 'python', 'uv', 'ffmpeg', 'yt-dlp') {
            $p = (Get-Command $t -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
            $state = if (!$p) { 'missing' } elseif ($p -match 'codex-runtimes|\\\.codex\\|\\OpenAI\\') { "agent-private, not shared: $p" }
                elseif ($p -match '\\WindowsApps\\python') { "store alias, run it before relying on it: $p" } else { $p }
            "  $t $state"
        }
    }
}
