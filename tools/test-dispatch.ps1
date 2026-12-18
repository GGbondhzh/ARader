# Unit test for tools/dispatch.ps1 native CLI exit-code and JSON error handling. Runs on Windows PowerShell 5.1 and 7. Keep ASCII.
#   pwsh -NoProfile -File tools/test-dispatch.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-dispatch.ps1
$ErrorActionPreference = 'Stop'
$script:failures = 0; $script:total = 0
function Check([string] $Name, [bool] $Ok) { $script:total++; if ($Ok) { "PASS $Name" } else { $script:failures++; "FAIL $Name" } }

$dispatch = Join-Path $PSScriptRoot 'dispatch.ps1'
$lab = Join-Path ([IO.Path]::GetTempPath()) ('disp-' + [guid]::NewGuid().ToString('N'))
$bin = Join-Path $lab 'bin'
$work = Join-Path $lab 'work'
New-Item -ItemType Directory -Force $bin, $work | Out-Null

# Fake agy CLI controlled by FAKE_AGY_MODE so we never call a real model or spend quota.
# agy.cmd on Windows; an executable sh script with the same behaviour elsewhere (2026-12-02 Mac port).
$onWindows = $PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows
if ($onWindows) {
Set-Content (Join-Path $bin 'agy.cmd') -Encoding ascii -Value @'
@echo off
if "%FAKE_AGY_MODE%"=="ok" (
  echo {"status":"SUCCESS","response":"done"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="nonzero" (
  exit /b 7
)
if "%FAKE_AGY_MODE%"=="jsonerr" (
  echo {"is_error":true,"result":"backend failure"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="agystatuserr" (
  echo {"status":"FAILED","response":"quota or model error"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="multilinewarn" (
  echo Warning: transient note
  echo {
  echo   "is_error": true,
  echo   "result": "multiline prefixed failure"
  echo }
  echo {"telemetry":"ok"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="tamperfail" (
  echo tampered > "%FAKE_AGY_TAMPER%"
  exit /b 7
)
if "%FAKE_AGY_MODE%"=="usageflaky" (
  if "%2"=="/usage" (
    if exist "%FAKE_AGY_COUNTER%" (
      echo {"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}
      exit /b 0
    )
    echo x> "%FAKE_AGY_COUNTER%"
    echo {"status":"ERROR","error":"Eligibility check failed: EOF"}
    exit /b 1
  )
  echo {"status":"SUCCESS","response":"done"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="usagedown" (
  if "%2"=="/usage" (
    echo {"status":"ERROR","error":"Eligibility check failed: EOF"}
    exit /b 1
  )
  echo {"status":"SUCCESS","response":"done"}
  exit /b 0
)
if "%FAKE_AGY_MODE%"=="eligflaky" (
  if "%2"=="/usage" (
    echo {"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}
    exit /b 0
  )
  if exist "%FAKE_AGY_COUNTER%" (
    echo {"status":"SUCCESS","response":"done"}
    exit /b 0
  )
  echo x> "%FAKE_AGY_COUNTER%"
  echo {"status":"ERROR","error":"Eligibility check failed: Post fetchUserInfo: EOF"}
  exit /b 1
)
if "%FAKE_AGY_MODE%"=="eligdown" (
  if "%2"=="/usage" (
    echo {"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}
    exit /b 0
  )
  echo {"status":"ERROR","error":"Eligibility check failed: Post fetchUserInfo: EOF"}
  exit /b 1
)
exit /b 0
'@
} else {
    $sh = @(
        '#!/bin/sh'
        'case "$FAKE_AGY_MODE" in'
        '  ok) echo ''{"status":"SUCCESS","response":"done"}''; exit 0 ;;'
        '  nonzero) exit 7 ;;'
        '  jsonerr) echo ''{"is_error":true,"result":"backend failure"}''; exit 0 ;;'
        '  agystatuserr) echo ''{"status":"FAILED","response":"quota or model error"}''; exit 0 ;;'
        '  multilinewarn) echo ''Warning: transient note''; echo ''{''; echo ''  "is_error": true,''; echo ''  "result": "multiline prefixed failure"''; echo ''}''; echo ''{"telemetry":"ok"}''; exit 0 ;;'
        '  tamperfail) echo tampered > "$FAKE_AGY_TAMPER"; exit 7 ;;'
        '  usageflaky) if [ "$2" = "/usage" ]; then if [ -f "$FAKE_AGY_COUNTER" ]; then echo ''{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}''; exit 0; fi; echo x > "$FAKE_AGY_COUNTER"; echo ''{"status":"ERROR","error":"Eligibility check failed: EOF"}''; exit 1; fi; echo ''{"status":"SUCCESS","response":"done"}''; exit 0 ;;'
        '  usagedown) if [ "$2" = "/usage" ]; then echo ''{"status":"ERROR","error":"Eligibility check failed: EOF"}''; exit 1; fi; echo ''{"status":"SUCCESS","response":"done"}''; exit 0 ;;'
        '  eligflaky) if [ "$2" = "/usage" ]; then echo ''{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}''; exit 0; fi; if [ -f "$FAKE_AGY_COUNTER" ]; then echo ''{"status":"SUCCESS","response":"done"}''; exit 0; fi; echo x > "$FAKE_AGY_COUNTER"; echo ''{"status":"ERROR","error":"Eligibility check failed: Post fetchUserInfo: EOF"}''; exit 1 ;;'
        '  eligdown) if [ "$2" = "/usage" ]; then echo ''{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.7},{"window":"5h","remaining_fraction":0.9}]}]}}}''; exit 0; fi; echo ''{"status":"ERROR","error":"Eligibility check failed: Post fetchUserInfo: EOF"}''; exit 1 ;;'
        'esac'
        'exit 0'
    ) -join "`n"
    $fake = Join-Path $bin 'agy'
    [IO.File]::WriteAllText($fake, $sh + "`n")
    & chmod +x $fake
}

$oldPath = $env:PATH
$env:PATH = $bin + [IO.Path]::PathSeparator + $oldPath
# Refuse to run if dispatch.ps1 would pick anything but the fake (a real agy would spend quota with -NoQuotaGuard).
. (Join-Path $PSScriptRoot 'platform.ps1')
$resolved = Get-RadarAgentExe agy
if (!$resolved -or !$resolved.StartsWith($bin)) { $env:PATH = $oldPath; throw "fake agy not first: agy resolves to '$resolved'" }
$shell = if ($PSVersionTable.PSVersion.Major -ge 7) { 'pwsh' } else { 'powershell' }
$extra = if ($PSVersionTable.PSVersion.Major -ge 7) { ,('-NoProfile') } else { @('-NoProfile', '-ExecutionPolicy', 'Bypass') }

function Run-Dispatch([string] $Mode, [string] $LogFile, [string] $CheckCmd = '', [switch] $Guard) {
    $env:FAKE_AGY_MODE = $Mode
    $callArgs = @($extra) + @('-File', $dispatch, '-Agent', 'agy', '-Kind', 'judge', '-Prompt', 'hi', '-Dir', $work, '-Log', $LogFile)
    if (!$Guard) { $callArgs += '-NoQuotaGuard' }
    if ($CheckCmd) { $callArgs += @('-Check', $CheckCmd) }
    $global:LASTEXITCODE = 0
    $out = & $shell @callArgs 2>&1
    $code = $LASTEXITCODE
    if (!(Test-Path -LiteralPath $LogFile)) { Write-Warning "Mode=$Mode exit=$code no log; output: $($out -join ' | ')" }
    $code
}

try {
    $l1 = Join-Path $lab 'l1.jsonl'
    $c1 = Run-Dispatch 'ok' $l1
    $r1 = (Get-Content -Raw $l1) | ConvertFrom-Json
    Check 'exit 0 with valid JSON succeeds' ($c1 -eq 0 -and $r1.status -eq 'done')

    $l2 = Join-Path $lab 'l2.jsonl'
    $c2 = Run-Dispatch 'nonzero' $l2
    $r2 = (Get-Content -Raw $l2) | ConvertFrom-Json
    Check 'non-zero CLI exit with empty stdout exits 4 as agent-error' ($c2 -eq 4 -and $r2.status -eq 'agent-error' -and $r2.exit_code -eq 7 -and $r2.pass -eq $false)

    $l3 = Join-Path $lab 'l3.jsonl'
    $c3 = Run-Dispatch 'jsonerr' $l3
    $r3 = (Get-Content -Raw $l3) | ConvertFrom-Json
    Check 'exit 0 with JSON is_error:true exits 4 as agent-error' ($c3 -eq 4 -and $r3.status -eq 'agent-error' -and $r3.is_error -eq $true -and $r3.pass -eq $false)

    $l4 = Join-Path $lab 'l4.jsonl'
    $c4 = Run-Dispatch 'agystatuserr' $l4
    $r4 = (Get-Content -Raw $l4) | ConvertFrom-Json
    Check 'agy non-SUCCESS status exits 4 as agent-error' ($c4 -eq 4 -and $r4.status -eq 'agent-error' -and $r4.is_error -eq $true)

    $l5 = Join-Path $lab 'l5.jsonl'
    $c5 = Run-Dispatch 'multilinewarn' $l5
    $r5 = (Get-Content -Raw $l5) | ConvertFrom-Json
    Check 'warning + multiline JSON error + trailing telemetry still exits 4' ($c5 -eq 4 -and $r5.status -eq 'agent-error' -and $r5.is_error -eq $true)

    # 2026-12-04: agy /usage sometimes fails once with a network EOF; the guard retries instead of quota-stopping.
    $env:FAKE_AGY_COUNTER = Join-Path $lab 'usage-counter'
    Remove-Item -LiteralPath $env:FAKE_AGY_COUNTER -ErrorAction SilentlyContinue
    $l5a = Join-Path $lab 'l5a.jsonl'
    $c5a = Run-Dispatch 'usageflaky' $l5a -Guard
    $r5a = (Get-Content -Raw $l5a) | ConvertFrom-Json
    Check 'agy quota read that fails once is retried, not a quota-stop' ($c5a -eq 0 -and $r5a.status -eq 'done')
    $l5b = Join-Path $lab 'l5b.jsonl'
    $c5b = Run-Dispatch 'usagedown' $l5b -Guard
    $r5b = (Get-Content -Raw $l5b) | ConvertFrom-Json
    Check 'agy quota that stays unreadable still quota-stops (exit 2)' ($c5b -eq 2 -and $r5b.status -eq 'quota-stop')

    # 2026-12-04: agy's eligibility check can fail with a network EOF before any model call; dispatch retries only that.
    Remove-Item -LiteralPath $env:FAKE_AGY_COUNTER -ErrorAction SilentlyContinue
    $env:FAKE_AGY_MODE = 'usageflaky'
    $qfl = (& (Join-Path $PSScriptRoot 'quota.ps1') -Agent agy -NoAgyTier -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 retries an agy usage read that fails once' ($qfl.'5h' -eq 90 -and $qfl.week -eq 70 -and $qfl.usable -eq $true)
    Remove-Item -LiteralPath $env:FAKE_AGY_COUNTER -ErrorAction SilentlyContinue
    $l5c = Join-Path $lab 'l5c.jsonl'
    $c5c = Run-Dispatch 'eligflaky' $l5c
    $r5c = (Get-Content -Raw $l5c) | ConvertFrom-Json
    Check 'agy eligibility EOF once is retried and succeeds' ($c5c -eq 0 -and $r5c.status -eq 'done')
    $l5d = Join-Path $lab 'l5d.jsonl'
    $c5d = Run-Dispatch 'eligdown' $l5d
    $r5d = (Get-Content -Raw $l5d) | ConvertFrom-Json
    Check 'agy eligibility EOF that persists is still agent-error (exit 4)' ($c5d -eq 4 -and $r5d.status -eq 'agent-error')

    $chkFile = Join-Path $work 'check.ps1'
    Set-Content $chkFile 'exit 0' -Encoding ascii
    $env:FAKE_AGY_TAMPER = $chkFile
    $l6 = Join-Path $lab 'l6.jsonl'
    $c6 = Run-Dispatch 'tamperfail' $l6 'check.ps1'
    $r6 = (Get-Content -Raw $l6) | ConvertFrom-Json
    Check 'check-tampered still wins (exit 3) even when CLI exits non-zero' ($c6 -eq 3 -and $r6.status -eq 'check-tampered')

    # P1-9 & P1-10: quota.ps1 single-agent fixtures (warning-prefixed Claude JSON + floored agy 0.096 -> 9%)
    $quotaScript = Join-Path $PSScriptRoot 'quota.ps1'
    $qClaudeWarn = "Warning: no stdin`n" + '{"result":"Current session: 38% used\nCurrent week (all models): 22% used"}'
    $qc = (& $quotaScript -Agent claude -ClaudeFixture $qClaudeWarn -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 parses warning-prefixed Claude JSON on 5.1 and 7' ($qc.agent -eq 'claude' -and $qc.'5h' -eq 62 -and $qc.week -eq 78 -and $qc.usable -eq $true)
    $qClaudeLow = '{"result":"Current session: 95% used\nCurrent week (all models): 20% used"}'
    $qcl = (& $quotaScript -Agent claude -ClaudeFixture $qClaudeLow -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 marks low 5h Claude unusable' ($qcl.'5h' -eq 5 -and $qcl.usable -eq $false)
    $qAgy96 = '{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.096},{"window":"weekly","remaining_fraction":0.80}]}]}}}'
    $qa = (& $quotaScript -Agent agy -AgyUsageFixture $qAgy96 -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 floors agy 0.096 to 9% (unusable, matching dispatch.ps1)' ($qa.'5h' -eq 9 -and $qa.week -eq 80 -and $qa.usable -eq $false)
    $qAgy29 = '{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.29},{"window":"weekly","remaining_fraction":0.80}]}]}}}'
    $qa29 = (& $quotaScript -Agent agy -Min5h 29 -AgyUsageFixture $qAgy29 -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 decimal floor keeps 0.29 as 29% (no float drift to 28)' ($qa29.'5h' -eq 29 -and $qa29.usable -eq $true)
    $qClaudeErr = '{"is_error":true,"result":"Current session: 10% used\nCurrent week (all models): 10% used"}'
    $qce = (& $quotaScript -Agent claude -ClaudeFixture $qClaudeErr -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 rejects Claude JSON with is_error:true even if result has percentages' ($qce.usable -eq $false -and $null -eq $qce.'5h')

    # 2026-12-04 plan-first rule: an unpaid plan is never usable, whatever its windows say
    $qOk = '{"result":"Current session: 10% used\nCurrent week (all models): 10% used"}'
    $qcf = (& $quotaScript -Agent claude -ClaudeFixture $qOk -ClaudeAuthFixture '{"loggedIn":false}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 logged-out Claude is no-plan and unusable, quota not read' ($qcf.plan -eq 'logged-out' -and $qcf.subscribed -eq $false -and $qcf.usable -eq $false -and $qcf.why -eq 'no-plan' -and $null -eq $qcf.'5h')
    $qck = (& $quotaScript -Agent claude -ClaudeFixture $qOk -ClaudeAuthFixture '{"loggedIn":true,"authMethod":"api_key"}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 API-key Claude (pay per token) is no-plan' ($qck.plan -eq 'apikey' -and $qck.usable -eq $false -and $qck.why -eq 'no-plan')
    $qcp = (& $quotaScript -Agent claude -ClaudeFixture $qOk -ClaudeAuthFixture '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 paid Claude plan is subscribed and usable' ($qcp.plan -eq 'max' -and $qcp.subscribed -eq $true -and $qcp.usable -eq $true -and $qcp.why -eq 'ok')
    $qxf = (& $quotaScript -Agent codex -CodexFixture '{"plan":"free","windows":[{"window":"5h","remaining":90},{"window":"week","remaining":90}]}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 codex free plan is unusable even with windows' ($qxf.subscribed -eq $false -and $qxf.usable -eq $false -and $qxf.why -eq 'no-plan')
    $qxp = (& $quotaScript -Agent codex -CodexFixture '{"plan":"plus","windows":[{"window":"5h","remaining":90},{"window":"week","remaining":20}]}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 codex plus with low week is week-low' ($qxp.subscribed -eq $true -and $qxp.usable -eq $false -and $qxp.why -eq 'week-low')

    $qAgyFree = '{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.90}]}]}}}'
    $qaf = (& $quotaScript -Agent agy -AgyUsageFixture $qAgyFree -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 agy weekly-only (free Starter Quota) is no-plan' ($qaf.plan -eq 'free' -and $qaf.subscribed -eq $false -and $qaf.usable -eq $false -and $qaf.why -eq 'no-plan')
    Check 'quota.ps1 agy with Gemini 5h window is treated as paid' ($qa29.plan -eq 'paid-5h-window' -and $qa29.subscribed -eq $true)
    $qAgyNone = '{"command":{"data":{"groups":[{"name":"Claude and GPT models","buckets":[{"window":"5h","remaining_fraction":1},{"window":"weekly","remaining_fraction":1}]}]}}}'
    $qan = (& $quotaScript -Agent agy -AgyUsageFixture $qAgyNone -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 agy without Gemini group stays unknown and unreadable' ($qan.plan -eq 'unknown' -and $null -eq $qan.subscribed -and $qan.why -eq 'unreadable')

    $qatp = (& $quotaScript -Agent agy -AgyUsageFixture $qAgyFree -AgyTierFixture '{"currentTier":{"id":"free-tier"},"paidTier":{"id":"g1-pro-tier","name":"Google AI Pro"}}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 agy paidTier overrides the window guess and ignores currentTier' ($qatp.plan -eq 'g1-pro-tier' -and $qatp.subscribed -eq $true)
    $qatf = (& $quotaScript -Agent agy -AgyUsageFixture $qAgy29 -AgyTierFixture '{"currentTier":{"id":"free-tier"},"paidTier":{"id":"free-tier","name":"Antigravity Starter Quota"}}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 agy paidTier free-tier beats a 5h window' ($qatf.plan -eq 'free' -and $qatf.usable -eq $false -and $qatf.why -eq 'no-plan')
    $qatm = (& $quotaScript -Agent agy -AgyUsageFixture $qAgy29 -AgyTierFixture '{"currentTier":{"id":"free-tier"}}' -Json | Out-String) | ConvertFrom-Json
    Check 'quota.ps1 agy without paidTier keeps the window guess' ($qatm.plan -eq 'paid-5h-window')

    # P1-10: dispatch.ps1 actually enforces Claude quota guard (copy dispatch + fake quota into disposable repo)
    $qLab = Join-Path $lab 'qrepo'
    New-Item -ItemType Directory -Force "$qLab/tools" | Out-Null
    Copy-Item $dispatch "$qLab/tools/dispatch.ps1"; Copy-Item (Join-Path $PSScriptRoot 'platform.ps1') "$qLab/tools/"
    Set-Content "$qLab/tools/quota.ps1" -Encoding ascii -Value 'param($Agent, $Min5h, $MinWeek, [switch]$Json) ''{"agent":"claude","5h":5,"week":80,"usable":false}'''
    $l7 = Join-Path $lab 'l7.jsonl'
    $c7Args = @($extra) + @('-File', "$qLab/tools/dispatch.ps1", '-Agent', 'claude', '-Kind', 'judge', '-Prompt', 'hi', '-Dir', $work, '-Log', $l7)
    $global:LASTEXITCODE = 0; $null = & $shell @c7Args 2>&1; $c7 = $LASTEXITCODE
    $r7 = (Get-Content -Raw $l7) | ConvertFrom-Json
    Check 'dispatch.ps1 stops Claude with exit 2 when quota is below floor' ($c7 -eq 2 -and $r7.status -eq 'quota-stop')

    # claude -p always uses ANTHROPIC_API_KEY when present, and ANTHROPIC_AUTH_TOKEN ranks above it
    # (code.claude.com/docs/en/authentication, read 2026-12-06): dispatch must start claude without both.
    if ($IsWindows -or $env:OS -eq 'Windows_NT') {
        $fakeClaude = Join-Path $bin 'claude.cmd'
        Set-Content $fakeClaude -Encoding ascii -Value @'
@echo off
set K=unset
set T=unset
if defined ANTHROPIC_API_KEY set K=set
if defined ANTHROPIC_AUTH_TOKEN set T=set
echo {"is_error":false,"result":"key=%K% token=%T%"}
exit /b 0
'@
    } else {
        $fakeClaude = Join-Path $bin 'claude'
        [IO.File]::WriteAllText($fakeClaude, "#!/bin/sh`necho `"{\`"is_error\`":false,\`"result\`":\`"key=`${ANTHROPIC_API_KEY:+set}`${ANTHROPIC_API_KEY:-unset} token=`${ANTHROPIC_AUTH_TOKEN:+set}`${ANTHROPIC_AUTH_TOKEN:-unset}\`"}`"`n")
        & chmod +x $fakeClaude
    }
    $env:RADAR_CLAUDE_EXE = $fakeClaude
    $env:ANTHROPIC_API_KEY = 'fake-test-key'
    $env:ANTHROPIC_AUTH_TOKEN = 'fake-test-token'
    $kDir = Join-Path $lab 'claude-env'
    New-Item -ItemType Directory $kDir | Out-Null
    $kArgs = @($extra) + @('-File', $dispatch, '-Agent', 'claude', '-Kind', 'judge', '-Prompt', 'hi', '-Dir', $kDir, '-NoQuotaGuard')
    $global:LASTEXITCODE = 0; $null = & $shell @kArgs 2>&1; $kc = $LASTEXITCODE
    $kLog = (Get-ChildItem $kDir -Filter 'agent-claude-*.log' | Select-Object -First 1)
    $kText = if ($kLog) { Get-Content -Raw $kLog.FullName } else { '' }
    Check 'dispatch starts claude without ANTHROPIC_API_KEY / ANTHROPIC_AUTH_TOKEN and leaves the caller env alone' ($kc -eq 0 -and $kText -match 'key=unset token=unset' -and $env:ANTHROPIC_API_KEY -eq 'fake-test-key')
} finally {
    $env:RADAR_CLAUDE_EXE = ''
    $env:ANTHROPIC_API_KEY = $null
    $env:ANTHROPIC_AUTH_TOKEN = $null
    $env:PATH = $oldPath
    $env:FAKE_AGY_MODE = ''
    $env:FAKE_AGY_TAMPER = ''
    Remove-Item -LiteralPath $lab -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures) { throw "$script:failures of $script:total checks failed" }
"all $script:total checks passed"
