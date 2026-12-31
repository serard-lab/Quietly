<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../../../icons/Quietly-pillars-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="../../../../icons/Quietly-pillars-light.webp" />
    <img src="../../../../icons/Quietly-pillars-light.webp" alt="Quietly logo" />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly Core

**The `Quietly` PowerShell module provides Core, the foundation of the Quietly ecosystem.** It provides the PowerShell entry point `quiet`, the C# process engine, streaming callbacks, typed execution results and bounded deliveries. Use it directly to turn native output into business data, or as the dependency of a companion module that supplies reusable command handlers.

[Quietly overview](../../../../README.md) · [Documentation index](../../../../docs/README.md) · [Local checkout, build and first command](#local-checkout-and-first-command)

## What Core provides

- **Native execution:** process startup, streamed stdout/stderr, stdin, cancellation, timeouts and terminal transports.
- **Business callbacks:** `-OnOutput`, `-OnStdOut` and `-OnStdErr` accumulate caller-local data. `-OnComplete` can use the command line and exit code when it builds the business result. [Execution metadata in `-OnComplete`](../../../../docs/README-streaming.md#read-execution-metadata-in--oncomplete)
- **Handler arguments** — Pass any PowerShell value with `-HandlerArguments`. Handlers, stream callbacks, listeners and `-OnComplete` read the same value through `$runtime.HandlerArguments`. [Example with a hashtable](../../../../docs/README-streaming.md#pass-a-value-to-handlers-and-callbacks)
- **Business events:** `$runtime.Emit($kind, $data)` creates a `Quietly.Event` with `Type = $kind` and customizable `Data`, then notifies per-call `-Listeners`. Explicit `-CollectEvents` retains ordered events and adds an `Events` snapshot to the result. Default invocations retain none. `-UI` exposes explicit live presentation lanes.
- **Repetition:** `-Timer`, `-KeyPress` and `-Watch` run a command again after a delay, on a key or when files change, and `$runtime.Watch` tells each execution what changed. [Watch a command](#watch-a-command)
- **Explicit results:** `Outcome`, `ExitCode`, `Execution`, `Completeness` and errors describe the process and analysis.
- **Controlled delivery:** local objects with `-AsObject`, or bounded JSON/YAML views with measured delivery sizes.
- **Reusable analysis:** script generation, handler registration, companion-module scaffolding and opt-in Recall evidence.
- **Configuration and measurements:** YAML settings and SQLite metadata/counters, with business output excluded from telemetry.

Command-specific parsing belongs in callbacks or companion modules. Core does not automatically supply business semantics for every executable.

Call `$runtime.Exit(0)` from `-OnOutput` to stop the running child when the callback has enough information. Quietly drains pending output and invokes `-OnComplete`. The result exposes the observed native `ExitCode` and the status supplied by the callback in `RequestedExitCode`. [Streaming and result contract](../../../../docs/README-streaming.md)

## Requirements

| Item | Requirement |
| --- | --- |
| PowerShell | Core 7.7 or later |
| Platforms | Windows x64/ARM64; Linux glibc or musl x64/ARM64 |
| Default hosting | `Auto`: integrated .NET 11 build on a CLR 11+ host |
| Isolated hosting | `Process` requires the pinned .NET 11 runtime for the selected architecture |
| Native tools | Install the executables you intend to invoke separately |

A built module needs no SDK to import or use. Import does not compile C#, start the engine or run a native command. Distributed targets and executed qualification are separate; see [tests and qualification](../../../../docs/README-qualification.md).

## Installation

The public module, existing Gallery package and source module share the name `Quietly`. Quietly is the product name.

### From PowerShell Gallery

```powershell
Install-PSResource -Name Quietly -Prerelease -Repository PSGallery -Scope CurrentUser
Import-Module Quietly -ErrorAction Stop
```

`-Prerelease` includes available previews; omit it for stable releases only. See [package installation](../../../../docs/README-PSGallery.md) for availability and runtime details.

### Local checkout and first command

Use PowerShell Core 7.7+, Git and the exact .NET SDK pinned in `global.json` (currently `11.0.100`). Build before importing the local modules. Close sessions that already loaded this checkout's assemblies before rebuilding.

**1. Check out and build.**

The commands start in a parent directory of your choice and clone the whole monorepo into `$HOME/src/Quietly`. For an existing checkout, set `$checkout` to its root and skip the clone. Git performs this initial bootstrap before local `quiet` is available; the build script uses the engine-independent process helper.

```powershell
$checkout = Join-Path $HOME 'src/Quietly'
New-Item -ItemType Directory -Path (Split-Path $checkout -Parent) -Force | Out-Null
git clone --branch develop https://github.com/serard-lab/Quietly.git $checkout
if ($LASTEXITCODE -ne 0) { throw 'CheckoutFailed' }
Set-Location $checkout
./scripts/Initialize-Workspace.ps1 -Restore
./scripts/Build-Workspace.ps1
```

All paths are relative to the monorepo root. `Initialize-Workspace.ps1` validates projects discovered from their manifests; `-Restore` also restores and verifies pinned external Core resources. Git identifies committed internal sources, while build/test artifacts retain actual source and binary identities. Internal edits require no committed source-lock refresh. A successful build creates the compiled engine and companion binaries; it does not publish or install a Gallery package.

**2. Import and run in a fresh session.**

**Open a new PowerShell Core 7.7+ session with its normal profile**, then paste the following block. Reassigning `$checkout` makes the new session independent of variables from the build session.

```powershell
$checkout = Join-Path $HOME 'src/Quietly'
Set-Location $checkout
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -ErrorAction Stop
Get-Alias quiet

$r = quiet -AsObject -C sdk-version -WorkingDirectory (Get-Location).Path `
    -RecordDelimiter LF -Data @{ Version = $null; Records = 0 } `
    -OnOutput {
        param($event, $runtime)
        if ($event.Stream -eq 'stdout') {
            $runtime.Data.Version = $event.Text.Trim()
            $runtime.Data.Records++
        }
    } `
    -OnComplete {
        param($runtime)
        if ($runtime.Data.Records -ne 1) { throw 'ExpectedOneSdkVersion' }
        [pscustomobject]@{ SdkVersion = $runtime.Data.Version }
    } `
    dotnet --version
[void]$r.OnFailure({
    throw 'IncompleteSdkVersion'
})
Out-QuietResult $r -AsYaml -MaxItems 5 -MaxOutputBytes 4096
```

YAML excerpt; invocation IDs and other envelope metadata are omitted. The version shown is the SDK selected in this checkout. `-OnOutput` reads one native record; `-OnComplete` creates `{ SdkVersion }`. `-AsObject` keeps that result local, and `Out-QuietResult -AsYaml` formats the same result without executing `dotnet` again.

```yaml
Outcome: Success
Context: sdk-version
Data: {SdkVersion: "11.0.100"}
Completeness: {Source: true, Analysis: true}
```

The source manifest above loads the local Core project. Its Gallery identity is also `Quietly`; installation uses `Install-PSResource -Name Quietly` and `Import-Module Quietly`.

## First use

This standalone example uses the installed `Quietly` module. The local checkout recipe above runs the same contract with the source manifest. `dotnet` must be installed.

```powershell
Import-Module Quietly -ErrorAction Stop

$r = quiet -AsObject -C sdk-version -WorkingDirectory (Get-Location).Path `
    -RecordDelimiter LF -Data @{ Version = $null; Records = 0 } `
    -OnOutput {
        param($event, $runtime)
        if ($event.Stream -eq 'stdout') {
            $runtime.Data.Version = $event.Text.Trim()
            $runtime.Data.Records++
        }
    } `
    -OnComplete {
        param($runtime)
        if ($runtime.Data.Records -ne 1) { throw 'ExpectedOneSdkVersion' }
        [pscustomobject]@{ SdkVersion = $runtime.Data.Version }
    } `
    dotnet --version
[void]$r.OnFailure({
    throw 'IncompleteSdkVersion'
})
Out-QuietResult $r -AsYaml -MaxItems 5 -MaxOutputBytes 4096
```

YAML excerpt; invocation IDs and other envelope metadata are omitted. The version shown is the SDK selected in this checkout. `-OnOutput` reads one native record; `-OnComplete` creates `{ SdkVersion }`. `-AsObject` keeps that result local, and `Out-QuietResult -AsYaml` formats the same result without executing `dotnet` again.

```yaml
Outcome: Success
Context: sdk-version
Data: {SdkVersion: "11.0.100"}
Completeness: {Source: true, Analysis: true}
```

The native version line becomes a typed object with one `SdkVersion` property. `.OnFailure(...)` checks the outcome, both completeness flags and the error list before delivery. Use `.OnSuccess(...)` for the other branch and `.AsSuccessWhen(...)` or `.AsFailureWhen(...)` for caller-specific rules. See [fluent result handling](../../../../docs/README-streaming.md#handle-success-and-failure).

## Contract

`Invoke-Quietly`, aliased as `quiet`, uses explicit callbacks or a documented compatible registered handler. `New-QuietCall` takes the same options [over several statements](../../../../docs/README-streaming.md#configure-a-call-over-several-statements). Unsupported commands without either are rejected before business execution; explicit `-SaveRecall` can also record without an analyzer, and `-LogFile` can log without one.

`-OnOutput`, `-OnStdOut` and `-OnStdErr` receive an event and the runtime. Quietly invokes `-OnOutput` first, followed by the matching callback for stdout or stderr. Each callback option takes [one block or several](../../../../docs/README-streaming.md#attach-several-handlers). Keep required business data in `runtime.Data` and discard incidental method return values with `[void]`. `-OnComplete` receives the runtime and returns zero or one value. Use `,$array` for an array as one value. Callbacks can read `$runtime.Mode` and `$runtime.ArgvString`, such as `dotnet --version`.

Native streams are consumed once through bounded buffers. Without explicit Recall capture/recording, there is no cumulative raw capture, spool or content history. Byte events expose transient `Bytes` and `ByteCount`; strict incremental decoding (`-Encoding Utf8`, the default, or `Utf16`) and record framing reject invalid input, incomplete characters and oversized records. `-RecordDelimiter LF` or `CRLF` cuts text into lines without their line ending, and `-RecordByte <0..255>` cuts text or bytes on one byte: see [Frame records](../../../../docs/README-streaming.md#frame-records). `-LogFile <path>` appends to a file the bytes the tool wrote, in the order they were read, and changes nothing else of the call: see [Log output to a file](../../../../docs/README-streaming.md#log-output-to-a-file). `-Redact <callback>` reads the command line and each record first; a value it registers with `$runtime.Redact(<value>, <label>)` is replaced by `[REDACTED:<label>]` before any other callback, the log, a diagnostic, a delivery or a nested call reads the output: see [Redact output](../../../../docs/README-streaming.md#redact-output).

`-AsObject` returns the envelope without traversing, serializing or transferring business `Data` to the engine. `ConvertTo-QuietJson`, `ConvertTo-QuietYaml` and `Out-QuietResult` apply item, structural and encoded-byte budgets, and `-NoBudget` lifts them all when the answer is large on purpose: see [output budgets](../../../../docs/README-streaming.md#output-budgets). What a tool writes is never limited: only what is handed back is. `Deliveries[0]` contains the most recent delivered text and identifier; successive delivery strings do not accumulate. See [streaming, callbacks and results](../../../../docs/README-streaming.md).

## Hosting, runtime and transports

`Auto` selects the integrated net11.0 build under `lib/engine` on CLR 11+; an older CLR fails with `ManagedEngineRequiresNet11OrLater`. When the current build manifest selects a ReadyToRun slot for the actual RID, the loader verifies and loads that RID child directory; otherwise it uses portable IL. YAML `engine.hosting` selects `Auto`, `InProcess` or isolated `Process`; close the owned session with `Stop-QuietEngine` before changing modes. `Get-QuietEngine` reports the actual mode, runtime, process identity and transport counters.

Integrated hosting keeps native reads, lifecycle controls, callbacks and business data in the caller, without pipe IPC. It shares PowerShell's failure boundary: disposal cancels owned native processes but cannot forcibly unload or terminate code inside the host. `Process` provides engine-process isolation. `New-QuietByteRecordFramer` supplies bounded compiled byte framing locally in either mode; `TextStreamState` handles strict incremental text decoding and framing, by line ending or on one character (`TextFraming`).

The six architecture-specific publications under `lib/engine/<RID>` serve isolated execution and CLR 11 integrated ReadyToRun hosting when selected. Their PE/ELF apphosts and assemblies match the selected architecture. Packages include SQLite and static Linux PTY bridges; the engine verifies and copies its Linux bridge into a private executable directory, leaving the installed module unchanged. These are framework-dependent builds; ReadyToRun retains IL and can still use JIT.

The callback runtime exposes `Request`, `Data`, `State`, `Execution`, `Children`, identifiers and `WriteBytes`, `WriteText`, `CompleteInput`, `ReadEvent`, `Resize`, `Cancel`. Pipes distinguish stdout/stderr; PTY merges output into `TerminalBytesRead`, with separate stream counts unknown. Windows uses ConPTY; Linux uses the verified bridge. Ending terminal input is not a pipe half-close.

Nested calls inherit the measurement context and default to `Script`. Their failures remain visible even when results are assigned. `quiet -C name` leaves independent calls free to select their own context. See [hosting and native transports](../../../../docs/README-hosting.md).

## Invocation modes and live dashboard

| Mode | Default delivery | Dashboard by default |
| --- | --- | --- |
| `Agent` | JSON | Off |
| `User` | YAML | On |
| `Script` | PowerShell object | Off |

Use `-Mode Agent\|User\|Script` to select a mode explicitly. Direct calls at an interactive PowerShell
console prompt default to `User`. Scripted, nested and non-interactive calls default to `Script`.
`-AsObject`, `-AsJson` and `-AsYaml` select the delivery explicitly. Agent mode accepts JSON and YAML.
Use `-Mode Script -AsObject` for explicit local analysis or Recall. Both format and UI options precede
the executable. `-UI` and `-UI:$false` override the mode's dashboard setting.

The enabled dashboard uses [Spectre.Console](https://spectreconsole.net/) to render caller-selected events in lanes, with its animated Braille `Dots` spinner in the live ANSI display. `-MaxLines` sets the per-lane tail depth (default `1`) and requires the dashboard to be enabled. Each lane is keyed by a business-chosen string, such as a machine name. The default lane has no key prefix, and a matching event `Machine` property is omitted from the line. A lane shows its latest line before the caller calls `NewLine`.

`Spectre.Console` is a Central Package Management dependency declared in `Directory.Packages.props` (no `Version=` on the `<PackageReference>` in the engine's `.csproj`, per the repository's CPM convention). A render failure is caught, logged once via the same failure-reporting path as other engine failures, and permanently disables further rendering for that call without propagating the exception to the caller or the native process. Nested `-UI` calls in the same process cannot share one live terminal session: the inner call's surface construction detects the conflict and falls back to a plain append-only renderer instead of a live-redrawing one.

The live viewport remeasures its width and height on each draw, even when lane data has not changed.
It clips paths and messages at Unicode text-element boundaries, strips terminal controls, compacts
the project/task heading in narrow windows and reduces visible lane history to the available height.
These presentation limits do not truncate business events explicitly retained with `-CollectEvents`. Collection is local to each invocation and does not propagate to nested calls. JSON/YAML delivery includes `Events` only when requested and applies the normal delivery budgets.

### Watch a command

Three options run a command again and again. Each one starts the command immediately, and executions never overlap. You can combine them: the first trigger that fires starts the next execution.

| Option | Starts the next execution |
| --- | --- |
| `-Timer 200ms` | after this delay, counted from the end of the previous execution. Use a positive whole number with an `ms` or `s` suffix. |
| `-KeyPress` | when you press a key in the console. |
| `-Watch <path>` | when a file changes under one of these paths. |

```powershell
Import-Module Quietly.Git
quiet -Timer 200ms git status
quiet -KeyPress git status
quiet -Watch . -WatchSkip .git/ git status
quiet -Timer 1s -KeyPress git status
quiet -Timer 200ms -AsObject git status | Select-Object -First 3
quiet -Timer 1s -AsJson git status
quiet -Timer 1s -AsYaml git status
```

#### Watch files

`-Watch` takes one path or several. A directory is watched with all its subdirectories, a file alone. Every path must exist when the command starts.

The changes are grouped in a batch. A batch is ready when nothing has changed for a quiet period, 100 ms by default. Set another period with `-WatchSettle`, from `1ms` to `60s`. Files that change without a pause do not postpone the batch for ever: it is ready at the latest twenty quiet periods after its first change.

| Batch property | Value |
| --- | --- |
| `Trigger` | `Start`, `Timer`, `KeyPress` or `FileSystem`: what started this execution. |
| `Changes` | The changes since the previous execution, in the order they arrived. |
| `Overflow` | `$true` when changes are missing: a batch keeps 1,000 changes, and the system can lose notifications under load. |

| Change property | Value |
| --- | --- |
| `Kind` | `Created`, `Updated`, `Deleted`, `Renamed` or `Metadata` (attributes, access rules, creation time). |
| `Path` | Full path, after the change. |
| `OldPath` | Full path before a rename; `$null` for the other kinds. |
| `Time` | When the notification arrived, in UTC. |

Read the batch in two places:

- `-OnWatch {param($watch) ...}` is called before each execution that has changes to report. It must write no output. If it throws, the repetition stops with `OnWatchFailed`.
- `$runtime.Watch` holds the batch of the current execution, in callbacks, handlers, listeners and nested calls. It is `$null` when the command is not repeated.

The delivered result does not change: it has no list of changes.

```powershell
quiet -Watch src, tests -WatchSkipFromFile .gitignore -OnWatch {
    param($watch)
    $watch.Changes | ForEach-Object { Write-Host "$($_.Kind) $($_.Path)" }
} dotnet test
```

When an execution starts for another reason, such as the timer, its batch takes the changes that were waiting. They do not start one more execution.

#### Choose what to watch

| Option | Effect |
| --- | --- |
| `-WatchSkip <pattern>` | Ignores the paths that match one of these patterns. |
| `-WatchSkipFromFile <file>` | Reads such patterns from a file written like a `.gitignore`. |
| `-WatchOnly <pattern>` | Keeps only the paths that match one of these patterns. |
| `-WatchOnlyFromFile <file>` | Reads such patterns from a file. |

A change is kept when its path matches the only patterns, if you gave any, and no skip pattern. A rename is kept when its old path or its new path is.

Patterns use the syntax of `.gitignore`:

- A blank line, or a line that starts with `#`, is ignored.
- `*` matches any text inside one name, `?` one character, `[a-z]` one character of a set.
- `**` matches across directories: `**/bin`, `logs/**`, `a/**/b`.
- A `/` at the start or in the middle ties the pattern to the base folder. Without one, the pattern matches at any depth.
- A `/` at the end matches directories only. A matched directory covers everything under it.
- `!` at the start restores a path that an earlier pattern matched. The last pattern that matches a path decides.
- Names compare without case on Windows, with case on Linux.

The base folder depends on where the pattern comes from:

- A pattern on the command line is read from each watched directory.
- A pattern in a file is read from the folder of that file, as Git reads a `.gitignore`. So `-WatchSkipFromFile .gitignore` skips what Git ignores at the top of a repository. A pattern file does not apply to paths outside its folder.

Limits to know:

- Only the files you name are read. A `.gitignore` in a subdirectory is not found by itself.
- A character class such as `[[:alpha:]]` is refused with `UnsupportedWatchPattern`.
- A path that was removed is matched as a directory, because nothing says what it was. A skipped directory stays silent when it is deleted.
- A directory reports no `Updated` change when one of its entries changes: the entry reports its own.
- **A command that writes under a watched path starts itself again.** Skip its output, for example `-WatchSkip bin/, obj/`.
- **A skip does not lighten the watch.** The system still watches the whole tree and the changes are dropped afterwards. On Linux each directory uses one inotify watch, so a very large tree can reach the limit of the system: the command stops with `WatchUnavailable` and the message of the system.
- On Linux an attribute change is reported twice, as `Metadata` and as `Updated`: inotify does not tell the two apart. On Windows it is `Metadata` only.
- On Windows the repetition stops with `WatchUnavailable` when a watched directory is removed.

| Error code | Cause |
| --- | --- |
| `WatchRequired: <option>` | `-OnWatch`, `-WatchSettle` or a pattern option without `-Watch`. |
| `InvalidWatchPath` | A path that is empty or is not text. |
| `WatchPathNotFound: <path>` | A watched path does not exist. |
| `InvalidWatchSettle` | A quiet period that is not a whole number of `ms` or `s`, from 1 ms to 60 s. |
| `InvalidWatchPattern: <pattern>` | An empty pattern, a `!` alone, a `[` that is not closed or a `\` at the end. |
| `UnsupportedWatchPattern: <pattern>` | A pattern with a `[[:class:]]`. |
| `WatchPatternFileNotFound: <file>` | A pattern file does not exist. |
| `WatchPatternFileTooLarge: <file>` | A pattern file is larger than 1 MiB. |
| `WatchPatternFileInvalid: <file>` | A pattern file is not UTF-8. |
| `WatchUnavailable: <path>: <message>` | The system cannot watch a directory, or stopped watching it. |
| `OnWatchFailed: <message>` | The `-OnWatch` script block threw. |
| `CallbackMustBeScriptBlock: OnWatch` | `-OnWatch` is not a script block. |
| `CallbackUnexpectedOutput` | The `-OnWatch` script block wrote output. |

#### Display and stop

In an attached interactive console, one Spectre dashboard refreshes the latest snapshot in place, including when a script calls `quiet`. The Git view includes the branch, change counts and the presented paths. Use `-UI` or `-UI:$false` to override the dashboard default for the selected mode. Choose an explicit format (`-AsObject`, `-AsJson` or `-AsYaml`) to stream one result per execution using the normal delivery limits. JSON emits one compact document per result, and YAML starts each document with `---`. When terminal rendering is unavailable, Watch uses the selected mode's delivery defaults.

Ctrl+C, `-CancellationToken`, `-CancellationFile` and a pipeline consumer such as `Select-Object -First 3` can stop the repetition. A failed execution remains visible in its own result and later cycles can recover. A command with no available handler or callback returns `Unsupported` and ends the repetition. Use `-DataFactory` and `-StateFactory` for fresh per-execution values when callbacks mutate data or state. The three options work at the top level only: a call made inside another `quiet` call is refused with `WatchRequiresTopLevelInvocation`. `-KeyPress` needs a console input stream. None of them can be combined with `-Recall`, `-SaveRecall` or `-Script`.

## Configuration

Settings live in `~/.quietly/config.yaml`; `QUIETLY_CONFIG_DIRECTORY` is the sole product configuration environment override. Use `New-QuietlyConfiguration`, `Test-QuietlyConfiguration`, `Get-QuietlyConfiguration` and `Import-QuietlyConfiguration` to manage them explicitly.

Explicit invocation options override the session YAML snapshot, then built-in defaults. See the [configuration reference](../../../../docs/README-configuration.md) for the schema and reload behavior. The [delivery identity contract](../../../../docs/README-measurements-delivery-identity.md) covers `AlreadyDelivered` and encoding-specific token measurements.

## Recall

Explicit `-Recall -AsObject` retains bounded in-memory native evidence. `-RecallMaxBytes` accepts integral bytes, IEC sizes or `All`; `-RecallPolicy` selects `Head`, `Tail` or `HeadAndTail`. `Invoke-QuietRecall` analyzes retained evidence without executing the native command again.

`-SaveRecall` writes a durable journal during execution. `-RecallName`, `Get-QuietSavedRecall` and `quiet -RecallId` support later sessions with new callbacks and projections. Default export is a streaming working directory; explicit `-Zip -Compress 0..9` selects ZIP64 transport. Evidence stays outside ordinary deliveries and SQLite. See [Recall usage](../../../../docs/README-recall.md) and the [full contract](../../../../docs/README-recall.md).

## Reusable scripts and business factories

`-Script path.ps1` writes a readable call definition and returns its `FileInfo`.
It never starts a native process, evaluates a callback/factory or writes execution
measurements. The destination must be a new `.ps1` file in an existing directory.
At least one explicit `-OnOutput` or `-OnComplete` callback is required; `-Redact` alone reads nothing.

```powershell
Import-Module Quietly -ErrorAction Stop

# Generation writes a new definition and does not execute dotnet.
$file = quiet -Script ./CountBytes.ps1 -AsObject -StdOutEncoding Bytes -StdErrEncoding Bytes -DataFactory { @{ Bytes = 0L } } -OnOutput {
    param($event, $runtime)
    if ($event.Stream -eq 'stdout') { $runtime.Data.Bytes += $event.ByteCount }
} -OnComplete { param($runtime) $runtime.Data } -FilePath dotnet -ArgumentList @('--list-sdks')

$result = & $file.FullName
[void]$result.OnFailure({ throw 'IncompleteByteCount' })
Out-QuietResult $result -AsYaml -MaxItems 5 -MaxOutputBytes 4096

# Reuse the same byte-counting contract with different native arguments.
$infoResult = & $file.FullName -ArgumentList @('--info') -WorkingDirectory $PWD.Path
[void]$infoResult.OnFailure({ throw 'IncompleteByteCount' })
Out-QuietResult $infoResult -AsYaml -MaxItems 5 -MaxOutputBytes 4096
```

Each execution returns `{ Bytes }`: the total stdout bytes seen by that call's callbacks. Generation itself returns a `FileInfo`. Example YAML excerpts measured on one Windows x64 host; byte counts vary with installed SDKs and native output.

`--list-sdks`:

```yaml
Outcome: Success
Data: {Bytes: 95}
```

`--info`:

```yaml
Outcome: Success
Data: {Bytes: 3687}
```

`-DataFactory` and `-StateFactory` also work on ordinary calls. Each receives no
arguments and must return exactly one pipeline object; `StateFactory` must return
a hashtable. Use the unary comma to return an array as one object. Factories run
once per invocation, including nested calls, before engine initialization and
native startup. Factory failures terminate the call before native execution.
`Data` conflicts with `DataFactory`; `State` conflicts with `StateFactory`.

Generated scripts require PowerShell Core 7.7+ and import Core only when it is not
already loaded. They expose `FilePath`, `ArgumentList` and `WorkingDirectory` as
parameters. The working directory defaults to the directory selected during
generation; other unspecified options use the configuration active at execution.
The script calls the module-qualified facade and recreates literal initial values
and factory-produced values on every execution.

Export supports finite primitive numbers, strings, characters, booleans, nulls,
one-dimensional primitive/object arrays, hashtables and ordered dictionaries.
Literal generation is bounded to depth 32, 10,000 nodes and 1 MiB of string
characters; the complete script is limited to 2 MiB of characters. Cycles and
unsupported objects fail before creating a file. Use factories for complex
business objects. Recall options and cancellation-token objects cannot be exported.
Callbacks and factories are preserved as PowerShell source with LF line endings.

External variables, functions, modules and closure values are not captured.
Supply dependencies explicitly in the execution environment or edit the generated
script to declare parameters/imports. Explicit values, including environment
options, are written into the script. Export does not qualify the business logic;
keep shared executable semantics and independent tests in companion modules.

## Measurements

`Get-QuietlyGain` returns a `PSCustomObject` by default (`-AsObject` remains supported). Use `-AsYaml` or `-AsJson` to format the report; `-AsJson -Compress` selects compact JSON. `-Compress` is only valid with `-AsJson`, and output formats are mutually exclusive. Reading or formatting this report never creates invocation or delivery telemetry and does not contribute to measured delivery gains.

Without `-From`, `-To` or `-Days`, the report selects all history. Omitted or null boundaries remain null in the report and do not restrict that side of the time range. `-Days 7` explicitly selects a trailing seven-day window ending at `-To`, or now when omitted. An explicit `-From` overrides `-Days`. `-MaxEvents` still limits the scan; `Complete=false` means the selected history was not fully scanned.

`ReductionBytes` compares deduplicated business sources associated with actual root deliveries against the bytes of every corresponding delivery. It stays null when the scan, source/analysis completeness or required byte measurements do not support that comparison. `Complete=true` describes scan completeness, not source completeness. Object-only calls do not establish delivery savings. `NativeTokens` remains null because native output is not tokenized; optional tokenization counts only actual delivered text. Missing allocation samples also leave the aggregate allocation total null rather than treating missing measurements as zero.

`Get-QuietlyGain` reads all contexts by default. `-C nom`, `-Generic`, `-SessionId`, `-From`, `-To` filter the report. Unique sources are deduplicated; unknown reductions remain null. Auxiliary roles do not inflate business gains.

Native token counts remain unknown. Exact tokenization applies to the final delivered text. The default is `o200k_base`; use `-Tokenizer cl100k_base` or `off` to override it.

SQLite stores only metadata and counters. `telemetry.database` selects the database; `telemetry.enabled: false` disables writes. Storage errors remain separate from the business result.

When telemetry is enabled, native startup queues background preparation of a session-owned writer connection and its reusable SQL statements. Saves still complete before the result returns, so measurement reports see committed writes immediately. The bounded worker drains accepted operations and closes its statements and connection at engine shutdown. Import and engine inspection create no database; disabled telemetry performs no preparation. Initialization failures are reported as storage errors on saves without retrying the native command or reopening a failed writer automatically. Active initialization, saves and explicit scrubs targeting the same full database path are coordinated asynchronously within one process. Idle writers retain no coordination lease; different database paths remain independent. Other processes still use SQLite locking and its existing two-second busy timeout. Journal mode and commit durability are unchanged.

## Limits, integrity and privacy

`-DrainTimeoutSeconds` bounds the wait for EOF after the process exits (30 s by default). A drain cutoff makes the source incomplete, even if the main process has already finished. `engine.ipcTimeoutSeconds` bounds each exchange with the engine (30 s by default, between 0.05 and 300 s). A transport failure closes the owned engine and preserves the unknown effect of an unconfirmed startup. A new independent root call may start a new engine; the interrupted call is never repeated.

The final result's `Execution` and `Completeness` are detached, read-only snapshots. Runtime transitions are validated. `Data` remains local and mutable for subsequent deliveries.

Detailed diagnostics remain local. SQLite accepts only closed DTOs, including nested properties; persisted errors contain their codes and phases, without callback messages. Older events are projected onto only the fields allowed at read time, without implicit rewriting. To explicitly purge their old fields:

```powershell
Import-Module Quietly -ErrorAction Stop

# Goal: preview the explicit purge of the selected database without modifying history.
Repair-QuietlyMeasurementPrivacy -WhatIf

# Goal: purge old sensitive fields after explicit interactive confirmation.
Repair-QuietlyMeasurementPrivacy
```

This operation permanently modifies rows in the selected database. It does not guarantee physical erasure from backups or storage media. Imports, builds and tests never purge a user database.

`Get-QuietlyGain -MaxEvents 10000` uses cursor pagination and an IPC budget; `Complete=false` indicates a report stopped by its limit. Query errors remain distinct from transport failures.

`resources/dependencies.lock.json` links bundled resources to their versions, hashes and licenses under `third_party`. Integrity is verified before engine startup and tokenizer loading. A bundled SQLite library that is present but invalid causes an explicit failure; fallback is limited to absolute system paths. A checksum proves neither an author's identity nor the absence of known vulnerabilities.

The build produces a manifest linking C# sources, SDK, protocol and compiled files. Tests reject a stale or modified build, including with `-SkipBuild`. `protocol.json` provides the limits shared by C# and PowerShell.

For the concrete mechanics behind every rule in this section, and how a companion module could plug its own privacy/integrity policy into them, see [privacy and integrity internals](../../../../docs/README-privacy-and-integrity-internals.md).

## Companion modules and agent integration

`Register-QuietHandler`, `Get-QuietHandler` and `Unregister-QuietHandler` manage reusable handlers. `Register-QuietOutputHandler`, `Get-QuietOutputHandler` and `Unregister-QuietOutputHandler` manage output handlers, which decode the records of a tool before a redaction, a log, a capture or a callback reads them: see [Decode output before it is read](../../../../docs/README-streaming.md#decode-output-before-it-is-read). `New-QuietModule` scaffolds a companion module; executable semantics and independent assertions belong in that module and its test companion. The Git module is an example under development, with explicit coverage limits. See [companion modules](../../../../docs/README-modules.md).

To install agent instructions after Core is installed, use `Add-QuietAgentInstruction -Path ./project -Agents`. It copies the distributed rules/skill into the project's `.skills` directory and adds a managed reference to `AGENTS.md`, preserving existing text outside that block. `-WhatIf` previews changes; `Get-QuietAgentInstruction` reads the rules without writing files or starting the engine. These commands return text or file metadata, not native execution envelopes.

See [agent integration](../../../../docs/README-agents.md), the [Codex guide](../../../../docs/agents/codex.md) and the [agent documentation index](../../../../docs/agents/README.md).

## Tests and dependencies

[Hosted qualification](../../../../docs/README-qualification-github.md) explains when Core tests run, which runners/containers execute them and how to inspect actual test evidence.

Tests live in `Quietly.Tests`, with independent C# assertions and PowerShell scenarios. The SDK/runtime are pinned in `global.json` and the C# projects. Companion tests verify matching build inputs and binaries, including with `-SkipBuild`; supplied RIDs do not establish qualification of unexecuted platforms.

From the monorepo root, `./scripts/Invoke-WorkspaceCi.ps1 -Suite Core -SkipBuild` runs Core with the shared visible monitor. `-Suite All` also validates the dependent Git companion. Focused `Import`, `Integration`, `RealStatus`, `Script`, Recall and other suites establish only their executed scope. Property, fuzzing and targeted mutation results remain distinct from platform/release qualification.

See [local tests and reports](../../../../docs/README-qualification-local.md) for campaigns, profiling, ReadyToRun comparisons and report locations; [Core performance evidence](PERFORMANCES.md) defines controlled workloads and measurements.

## Further reading

| Topic | Guide |
| --- | --- |
| Product overview and first examples | [Quietly](../../../../README.md) |
| Callbacks, results and bounded delivery | [Streaming](../../../../docs/README-streaming.md) |
| Engine selection, process isolation and PTY | [Hosting](../../../../docs/README-hosting.md) |
| Measurements, allocation and retention | [Measurements and privacy](../../../../docs/README-measurements.md), [allocation metrics](../../../../docs/README-allocation-and-delivery-metrics.md) |
| Compiled framing and PowerShell/C# responsibilities | [Hosting details](../../../../docs/README-performance-and-hosting.md), [component boundaries](../../../../docs/README-powershell-csharp-boundaries.md) |
| All guides, CI references and dated evidence | [Documentation index](../../../../docs/README.md) |

## License

[MIT](LICENSE). Bundled dependencies retain their own licenses and provenance.
