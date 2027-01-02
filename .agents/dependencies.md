---
kind: facet
scopes: **
facets: dependencies, security
---
# Dependencies, locks and source identity

.NET SDK pins: [dotnet](dotnet.md). Source identity: [README-source-identity](../docs/README-source-identity.md).

## Internal sources need no lock

- Git identifies committed internal sources. Discovered manifests define local projects and their dependencies.
- Do not generate a committed workspace source lock. Internal source edits require no dependency-lock refresh.
- Git alone does not identify dirty content. What execution evidence retains: [reporting](reporting.md).

## External inputs live in dedicated locks

| Input | Lock |
| --- | --- |
| NuGet packages | `Directory.Packages.props` |
| .NET SDK | `global.json` |
| CI tools per distribution | `tools-versions.debian.lock`, `tools-versions.alpine.lock` |
| CI images | `build/ci-images.lock.json` |
| PowerShell hosts | `build/powershell-hosts.lock.json` |
| native resources | each module's `resources/dependencies.lock.json` |
| test and measurement tools (Pester, PSMutant, coverlet.console, dotnet-stryker, dotnet-trace) | the catalogues of `scripts/lib/RunToolCache.psm1`, by SHA-256 |

- GitHub actions are pinned by commit SHA in the workflows themselves: see [actions](actions.md). Dependabot proposes their updates; NuGet packages stay with `packages-update.yml`.
- Keep reviewed versions, origins and hashes there.
- Change a lock only for its corresponding reviewed input.
- Preserve unrelated pins when updating one.

## NuGet: central package management

`Directory.Packages.props` at the root centralizes NuGet versions for the whole tree. No `.csproj` pins its own `Version=` on a `PackageReference`.

The versions are read there, never copied here:

| Package | Referenced by | How |
| --- | --- | --- |
| `System.Management.Automation` | `Core/engine`, `Git/engine` | compile-only: `PrivateAssets="all" ExcludeAssets="runtime"`; the host supplies it |
| `System.Management.Automation` | `Core.Tests/engine-tests` | loaded normally; the tests run against it |
| `Spectre.Console` | `Core/engine` only | copied to the module output; renders the `-UI` and `-MaxLines` live frame (`QuietUiRenderer`). `Quietly.Workflow` loads that copy for its `Spectre` console, from `lib/engine/Spectre.Console.dll`: moving or trimming the file breaks it |
| `MSTest.TestFramework`, `MSTest.TestAdapter` | `Core.Tests/engine-case-tests` only | test-only: the adapter that Stryker.NET drives |
| `Microsoft.NET.Test.Sdk` | `Core.Tests/engine-case-tests` only | test-only: VSTest host of that adapter |

```xml
<!-- Directory.Packages.props -->
<PackageVersion Include="Spectre.Console" Version="<version>" />
<!-- engine .csproj: no Version attribute -->
<PackageReference Include="Spectre.Console" />
```

## Bumping a version

```powershell
pwsh -NoProfile -File scripts/Update-Packages.ps1 -WhatIf # package x framework table from nuget.org, no prompt, no write
pwsh -NoProfile -File scripts/Update-Packages.ps1 -Apply # every compatible update, then a restore check
```

- That table is the authoritative source, not a web search. Never downgrade a pinned version on the strength of a possibly stale web result.
- Use official metadata; stable releases by default.
- After a bump, the hosted planner treats a semantic central package change as an input of every consumer: see [ci](ci.md).

## Adding a dependency

1. Ask whether an existing component already provides the behaviour.
2. Pin the exact version and hash in the dedicated lock.
3. Record the license: a native dependency of a business module goes in its `LICENSE_CREDITS.md`, see [credits](credits.md).
4. Keep the product engine out of infrastructure scripts: they use `scripts/lib/Ci.Process.psm1`.
5. Rerun the campaigns that the dependency affects: see [testing](testing.md).

## Do not

- Install a compiler, an SDK or a tool implicitly. Image compilers are installed inside the CI images, never on the host.
- Pull an image or start a daemon as a side effect.
