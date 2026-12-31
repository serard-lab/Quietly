# Streaming, callbacks and results

[Back to the Quietly overview](../README.md)

How `quiet` consumes native output and how callbacks turn it into business data. Related: [Recall](README-recall.md), [Measurements](README-measurements.md), [Core module README](../src/Core/src/Quietly/README.md).

Without an explicit capture option, stdout/stderr are read once, counted, dispatched through bounded transient buffers and released. No cumulative raw capture, output spool or content history is created. Native queues are bounded to 16 blocks of 16 KiB per invocation. Incremental decoding, in UTF-8 unless you [choose another encoding](#choose-the-encoding-of-each-stream), and [record framing](#frame-records) run in C#. Invalid or incomplete text fails explicitly.

What a tool writes is the input of `quiet`, and `quiet` does not limit it: every record is read whole, and the bounded queues only slow the tool down. The budgets are on the other side, on what `quiet` hands back: see [Output budgets](#output-budgets).

`-OnOutput`, `-OnStdOut` and `-OnStdErr` receive `(event, runtime)`. Each event goes to `-OnOutput` first and then to its matching stream callback when supplied. PTY delivers merged `terminal` events through `-OnOutput`. The callbacks share the same decoding and framing. Store required business information in `runtime.Data` and use `[void]` to discard method return values.

`-OnComplete` receives the runtime and returns at most one business value. Use the unary comma to return an array as one value. If it returns no value, the existing `Data` is preserved. Each of the four options also accepts [several blocks](#attach-several-handlers). All callbacks can read the same `$runtime.Mode` and `$runtime.ArgvString`. The latter shows the supplied executable and native arguments, with quoting that preserves their boundaries; under [`-Redact`](#redact-output) the registered values are masked in it.

`$runtime.IsRecall` is a read-only Boolean. It is true during offline replay and false during a live invocation, including one that records with `-Recall` or `-SaveRecall`.

Without explicit callbacks, command execution requires a documented compatible registered handler. Unsupported commands are rejected before business execution. `-SaveRecall` and [`-LogFile`](#log-output-to-a-file) also permit direct execution without a parser when `-HandlerArguments` is absent.

## Read lines

With `-OnStdOut` or `-OnStdErr` and no framing option, each text event holds one line, cut exactly as with `-RecordDelimiter LF`. The line ending is removed, whether it is a line feed or a carriage return and a line feed. The last line needs no ending. `-OnOutput` receives the same lines when it is used with one of these two options.

| You want | Use |
| --- | --- |
| Lines | `-OnStdOut` or `-OnStdErr` alone |
| Lines with `-OnOutput` alone, only CRLF as a line ending, or another separator | `-RecordDelimiter` or `-RecordByte`: see [Frame records](#frame-records) |
| Text as it arrives, not cut into records | `-OnOutput` without `-OnStdOut`, `-OnStdErr` and a framing option |

Text without a line ending, such as a prompt that waits for an answer, reaches `-OnStdOut` only when the output ends. To react to it earlier, for example with `$runtime.Exit(0)`, use `-OnOutput` alone.

Byte streams are never cut into lines. A line is as long as the tool writes it, unless you set `-MaxRecordBytes`: a longer line then fails the analysis with `RecordTooLarge`, as any other record does. A Recall replay follows the same rule.

## Choose the encoding of each stream

`-Encoding` sets how both streams are read. `-StdOutEncoding` and `-StdErrEncoding` set one stream and win over it. The merged `terminal` stream of a PTY follows `-StdOutEncoding`.

| Encoding | `Kind` of the event | What the event holds |
| --- | --- | --- |
| `Utf8` (default) | `Text` | `Text`, decoded from UTF-8 |
| `Utf16` | `Text` | `Text`, decoded from little-endian UTF-16, which some Windows tools write |
| `Bytes` | `Bytes` | `Bytes` and `ByteCount`, exactly as read; `Text` is `$null` |

```powershell
$result = quiet -AsObject -Encoding Bytes -StdErrEncoding Utf8 -Data @{ Bytes = 0L; Errors = 0 } -OnStdOut {
    param($chunk, $runtime)
    $runtime.Data.Bytes += $chunk.ByteCount
} -OnStdErr {
    param($line, $runtime)
    $runtime.Data.Errors++
} git archive HEAD
```

Decoding is strict: bytes that are not valid in the chosen encoding stop the analysis with `DecodeOrFramingFailed`, and a character cut by the end of the output stops it with `DecodeIncomplete`. A byte order mark is not removed: it is the first character of the text. `MaxRecordBytes` always counts the UTF-8 size of the decoded record.

The defaults come from `streams.stdoutEncoding` and `streams.stderrEncoding` in the [configuration](README-configuration.md).

## Attach several handlers

`-OnOutput`, `-OnStdOut`, `-OnStdErr` and `-OnComplete` each take one script block or a sequence of them. The blocks of one option run in order, and each receives the same event.

`-OnComplete` is a pipeline. A block that returns a value replaces `$runtime.Data`, and the next block reads it. A block that returns nothing keeps the current value. This lets you share a completion block between calls:

```powershell
$addCommand = { param($runtime) $runtime.Data.Command = $runtime.ArgvString }
$result = quiet -AsObject -Data @{ Lines = 0 } -OnStdOut {
    param($line, $runtime)
    $runtime.Data.Lines++
} -OnComplete $addCommand, { param($runtime) [pscustomobject]$runtime.Data } dotnet --version
$result.Data.Command
```

The first block that fails stops the blocks after it. With several blocks, the error says which one failed, counting from zero: `OnComplete[1]: <message>`. After a failed `-OnComplete` block, `Data` keeps the last value set.

An empty sequence, or an item that is not a script block, stops with `CallbackMustBeScriptBlock: <option>` before the command runs.

## Configure a call over several statements

`New-QuietCall` returns a call to fill in step by step. It has one property per `quiet` option, under the same name, and `Start()` runs it.

```powershell
$q = New-QuietCall
$q.FilePath = 'git'
$q.ArgumentList = @('status', '--porcelain')
$q.Data = @{ Lines = 0 }
$q.OnStdOut.Add({ param($line, $runtime) $runtime.Data.Lines++ })
$q.OnStdErr = { param($line, $runtime) throw "git: $($line.Text)" }
$q.OnComplete.Add({ param($runtime) $runtime.Data.Command = $runtime.ArgvString })
$q.AsObject = $true
$result = $q.Start()
$result.Data
```

- A property that you leave at `$null` is not set: the configuration or the built-in default applies.
- `OnOutput`, `OnStdOut`, `OnStdErr`, `OnComplete` and `Listeners` start as empty lists. Add blocks to the list, or assign one block or an array.
- `Start()` checks the options as `quiet` does and stops with the same codes. The error of `Start()` wraps that of `quiet`: in a `catch` block, read the code in `$_.Exception.GetBaseException().Message`.
- The call runs in `Script` mode unless you set `Mode`. Results come back when the call ends. To receive each result of a repeated call as it completes, use `quiet` with `-Timer`, `-Watch` or `-KeyPress`.
- You can start the same call again. It then reuses the same `Data` object: set `DataFactory` instead to begin with a new one each time.

## Frame records

Without a framing option, `-OnOutput` alone receives each native block as it was read: decoded text chunks, or raw blocks with `-Encoding Bytes`. With `-OnStdOut` or `-OnStdErr`, text is [cut into lines](#read-lines). Two options choose how a stream is cut into records. Use one or the other, never both (`RecordFramingConflict`).

| Option | A record ends at | The event carries |
| --- | --- | --- |
| `-RecordDelimiter LF` | a line feed; a carriage return directly before it belongs to the line ending | `Text`, without its line ending |
| `-RecordDelimiter CRLF` | a carriage return directly followed by a line feed, and nothing else | `Text`, without the pair; a lone line feed or carriage return stays in the text |
| `-RecordByte <0..255>` | that byte, for example `0` for NUL-separated output | `Text`; with `-Encoding Bytes`, `Bytes` and `ByteCount` of one exact record |

```powershell
# One record per line, whether the tool writes LF or CRLF.
$lines = quiet -AsObject -RecordDelimiter LF -Data ([Collections.Generic.List[string]]::new()) -OnOutput {
    param($event, $runtime)
    if ($event.Stream -eq 'stdout') { $runtime.Data.Add($event.Text) }
} -OnComplete { param($runtime) , $runtime.Data.ToArray() } dotnet --list-sdks

# One record per NUL-terminated path.
$paths = quiet -AsObject -RecordByte 0 -Data ([Collections.Generic.List[string]]::new()) -OnOutput {
    param($event, $runtime)
    if ($event.Stream -eq 'stdout') { $runtime.Data.Add($event.Text) }
} -OnComplete { param($runtime) , $runtime.Data.ToArray() } git ls-files -z
```

- **`LF` reads the same lines on every platform.** A tool that writes `a`, CR, LF and one that writes `a`, LF both give the record `a`, also when the two characters arrive in different native blocks. A carriage return that no line feed follows, such as a progress redraw, is content.
- **The names are the only values.** `-RecordDelimiter` accepts `LF` and `CRLF`, in any letter case. Any other value, a literal line feed included, fails with `InvalidRecordDelimiter` before a process starts; an empty one fails with `EmptyRecordDelimiter`. `-RecordByte` accepts a whole number from 0 to 255, else `InvalidRecordByte`.
- **Line endings frame text only.** On a `Bytes` stream `-RecordDelimiter` changes nothing; `-RecordByte` is what cuts it. A byte above 127 is no text character on its own, so it needs `-StdOutEncoding Bytes` and `-StdErrEncoding Bytes` (`RecordByteRequiresBytesMode`).
- **Records never depend on how the tool flushed.** The same output cut into other native blocks gives the same records. Output that does not end with a terminator gives a last record at the end of the stream.
- **A record is read whole.** No limit applies by default: a record is as long as the tool writes it, and only the unfinished record is held in memory, so memory follows the longest record. One buffer holds at most 2 GiB.
- **`-MaxRecordBytes` is a guard you set on purpose.** With it, an unfinished record that grows larger fails the analysis with `DecodeOrFramingFailed` (`RecordTooLarge` for text, `GitRecordTooLarge` for bytes); the process is still drained. `streams.maxRecordBytes` sets the same guard for every call.

## Log output to a file

`-LogFile <path>` appends to a file, as bytes, what the callbacks of the call receive. The result stays small and the whole output stays readable afterwards.

```powershell
# The result carries a count; the file carries every line of the build.
$build = quiet -AsObject -LogFile ./build.log -RecordDelimiter LF -Data @{ Warnings = 0 } -OnOutput {
    param($event, $runtime)
    if ($event.Text -match ': warning ') { $runtime.Data.Warnings++ }
} -OnComplete { param($runtime) $runtime.Data } dotnet build

# A log needs no callback and no handler.
$restore = quiet -AsObject -LogFile ./restore.log dotnet restore
```

- **The file holds the bytes the tool wrote.** A framed record is written as UTF-8 with the terminator the tool used: a line feed, a carriage return and a line feed, or the record byte. A last record that nothing ended gets no terminator. Without framing, each decoded chunk or raw block is written as it was read. Standard output and standard error, or the merged terminal stream, follow each other in the order Core read them. Text read with `-Encoding Utf16` is written as UTF-8 too. Nothing is added: no time, no stream name.
- **Nothing else of the call changes.** `-LogFile` implies no framing and no stream mode, and the callbacks receive what they receive without it.
- **The file is appended to.** It is created when missing, a later call writes after an earlier one, and each cycle of a [Watch](../src/Core/src/Quietly/README.md#watch-a-command) adds its output. The file is handed to the operating system after every native block, so it can be read while the call runs. Give each concurrent call its own file: Windows refuses a second writer, other systems do not.
- **A relative path starts from the caller's location**, not from `-WorkingDirectory`. A [reusable script](#reusable-scripts) keeps the path as written and reads it from the location of whoever runs the script.
- **A destination that cannot be used stops the call before any process starts.** `InvalidLogFile`: the value is blank or names a directory. `LogFileParentMissing`: the directory does not exist; it is never created. `LogFileLinkRejected`: the path or one of its ancestors is a symbolic link or a junction. `LogFileWriteFailed`: the file cannot be opened.
- **A write that fails during the call fails the call.** `Error` receives one `LogFileWriteFailed` (phase `LogFile`), nothing more is written and the outcome becomes `Failed`. The tool is still read to its end and the callbacks still run.
- **The log stops with the analysis.** A record is written before the callbacks receive it. Once a callback has thrown, or a record could not be decoded or framed, nothing more is dispatched and nothing more is written: `Completeness.Analysis` is false and the file is partial.
- **A call that a handler serves logs the handler's business calls.** The file receives what Core read from each inner call of role `Business`, in order. That is the machine format the handler asked the tool for, not what the tool prints for a person. Probes and observations are not logged. A `quiet` call made from a callback is another call: it logs only with a `-LogFile` of its own.
- **A replay has nothing to log.** `-LogFile` with `-RecallId` fails with `RecallReplayCannotExecute`.
- **The file is a copy of the output.** It holds whatever the tool printed, secrets included unless [`-Redact`](#redact-output) masks them, and Quietly never deletes it.

## Redact output

`-Redact` names values that nothing of the call may show. Its callback registers a value with `$runtime.Redact(<value>, <label>)`. From then on Core writes `[REDACTED:<label>]` in its place, before any other callback, the log, a capture, a diagnostic or a delivery reads the output.

```powershell
$deploy = quiet -AsObject -Redact {
    param($event, $runtime)
    # The command line comes first, before the tool starts.
    if ($event.Stream -eq 'command') { $runtime.Redact($env:API_TOKEN, 'token') }
    # Then each line: a value found in one is masked in that line and in everything after it.
    if ($event.Text -match '^session=(\S+)') { $runtime.Redact($Matches[1], 'session') }
} -LogFile ./deploy.log -Data ([Collections.Generic.List[string]]::new()) -OnOutput {
    param($event, $runtime)
    $runtime.Data.Add($event.Text)        # 'session=[REDACTED:session]'
} -OnComplete { param($runtime) , $runtime.Data.ToArray() } my-tool deploy --token $env:API_TOKEN

$deploy.Redaction.Replacements            # values replaced in the output
$deploy.Redaction.Labels['token']         # of which under one label
```

Core works in this order on every native block:

1. It masks every registered value in the bytes, on every stream, in the [encoding](#choose-the-encoding-of-each-stream) of that stream. A value cut by two blocks is masked like any other: the end of a block that could be the start of a value waits for the bytes that settle it.
2. It decodes and [frames](#frame-records) the block.
3. It runs the [output handlers](#decode-output-before-it-is-read) registered for the tool on each record, and masks what each one produced.
4. It hands each record to `-Redact`, then masks in that record whatever the callback registered.
5. It writes the record to [`-LogFile`](#log-output-to-a-file) and to the capture of `-Recall` and `-SaveRecall`, then hands it to `-OnOutput`, `-OnStdOut` and `-OnStdErr`.

- **The callback first reads the command line.** The event has `Stream` `command` and the `Text` that `$runtime.ArgvString` shows. It runs before any process starts, a version probe of a handler included. Afterwards `$runtime.ArgvString` shows the registered values masked.
- **Then it reads each record**, with `Stream`, `Text` and `Bytes`. The `Bytes` of a text record are its UTF-8 form, whatever the encoding of the stream. A byte record that is no UTF-8 has no `Text`. `-Redact` frames text streams in lines, as `-RecordDelimiter LF` does, unless the call names a framing itself.
- **A stream without records is never handed to the callback.** That is a `Bytes` stream without `-RecordByte`. Only values registered earlier are masked there: register them on the command line event.
- **A value is masked from its registration on.** In the record being read, in every later block of every stream, in `$runtime.ArgvString` and in the `Error` messages of the call. What a callback or the log received before is not taken back. Register on the command line event every value known in advance.
- **Matching is exact, on bytes.** A `Bytes` stream is matched as UTF-8: a tool that writes UTF-16 needs `-Encoding Utf16`. Another letter case, a decomposed accent, Base64, URL or JSON escapes are other values: register each form the tool can print, or let an [output handler](#decode-output-before-it-is-read) decode the form the tool uses before Core masks the record. A line break inside a value matches a line feed and a carriage return with a line feed. A value of several lines is found in the bytes only, so register it before its first line is read.
- **The longest value wins, and overlapping values go together.** Where two values start at the same place, the longer one is replaced. Values that overlap are replaced by one marker, the one of the first, so no part of a value stays readable beside the marker of another.
- **A label is 1 to 64 letters, digits, underscores, dots or hyphens** (`InvalidRedactionLabel`). A value keeps one label; registering it again under the same label changes nothing.
- **A value is a non-empty text that no marker contains** (`InvalidRedactionValue`). `RED`, `:` or the label itself cannot be redacted, and a label whose marker would contain a registered value is refused.
- **A call tree redacts at most 256 values and 65536 bytes** of UTF-8, each line-ending form counted (`RedactionLimitExceeded`).
- **A callback that fails stops the analysis.** A callback that throws, emits output or gets a refusal from `Redact` adds `RedactCallbackFailed` (phase `Redact`) and clears `Completeness.Analysis`. The record it was reading reaches no log and no callback, nothing is dispatched after it, and the tool is still read to its end. On the command line event nothing starts at all. The message is the code of the refusal, or the type of the exception and its script line. It is never the callback's own message, which could quote the record.
- **Nested calls and handlers share the redaction.** Every `quiet` call made while the redacted call runs, from a callback or by the handler that serves it, masks the same values, and the records it frames go through `-Redact` as well. A nested call can pass a `-Redact` of its own: the caller's callback runs first, the nested one reads what it left and leaves with its call. Its command line event shows the values of the tree already masked. The values stay for the whole tree. `$runtime.Redact` works in any callback of the tree and fails with `RedactUnavailable` outside one.
- **A handler reads masked output and nothing else.** `quiet -Redact { ... } git log` masks the bytes of every call the handler makes before its parser reads them, the version probe included. The handler needs no change: see [Caller options on a handler-served call](#caller-options-on-a-handler-served-call).
- **The dashboard of `-UI` draws masked lines.** `$runtime.Ui` works as on any call. On a redacted call the dashboard draws nothing until the callback has read the command line. Then each frame shows its heading, its lanes and their keys with every value registered so far masked, in lines written earlier too. The heading names the working directory, and the one of a Watch names the command line: register on the command line event what they hold. A dashboard whose callback failed on that event draws nothing. A completed Watch frame keeps the masks of its own cycle.
- **`Redaction` on the result reports counts, never a value.** `Records`: command lines and records the callbacks read. `Replacements`: values replaced in the output. `Labels`: replacements per label, in the order of first use. Only a call that passed `-Redact` has the property, and a JSON or YAML delivery does not carry it.
- **A capture of a redacted call holds redacted output only.** `-Recall` and `-SaveRecall` retain the records of step 5, never a native block, on the call and on every call nested in it. The capture says `Redacted` and counts its markers in `Redactions`: see [Redacted captures](README-recall.md#redacted-captures). `-Redact` with `-RecallId` fails with `RecallReplayCannotExecute`. A capture replayed by a callback of a redacted call is masked like the output of a tool.
- **`Internal.Request` of the local result keeps the arguments as given.** It is never delivered or persisted.

Redaction keeps known values out of what Quietly hands out. It is no boundary against the tool:

- A value the callback did not register, or one the tool prints in a form that no output handler decodes, is shown.
- The memory of the PowerShell session and of the tool still holds the values.
- Core matches the bytes it reads. With `-Transport Pty` the tool writes to a terminal of a given width. Where a line of that terminal is full, the terminal layer of Windows, or a tool that draws for a terminal, can put a line break or cursor codes in the middle of a long value. The value is then no longer in the output as one run of bytes, and is not masked. Use the default `Pipe` transport when a value can be longer than what is left of a line, or give a wider `-TerminalSize`.
- The end of a block that could start a value is delivered late. A prompt that ends that way appears only when more output follows or the stream ends.
- A mask inside something a handler must parse, such as a number or an identifier, makes that parse fail. That is the intended outcome.

## Decode output before it is read

A tool can write a value in a form of its own: Git quotes a path that holds an accent, another tool escapes or percent-encodes a name. An output handler turns each record back into plain text or bytes before anything else reads it. A module registers one for the tool it knows, and every call that runs that tool goes through it.

```powershell
Register-QuietOutputHandler -Handler 'my-tool.v1' -Binary 'my-tool' -StdOut {
    param($event, $runtime)
    # $event.Text is the record as the handlers before this one left it; $event.Original.Text is the record of the tool.
    [uri]::UnescapeDataString($event.Text)      # the new record; return nothing to leave it as it is
} -StdErr {
    param($event, $runtime)
    if ($event.Text.StartsWith('warning: ')) { $event.Text.Substring(9) }
}

$run = quiet -AsObject -RecordDelimiter LF -Redact {
    param($event, $runtime)
    if ($event.Stream -eq 'command') { $runtime.Redact('Stéphane', 'name') }
} -Data ([Collections.Generic.List[string]]::new()) -OnOutput {
    param($event, $runtime)
    $runtime.Data.Add($event.Text)              # 'user=[REDACTED:name]' where the tool wrote 'user=St%C3%A9phane'
} -OnComplete { param($runtime) , $runtime.Data.ToArray() } my-tool whoami

Get-QuietOutputHandler my-tool                  # Id, Binary, VersionRange, Streams, in the order they run
Unregister-QuietOutputHandler -Handler 'my-tool.v1'
```

- **`-StdOut` and `-StdErr` each rewrite the records of one stream.** A handler gives one or both. The block receives the event and the runtime of the call. It returns the new record, or nothing to leave the record as it is: a text for a text record, a byte array for a byte record (`, $bytes`). One record in, one record out.
- **Handlers form a pipeline.** Every handler registered for the tool runs, in registration order. `$event.Text` or `$event.Bytes` is what the handler before it produced. `$event.Original` is the record as Core framed it, the same for every handler. `$event.State` is a hashtable that one handler keeps for one call, shared by its two blocks: use it to follow the structure of the output from one record to the next.
- **A handler reads records, so the call must frame them.** `-RecordDelimiter`, `-RecordByte`, or the line framing that `-OnStdOut`, `-OnStdErr` and `-Redact` set. A stream without records goes through no handler, and neither does the single `terminal` stream of `-Transport Pty`.
- **The result of the pipeline is what the call reads.** `-Redact`, `-LogFile`, the capture of a redacted call, `-OnOutput`, `-OnStdOut`, `-OnStdErr` and the plan of a handler all receive the last handler's record. `$runtime.OutputHandlers` names the handlers of the call, in order.
- **On a redacted call Core masks before and after each handler.** A handler receives the record with the registered values already masked, and what it returns is masked before the next handler, the `-Redact` callback and everything else read it. A value that the tool wrote in a form of its own is thus masked once the handler has decoded it, and counted in `Redaction`.
- **`-Binary` selects the tool** by the name of its executable, without extension. A handler also applies to the calls that a [handler](#callback-factories-for-companions) makes for that tool, and to the calls nested in callbacks.
- **`-Match` selects the calls.** The block receives the request and the runtime and returns one Boolean, before any version is probed. A handler that only matters under a redaction returns `$runtime.IsRedacted`.
- **`-TestVersion` selects the versions**, as it does for `Register-QuietHandler`: register several handlers for one tool, each with the versions it reads. It receives the version and returns one Boolean. The version comes from `-ProbeFactory`, which returns the `Arguments` and `Options` of the command to run, or from `-Probe`, which returns the version itself. Core probes once per executable and environment, as a call of the call that needed it, and reads the probe as the tool wrote it, through no output handler. A handler without `-TestVersion` reads every version and nothing is probed. `-VersionRange` is a text for `Get-QuietOutputHandler`.
- **A handler that fails stops the analysis.** A block that throws, emits more than one value or returns something that is no record of its kind adds `OutputHandlerFailed` (phase `Output`) with the name of the handler, and clears `Completeness.Analysis`. Its record reaches no log and no callback, and nothing is dispatched after it. On a redacted call the message is the type of the exception and its script line, never the handler's own message, which could quote what it decoded. A `-Match` or a `-TestVersion` that fails, or a probe that fails, stops the call before the tool starts (`InvocationFailed`).
- **A registration is checked when it is made.** `MissingOutputHandlerField` for a handler without `-StdOut` and `-StdErr`, or with `-TestVersion` and no probe; `OutputHandlerAlreadyRegistered` for a name in use. Registering starts no process.
- **A replay runs no output handler.** A capture of a redacted call already holds what the handlers produced. A capture of raw output holds what the tool wrote, and its replay hands that to the callbacks.
- **A handler changes what the call reads, on every call of the tool.** Decode only what is certain, leave every other record as it is, and prefer a `-Match` that limits the handler to the calls that need it. The Git companion registers `git.v1`, which reads the paths Git quotes, on redacted calls only: see its [README](../src/Git/src/Quietly.Git/README.md#options-of-the-caller-and-redaction).

## Pass a value to handlers and callbacks

Put `-HandlerArguments` before the executable. It accepts a single PowerShell value, including a string, array, hashtable, dictionary or custom object. For example, with a registered handler for `my-bin`, `quiet -HandlerArguments @("first", "argument") my-bin` passes the array to the handler and supplies zero native arguments.

Use the same option with direct callbacks. Here the listener and `-OnComplete` read the hashtable supplied to `-OnOutput`. Only `--version` goes to `dotnet`.

```powershell
$settings = @{ Label = 'SDK'; Versions = [Collections.Generic.List[string]]::new() }
$result = quiet -AsObject -HandlerArguments $settings -RecordDelimiter LF -OnOutput {
    param($event, $runtime)
    if ($event.Stream -eq 'stdout') {
        $runtime.Emit($runtime.HandlerArguments.Label, $event.Text.Trim())
    }
} -Listeners {
    param($event, $runtime)
    $runtime.HandlerArguments.Versions.Add($event.Data)
} -OnComplete {
    param($runtime)
    $runtime.HandlerArguments.Versions -join ', '
} dotnet --version
$result.Data
```

`$runtime.HandlerArguments` defaults to `$null`. The value stays local. Mutable objects are shared by reference across the callbacks and Watch cycles of the call. Nested `quiet` calls take their own value. Core excludes it from native arguments, the retained request and Recall evidence. A callback can still choose to return or emit it. Script export and offline replay reject this option.

## Callback factories for companions

A handler registered with `Register-QuietHandler` can expose `CallbackFactory` alongside the existing `Execute` contract. Core selects the handler using its binary, version and match rules, then calls the factory with the caller's runtime. The factory returns a hashtable containing `Arguments` (the exact native argument vector) and `Options` (native input, stream and analysis options such as `Data`, `OnOutput` and `OnComplete`). Core uses the resolved executable and runs the prepared request once. PowerShell invokes the scriptblocks, including closures, in the caller's runspace.

An optional `Finish` scriptblock receives the completed Core result and returns the business value. Without it, the handler result uses the native call's `Data`. Optional `Cleanup` releases factory-owned state even when validation, execution or finalization fails. A factory can also return `@{ Data = $value }` for a classified answer that requires no business process, or yield no value to delegate the form to its existing `Execute` handler. Explicit caller analysis callbacks still take the direct execution path.

A registered `ProbeFactory` returns `Arguments` and `Options` for version detection. Set `Options.Role = 'Probe'` and supply a `OnComplete` callback that returns the observed version. Core runs the probe, caches the successful version and passes it to `TestVersion` and `Match`. A legacy `Probe` callback can still provide the version directly.

A companion that needs an intermediate result can pass `@{ Arguments = $arguments; Options = $options }` to `$runtime.InvokeCompanionCommand(...)`. A factory can use it for discovery before returning the main command, and `Finish` can use it for follow-up commands selected from the main result. The call uses the resolved executable and defaults to the parent working directory and environment. The companion supplies the stream or completion scriptblocks. Core returns the complete local child result, including `Data`, `Execution` and `Completeness`. Each child contributes its sources and failures to the same parent invocation.

Collection, retention, decoding, business analysis and delivery are separate responsibilities. `-AsObject` returns a local envelope without enumerating, serializing or transferring `Data` to the engine. Inspect `Outcome`, `Execution`, `Completeness` and errors alongside the business data. JSON/YAML delivery applies item, structural and encoded-byte budgets, which `-NoBudget` lifts: see [Output budgets](#output-budgets). A delivery projection can select only the information needed by the consumer.

Nested native calls from callbacks have their own results and retain visible failures. Children inherit the measurement context, but do not implicitly inherit Recall retention or recording. After an analyzer failure, native drainage continues and `OnComplete` can finalize partial business data.

### Caller options on a handler-served call

A handler serves a call that has no `-OnOutput`, `-OnStdOut`, `-OnStdErr` or `-OnComplete` of its own. The caller keeps its options: Core applies some itself, hands some to the calls of the handler and leaves the others to the handler.

```powershell
# Requires the Git companion and a Git working tree.
$log = quiet -AsObject -LogFile ./git.log -CollectEvents -Redact {
    param($event, $runtime)
    if ($event.Stream -eq 'command') { $runtime.Redact('Zoe Kanary', 'author') }
} git log -3
$log.Data.Commits[0].Author.Name    # '[REDACTED:author]' where she wrote the commit
$log.Redaction.Replacements
```

| The option | What Core does on a handler-served call |
| --- | --- |
| `-AsObject`, `-AsJson`, `-AsYaml`, `-Projection`, `-MaxItems`, `-MaxOutputBytes` | Applies it to the caller's result |
| `-NoBudget` | Applies it to the caller's result, and tells the handler and its calls through `$runtime.NoBudget`: see [Output budgets](#output-budgets) |
| `-Context`, `-Listeners`, `-CollectEvents` | Applies it to the caller's call. A call of the handler inherits the context. It has no listener: the handler emits on the caller's runtime to be heard |
| `-HandlerId`, `-HandlerArguments` | Uses them to select the handler and to brief it |
| `-Redact` | Applies it to every call of the tree: the version probe, the calls of the handler and the calls nested in them |
| A registered [output handler](#decode-output-before-it-is-read) of the tool | Runs it on the records of every call the handler makes that it matches, before the plan reads them |
| `-LogFile` | Writes the records of the handler's `Business` calls, as the handler frames them. A probe or an observation is not logged |
| The executable, `-Environment`, `-WorkingDirectory` | Hands them to every call of the handler. A plan that names a directory or an environment of its own replaces the caller's for that call |
| `-TimeoutSeconds`, `-DrainTimeoutSeconds`, `-SuccessExitCodes`, `-MaxRecordBytes`, `-ReadBlockBytes`, `-Encoding`, `-StdOutEncoding`, `-StdErrEncoding`, `-RecordDelimiter`, `-RecordByte`, `-InputText`, `-InputBytes`, `-InputPath`, `-Interaction`, `-Transport`, `-TerminalSize`, `-CancellationFile`, `-CancellationToken` | Leaves them to the handler, which reads them in `$runtime.Request` and passes on those that suit its calls. Its README says which |
| `-UI`, `-MaxLines`, `-Timer`, `-KeyPress`, `-Watch` | Keeps them on the caller's call. The handler draws on the caller's runtime, and each watch cycle asks the handler again |
| `-OnOutput`, `-OnStdOut`, `-OnStdErr`, `-OnComplete` | Takes the direct path: the caller's callbacks read the tool, and no handler is asked |
| `-Recall`, `-SaveRecall` | Serves nothing. The call succeeds with an empty capture whose `SourceComplete` is false: the calls of the handler are not captured. Capture a tool with callbacks of your own |
| `-Script` | Refuses the call with `QuietScriptCallbackRequired`: a reusable script holds callbacks |

A handler plan frames its call in its `Options`, with `RecordDelimiter` for lines or with `RecordByte` and `Bytes` streams for exact byte records. Core cuts the records, masks them on a redacted call, and hands each one to the plan's `Output`. A handler does not cut native blocks itself: records it framed on its own would never reach `-Redact`.

A handler plan can set `Redact` in its `Options`. Its callback reads the command line of the handler's call, with the caller's values already masked, then each record after the caller's callback. Without a `-Redact` of the caller, the plan redacts its own call only, and the caller's result has no `Redaction`.

`$runtime.IsRedacted` tells a handler that its call belongs to a redacted tree. A handler that would copy native bytes somewhere Core does not read, such as a file of its own, refuses that form under redaction. A handler never masks anything itself.

A version that a redaction masked serves that call only: Core does not keep it, and probes again on the next call. A redacted call reads a kept version through the same masks, so `TestVersion` and `Match` see one text whether the version was probed or kept. A handler whose `TestVersion` cannot read a masked version does not serve the call.

## Read execution metadata in `-OnComplete`

Quietly runs `-OnComplete` after draining the output and before building the result envelope. The callback can read the final native execution snapshot in a live call, or the recorded source status in a Recall replay.

| Value | Live invocation | Recall replay |
| --- | --- | --- |
| Command and arguments | `$runtime.ArgvString` | `$runtime.ArgvString` |
| Observed exit code | `$runtime.Execution.ExitCode` | `$runtime.Recall.SourceStatus.ExitCode` |
| Code requested through `.Exit(int)` | `$runtime.Execution.RequestedExitCode` | Unavailable |
| Replay flag | `$runtime.IsRecall` is `$false` | `$runtime.IsRecall` is `$true` |

The observed exit code can be `$null` if it was unavailable or the capture did not record it. `ArgvString` can also be `$null` when the capture has no command text. After the call returns, `$result.ExitCode` exposes the observed or recorded code directly.

Use the same completion callback for a live capture and a replay.

```powershell
$complete = {
    param($runtime)

    $exitCode = if ($runtime.IsRecall) {
        $runtime.Recall.SourceStatus.ExitCode
    } else {
        $runtime.Execution.ExitCode
    }

    [pscustomobject]@{
        Command = $runtime.ArgvString
        ExitCode = $exitCode
        IsRecall = $runtime.IsRecall
    }
}

$live = quiet -AsObject -Recall -OnComplete $complete git --version
$replay = Invoke-QuietRecall -InputObject $live -OnComplete $complete
$live.Data
$replay.Data
```

## Stop a running child from a callback

Call `$runtime.Exit(0)` from `-OnOutput`, `-OnStdOut` or `-OnStdErr` when the native command has produced enough information. Quietly terminates the owned process tree, drains pending output and runs `-OnComplete` once. The callback can keep running after the call returns.

The first stop request applies while the child is running. If the child has already exited, Quietly uses its natural status. When the stop request applies, Quietly compares `RequestedExitCode` with `-SuccessExitCodes` to determine `Outcome`, and `Completeness.Source` is false. The system-reported `ExitCode` remains available and can differ from `RequestedExitCode`. If you share an output callback with Recall, check `!$runtime.IsRecall` before calling `.Exit()`.

## Invocation modes

| Mode | Delivery | Dashboard |
| --- | --- | --- |
| `Agent` | JSON by default, YAML with `-AsYaml` | Off by default |
| `User` | YAML by default | On by default |
| `Script` | PowerShell object by default | Off by default |

Direct calls at an interactive PowerShell console prompt choose `User` when `-Mode` is omitted.
Scripts, nested calls and non-interactive calls choose `Script`. Use `-Mode Agent` to receive a bounded
JSON or YAML delivery. Explicit format switches take precedence in `User` and `Script`. To collect
Recall evidence, supply `-AsObject` explicitly in `Script` or `User` mode.

```powershell
quiet -Mode Agent -Data @{ Version = '' } -OnStdOut {
    param($event, $runtime)
    $runtime.Data.Version += $event.Text
} -OnComplete {
    param($runtime)
    @{ Version = $runtime.Data.Version.Trim(); Command = $runtime.ArgvString }
} dotnet --version
```

## Anatomy of a result

`-AsObject` returns a local envelope. Check it before trusting `Data`:

| Field | Question it answers | Typical values |
| --- | --- | --- |
| `Outcome` | Did the invocation do its job? | `Success`; `Failed` (for example, a non-success exit code or failed analysis); `Unsupported` (no compatible handler for the requested business command; a version probe may have run) |
| `ExitCode` | Which exit status did the system report? | Integer, or `null` when no single native exit was observed |
| `RequestedExitCode` | Which status did the callback supply to stop the child? | Integer for an applied stop request, otherwise `null` |
| `Execution` | What happened to the native process? | Native exit code, timing, `EffectStatus`, `State`, issues |
| `Completeness.Source` | Was the native output fully read? | `True`, or `False` when drainage was interrupted |
| `Completeness.Analysis` | Did the analyzer see every record and finish? | `True`, or `False` after a callback failure |
| `Error` | Which structured error codes were raised? | Empty on success; for example `HandlerNotFound` |
| `Data` | The business result built by your callbacks or a handler | Whatever `-OnComplete` returned |
| `Events` | Optional business-event snapshot | Present only with `-CollectEvents`; ordered values passed to `$runtime.Emit(...)` |

### Handle success and failure

On a local result, `.OnSuccess({ param($r) ... })` and `.OnFailure({ param($r) ... })` run the matching action and return the same result for chaining. The default requires `Outcome = 'Success'`, complete source and analysis, and an empty `Error` array.

```powershell
$r.OnFailure({ throw 'IncompleteResult' }).Data
```

Use `.AsSuccessWhen({ param($r) ... })` or `.AsFailureWhen({ param($r) ... })` to supply a custom classification. Each predicate receives the result and must return exactly one Boolean. With only a success rule, false selects failure. With only a failure rule, false selects success. When both are set, a true failure rule takes precedence. Otherwise the success rule decides.

```powershell
# Requires the Git companion and a Git working tree.
$status = quiet -AsObject git status
$checked = $status.AsSuccessWhen({
    param($r)
    $r.Outcome -eq 'Success' -and $r.Completeness.Source -and
        $r.Completeness.Analysis -and $r.Error.Count -eq 0
}).AsFailureWhen({
    param($r)
    $null -ne $r.Data -and $r.Data.AnswerComplete -eq $false
}).OnSuccess({
    param($r)
    Write-Verbose "Read status for $($r.Data.Branch)"
}).OnFailure({
    param($r)
    throw "Git status failed or was incomplete ($($r.Outcome))"
})
$checked.Data | Select-Object Branch, Counts
```

The first action evaluates the rules. Subsequent actions use that decision until a rule setter replaces a predicate. Use `.Success(...)` or `.Succes(...)` as aliases for `.OnSuccess(...)`, and `.Failure(...)` as an alias for `.OnFailure(...)`. Actions receive the original envelope and their success-stream output is discarded. A thrown predicate or action error reaches the caller. The rules and decision are local to the object and leave the recorded outcome, execution and completeness intact. These methods also work on local Recall replay results.

The [agent failure table](../docs/agents/AGENTS.md) lists what to do for each non-success observation.

## Output budgets

`quiet` has two sides. What a tool writes is its input: it is read whole, whatever its size. What `quiet` hands back is its output, and only the output has budgets. A handler turns a large input into a small answer; the budgets bound that answer, never what the handler reads.

| The budget | Default | What it bounds |
| --- | --- | --- |
| `-MaxItems`, `delivery.maxItems` | 20 | The entries shown of each list and each map of a JSON or YAML delivery. `Truncation.Omitted` counts the rest |
| `-MaxOutputBytes`, `delivery.maxOutputBytes` | 4096 | The UTF-8 size of the delivery. A larger one is replaced by a reduced document without `Data`, whose `Truncation.Reason` is `OutputBudget` |
| One text | 2048 characters in `Data` and `Events`, 256 in `Error` | A longer text ends with `…` |
| The structure | 512 values | A larger structure ends with `[StructureLimit]`. A YAML document over 4096 values fails with `YamlStructureLimit` |
| The projection of a handler | Its README says | What a handler summarizes, such as the digest of `git status` |

The local object of `-AsObject` is never cut: the budgets apply when a result is formatted as JSON or YAML.

`-NoBudget` lifts all of them for one call. Use it when the answer is large on purpose, for example to list every changed file of a repository that holds thousands.

```powershell
# Requires the Git companion and a Git working tree.
quiet -AsJson git status              # at most 4096 bytes: a status of many changes is reduced, `Truncation` says so
quiet -AsJson -NoBudget git status    # every changed file, whatever their number
```

- `-NoBudget` is one switch for the whole call. With `-MaxItems` or `-MaxOutputBytes` it is refused with `NoBudgetConflict`: a budget is set or lifted, not both.
- `$runtime.NoBudget` tells a handler the caller's choice. It is true in the call and in the calls the handler makes for it. A handler that summarizes lists everything instead. A call nested in a callback is another call, with a choice of its own.
- A `-Projection` receives the choice as `NoBudget` in its second argument, next to `MaxItems` and `MaxOutputBytes`.
- `ConvertTo-QuietJson`, `ConvertTo-QuietYaml` and `Out-QuietResult` accept `-NoBudget` for a result that is already there.
- The guard on nesting stays: a structure deeper than the delivery can show still ends with `[StructureLimit]`.
- Lifting the budgets is a choice about size. A delivery of several megabytes costs the reader as many tokens.

## Callback pitfalls

`-Listeners` accepts one scriptblock or an array of scriptblocks. Call `$runtime.Emit($kind, $data)` from
`-OnOutput`, `-OnComplete` or a handler to invoke every listener with `(event, runtime)`
in registration order. Listener callbacks produce no pipeline output. A failing listener is disabled for
that call and adds `ListenerFailed` to `Error`; other listeners and business analysis continue. Events
are transient by default: `$runtime.Events` remains empty and the result omits `Events`.
Pass `-CollectEvents` explicitly to retain the emitted objects locally, including without listeners.
The finished result receives an array snapshot, not the mutable runtime list. Collection has no
automatic item cap, so select only the business events you need. It never records raw native output.
Nested calls have their own listeners and collection settings; collection is not inherited.
JSON/YAML deliveries include `Events` only when requested, apply `MaxItems`, and report omitted
items without altering the local array. Live listeners and UI do not require collection.

Each emission creates a `Quietly.Event` object with `Type = $kind` and `Data = $data`.
The type is a caller-defined string; Data can be a custom object, dictionary, array, scalar or null.
Listeners and collection receive the same envelope. Data stays local by reference, without
enumeration or serialization during emission. Read payload fields through `$event.Data`.

```powershell
# Inside an OnOutput or OnComplete callback:
$runtime.Emit('Progress', [pscustomobject]@{ File = 'rapport.txt'; Percent = 75 })
# A listener receives: $event.Type == 'Progress', $event.Data.Percent == 75
```

`-UI` and `-UI:$false` override the mode's dashboard setting. The enabled dashboard provides
`$runtime.Ui.Write($event, $lane)` and `$runtime.Ui.NewLine($lane)`. `-MaxLines` selects a positive
history depth per lane when the dashboard is enabled. Call `Ui.Write` to display an emitted event.
The [Vagrant companion](../src/Vagrant/src/Quietly.Vagrant/README.md)
supplies both event emission and per-machine presentation.

- **Options precede the executable.** `quiet -AsObject -C label git status`: Quietly options first, native arguments after, verbatim. For an exact argument vector use `-FilePath` and `-ArgumentList`.
- **Emit nothing from `-OnOutput`.** Incidental pipeline output is an error. Discard method return values with `[void]`.
- **Return at most one value from each `-OnComplete` block.** Use the unary comma (`,$array`) to return an array as a single value.
- **Know how records are cut.** `-OnStdOut` and `-OnStdErr` [read lines](#read-lines). `-OnOutput` alone receives chunks: set `-RecordDelimiter LF` for line-oriented tools, or `-RecordByte` for another separator: see [Frame records](#frame-records).
- **Register a secret before it is read.** [`-Redact`](#redact-output) masks a value from its registration on: register on the `command` event what is known in advance.
- **Fail on unknown records.** Throw instead of guessing; an analyzer failure is reported through `Completeness.Analysis`.
- **Callbacks must cooperate with cancellation.** A timeout stops the native process, but cannot forcibly interrupt a blocked PowerShell callback.

## Reusable scripts

Generated native calls preserve explicit `-CollectEvents` values. Offline Recall analysis retains its separate Data/cursor contract; it does not accept this native-invocation collection option.

`quiet -Script ./Tool.ps1 ...` writes a readable call definition instead of running it. See the [Core module README](../src/Core/src/Quietly/README.md#reusable-scripts-and-business-factories) for the rules and limits.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
