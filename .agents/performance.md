---
kind: facet
scopes: **
facets: performance, qualification
---
# Performance evidence

Definitions and measured scope: [PERFORMANCES.md](../src/Core/src/Quietly/PERFORMANCES.md). Tooling: [run profiles](../docs/README-run-profiles.md).

## Mandatory Core evidence

Core and All run:

- fresh-session import measurements;
- ten diagnostic controls;
- eight owned, Core-only porcelain-v2 Git fixture states.

No Git business companion is loaded by these subjects.

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -Suite Integration -SkipBuild -Profiler   # focused development scope
```

## Profiling in CI

- The shared `ci.yml` prepares the checksum-pinned Profiler and dotnet-trace of `scripts/lib/RunToolCache.psm1` in a private runner cache. Linux stages them into the networkless guest.
- PowerShell line data and CLR traces are collected separately from ordinary benchmark samples.
- Isolated hosting requires both owned target PIDs.
- Each Core matrix job builds integrity-checked evidence and HTML, Markdown and JSON reports, and uploads them with `if: always()`.
- Core profiling is the `collect_performance` input of `ci.yml`, `true` by default. A workflow that calls `ci.yml` passes it explicitly:
  - `publish-psgallery.yml` passes `true`;
  - `companions-ci.yml` passes the value of the plan, which is `true` for a companion that has a suite with `core_evidence: true` in `build/companions.yaml`.
- The `performance-results` job verifies and downloads all eight production Windows and Linux bundles (ten with an explicitly selected Preview). It publishes a standalone combined HTML with profiling details, plus Markdown, JSON and checksums.
- Qualification and reused All receipts require its success. Absent, failed or skipped profiling cannot qualify Core evidence.

## Evidence gaps

Missing jobs, failed functional checks, absent profiles and modified trace files are explicit evidence gaps.

- Frame-name counts are not CPU percentages.
- Preserve raw and converted traces, source identities, seeds, partial failures and tool receipts in the CI artifacts.

## ReadyToRun

- `publish-psgallery.yml` requires the ReadyToRun distributions of every RID before it packages: see [publication](publication.md).
- The separate `quietly-readytorun.yml` A/B benchmark is informational when manually dispatched. It requires complete evidence when a PR selects it. It stays outside develop qualification.
- `Test-SdkReadiness.ps1` reports whether ReadyToRun is publishable for every target, without building: see [dotnet](dotnet.md).

## Claims

- Never present three A/A smoke pairs as a false-positive calibration or as a ReadyToRun speedup.
- A file size is not a runtime-cost measurement.
- State what was measured, on which host, with which hosting mode and which revision.

```text
wrong: "InProcess is faster"
right: "import, fresh session, Windows x64, PowerShell GA, InProcess vs Process, <n> samples each, revision <sha>: median <a> ms vs <b> ms"
```

## Hot paths to protect

The direct read path, `-AsObject` and native output. Their rules are in [engine](engine.md): no serialization of business objects, no enumeration of business `Data`, no capture of native output.
