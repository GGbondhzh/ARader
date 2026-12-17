# Latest release of each GitHub project the ledger parked or adopted, next to its revisit condition.
#   ./tools/watch-releases.ps1 [-Days 7]
# Reads public release metadata only; downloads nothing. Windows PowerShell 5.1 and 7 (keep ASCII).
# Windows = an installer-like asset is listed; it does not mean it was tried. READMEs can lag behind releases.
[CmdletBinding()]
param([int] $Days = 7, [string] $Root, [scriptblock] $Fetch, [DateTimeOffset] $Now = [DateTimeOffset]::UtcNow)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'atlas.ps1')
$Root = Get-AtlasRoot $Root   # -Root = ai-atlas folder
if (!$Fetch) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $Fetch = { param($Repo) Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -UserAgent 'release-watch' -TimeoutSec 20 }
}
$latest = @{}
foreach ($shard in Get-AtlasLedgerFiles $Root) {
    foreach ($line in [IO.File]::ReadAllLines($shard)) {
        if ($line.Trim()) { $r = $line | ConvertFrom-Json; $latest[[string] $r.key] = $r }
    }
}
foreach ($lead in @($latest.Values | Where-Object { $_.key -like 'gh:*' -and $_.status -in 'parked', 'adopted' } | Sort-Object key)) {
    $repo = $lead.key.Substring(3)
    try { $rel = & $Fetch $repo } catch {
        if ("$($_.Exception.Message)" -notmatch '404') { Write-Warning "$repo unavailable: $($_.Exception.Message)" }
        continue   # 404 = no releases
    }
    $time = [DateTimeOffset] $rel.published_at
    if ($time -lt $Now.AddDays(-$Days)) { continue }
    [pscustomobject]@{
        Repo = $repo; Release = $rel.tag_name; Published = $time.UtcDateTime.ToString('yyyy-MM-dd')
        Windows = @($rel.assets | Where-Object { $_.name -match '(?i)\.(exe|msi|msix)$' } | ForEach-Object { $_.name }) -join ', '
        Status = $lead.status; Reopen = $lead.reopen
    }
}
