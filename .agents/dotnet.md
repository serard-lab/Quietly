---
kind: scope
scopes: global.json, src/**/*.csproj, scripts/Install-DotNet.ps1, scripts/Update-DotNetGlobalJson.ps1, scripts/Update-DotNetCiLock.ps1, scripts/Test-SdkReadiness.ps1
facets: dependencies, rac, security
---
# .NET SDK installation, pins and readiness

Guides: [.NET and global.json](../docs/README-dotnet-and-global-dot-json.md), which holds the parameters and the mechanics of each script, and [SDK readiness](../docs/README-agents-sdk-readiness.md). Neither readiness command installs anything. Moving to another SDK: [bump-dotnet](bump-dotnet.md).

```powershell
pwsh -NoProfile -File scripts/Test-SdkReadiness.ps1 # pinned SDK and Crossgen2 feasibility, read-only
pwsh -NoProfile -File scripts/Test-DotNetReadiness.ps1 -WhatIf # no probe, no request
pwsh -NoProfile -File scripts/Install-DotNet.ps1 -WhatIf
pwsh -NoProfile -File scripts/Update-DotNetGlobalJson.ps1 -WhatIf
```

## Requirements

- RAC-NET-001: `Test-DotNetReadiness.ps1`, `Install-DotNet.ps1`, `Update-DotNetGlobalJson.ps1` and their exported functions support `-WhatIf`/`-Confirm`. `-WhatIf` probes, requests and writes nothing. Wrappers confirm the full operation once and delegate only after approval.
- RAC-NET-002: use official Microsoft channel metadata, semantic SDK ordering and stable releases by default. Previews and RCs require `-Preleases`. A failed request stays Unknown: see [security](security.md).
- RAC-NET-003: install a SHA-512-verified portable SDK in its own version directory, and verify the exact SDK and its runtimes before promotion. Reuse a complete version. Refuse implicit repair or deletion of an existing version.
- RAC-NET-004: update only the exact selected `global.json` files, by default this checkout's root file, after validating the whole batch. Require `-Create` for a missing file and `-AllowDowngrade` for a lower pin. Never migrate another checkout's pins implicitly.
- RAC-NET-005: require a verified exact installed SDK before writing a pin, unless `-SkipInstalledCheck` explicitly prepares a CI pin. Back up the original bytes and replace each changed file atomically.
- RAC-NET-006: `-PullImages` and `-ActivateSession` are opt-in. Start no daemon, update no pin after a requested pull fails, and change no profile or persistent setting.
- RAC-NET-007: infrastructure uses `scripts/lib/Ci.Process.psm1`, without importing the product engine or requiring a built Core. Keep HTTP, native query, archive and pin policies in `scripts/lib/`; their tests belong in `test/scripts`, judged by PSMutant: see [script-tests](script-tests.md).
- RAC-NET-008: `Update-DotNetCiLock.ps1` follows the exact SDK in `global.json` and resolves canonical archive SHA-512 values from official metadata for all required RIDs before writing any selected lock.
  - A distribution tag changes only explicitly. Platform presence does not qualify OS-package, PowerShell or application compatibility.
  - Source hashing prunes portable `.dotnet` payloads and generated pin and lock backups.
- RAC-NET-009: `Update-DotNetRuntimeFrameworkVersion.ps1` updates explicit target-framework runtime properties, or an unambiguous single-target project. It rejects DTDs, links, ambiguous MSBuild conditions, targets outside the selected checkout and implicit downgrades before writing the batch.
- A version is declared once: the SDK in `global.json`, a runtime in its project file. `build/ci-images.lock.json` follows `global.json`: change its SDK only through `Update-DotNetCiLock.ps1`.

## Evidence

- Focused evidence is a partial `Invoke-ScriptsTests.ps1` run of the `DotNet*` unit tests: the command is in [bump-dotnet](bump-dotnet.md). Their mutation score comes from the hosted batches of `DotNetReadiness`, `DotNetProvisioning` and `DotNetLocks`.
- That evidence is not companion or release qualification. It does not establish unexecuted platforms, real installations or pulls, or interactive confirmation behaviour.
