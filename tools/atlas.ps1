# Where the knowledge repo (ai-atlas) lives and where each kind of data goes. Windows PowerShell 5.1 and 7 (keep ASCII).
# Dot-source it: . (Join-Path $PSScriptRoot 'atlas.ps1')
#   Get-AtlasRoot [-Path <dir>]      explicit path, else $env:AI_ATLAS, else ../ai-atlas or ../AAtlas next to this repo; throws if missing
#   Get-AtlasDayDir <root> <date>    daily/YYYY/MM/DD (L3 folder of one day: full.md, report.html, raw/)
#   Get-AtlasLedgerFiles <root>      leads/YYYY/MM.jsonl shards, oldest first
#   Get-AtlasLedgerShard <root> <date>  shard a new lead row for that date goes to
# Layout and limits: ai-atlas/SCHEMA.md. Index rebuild: python3 <atlas>/scripts/build_index.py
function Get-AtlasRoot([string] $Path) {
    $cands = @()
    if ($Path) { $cands += $Path }
    elseif ($env:AI_ATLAS) { $cands += $env:AI_ATLAS }
    else {
        $parent = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
        $cands += (Join-Path $parent 'ai-atlas'); $cands += (Join-Path $parent 'AAtlas')
    }
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Container)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    throw "ai-atlas not found ($($cands -join ', ')). Clone GGbondhzh/AAtlas next to this repo or set AI_ATLAS."
}
function Get-AtlasDayDir([string] $Root, [string] $Date) {
    $d = [datetime]::ParseExact($Date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    Join-Path $Root ('daily/{0:yyyy}/{0:MM}/{0:dd}' -f $d)
}
function Get-AtlasLedgerFiles([string] $Root) {
    $dir = Join-Path $Root 'leads'
    if (!(Test-Path -LiteralPath $dir -PathType Container)) { return @() }
    @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.jsonl' | Sort-Object { $_.FullName.Replace('\', '/') } | ForEach-Object FullName)
}
function Get-AtlasLedgerShard([string] $Root, [datetime] $Date) {
    Join-Path $Root ('leads/{0:yyyy}/{0:MM}.jsonl' -f $Date)
}
function Get-AtlasLeadId([string] $Key) {
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $h = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Key)) } finally { $sha.Dispose() }
    'lead/' + (-join ($h[0..4] | ForEach-Object { $_.ToString('x2') }))
}
