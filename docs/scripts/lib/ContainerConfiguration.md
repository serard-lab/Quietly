# ContainerConfiguration.psm1

<!-- script-source:begin -->
Source file: [`lib/ContainerConfiguration.psm1`](../../../scripts/lib/ContainerConfiguration.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ContainerConfiguration.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop`. Import loads `Common.psm1` and defines functions without running anything. The YAML reader `Resources.psm1` and the pinned `resources/yaml/YamlDotNet.dll` load on the first file read.

```powershell
Export-ModuleMember -Function Read-QuietContainerConfigurationFile,Get-QuietContainerConfiguration,Resolve-QuietContainerRuntime,Use-QuietContainerMachine,Format-QuietContainerMachineText
```

## Purpose and usage

Decides where the repository scripts run PowerShell: on the host, or in a Podman or Docker container. Two files at the checkout root hold the settings:

- `.container.yaml` is tracked and shared by every checkout and by CI.
- `.container.local.yaml` is ignored by Git and overrides it key by key on one machine.

A setting that neither file gives is `auto`, which the code that uses it probes.

```yaml
schema: 1
runtime: auto          # auto | podman | docker | none
machine: ''            # empty: Podman's default connection; otherwise a Podman machine name
scriptsTests:
  location: auto       # auto | host | container
  image: ''            # empty: the .NET SDK Alpine image that global.json pins
  quietCli: auto       # auto | on | off
  throttleLimit: 0     # 0 to 64; 0: every logical processor but two
```

| Function | Role |
| --- | --- |
| `Read-QuietContainerConfigurationFile` | Reads one file and returns only the settings it sets. The file is strict UTF-8 YAML of at most 64 KiB, starting with `schema: 1`. A missing file sets nothing. An unknown or duplicate key, invalid YAML, a value outside its list (compared case-sensitively) or an image that is not a plain reference (optionally `@sha256:` pinned), a `machine` that is not a Podman machine name (letters, digits, `.`, `_` and `-`, not first), or a `throttleLimit` that is not a plain integer from 0 to 64, fails, naming the file: `ContainerConfigurationSchemaInvalid`, `…KeyUnknown`, `…ValueInvalid`, `…SyntaxInvalid` or `…FileInvalid`. |
| `Get-QuietContainerConfiguration` | Applies the defaults, then `.container.yaml`, then `.container.local.yaml`. Returns `{Runtime, Machine, ScriptsTestsLocation, ScriptsTestsImage, ScriptsTestsQuietCli, ScriptsTestsThrottleLimit, Sources}`; `Sources` lists the files read. `-Directory` reads the files elsewhere than the checkout root (tests). |
| `Resolve-QuietContainerRuntime` | Turns `runtime` into `{Engine, Reason}`. `none` uses no engine. `podman` or `docker` requires that application on `PATH` (`QuietVirtEngineUnavailable` otherwise). `auto` probes like `Resolve-QuietVirtEngine -Available`: `QUIET_CONTAINER_RUNTIME` in `.env`, then Podman, then Docker. Finding none is not an error; `Reason` says why. |
| `Use-QuietContainerMachine` | Points every `podman` child of the process at the configured machine. An empty `machine` keeps Podman's default connection and returns `$null`. A named machine must exist (`ContainerMachineMissing`) and run (`ContainerMachineNotRunning`); it is never started here. Its connection, the name or `<name>-root` for a rootful machine, goes to `CONTAINER_CONNECTION` and is returned. A `CONTAINER_CONNECTION` already set wins, so the machine is checked once per process. [Common.psm1](Common.md) calls it whenever `Resolve-QuietVirtEngine` resolves Podman. |
| `Format-QuietContainerMachineText` | The text of a configuration file with its top-level `machine` set to a name: a missing or empty file becomes a new local file with `schema: 1`; a `machine:` line at the start of a line is replaced and every other byte kept, CRLF included; otherwise the key is appended. Used by [Switch-Podman.ps1](../Switch-Podman.md). |

### Podman machine

`machine` names the Podman machine that every script runs `podman` on: the scripts tests in a container, the CI images, the diagnostics. A machine is created with [New-PodmanMachine.ps1](../New-PodmanMachine.md) and started, stopped or restarted with [Start-PodmanMachine.ps1](../Start-PodmanMachine.md), [Stop-PodmanMachine.ps1](../Stop-PodmanMachine.md) and [Restart-PodmanMachine.ps1](../Restart-PodmanMachine.md). A machine name is personal: [Switch-Podman.ps1](../Switch-Podman.md) writes it to `.container.local.yaml`, not to the shared `.container.yaml`, whose value applies to every checkout using Podman.

### Scripts tests

[Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) reads these settings, and its `-Location`, `-QuietCli` and `-ThrottleLimit` parameters override them.

- **`scriptsTests.location`**
  - `host` runs on the host.
  - `container` runs a snapshot of the checkout in the image through [ContainerScriptsTests.psm1](ContainerScriptsTests.md), pulling a missing image. It fails without a runtime (`ScriptsTestContainerUnavailable`).
  - `auto` uses a container only for an interactive run, when a runtime is found and the image is already local, and never pulls. A `-Headless` (CI) run stays on the host its workflow chose.
  - A selection by name or tag, or another scripts root (a mutant copy), stays on the host; `container` then fails (`ScriptsTestContainerUnsupported`).
  - On Windows, the tests the container skipped run again on the host afterwards: see [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md).
- **`scriptsTests.quietCli`**
  - `auto` runs each work item through `Invoke-QuietCli` when the checkout's Core engine is built and current.
  - `on` fails before any effect without that engine (`ScriptsTestQuietCliUnavailable`).
  - `off` always starts the workers directly.
- **`scriptsTests.throttleLimit`** is the number of test files run at once, each in its own worker process, from 0 to 64. `0`, the shared default, uses every logical processor but two, at least one, as [ScriptsTestShards.psm1](ScriptsTestShards.md) decides. A machine that runs other work during the tests sets a lower count in `.container.local.yaml`, for example `throttleLimit: 6`. An explicit `-ThrottleLimit`, `0` included, wins; a run in a container passes the count to the guest.
- **`scriptsTests.image`** replaces the default image. It must carry `pwsh`, `dotnet` and `git`, because the guest builds the Git suite. A PowerShell-only image cannot run the suite.

## Critical review and verdict

- An interactive run in a container pays for the guest's restore and build: about four minutes of the 6 min 40 s run of one six-test file, measured on the development machine. Set `location: host` in `.container.local.yaml` for quick iterations.
- The guest is Alpine (musl) as user `runner`: its result is evidence for that container only, reported apart from host and hosted results.
- [`unit/lib/ContainerConfiguration.Tests.ps1`](../../../test/scripts/unit/lib/ContainerConfiguration.Tests.ps1) reads fixture files with the real pinned YamlDotNet. It covers each key, the merge order, every rejection and the runtime choices, with `Resolve-QuietVirtEngine` doubled, and `Use-QuietContainerMachine` with the configuration and `Get-QuietPodmanMachine` doubled: rootless and rootful connections, no machine, a connection already set, one check per process, a missing or stopped machine, and podman from `PATH`. `Format-QuietContainerMachineText` is checked byte for byte, and a new file is read back with the real reader.
- Gap: no automated test switches a real Podman to a machine; the connection name follows Podman's own `<name>` and `<name>-root` connections.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the settings that apply when no configuration file sets them: every choice is probed.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
