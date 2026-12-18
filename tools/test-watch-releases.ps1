$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("radar-w-" + [guid]::NewGuid())
$null = New-Item -ItemType Directory $root
$script:fail = 0
function Check($Name, [bool] $Ok) { "$(if ($Ok) { 'PASS' } else { $script:fail++; 'FAIL' }) $Name" }
$rows = @('gh:a/new', 'gh:a/old', 'gh:a/none', 'gh:a/down', 'x.example') | ForEach-Object { @{ key = $_; status = 'parked'; reopen = 'windows build' } | ConvertTo-Json -Compress }
$rows += @{ key = 'gh:a/read'; status = 'read' } | ConvertTo-Json -Compress
# ai-atlas layout: leads/YYYY/MM.jsonl shards, read together
$null = New-Item -ItemType Directory -Force "$root/leads/2026"
[IO.File]::WriteAllLines("$root/leads/2026/11.jsonl", $rows[0..2])
[IO.File]::WriteAllLines("$root/leads/2026/12.jsonl", $rows[3..($rows.Count - 1)])
$fetch = { param($Repo)
    switch ($Repo) {
        'a/none' { throw '404 not found' }
        'a/down' { throw '503 down' }
        'a/old' { [pscustomobject]@{ tag_name = 'v1'; published_at = '2026-01-01T00:00:00Z'; assets = @() } }
        default { [pscustomobject]@{ tag_name = 'v2'; published_at = '2026-11-24T00:00:00Z'; assets = @([pscustomobject]@{ name = 'A-setup.exe' }, [pscustomobject]@{ name = 'A.dmg' }) } }
    } }
try {
    $out = @(& (Join-Path $PSScriptRoot 'watch-releases.ps1') -Root $root -Fetch $fetch -Now '2026-11-25T00:00:00Z' -WarningVariable w -WarningAction SilentlyContinue)
    Check 'only fresh releases of parked or adopted repos' ($out.Count -eq 1 -and $out[0].Repo -eq 'a/new')
    Check 'windows asset and revisit condition shown together' ($out[0].Windows -eq 'A-setup.exe' -and $out[0].Reopen -eq 'windows build')
    Check 'outage warned, missing releases silent' (@($w).Count -eq 1 -and "$w" -match 'a/down')
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
if ($script:fail) { throw "$script:fail failed" }
