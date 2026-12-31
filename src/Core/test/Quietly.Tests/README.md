<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../../../icons/Quietly-midnight.svg" />
    <source media="(prefers-color-scheme: light)" srcset="../../../../icons/Quietly.svg" />
    <img src="../../../../icons/Quietly.svg" alt="Quietly logo" width="150px" />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly.Tests

Host-matrix assertions require Windows, Linux selection/results and performance prerequisites as a set, allowing reordered/additional dependencies while rejecting each removed prerequisite. Evidence properties include bracketed Unicode paths and owned hidden manifests. CI uploads only the prepared evidence tree with hidden files included. Mutation workers write a start receipt and a terminal receipt in finally; parents retain bounded output tails/process metadata and reject absent or unfinished receipts even after exit code zero. An abrupt-exit fixture verifies that boundary; this does not claim a native ARM64 rerun.

Private profiler-contract helpers parse literal PowerShell tool selections and check a restricted boolean condition against Core/profiling scope properties. They accept product profiling only for the Core scope with explicit profiling, and reject any profiler preparation in the Tooling job, which runs no profiled suite. The Tooling companion owns the actual cases. Generated variants and damaged workflow fixtures exercise the guard without preparing tools, starting collectors or executing arbitrary workflow code.

Release tests exercise a unique batch leader, remote sibling-tag revision rejection, dependency-ordered Core/Git validation and mock publication, and no-write previews. The leader qualifies/packages once, while PR validation remains independent. Legacy tags without annotations retain standalone releases.

## Test boundaries and local work branches

The Core SQLite cases exercise a persistent serialized writer, nonblocking startup preparation, immediate committed visibility, disabled/no-write policy and storage-failure separation in both hosts. Ten compiled cases include seeded Unicode/null/number rebinding properties, malformed parameter vectors, bounded statement ownership, disposal, independent writers and direct/wire policy parity. Twelve targeted source mutants cover writer reuse, queued preparation, initialization retry, shutdown cleanup, binding release, statement reset, cache bounds, start-policy mapping, per-file exclusion, path normalization, registration cleanup and store write coordination. A gated real-SQLite regression synchronizes on a queued writer rather than assuming an absence of activity after a sleep. Seed 186204 covers 24 normalized path pairs and malformed paths; seed 186205 varies 64 committed identities across two, three and four stores. These cases run through the existing Core matrix on Windows x64/ARM64 and Linux glibc/musl x64/ARM64; local x64 evidence does not qualify ARM. Select `-Case '*SQLite*'` for partial development evidence with the visible monitor.

Core mixes pure logic with real filesystem, Git, process and package integration. Local feature/fix commits and pushes do not require automatically running these companions. Every top-level case reports explicit TestKind/Dependencies and shows its classification in progress. The shared static check and runtime guard reject missing or malformed metadata before selection; there is no Unclassified fallback. Pure byte-count checks are independently selectable as `-Case 'unit byte-count*'`. Runner bootstrap/report I/O is separate from a pure case body. See [classification and concurrency](../../../../docs/README-test-classification-and-concurrency.md) for the complete boundary and reviewed parallelization candidates, and [the commit-suite and PSDrive review](../../../../docs/testing/commit-workspace.md) for actual temporary repository effects.

## GitHub execution policy and Docker smoke

`PrivateData.Quietly.TestExecution` in this companion's manifest declares Ordered defaults, Exclusive measurement barriers and one reviewed IsolatedProcess audit case. Core saves its resolved execution plan before cases run and batches adjacent eligible cases with a cap of two or the smaller caller budget. Each child owns configuration, SQLite and reports and receives one internal worker. `scripts/Test-TestCaseMetadata.ps1 -Plan` previews the complete plan without importing Core or executing a case. The same policy is consumed locally and in CI; Git/Vagrant fan-out still follows complete Core acceptance.

See [Hosted qualification](../../../../docs/README-qualification-github.md) for PR triggers, the four required Windows and four Linux environments, optional Preview hosts and qualification exclusions. See [local tests and reports](../../../../docs/README-qualification-local.md) for local launchers.

Only the actual `src/Core/test/Quietly.Tests` source directory enables
workspace helper discovery. A flat installed package beside a checkout uses its own Recall build
manifest and binary hashes, even when four parent directories contain `scripts/lib/Common.psm1`.
The Core case 'test source workspace resolves only the checkout module, never a source lookalike'
checks the workspace-location properties and malformed paths and kills the workspace-guard mutant.
`test/scripts/integration/entrypoints/WorkspacePackage.Tests.ps1` creates the hosted artifact layout
with throwing source-helper sentinels and requires rejection of the damaged packaged binary.

In a source checkout, the companion loads `scripts/lib/Common.psm1` into its own private module scope, including the CI process,
JSON, source-identity and project-discovery helpers. Test functions do not depend on a caller script
or workstation profile having loaded those functions.
`test/scripts/integration/lib/CompanionTestModuleHelpers.Tests.ps1` imports each companion test module
in a fresh `-NoProfile` process and checks the helper sources, the absence of warnings and of leaks.
Architecture assertions distinguish portable integrated hosting from a selected ReadyToRun RID slot,
using the actual host CLR and its build manifest. Isolated hosting still requires the native RID.
Source-free test packages retain their offline Recall tools and do not require workspace orchestration
scripts merely to import. Shared workspace suites still run from a prepared source checkout.

Performance bundles keep a checksummed partial manifest when collection rejects a link or fails to
read a report, so downstream rendering preserves the original gap. Linked agent-test fixtures remove
only their link after assertions; their target stays untouched. Unicode child fixtures initialize their
own UTF-8 output. The resource cleanup test holds its live lease in a separate process, matching Unix
cross-process file-sharing semantics.

The GitHub CI entry, its matrix, its image adapters and its JSON receipts are scripts: their tests live
under `test/scripts` (see [docs/scripts/Invoke-GitHubCi.md](../../../../docs/scripts/Invoke-GitHubCi.md)).

```powershell
./Core/test/Quietly.Tests/Invoke-GitHubCiSmoke.ps1 -Image '<existing-linux-x64-toolchain-image-ID>'
```

This smoke opens the shared local monitor and runs the GitHub entry in a real Docker container,
without pulling/building/publishing an image. It saves guest RID/runtime/PID and cleanup evidence.
It exercises the focused import suite; it does not qualify hosted Windows/ARM or registry permissions.

A test module independent of the engine. It depends on the Core module, never the reverse.

## Production instruction and skill examples

`./scripts/Invoke-WorkspaceCi.ps1 -Suite AgentInstructions -SkipBuild` runs the focused
monitored suite. It checks generated reference preservation/idempotence, malformed markers,
UTF-8/BOM handling, WhatIf, linked paths, installed-layout resources, document-set consistency (concise, self-contained, every command named, `SKILL.md` generated from `AGENTS.md`) and targeted reference
mutations. Eleven marked Core-only examples in `docs/agents/AGENTS.md` (4) and `docs/agents/examples.md` (7) execute against an owned
Git fixture and verify business objects, bounded JSON/YAML, gain reporting, memory/durable
Recall, replay and ZIP export/import. Core/All includes the same regression. This targeted
development evidence does not replace release qualification or a Gallery installation test.

## Persistent PowerShell benchmark

```powershell
# Objective: Compare normal-profile fresh processes, persistent sessions and retained results.
./Core/test/Quietly.Tests/Invoke-PersistentShellBenchmark.ps1

# Objective: Run a shorter validation before collecting a larger performance sample.
./Core/test/Quietly.Tests/Invoke-PersistentShellBenchmark.ps1 -Iterations 3 -CommandCounts '1,5,10'
```

The standalone launcher opens the existing read-only, resizing monitor and runs the coordinator
in the background. It saves terminal reports before the monitor closes. The printed monitor
command can reopen the report. Local runs require Windows; this script does not claim Linux
qualification. Reports, fixture repositories and configuration directories remain under the
shared temporary `tests/persistent-shell-*` root unless `-RunDirectory` selects a new directory.

Only the selected local **Core** module is imported. `New-QuietGitRepositoryFixture` is copied
into `PersistentShell.Support.ps1` from the Git test companion, with a local `Invoke-GitFixture`
preparation helper. Neither the Git business module nor the Git test companion is loaded.
Every native execution uses `quiet` with explicit callbacks. The fixture has a committed base,
one modified file and one Unicode untracked path. Dedicated byte-mode `-OnOutput` and `-OnComplete`
callbacks count NUL records and bytes and compute SHA-256 for `git status --porcelain=v1 -z`.
Assertions compare these against literal independently predicted fixture bytes, including
native exit status, complete source/analysis, stderr and exactly one finalization.

Each sample sets `QUIETLY_CONFIG_DIRECTORY` to its own temporary directory. The public
`New-QuietlyConfiguration` cmdlet creates the complete default YAML template. Only telemetry
database and recall storage destinations are changed to owned temporary paths; hosting remains
`Auto`, and tokenization and telemetry keep their defaults. User configuration is not edited.
Git configuration, hooks, signing, author identity and repository discovery are isolated.

For each sequence length, one warm-up triple is discarded. Retained repetitions alternate
the order of Fresh/Persistent/Retained. Fresh launches one normal-profile PowerShell per request;
Persistent sends sequential stdin requests to one process, waiting for each response before
sending the next; Retained executes Git once and repeatedly presents the same in-memory result.
The protocol accepts only the fixed `RUN` request, never executable input. PID, random session
token, request index, reference identity and cumulative native execution count are checked.
Each response generates the same bounded JSON representation policy. Detailed samples preserve
first/subsequent command times, import times, local round trips, output byte counts and observed
child working-set/private-memory snapshots.

`summary.json` contains raw samples, paired signed savings, reduction percentages, acceleration
ratios and count/min/median/nearest-rank-p95/max statistics. Existing statistics validation is
reused. Seed 73606 adds 96 generated contract cases, 864 damaged/missing-state cases and six
targeted assertion mutants, reported separately from the existing statistics campaign. A failed
or incomplete sample fails the run; there is no performance threshold. Use more repetitions
(for example `-Iterations 30`) before interpreting tail percentiles. The script does not rebuild,
install dependencies, change profiles, access the network or publish anything.

Elapsed time includes parent Quietly dispatch, child startup, normal profile, Core import,
sequential local pipe exchanges and shutdown. Configuration creation and fixture preparation
are outside the measurement. This does **not** measure Codex tool-call/model latency, PTY echo,
disk-cold caches, aggregate engine-process memory or a retained-memory guarantee. Retained-result
savings are a separate optimization because they avoid native executions. Keep raw observations
and host/source identity when comparing runs; temporary reports are not durable archives.

- `fixture/`: a C# byte producer and consumer whose volumes are known independently.
- `engine-tests/`: C# assertions on framing, limits, EOF, the ban on storing business objects, and SQLite concurrency.
- The 22 C# cases include bounded protocol paging, independent native drainage, safe telemetry projection, read-only installed resources, incremental text framing and exact aggregate query budgets.
- The PowerShell module checks counters, fragmented Unicode, NUL, stdin, 64 MiB of output, nested callbacks, errors, timeout, cancellation, PTY, contexts and formats.
- A business getter that throws proves that `-AsObject` does not walk the object to compute the measurements.
- The six Windows/Linux x64 and ARM64 publications are checked through their PE/ELF headers, compilation settings and manifests; this static check does not replace native execution in the ARM jobs.
- The two PSGallery nupkg files are prepared, then extracted into an isolated installation tree. A process without a profile loads Git and its Core dependency from those packages alone, starts the published engine and checks Git in a dedicated repository. This local check does not claim to download a version already published on PSGallery.
- The `audit/` harness provides blocking regressions; provenance rejects modified binaries and stale sources. Packaging is also checked with relative paths, then imported outside the sources.
- `tools/documentation/` is an explicit maintenance tool; it never runs during tests or normal builds.

From the workspace: `./scripts/Invoke-WorkspaceCi.ps1 -Suite Core`. The launcher builds the projects and opens the monitor. The saved reports hold every assertion and its result. The tests install no tool on the host and use their own SQLite database.

An empty suite, a crash or a missing prerequisite is never turned into a success.

## Fresh-session Core import cost

`Import.Tests.ps1` runs on Windows and Linux using the current host's exact `$PSHOME` executable. It is included in Core/All; the focused `Import` suite avoids unrelated functional tests and does not need a rebuild when matching binaries already exist:

```powershell
# Objective: Measure the local Core import with a visible monitor and saved reports.
./scripts/Invoke-WorkspaceCi.ps1 -Suite Import -SkipBuild

# Objective: Repeat inside the cached networkless CI images with host monitoring.
$debian = ./scripts/Get-CiImageForDevelopment.ps1 -RuntimeIdentifier linux-x64
$alpine = ./scripts/Get-CiImageForDevelopment.ps1 -RuntimeIdentifier linux-musl-x64
./scripts/Invoke-ContainerCi.ps1 -Suite Import -Platform debian -Image $debian.Image -ExpectedRuntimeIdentifier linux-x64
./scripts/Invoke-ContainerCi.ps1 -Suite Import -Platform alpine -Image $alpine.Image -ExpectedRuntimeIdentifier linux-musl-x64
```

Each run discards one warm-up pair and retains seven baseline/import pairs, alternating their order. Each arm starts a fresh process. Only the measurement children use `-NoProfile -NonInteractive`, deliberately isolating the module from user profiles; the launcher and monitor retain normal profiles. This is a fresh module/process measurement with warm filesystem caches, not disk-cold startup or an estimate of normal profile loading.

The probe measures the `Import-Module` interval, CPU, total managed allocations, managed heap delta, working-set delta and private-memory delta. Baseline performs no import. Reports preserve raw observations, signed paired differences and count/min/median/nearest-rank-p95/max for each metric. `InvocationElapsedMs` separately includes process startup/shutdown, probe JSON and parent Quietly dispatch/callback/telemetry overhead; it is not pure PowerShell startup. Memory deltas are noisy observations, not guaranteed retained memory. No monetary conversion or speed threshold is applied.

The probe rejects a preloaded Core/engine, checks the exact loaded path and `quiet` alias, and verifies that import leaves the engine and managed helper unstarted. It never calls `Get-QuietEngine`. The parent test uses its existing Core engine to launch probes; parent overhead is outside the measured import interval. The monitor and summary retain the actual host version, CLR, RID and source identity. Windows and Linux hosts with different PowerShell/CLR versions are separate observations, not a controlled OS comparison. ARM64 uses the same test but requires actual ARM64 execution to establish results.

`summary.json` contains `Suites[0].Statistics`, `Samples`, `Pairs` and `Validation` for the focused suite; full Core runs retain the same object under `Suites[].Performance`. Linux results are in the container report's `guest/summary.json`. The launcher prints each temporary report directory and its monitor reopening command. Statistics validation retains seed 73591, 64 generated finite-vector properties, 68 malformed/boundary inputs and four source-checked targeted mutants with individual outcomes. This small catalogue qualifies the new statistics, not exhaustive PowerShell mutation coverage or the existing product implementation.

The loader reads protocol JSON through asynchronous .NET file I/O and `System.Text.Json`, combines paths with `System.IO.Path`, and creates the exported alias through the public PowerShell session-state provider API. A fresh import must not autoload `Microsoft.PowerShell.Management` or `Microsoft.PowerShell.Utility`. Their first-use initialization belongs to the cost of the previous cmdlet-based loader and is explicitly isolated by the diagnostic controls below. No security setting is changed.

`ProtocolSpecification.Tests.ps1` checks all six protocol constants, inclusive frame bounds, missing/wrong JSON types and malformed UTF-8. It retains seed 73593, 66 valid properties, 143 malformed/boundary cases and six targeted validation/decoder mutants. Core/All and RealStatus execute this regression. It does not compile or start the engine.

## Real repositories with Core callbacks only

Create a UTF-8 JSON array of existing repository roots outside the checkout, then run from the monorepo root:

```powershell
# Objective: Verify plain git status on explicit real repositories with a visible monitor.
./scripts/Invoke-WorkspaceCi.ps1 -Suite RealStatus -SkipBuild -RepositoryConfig /absolute/path/repositories.json
```

For the local Windows setup, the configuration contains:

```json
[
  "C:/code/FrenchExDev/FrenchExDev_i2/LLVM/llvm-project",
  "C:/code/FrenchExDev/FrenchExDev_i2/VsCode/FrenchExDev/VsCodeInsider"
]
```

This opt-in suite requires those real repositories and is not implicitly added to CI or copied into Linux containers. The probe itself is portable when given local repository roots. Each repository gets a fresh profile-free process which imports only the explicit Core manifest. It checks an empty handler registry and absence of the Git companion before and after all commands.

The measured business call is `quiet -OnOutput { ... } -OnComplete { ... } git status`, with `-AsObject`, newline records and explicit working directory. Callbacks retain only per-stream line/UTF-8 counters and streaming SHA-256 digests. The independent shared CI runner brackets every sample with a reference `git status`; changing output fails the sample instead of becoming a product defect. Optional Git locks are disabled. No fixture, reset, cleanup, hooks or network operation is requested on a real repository.

The report separates Core import, first call with a cold engine, three calls reusing the engine, independent reference timing and callback timing. Native intervals are the engine's reported observations; wall-clock invocation intervals include Core dispatch and telemetry. Order and warm-cache effects limit performance comparisons. `-OnComplete` must run once, exit must be zero, both completeness flags must hold, and reference digests/counts must match. `Status.Aggregation.ps1` is also checked in Core/All using seed 73592, 65 generated Unicode properties, six boundary inputs and three targeted mutants.

`Import.DiagnosticProbe.ps1` compares fresh imports, same-process reimports, explicit preloading of PowerShell's Management/Utility modules and separate read/parse/dot-source controls. Controls run in independent processes and are not additive phases of one import. In particular, the source-only dot-source control uses a diagnostic module scope. `summary.json` retains all controls under `Suites[0].Diagnostics`, repository evidence under `Repositories`, and generator/mutation evidence under `Validation` and `ProtocolValidation`. Incremental evidence survives in `real-status.partial.json`. Security-product activity is not causally isolated by this test.

`SecondPass.Tests.ps1` verifies gain group paging and report cleanup, then compares the former PowerShell aggregation with C# in both engine modes. It also measures short-record and long-fragment framing with independent expected counts. `Gain.Baseline.ps1` is test-only. Timing scope, request counts and actual pipe bytes are retained in `Suites[].Performance`; see [the migration review](../../../../docs/README-powershell-csharp-boundaries.md).

`Framing.Tests.ps1` checks record framing through the public command. A property drawn from seed 20261229 writes the same generated Unicode lines with LF, CRLF and mixed endings: `-RecordDelimiter LF` must return the lines each time, and `CRLF` must match an independent split on the pair. Examples cover a last line without ending, a lone carriage return, the caller's size guard at a line ending, a record of 3 MB read whole without a guard as text and as bytes, fragmented writes and `-RecordByte` on text and byte streams. A fuzz of both options accepts only the documented values and requires the exact coded refusal for every other one. Every cut position between two blocks is covered by the C# cases, not here.

`LogFile.Tests.ps1` checks `-LogFile` through the public command. A property drawn from seed 20261230 writes generated Unicode lines with LF, CRLF and mixed endings, the last line of the mixed form without ending, under six framings: text chunks, `LF`, `CRLF`, `-RecordByte` on text, byte blocks and `-RecordByte` on bytes. The log must hold exactly the bytes the tool wrote, and in the first round the callbacks must receive what they receive without a log. Examples cover fragmented writes, both streams, a call that has a log and no callback, a second call that appends, a relative path under another working directory, the stop after a failed analysis, a reusable script run from another location and a handler whose business calls alone are logged. Each destination that cannot be used must give its coded refusal before the tool runs. A write that fails during the call is covered by the C# cases, which replace the open file by a failing stream.

`Redaction.Tests.ps1` checks `-Redact` through the public command, on a fixture that flushes one to seven bytes at a time so native blocks cut the values. A canary registered on the command line must be absent from every record, the log, `$runtime.ArgvString`, the diagnostics, the JSON and YAML deliveries and raw byte blocks, and the counts of `Redaction` are exact. A property drawn from seed 20261229 mixes values and plain text over separate alphabets, one value the start of another: an independent regular expression over the whole text must give what the callbacks and the log received, in lines and in unframed bytes, with the count of each label. The same lines ended by LF, CRLF or both give the same records and counts, and a value of two lines is masked in both spellings. Examples cover a value registered on a later record, a callback that throws, emits or registers a refused value, each coded refusal of the option, a reusable script and a handler whose inner calls are masked before it reads them, with a failure of the handler that quotes a value. A second handler serves a plan with a `Redact` of its own: its callback runs after the caller's, its probe prints a value, the masked version serves that call and is probed again, and without a `-Redact` of the caller only the plan's call is redacted. A capture taken with `-Recall`, `-SaveRecall` and `-Zip` under the redaction is searched for the canary in its memory events, its manifest, its journal, an exported copy and the imported ZIP; its events must be the redacted records, its manifest a version 5 that states `Redacted` and the markers counted, and its replay must read the same records. Every cut position, the overlap of values and the limits are covered by the C# cases.

`RedactionHosts.Tests.ps1` repeats the canary where the host or the transport changes what carries the output. In `InProcess` and in `Process` hosting, with a telemetry database of its own each, a redacted call, a call whose callback quotes the value in its failure and a JSON delivery must show markers only. The engine is then stopped and every file of the database is searched for the value as UTF-8 and as UTF-16; the context of the calls is searched the same way and must be found, so the search is known to see what the database stores. A second case, named `PTY` so that a host without a terminal excludes it, runs the fixture once over a pseudo-terminal: the records, the log and the command line hold markers and no value. Its value is ASCII and shorter than a terminal line; a value the terminal layer breaks is a documented limit that no case covers.

The dashboard of a redacted call is checked by the C# cases, on what is drawn. `UiRendererCases.cs` requires that a redacted renderer draws no frame before it receives the masks, none at all when it never does, and then masks its heading, its lanes and their keys with the values registered so far, a line committed earlier included; a Watch renderer must mask its command line with the running cycle and keep a completed frame as its own cycle masked it. `NativeCmdletCases.cs` runs a `-UI -Redact` call whose callback is slow on purpose, on a live Spectre console and on a plain one written to a buffer: the buffer must hold the heading with its marker and never the directory name, and nothing of the heading when the callback fails on the command line. `WatchCmdletCases.cs` requires the same of the Watch heading.

`HandlerOptions.Tests.ps1` checks the table [Caller options on a handler-served call](../../../../docs/README-streaming.md#caller-options-on-a-handler-served-call) through the public command, with a handler that passes on only the options the test names. Core must apply the context, the listeners, the collected events and the JSON delivery to the caller's call, and hand the executable, the environment and the working directory to the handler's call. Under `-NoBudget` the handler and its call must read `$runtime.NoBudget` as true, a JSON or YAML delivery of 601 items with one text of 3000 characters must hand all of it over where the default one cuts it, `ConvertTo-QuietJson -NoBudget` must do the same on the kept result, and the switch with `-MaxItems` or `-MaxOutputBytes` must be refused with `NoBudgetConflict`. A timeout, a drain timeout, a record limit, a stream mode, success exit codes, input and framing must reach that call only when the handler passes them on. A caller callback must take the direct path without asking the handler, `-Recall` and `-SaveRecall` must succeed with an empty incomplete capture, and `-Script` must be refused with its code. A row of the table that this case contradicts is a defect.
`OutputHandlers.Tests.ps1` checks [Decode output before it is read](../../../../docs/README-streaming.md#decode-output-before-it-is-read) through the public commands, on a fixture that writes a name percent-encoded. Two registered output handlers must run in order, the second reading what the first produced and the record of the tool. Under `-Redact` the decoded name must be masked before the second handler, the callback, the log of `-LogFile`, the capture of `-Recall` and a JSON delivery read it, and counted once. A capture of raw output must keep what the tool wrote and its replay must run no handler; an unframed call must read the blocks of the tool; the call that a registered handler makes must go through the same output handlers; and a handler that throws must fail the call with `OutputHandlerFailed` and its name, after the records before it reached the log.

The C# cases cover the same contract below the public command. `RuntimeOutputHandlerCases.cs` drives a runtime: the pipeline of three handlers on two streams, with `Original` and the state of each handler, the mask applied to what a handler returns for text and byte records, and every failure, whose message is withheld under a redaction. `NativeCmdletCases.cs` covers registration and its refusals, selection by binary and by `Match` on a direct call and on the call of a handler, the companion runner that a direct call must not keep, and the version policy: one probe per binary, read as the tool wrote it, a refused version, a failed probe, and a handler and an output handler of one name that keep separate versions.

`Performance.Tests.ps1` `Measure-QuietEventEmission` (case `business events measure Emit with listeners and explicit collection`) times 512 `Emit('Sample', …)` calls inside `-OnComplete`. The payloads are allocated before the call. It runs a grid of 0, 1 and 4 counting listeners × `-CollectEvents` off and on, with one warm-up and three iterations in a Fisher–Yates order drawn from seed 73601. The oracles are:

- every call succeeds;
- every listener receives every event, in emission order;
- events are retained only when collection is explicitly requested, and in order.

Samples go to `Suites[].Performance` as `EventEmission {Listeners, CollectEvents, Events, EmitMs, InvocationMs}`. The case uses Core only: the Git companion is never loaded. The listeners only count, so real listeners add their own cost. The case is `Exclusive` so that other campaigns do not overlap its timings.

`Performance.Tests.ps1` `Measure-QuietRedaction` (case `redaction measures ten thousand lines and 64 MiB of bytes with 0, 1 and 256 values`) times two workloads without `-Redact` and with 0, 1 and 256 values registered on the command line. The first reads 10 000 generated lines that the fixture copies, where every hundredth line holds one value. The second reads 64 MiB of the fixture's own bytes, which hold no value, so it times the scan alone. After one discarded warm-up, each configuration is sampled once. The oracles are:

- every call succeeds and reads every line or every byte;
- a call that registers at least one value replaces exactly the hundred planted ones, and the byte workload replaces none.

Samples go to `Suites[].Performance` as `Redaction {Workload, Redact, Values, Records, InputBytes, Replacements, ElapsedMs, NativeMs, CallbackMs, EngineMode}`. They include the start of the fixture and the dispatch of the callbacks. The case sets no threshold and supports no speed claim: it compares configurations on the machine that ran it. It is `Exclusive` for the same reason as the event measurement.

`Profiler.Target.ps1` profiles four Core-only workloads one at a time after the collectors attach, through `Profiler.Workload.ps1`:

| Workload | Iterations | What runs |
| --- | ---: | --- |
| GitTransport | 8 | bulk porcelain-v2 bytes |
| Framing | 8 | 128 × 16 KiB blocks of 64-byte NUL records, checked against an exact record count |
| Metadata | 4 | `quiet git --version` calls and 16 `Get-QuietEngine` queries |
| Events | 4 | 256 events with 0 listeners, 1 listener with collection, and 4 listeners |

Each workload writes `powershell.<Workload>.speedscope.json` and its own line rows, and records its instrumented iteration times under `powershell-lines.json` `Workloads`. Import and the first call are listed under `NotProfiled`, because they happen before the collectors attach.

`Control.Tests.ps1` verifies an exact 1 MiB + 7 byte duplex copy in both hosting modes, rejected controls followed by a usable session, input/identity bounds, and direct-versus-JSON request accounting. It also checks callback-driven termination with boundary exit codes, repeated stop requests, natural exit and final callback execution. Its timing samples compare identical 1 MiB stdin/hash workloads through local JSON or typed controls. Startup, hashing and drainage are included; actual pipe traffic is zero for both local samples.

`InputBackpressureCases.cs` uses a controlled input sink with no native stdout. Once the full queue becomes writable, the next event poll must complete immediately instead of waiting for unrelated output. This assertion uses explicit synchronization rather than a timing speed threshold. Both possible channel waits are canceled and observed before the normal bounded poll finishes.

## Native PTY regressions

The standalone C harness in native-tests/ includes the bridge source and checks dimensions, PATH lookup without implicit current-directory entries or shell fallback, inherited descriptors above a lowered limit, pre-session signal forwarding, private process-group descendants, real controlling-terminal setup, idle-input shutdown and failed-startup child reaping. Assertions remain enabled in optimized builds. The launcher also verifies static PIE, RELRO, immediate binding and a non-executable stack in all four shipped ELF resources.

From the monorepo root on Windows, run:

```powershell
# Objective: Run native PTY regressions with the pinned compiler and a visible monitor.
./Core/test/Quietly.Tests/native-tests/Invoke-PtyTests.ps1
```

The pinned Zig compiler and the default local Linux x64 image must already exist. Use -Image to select another prepared image. No tools are installed and no image is pulled. Reports, compiler diagnostics and individual assertions are saved under artifacts/pty-tests/. The launcher prints the command to reopen the monitor. This dedicated harness is separate from Invoke-WorkspaceCi; it does not establish native ARM64 qualification.

### Targeted mutation campaign

Run ./Core/test/Quietly.Tests/native-tests/Invoke-PtyMutation.ps1 from the monorepo root on Windows. It uses the same pinned Zig compiler, existing image and visible monitor as the native unit launcher. On Linux CI, use -CompilerPath gcc -Headless with an already available compiler. CI tools execute directly through System.Diagnostics.Process; no Quietly engine is loaded.

GitHub CI excludes this native TTY/PTY campaign and uses `-SkipTty` for the Core, Recall and Git terminal scenarios. Local test defaults still include terminal scenarios; the standalone native campaign remains available for Debian/glibc and Alpine/musl on x64/ARM64. An unmodified baseline must pass all 43 assertions before 31 explicit single-site mutations are evaluated. The score covers this catalogue only; no exhaustive operator or line coverage is claimed. Survivors, compile failures, timeouts, infrastructure failures and stale mutation anchors fail the job; only assertion failures or fixture crashes count as killed mutants. Invalid and timed-out mutants remain separate from the score denominator.

Artifacts under artifacts/pty-mutation/ retain the catalogue, source/test SHA-256, compiler identity, mutated sources, compiler diagnostics, bounded test diagnostics, per-mutant outcomes, ELF checks and final summary. Local campaign reports retain failures. No remote workflow is dispatched by the local launcher.

Manual native campaigns use Invoke-ContainerCi.ps1 -Suite Mutation and the content-addressed native CI images. GCC and libc development headers are part of those images. ExpectedRuntimeIdentifier rejects the wrong guest before compilation. Windows x64/ARM64 validates the separate C# ConPTY implementation; this POSIX C bridge is tested on its four Linux targets.

### Properties and coverage-guided fuzzing

The baseline includes six property groups: every allowed dimension with leading zeros, 25,000 generated dimension strings, 25,000 generated control inputs plus boundaries, 256 fragmented real-PTY requests, all five truncated-frame disconnects with owned-child reaping, and 32 generated descriptor sets above a lowered limit. Seed 633419 and failing input files are retained. Signal/group invariants also have the existing exhaustive pre/post-session assertions.

Full native qualification supplies -RequireFuzz. The original source is exercised by Clang/libFuzzer for 20,000 executions with AddressSanitizer and UndefinedBehaviorSanitizer, seed 633419 and a 4096-byte input limit. The target covers pure dimension and resize decoding; process creation and descriptor behavior remain in mandatory isolated property tests. Compiler identity, corpus, execution count, bounded diagnostics and crash reproducers are saved. Use -FuzzRuns for a larger manual budget.

A prepared native image can set QUIETLY_PTY_LLVM_RESOURCE_DIR to runtimes built from a local LLVM checkout. The directory must contain build.json with a successful build, exact source revision, matching guest RID and SHA-256 entries for libFuzzer, ASan, ASan C++, ASan static and standalone UBSan archives. Missing or mismatched artifacts fail before compilation. The fuzz report records the source revision and verified archives separately from the bootstrap compiler version. This explicit image mode does not change the default workflow images or require the Quietly product to be built.

Assert-PtyQualification.ps1 requires all phases; all harnesses are required when claiming full native qualification. GitHub CI does not claim that scope. The standalone Windows/Zig mutation launcher does not request libFuzzer; use Invoke-ContainerCi.ps1 -Suite Mutation with a prepared native image for full qualification. GCC, Clang and sanitizer runtimes are installed only in the test images.

### No product bootstrap dependency

Build/test scripts use Ci.Process.ps1, an ordinary PowerShell/System.Diagnostics tool runner. They neither call pump/quiet nor import Core. C source and its test headers can therefore be compiled and qualified before the .NET engine exists. GitHub CI builds/tests Core and Git without running native qualification, then checks the revision-bound publication gate.

Native staging is deliberately source-only: no Core/Git module manifest, .NET project, engine assembly or built fixture is copied. Probe-Independent.ps1 rejects such files and shadows pump/quiet with failing traps. The standalone native runner requires its zero-product/zero-AI-call receipt and confirms the actual container exit code before trusting any success report. GitHub Windows and Linux builds have no native-test prerequisite.

On musl, the LLVM 22.1.3 RSS-monitor allocation was observed leaking 56 bytes at shutdown. The paired reproducer keeps the same binary, execution budget and cgroup limit; only rss_limit_mb changes. CI uses the container's 1 GiB memory limit instead of that monitor on musl, and fails if the cgroup bound is missing. ASan, UBSan and LeakSanitizer remain enabled (-detect_leaks=1); there is no leak suppression. Allocation size is additionally limited to 512 MiB. This is a tool-runtime workaround, not a claim of an upstream fix.

The byte-write regressions inject zero progress, permanent errors, short writes and repeated EINTR without changing production code. A fixed set of 1,000 binary-payload schedules checks exact byte preservation. Three corresponding single-site mutants must be detected. Together with the process and stream regressions, qualification requires 43 assertions and 31 mutants.

The four stream regressions use an independent raw-terminal producer and compare a 1 MiB + 137 byte binary payload incrementally. They verify exact delivery to a slow consumer, resize acknowledgements while output is backpressured, killing/reaping after the output consumer disconnects even when the command ignores SIGHUP, and signal exit status with an intact output prefix. Synchronization uses pipe writability rather than assuming that queued bytes equal nominal pipe capacity. Fixture deadlines bound hangs and cleanup kills the owned command before waiting for the bridge. These assertions qualify correctness under backpressure; they are not a throughput benchmark.

On glibc x64 with Clang 14, the standalone fuzz executable is explicitly linked non-PIE to avoid reproduced ASan startup crashes under high-entropy address randomization. A controlled 32-start comparison also reproduced crashes in an empty ASan PIE program, while the empty non-PIE control passed every start. The layout is checked in the compiled ELF and recorded in the fuzz report. ASan, UBSan and LeakSanitizer remain enabled; no automatic retry or sanitizer suppression is used. This affects no shipped transport binary: all four bridges still require static PIE, RELRO, immediate binding and a non-executable stack. See [LLVM issue 81470](https://github.com/llvm/llvm-project/issues/81470) for the related runtime symptom.

## Mandatory portable integration

Core/All now requires the same fresh-import measurements, ten import diagnostic controls, and eight owned Git states provided by the focused `-Suite Integration`. Each fixture checks plain human status against the independent CI runner, then byte and NUL-text callbacks against literal porcelain expectations at two block sizes. The child imports Core only and rejects a loaded Git companion or nonempty registry. `scripts/Assert-CoreIntegrationEvidence.ps1` blocks missing/incomplete receipts. Fixtures and partial/final reports are kept below the actual run directory and uploaded by the existing Windows/Linux matrices. No local LLVM or VS Code checkout is required in CI. See [PERFORMANCES.md](../../src/Quietly/PERFORMANCES.md) for comparisons, scenarios, seeds and bounds.

## ReadyToRun qualification

The Core case `ReadyToRun routes each RID and CLR to its precompiled slot or the portable fallback` checks all 64 build-target subsets of the module's CLR/RID routing, malformed and mismatched manifests, two routing mutants, and that the built portable fallback holds no precompiled image. These assertions do not imply that every platform executed locally. How `Build-Workspace.ps1` composes the publications is tested under `test/scripts`; a package with all twelve R2R publications is required by the packaging job of `publish-psgallery.yml` (`New-QuietGalleryPackage.ps1 -RequireReadyToRun`).

GitHub matrix rows build Release ReadyToRun for their tested RID. The Windows x64 packaging runner builds the net11.0 engine for all six RIDs and requires them before compression. Probe-GalleryInstall.ps1 independently checks the installed module's actual runtime/build RID against its selected slots. `test/scripts/integration/entrypoints/GalleryPackaging.Tests.ps1` runs this probe on prepared Core and Git packages. The separate manual A/B benchmark remains informational.

## Automation requirements as code

The automation contracts (container runtime discovery, ShouldProcess classification, workflow documentation, the check registry, resource restoration and the commit pipeline) test `./scripts`, not Core: their Pester tests live under [test/scripts](../../../../test/scripts). See [the commit-suite review](../../../../docs/testing/commit-workspace.md).

# Qualification scope

Core product qualification requires only Core. The scaffolding case generates a scripted git-status companion and checks clean/untracked Unicode observations without the real Git module. Repository commit and source-check assertions, and the full-distribution architecture, Gallery installation and packaged Recall checks, are Pester tests under `test/scripts`. Build-Workspace -Suite Core compiles only Core and its own tests; Test-CoreIndependence verifies a source copy with Git absent.

The compiled configuration/delivery mutation harness separates offline restore from compilation.
Restore uses only the existing global package cache and an empty explicit local feed; build uses
`--no-restore`. The net11-only mutant preparation keeps its existing audit-feed exception while
ordinary workspace builds retain vulnerability auditing. Each mutant saves bounded restore/build
diagnostics and process metadata. A failed restore, compilation or deadline is recorded as
`InfrastructureFailure` and stops the campaign; it never counts as a killed mutant.

The run-profile tooling is tested under `test/scripts` like every other script, and mutated by PSMutant:
see [Run profiles](../../../../docs/README-run-profiles.md#tests-and-mutation-testing). Cold-start and console
probes resolve Core from the grouped source path.
