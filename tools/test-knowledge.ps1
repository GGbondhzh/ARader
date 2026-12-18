$ErrorActionPreference = 'Stop'
$k = Join-Path $PSScriptRoot 'knowledge.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ("radar-k-" + [guid]::NewGuid())
$null = New-Item -ItemType Directory $root
$script:fail = 0
function Check($Name, [bool] $Ok) { "$(if ($Ok) { 'PASS' } else { $script:fail++; 'FAIL' }) $Name" }
function Add($h) { & $k -Root $root -Add $h }
function Brief { (& $k -Root $root) -join "`n" }
function Throws([scriptblock] $b) { try { $null = & $b; $false } catch { $true } }
# Ledger rows live in ai-atlas leads/YYYY/MM.jsonl; new rows go to the shard of the run date.
function Shard([string] $R) { Join-Path $R ('leads/{0:yyyy}/{0:MM}.jsonl' -f (Get-Date)) }
function LedgerLines([string] $R) { @(Get-ChildItem (Join-Path $R 'leads') -Recurse -Filter *.jsonl -File | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) }).Count }
# Cross-process checks: Windows PowerShell 5.1 on Windows (also covers 5.1), a separate pwsh elsewhere (2026-12-02 Mac port).
$child = if ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) { 'powershell.exe' } else { 'pwsh' }
$childArgs = if ($child -eq 'powershell.exe') { @('-NoProfile', '-InputFormat', 'None', '-ExecutionPolicy', 'Bypass') } else { @('-NoProfile', '-InputFormat', 'None') }
try {
    Check 'empty ledger: brief works and all budget goes to new sources' ((Brief) -match 'ledger: 0' -and @(& $k -Root $root -Plan 5)[0].Slots -eq 5)
    $a = Add @{ url = 'https://arxiv.org/abs/2611.30962'; source = 'HF'; status = 'read'; note = 'x' }
    $b = Add @{ url = 'https://huggingface.co/papers/2611.30962'; source = 'Other'; status = 'adopted'; changed = 'y'; note = 'x' }
    Check 'same paper merges and keeps first source' ($a.key -eq $b.key -and $b.source -eq 'HF')
    $null = Add @{ url = 'https://v.example/1'; source = 'Video'; status = 'read'; note = 'recommends site' }
    $c = Add @{ url = 'https://new.example/?utm_source=z'; via = 'https://v.example/1'; status = 'seen'; note = 'follow' }
    Check 'site found in a video credits the video and is pending' ($c.source -eq 'Video' -and (Brief) -match 'to follow \(1,')
    $null = Add @{ url = 'https://chain.example'; source = 'Chain'; status = 'read'; note = 'x' }
    foreach ($i in 1..3) { $null = Add @{ url = "https://chain.example/$i"; via = 'https://chain.example'; status = 'read'; note = 'x'; changed = $(if ($i -eq 3) { 'd' }) } }
    Check 'following links counts as one entry, useful if any hop was' ((Brief) -match '0\.67  Chain  reviewed 1 useful 1')
    Check 'unknown via refused' (Throws { Add @{ url = 'https://q.example'; via = 'https://nope.example'; status = 'seen'; note = 'x' } })
    Check 'parked without reopen refused' (Throws { Add @{ url = 'https://q.example'; source = 'S'; status = 'parked'; note = 'x' } })
    Check 'unknown status refused' (Throws { Add @{ url = 'https://q.example'; source = 'S'; status = 'ok'; note = 'x' } })
    foreach ($i in 1..8) {
        $null = Add @{ url = "https://good.example/$i"; source = 'Good'; status = 'tried'; changed = 'd'; note = 'x' }
        $null = Add @{ url = "https://thin.example/$i"; source = 'Thin'; status = 'rejected'; note = 'repost' }
    }
    $plan = @(& $k -Root $root -Plan 20)
    $slot = { param($s) [int]($plan | Where-Object Source -eq $s).Slots }
    Check 'plan sums to budget' (($plan | Measure-Object Slots -Sum).Sum -eq 20)
    Check 'thin source gets less than good and cold-start ones' ((& $slot 'Thin') -lt (& $slot 'Good') -and (& $slot 'Thin') -lt (& $slot 'HF'))
    Check 'new sources keep a fifth' ($plan[-1].Slots -eq 4)
    foreach ($i in 1..2) { $null = Add @{ url = "https://zero.example/$i"; source = 'Zero'; status = 'rejected'; note = 'x' } }
    foreach ($i in 1..3) { $null = Add @{ url = "https://third.example/$i"; source = 'Third'; status = 'read'; note = 'x'; changed = $(if ($i -eq 1) { 'd' }) } }
    $plan = @(& $k -Root $root -Plan 200)
    Check 'one useful of three outranks zero of two' ((& $slot 'Third') -gt (& $slot 'Zero'))
    Check 'idle sources return through the explore share' ((& $k -Root $root -Today (Get-Date).AddDays(30) -Plan 20)[-1].Source -match 'idle')
    foreach ($i in 1..2) { $null = Add @{ url = 'https://b.example'; source = 'B'; status = 'blocked'; method = 'webfetch'; reopen = 'other client'; note = '403' } }
    Check 'blocked without method is rejected' (Throws { Add @{ url = 'https://b2.example'; source = 'B'; status = 'blocked'; reopen = 'later'; note = '403' } })
    Check 'second identical failure asks for another method' ((Brief) -match 'blocked twice\): 1')
    $plan = @(& $k -Root $root -Plan 200)
    Check 'never-readable source gets no regular slots' (!($plan | Where-Object Source -eq 'B') -and $plan[-1].Source -match 'another way into: B')
    $null = Add @{ url = 'https://b.example'; source = 'B'; status = 'read'; method = 'api'; note = 'ok' }
    Check 'flag clears once another method works' ((Brief) -match 'blocked twice\): 0')
    $null = Add @{ url = 'https://d.example'; source = 'B'; status = 'parked'; due = '2026-01-01'; note = 'later' }
    Check 'due item surfaces' ((Brief) -match 'due for another look \(1,')
    $jHash = @{ url = 'https://json-same.example/1'; source = 'J'; status = 'tried'; changed = 'c'; note = 'same' }
    $jA = Add $jHash
    $jB = & $k -Root $root -AddJson ($jHash | ConvertTo-Json -Compress)
    Check 'AddJson matches Add in-process' ($jA.key -eq $jB.key -and $jA.source -eq $jB.source -and $jA.status -eq $jB.status -and $jA.changed -eq $jB.changed -and $jA.note -eq $jB.note)
    $jCross = '{"url":"https://json-cross.example/1","source":"Cross","status":"read","note":"from-child"}'
    $jArg = if ($PSVersionTable.PSVersion.Major -lt 7) { $jCross.Replace('"', '\"') } else { $jCross }
    $null = & $child @childArgs -File $k -Root $root -AddJson $jArg
    Check 'AddJson works across a separate -File process (powershell.exe on Windows)' ($LASTEXITCODE -eq 0 -and ((& $k -Root $root -Find 'json-cross.example') -join "`n") -match 'from-child')
    Check 'AddJson refuses invalid JSON' (Throws { & $k -Root $root -AddJson '{broken' })
    Check 'AddJson refuses non-object JSON' ((Throws { & $k -Root $root -AddJson '[1,2]' }) -and (Throws { & $k -Root $root -AddJson '"str"' }))
    $jStdin = '{"url":"https://json-stdin.example/1","source":"Stdin","status":"read","note":"via pipe"}'
    $null = $jStdin | & $child @childArgs -Command "& '$k' -Root '$root' -AddJson -"
    Check 'AddJson - reads JSON from stdin across processes' ($LASTEXITCODE -eq 0 -and ((& $k -Root $root -Find 'json-stdin.example') -join "`n") -match 'via pipe')
    $commaHits = (& $child @childArgs -File $k -Root $root -Find 'json-cross.example,json-stdin.example') -join "`n"
    Check 'Find splits comma-separated terms across a separate -File process' ($LASTEXITCODE -eq 0 -and $commaHits -match 'from-child' -and $commaHits -match 'via pipe')
    New-Item -ItemType Directory -Force "$root/experiments/demo", "$root/daily/2026/11/29" | Out-Null
    Set-Content "$root/experiments/demo/RESULT.md" 'UniqueResultToken from experiment conclusion' -Encoding utf8
    Set-Content "$root/daily/2026/11/29/full.md" ((1..20 | ForEach-Object { "UniqueResultToken run line $_" }) -join "`n") -Encoding utf8
    $expHits = (& $k -Root $root -Find 'UniqueResultToken') -join "`n"
    Check 'Find searches experiments/*/RESULT.md without being crowded out by daily full.md' ($expHits -match 'result\s+experiments[\\/]demo[\\/]RESULT\.md:1')
    $beforeLines = (LedgerLines $root)
    $dry = & $k -Root $root -AddJson '{"url":"https://dry.example/1","source":"Dry","status":"read","note":"dry"}' -DryRun
    Check 'AddJson -DryRun validates without appending' ($dry.key -eq 'dry.example/1' -and (LedgerLines $root) -eq $beforeLines)
    Check 'AddJson -DryRun still rejects invalid parked row' (Throws { & $k -Root $root -AddJson '{"url":"https://dry.example/2","source":"Dry","status":"parked","note":"no reopen"}' -DryRun })
    $null = & $k -Root $root -AddJson '{"url":"https://idem.example/1","source":"Idem","status":"read","note":"once"}' -Idempotent
    $afterOnce = (LedgerLines $root)
    $null = & $k -Root $root -AddJson '{"url":"https://idem.example/1","source":"Idem","status":"read","note":"once"}' -Idempotent
    Check 'AddJson -Idempotent skips duplicate row on retry' ((LedgerLines $root) -eq $afterOnce)
    $null = & $k -Root $root -AddJson '{"url":"https://idem-upd.example/1","source":"Idem","status":"parked","note":"same","reopen":"v1"}' -Idempotent
    $afterV1 = (LedgerLines $root)
    $null = & $k -Root $root -AddJson '{"url":"https://idem-upd.example/1","source":"Idem","status":"parked","note":"same","reopen":"v2"}' -Idempotent
    Check 'AddJson -Idempotent keeps legitimate update when reopen changes' ((LedgerLines $root) -eq ($afterV1 + 1))
    # Missing trailing newline in existing ledger must not corrupt JSONL when appending a new row:
    $noNlRoot = Join-Path ([IO.Path]::GetTempPath()) ("radar-nonl-" + [guid]::NewGuid())
    New-Item -ItemType Directory $noNlRoot | Out-Null
    try {
        $null = New-Item -ItemType Directory -Force (Split-Path (Shard $noNlRoot) -Parent)
        [IO.File]::WriteAllText((Shard $noNlRoot), '{"date":"2026-11-29","key":"a.example/1","url":"https://a.example/1","source":"S","status":"read","note":"first"}')
        $null = & $k -Root $noNlRoot -AddJson '{"url":"https://a.example/2","source":"S","status":"read","note":"second"}'
        Check 'AddJson separates new row when existing ledger lacks trailing newline' (((& $k -Root $noNlRoot -Find 'second') -join "`n") -match 'second')
    } finally { Remove-Item -LiteralPath $noNlRoot -Recurse -Force -ErrorAction SilentlyContinue }
    foreach ($i in 1..300) { [IO.File]::AppendAllText((Shard $root), (@{ date = '2026-01-01'; key = "o$i"; url = "https://o.example/$i"; source = "Old$i"; status = 'seen'; note = 'n' } | ConvertTo-Json -Compress) + "`n") }
    Check 'brief stays under 60 lines with 300 old leads' (@(& $k -Root $root).Count -lt 60)
    [IO.File]::AppendAllText((Shard $root), "broken`n")
    Check 'corrupt ledger fails loudly' (Throws { & $k -Root $root })
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
if ($script:fail) { throw "$script:fail failed" }
