---
kind: scope
scopes: .github/containers/**, .github/workflows/linux-images.yml, build/companions.yaml, build/ci-images.lock.json, scripts/New-CiImage.ps1
facets: ci, security, dependencies
---
# CI images

Background: [Linux images](../docs/ci/linux-images.md), [module-specific containers](../docs/README-module-specific-ci-container.md).

## Building

- Linux runners build the multi-stage `.github/containers/Dockerfile.ci.*` natively, on an x64 runner for x64 and an ARM runner for ARM64. `Get-GitHubCiLinuxMatrix` names the runners: see [workflows](workflows.md).
- No developer ARM machine, emulation or manually provisioned test image is required.
- Images contain only the test toolchain: never workspace sources, `.env`, tokens or native business output.
- Receipts live in `artifacts/ci-images`.

## Handoff

- The reusable `linux-images.yml` prepares one image handoff per native Linux RID.
- `companions-ci.yml` prepares all planned product chains, and the Core image when ReadyToRun is selected.
- Product qualification and ReadyToRun use the producer's same-run receipt to restore a verified archive, pull a verified registry image or load a newly built archive.
- Standalone workflows use the same producer. Builds share prepared parent layers.
- Each Linux row verifies the ReadyToRun distribution of its tested RID, then runs the suites through `Invoke-GitHubCi.ps1` with the producer image loaded into the runner's Docker daemon. Check the actual host and guest RID. No Podman is required.

## Fingerprint and reuse

```powershell
pwsh -NoProfile -File scripts/New-CiImage.ps1 -WhatIf     # preview the plan without building or pulling
```

- `New-CiImage.ps1` fingerprints recipes, tool and source locks, and image scripts.
- A first upstream develop push or manual run publishes missing GHCR entries; changed inputs publish new entries.
- Existing entries are resolved and pulled by digest, checked against their source, fingerprint and architecture labels, then reused.
- Missing private cache access in a fork falls back to a local build, never to an unverified image.

## Publication

Only the upstream develop workflow publishes to GHCR, never a pull request. The token, the login and the credentials that must not be used: [security](security.md).

## Companion images

A companion declares one of two policies in `build/companions.yaml`:

| Policy | Requires |
| --- | --- |
| `image: none` | no `<module directory>/ci/Get-CiImageArguments.ps1` |
| `image: overlay` of its parent image | that contract, as `src/Git/src/Quietly.Git/ci/Get-CiImageArguments.ps1` |

- `Assert-QuietCiCompanionImages`, run by the `CompanionWorkflows` check, rejects an overlay without the contract (`CiCompanionOverlayContractMissing`) and a contract on a `none` companion (`CiCompanionImageMustBeOverlay`).
- A test fixture Dockerfile is not an image.

## Container runtime

Images are built and run with the runtime resolved by [environment](environment.md). Resolution starts no daemon.
