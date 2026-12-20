# Gallery.psm1

<!-- script-source:begin -->
Source file: [`lib/Gallery.psm1`](../../../scripts/lib/Gallery.psm1)
<!-- script-source:end -->

## Purpose and usage

Shared package preparation and verification functions for Core and publishable companions. Consumers import `scripts/lib/Gallery.psm1`; the former `scripts/Gallery.ps1` entry is removed.

The explicit exports cover identity reading, staging, literal archive manifests, Gallery version/preview formatting, staged prerelease changes, XML reading, package-set validation and remote identity lookup. Import declares/exports functions only; it starts no engine, native process, network request or publication.

## Dependencies and effects

The package plan and each build receipt can occupy at most 1 MiB. Module manifests and nuspec files can occupy at most 64 KiB each. The XML reader also limits the character count to the decoded document length and prohibits DTDs.\n\nBuild receipts are checked against the catalogue-resolved source project path. The archive keeps its public install layout while retaining the actual grouped source path as build provenance.

Identity and target discovery use the sibling ModulePackage/GalleryRelease modules. Runtime-target data is loaded privately when validating Core. Caller entry points own ShouldProcess and filesystem/publication effects. Staging copies source filenames/bytes unchanged; only an explicitly requested staged prerelease label is rewritten.

Each package set contains exactly one selected business package. Its name, version, GUID, dependency IDs/minimum versions and nuspec must agree with the owning manifest, including case. The validator also checks the case of file names, SHA-256 digests, apphosts, runtime identifiers and the `Release` configuration. Unsafe ZIP paths, extra packages, missing build receipts and modified declared binaries are rejected. Core additionally requires six RID payloads, rejects any file under `lib/inprocess/` (the removed net10.0 engine) with `GalleryRemovedEngineSlotPresent`, and verifies ReadyToRun headers when requested. Git contains its declared net11.0 parser output and retains its Core dependency; it does not embed Core.

Remote lookups accept only currently publishable discovered packages and distinguish not-found from service failure. Publication keeps Publish-PSResource's dependency checks and never passes a skip-dependency flag.

## Structure

`Test-QuietGalleryPackageSet` only orchestrates. Private functions carry one check each:

| Function | Responsibility |
|---|---|
| `Read-QuietGalleryEntryBytes`, `Read-QuietGalleryEntryText`, `Get-QuietGalleryEntryHash` | Bounded reading of one archive entry: missing or oversized entries fail with the caller's error; text is strict UTF-8 |
| `Read-QuietGalleryPackagePlan` | Bounded `package-set.json`, schema and release version (literal path, so `[` and `]` in the directory are safe) |
| `Assert-QuietGalleryTargetSet` | Exactly the required runtime targets, each with its apphost and PTY policy |
| `Get-QuietGalleryArchiveNames` | Unsafe paths, case-insensitive duplicates, entry count and size limits, development files |
| `ConvertTo-QuietGalleryDependency`, `Assert-QuietGalleryDependencies` | Declared, embedded and nuspec dependencies: same names and minimum versions; pinned or bounded versions are unsupported |
| `Assert-QuietGalleryBuildOutputs` | Build receipts of declared outputs: source project, binary sizes and SHA-256 |
| `Assert-QuietGalleryCorePayload`, `Assert-QuietGalleryReadyToRun`, `Assert-QuietGalleryReadyToRunImage` | Core engine slots, per-target apphost/SQLite/PTY payloads, and ReadyToRun receipts and RTR native headers |
| `New-QuietGalleryClient`, `Invoke-QuietGalleryHttpStatus` | `Get-QuietGalleryRemoteIdentity` sends one GET with a 30-second timeout and reads only the status code |

A Core package that carries any nuspec or manifest dependency fails with `GalleryCoreDependencyUnexpected`, whatever the catalogue declares. `Get-QuietGalleryRemoteIdentity` maps 404 to absent, 200–299 to present and any other status to `GalleryPreflightHttpFailure: <status>`.

## Review and validation

Fixed findings of the 2026-12 review:

- The package plan was read with `Get-Content` without `-LiteralPath`, so a package directory with `[` or `]` in its path failed.
- The nuspec was parsed by a second copy of `Read-QuietGalleryXml`; the Core branch re-read and re-checked the manifest identity already checked for every package, and a duplicate-package check could never trigger after the one-package rule. These copies are removed.
- The Core dependency check ran after the generic one, which already failed first; it now runs before it with its own error.
- `Read-QuietGalleryManifest` now requires one pure hashtable expression (no syntax error, assignment, other statement or redirection).

Unit tests ([Gallery.Tests.ps1](../../../test/scripts/unit/lib/Gallery.Tests.ps1)) cover every private function, including exact size limits, a real ReadyToRun image (the runtime's CoreLib) and patched copies of it for the header-size and signature checks. Mutation target `GalleryPackaging` covers all functions except the HTTP adapter, which tests replace with a double; it records equivalent mutants for disposal of in-memory readers and read-mode entry streams. `Set-QuietGalleryStagedPrerelease` uses `Update-ModuleManifest`, so the tests need a PowerShell whose PowerShellGet/PSResourceGet modules load.

`test/scripts/unit/lib/Gallery.Tests.ps1` validates malformed manifests and unchanged identities/bytes; PSMutant judges it. `test/scripts/integration/entrypoints/GalleryPackaging.Tests.ps1` covers Core/Git preparation, isolated installation and a real Git handler call. Publication fixtures use Pester doubles and a non-secret placeholder. Local results do not establish hosted qualification or public availability of a compatible dependency version. Source, generated resource inventory and mirrored workflow contracts are checked together.

## Line endings

Line endings are normalized through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local copy of the same CRLF and lone-CR replacement.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the shared package identity from a script module and its literal sibling manifest.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
