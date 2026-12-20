# Core CI package lock generator

This directory holds `Update-CoreCiPackagesLock.ps1`, which generates the system package locks of Core's own CI image.

## Requirements

- PowerShell 7+
- Podman on `PATH`
- The QuietCli checkout, with `build/ci-images.lock.json`
- Network access from Podman to the Debian and Alpine repositories

## Generate the four locks

From the repository root:

```powershell
pwsh -NoProfile -File src/Core/src/Quietly/ci/core-ci-lock-generators/Update-CoreCiPackagesLock.ps1 -WorkspaceRoot . -WhatIf
pwsh -NoProfile -File src/Core/src/Quietly/ci/core-ci-lock-generators/Update-CoreCiPackagesLock.ps1 -WorkspaceRoot .
```

By default the script generates:

- `build/core-ci-packages.linux-x64.lock`
- `build/core-ci-packages.linux-arm64.lock`
- `build/core-ci-packages.linux-musl-x64.lock`
- `build/core-ci-packages.linux-musl-arm64.lock`

Each RID is resolved in the exact base image that `build/ci-images.lock.json` declares, on the matching Podman platform. The versions come from inside the container (`apt-cache policy` or `apk policy`), never from the Windows host. The script resolves and validates every requested RID before it writes anything; under `-WhatIf` it resolves them and writes nothing.

To regenerate a subset, pass the RIDs as an array, which `-File` cannot do:

```powershell
pwsh -NoProfile -Command "& ./src/Core/src/Quietly/ci/core-ci-lock-generators/Update-CoreCiPackagesLock.ps1 -WorkspaceRoot . -RuntimeIdentifiers linux-musl-x64,linux-musl-arm64"
```

## Mutation, ASan and UBSan campaigns

To lock the optional native dependencies as well:

```powershell
pwsh -NoProfile -File src/Core/src/Quietly/ci/core-ci-lock-generators/Update-CoreCiPackagesLock.ps1 -WorkspaceRoot . -MutationTesting
```

This option adds the Debian and Alpine build packages to the generated files. Without it, only the packages of the ordinary CI image are resolved.

## Format

Each data line is tab-separated:

```text
distribution<TAB>package<TAB>version
```

The files are specific to a RID: the version of one package can differ between architectures or distributions. The Alpine ARM64 repository, for example, can lag one package revision behind x64.

## Use in the Containerfile

The generator writes only the locks. The consumer of the Core plan loads the file of its RID and turns each entry into a version constraint of the package manager:

- Debian: `package=version` in `apt-get install`
- Alpine: `package=version` in `apk add`

Keep the package names that Core already declares, and fail the build when a requested package is missing from the lock. Never use the lock of another RID.

The .NET SDK and PowerShell archives that the `tools` stage downloads are not repeated here, nor the sources that the `powershell-source` stage of linux-musl-arm64 compiles: `build/ci-images.lock.json` keeps their digests.
