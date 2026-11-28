# Shared feedback aggregation for feedback.ps1 and merge-leads.ps1. Keep ASCII.
function Read-FeedbackState([string] $Path) {
    $byKey = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $bySource = @{}
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $filePath = (Resolve-Path -LiteralPath $Path).Path
        foreach ($line in [IO.File]::ReadLines($filePath, [Text.Encoding]::UTF8)) {
            if (!$line.Trim()) { continue }
            $record = $line | ConvertFrom-Json
            $byKey[[string] $record.key] = $record
        }
    }
    foreach ($record in $byKey.Values) {
        foreach ($source in ($record.sources | Where-Object { $_ } | Sort-Object -Unique)) {
            if (!$bySource.ContainsKey($source)) {
                $bySource[$source] = [pscustomobject]@{ source = $source; useful = 0; unwanted = 0; adj = 0 }
            }
            $bySource[$source].($record.verdict)++
        }
    }
    foreach ($summary in $bySource.Values) {
        $summary.adj = [math]::Max(-3, [math]::Min(3, $summary.useful - $summary.unwanted))
    }
    @{ Keys = $byKey; Sources = $bySource }
}
