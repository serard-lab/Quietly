# Fix-WindowsDefender.psm1

<!-- script-source:begin -->
Source file: [`lib/Fix-WindowsDefender.psm1`](../../../scripts/lib/Fix-WindowsDefender.psm1)
<!-- script-source:end -->

Exports `Invoke-QuietScriptFixWindowsDefender` for
[Fix-WindowsDefender.ps1](../Fix-WindowsDefender.md), and the temporary exclusion
used by [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) and
[Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md). Importing the module
defines the commands without contacting Defender.

| Function | Role |
| --- | --- |
| `Test-QuietDefenderExclusionSupported` | True only on Windows with the Defender cmdlets (private adapter `Test-QuietWindowsPlatform`, which tests replace). Changing exclusions also needs administrator rights. |
| `Enter-QuietDefenderTemporaryExclusion -Path -StaleRoot [-AllowElevationPrompt] [-ElevationTimeoutSeconds 120]` | Starts an elevated guardian outside the run's process tree (see below), which removes the `<StaleRoot>/<run>/tmp` exclusions an interrupted run left, then excludes `Path`. Returns the exclusion to pass to `Exit-QuietDefenderTemporaryExclusion`. An elevated process starts the guardian itself. An unelevated one, with `-AllowElevationPrompt`, shows one Windows elevation prompt that starts it. Returns nothing and changes nothing off Windows, without the Defender cmdlets, unelevated without `-AllowElevationPrompt`, or under `-WhatIf`. A declined prompt, a guardian failure or no answer in time throws. |
| `Invoke-QuietDefenderExclusionGuardian` | Runs in the elevated guardian: excludes the directory, reports, waits for the release or for the run's process to end, removes the exclusion and reports again. |
| `Invoke-QuietDefenderGuardianStarter -EncodedCommand` | Runs in the elevated process the prompt starts: starts the guardian outside the run's process tree, then waits for it to end. |
| `Exit-QuietDefenderTemporaryExclusion -Exclusion [-TimeoutSeconds 60]` | Removes that exclusion by releasing the guardian and checking its report. |

The scripts test runner excludes its run's `tmp` directory, where Pester's `TestDrive` lives, for
the duration of the run and removes it in a `finally` block. Once `Fix-WindowsDefender.ps1` has
excluded `C:\code` permanently, for a checkout below it, that temporary exclusion is redundant but harmless.

**The guardian.** The guardian is a hidden `pwsh -NoProfile -NonInteractive` started through
`Win32_Process.Create` (private adapter `Start-QuietDetachedProcess`): the WMI provider host is its
parent, so killing the launcher with its whole process tree (`Kill($true)`, Task Manager's "End
process tree", a wrapper's deadline) leaves it running, and it removes the exclusion when the
launcher's process ends. An elevated launcher starts it directly. An unelevated one that was given
`-AllowElevationPrompt` shows one elevation prompt, through `Start-Process -Verb RunAs` (private adapter
`Start-QuietElevatedProcess`), so VS Code or the terminal does not have to be restarted as
administrator. The elevated process of the prompt is a starter, inside the launcher's tree: it
starts the guardian and ends with it, so the launcher watches the starter as the guardian. The
launcher and the guardian coordinate through two named events in the session's `Local\` namespace,
created by the launcher, even unelevated, so the guardian can open them, and through two outcome
files next to the run's `tmp` directory: `defender-exclusion.ready` (`ok` or the error) and
`defender-exclusion.released` (`removed` or the error). Each side waits with one `WaitAny`, with no
polling. An unelevated run without that switch never shows the prompt and goes without the exclusion,
with or without a monitor: a test run or a campaign asks for elevation only when told to.

**Limits.** A guardian killed itself, or a computer that stops, leaves the exclusion until the next
run removes it as stale. Two runs sharing a report root at the same time remove each other's
exclusion: only their scanning speed changes. A prompt answered after the timeout finds no event
and changes nothing.
```powershell
Import-Module ./scripts/lib/Fix-WindowsDefender.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptFixWindowsDefender -WhatIf
```

## Review and verdict

The [path selection](../../../scripts/lib/Fix-WindowsDefender.psm1#L14-L34) checks the
fixed repository, .NET, package-cache and VS Code Insiders paths literally and only submits the ones it finds. It skips profile-relative
candidates when their environment variable is empty. The `.tmp/` of a checkout holds every local
scripts-tests and mutation run directory ([ReportPaths](ReportPaths.md)). The temporary
exclusion covers only a run's `tmp` directory; Defender then still scans the worker and shard
logs beside it, rescanning a growing log at each open. A Defender performance recording of a
scripts-tests run put about half of the scan time on those files. The [add operation](../../../scripts/lib/Fix-WindowsDefender.psm1#L36-L40)
submits these paths and the `vhdx` extension together through `Add-MpPreference`. It excludes no
process: Defender would then skip every file that process opens, wherever it is. It adds to the
existing preferences, so a process exclusion added earlier stays until it is removed by hand. Exclusions reduce
scanning coverage. A failed readback can follow a successful write.

[Unit tests](../../../test/scripts/unit/lib/Fix-WindowsDefender.Tests.ps1) verify the
defaults, path selection, returned lists, write failure and preview using PowerShell doubles. They also cover
the support conditions, the stale-exclusion match (case-insensitive root, `tmp` leaf two levels below it only),
the preview and unsupported paths that change nothing, and a failed stale removal stopping before any
addition. On Windows they also run the guardian protocol, elevated and through the prompt, against a
stand-in guardian process: the guardian and starter commands and their quoting, the ready, failed,
ended, timed-out and declined answers, the release and its report, and
`Invoke-QuietDefenderExclusionGuardian` itself with doubled Defender cmdlets, including the owner
process ending without a release. Only the exact answers `ok` and `removed` count as success: a guardian
that answers `OK`, an exclusion failure whose message reads `OK`, and a removal report `Removed` are
failures. The release waits for a guardian that ends a second after it, within the timeout. The wait
handle borrows the process handle: once it is disposed, the process object still waits and reads its
exit code. They start a real detached process from a child pwsh and check that
it outlives the child's killed process tree, and run the starter against a stand-in guardian. The real
guardian was checked in an elevated session: the exclusion was added, then removed on release and
again when the launcher alone was killed; with the detached guardian, it was removed again when the
launcher was killed with its whole process tree, leaving the preferences unchanged.

The two timed waits take their timeout as a `TimeSpan` rather than a product of milliseconds. The wait
handle that [`New-QuietProcessWaitHandle`](../../../scripts/lib/Fix-WindowsDefender.psm1#L103-L107)
creates is a `Mutex`, the one wait handle built without an initial state: the next line replaces its
handle with the process handle, so an initial state would be a value that nothing waits on, and a
mutant that no test can kill. The module declares no equivalent mutant. The guardian
protocol sits in a `# coverage: windows-only` block: only a mutation campaign run on Windows judges it. CI
runs one, since `psmutant.config.json` lists the module under `_windows`.

<!-- script-contract:begin -->
## Execution contract

Purpose: Adds the development path and extension exclusions and returns the active lists.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 3.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
