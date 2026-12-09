#Requires -Version 7
# Use the home Windows PC as a GPU node from the Mac over Tailscale (2026-12-08). Keep ASCII.
# The Mac runs everything else; Windows only serves models (ComfyUI for local-image-gen, later an
# OpenAI-compatible LLM server). Remote commands go over SSH with a dedicated key; the services listen on the
# Windows Tailscale address only, behind firewall rules that admit 100.64.0.0/10.
#
# Usage (from the repo root on the Mac):
#   pwsh -NoProfile -File tools/gpu.ps1 status            # online? user at the keyboard? GPU load? ComfyUI up?
#   pwsh -NoProfile -File tools/gpu.ps1 gen jobs.json     # run local-image-gen jobs remotely, images land in tools/image/out/comfy/
#   pwsh -NoProfile -File tools/gpu.ps1 start             # start ComfyUI on the Windows Tailscale address (detached)
#   pwsh -NoProfile -File tools/gpu.ps1 stop              # stop that ComfyUI, freeing the GPU
#   (status also lists RAM, CPU, Strata/ComfyUI processes and whether Strata listens; used by tools/gpu-panel)
#   pwsh -NoProfile -File tools/gpu.ps1 llm-status        # Strata (Qwen3.8-Flash-Next) serving? address
#   pwsh -NoProfile -File tools/gpu.ps1 llm-start         # stop ComfyUI, start Strata preset "aaa" (detached)
#   pwsh -NoProfile -File tools/gpu.ps1 llm-stop          # stop Strata, freeing GPU and RAM
#   pwsh -NoProfile -File tools/gpu.ps1 llm-chat "hi"     # one chat request; prints the answer and tokens/s
#   pwsh -NoProfile -File tools/gpu.ps1 llm-complete prompt.txt [-MaxTokens N]
#                                                         # prompt from a UTF-8 file, temperature 0, prints only the
#                                                         # answer (for scripts such as triage-leads.ps1 -Agent strata)
#   add -Force to gen/start/llm-start to ignore "user is at the keyboard".
# ComfyUI and Strata do not fit in 16 GB of VRAM together: start stops Strata, llm-start stops ComfyUI.
# Strata is installed by tools/gpu-node/setup-windows.ps1 (run on Windows); its API key stays on Windows and is read
# over SSH when needed, never stored on the Mac or printed.
#
# Config: tools/gpu.local.json (git-ignored; host names and accounts stay off the public repo):
#   {"host": "<tailscale name or 100.x>", "user": "<windows login>", "key": "~/.ssh/<key>",
#    "repo": "C:\\path\\to\\AAA", "listen": "<windows tailscale 100.x>", "port": 8189, "idleMinutes": 10,
#    "llmPort": 8080, "llmPreset": "aaa"}
# User preference (USER.md, 2026-11-27): when the user wants the computer, stop GPU work. So gen/start refuse
# when the Windows console had input in the last idleMinutes, unless -Force.

param(
    [Parameter(Position = 0)][ValidateSet('status', 'gen', 'start', 'stop', 'llm-status', 'llm-start', 'llm-stop', 'llm-chat', 'llm-complete')][string] $Action = 'status',
    [Parameter(Position = 1)][string] $Jobs,
    [switch] $Force,
    [ValidateRange(16, 65536)][int] $MaxTokens = 8192,
    [string] $Config = (Join-Path $PSScriptRoot 'gpu.local.json')
)
$ErrorActionPreference = 'Stop'

if (!(Test-Path $Config)) { throw "missing $Config (see header for the fields)" }
$cfg = Get-Content $Config -Raw | ConvertFrom-Json
$port = if ($cfg.port) { [int]$cfg.port } else { 8189 }
$llmPort = if ($cfg.llmPort) { [int]$cfg.llmPort } else { 8080 }
$llmPreset = if ($cfg.llmPreset) { $cfg.llmPreset } else { 'aaa' }
$llmBase = "http://$($cfg.host):$llmPort"
$strataWin = '$env:LOCALAPPDATA\Strata\terminal\current\bin\strata.cmd'   # expanded on Windows
$idleLimit = if ($cfg.idleMinutes) { [int]$cfg.idleMinutes } else { 10 }
$key = $cfg.key -replace '^~', $HOME
$knownHosts = Join-Path (Split-Path $key) 'aaa_known_hosts'
$server = "http://$($cfg.host):$port"

function Invoke-Win([string] $Script, [int] $Timeout = 20) {
    # Run a PowerShell script on Windows; -EncodedCommand avoids every quoting layer (ssh, cmd, powershell).
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
    $out = & ssh -i $key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=$Timeout `
        -o "UserKnownHostsFile=$knownHosts" -o "HostKeyAlias=$($cfg.listen)" "$($cfg.user)@$($cfg.host)" "powershell -NoProfile -EncodedCommand $enc" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "ssh failed ($LASTEXITCODE): $($out | Select-Object -Last 3)" }
    return ($out -join "`n")
}

function Test-Comfy {
    try { $null = Invoke-RestMethod "$server/system_stats" -TimeoutSec 5; return $true } catch { return $false }
}

function Get-WinStatus {
    # Idle minutes of the console session from `query user` (fields: user, session, id, state, idle, logon).
    # Idle "none"/"." or a localized word means under a minute. Output is ASCII JSON, so no code-page issues.
    $remote = @'
$idle = -1
$line = (query user 2>$null) | Where-Object { $_ -match '\bconsole\b' } | Select-Object -First 1
if ($line) {
    $f = ($line.Trim() -replace '^>', '') -split '\s+'
    $t = $f[4]
    if ($t -match '^(\d+)\+(\d+):(\d+)$') { $idle = [int]$Matches[1]*1440 + [int]$Matches[2]*60 + [int]$Matches[3] }
    elseif ($t -match '^(\d+):(\d+)$') { $idle = [int]$Matches[1]*60 + [int]$Matches[2] }
    elseif ($t -match '^\d+$') { $idle = [int]$t }
    else { $idle = 0 }
}
$g = (& nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits 2>$null) -split ',\s*'
$all = @(Get-CimInstance Win32_Process)
$comfy = @($all | Where-Object { $_.Name -eq 'python.exe' -and $_.CommandLine -like '*ComfyUI*main.py*' }).Count
# Processes worth watching: anything run from the Strata folder, and ComfyUI's python. Memory is the working set.
$procs = @($all | Where-Object { $_.ExecutablePath -like '*\Strata\*' -or $_.CommandLine -like '*ComfyUI*main.py*' } | ForEach-Object {
    $kind = if ($_.CommandLine -like '*ComfyUI*main.py*') { 'comfy' } else { 'strata' }
    [pscustomobject]@{ kind = $kind; name = $_.Name; pid = [int]$_.ProcessId; memMB = [int]($_.WorkingSetSize / 1MB) }
} | Sort-Object memMB -Descending | Select-Object -First 8)
$os = Get-CimInstance Win32_OperatingSystem
$cpu = [int](Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
$listen = [bool](Get-NetTCPConnection -LocalPort __LLMPORT__ -State Listen -ErrorAction SilentlyContinue)
[pscustomobject]@{ consoleIdleMin = $idle; gpu = $g[0]; memUsedMB = [int]$g[1]; memTotalMB = [int]$g[2]; utilPct = [int]$g[3]; comfyProcs = $comfy
    ramTotalMB = [int]($os.TotalVisibleMemorySize / 1KB); ramFreeMB = [int]($os.FreePhysicalMemory / 1KB); cpuPct = $cpu
    llmListening = $listen; procs = $procs } | ConvertTo-Json -Compress -Depth 4
'@
    return (Invoke-Win ($remote -replace '__LLMPORT__', $llmPort)) | ConvertFrom-Json
}

function Assert-Free([object] $st) {
    if ($Force) { return }
    if ($st.consoleIdleMin -ge 0 -and $st.consoleIdleMin -lt $idleLimit) {
        throw "user active on Windows (console idle $($st.consoleIdleMin) min < $idleLimit); retry later or pass -Force"
    }
}

function Get-LlmKey {
    # The key of the running launch, read on Windows; the last long token-like line of `strata launch --show-key`.
    $out = Invoke-Win "& `"$strataWin`" launch --show-key --preset $llmPreset 2>&1"
    $k = ($out -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9_\-\.]{16,}$' } | Select-Object -Last 1)
    if (!$k) { $said = ($out -replace '\s+', ' '); throw ("could not read the Strata key; strata said: " + $said.Substring(0, [Math]::Min(200, $said.Length))) }
    return $k
}

function Test-Llm([string] $Key) {
    try { $r = Invoke-RestMethod "$llmBase/v1/models" -Headers @{ Authorization = "Bearer $Key" } -TimeoutSec 5; return $r } catch { return $null }
}

function Stop-Comfy {
    $remote = "Get-CimInstance Win32_Process -Filter `"Name='python.exe'`" | Where-Object { `$_.CommandLine -like '*ComfyUI*main.py*' } | ForEach-Object { Stop-Process -Id `$_.ProcessId -Force; `$_.ProcessId }"
    return (Invoke-Win $remote)
}

function Stop-Llm {
    return (Invoke-Win "if (Test-Path `"$strataWin`") { & `"$strataWin`" launch --stop --preset $llmPreset 2>&1 | Select-Object -Last 3 } else { 'strata not installed' }" 120)
}

switch ($Action) {
    'status' {
        $st = Get-WinStatus
        $st | Add-Member comfyHttp (Test-Comfy)
        $st | Add-Member server $server
        $st | Add-Member llmServer "$llmBase/v1"
        $st | ConvertTo-Json -Depth 4
    }
    'start' {
        if (Test-Comfy) { Write-Output "ComfyUI already up at $server"; break }
        Assert-Free (Get-WinStatus)
        $null = Stop-Llm   # free VRAM; harmless when Strata is not running or not installed
        # Win32_Process.Create detaches the server from the SSH session (OpenSSH kills its job object on exit).
        $serve = $cfg.repo.TrimEnd('\') + '\tools\image\serve.ps1'   # Windows path built on the Mac: no Join-Path
        $cmd = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$serve`" -Listen $($cfg.listen) -Port $port"
        $remote = "`$r = Invoke-CimMethod Win32_Process -MethodName Create -Arguments @{CommandLine='$($cmd -replace "'", "''")'}; `$r.ReturnValue"
        $rc = Invoke-Win $remote
        if ($rc.Trim() -ne '0') { throw "Win32_Process.Create returned $rc" }
        foreach ($i in 1..60) { if (Test-Comfy) { Write-Output "ComfyUI up at $server after $($i * 2) s"; return }; Start-Sleep 2 }
        throw "ComfyUI did not answer at $server within 120 s"
    }
    'stop' {
        $ids = Stop-Comfy
        Write-Output ("stopped: " + ($(if ($ids) { $ids -replace "`n", ' ' } else { 'nothing running' })))
    }
    'gen' {
        if (!$Jobs -or !(Test-Path $Jobs)) { throw "gen needs a jobs.json path" }
        Assert-Free (Get-WinStatus)
        if (!(Test-Comfy)) { throw "ComfyUI not answering at $server; run: pwsh -NoProfile -File tools/gpu.ps1 start" }
        $py = (Get-Command python3 -ErrorAction SilentlyContinue)?.Source ?? 'python3'
        & $py -I (Join-Path $PSScriptRoot 'image/gen.py') $Jobs --server $server --fetch
        if ($LASTEXITCODE -ne 0) { throw "gen.py exited $LASTEXITCODE" }
    }
    'llm-status' {
        $st = Invoke-Win "if (Test-Path `"$strataWin`") { & `"$strataWin`" launch --status 2>&1 | Select-Object -First 12 } else { 'strata not installed' }" 60
        Write-Output $st
        if ($st -notmatch 'not installed') {
            $m = Test-Llm (Get-LlmKey)
            Write-Output ("api $llmBase/v1: " + $(if ($m) { 'up, models: ' + (($m.data | ForEach-Object id) -join ', ') } else { 'not answering' }))
        }
    }
    'llm-start' {
        Assert-Free (Get-WinStatus)
        $null = Stop-Comfy
        # Build the command line on Windows by concatenation: nesting cmd's quotes inside a PowerShell "..." string
        # broke parsing there (UnexpectedToken). $strataWin is '$env:LOCALAPPDATA\...' and expands on Windows.
        $exe = $strataWin -replace '^\$env:LOCALAPPDATA', ''
        $remote = "`$c = 'cmd /c `"`"' + `$env:LOCALAPPDATA + '$exe`" launch --preset $llmPreset --yes --no-tui`"'; `$r = Invoke-CimMethod Win32_Process -MethodName Create -Arguments @{CommandLine=`$c}; `$r.ReturnValue"
        $rc = Invoke-Win $remote
        if ($rc.Trim() -ne '0') { throw "Win32_Process.Create returned $rc" }
        # Loading ~43 GB of experts into RAM takes a while; the key exists once the launch has started.
        foreach ($i in 1..120) {
            Start-Sleep 5
            try { $k = Get-LlmKey } catch { continue }
            if (Test-Llm $k) { Write-Output "Strata up at $llmBase/v1 after $($i * 5) s"; return }
        }
        throw "Strata did not answer at $llmBase/v1 within 600 s; see: pwsh -NoProfile -File tools/gpu.ps1 llm-status"
    }
    'llm-stop' { Write-Output (Stop-Llm) }
    'llm-complete' {
        if (!$Jobs -or !(Test-Path -LiteralPath $Jobs)) { throw 'llm-complete needs a prompt file' }
        $prompt = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Jobs).Path, [Text.Encoding]::UTF8)
        $k = Get-LlmKey
        $m = Test-Llm $k
        if (!$m) { throw "Strata not answering at $llmBase/v1; run llm-start" }
        $body = @{ model = $m.data[0].id; messages = @(@{ role = 'user'; content = $prompt }); max_tokens = $MaxTokens; temperature = 0 } | ConvertTo-Json -Depth 5
        $t0 = Get-Date
        $r = Invoke-RestMethod "$llmBase/v1/chat/completions" -Method Post -ContentType 'application/json; charset=utf-8' `
            -Headers @{ Authorization = "Bearer $k" } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 1800
        $sec = ((Get-Date) - $t0).TotalSeconds
        [Console]::Error.WriteLine(("strata: prompt {0} tok, answer {1} tok, {2:N1} s, finish {3}" -f $r.usage.prompt_tokens, $r.usage.completion_tokens, $sec, $r.choices[0].finish_reason))
        Write-Output $r.choices[0].message.content
    }
    'llm-chat' {
        if (!$Jobs) { throw 'llm-chat needs a prompt' }
        $k = Get-LlmKey
        $m = Test-Llm $k
        if (!$m) { throw "Strata not answering at $llmBase/v1; run llm-start" }
        $body = @{ model = $m.data[0].id; messages = @(@{ role = 'user'; content = $Jobs }); max_tokens = 512 } | ConvertTo-Json -Depth 5
        $t0 = Get-Date
        $r = Invoke-RestMethod "$llmBase/v1/chat/completions" -Method Post -ContentType 'application/json; charset=utf-8' `
            -Headers @{ Authorization = "Bearer $k" } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 600
        $sec = ((Get-Date) - $t0).TotalSeconds
        Write-Output $r.choices[0].message.content
        $n = $r.usage.completion_tokens
        Write-Output ("--- model {0}, {1} tokens in {2:N1} s ({3:N1} tok/s incl. prompt)" -f $r.model, $n, $sec, ($n / [Math]::Max($sec, 0.01)))
    }
}
