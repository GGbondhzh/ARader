---
name: verify-report-publication
description: Check the daily report publisher's archive and replacement behavior over generated desktop and archive states. Use when changing tools/publish-report.ps1, its archive naming, or its replacement and refusal rules.
---

# Verify daily report publication

Publishing must leave a newer desktop issue alone and preserve the previous desktop bytes in a verified archive before replacing a different issue or revision. A bad replacement can erase the only copy of a published revision.

From the repository root, run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/verify-report-publication/check.ps1
```

Already inside a PowerShell session (for example Claude Code's PowerShell tool, which refuses to start a nested `powershell.exe`), run the script directly:

```powershell
& ./.agents/skills/verify-report-publication/check.ps1
```

The check runs in Windows PowerShell 5.1 and PowerShell 7, last confirmed on 5.1.26100.9818 and 7.7.0. It executes byte-for-byte copies of the working-tree publisher so its normal `$PSScriptRoot` lookup finds disposable reports. Every call supplies an explicit scratch desktop. Fixtures and copies live in a unique `scratch-report-publication-*` directory under the ignored repo `.tmp/`, which the check removes on exit. An interrupted run may leave that clearly named directory behind.

The generator enumerates 25 initial states. The desktop is empty or contains an older issue, a different revision of the candidate date, the identical candidate, or a newer issue. Each applicable archive slot (dated filename and hash-suffixed filename) is absent, byte-identical to the old desktop, or contains conflicting bytes. On the candidate date the dated filename necessarily contains the candidate. Each state receives two sequential calls with the same candidate. The check compares the returned path or refusal reason and the complete file sets and exact bytes in both directories after each call.

An older issue or same-date revision can be replaced once the dated archive or its hash-suffixed fallback holds the previous bytes. If both usable names are occupied by conflicting bytes, publication must refuse and leave the original files intact. First publication installs the candidate. Replaying an identical issue leaves the files intact.

On failure, start with the first reported call in the failing state. The desktop relationship and both slot labels specify the input. A success with the desktop changed and both archive slots still conflicting means the previous published bytes were lost. An unexpected exception may instead indicate a runtime or fixture problem. Compare the refusal reason, file differences, and publisher code before changing the check. Update the expected outcome only when the publication contract has intentionally changed.

Coverage is synced to the ai-radar split (2026-12-17): reports now live in ai-atlas `daily/YYYY/MM/DD/report.html` and a displaced desktop copy returns to its own day folder (`report.html`, or `report-desktop-kept-<hash>.html` beside a different copy). Same 25 states; on PowerShell 7.4.6 the unmodified publisher has 0 failed calls and `-BreakArchiveCheck` has 4. Earlier sync: AAA commit `a4d9560` (2026-11-27). The check enters through `tools/publish-report.ps1` and covers the archive decisions using `Read-ReportDate` and `Get-Sha256`, the newer-date refusal, the identical-byte return, and the observable outcomes of the final move or replacement and temporary-file cleanup. When this file changes, review the diff from the sync commit and advance the sync commit only after confirming that the check still describes the new code and rerunning it.

The bound uses valid report HTML, one publication date, adjacent older and newer dates, fixed distinct payloads, and a writable local filesystem. It excludes HTML validation coverage, malformed inputs, races between publishers, crashes, and filesystem failures. TLC requires Java, which was unavailable. The generated state matrix checks the real PowerShell script on the available runtime.

For a negative control, append `-BreakArchiveCheck` to the command. The check removes the final archive hash guard from the scratch copies. Expect exit 1 when the two occupied archive names contain conflicting bytes for an older issue or a different same-date revision. The first call in each state must expose the loss. Rerun the standard command afterwards to verify the unmodified publisher.

Use `/maintain-formal-verification-skill` when bringing this check back in sync after changes made without rerunning it.
