---
name: quiet-cli
description: Use when running a native command (git, dotnet, or any executable) from PowerShell through the `quiet` alias to get a typed business object instead of raw output; covers bounded JSON/YAML delivery, measured gains and Recall evidence for reanalysis.
---
# Quietly: agent instructions

`quiet` runs a native command and turns its output into a caller-local business object: typed data
plus the evidence that it is complete. Source and issues: <https://github.com/serard-lab/Quietly>.
Use `Get-Help <command> -Full` for command help and `Get-Command -Module Quietly` to list the Core commands.

This file is the whole production contract. It is not the Quietly repository's maintenance rules.

## Rules

1. Before executing, define the question, the business data required and the smallest useful delivery. Keep unknown measurements unknown.
2. Use PowerShell Core 7.7+ with its normal profile and UTF-8 initialization. Import `Quietly` once per process. Do not mix Quietly releases or archived OPumper modules in the same process.
3. Read the executable's help or official format documentation before writing a parser. A handler listed in the inventory is not proof that a variant or platform is supported.
4. Run native commands through `quiet` with a registered handler or an explicit `-OnOutput`, `-OnStdOut`, `-OnStdErr` or `-OnComplete` callback. CI orchestration and read-only streaming monitors keep their host's documented exceptions.
5. Set `-WorkingDirectory`. Quietly options precede the executable; native arguments follow verbatim. Use `-FilePath` and `-ArgumentList` for exact argument vectors. Read lines with `-RecordDelimiter LF` (or `CRLF` for strict pairs): each record is one line without its line ending, also when the tool writes CRLF. Split on another byte, such as NUL, with `-RecordByte 0`.
6. Use `-Mode Agent` for bounded JSON or `-Mode Agent -AsYaml` for YAML, with the dashboard off by default. For local analysis, use `-Mode Script -AsObject` and keep the result in a named variable. Before using `Data`, check `Outcome`, `Completeness.Source`, `Completeness.Analysis`, `Error` and business scope.
7. Store business data in `runtime.Data`. Use `[void]` to discard return values from stream callbacks. `-OnComplete` returns at most one value. Use the unary comma to return an array as one value. With `-OnStdOut` or `-OnStdErr` and no `-RecordDelimiter`, each text event is one line. Streams are read as UTF-8; `-Encoding`, `-StdOutEncoding` and `-StdErrEncoding` accept `Utf8`, `Utf16` or `Bytes`. The four callback options take one block or several, run in order; each `-OnComplete` block reads the `Data` the previous one returned. Callbacks can inspect `$runtime.Mode` and `$runtime.ArgvString`. Pass a local value with `-HandlerArguments` for handlers, callbacks and listeners to read as `$runtime.HandlerArguments`. Throw when a record cannot be parsed.
8. Deliver bounded views with `Out-QuietResult` or `ConvertTo-QuietJson`. Never dump `Internal`, callback objects or native evidence. `-AsObject` alone saves nothing on delivery.
9. Results live in the PowerShell process. Use one persistent process when the client allows it; otherwise keep each call self-contained, or use Recall to survive the process.
10. Preserve failures and incomplete evidence. Never retry automatically or repeat a mutation whose effect is unknown. A suggestion is not an authorization.
11. No installation, profile change, hook, network access, push or publication is authorized by Quietly. Follow the host project's test and monitoring rules.
12. Run `Add-QuietAgentInstruction` only when the user asks to install these instructions; it writes files. Preview with `-WhatIf`.

## Commands

| Purpose | Commands |
| --- | --- |
| Run | `Invoke-Quietly` (alias `quiet`), `New-QuietCall` (the same options as properties, then `.Start()`) |
| Deliver | `Out-QuietResult`, `ConvertTo-QuietJson`, `ConvertTo-QuietYaml` |
| Handlers | `Register-QuietHandler`, `Get-QuietHandler`, `Unregister-QuietHandler`, `Register-QuietOutputHandler`, `Get-QuietOutputHandler`, `Unregister-QuietOutputHandler`, `New-QuietModule`, `New-QuietByteRecordFramer` |
| Recall (evidence) | `Get-QuietRecall`, `Invoke-QuietRecall`, `New-QuietRecallReference`, `Save-QuietRecall`, `Get-QuietSavedRecall`, `Export-QuietRecall`, `Import-QuietRecall` |
| Measure | `Get-QuietlyGain`, `Repair-QuietlyMeasurementPrivacy` |
| Configuration | `Get-QuietlyConfiguration`, `Test-QuietlyConfiguration`, `New-QuietlyConfiguration`, `Import-QuietlyConfiguration` |
| Engine | `Get-QuietEngine`, `Stop-QuietEngine` |
| Instructions | `Get-QuietAgentInstruction`, `Add-QuietAgentInstruction` |

- **Recall.** Ordinary streaming keeps no native output. `-Recall -AsObject` retains bounded in-memory evidence;
  `-SaveRecall -AsObject` writes a durable journal identified by `RecallId`. `Invoke-QuietRecall` re-runs new
  callbacks over that evidence without executing the command. Partial evidence needs `-AllowPartial` and must be
  reported as partial. `-Recall` and `-SaveRecall` require explicit `-AsObject`. Durable evidence and ZIP
  exports include the original command text, which can contain sensitive arguments.
- **Log.** `-LogFile <path>` appends the bytes the tool wrote to a file, with or without callbacks, and keeps the delivery small. The path is relative to your location and its directory must exist. The file is a copy of the output and can hold secrets.
- **Redact.** `-Redact { param($event, $runtime) ... }` runs on the command line (`Stream` `command`), then on each line. `$runtime.Redact($value, 'label')` replaces the value by `[REDACTED:label]` from then on, in every callback, the log, `Error`, nested calls and the calls of a handler (`quiet -Redact { ... } git log`). Register known secrets on the `command` event. It masks only what you register, in the form the tool prints: an output handler of the tool (`Register-QuietOutputHandler`, such as the Git companion's `git.v1` for quoted paths) decodes each record before the mask. `-Recall` and `-SaveRecall` then capture redacted output only (`Recall.Redacted`).
- **Budgets.** A tool is read whole, whatever it writes. Only a JSON or YAML delivery is bounded (20 items per list, 4096 bytes); `Truncation` says what was left out. Select with `-Projection` first. `-NoBudget` lifts every budget of one call, for an answer that is large on purpose (`quiet -AsJson -NoBudget git status` lists every changed file), and excludes `-MaxItems` and `-MaxOutputBytes`.
- **Gains.** `Get-QuietlyGain` reports measured volumes only; native tokens and unmeasured sizes stay unknown. Byte savings are not an API bill.
- **Configuration.** `QUIETLY_CONFIG_DIRECTORY` selects the directory holding `config.yaml`. Keep `engine.hosting` at `Auto`. A disposable configuration must also relocate the database and Recall root.
- **Handlers.** `New-QuietModule` generates a business module with its test companion. Reusable executable semantics belong there, not in ad hoc callbacks.

## Examples

Each example runs against a Git repository with at least one commit. `$repository` is its path.

One typed fact: the commits reachable from HEAD.

<!-- quiet-example: commit-count -->
```powershell
# Objective: Count commits reachable from HEAD in the selected repository.
$countOutput = {
    param($event, $runtime)
    if ($event.Stream -ne 'stdout') { return }
    $value = 0L
    if (![long]::TryParse($event.Text.Trim(), [ref]$value) -or $value -lt 0) {
        throw 'InvalidGitCommitCount'
    }
    $runtime.Data.Value = $value
    $runtime.Data.Records++
}
$countComplete = {
    param($runtime)
    if ($runtime.Data.Records -ne 1) { throw 'ExpectedOneGitCommitCount' }
    [pscustomobject]@{ Revision = 'HEAD'; ReachableCommits = $runtime.Data.Value }
}
$count = quiet -AsObject -C history-size -WorkingDirectory $repository -RecordDelimiter LF -Data @{ Value = 0L; Records = 0 } -OnOutput $countOutput -OnComplete $countComplete -FilePath git -ArgumentList @('rev-list', '--count', 'HEAD')
```

Require complete evidence before using it:

<!-- quiet-example: check-count -->
```powershell
# Objective: Require complete evidence before using the commit count.
if ($count.Outcome -ne 'Success' -or !$count.Completeness.Source -or !$count.Completeness.Analysis -or $count.Error.Count) {
    Out-QuietResult $count -MaxItems 5 -MaxOutputBytes 4096
    throw 'CommitCountIncomplete'
}
$commitCount = $count.Data.ReachableCommits
```

Structured data with a delimiter, a bounded scope and a projection that limits what is delivered:

<!-- quiet-example: recent-commits -->
```powershell
# Objective: Build typed commit objects for a bounded release-review scope.
$commitOutput = {
    param($event, $runtime)
    if ($event.Stream -ne 'stdout') { return }
    $fields = $event.Text.Split([char[]]@([char]9), 3, [StringSplitOptions]::None)
    if ($fields.Count -ne 3 -or $fields[0] -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
        throw 'InvalidGitReviewRecord'
    }
    [void]$runtime.Data.Commits.Add([pscustomobject]@{
        ObjectId = $fields[0]
        AuthoredAt = [DateTimeOffset]::ParseExact($fields[1], [string[]]@('yyyy-MM-ddTHH:mm:sszzz', "yyyy-MM-ddTHH:mm:ss'Z'"), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
        Subject = $fields[2]
    })
}
$commitComplete = {
    param($runtime)
    [pscustomobject]@{ Revision = 'HEAD'; ReturnedCommits = $runtime.Data.Commits.Count; Commits = $runtime.Data.Commits.ToArray() }
}
$reviewProjection = { param($data, $budget) [pscustomobject]@{ ReturnedCommits = $data.ReturnedCommits; Changes = @($data.Commits | Select-Object ObjectId, Subject) } }
$recent = quiet -AsObject -Projection $reviewProjection -C release-review -WorkingDirectory $repository -RecordDelimiter LF -Data @{ Commits = [Collections.Generic.List[object]]::new() } -OnOutput $commitOutput -OnComplete $commitComplete -FilePath git -ArgumentList @('log', '--max-count=50', '--format=%H%x09%aI%x09%s', 'HEAD')
if ($recent.Outcome -ne 'Success' -or !$recent.Completeness.Source -or !$recent.Completeness.Analysis -or $recent.Error.Count) { throw 'ReleaseReviewIncomplete' }
```

Deliver bounded JSON or YAML from the retained object, without running Git again. Check `Truncation` in a delivery:

<!-- quiet-example: bounded-deliveries -->
```powershell
# Objective: Deliver the same observed result in bounded JSON and YAML forms.
$json = Out-QuietResult $recent -AsJson -MaxItems 5 -MaxOutputBytes 4096
$yaml = Out-QuietResult $recent -AsYaml -MaxItems 5 -MaxOutputBytes 4096
$compactJson = ConvertTo-QuietJson $recent -MaxItems 5 -MaxOutputBytes 4096
```

## When a result is not Success

| Observed | Meaning | Do |
| --- | --- | --- |
| `Outcome` `Unsupported`, `Error[0].Code` `HandlerNotFound` | No handler matched. A version probe may have run. The requested business command did not run. | Check `Get-QuietHandler -Binary <name>`, the version and argument form. Use explicit analysis callbacks for direct execution. |
| `Outcome` `Failed`, `Execution.Native.ExitCode` non-zero | The native command failed | Read its documented exit codes; declare `-SuccessExitCodes` only for documented successes |
| `Completeness.Source` or `.Analysis` false | Output not fully drained, or the analyzer did not finish | Treat `Data` as unusable; fix the parser, then observe again |
| Exception `RecallRequiresExplicitAsObject` | `-Recall` or `-SaveRecall` without `-AsObject` | Add `-AsObject` |
| Wrong module path, or binaries missing | A stale release is loaded, or the C# engine is not built | Check `(Get-Module Quietly).Path`. For a source checkout, rebuild and start a fresh process |

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](https://github.com/serard-lab/Quietly/blob/HEAD/CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
