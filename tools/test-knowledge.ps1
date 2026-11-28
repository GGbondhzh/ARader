$ErrorActionPreference = 'Stop'
$k = Join-Path $PSScriptRoot 'knowledge.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ("aaa-k-" + [guid]::NewGuid())
$null = New-Item -ItemType Directory $root
$script:fail = 0
function Check($Name, [bool] $Ok) { "$(if ($Ok) { 'PASS' } else { $script:fail++; 'FAIL' }) $Name" }
function Add($h) { & $k -Root $root -Add $h }
function Brief { (& $k -Root $root) -join "`n" }
function Throws([scriptblock] $b) { try { $null = & $b; $false } catch { $true } }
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
    $null = & powershell.exe -NoProfile -InputFormat None -ExecutionPolicy Bypass -File $k -Root $root -AddJson $jArg
    Check 'AddJson works across powershell.exe -File process' ($LASTEXITCODE -eq 0 -and ((& $k -Root $root -Find 'json-cross.example') -join "`n") -match 'from-child')
    Check 'AddJson refuses invalid JSON' (Throws { & $k -Root $root -AddJson '{broken' })
    Check 'AddJson refuses non-object JSON' ((Throws { & $k -Root $root -AddJson '[1,2]' }) -and (Throws { & $k -Root $root -AddJson '"str"' }))
    $jStdin = '{"url":"https://json-stdin.example/1","source":"Stdin","status":"read","note":"via pipe"}'
    $null = $jStdin | & powershell.exe -NoProfile -InputFormat None -ExecutionPolicy Bypass -Command "& '$k' -Root '$root' -AddJson -"
    Check 'AddJson - reads JSON from stdin across processes' ($LASTEXITCODE -eq 0 -and ((& $k -Root $root -Find 'json-stdin.example') -join "`n") -match 'via pipe')
    foreach ($i in 1..300) { [IO.File]::AppendAllText("$root/ledger.jsonl", (@{ date = '2026-01-01'; key = "o$i"; url = "https://o.example/$i"; source = "Old$i"; status = 'seen'; note = 'n' } | ConvertTo-Json -Compress) + "`n") }
    Check 'brief stays under 60 lines with 300 old leads' (@(& $k -Root $root).Count -lt 60)
    [IO.File]::AppendAllText("$root/ledger.jsonl", "broken`n")
    Check 'corrupt ledger fails loudly' (Throws { & $k -Root $root })
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
if ($script:fail) { throw "$script:fail failed" }
