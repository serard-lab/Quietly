---
kind: scope
scopes: build/**
facets: dependencies, security, ci
---
# Build declarations and locks

`build/` holds reviewed declarations: what exists, and the exact external inputs the automation may use. Rules for pins: [dependencies](dependencies.md). Supply chain: [security](security.md).

## Files

| File | Declares | Maintained with |
| --- | --- | --- |
| `companions.yaml` | each companion: source, test module, requirements, image kind, mutation suite | `New-QuietCompanion.ps1` registers one; read by the CI planner and the launchers |
| `ci-images.lock.json` | CI base images and SDK archives | `Update-DotNetCiLock.ps1`, `Update-PowerShellCiLock.ps1` |
| `powershell-hosts.lock.json` | PowerShell host archives and their hashes | `Update-PowerShellCiLock.ps1`; read by `Initialize-PowerShellHost.ps1` |
| `core-ci-packages.<rid>.lock` | distribution package versions of the Core CI image, per RID | the generators under Core's `ci/core-ci-lock-generators` |
| `development-workstation.lock.json` | workstation SDK archives | `Update-DotNetCiLock.ps1 -IncludeDevelopmentLock` |
| `zig.lock.json` | Zig archives per host, with size and SHA-256 | read by `Build-PtyBridge.ps1` |
| `vagrant-installers.lock.json` | Vagrant installers | read by `Install-ModuleWorkstation.ps1` |
| `vscode-extensions.json` | editor extension inventory | `Sync-DevelopmentEditorExtensions.ps1` |
| `engine-mutation-times.json` | measured mutation seconds of each engine source, which balance the CI batches | `Update-EngineMutationTimes.ps1` |
| `script-shouldprocess.json` | reviewed read-only exceptions to the preview contract | checked by `Test-ScriptShouldProcess.ps1` |

## Rules

- A lock records a reviewed version, its origin and its hash. Never write one from a guess, a search result or a failed request, which is Unknown: see [errors](errors.md).
- Change a lock only for its own input, and preserve every unrelated pin.
- Run the maintaining script; edit by hand only a file that has none, and then review each value against the official source.
- An update script previews with `-WhatIf` and validates the whole batch before the first write.

```powershell
pwsh -NoProfile -File scripts/Update-PowerShellCiLock.ps1 -WhatIf
```

## Moving to another PowerShell host

1. Preview, then update the host and image pins: `Update-PowerShellCiLock.ps1 -PlanOnly`, then `-WhatIf`, then the run.
2. When the `Major.Minor` of `StableVersion` changed, rewrite the `#requires` line of every source: `Sync-PowerShellStrictness.ps1 -Apply`, after its `-WhatIf`. See [powershell](powershell.md).
3. Check whether the `System.Management.Automation` pin must follow: see [dependencies](dependencies.md).
4. Rebuild, then run the checks and the script tests. The hosted host matrix is still to run: see [engine](engine.md).

## Declarations are inert data

- `companions.yaml` and the JSON files are parsed, never evaluated. A reader fails on a malformed declaration with a coded error.
- A file that carries a schema version (`schema: 1`, `SchemaVersion`) gets a new version for a new shape: see [compatibility](compatibility.md).

## The read-only exception list

`script-shouldprocess.json` lists the entry points allowed to skip `SupportsShouldProcess` (RAC-PS-001). Each entry has a path, a reason and the SHA-256 of the reviewed script: any edit of the script invalidates its entry.

- `src/DevWorkflow/src/Quietly.DevWorkflow/Quietly.workflow.ps1`, the description of the development flow, has one: after an edit, review it, update its hash, then run `Sync-DevWorkflowDocs.ps1 -Apply`.

- Prefer adding the preview guard to adding an exception.
- An exception needs a reason that a reviewer can check: read-only, no apply, no publication.

## After a change

1. Rerun the consumers of the changed input: see [testing](testing.md).
2. Expect the hosted planner to select every consumer of a changed lock: see [ci](ci.md).
3. A changed CI image input changes the image fingerprint: see [ci-images](ci-images.md).
