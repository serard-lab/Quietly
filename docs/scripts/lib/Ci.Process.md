# Ci.Process.psm1

<!-- script-source:begin -->
Source file: [`lib/Ci.Process.psm1`](../../../scripts/lib/Ci.Process.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/Ci.Process.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Initialize-CiConsoleEncoding','ConvertTo-CiArgument','Start-CiProcess','Invoke-CiProcess'
```


## Purpose and usage

Engine-independent native process boundary for CI/build orchestration. It uses System.Diagnostics.Process and PowerShell/.NET helpers, without importing Quietly, finding a quiet alias or relying on a product build. Interactive agent CLI analysis still uses quiet; this helper belongs to repository infrastructure.

| Function | Contract |
| --- | --- |
| ConvertTo-CiArgument | Quote one value for the PowerShell process-launch command line. |
| Initialize-CiConsoleEncoding | Set the console input and output to UTF-8 without BOM when the session runs without a profile (`-NoProfile`) or has none; a loaded profile keeps its own choice. |
| Invoke-CiProcess | Resolve an Application, pass the exact argument array, stream bounded UTF-8 records, enforce a deadline and return execution metadata. |
| Start-CiProcess | Start an asynchronous child with inherited streams and return its Process; caller owns observation, deadline, cleanup and disposal. |

Invoke-CiProcess accepts FilePath, ArgumentList, WorkingDirectory, TimeoutSeconds (default 600; 1–7200), OnOutput, caller State, optional InputText and MaxRecordChars (default 131072). The callback receives transient records and explicit caller state. No automatic output history/spool is created.

`New-CiProcessStartInfo` selects the first matching application, disables shell execution and passes the argument vector to both launchers. `Test-CiConsoleEncodingRequired` recognizes `-nop` and `-NoProfile` and checks both user profile files.

## Encoding and effects

Redirected input is limited to 16 KiB of UTF-8 without a BOM. `Get-CiProcessStreamLimits` sets a five-second timeout for each input write and flush. Each output stream has its own 4096-character buffer. The reader waits for either stream within the remaining deadline, removes CR from CRLF endings and forwards the last unterminated record on each stream. After the streams close, the process has three seconds to exit. If a deadline expires first, cleanup preserves the `Timeout` outcome even if termination takes longer than the exit grace period.

A process that the tool leaves running can inherit its streams and hold them open after the tool has exited. The reader checks at least once a second, while no output arrives, whether the tool has exited. From then on, ten seconds without output end the reading: unterminated records are forwarded, the result carries the real exit code, and the warning `CiProcessOutputHeld` lists the processes started since the tool that still run. Output that keeps arriving is read until the deadline. The leftover process is reported, not stopped. `CiProcessTimeout` gives the same list when the tool itself still runs at its deadline. `Get-CiProcessSurvivor` builds the list, twenty processes at most, from names, ids and parent ids, never from command lines, which can carry a secret. It may name unrelated processes.

Invoke-CiProcess starts/owns a child, streams records, reports failure/timeout and kills its still-running owned process tree on exit. A caller may explicitly retain required bounded diagnostics. Start-CiProcess captures no streams and leaves ownership with its scheduler; WhatIf starts no process. Inherited output is not a file capture.

## Critical review and verdict

`scripts/lib/Ci.Process.psm1:1` is the shared infrastructure leaf. Exact vectors avoid shell evaluation; application resolution avoids accidental aliases/functions. Process, quoting and encoding tests exercise real children and hostile/Unicode arguments. Shared helpers remain synchronous PowerShell orchestration over asynchronous .NET I/O. Higher layers own report files, suite completeness, image identity and publication permissions; process exit success cannot replace those checks.

Tests: `test/scripts/unit/lib/Ci.Process.Tests.ps1` covers argument quoting and process ownership with doubles. `test/scripts/integration/lib/CiProcess.Tests.ps1` starts real child processes. It checks separately decoded UTF-8 stdout and stderr, the failing exit code, stdin kept out of the result, BOM-free UTF-8 stdin bytes, the deadline, and the exit code of a child that ended while its own child holds its output open.



<!-- script-contract:begin -->
## Execution contract

Purpose: Checks whether PowerShell starts without either user profile.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

## Explicit library dependencies

UTF-8 fallback initialization runs immediately before process I/O when profiles are absent or disabled. [`Invoke-ScriptsTests.ps1`](../Invoke-ScriptsTests.md) and its monitor [`Watch-Tests.ps1`](../Watch-Tests.md) also call it before it relays the worker's live lines, whose marks (`✓`, `✗`, `∞`) an OEM code page would print as look-alike letters. Importing this library preserves the current terminal encoding.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
