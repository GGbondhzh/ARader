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
#   add -Force to gen/start to ignore "user is at the keyboard".
#
# Config: tools/gpu.local.json (git-ignored; host names and accounts stay off the public repo):
#   {"host": "<tailscale name or 100.x>", "user": "<windows login>", "key": "~/.ssh/<key>",
#    "repo": "C:\\path\\to\\AAA", "listen": "<windows tailscale 100.x>", "port": 8189, "idleMinutes": 10}
# User preference (USER.md, 2026-11-27): when the user wants the computer, stop GPU work. So gen/start refuse
# when the Windows console had input in the last idleMinutes, unless -Force.

param(
    [Parameter(Position = 0)][ValidateSet('status', 'gen', 'start', 'stop')][string] $Action = 'status',
    [Parameter(Position = 1)][string] $Jobs,
    [switch] $Force,
    [string] $Config = (Join-Path $PSScriptRoot 'gpu.local.json')
)
$ErrorActionPreference = 'Stop'

if (!(Test-Path $Config)) { throw "missing $Config (see header for the fields)" }
$cfg = Get-Content $Config -Raw | ConvertFrom-Json
$port = if ($cfg.port) { [int]$cfg.port } else { 8189 }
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
$comfy = @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -like '*ComfyUI*main.py*' }).Count
[pscustomobject]@{ consoleIdleMin = $idle; gpu = $g[0]; memUsedMB = [int]$g[1]; memTotalMB = [int]$g[2]; utilPct = [int]$g[3]; comfyProcs = $comfy } | ConvertTo-Json -Compress
'@
    return (Invoke-Win $remote) | ConvertFrom-Json
}

function Assert-Free([object] $st) {
    if ($Force) { return }
    if ($st.consoleIdleMin -ge 0 -and $st.consoleIdleMin -lt $idleLimit) {
        throw "user active on Windows (console idle $($st.consoleIdleMin) min < $idleLimit); retry later or pass -Force"
    }
}

switch ($Action) {
    'status' {
        $st = Get-WinStatus
        $st | Add-Member comfyHttp (Test-Comfy)
        $st | Add-Member server $server
        $st | ConvertTo-Json
    }
    'start' {
        if (Test-Comfy) { Write-Output "ComfyUI already up at $server"; break }
        Assert-Free (Get-WinStatus)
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
        $remote = "Get-CimInstance Win32_Process -Filter `"Name='python.exe'`" | Where-Object { `$_.CommandLine -like '*ComfyUI*main.py*' } | ForEach-Object { Stop-Process -Id `$_.ProcessId -Force; `$_.ProcessId }"
        $ids = Invoke-Win $remote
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
}
