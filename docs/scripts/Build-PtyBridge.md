# Build-PtyBridge.ps1

<!-- script-source:begin -->
Source file: [`Build-PtyBridge.ps1`](../../scripts/Build-PtyBridge.ps1)
<!-- script-source:end -->

## Purpose

Cross-compiles the native PTY bridge binary for Linux x64/ARM64 (both glibc and musl RID folders) from its bundled C source, using a checksum-pinned Zig toolchain, so the module can ship working PTY support without requiring a C toolchain on the build host. It is run by hand: no tracked script calls it, and `lib/Resources.psm1` (line 53) only tells the caller to run it when a source-built PTY resource is missing; no match was found in any `.github/workflows/*.yml`, suggesting this is a manually-run step (run when the native C source changes) rather than a step every CI run executes, which is consistent with it rewriting committed binaries and a lock file.

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `WorkspaceRoot` | `string` | No | `Split-Path $PSScriptRoot -Parent` |
| `CompilerPath` | `string` | No | none (resolved automatically on Windows if omitted) |
| `DownloadCompiler` | `switch` | No | off |

```powershell
./scripts/Build-PtyBridge.ps1 -DownloadCompiler
```

## Dependencies

- Imports `lib/Common.psm1` (line 17) for `Invoke-CiProcess`/`Invoke-WorkspaceNative`/`Write-WorkspaceJson`.
- Shells out to the Zig compiler's `cc` driver (`Invoke-WorkspaceNative`, line 51) and to the compiler itself for `version` (`Invoke-CiProcess`, line 38).
- Uses `Invoke-WebRequest` (line 29) to download the pinned Zig archive from `ziglang.org`, and `[IO.Compression.ZipFile]::ExtractToDirectoryAsync` (line 31) to unpack it, only when `-DownloadCompiler` is passed.
- Reads `build/zig.lock.json` (line 19) and `src/Core/src/Quietly/resources/dependencies.lock.json` (line 62).
- Calls `Assert-QuietPtyPublications` (line 70), a function not defined in this file — `lib/Common.psm1` imports it from `lib/RuntimeTargets.psm1` (line 7 of `Common.psm1`).

## Side effects

- Downloads and SHA-256-verifies a third-party compiler archive into `artifacts/toolchains/...` (lines 27-31), gated behind `-DownloadCompiler` and a strict URL regex check (line 28).
- Copies two license files into `src/Core/src/Quietly/third_party/quietcli-pty/` (lines 43-45).
- Compiles two static binaries (x64, arm64) into `artifacts/pty-build/<arch>/quietcli-pty` (line 49), then copies each into **two** resource directories per architecture — `resources/transport/linux-<arch>` and `resources/transport/linux-musl-<arch>` (line 54) — since the binary is statically linked and works under either libc.
- Rewrites `resources/dependencies.lock.json` in place (lines 61-69), replacing every `resources/transport/*` entry with freshly computed ones.
- Writes a `build.json` manifest per RID directory (line 58).

## Findings

- Good: a post-compile self-integrity check (line 52) re-hashes the C source file after the native compile call returns, to detect concurrent modification during a slow build — a deliberate, well-designed defensive pattern.
- DESIGN: the loop at lines 46-60 ships the identical static-musl binary under both the glibc (`linux-<arch>`) and musl (`linux-musl-<arch>`) RID folders (line 54), which is correct given the `-static` compile flag (line 50), but this sharing is not explained anywhere in the file's own `.SYNOPSIS`/`.DESCRIPTION` — only inferable from the compile flags. A maintainer skimming the RID list in the lock file could mistakenly assume two distinct binaries exist.
- CONVENTION: no `SupportsShouldProcess`/`-WhatIf` guard despite mutating two tracked files inside the module source tree (`resources/dependencies.lock.json` at lines 61-69, and `third_party/quietcli-pty/*` at lines 43-45) that are presumably meant to be reviewed and committed by a human.
- DRY violation: the exact compiler argument list (`'cc','-target',$triple,'-std=c11','-O2','-s','-Wall','-Wextra','-Werror','-fstack-protector-strong','-D_FORTIFY_SOURCE=2','-fPIE','-static','-pie','-Wl,-z,relro,-z,now','-pthread','-lutil',...`) is typed out twice — once as the actual arguments passed at line 50, and again, by hand, inside the `Arguments` field recorded into `build.json` at line 55. If line 50's flags are ever changed without also updating line 58, the recorded provenance manifest silently drifts out of sync with what was actually compiled.
- Testability: no Pester test was found referencing `Build-PtyBridge` anywhere. Only the audit-only `artifacts/Run-IndependentPtyWorker.ps1` invokes it, which is an independent-worker harness, not a committed regression test. A full functional test (requiring a real cross-compile) is expensive, but there is no test at all — not even a cheap static check that the `build.json` `Arguments` field (line 58) matches the literal argument array actually passed to `Invoke-WorkspaceNative` (line 50).

## Verdict

Functionally careful (pinned/verified toolchain download, post-compile source-tamper check), but needs rework on two points: deduplicate the compile-argument list (line 50 vs. line 58) so the recorded manifest cannot drift from what was actually run, and add a minimal regression test — the total absence of test coverage for a script that rewrites a committed, security-relevant lock file is the single highest-priority fix.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Builds static musl bridges for both Linux libc families without installing software on the host.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Build-PtyBridge.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
