# CiImages.psm1

<!-- script-source:begin -->
Source file: [`lib/CiImages.psm1`](../../../scripts/lib/CiImages.psm1)
<!-- script-source:end -->

## Recipe and registry checks

The renderer selects the package manager and cache mounts together. Use lowercase `debian` or `alpine`. A case variant raises `CiContainerfilePlatformInvalid` before rendering. Inspecting an image requires one record. Registry responses must provide exactly one digest header value for the top-level manifest. `Get-QuietCiRegistryDocumentLimit` sets the shared 1 MiB limit for the private HTTP client and the document reader, including already buffered responses.

For an authorized Podman publication, the destination is one argument containing `docker://` followed immediately by the full registry tag. The source tag and digest file remain separate arguments.

## Library boundary

Located at `scripts/lib/CiImages.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/CiImages.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-QuietCiFingerprint','Get-QuietCiImagePlan','Get-QuietModuleContainerfile','Get-QuietCiModuleImagePlan','Get-QuietCiVerifiedImage','Get-QuietCiLocalImageArchitecture','Get-QuietCiRegistryDigest','Read-QuietCiRegistryDocument','ConvertTo-QuietCiRegistryDiagnostic','Get-QuietCiBuildCacheOptions','Get-QuietCiBuildCommand','Invoke-QuietCiImageBuild','Export-QuietCiImageBundle','Import-QuietCiImageBundle'
```


## Purpose and functions

Function library for native image plans, recipe rendering, verified GHCR lookup and Docker/Podman preparation. Callers load Common first; this file uses its process, resource and JSON helpers rather than importing the product engine.

| Functions | Responsibility |
| --- | --- |
| `Get-QuietCiFingerprint`, `Get-QuietCiImagePlan` | Hash declared inputs/rendered recipes and select Core's pinned native image. |
| `Get-QuietModuleContainerfile`, `Get-QuietCiModuleImagePlan` | Render declared overlays and bind parent fingerprints/references. An empty stage list is refused with `CiContainerfileStagesRequired`. |
| `Get-QuietCiRegistryDigest`, `Read-QuietCiRegistryDocument` | Negotiate image/index formats, follow one matching Linux platform and verify bounded JSON digests and image identity. |
| `Get-QuietCiVerifiedImage`, `Get-QuietCiLocalImageArchitecture` | Inspect actual local identity and architecture. |
| `Get-QuietCiBuildCacheOptions`, `Get-QuietCiBuildCommand` | Plan Docker-only intermediate caches and exact build arguments. |
| `ConvertTo-QuietCiRegistryDiagnostic` | Redact credentials and bound retained diagnostics. |
| `Invoke-QuietCiImageBuild` | Pull and verify cache images, build when the read-only cache is unavailable, optionally publish trusted cache entries, and save receipts. |
| `Export-QuietCiImageBundle`, `Import-QuietCiImageBundle` | Transfer one native Docker archive using fingerprint-derived tags. A cached archive can be rebound to a new run after exact RID, recipe-set and SHA-256 checks. The consumer verifies the run, revision, RID, archive hash and loaded image before returning its local image ID. |

Use the guarded [base](../New-CiImage.md), [overlay](../New-CiModuleImage.md) or [suite](../New-CiSuiteImage.md) entry points for normal operations.

## Cache and parent boundaries

RegistryCache checks the final image before unused parents are prepared. A timed-out digest lookup warns with the target RID and image path. A failed download of a resolved digest warns with the digest reference and log path. In read-only mode, CacheOnly returns control to the caller to prepare the required parents. A regular build falls back to a verified local image and records a cache miss. Publication propagates lookup timeouts and failed downloads of existing digests. Suite ProbeOnly verifies registry metadata without a daemon or pull. ResolveOnly can return an immutable reference without downloading layers.

Registry requests accept OCI image indexes and Docker manifest lists as well as their single-image formats. BuildKit can publish an index containing the image and a separate attestation even for one target platform. Digest-only lookup returns that root digest. `IncludeConfiguration` follows exactly one Linux descriptor matching the requested architecture, including bounded nested indexes, and returns the original immutable root reference after verifying the selected configuration's architecture, OS, source and fingerprint. Attestations and unrelated platforms are not followed. Missing or ambiguous platform matches, invalid schema/types, repeated digests, excess nesting, altered bytes and unavailable referenced documents fail explicitly. Only a 401/403/404 at the initial token/tag lookup is a cache miss.

`Read-QuietCiRegistryDocument` bounds each document to 1 MiB, checks SHA-256 against the received bytes and parses strict UTF-8 JSON. The optional caller-owned `HttpClient` on `Get-QuietCiRegistryDigest` permits offline transport tests; the default private client, created by `New-QuietCiRegistryHttpClient` with a 45 s deadline and a 1 MB response buffer, is disposed by the reader. Tests negotiate the real request headers against synthetic HTTP responses, rather than replacing registry resolution with a preselected digest.

Docker uses the active-context builder/containerd image store, `--load`, optional local import and `mode=max` export. Cache keys bind final fingerprint and RID with an earlier-recipe fallback. Successful exports rotate the owned scope; workflow save occurs after image preparation and before tests. Podman does not use this Docker-specific BuildKit path.

An overlay's ParentReference is a local tag bound to platform, architecture and parent fingerprint. The renderer declares it as the default CORE_IMAGE before inherited FROM stages. The builder verifies and tags that same parent; no floating or unrelated fallback is accepted.

## Dependencies and side effects

Requires Common's engine-independent native/JSON helpers, .NET HTTP APIs, module-owned image contracts and the selected container application/daemon for preparation. Container resolution follows explicit selection, checkout `.env`, then Podman-first discovery. PlanOnly entry points remain offline.

Preparation can pull/build/tag/push images and create recipe/image/cache/login receipts. PublishCache requires upstream `FrenchExDev2/Quietly`, `refs/heads/develop`, and push/workflow_dispatch; PRs cannot publish. Registry configuration/digest checks precede reuse. Trusted cache publication rejects non-native architecture. Local nonpublication preparation can use a backend's emulation capability; that does not establish native CI qualification.

Credentials are removed from child environments, held only as needed in the owner, supplied through BOM-free UTF-8 stdin and private temporary Docker configuration/Podman authfiles, then cleaned up. Login diagnostics record exit/duration/encoding and bounded redacted records; tokens, Basic credentials and authfile contents are excluded. PSGallery credentials are unrelated.

The shared GitHub cache action exports its Docker setup socket with `set-host: true`. `DOCKER_HOST` preserves daemon selection across the temporary `DOCKER_CONFIG` used for registry credentials, so publication can find the image built with the original configuration. Offline publication regressions exercise all four Linux RIDs with and without BuildKit caching, requiring the same daemon, exact tag, private credential directory and restoration after publication. They do not execute Docker or contact GHCR.

## Critical review and verdict

`scripts/lib/CiImages.psm1:308` owns registry identity checks, `:445`/`:473` the cache/build policy and `:541` effectful preparation. The function library intentionally requires Common to be loaded by its entry-point caller. Adapter/recipe properties and targeted mutations cover cache-only misses, verified final reuse, parent defaults/provenance, argument vectors and credential handoff. Hosted GHCR/BuildKit transfers and ARM execution need actual runner evidence; local tests do not establish speedup. See [Linux images](../../ci/linux-images.md).

`ConvertTo-QuietCiRegistryDiagnostic` has a 128-case seeded property: a generated token and its Base64 and `actor:token` forms are all redacted, and the surrounding Unicode text is kept. Malformed inputs (control characters, 10000 characters, an unknown GitHub token) stay on one printable line of at most 2048 characters.

Mutation gaps closed: a mutation campaign left 37 mutants alive, and none of them was a code defect. The tests now pin:

- the fingerprint of a plan without a parent;
- the `Source` label of both plans;
- a stage with an empty `Env` map;
- an `ENV` line under a caller's `$OFS`;
- two identical Podman image records;
- the platform filter's guard order under strict mode;
- a BuildKit cache directory without `index.json`, on import and on export;
- Docker architecture names (`amd64` as reported, `X86_64`, `AARCH64`);
- an empty inline recipe, which falls back to the checked-in one;
- no `docker context show` without a BuildKit cache;
- case-exact bundle receipts and archive hashes;
- the 30 s and 600 s Docker timeouts of the bundle commands.

Four mutants are declared equivalent beside their code:

- restoring `DOCKER_CONFIG` under Podman ([CiImages.psm1:636](../../../scripts/lib/CiImages.psm1#L636));
- the two parts of the old cache's name ([:681](../../../scripts/lib/CiImages.psm1#L681));
- the existence check before deleting a credential file ([:713](../../../scripts/lib/CiImages.psm1#L713)).

Fixed test defect: two refusal cases (`context`, `context-case`) gave the BuildKit cache the relative paths `s` and `d`. A mutant that let such a build continue exported and rotated the cache in the current directory of the test process: a full campaign left a stray `s/index.json` at the repository root. Both cases now use the test drive, as the export cases do.

Remaining gap: the owner-only mode of the private credential directory ([CiImages.psm1:612](../../../scripts/lib/CiImages.psm1#L612)) is asserted only on a Unix host. On Windows the test runs that branch under a simulated platform, where .NET refuses every Unix mode. A Windows mutation run therefore keeps its two `-bor -> -band` mutants alive, and only a Linux run judges them.



<!-- script-contract:begin -->
## Execution contract

Purpose: Hashes an image plan's own input files and its rendered Containerfile text into one deterministic identity, optionally folding in a parent's own fingerprint.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

## Explicit library dependencies

Imports Common explicitly for runtime resolution, native orchestration and metadata receipts; callers do not need to inject those functions into a shared scope.

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/CiImages.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
