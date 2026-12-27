# TestConfiguration.psm1

<!-- script-source:begin -->
Source file: [`lib/TestConfiguration.psm1`](../../../scripts/lib/TestConfiguration.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/TestConfiguration.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/TestConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Initialize-QuietTestConfiguration'
```


## Purpose

Gives each test worker (a test run, a mutation campaign worker, a profiling probe, etc.) its own
private, disposable configuration (`config.yaml` pointing at its own SQLite telemetry database) that
is completely independent of whatever configuration the *product* (Quietly engine) would use by
default. The business problem: test/profiling/mutation workers must never share state, a database, or
a configuration directory with each other or with a developer's real Quietly configuration — doing so
would make concurrent test runs corrupt each other's telemetry or make test runs non-reproducible. It
is imported (not run standalone) by essentially every test-support/worker script under
`Quietly.Tests` — `ConfigurationDelivery.Tests.ps1`,
`Status.RealProbe.ps1`, `Status.ControlledProbe.ps1`, `Profiler.Target.ps1`,
`tools/Invoke-TelemetryQualification.ps1`, `tools/Telemetry.MutationWorker.ps1`,
`audit/Probe-GalleryInstall.ps1`, `audit/Probe-PublishedGallery.ps1`, `audit/Invoke-AuditWorker.ps1`
— confirmed by grep. It is also imported by `Invoke-TestWorker.ps1` (line 56), the general worker
entry point used by the container/CI test orchestration (`Invoke-WorkspaceCi.ps1`,
`Invoke-ContainerCi.ps1`, etc.).

## Usage

```
function Initialize-QuietTestConfiguration {
    param([Parameter(Mandatory)][string]$DatabasePath,[string]$Hosting='Auto',[bool]$Enabled=$true,
        [string]$SupportPath='<checkout>/src/Core/test/Quietly.Tests/Configuration.TestSupport.ps1')
    . $SupportPath
    ...
}
```

This file is itself imported, not invoked with arguments; it defines one function, which loads a second
file each time it is called.

- `Initialize-QuietTestConfiguration -DatabasePath <string> (mandatory) [-Hosting <string>='Auto']
  [-Enabled <bool>=$true] [-SupportPath <string>]`
  - `DatabasePath` (string, mandatory) — the private SQLite database path owned by the calling worker.
  - `Hosting` (string, optional, default `'Auto'`) — explicit engine hosting mode for the test run.
  - `Enabled` (bool, optional, default `$true`) — whether the worker persists telemetry at all.
  - `SupportPath` (string, optional) — the script that defines `global:Get-QuietTestConfiguration`; defaults
    to the one of the checkout that holds the library. The unit tests pass it, because a mutation sandbox
    holds no `src/`.

Example:

```powershell
Import-Module (Join-Path $PSScriptRoot 'scripts/TestConfiguration.psm1') -DisableNameChecking -ErrorAction Stop
Initialize-QuietTestConfiguration -DatabasePath (Join-Path $run 'telemetry.sqlite') -Hosting InProcess
```

## Dependencies

- dot-sources `src/Core/test/Quietly.Tests/Configuration.TestSupport.ps1`, unless `SupportPath` names another
  script, inside `Initialize-QuietTestConfiguration` (line 17), on every call, which defines `global:Get-QuietTestConfiguration` — a
  function that reaches into the already-imported `Quietly` module's private
  scope (`& $core {Get-QuietConfigurationSnapshot}`) to expose its internal configuration snapshot to
  test assertions. This means imported `TestConfiguration.psm1` has a hard, path-relative dependency
  on a sibling test-support project directory existing one level up from `scripts/` — it is not
  self-contained within the `scripts/` folder.
- No external process is shelled out to.
- Filesystem assumption: none pre-existing; it creates its own `config-<dbname>` directory next to the
  database path (lines 18-19).
- Environment: sets `$env:QUIETLY_CONFIG_DIRECTORY` (line 24) as a process-global side effect, which
  is presumably how the Quietly engine discovers which configuration directory to load — meaning any
  code that subsequently imports/initializes the engine in the same process is affected by this call.

## Side effects

- Creates a new directory `config-<DatabasePath-basename-without-extension>` next to the database path
  (lines 18-19).
- Writes `config.yaml` into that directory (line 23), containing the database path (as a JSON-escaped
  string literal embedded in YAML, line 20) and the hosting/enabled settings — using the async
  `WriteAllTextAsync(...).GetAwaiter().GetResult()` pattern.
- Mutates the current process's `$env:QUIETLY_CONFIG_DIRECTORY` (line 24) — a global, not
  worker-scoped, side effect; calling this function twice in the same process (e.g. from two
  sequential test phases) silently overwrites the previous call's effective configuration directory
  for any code that reads the environment variable afterward.

## Findings

- DESIGN: `$env:QUIETLY_CONFIG_DIRECTORY` is a process-wide global. If a single PowerShell process
  ever needs to run two independent "workers" concurrently or sequentially-but-with-overlap (e.g. a
  test harness that spins up a background job in the same process, or parallel Pester containers in
  one runspace), this global would create cross-talk between them — directly contradicting the stated
  purpose ("owned", "independent of product imports", "Private database belonging to the worker").
  The isolation this function provides is per-process, not per-call, despite the per-call `DatabasePath`
  parameter suggesting finer granularity.
- DESIGN: the YAML is hand-assembled via string interpolation (`"schemaVersion: 1`ntelemetry:`n
  database: $databaseLiteral..."`, line 22) rather than through a YAML serialization library. The
  database path value is at least escaped via `ConvertTo-Json -Compress` (line 20) to produce a
  JSON-safe quoted string (which happens to also be valid inline YAML), which is a reasonable minimal
  safeguard, but `Hosting` and `Enabled` are interpolated completely unescaped (lines 21-22) — if
  `Hosting` ever became attacker- or widely-caller-controlled (today it is caller-trusted,
  developer-supplied) a value containing a newline or colon could corrupt the YAML structure. Low risk
  today given all current call sites pass literal constants, but it is hand-rolled serialization
  instead of a proper writer, which is fragile by construction.
- CONVENTION: no violation — this file does correctly use the async
  `WriteAllTextAsync(...).GetAwaiter().GetResult()` pattern (line 23), and forces UTF-8 without BOM.
- DESIGN: `Initialize-QuietTestConfiguration` does two unrelated things — it writes a configuration
  file, *and* dot-sources another file as a side effect (line 17). This makes the function's name
  undersell what it actually does: callers who call it for the configuration also get
  `global:Get-QuietTestConfiguration` injected into the global scope as an unannounced side effect — a
  SOLID/single-responsibility smell; the function mixes "build a config file" with "reach into module
  internals for test assertions," two different responsibilities bundled into one call.
- Testability: `test/scripts/unit/lib/TestConfiguration.Tests.ps1` checks the written YAML, its encoding, the
  selected directory and the support script, apart from any real test run. The library is a module of
  `test/scripts/psmutant.config.json`; every companion test suite also exercises it.
- No security concern: purely local, developer/CI-trusted inputs; the YAML-injection concern above is
  theoretical given current callers, not an active vulnerability.

## Verdict

Functionally adequate for the current single-worker-per-process usage pattern, but the process-global
`$env:QUIETLY_CONFIG_DIRECTORY` is a latent correctness risk that contradicts the "owned,
worker-private" framing in its own doc comment — the highest-priority fix would be making the
configuration directory discoverable by the engine through an explicit parameter/handle rather than a
mutable process environment variable, so two configurations can coexist safely in one process.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates an owned YAML configuration for a test worker, independent of product imports.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/TestConfiguration.psm1:3. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
