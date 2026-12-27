---
kind: scope
scopes: global.json, src/**/*.csproj, scripts/Install-DotNet.ps1, scripts/Update-DotNetGlobalJson.ps1, scripts/Update-DotNetCiLock.ps1, scripts/Test-SdkReadiness.ps1
facets: dependencies, rac, security
---
# .NET SDK installation, pins and readiness

Guides: [.NET and global.json](../docs/README-dotnet-and-global-dot-json.md), [SDK readiness](../docs/README-agents-sdk-readiness.md). Neither readiness command installs anything. Moving to another SDK: [bump-dotnet](bump-dotnet.md).

```powershell
pwsh -NoProfile -File scripts/Test-SdkReadiness.ps1                # pinned SDK and Crossgen2 feasibility, read-only
pwsh -NoProfile -File scripts/Test-DotNetReadiness.ps1 -WhatIf     # no probe, no request
pwsh -NoProfile -File scripts/Install-DotNet.ps1 -WhatIf
pwsh -NoProfile -File scripts/Update-DotNetGlobalJson.ps1 -WhatIf
```

## Preview and sources

- RAC-NET-001: `Test-DotNetReadiness.ps1`, `Install-DotNet.ps1`, `Update-DotNetGlobalJson.ps1` and their exported functions support `-WhatIf`/`-Confirm`.
  - `-WhatIf` makes no HTTP or native probe, download, directory, backup, pin or report write, pull or environment edit.
  - Wrappers confirm the full operation once and delegate only after approval.
- RAC-NET-002: use official Microsoft channel metadata, semantic SDK ordering and stable releases by default.
  - Previews and RCs require `-Preleases` (aliases `-Prerelease`, `-Prereleases`).
  - Network, TLS and authentication failures stay Unknown: never infer absence from them or silently select another tag or version.

## Installation

- RAC-NET-003: install a SHA-512-verified portable SDK in its own version directory, then verify the exact SDK and the applicable core, ASP.NET and Desktop runtimes before promotion.
  - Reuse a complete version. Refuse implicit repair or deletion of an existing version.
  - SDK bundles include the applicable runtimes. Machine installation, IIS, OS dependencies and workloads are separate operations.
- RAC-NET-006: `-PullImages` is opt-in and uses the shared resolver of [environment](environment.md).
  - `-WhatIf` never resolves a runtime. Start no daemon; update no pin after a requested pull fails.
  - `-ActivateSession` changes only this process `PATH` and `DOTNET_ROOT`, never a profile or a persistent setting.

## Pins

- RAC-NET-004: update only the exact selected `global.json` files, by default this checkout's root file. Validate the whole batch first.
  - Preserve unrelated JSON values, `msbuild-sdks` and the existing `rollForward` unless explicitly overridden.
  - Require `-Create` for a missing file and `-AllowDowngrade` for a lower pin. Never migrate another checkout's pins implicitly.
- RAC-NET-005: require a verified exact installed SDK before writing, unless `-SkipInstalledCheck` explicitly prepares a CI pin.
  - Preserve the original bytes in unique backups, reject duplicate properties, detect observed source changes and replace each changed file atomically in UTF-8/LF.
  - An idempotent update makes no backup; changed formatting or comments may be normalized.
  - Portable `sdk.paths` entries are relative to each target, with host fallback, and take effect only through a `dotnet` host that supports `sdk.paths`.
- RAC-NET-008: `Update-DotNetCiLock.ps1` follows the exact SDK in `global.json` and resolves canonical archive SHA-512 values from official metadata for all required RIDs before writing any selected lock.
  - `-IncludeDevelopmentLock` adds Windows SDK ZIP pins.
  - `-RefreshBaseImages` resolves the current Debian and Alpine tag index digests, verifies received bytes and required platforms, and downloads no layer.
  - Distribution tag changes are explicit; platform presence does not qualify OS-package, PowerShell or application compatibility. Preserve unrelated tool pins.
  - `-WhatIf` makes no metadata request; `-PlanOnly` may query but writes nothing. Source hashing prunes portable `.dotnet` payloads and generated pin and lock backups.
- RAC-NET-009: `Update-DotNetRuntimeFrameworkVersion.ps1` updates explicit target-framework runtime properties, or an unambiguous single-target project, preserving other frameworks and the surrounding XML.
  - Reject DTDs, links, ambiguous MSBuild conditions, targets outside the selected checkout and implicit downgrades before writing the batch.
  - Back up original bytes and replace changed files atomically per file.
- A version is declared once: the SDK in `global.json`, a runtime in its project file. `build/ci-images.lock.json` follows `global.json`: change its SDK only through `Update-DotNetCiLock.ps1`.

## Tooling boundaries

- RAC-NET-007: infrastructure uses `scripts/lib/Ci.Process.psm1`, without importing the product engine or requiring a built Core.
  - Keep HTTP, native query, archive and pin policies in `scripts/lib/`; their tests belong in `test/scripts`, judged by PSMutant: see [script-tests](script-tests.md).
- Focused evidence is a partial `Invoke-ScriptsTests.ps1` run of the `DotNet*` unit tests: the command is in [bump-dotnet](bump-dotnet.md). Their mutation score comes from the hosted batches of `DotNetReadiness`, `DotNetProvisioning` and `DotNetLocks`.
- That evidence is not companion or release qualification. It does not establish unexecuted platforms, real installations or pulls, or interactive confirmation behaviour.
