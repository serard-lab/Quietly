# ContainerScriptsTests.psm1

<!-- script-source:begin -->
Source file: [`lib/ContainerScriptsTests.psm1`](../../../scripts/lib/ContainerScriptsTests.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ContainerScriptsTests.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ContainerScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop`. Import loads `Common.psm1` and defines functions without running business operations. Paths use `System.IO.Path`.

```powershell
Export-ModuleMember -Function 'Get-QuietContainerScriptsTestsImage','Get-QuietContainerScriptsTestsArguments','Get-QuietContainerScriptsTestsPrepareCommand','Invoke-QuietContainerScriptsTestsProcess','Get-QuietContainerScriptsTestsImageIdentity','New-QuietContainerScriptsTestsStage','Read-QuietContainerScriptsTestsReport','Invoke-QuietContainerScriptsTests'
```

## Purpose and usage

With `-CoveragePlan` the launcher copies the selected coverage groups into the disposable workspace and gives the guest a fixed file name. The guest exports the combined coverage and the tests it actually ran.

Runs the script tests (`test/scripts`) on Linux from a Windows or Linux workstation. It uses a disposable container of the official .NET SDK Alpine image, so the results and the coverage of a local change can be measured before any push. [Invoke-ContainerScriptsTests.ps1](../Invoke-ContainerScriptsTests.md) is its entry point. [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) also runs through it when [`.container.yaml`](ContainerConfiguration.md) places the tests in a container.

| Function | Role |
| --- | --- |
| `Get-QuietContainerScriptsTestsImage` | `mcr.microsoft.com/dotnet/sdk:<global.json sdk.version>-alpine<AlpineVersion>`; refuses a missing, ranged or prerelease version (`ContainerScriptsTestsSdkVersionInvalid`). |
| `Get-QuietContainerScriptsTestsArguments` | Guest `Invoke-ScriptsTests.ps1 -Headless -Offline -Location host` vector: the guest runs where it is, whatever `.container.yaml` says; `-Path` items must be relative `/`-separated paths without `..` (`ContainerScriptsTestsPathInvalid`). `-ThrottleLimit` is passed when it is not 0. It is passed as one `pwsh -Command` string, because `pwsh -File` cannot bind several values to `-Path`. |
| `Get-QuietContainerScriptsTestsPrepareCommand` | Root guest step: install `sqlite-libs`, create user `runner`, unpack the snapshot into a Git checkout owned by `runner`, repair the PowerShell launcher. The copy leaves `/workspace` owned by the host user, so the step trusts it as a Git `safe.directory` through its own environment (`GIT_CONFIG_COUNT`), for these root commands only, without writing a Git configuration. |
| `Invoke-QuietContainerScriptsTestsProcess` | One native command through `Invoke-CiProcess`; keeps the outcome, the exit code and the last 40 lines; `-Stream` echoes lines; `-OnLine` receives each line as it arrives. |
| `Get-QuietContainerScriptsTestsImageIdentity` | Immutable image ID, `linux` OS and architecture; pulls only with `-Pull`. |
| `New-QuietContainerScriptsTestsStage` | `source.tar` of the working tree (every file Git does not ignore) and the pinned `.nupkg` test tool archives. With `-BuildArtifactDirectory`, also `build.zip` and `receipt.json` under `artifacts/ci-build`, checked before anything is written (`ContainerScriptsTestsBuildArtifactMissing: <file>`), and `Revision`, the checkout's `HEAD` commit. |
| `Read-QuietContainerScriptsTestsReport` | State, counters, seed and coverage of the guest `report.json`; a missing report is `Crash`. |
| `Invoke-QuietContainerScriptsTests` | The whole run, with one `summary.json` in the host run directory, and a `status.json` and `worker.stdout.log` that [Watch-Tests.ps1](../Watch-Tests.md) follows; `-Monitor` opens it. |

## Dependencies and side effects

The private `Test-QuietContainerScriptsTestsStatusDue` allows the first guest status read immediately and waits at least two seconds between subsequent reads.

- **Snapshot.** A private copy of the checkout's index, under the staging directory, receives `git add -A`, and `git write-tree` records it as a tree. The checkout's own index, stash list and history stay untouched. The snapshot holds every tracked file, an ignore rule notwithstanding, and every new file Git does not ignore; `.env` and caches stay out. `git archive` writes it with `core.autocrlf=false`, so the guest receives LF text as on a Linux checkout. `Snapshot` is the tree ID and `Dirty` says whether it differs from the `HEAD` tree. The guest commits every file of the snapshot by name with force, so a file tracked despite an ignore rule, such as the Core `dependencies.lock.json`, stays tracked in the guest checkout as on the host.
- **Test tools.** The host's pinned archives under `.cache/test-tools` are copied; the guest verifies their checksums with `Initialize-TestTools.ps1 -Offline`. Without them the run stops with `ContainerScriptsTestToolsMissing`: run `Initialize-TestTools.ps1` on the host first.
- **Image.** It is never pulled implicitly: a missing image fails with `ContainerScriptsTestsImageMissing` unless `-Pull` is given. The container is created with `--pull=never` from the resolved ID.
- **Container.** One container `quietly-scripts-<12 hex>`, labelled with its owner, runs `sleep infinity` under the engine's `--init`, which reaps the exited processes of the tests. Each step is a separate `exec` process: prepare as root, then as `runner` the test tools, then, unless `-SkipBuild`, `Initialize-Workspace.ps1 -Restore` and `Build-Workspace.ps1 -Suite Git` as the hosted job runs them, `Invoke-ScriptsTests.ps1`, report export. With `-BuildArtifactDirectory`, a shared CI build replaces the compilation: after the resources, `Install build` runs `Sync-CiBuildArtifact.ps1 -Mode Import -Revision <HEAD commit>` (`ContainerScriptsTestsBuildInstallFailed`) and `Verify build` runs `Build-Workspace.ps1 -Suite Git -RequireVerifiedBuild`, which restores packages and fails on a stale or missing distribution (`ContainerScriptsTestsBuildFailed`). `-SkipBuild` with a shared build is refused before anything is created (`ContainerScriptsTestsSkipBuildWithSharedBuild`); `summary.json` records `SharedBuild`. The container is removed with `rm --force` in every case. An unconfirmed removal turns a success into `Failed` (`ContainerScriptsTestsCleanupFailed`).
- **Guest environment.** The prepare step installs `sqlite-libs` (the product needs the system SQLite library; the hosted runner has it) and creates the non-root user `runner` with uid 1001, as on GitHub. The snapshot commit disables automatic garbage collection, which would otherwise repack objects while their owner changes.
- **Network.** The guest keeps the engine's default network, because the prepare step installs a package, the resource step downloads Core's pinned resources and the build restores NuGet packages. The tests themselves run with `-Offline` tools.
- **Host files.** `stage/` is deleted at the end. `guest/` holds the regular files of the guest run directory, except `tmp/`: `report.json`, `summary.json`, `coverage.xml`, logs, and each coverage group's logs under `shards/`. `summary.json` records the image ID, the snapshot, the steps with their last lines, the report and the cleanup. `status.json` is the monitor's: `Case` names each step as it starts (`Container step: <step>`); while the tests run, each streamed line reads the guest run's `status.json` again, at most every two seconds, through `sh -c "tr -d '\n' < …"`, and copies its `Passed`, `Failed`, `Expected`, `ExpectedPartial`, `Case` and `Counters` from the last line printed (an engine warning may come before it); a failed read, damaged JSON or an empty status keeps the previous values. The status ends in the run's state, `Container: <state>`, with the guest report's counts when it has some, before `summary.json` is written, so the monitor stops. `ContainerId` names the container in the monitor's identity column. `worker.stdout.log` receives each line the build and test steps stream. With `-Monitor` (an [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) run without `-Headless`), `Start-QuietScriptsMonitor` of [ScriptsWorker.psm1](ScriptsWorker.md) opens the monitor once the first status exists.

## Critical review and verdict

- `scripts/lib/ContainerScriptsTests.psm1:62` repairs the image rather than the repository. The SDK image ships PowerShell as a .NET tool whose `$PSHOME/pwsh` launcher is built for glibc and cannot start on musl. Every worker launcher of the repository starts `$PSHOME/pwsh`, so the step links it to the image's musl launcher inside the disposable container only.
- `scripts/lib/ContainerScriptsTests.psm1:256` exports only the regular files of the guest run directory, without `tmp/`. That directory holds .NET diagnostic pipes, which an engine copy cannot create on a Windows host.
- `scripts/lib/ContainerScriptsTests.psm1:245` leaves the network on. A networkless run would need a Linux restore cache staged from the host, which a Windows restore does not provide.
- `scripts/lib/ContainerScriptsTests.psm1:48` runs the guest suite with `pwsh -Command`. The vector only quotes values that the parameter validation restricts to letters, digits, `_`, `.`, `-` and `/`, so nothing of the caller reaches the command unquoted.
- `scripts/lib/ContainerScriptsTests.psm1:245` creates the container with `--init`. Without it `sleep` is process 1, reaps nothing, and process-tree tests see zombies as running processes.
- The guest is Alpine (musl, BusyBox) as user `runner`, not the hosted `ubuntu-26.04` runner (glibc, GNU tools). A local result is evidence for this container only, never a substitute for the hosted script-tests job.
- Unit tests double the engine and use real Git fixtures for the snapshot; no test starts a container.

Verdict: suitable for local Linux measurement before a push; report its results separately from hosted ones.

<!-- script-contract:begin -->
## Execution contract

Purpose: Names the official .NET SDK Alpine image whose SDK is the exact version pinned by global.json.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
