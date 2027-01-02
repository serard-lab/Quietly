# Invoke-Quiet.ps1

<!-- script-source:begin -->
Source file: [`Invoke-Quiet.ps1`](../../scripts/Invoke-Quiet.ps1)
<!-- script-source:end -->

Runs a PowerShell scriptblock in the current process after importing the exact local
Core manifest and the selected companion manifests relative to `$PSScriptRoot`. An
attached interactive console includes the built local Git companion by default.
Run from a built source checkout:

```powershell
./scripts/Invoke-Quiet.ps1 -Code { quiet -KeyPress git status }
```

The Spectre dashboard opens immediately. Press a key to refresh or Ctrl+C to stop.

```powershell
./scripts/Invoke-Quiet.ps1 -Companion Git -Code {
    quiet -Timer 1s -AsObject git status | Select-Object -First 3
}
```

The timer example returns three objects through the pipeline.

```powershell
$result = ./scripts/Invoke-Quiet.ps1 -Code {
    param($runtime)
    $runtime.Data.Result = quiet -AsObject -RecordDelimiter LF `
        -Data @{ Version = $null; Records = 0 } `
        -OnOutput {
            param($event, $native)
            if ($event.Stream -eq 'stdout') {
                $native.Data.Version = $event.Text.Trim()
                $native.Data.Records++
            }
        } `
        -OnComplete {
            param($native)
            if ($native.Data.Records -ne 1) { throw 'ExpectedOneSdkVersion' }
            $native.Data
        } dotnet --version
    $runtime.Data.Result
}
if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or
    !$result.Completeness.Analysis -or $result.Error.Count) { throw 'IncompleteSdkVersion' }
# The runner imports Core into its own scope. Import it in the caller for delivery commands.
Import-Module ./src/Core/src/Quietly/Quietly.psd1
Out-QuietResult $result -AsYaml -MaxItems 5 -MaxOutputBytes 4096
```

## Parameters and context

- `Code` is mandatory and runs once as `& $Code $Runtime`. Use `param($runtime)` at
  the start of the block. PowerShell comments use `#`, not `//`.
- `Runtime` optionally supplies a non-null caller-owned object. By default every
  invocation creates a context containing fresh `Data` and `State` hashtables and a `Bootstrap` member.
- `Bootstrap` describes the build that was imported, so a module can use that build and no other. It is
  filled after the imports and before `Code`. A supplied `Runtime` receives it only when it declares a
  settable `Bootstrap` property; any other object is passed untouched.

  | Member | Value |
  | --- | --- |
  | `WorkspaceRoot` | full path of the checkout |
  | `Script` | full path of this launcher |
  | `Companion` | the selected companion names, in order; empty for Core alone |
  | `Modules` | one `Name`, `Version`, `Path`, `ManifestPath` per imported module, Core first |
  | `Quiet` | the `Invoke-Quietly` command of the imported Core: `& $runtime.Bootstrap.Quiet -AsObject ...` |
  | `ConsoleAssembly` | full path of the `Spectre.Console.dll` that this Core ships, `$null` when it is not built |
  | `Source` | `Checkout` |

- `Companion` accepts one or more discovered local companion names, such as `Git` and `Vagrant`. Core
  is always imported first; selected companions are deduplicated and imported from
  their exact local manifests before `Code` runs. Use `-Companion @()` for Core alone.
  With redirected input or output, select the required companions explicitly. For companion dependency resolution,
  Core is temporarily exposed in the process-global scope, and so is a selected companion that another selected one
  requires: `-Companion Git,Workflow,DevWorkflow` exposes `Quietly.Git` and `Quietly.Workflow` to `Quietly.DevWorkflow`.
  Name a required companion before the one that requires it. Modules newly introduced by
  this invocation are removed in reverse order after `Code`; matching modules that were
  already loaded by the caller are retained.
- `WhatIf` skips import and execution entirely; `Confirm` uses the standard
  PowerShell confirmation before either operation.
- `ForceReload` passes `-Force` to the Core import and each
  selected companion import. Omit it or pass `-ForceReload:$false` to retain normal
  module reuse. Forced import reloads PowerShell module state and registrations;
  existing references to commands or module state may need to be acquired again.
  Loaded selected modules are first checked against their local paths, then removed
  in reverse dependency order before reimport. This clears nested binary-module
  exports and lets companion cleanup run while Core is still available. Modules
  already loaded before the call remain loaded after a successful forced reload.

```powershell
$context = [pscustomobject]@{ Data = @{ Count = 0 }; State = @{} }
./scripts/Invoke-Quiet.ps1 -Runtime $context -Code {
    param($runtime)
    $runtime.Data.Count++
}
./scripts/Invoke-Quiet.ps1 -WhatIf -Code { throw 'This block must not run' }
./scripts/Invoke-Quiet.ps1 -ForceReload -Companion Git -Code {
    $result = quiet -AsObject git status
    if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or
        !$result.Completeness.Analysis -or $result.Error.Count) { throw 'IncompleteGitStatus' }
    Out-QuietResult $result -MaxItems 5 -MaxOutputBytes 4096
}
```

The orchestration context is separate from each native call's callback runtime. It
does not implement native runtime methods such as `Emit` or `Cancel`, and the runner
does not synthesize an envelope, parent invocation, measurement context or native
process. `quiet` retains its normal callback/registered-handler requirements.
Select additional companions or declare script dependencies with `-Companion`:

```powershell
./scripts/Invoke-Quiet.ps1 -Companion Git -Code {
    param($runtime)
    $runtime.Data.Status = quiet -AsObject -C work git status
}
```

Companion names resolve through the workspace catalogue. When Git is selected automatically,
the catalogue supplies the build location for the current CLR, and the Git module verifies the
assembly during import.

## Dependencies and effects

Requires PowerShell Core 7.7+ and the checkout's existing verified Core/selected companion binaries and
resources. Imports each `.psd1` rather than globbing `.psm1` files. A different loaded
source path for any selected module is rejected with a fresh-session instruction.
The launcher never builds, downloads dependencies, changes the profile or overrides
engine hosting. Normal module integrity checks and automatic hosting still apply.
`ForceReload` does not unload or replace .NET assemblies. Start a fresh PowerShell
process after rebuilding binaries. A conflicting module source path remains rejected,
including when forced reimport is requested. `-WhatIf -ForceReload` performs no import.

Code executes with the current session's permissions, variables and working
directory. Its effects are caller-defined. Pipeline objects and terminating errors
propagate; results are not automatically enumerated, formatted or serialized by the
launcher beyond ordinary PowerShell pipeline semantics. Retain `-AsObject` results
locally and explicitly deliver a bounded view. Child native failures remain ordinary
Quietly result envelopes and must be checked by Code or its caller.

Imports use `-DisableNameChecking` to suppress unapproved-verb naming warnings while preserving other warnings and terminating import errors. This launcher imports production modules only; test-companion imports belong to `Invoke-TestWorker.ps1`. `test/scripts/integration/entrypoints/Invoke-Quiet.Tests.ps1` loads Git and Vagrant in a fresh pwsh, checks their handlers and that the introduced modules are removed afterwards, and refuses an unknown companion. It also checks `Bootstrap` on the default context, on a caller context that declares it and on one that does not, runs a native call through `Bootstrap.Quiet`, and loads a companion that requires another selected companion.

## Findings

- The `ShouldProcess` guard covers import and arbitrary Code together, so preview
  cannot trigger either. It cannot preview the contents of arbitrary user code.
- The module-path check rejects a conflicting Core or selected companion path before
  its import. Forced module reimport requires the explicit `ForceReload` switch;
  assembly replacement is never attempted.
- The Code invocation preserves the original block and context, including
  caller variables. Blocks explicitly bound to another module retain that module's
  command-resolution scope and must import Core into that scope when necessary.
- The companion's Script suite covers preview, identity, repeated contexts,
  Unicode/input corpora, error propagation, local imports and actual native calls.
  An isolated child also checks forced first import, default/explicit-false reuse,
  no-effect forced preview, two forced Core reloads with native UTF-8
  execution, retention of previously loaded modules and forced path-conflict rejection.
  These checks qualify the launcher on the executed host, not a release matrix.
- Tab completes `-Companion` with `Get-QuietWorkspaceCompanionCompletion` of [WorkspaceProjects.psm1](lib/WorkspaceProjects.md).

## Verdict

A source-development convenience entry point. It delegates native execution to
Core and leaves business analysis and bounded delivery explicit.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Runs a PowerShell block with the checkout's local Quietly Core and selected companion modules.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Invoke-Quiet.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
