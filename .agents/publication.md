---
kind: facet
scopes: **
facets: publication, release, security
---
# Packaging and Gallery publication

Guides: [PSGallery](../docs/README-PSGallery.md), [distribution](../docs/README-distribution.md). Tags: [release](release.md).

## Identities

| Module | Gallery identity | Published |
| --- | --- | --- |
| Core | `Quietly` | yes |
| Git | `Quietly.Git` | yes |
| Vagrant | `Quietly.Vagrant` | disabled |
| any `.Tests` companion | | never a public target |

- These identities replaced `FrenchExDev2.QuietCli.Core.PoSh` and `FrenchExDev2.QuietCli.Git.PoSh` on 2026-12-19. The former Gallery entries stay published and receive no new version: a published identity is never overwritten or reused.
- Preserve the current identities. Never rename a module to another alias during staging.
- Module names come from their `.psm1` and manifests, not from a second catalogue.

```powershell
pwsh -NoProfile -File scripts/Get-ModulePackageName.ps1     # derives the name from the root .psm1
```

The shared ModulePackage helper checks the literal sibling manifest, its `RootModule` and the optional `PackageName` declaration. Manifests and `WorkspaceProjects` declare publication eligibility dynamically.

## publish-psgallery.yml

- It prepares one selected business package after All qualification, and publishes only on a matching module tag pushed to the original repository.
- It accepts only current-run, current-attempt All evidence for the exact revision; otherwise it qualifies All. Never reuse develop tree evidence.
- It rebuilds all six RIDs as ReadyToRun for CLR 10 and CLR 11 on Windows x64, verifies the Windows build, and requires those distributions before packaging one public nupkg.
- Package validation retains GUIDs, dependencies and declared build hashes. Core additionally verifies its RID and ReadyToRun payloads.
- Manual dispatch and generated preview artifacts never publish. PRs, branches and forks never publish a module.
- Validate the tag, the artifact version, the qualified revision and the hashes. Never gate publication on the current branch HEAD.
- `Gallery.psm1` lives under `scripts/lib`, imported with explicit exports and without import-time business effects.

## Preview artifact identities

| Kind | Version |
| --- | --- |
| generated artifact-only preview | source numeric version and GUIDs, with a staged `preview{run-number:D8}a{attempt:D4}` suffix |
| publication tag | exactly the source numeric version and prerelease suffix |

- Artifact preparation has no Gallery secret. Publication downloads and verifies the exact prepared files.
- Never edit source manifests in CI. Never overwrite a published identity.

## Credentials

- `PSGALLERY_API_KEY` belongs only to the `psgallery` environment secret: see [security](security.md).
- That environment must allow the `Quietly/v*` and `Quietly.Git/v*` tag namespaces. A configured approval protection still applies.

## Qualifying the packaging

```powershell
pwsh -NoProfile -Command "& ./scripts/Invoke-ScriptsTests.ps1 -Headless -Path 'integration/entrypoints/GalleryPackaging.Tests.ps1','integration/entrypoints/New-QuietPreviewTag.Tests.ps1'"
```

- These Pester tests need the built checkout. They prepare real offline nupkgs, install them outside the checkout, and drive publication against doubles. `unit/lib/Gallery.Tests.ps1` covers versions, counters and staged manifests; PSMutant judges it.
- A generated preview in `publish-psgallery.yml` is installed with `audit/Probe-GalleryInstall.ps1` before its artifact can be used.
- The packaging baseline is `test/scripts` (`GalleryPackaging`, `WorkspacePackage`, `EngineDistributions`). Product Core and All keep their Core-only installation regression.
- Publication fixtures use aliases and a non-secret placeholder. Never substitute a real Gallery key or send a real publication as a test.

## What a consumer installs

```powershell
Install-PSResource -Name Quietly
Import-Module Quietly
```
