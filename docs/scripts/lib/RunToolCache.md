# RunToolCache.psm1

<!-- script-source:begin -->
Source file: [`lib/RunToolCache.psm1`](../../../scripts/lib/RunToolCache.psm1)
<!-- script-source:end -->

## Purpose

Provides a verified, offline-capable local cache for the two checksum-pinned diagnostic tool packages the run-profile tooling needs (PSProfiler 4.3.0 and `dotnet-trace` 10.0.750501), so profiling can happen without a global/system install and with cryptographic proof that a cached or freshly-downloaded archive matches an exact expected SHA-256. It is the download/verification layer beneath `RunProfiler.psm1`'s `Resolve-RunProfilerModule` convention (same `%TEMP%/Quietly` cache root) and is presumably invoked by `scripts/Initialize-Profilers.ps1`. Directly exercised by `test/scripts/unit/lib/RunToolCache.Tests.ps1`.

## Usage

Exported functions:
- `Get-RunProfilerPackages` — no parameters; returns the two hardcoded package specs (`Name`, `Version`, `Url`, `SHA256`, `Entrypoint`) for Profiler and dotnet-trace.
- `Initialize-RunToolCache` — `[CmdletBinding()]`, parameters: `-OutputDirectory` (Mandatory, `[string]`, isolated cache root), `-Packages` (Mandatory, `[hashtable[]]`), `-Offline` (`[switch]`, rejects a cache miss before any HTTP client is constructed), `-DownloadBytes` (`[scriptblock]`, optional byte provider override for testing/explicit URLs — checksum verification is always applied regardless). Returns a `[pscustomobject]` with `ProfilerModulePath`, `ClrProfilerPath`, `Receipt`, `Directory`.

Example:
```powershell
Import-Module ./scripts/lib/RunToolCache.psm1
$tools = Initialize-RunToolCache -OutputDirectory (Join-Path ([IO.Path]::GetTempPath()) 'Quietly/profilers/pinned') -Packages (Get-RunProfilerPackages)
$tools.ProfilerModulePath   # path to Profiler.psd1, hash-verified
```

## Dependencies

- Imports `RunEncoding.psm1` for `Write-RunTextFile`.
- Uses `[Net.Http.HttpClient]` directly (not `Invoke-WebRequest`/`Invoke-RestMethod`) to download package archives when there's a cache miss and no `-DownloadBytes` override and `-Offline` isn't set.
- Uses `[IO.Compression.ZipFile]::ExtractToDirectoryAsync` to unpack `.nupkg` archives (NuGet packages are zip files) and `[Security.Cryptography.SHA256]` for hashing.
- Filesystem convention: writes under `$OutputDirectory/<PackageName>/<PackageName>.<Version>.nupkg` plus a `tool-receipt.json` manifest; shares the `.tmp/profilers` cache root with `RunProfiler.psm1` and `Initialize-Profilers.ps1`, though that convention is not itself encoded in this file (the directory is always caller-supplied).
- Network dependency: `powershellgallery.com` and `api.nuget.org` (see URLs in `Get-RunProfilerPackages`), only reached when `-Offline` is not set and the local cache is empty.

## Side effects

- Creates `$OutputDirectory` and per-package subdirectories.
- Writes `.nupkg` archive files when downloading (never deletes/overwrites an existing archive without first checking its hash — see Findings).
- Extracts an archive when `<PackageName>/extracted.sha256` does not hold its SHA-256, or when the entry point is missing. It first deletes everything in the package directory except the `.nupkg` archives, then extracts, then writes that marker. So after a change of a pin the files of the previous version are replaced, never mixed with the new ones or kept in their place. A directory extracted before the marker existed is extracted once more. The archive of the previous version stays beside the new one.
- Writes/overwrites `tool-receipt.json` unconditionally at the end of every call (no existence guard, unlike `RunProfileStore.psm1`'s `Write-RunProfile`).
- Serializes whole initializations that share one cache directory through the exclusive `tool-cache.lock` file (wait up to ten minutes, then `RunToolCacheLockTimeout`), so parallel workers cannot race the archive download, extraction or receipt write; a process that already holds the lock re-enters without re-acquiring it.
- Opens an `HttpClient` only when needed; always disposed in the `finally` block (line 226).
- No git interaction.

## Findings

- No bug found in the core verify-before-trust flow: every path (fresh download, cache hit) re-hashes the bytes and compares with case-sensitive ordinal (`-cne`) against the expected SHA-256 before use (lines 214 and 218), which is the right defense against a corrupted or tampered cache entry — and PSMutant checks that a test catches a regression of either comparison.
- DESIGN: if a cached archive exists but fails its hash check (line 218, `ProfilerCacheDigestMismatch`), the function throws rather than attempting a fresh re-download to self-heal the cache. This is a reasonable, security-conscious choice (a mismatched cache entry could indicate tampering, not just corruption) but it does mean an operator hitting a corrupted cache must manually delete the file before retrying — worth a comment explaining the choice was deliberate, since the natural reader expectation might be "cache miss → redownload."
- CONVENTION: the download path (lines 207-212) builds `$bytes` via either `& $DownloadBytes $package.Url` or `$client.GetByteArrayAsync($package.Url).GetAwaiter().GetResult()` — the latter correctly follows the repo's "even in sync PowerShell, use `.GetAwaiter().GetResult()`" convention (AGENTS.md), as does `[IO.File]::WriteAllBytesAsync(...).GetAwaiter().GetResult()` (line 215), `[IO.File]::ReadAllBytesAsync(...).GetAwaiter().GetResult()` (line 217), and `ExtractToDirectoryAsync(...).GetAwaiter().GetResult()` (line 220). No violations of that convention found in this file.
- DESIGN: `Get-RunProfilerPackages` (lines 58-73) hardcodes exact package versions and SHA-256 hashes directly in source rather than in a `.json`/`.psd1` data file; bumping a pinned tool version requires a code change here rather than a data-only change, which somewhat undercuts the "profiles are data, never code" philosophy applied elsewhere in this same `lib/` folder (compare `RunProfileStore.psm1`). This is a minor inconsistency, not a defect.
- No unhandled error path found: `-Offline` is checked before any network/`HttpClient` allocation (line 206), and the `finally` (line 226) ensures the client is disposed even if a checksum mismatch throws mid-loop.
- Testability: `test/scripts/unit/lib/RunToolCache.Tests.ps1` covers the pins, the selection, offline hits and misses, a digest mismatch, a missing entry point, the extraction over another version and over a missing or different marker, the download retries and the cache lock. PSMutant mutates the module against those tests (`test/scripts/psmutant.config.json`).

## Verdict

Well-designed and thoroughly tested; no rework needed — if anything is worth doing, it is moving the two hardcoded package specs in `Get-RunProfilerPackages` into a small data file so a version bump doesn't require touching this module's code, but that is a low-priority cleanup, not a defect.


## Selection contract

Get-RunProfilerPackages accepts -Module as a validated string array (profiler, dottrace; both by default). Results preserve catalogue order and contain each selected package once. Initialize-RunToolCache verifies only its explicit Packages argument. An unrequested tool has a null return path and creates no directory in a fresh cache. The latest receipt records only the requested packages. Tests cover independent single-tool offline caches and rejection of missing requested tools.

## Script test tools

`Get-RunTestToolPackages [-Tool pester,scriptanalyzer,psmutant]` returns the pinned PowerShell Gallery packages Pester 6.3.0 (`CB60972A…A3A2`), PSScriptAnalyzer 1.25.0 (`14E634C8…5D60`) and PSMutant 0.10.1 (`9956886F…EC61`), with entrypoints `Pester.psd1`, `PSScriptAnalyzer.psd1` and `PSMutant.psd1`. The gallery feed publishes a SHA-512 only: the pinned PSMutant SHA-256 is that of the archive whose SHA-512 equals the feed's `PackageHash`. `Get-QuietTestToolDirectory -WorkspaceRoot` returns `<workspace>/.cache/test-tools` (ignored by Git). `Initialize-QuietTestTools -WorkspaceRoot [-OutputDirectory] [-Tool] [-Offline] [-DownloadBytes]` verifies them through `Initialize-RunToolCache` and returns `PesterModulePath`, `ScriptAnalyzerModulePath`, `PSMutantModulePath`, `Receipt` and `Directory`; unrequested tools return null paths. `Initialize-RunToolCache` now also returns, and records in its receipt, a generic `Paths` map keyed by package name; the profiler fields are unchanged. Entry point: [Initialize-TestTools.ps1](../Initialize-TestTools.md). Tests: `test/scripts/unit/lib/RunToolCache.Tests.ps1`.

## Engine qualification tools

`Get-RunEngineQualificationPackages [-Tool coverlet,stryker]` returns the pinned nuget.org archives coverlet.console 10.1.1 (`8B24BA7E…D7F54`, entrypoint `tools/net10.0/any/coverlet.console.dll`) and dotnet-stryker 5.2.0 (`A5085504…846B2`, entrypoint `tools/net10.0/any/Stryker.CLI.dll`), once each in catalogue order. Each SHA-256 is that of the archive whose SHA-512 equals the `packageHash` of its nuget.org catalog entry. Both tools target `net10.0` with `rollForwardOnNoCandidateFx: 2`, so they run on a host that has only the .NET 11 runtime. Their licenses are MIT and Apache-2.0; they are test tools, never shipped. Caller: [EngineQualification.psm1](EngineQualification.md), which caches them under `.cache/engine-tools`. Tests: `test/scripts/unit/lib/RunToolCache.Tests.ps1`.

## Download retries

A cache miss downloads through `Invoke-RunToolDownload`, whether the bytes come from `HttpClient` or from `-DownloadBytes`. This is because a PowerShell Gallery `503 (Service Unavailable)` once failed two CI mutation shards.

- **Retried failures:** `Test-RunToolTransientDownloadError` decides which failures are retried. It searches the exception and its inner exceptions, since a .NET call from PowerShell wraps the real one in a `MethodInvocationException`. The first `HttpRequestException` it meets decides:
  - HTTP 408, 429 and 500 to 599 are retried;
  - a request without a status (DNS or connection failure) is retried;
  - any other status, such as 404, is not.
- **Timeouts:** a `TimeoutException` or `TaskCanceledException` is retried too.
- **Attempts:** five in all, with 2, 4, 8 and 16 s between them. Each retry writes a warning with the URL, the attempt and the original message.
- **Final failure:** any other failure, or the last attempt, rethrows the original exception unchanged.
- **Checksums:** a digest mismatch is never retried. The SHA-256 is still checked once the bytes arrive.

PSMutant mutates the whole module, `Initialize-RunToolCache` included.

<!-- script-contract:begin -->
## Execution contract

Purpose: Pauses between two attempts to take the cache lock (adapter replaced by test doubles).

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
