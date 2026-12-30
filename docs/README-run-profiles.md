# Run profiles

Profiles use the data-only `.profile.psd1` extension. To reuse a legacy literal `.profile.ps1`
file, rename it to `.profile.psd1` without changing its contents; the old extension is no
longer discovered. Executable `.ps1` files under scripts follow the Verb-Noun entry-point convention.

A **run profile** is a named, data-only file that binds a script to default arguments, so that a measurement
campaign (for example "100 cold-start pairs" or "1000 cold-start pairs") is started with one short, reproducible
command instead of a long argument list.

Historical results for their recorded revisions are retained in [the qualification audit](audits/2026-11-08-run-profile-qualification.md), with the
[earlier campaigns](audits/2026-11-07-run-profiles.md) retained separately.

## Launch commands

Run from the repository root in PowerShell Core 7.7+ with its normal profile.

| Goal | Command |
| --- | --- |
| List profiles | `./scripts/Invoke-RunProfile.ps1 -List` |
| Run 100 pairs | `./scripts/Invoke-RunProfile.ps1 coldstart-100 -Arguments @{ CandidateModule = '<candidate.psd1>' }` |
| Preview a profile | `./scripts/Invoke-RunProfile.ps1 coldstart-100 -WhatIf -Arguments @{ CandidateModule = '<candidate.psd1>' }` |
| Create a profile | `./scripts/New-RunProfile.ps1 -Name coldstart-500 -Script Measure-ColdStart.ps1 -Parameters @{ Runs = 500; Warmup = 5 }` |
| Tooling tests | `./scripts/Invoke-ScriptsTests.ps1 -Kind All -Path unit/lib/RunProfileStore.Tests.ps1,integration/entrypoints/RunProfileEntryPoints.Tests.ps1` |
| Tooling mutation | `./scripts/Invoke-ScriptsMutation.ps1 -Target RunProfileStore,RunStatistics,RunToolCache` |

The tooling is tested like every other script: see [Tests and mutation testing](#tests-and-mutation-testing). A `-Path` or `-Target` selection is partial evidence.

## Profile file format

`scripts/RunProfiles/<name>.profile.psd1` holds exactly one hashtable literal:

```powershell
@{
    SchemaVersion = 1
    Name          = 'coldstart-100'
    Description   = 'Cold start A/B: 100 interleaved pairs, 95% bootstrap interval'
    Script        = 'Measure-ColdStart.ps1'
    Parameters    = @{
        BootstrapResamples = 2000
        Confidence         = 0.95
        MaxFailedPairs     = 5
        Runs               = 100
        Seed               = 20261107
        Warmup             = 5
    }
}
```

Rules, enforced by `Assert-RunProfile` and `Read-RunProfile`:

- **Data only.** The file is parsed with `[scriptblock]::Create(text).CheckRestrictedLanguage(...)` with no allowed
  commands and only `true`/`false`/`null` as variables, so a profile can never execute code. A file containing a
  command, a variable or a subexpression is rejected before anything runs.
- **Value types.** Strings, integers, longs, doubles, booleans and flat arrays of them. `NaN`, infinities and nested arrays are refused.
  Doubles keep their type when rendered (`0.95`, and `1.0` rather than `1`).
- **Names.** `^[a-z0-9][a-z0-9-]{0,63}\z` (`\z`, not `$`, which would accept a trailing newline). The file name
  must match the `Name` field.
- **Target script.** `^[A-Za-z0-9][A-Za-z0-9._-]*\.ps1\z`, resolved inside the script directory only (no path
  separators).
- **Deterministic rendering.** Parameters are sorted (case-sensitive), UTF-8 without BOM, LF line endings, so the
  same profile always produces byte-identical files.
- **Unknown keys are errors**, at every level, with a coded message.

## Scripts

| Script | Role |
|---|---|
| `scripts/New-RunProfile.ps1` | Validates and writes a profile. Refuses to overwrite without `-Force`. Checks that every key is a real parameter of the target script (`Get-Command -Name <path> -CommandType ExternalScript`). Supports `-WhatIf`. |
| `scripts/Invoke-RunProfile.ps1` | `-List` shows names, targets and parameter counts. `-Name` loads a profile, merges `-Arguments` over the profile parameters (caller wins), validates the keys against the target and runs it. `-WhatIf` stops before the run. |
| `scripts/Measure-ColdStart.ps1` | Cold-start A/B benchmark that profiles use. Interleaved, randomised pairs; each child process runs through `quiet -AsObject -OnOutput {...} -OnComplete {...}`; a failed pair is discarded, never retried; two result tables (distribution, paired confidence interval and verdict). |
| `scripts/Initialize-Profilers.ps1` | Downloads and verifies pinned Profiler 4.3.0 and dotnet-trace 10.0.750501 into the explicit `-OutputDirectory`. `-Offline` verifies/extracts cached archives and fails on a cache miss. No global installation. |

`LogLevel` and `LogPath` given to `Invoke-RunProfile.ps1` are forwarded to the target only when the target declares
them and the caller or profile did not set them explicitly.

## Library modules (`scripts/lib`)

Each module has one responsibility and a documented, exported surface; dependencies point from scripts to modules
and never between unrelated modules.

| Module | Responsibility |
|---|---|
| `RunLog.psm1` | Leveled logger (`Trace`, `Debug`, `Info`, `Warn`, `Error`, `Off`) with pluggable sinks (console on stderr, append-only file, in-memory) and **counters**: `log.<level>` for every emitted line, `log.suppressed` for filtered lines, `Time(name, body)` producing `name.count/.ok/.failed/.ms`, child loggers sharing the parent's counters, sorted `Snapshot()`. A failing sink is counted (`log.sinkfailed`), never fatal. |
| `RunFormat.psm1` | Compact durations (`12ms`, `1s`, `1m30s`, `2h5m`, `-` when unknown), Unicode box-drawing tables (equal-width lines, widest column shrinks first, `…` truncation, right-aligned numbers), counter tables, safe PowerShell string literals (control characters rejected, typographic quotes doubled). |
| `RunEncoding.psm1` | The single text-encoding policy. **Files are a fixed contract**: UTF-8 without BOM, LF line endings (CRLF and lone CR are normalized on write), strict decoding on read, strict encoding on write (lone surrogates and malformed bytes are errors, never replacement characters). **The console boundary is a parameter**: `Resolve-RunConsoleEncoding` / `Set-RunConsoleEncoding` accept `utf-8` (default) or `oem`. Every file read, write and append of the tooling goes through it. |
| `RunStatistics.psm1` | Quantiles with linear interpolation, summaries (N, Min, Q1, Median, Q3, Max), seeded percentile bootstrap of the median of paired differences, and the verdict. |
| `RunProfileStore.psm1` | Profile names, paths, validation, restricted-language reading, deterministic rendering, writing, argument merging, target resolution and target parameter checks. |
| `RunProfiler.psm1` | Locates the pinned PSProfiler (explicit path, then `QUIETLY_PROFILER_MODULE`, then the cache; version must be 4.3.0) and exports the top-50 self-duration lines and functions of a traced script block as `<Label>.profile.json`. |
| `RunColdStart.psm1` | Validates exactly three finite, nonnegative invariant-culture measurement fields before the benchmark admits a sample. Duplicate result markers are rejected by the benchmark callbacks. |
| `RunToolCache.psm1` | Owns the pinned package catalogue, digest checks before writes/extraction, offline cache behavior and tool receipt. Its byte-provider boundary allows network-free tests of downloads. |

## Encoding

| Boundary | Setting | Why |
|---|---|---|
| Files on disk (profiles, logs, JSON reports) | Fixed: UTF-8, no BOM, LF, strict | Repository rule, and byte-identical rendering depends on it. Not configurable. |
| Console of a child process | UTF-8 (`Initialize-CiConsoleEncoding`); `oem` only to reproduce a failure | `quiet` decodes the child's output as strict UTF-8. A child printing the box-drawing tables in the OEM code page makes `quiet` fail with `DecodeOrFramingFailed`. Choosing `oem` is allowed so that the failure can be reproduced and diagnosed. |

Use the shared launcher: its process helper explicitly decodes both streams as UTF-8, and the read-only monitor consumes existing status/report files. An explicit OEM probe is a diagnostic failure reproducer, not the normal test setup.

## Statistics: how noise is eliminated

- Baseline and candidate runs are **interleaved in random order** (seeded), so slow drift of the machine hits both
  members of a pair alike.
- For each pair the difference `candidate - baseline` is computed. The **median of the differences** is estimated
  with a **seeded percentile bootstrap** (resampling pairs with replacement); the interval is two-sided at the
  profile's `Confidence` (0.95 for 100 pairs, 0.99 for 1000 pairs).
- Verdict: `faster` only if the whole interval is below 0, `slower` only if it is above 0, otherwise
  `inconclusive`. Below **20 pairs** the verdict is `too-few-pairs`: with 3 pairs an A/A run once produced a
  spurious "slower", which is why the guard exists.
- Failed pairs are discarded and counted, up to `MaxFailedPairs`; the run fails beyond that.
- An A/A run (the same module twice) is the control for the method itself: the interval must contain 0 in about
  `Confidence` of the campaigns. Run it before believing an A/B result.

## PSProfiler

`-Profiler` on `Invoke-RunProfile.ps1`, or `-ProfileImport` on `Measure-ColdStart.ps1`, runs one **extra** profiled
child per variant. It is not part of the timed samples. The reports are JSON files in the profile output directory
(`%TEMP%\Quietly-coldstart-profiles\import-baseline.profile.json`, `import-same.profile.json`).
PSProfiler traces PowerShell only: C# time is invisible to it and appears as the cost of the calling line.

## Tests and mutation testing

The tooling is a set of `scripts/` modules and entry points, tested by Pester under [`test/scripts`](../test/scripts/README.md) and run by [Invoke-ScriptsTests.ps1](scripts/Invoke-ScriptsTests.md):

- **Unit:** `unit/lib/RunProfileStore`, `RunStatistics`, `RunFormat`, `RunEncoding`, `RunLog`, `RunColdStart`, `RunProfiler`, `RunToolCache`, `Measure-ColdStart`, `Show-ColdStartReport` and `Show-ColdStartMatrixReport`. Examples include exact quantiles, verdict boundaries, duration units, truncation and schema violations. Properties cover profile names, render-then-load identity, monotone and bounded quantiles, and one width for every table line. Malformed profile files and code injection attempts are rejected and never executed. The profiler and the tool cache are tested with pinned-version checks, missing traces, tampered packages, missing entry points and download retries.
- **Integration:** `integration/entrypoints/RunProfileEntryPoints.Tests.ps1` runs `New-RunProfile.ps1`, `Invoke-RunProfile.ps1` and `Initialize-Profilers.ps1` in child processes: create, run, `-WhatIf`, `-List`, the `LogLevel` forwarding rule and every rejection. `integration/entrypoints/Measure-ColdStart.Tests.ps1` measures fresh real processes and writes an A/A report of three pairs; this smoke test does not estimate the false-positive rate of the verdict. `integration/lib/RunEncoding.Tests.ps1` checks, through `quiet`, that a UTF-8 child succeeds and an OEM child fails with `DecodeOrFramingFailed`.

[Invoke-ScriptsMutation.ps1](scripts/Invoke-ScriptsMutation.md) runs PSMutant on each of these modules, as on every module of `test/scripts/psmutant.config.json`: every module must score 100 % with no survivor. The [tooling workflow](ci/github/script-tooling-ci.md) runs both campaigns on GitHub. These tests qualify the tooling on their executed host only; they do not replace Core profiling on ten environments.

## ReadyToRun baseline, IL candidate and A/B

Use [New-IlCandidate](scripts/New-IlCandidate.md) to create a separate IL copy of the default ReadyToRun build, then [Invoke-ColdStartGate](scripts/Invoke-ColdStartGate.md) for the cached/fresh A/A control and paired A/B. The gate refuses an unstable noise floor. A missing/stale control is remeasured explicitly by the gate; failed samples are counted, never retried.

The [ReadyToRun walkthrough](README-readytorun_profiling.md) owns the complete local commands, report paths and manual GitHub procedure. The manual workflow compares an IL candidate with the R2R baseline of the same revision; it is informational, separate from mandatory Core profiling and never a develop qualification dependency. Ordinary CI builds precompile only their tested RID; release packaging prepares all required RID/CLR slots.

## Known gaps

- The false-positive rate of the verdict at 100 and 1000 pairs has not been measured with an A/A campaign yet.
- A ReadyToRun improvement requires an actual source-bound A/A–A/B report; workflow configuration or synthetic smoke tests cannot establish it.
- PSMutant's 14 operators are not exhaustive fault coverage, and mutants on lines that the unit tests never run are
  not scored. Actual HTTP connectivity is outside the offline tests.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
