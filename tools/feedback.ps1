# Append explicit user feedback or summarize it by source. Keep ASCII (PowerShell 5.1 and 7).
#   ./tools/feedback.ps1 -Url <link> -Verdict useful|unwanted [-Source <names[]>] [-Note <text>] [-Path <jsonl>] [-Runs <dir>] [-Date yyyy-MM-dd]
#   ./tools/feedback.ps1 -Summary [-Path <jsonl>]
[CmdletBinding(DefaultParameterSetName = 'Append')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Append')] [string] $Url,
    [Parameter(Mandatory, ParameterSetName = 'Append')] [ValidateSet('useful', 'unwanted')] [string] $Verdict,
    [Parameter(ParameterSetName = 'Append')] [AllowEmptyCollection()] [string[]] $Source,
    [Parameter(ParameterSetName = 'Append')] [string] $Note = '',
    [Parameter(ParameterSetName = 'Append')] [string] $Runs,   # default ai-atlas daily/ (searched for */raw/merged.json)
    [Parameter(ParameterSetName = 'Append')] [string] $Date,
    [Parameter(Mandatory, ParameterSetName = 'Summary')] [switch] $Summary,
    [string] $Path   # default ai-atlas state/feedback.jsonl
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'atlas.ps1')
if (!$Path) { $Path = Join-Path (Get-AtlasRoot) 'state/feedback.jsonl' }
if ($PSCmdlet.ParameterSetName -eq 'Append' -and !$Runs -and !$PSBoundParameters.ContainsKey('Source')) { $Runs = Join-Path (Get-AtlasRoot) 'daily' }
. (Join-Path $PSScriptRoot 'feedback-state.ps1')

if ($Summary) {
    (Read-FeedbackState $Path).Sources.Values | Sort-Object source
    return
}

. (Join-Path $PSScriptRoot 'lead-key.ps1')
$key = Get-LeadKey $Url
$culture = [Globalization.CultureInfo]::InvariantCulture
if (!$PSBoundParameters.ContainsKey('Date')) {
    $zone = [TimeZoneInfo]::FindSystemTimeZoneById('AUS Eastern Standard Time')
    $Date = [TimeZoneInfo]::ConvertTimeFromUtc([datetime]::UtcNow, $zone).ToString('yyyy-MM-dd', $culture)
}
[void] [datetime]::ParseExact($Date, 'yyyy-MM-dd', $culture)

if (!$PSBoundParameters.ContainsKey('Source')) {
    $Source = @()
    if (Test-Path -LiteralPath $Runs -PathType Container) {
        # Old layout: <runs>/<date>/merged.json. ai-atlas: daily/YYYY/MM/DD/raw/merged.json.
        $files = Get-ChildItem -LiteralPath $Runs -Recurse -File -Filter 'merged.json' -ErrorAction SilentlyContinue
        foreach ($file in ($files | Sort-Object LastWriteTimeUtc -Descending)) {
            $merged = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $lead = $merged.leads | Where-Object { $_.Key -ceq $key } | Select-Object -First 1
            if ($lead) {
                $Source = @($lead.Sources | Where-Object { $_ })
                break
            }
        }
    }
}

$record = [ordered]@{
    date = $Date; key = $key; url = $Url; verdict = $Verdict.ToLowerInvariant()
    sources = @($Source | Where-Object { $_ } | Select-Object -Unique); note = $Note
}
$filePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
$json = ConvertTo-Json -InputObject $record -Compress
[IO.File]::AppendAllText($filePath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
