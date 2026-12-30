# Troubleshooting Quietly results

Always read the envelope before the data: `Outcome`, `Execution`, `Completeness.Source`,
`Completeness.Analysis` and `Error`. Never retry automatically; a failed command may have had an
effect. Deliver diagnostics with `Out-QuietResult $result -MaxItems 8 -MaxOutputBytes 4096`.

## Symptoms

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Outcome` is `Unsupported`; `Error[0].Code` is `HandlerNotFound` (phase `Resolve`) | No registered handler matched. A version probe can run before this rejection. The business command did not run. | Check the loaded module, version and exact form with [handler selection and diagnostics](../README-companion-handler-selection.md#diagnose-a-rejected-call). See the [direct callback example](non-git-example.md) to run with your own parser. |
| `Outcome` is `Failed`, `Execution.Native.ExitCode` is non-zero, both `Completeness` flags true | The native command itself failed; the analysis ran on its output | Read the executable's documented exit codes. Declare `-SuccessExitCodes` only for codes it documents as success |
| `Outcome` is `Success` but `Completeness.Analysis` is false | The analyzer did not see all records, or `-OnComplete` did not run to the end | Treat the data as unusable. Fix the parser, then run a fresh observation |
| `Completeness.Source` is false | Native output was not fully drained (timeout, cancellation, buffer limit) | Do not present the data as complete. Rerun only when repeating is safe |
| Exception `RecallRequiresExplicitAsObject` | `-Recall` or `-SaveRecall` used without `-AsObject` | Add `-AsObject`; both are only valid with an object result |
| Exception `InvalidRecordDelimiter` | `-RecordDelimiter` received something other than the names `LF` or `CRLF`, such as a literal line feed | Write `-RecordDelimiter LF` for lines. Split on another separator with `-RecordByte`, for example `-RecordByte 0` for NUL. Save again a reusable script that holds the old value |
| Exception `RecallRecordDelimiterUnsupported` on a replay | The capture was recorded with a delimiter that is no line ending | Replay with `-RecordDelimiter LF` or `CRLF`, with `-RecordByte`, or with `-RecordDelimiter $null` for unframed chunks |
| Exception `InvalidLogFile`, `LogFileParentMissing` or `LogFileLinkRejected` | `-LogFile` is blank or names a directory, its directory does not exist, or the path goes through a symbolic link or a junction. The tool did not run | Name a file in an existing directory by its real path. A relative path starts from your location, not from `-WorkingDirectory` |
| `LogFileWriteFailed`, as an exception or in `Error` with `Outcome` `Failed` | As an exception: the file could not be opened and the tool did not run. In `Error` (phase `LogFile`): a write failed during the call, the tool ran to its end and the file is incomplete | Free the file or the disk. Check the effect of the command before repeating it |
| `RedactCallbackFailed` in `Error` (phase `Redact`), `Completeness.Analysis` false | The `-Redact` callback threw, emitted output or registered a refused value. Its record was dropped and nothing was dispatched after it; on the `command` event the tool did not run | Read the code in the message (`InvalidRedactionLabel`, `InvalidRedactionValue`, `RedactionLimitExceeded`, `CallbackUnexpectedOutput`) or the script line it gives. The callback's own message is withheld. Discard method results with `[void]` |
| `Recall.SourceComplete` false after a redacted call that read the tool to its end | The analysis failed: a redacted capture retains nothing after a failed callback or decoder | Fix the failure reported in `Error` and run the call again |
| A value registered with `$runtime.Redact` still shows | It was registered after that record was delivered, the tool printed it in another form, or the stream has no records for the callback to read | Register known values on the `command` event, register each form the tool prints or register an output handler that decodes it, and see [Redact output](../README-streaming.md#redact-output) |
| `OutputHandlerFailed` in `Error` (phase `Output`), `Completeness.Analysis` false | An output handler registered for the tool threw or returned something that is no record. The message starts with its name. Its record was dropped and nothing was dispatched after it | Fix the handler, or remove it with `Unregister-QuietOutputHandler`. `Get-QuietOutputHandler <tool>` lists those that run. See [Decode output before it is read](../README-streaming.md#decode-output-before-it-is-read) |
| A record differs from what the tool wrote | An output handler registered for the tool rewrote it. `$runtime.OutputHandlers` names the handlers of the call | Read `$event.Original` in a handler of your own, or unregister the handler |
| `RedactUnavailable` in a callback failure | `$runtime.Redact` was called in a call tree without `-Redact` | Pass `-Redact` to the call |
| `BlobArtifactRefusedUnderRedact` on `git show <revision>:<path>` | The Git handler returns an exact copy of the blob as a file, which a redacted call cannot give | Read the blob with `-OnOutput` under `-Redact`, or run the form without `-Redact` |
| A handler result is `Failed` with a parser code under `-Redact` only | A registered value also occurs in something the handler must parse, such as an object ID | Register a more specific value. The mask is not a defect of the handler |
| `Recall` is empty with `SourceComplete` false after `quiet -Recall git status` or another handler-served call | A handler makes the native calls, and none of them is captured | Capture a tool with `-OnOutput` or `-OnComplete` of your own: see [caller options](../README-streaming.md#caller-options-on-a-handler-served-call) |
| A JSON or YAML delivery shows part of the result: `Truncation.Applied` is true, a value reads `[StructureLimit]`, a text ends with `…`, or `Data` is null with `Truncation.Reason` `OutputBudget` | The output budgets bounded the delivery. The tool was read whole, and the local object of `-AsObject` holds everything | Select what you need with `-Projection`, raise `-MaxItems` or `-MaxOutputBytes`, or lift every budget of the call with `-NoBudget`: see [Output budgets](../README-streaming.md#output-budgets) |
| Exception `NoBudgetConflict` | `-NoBudget` was combined with `-MaxItems` or `-MaxOutputBytes` | Set the budgets or lift them, not both |
| Exception `YamlStructureLimit` on a YAML delivery | The document holds more than 4096 values and no budget cut it first, as with a large `-MaxItems` | Deliver less with `-Projection`, or pass `-NoBudget` |
| `DecodeOrFramingFailed` with `RecordTooLarge` or `GitRecordTooLarge` | A record grew over `-MaxRecordBytes` or `streams.maxRecordBytes`. That guard is yours: there is none by default | Raise or remove the guard |
| Parser throws (for example `InvalidGitCommitCount`, `InvalidDotnetSdkRecord`) | A record did not match the documented format | Read the executable's help or format documentation again; do not loosen the parser to skip records |
| `-OnComplete` result has the wrong shape | A callback returned more than one value, or an array was unrolled | Return one object; return an array with the unary comma (`,$array`) |
| Callback output appears in the pipeline | `-OnOutput` emitted a value (a method return, for example) | Use `[void]` on calls whose result is discarded |
| `Invoke-QuietRecall` stops on missing ranges | The retention budget dropped bytes | Rerun with a larger `-RecallMaxBytes`, or pass `-AllowPartial` and report the result as partial |
| A saved Recall cannot be found | Wrong `-RecallRoot`, or `-RecallName` used as an identity | Use `RecallId` as the identity; a name is only a searchable label |
| Exception `EngineCommunicationFailed: …; exit=…; stderr=…` | The isolated engine (`engine.hosting: Process`) ended. `exit=0x80008096` (150 on Linux) means that no .NET 11.0 runtime is installed for this architecture | Read the `stderr` part. Install a .NET 11.0 runtime or use `Auto` hosting. Check the effect of the interrupted command before repeating it |
| `$result` is gone in a later tool call | Each completed shell call started a new PowerShell process | Keep one process alive ([persistent-shell.md](persistent-shell.md)) or use `-SaveRecall` |
| Telemetry or Recall files appear in the wrong place | `QUIETLY_CONFIG_DIRECTORY` alone does not relocate default storage | Set the database and Recall root in `config.yaml` and reload with `Import-QuietlyConfiguration` |

## Loading problems

- **Wrong module version loaded.** Check `(Get-Module Quietly).Path`. Do not
  accept an older installed release silently; import the selected source module explicitly.
- **Legacy modules in the process.** Do not mix Quietly releases or load archived OPumper modules in the
  same process; they share public command names. Start a new process.
- **Hosting.** Leave `engine.hosting` at `Auto`. A CLR 11+ process selects the `net11.0` build;
  an older CLR fails with `ManagedEngineRequiresNet11OrLater`, and Git's parser with
  `GitParserRequiresNet11OrLater`. `Get-QuietEngine` reports the host actually used.
- **Binaries stale or missing.** Import does not compile C#. Rebuild with the repository's
  `scripts/Build-Workspace.ps1`, then start a fresh PowerShell process.

## What not to do

- Do not re-run a mutating command to see whether it worked.
- Do not enumerate or serialize `Internal`, callback objects or retained native evidence.
- Do not treat a zero exit code as proof of complete analysis.
- Do not enable retries, hooks, network access or profile changes to work around a failure; the
  engine grants none of them.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
