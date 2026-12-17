# Exercise the real publisher against disposable desktop folders.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$fixture = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures/report-2026-11-24.html'))
$sample = $fixture.Replace('2026-11-24', '2026-11-25').Replace([regex]::Unescape('11 \u6708 24 \u65E5'), [regex]::Unescape('11 \u6708 25 \u65E5'))
$cases = [ordered]@{
    valid = @{ Html = $sample; ExpectReason = '' }
    staleTitle = @{ Html = $sample.Replace([regex]::Unescape('25 \u65E5</title>'), [regex]::Unescape('24 \u65E5</title>')); ExpectReason = 'issue date' }
    staleVisibleDate = @{ Html = $sample.Replace([regex]::Unescape('25 \u65E5 \u00B7 \u6089\u5C3C</time>'), [regex]::Unescape('24 \u65E5 \u00B7 \u6089\u5C3C</time>')); ExpectReason = 'issue date' }
    staleTimeAttribute = @{ Html = $sample.Replace('datetime="2026-11-25"', 'datetime="2026-11-24"'); ExpectReason = 'issue date' }
    externalImg = @{ Html = $sample.Replace('</main>', '<img src="https://evil.example/?d=secret"></main>'); ExpectReason = 'Unsafe offline HTML' }
    entityEncodedImg = @{ Html = $sample.Replace('</main>', '<img src="&#x68;ttps://evil.example/a"></main>'); ExpectReason = 'Unsafe offline HTML' }
    scriptTag = @{ Html = $sample.Replace('</main>', '<script>alert(1)</script></main>'); ExpectReason = 'Unsafe offline HTML' }
    metaRefresh = @{ Html = $sample.Replace('</head>', '<meta http-equiv="refresh" content="0;url=https://evil.example"></head>'); ExpectReason = 'Unsafe offline HTML' }
    externalStylesheet = @{ Html = $sample.Replace('</head>', '<link rel="stylesheet" href="https://evil.example/x.css"></head>'); ExpectReason = 'Unsafe offline HTML' }
    cssUrl = @{ Html = $sample.Replace('</style>', 'body{background:url(https://evil.example/p)}</style>'); ExpectReason = 'Unsafe offline HTML' }
    cssImageSet = @{ Html = $sample.Replace('</style>', 'body{background-image:image-set("https://evil.example/p" 1x)}</style>'); ExpectReason = 'Unsafe offline HTML' }
    styleEndTagSpace = @{ Html = $sample.Replace('</style>', 'body{background:url(https://evil.example/p)}</style >'); ExpectReason = 'Unsafe offline HTML' }
    jsHref = @{ Html = $sample.Replace('</main>', '<a href="javascript:alert(1)">click</a></main>'); ExpectReason = 'Unsafe offline HTML' }
    html5ColonHref = @{ Html = $sample.Replace('</main>', '<a href="javascript&colon;alert(1)">click</a></main>'); ExpectReason = 'Unsafe offline HTML' }
    customSchemeHref = @{ Html = $sample.Replace('</main>', '<a href="ms-msdt:foo">click</a></main>'); ExpectReason = 'Unsafe offline HTML' }
    eventHandler = @{ Html = $sample.Replace('</main>', '<p onclick="alert(1)">hi</p></main>'); ExpectReason = 'Unsafe offline HTML' }
    quotedAngleBypass = @{ Html = $sample.Replace('</main>', '<img alt=">" src="https://evil.example/x"></main>'); ExpectReason = 'Unsafe offline HTML' }
    unmatchedQuoteBypass = @{ Html = $sample.Replace('</main>', '<img src="https://evil.example/x" title=a''b></main>'); ExpectReason = 'Unsafe offline HTML' }
    commentTagAllowed = @{ Html = $sample.Replace('</main>', '<!-- <script>ok</script> --></main>'); ExpectReason = '' }
    dataVideoAllowed = @{ Html = $sample.Replace('</main>', '<video controls src="data:video/mp4;base64,AAAA"></video></main>'); ExpectReason = '' }
}
$lab = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('radar-date-check-' + [guid]::NewGuid().ToString('N')))).FullName  # CreateTempSubdirectory needs .NET 7; 5.1 runs on .NET Framework
$atlas = [IO.Directory]::CreateDirectory((Join-Path $lab 'atlas')).FullName
$reports = [IO.Directory]::CreateDirectory((Join-Path $atlas 'daily/2026/11/25')).FullName
$toolsDir = [IO.Directory]::CreateDirectory((Join-Path $lab 'tools')).FullName
$publisher = Join-Path $toolsDir 'publish-report.ps1'
[IO.File]::Copy((Join-Path $PSScriptRoot 'publish-report.ps1'), $publisher)
[IO.File]::Copy((Join-Path $PSScriptRoot 'atlas.ps1'), (Join-Path $toolsDir 'atlas.ps1'))
$failures = @()
foreach ($case in $cases.GetEnumerator()) {
    $html = $case.Value.Html
    $expectReason = $case.Value.ExpectReason
    $valid = [string]::IsNullOrEmpty($expectReason)
    if ($case.Key -ne 'valid' -and $html -ceq $sample) { throw "Invalid test fixture: $($case.Key)" }
    $desktop = [IO.Directory]::CreateDirectory((Join-Path $lab $case.Key)).FullName
    $latest = Join-Path $desktop ([regex]::Unescape('AI \u6280\u672F\u65E5\u62A5.html'))
    [IO.File]::WriteAllText($latest, $fixture)
    [IO.File]::WriteAllText((Join-Path $reports 'report.html'), $html)
    $published = $true; $why = ''
    try { $null = & $publisher -Date '2026-11-25' -DesktopPath $desktop -Atlas $atlas }
    catch { $published = $false; $why = $_.Exception.Message; Write-Verbose $why }
    $expected = if ($valid) { $html } else { $fixture }
    # A rejected case must be refused by the expected guard itself, not by an unrelated error (2026-11-27: on 5.1 a missing
    # [DateOnly] type made every case "refuse", so stale cases passed falsely).
    $rightReason = $valid -or $why -match $expectReason
    $passed = ($published -eq $valid) -and $rightReason -and ([IO.File]::ReadAllText($latest) -ceq $expected)
    [pscustomobject]@{ Case = $case.Key; Published = $published; Passed = $passed; Reason = $why }
    if (!$passed) { $failures += "$($case.Key) [$why]" }
}
$kept = Join-Path $atlas 'daily/2026/11/24/report.html'
if (![IO.File]::Exists($kept) -or [IO.File]::ReadAllText($kept) -cne $fixture) { $failures += 'displaced desktop issue not archived to daily/2026/11/24/report.html' }
if ($failures.Count) { throw "Unexpected publication outcome: $($failures -join ', ')" }
