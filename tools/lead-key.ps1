# Shared by knowledge.ps1 and merge-leads.ps1 (dot-source). Keep ASCII: runs on Windows PowerShell 5.1 too.
# One key per upstream: arXiv/HF papers by id, GitHub by owner/repo, other links by host+path+sorted query.
function Get-LeadKey([string] $Url) {
    if ($Url -match '(?:arxiv\.org/(?:abs|pdf|html)|huggingface\.co/papers)/(\d{4}\.\d{4,5})') { return "paper:$($Matches[1])" }
    if ($Url -match '^https?://(?:www\.)?github\.com/([^/?#]+)/([^/?#]+)') { return "gh:$($Matches[1])/$($Matches[2] -replace '\.git$')".ToLowerInvariant() }
    $u = [uri] $Url
    if (!$u.IsAbsoluteUri -or $u.Scheme -notin 'http', 'https') { throw "Need an http(s) url: $Url" }
    $query = @($u.Query.TrimStart('?') -split '&' | Where-Object { $_ -and $_ -notmatch '^(utm_|ref=|share|spm)' } | Sort-Object) -join '&'
    ($u.Host -replace '^www\.').ToLowerInvariant() + $u.AbsolutePath.TrimEnd('/') + $(if ($query) { "?$query" })
}
