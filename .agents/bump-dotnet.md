---
kind: procedure
scopes: global.json, build/ci-images.lock.json, scripts/Install-DotNet.ps1, scripts/Update-DotNetGlobalJson.ps1, scripts/Update-DotNetCiLock.ps1
facets: dependencies, rac, ci
---
# Procedure: move to another .NET SDK

Rules and requirement texts: [dotnet](dotnet.md). Guide: [.NET and global.json](../docs/README-dotnet-and-global-dot-json.md). Installing on the machine needs an explicit request: see [conduct](conduct.md).

## Steps

1. Read the current state. Neither command installs anything.

```powershell
pwsh -NoProfile -File scripts/Test-SdkReadiness.ps1                # is the pin current, is ReadyToRun publishable
pwsh -NoProfile -File scripts/Test-DotNetReadiness.ps1 -WhatIf
```

2. Choose the version from official channel metadata (RAC-NET-002). Stable by default; a preview or a release candidate needs `-Preleases`. A network, TLS or authentication failure is Unknown: stop, do not pick another version.
3. Preview the installation, then install the SDK in its own version directory (RAC-NET-003).

```powershell
pwsh -NoProfile -File scripts/Install-DotNet.ps1 -Version <version> -WhatIf
pwsh -NoProfile -File scripts/Install-DotNet.ps1 -Version <version>
```

4. Preview, then update the pin (RAC-NET-004, RAC-NET-005). The script requires the verified installed SDK, backs up the original bytes and preserves unrelated values. A lower pin needs `-AllowDowngrade` and an explicit decision.

```powershell
pwsh -NoProfile -File scripts/Update-DotNetGlobalJson.ps1 -Version <version> -WhatIf
pwsh -NoProfile -File scripts/Update-DotNetGlobalJson.ps1 -Version <version>
```

5. Synchronize the archive locks with the new pin (RAC-NET-008). `-IncludeDevelopmentLock` adds the workstation pins; `-RefreshBaseImages` is a separate, deliberate refresh.

```powershell
pwsh -NoProfile -File scripts/Update-DotNetCiLock.ps1 -WhatIf
pwsh -NoProfile -File scripts/Update-DotNetCiLock.ps1
```

   Then set `SCRIPTS_TESTS_IMAGE` in `.github/workflows/tooling-ci.yml` to the new `sdk:<version>-alpine<release>` tag and its index digest; `ContainerScriptsTests.Tests.ps1` fails until both match `global.json`.

6. If a project pins a runtime framework version, update it for the affected target framework only (RAC-NET-009): `scripts/Update-DotNetRuntimeFrameworkVersion.ps1`.
7. Rebuild and collect the focused evidence in fresh processes.

```powershell
pwsh -NoProfile -File scripts/Build-Workspace.ps1
pwsh -Command "& ./scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path 'unit/lib/DotNetReadiness.Tests.ps1','unit/lib/DotNetProvisioning.Tests.ps1','unit/lib/DotNetLocks.Tests.ps1'"   # focused, partial
pwsh -NoProfile -File scripts/Test-SdkReadiness.ps1
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
```

8. Update the docs that state the SDK version or its readiness: see [documentation](documentation.md).
9. Commit the pin and its locks together. Expect the hosted planner to select every consumer, and the CI image fingerprint to change: see [ci](ci.md) and [ci-images](ci-images.md).

## Do not

- Edit `global.json` or a lock by hand.
- Update a pin after a failed verification, a failed download or a failed image pull.
- Repair or delete an existing SDK version directory implicitly.
- Combine the SDK move with a package bump or a target framework change.

## Done when

- `global.json` and the archive locks name the same SDK, with hashes from official metadata.
- The workspace builds with warnings as errors, and the `DotNet*` script tests and every workspace check pass locally.
- The report states the old and the new version, what `Test-SdkReadiness.ps1` found, and that hosted qualification is still to run.
