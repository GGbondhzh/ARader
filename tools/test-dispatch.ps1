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
exit /b 0
'@

$oldPath = $env:PATH
$env:PATH = "$bin;$oldPath"
$shell = if ($PSVersionTable.PSVersion.Major -ge 7) { 'pwsh' } else { 'powershell' }
$extra = if ($PSVersionTable.PSVersion.Major -ge 7) { ,('-NoProfile') } else { @('-NoProfile', '-ExecutionPolicy', 'Bypass') }

function Run-Dispatch([string] $Mode, [string] $LogFile, [string] $CheckCmd = '') {
    $env:FAKE_AGY_MODE = $Mode
    $callArgs = @($extra) + @('-File', $dispatch, '-Agent', 'agy', '-Kind', 'judge', '-Prompt', 'hi', '-Dir', $work, '-Log', $LogFile, '-NoQuotaGuard')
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

    $chkFile = Join-Path $work 'check.ps1'
    Set-Content $chkFile 'exit 0' -Encoding ascii
    $env:FAKE_AGY_TAMPER = $chkFile
    $l6 = Join-Path $lab 'l6.jsonl'
    $c6 = Run-Dispatch 'tamperfail' $l6 'check.ps1'
    $r6 = (Get-Content -Raw $l6) | ConvertFrom-Json
    Check 'check-tampered still wins (exit 3) even when CLI exits non-zero' ($c6 -eq 3 -and $r6.status -eq 'check-tampered')
} finally {
    $env:PATH = $oldPath
    $env:FAKE_AGY_MODE = ''
    $env:FAKE_AGY_TAMPER = ''
    Remove-Item -LiteralPath $lab -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures) { throw "$script:failures of $script:total checks failed" }
"all $script:total checks passed"
