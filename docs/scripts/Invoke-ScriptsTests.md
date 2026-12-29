# Invoke-ScriptsTests.ps1

<!-- script-source:begin -->
Source file: [`Invoke-ScriptsTests.ps1`](../../scripts/Invoke-ScriptsTests.ps1)
<!-- script-source:end -->

## Purpose and usage

The automatic PR job passes `-CoveragePlan <file>` with `-Coverage` to carry command hits from intact groups. A plan needs the complete coverage run: without `-Coverage`, with a kind other than `All` in that exact case, or with a tag or a name filter, the run stops with `ScriptsCoveragePlanRequiresCoverage` before it starts a worker. A run with a plan deals its files into at least eight groups, whatever its workers, so that a later run measures again only the groups that a change reaches; each more group costs one more preparation of the coverage ([measured cost](lib/ScriptsTestShards.md)). A path selection still reports only the cases it ran. The coverage check uses the union of those measurements and the recorded groups against the fresh command inventory.

Runs the Pester 6 unit and integration tests of `./scripts` that live under [`test/scripts`](../../test/scripts/README.md). The tests target the libraries in `scripts/lib` and their exported functions. Entry points are exercised as real child processes in `integration/`. The run happens in a supervised background worker. A visible read-only [monitor](Watch-Tests.md) opens locally. A run in a container opens it on the host run directory, where it follows the container steps, then the guest run's counts and test lines. CI passes `-Headless`. A parallel run prints each test as it ends, `[<mark>][<group>][<block> > <test>] <duration>` with the test's duration and the mark `✓` passed, `✗` failed, `∞` skipped or `?` inconclusive, and keeps the passed and failed counts and the expected total (`Total` in the monitor) current while its work items run. A discovery of every planned file runs beside the items and makes that total exact once it ends; before that, it sums the items that announced their count (`<n>+`). Without a profile (`-NoProfile`), the script first sets the console to UTF-8 ([`Initialize-CiConsoleEncoding`](lib/Ci.Process.md)), so an OEM code page does not print the marks as look-alike letters.

By default the files run in parallel, one `pwsh` worker process per file and at most one per logical processor but two, longest first (see [ScriptsTestShards.psm1](lib/ScriptsTestShards.md)). A file too long for one worker is split into parts that each run a share of its `It` blocks. `-ThrottleLimit 1` runs the items one at a time, with the same live lines and counts. Under `-Coverage` each worker runs a group of files instead, and the coverage of the groups is merged command by command.

```powershell
./scripts/Initialize-TestTools.ps1                       # once: pinned Pester 6.3.0, PSScriptAnalyzer 1.25.0 and PSMutant 0.10.1
./scripts/Invoke-ScriptsTests.ps1                        # unit + integration, visible monitor
./scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Coverage   # unit only, enforce coverage.targets.psd1
./scripts/Invoke-ScriptsTests.ps1 -Path unit/lib/CiImpact.Tests.ps1 -Seed 61207   # replay a counterexample (partial run)
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/A.Tests.ps1,unit/lib/B.Tests.ps1   # several files, one run
./scripts/Invoke-ScriptsTests.ps1 -Headless -Coverage    # CI
./scripts/Invoke-ScriptsTests.ps1 -ThrottleLimit 6        # at most six test files at once; throttleLimit: 6 in .container.local.yaml makes it this machine's default
./scripts/Invoke-ScriptsTests.ps1 -Location host         # here, whatever .container.yaml says
./scripts/Invoke-ScriptsTests.ps1 -AllowElevationPrompt  # one elevation prompt, to exclude the run's tmp directory from Defender
```

| Options | Behavior |
| --- | --- |
| `Kind` | `Unit` (`test/scripts/unit`), `Integration` (`test/scripts/integration`) or `All` (default). |
| `Path` | Files or directories inside `TestsRoot`, relative or absolute. Empty values, control characters, `..`, paths outside the root, links and non-`*.Tests.ps1` files are rejected with `ScriptsTestPathInvalid`. An empty selection fails with `ScriptsTestSelectionEmpty`. Any selector makes the run partial. |
| `FullNameFilter`, `Tag`, `ExcludeTag` | Pester filters. Non-blank values make the run partial. |
| `Seed` | Exported as `QUIETLY_TEST_SEED` for property and fuzz tests. It is generated when omitted and recorded in `report.json` and `worker.stdout.log`. |
| `Coverage` | Command coverage of the targets in `test/scripts/coverage.targets.psd1`, as Pester counts it. A result below `Threshold` fails the run. With several workers the threshold applies to the merged groups. Outside Windows, lines marked [Windows-only](lib/ScriptsTests.md#windows-only-lines) are left out. |
| `Headless` | No monitor (CI). A visible monitor requires Windows. |
| `RunDirectory`, `TimeoutSeconds` | New report directory (an existing one is rejected with `TestRunDirectoryExists`); a relative path is resolved against the current PowerShell location. Worker deadline, default 1800 s, range 1–7200. |
| `WorkspaceRoot`, `TestsRoot`, `ScriptsRoot` | Roots. `ScriptsRoot` is exported as `QUIETLY_SCRIPTS_ROOT`; tests import libraries from it, so [mutation testing](Invoke-ScriptsMutation.md) can substitute a mutated copy. |
| `Offline` | Requires the pinned tools to be cached already. |
| `ThrottleLimit` | Test files run at once, each in its own worker process; overrides `scriptsTests.throttleLimit` of [`.container.yaml` and `.container.local.yaml`](lib/ContainerConfiguration.md), `0` included. `0`, the shared default, uses every logical processor but two, at least one and never more than the files. Each worker starts processes of its own (child `pwsh`, Git, quiet), and one worker per processor made a file seven times slower than alone: pass a lower limit on a machine that must stay responsive. A `-Coverage` run starts one worker per group of files, never one per file: measuring coverage costs each process a fixed time. |
| `NoDefenderExclusion` | Keeps Microsoft Defender scanning the run's `tmp` directory. Otherwise that directory is excluded while the run lasts, through an elevated guardian outside the run's process tree: started directly in an elevated session, through one elevation prompt with `-AllowElevationPrompt`, and not at all in any other unelevated run (see below). |
| `AllowElevationPrompt` | Lets an unelevated run ask for administrator rights, through one Windows elevation prompt, for that exclusion. Without it a run never asks for elevation, with or without a monitor. It changes nothing in an elevated session, with `-NoDefenderExclusion` or outside Windows. |
| `Location` | `host`, `container` or `auto`; overrides `scriptsTests.location` of [`.container.yaml` and `.container.local.yaml`](lib/ContainerConfiguration.md). With `auto`, an interactive run goes into a container when Podman or Docker is found and the image is local. A `-Headless` run stays on the host. In a container, a snapshot of the checkout runs in the .NET SDK Alpine image ([ContainerScriptsTests.psm1](lib/ContainerScriptsTests.md)); on Windows, the tests it skipped then run on the host. A name or tag selection stays on the host. |
| `Quietly` | `auto`, `on` or `off`; overrides `scriptsTests.quietly`. With `auto`, each work item runs through `Invoke-Quietly` when the checkout's Core engine is built and current. `on` fails before any effect without that engine; `off` starts the workers directly. |

```mermaid
flowchart LR
    E[Invoke-ScriptsTests.ps1] --> P[Get-QuietScriptsTestPlan]
    P --> T[Initialize-QuietTestTools: pinned Pester]
    T --> Q[request.json + Pester configuration]
    Q --> W[Background pwsh worker: one Invoke-Pester run, or one worker per file or file part]
    W --> R[results.junit.xml, coverage.xml, report.json]
    W --> S[status.json Running then terminal, summary.json]
    S --> M[Visible monitor unless Headless]
    S --> V[Wait-WorkspaceWorker: timeout, crash, exit code]
```

## Dependencies and side effects

Delegates the placement and the container run to [ScriptsTestLocation.psm1](lib/ScriptsTestLocation.md) and the host run to [Invoke-ScriptsTests.psm1](lib/Invoke-ScriptsTests.md), whose workers are in [ScriptsTestWorkers.psm1](lib/ScriptsTestWorkers.md) and which uses [ScriptsTests.psm1](lib/ScriptsTests.md), [RunToolCache.psm1](lib/RunToolCache.md), [ReportPaths.psm1](lib/ReportPaths.md) and `Wait-WorkspaceWorker` from [Common.psm1](lib/Common.md). Pester is imported only from its pinned path and its version is checked to be 6.2.0. A different global Pester, such as Windows PowerShell's 3.4.0, is never used.

Side effects:
- prepares or downloads the pinned tools into `.cache/test-tools` (ignored by Git);
- creates the run directory, which by default lives under the `scripts-tests` [report root](lib/ReportPaths.md);
- starts a hidden worker and, locally, a monitor window. A parallel run starts one more hidden `pwsh` per work item, each with its own directory under `<run>/shards`;
- points the workers' `TEMP`, `TMP` and `TMPDIR` at `<run>/tmp`, so Pester's `TestDrive` and the files tests create stay inside the run, and deletes that directory when the run ends, read-only fixture files included, whatever the outcome (a failed deletion is reported with the path to delete);
- on Windows, excludes `<run>/tmp` from Microsoft Defender scanning through [Fix-WindowsDefender.psm1](lib/Fix-WindowsDefender.md), after removing the `<report root>/<run>/tmp` exclusions an interrupted run left. A hidden elevated guardian, started outside the launcher's process tree, does it: an elevated session starts it directly, and an unelevated run given `-AllowElevationPrompt` through one Windows elevation prompt, so VS Code does not have to be restarted as administrator. Any other unelevated run never prompts, goes without the exclusion and prints `Defender exclusion: not applied (needs an elevated session, or -AllowElevationPrompt)`. The exclusion is removed when the run ends, on success, failure, timeout or Ctrl+C, and by the guardian when the launcher is killed, even with its whole process tree. A declined prompt, or no answer within 120 seconds, only skips the exclusion, and the launcher says why;
- saves `durations.json` (seconds per file) after a parallel run; the next run reads the newest ones beside it to start the longest files first.

When tests fail, the run ends with a bounded list of them: at most 20, each with the first line of its message, then the path of `failures.log`, which keeps every failure with its message and stack trace. Failed `BeforeAll` and `AfterAll` blocks are listed too, as are the tests a failed `BeforeAll` failed.

`-WhatIf` returns before any tool preparation, directory, file or process. Nothing is committed or published.

The script succeeds only for `Success`. `Failed`, `Crash` and `Timeout` throw with the report path, and `pwsh -File` exits with 1. A filtered run that succeeds still has `report.json.Partial=true`. It is development evidence, not qualification.

## Critical review and verdict

With `-ThrottleLimit 1` or one file, the work items run one at a time through the same parallel worker, which merges their JUnit files. Under `-Coverage` that single worker gets one group, so Pester runs **once** over every selected file and produces one coverage report; with `-CoveragePlan` it gets at least eight groups, one after the other.

A parallel coverage run starts one worker per **group** of files, not per file: preparing and reporting coverage costs each process a fixed time whatever it runs (about 40 s for the 128 libraries on the development machine), so a worker per file would cost more than it saves. Each group saves the commands it executed and missed in `shards/NNNN/coverage.commands.json`. The run counts a command as executed when any group executed it, applies the threshold to that union, and lists the commands no group executed in `report.json` (`Coverage.Missed`, as `library:start line:start column:end line:end column`). Every group analyzes the same libraries, so the groups must list the same commands: otherwise the coverage is unknown and the run incomplete. The `coverage.xml` of a group, under `shards/`, is partial; a parallel run writes no merged JaCoCo file. The run prints one `Coverage:` line, last. A parallel run merges the per-item reports and JUnit files; an item whose worker saved no report counts as a failure and makes the run incomplete, and the parts of a split file must together run each discovered test exactly once. On a machine with 6 physical cores and 12 threads, the unit suite measured 6 min 13 s with 12 workers and 6 min 24 s with 6: the gain stops at the physical cores. Live progress comes from Pester's Detailed output in `worker.stdout.log`, which the launcher and the monitor tail; a parallel run prints one line per finished item there instead, and updates the counts of `status.json` after each. `status.json` moves from `Running` to exactly one terminal state. Coverage only measures code executed in the worker process. Code exercised by child processes in `integration/` (for example this launcher) is not counted, so the targets list libraries. Self-tests: `test/scripts/unit/lib/ScriptsTests.Tests.ps1` (plan, fuzzed selectors, configuration accepted by Pester, report invariant, status transitions) and `test/scripts/integration/entrypoints/Invoke-ScriptsTests.Tests.ps1` (real child process: exit codes, report/JUnit/status consistency, seed propagation, WhatIf, invalid selector, existing directory, timeout).

<!-- script-contract:begin -->
## Execution contract

Purpose: Runs the Pester 6 unit and integration tests of ./scripts (test/scripts) in a supervised worker with a monitor.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
