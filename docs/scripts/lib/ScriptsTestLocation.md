# ScriptsTestLocation.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTestLocation.psm1`](../../../scripts/lib/ScriptsTestLocation.psm1)
<!-- script-source:end -->

## Purpose and usage

Decides where a script test run of [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) happens, on the host or in a container, and runs the container case. Import defines the commands without running anything.

- **Placement.** `Resolve-QuietScriptsTestLocation -Configuration -Location -WorkspaceRoot -Headless -HostOnly` decides where the run happens and returns `{Engine, Image, Pull, Reason}`; its rules are in [ContainerConfiguration.md](ContainerConfiguration.md). For `auto`, it checks that the image is local with `image inspect`.
- **Container run.** `Invoke-QuietScriptsTestsInContainer` prints `Location: container (<engine>, <image>)` and runs the selection by path through `Invoke-QuietContainerScriptsTests` of [ContainerScriptsTests.psm1](ContainerScriptsTests.md). A comma-joined `-Path` is split first by `Split-QuietScriptsTestPath` of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md). The container restores the resources and builds the engine only when `-Quietly on` asks for it or a selected test declares `#ScriptsImpact: RequiresBuild` ([`Test-QuietScriptsTestsRequireBuild`](ScriptsImpact.md)). Otherwise it passes `-SkipBuild`, prints `Build: skipped, no selected test requires the engine`, and the guest starts its workers directly. The guest reads `scriptsTests.quietly` from the tracked `.container.yaml` only: a tracked `on` with a local `off` would make the guest fail without the engine. Paths are converted to `/`, and the deadline is capped at 6600 s. The guest runs with `-Location host` and the same `-ThrottleLimit`. The function then prints `Container: <state>, <n> passed, <n> failed, <n> skipped`, or `Container: <state> (<error>)` without a report.
- **Windows complement.** `Get-QuietScriptsTestSkippedSelection -ReportPath` reads the tests the guest skipped from its `report.json` (`Cases`) and returns `{Path, FullNameFilter}`. Each test gives its file relative to `test/scripts`, and its full name with wildcard characters escaped. On Windows, `Invoke-QuietScriptsTestsInContainer` runs them on the host through `Invoke-QuietScriptInvokeScriptsTests` of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md), in `<run>/host`, with the guest's seed and without coverage, after `Host: <n> test(s) the container skipped run on this Windows host`. It forwards `-ThrottleLimit` (0 to 64), `-Quietly`, `-NoDefenderExclusion` and `-AllowElevationPrompt` to that run. The platform comes from the private adapter `Test-QuietScriptsTestLocationWindowsHost`, which tests replace to cover both platforms anywhere.
- **Failure details.** The guest's launcher lists its failures with guest paths. When the copied guest run directory holds a `failures.log`, the host prints `Container failure details: <run>/guest/failures.log`.
- **Outcome.** The outcome has the shape of the host launcher's, `{State, Passed, Failed, Partial, Seed, RunDirectory, Report, Incomplete, ExitCode}`, and adds `Location`, `Container` (the guest's counts) and `Host` (the host run, or null). It succeeds only when both runs do, and a container failure is reported first. The counts add up both runs. A container run without a report is incomplete.

`-Quietly` takes `auto`, `on` or `off` in lowercase only, as the configuration does: see [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md).

## Dependencies and side effects

Imports ScriptsTests, ContainerConfiguration, ContainerScriptsTests, ScriptsImpact and Invoke-ScriptsTests. [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) imports this library beside Invoke-ScriptsTests, which does not import it: the dependency goes one way. `Resolve-QuietScriptsTestLocation` may probe the container runtime (`image inspect`). `Invoke-QuietScriptsTestsInContainer` starts the container run, with its run directory and its monitor, and on Windows a host run with the side effects of the launcher.

## Critical review and verdict

The host run of the complement belongs to the entry library, so this library calls back into it. The alternative, a launcher that knows about containers, is what the single library was: the placement rules then shared a mutation target and a test file with the launcher's steps.

[`unit/lib/ScriptsTestLocation.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestLocation.Tests.ps1) covers the three functions with the container runtime, the image probe, the container run and the host launcher as doubles: every placement rule, the skipped selection and its escaping, the arguments sent to the container and to the host run, the build decision, the throttle limit and its bounds, the `-Quietly` values, the printed lines, and the outcome when either run fails, is incomplete or has no report, on Windows and elsewhere. No test starts a process or a container. The library is the `ScriptsTestLocation` mutation target (Break 100).

<!-- script-contract:begin -->
## Execution contract

Purpose: Decides where a scripts test run executes, on this host or in a container: {Engine, Image, Pull, Reason}.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
