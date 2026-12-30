<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../../../icons/Quietly-midnight.svg" />
    <source media="(prefers-color-scheme: light)" srcset="../../../../icons/Quietly.svg" />
    <img src="../../../../icons/Quietly.svg" alt="Quietly logo" width="150px" />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly Git

The Git companion gives [Quietly](../../../../README.md) reusable handlers for commands such as `git status`, `git log` and `git diff`. Scripts and agents can read structured results without writing their own parsers.

**Preview.** Qualification varies by command, version and platform. [Coverage and limits](#coverage-and-limits)

## Installation

Use PowerShell Core 7.7+ and install Git separately. To install a published package from PowerShell Gallery, including previews, run the following in PowerShell.

```powershell
Install-PSResource -Name Quietly.Git -Prerelease -Repository PSGallery -Scope CurrentUser
Import-Module Quietly.Git -ErrorAction Stop
```

The package requires `Quietly` with the companion command contract. If import reports `QuietCompanionCommandContractRequired`, update Core and import both modules in a fresh session. [Gallery details](../../../../docs/README-PSGallery.md#companion-packages)

For a [built source checkout](../../../../README.md#from-a-source-checkout), open a fresh PowerShell session at the repository root and load both local modules.

```powershell
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -ErrorAction Stop
Import-Module ./src/Git/src/Quietly.Git/Quietly.Git.psd1 -ErrorAction Stop
```

## Quick start

Run this from a Git working tree to inspect the outcome, branch and change counts.

```powershell
$result = quiet -AsObject git status
$result.Outcome
$result.Data | Select-Object Branch, Counts, AnswerComplete
```

Before basing an automated decision on the result, check `Outcome`, `Completeness`, `Error` and `Data.AnswerComplete`. [Streaming and result contract](../../../../docs/README-streaming.md)

The local result also includes entries, upstream state, in-progress operations and a compact `Digest`.
Use `quiet -Timer 200ms git status` at an interactive prompt to monitor the working tree,
`quiet -KeyPress git status` to refresh when you press a key, or
`quiet -Watch . -WatchSkip .git/ git status` to refresh when a file changes. Press Ctrl+C to stop.
[Watch options](../../../Core/src/Quietly/README.md#watch-a-command) · [Status details and measured scenarios](../../../../docs/audits/2026-11-14-git-status-states-profiles.md)

## Read a tree and a blob

From a Git working tree with a committed `README.md`, inspect its tree entry and then read the corresponding blob. Choose another committed path by changing `$path`.

<!-- git-example:blob -->
```powershell
$path = 'README.md'
$tree = quiet -AsObject -FilePath git -ArgumentList @('ls-tree', 'HEAD', '--', $path)
[void]$tree.OnFailure({ throw 'Could not read the committed tree' })
if ($tree.Data.Entries.Count -ne 1 -or $tree.Data.Entries[0].Type -cne 'blob') {
    throw 'Expected one committed blob'
}

$blob = quiet -AsObject -FilePath git -ArgumentList @('show', ('HEAD:' + $path))
$artifact = $blob.Data.Artifact
try {
    [void]$blob.OnFailure({ throw 'The blob artifact is incomplete' })
    if (!$artifact.Complete) { throw 'The blob artifact is incomplete' }
    $hash = (Get-FileHash -LiteralPath $artifact.Path -Algorithm SHA256).Hash
    if ($hash -cne $artifact.SHA256) { throw 'Artifact content changed' }
    [pscustomobject]@{ Bytes = $artifact.Bytes; SHA256 = $hash }
} finally {
    if ($artifact) { Remove-QuietGitArtifact -Artifact $artifact }
}
```

`show` returns an owned file with the exact requested output for a blob, including any transformations Git was asked to apply. Keep and release the descriptor in the originating module session. Read or stream the file before release. [Command forms and result fields](../../../../docs/README-git-command-reference.md)

## Options of the caller and redaction

The options of `quiet` keep their meaning in front of `git`. Core applies `-Listeners`, `-CollectEvents`, `-Context`, `-LogFile`, `-Redact` and the delivery options, as on any call. The handlers pass `-TimeoutSeconds` and `-Environment` to every Git process they start. The command itself also receives `-DrainTimeoutSeconds`, `-ReadBlockBytes`, `-InputText`, `-InputBytes`, `-InputPath`, `-Interaction`, `-Transport`, `-TerminalSize`, `-CancellationFile`, `-CancellationToken` and `-MaxRecordBytes`. The handlers choose framing, stream modes and success exit codes themselves, and set no limit on what Git writes. `-Recall` and `-SaveRecall` capture nothing of a handler's calls. [Caller options on a handler-served call](../../../../docs/README-streaming.md#caller-options-on-a-handler-served-call)

Under `-Redact`, Core masks the output of every Git process before a parser of this module reads it. The result then holds markers where Git printed a registered value.

```powershell
# Requires a Git working tree.
$log = quiet -AsObject -Redact {
    param($event, $runtime)
    if ($event.Stream -eq 'command') { $runtime.Redact('Zoe Kanary', 'author') }
} git log -3
$log.Data.Commits | ForEach-Object { $_.Author.Name }    # '[REDACTED:author]' for her commits
```

- **The callback reads Git's records.** Core cuts the output as each handler asks, in lines or in NUL-separated fields, and hands every record to `-Redact` before the parser. The callback can register a value it meets there, such as an author name it did not know in advance.
- **A path is matched as its bytes.** Git quotes a path that holds a double quote, a backslash, a control character or, by default, a non-ASCII byte: `"St\303\251phane.txt"`. The module registers the output handler `git.v1` with Core, which runs it on each line of every `git` call of a redacted call tree before masking the line. A quoted path is then read as its bytes, and the registered name matches it. This holds for a call that reads Git with callbacks of its own as well: `quiet -Redact { ... } -OnOutput { ... } git status --porcelain`. The handlers of the module also run Git with `core.quotePath=false` under redaction.
- **`git.v1` reads the lines that name paths, and nothing else.** Every line of `status`; the headers of a patch (`diff --git`, `---`, `+++`, `rename`, `copy`, `Binary files`) and the tab-separated path lists of `diff`, `diff-tree`, `diff-index`, `diff-files`, `log`, `show`, `whatchanged`, `stash`, `ls-files` and `ls-tree`; the `filename` line of `blame` and `annotate`. The body of a hunk, a commit message, the content that `show <revision>:<path>` prints and the output of every other command stay as Git wrote them. NUL-terminated output (`-z`) is never quoted and is not read. Outside a redaction the handler reads nothing: results are unchanged.
- **Some paths keep Git's quoted form.** A path that holds a control character such as a tab or a line break, one that starts with a double quote, and one whose bytes are no UTF-8 would break the line they stand in. Register the quoted form of such a path as well.
- **An exact copy of a blob is refused.** `git show <revision>:<path>` fails with `BlobArtifactRefusedUnderRedact` and writes no artifact, because a masked file would no longer be the blob. Read the blob with `-OnOutput` to get its redacted text, or run the form without `-Redact`.
- **A mask inside something Git defines fails the parse.** A value that also occurs in an object ID makes the result `Failed` with the parser's code, such as `MalformedLogObjectId`, and so does a mask in any other field a parser checks. Register values that are specific enough not to occur there.
- **The module masks nothing itself.** What `-Redact` did not register is shown, as in [Redact output](../../../../docs/README-streaming.md#redact-output).

## Coverage and limits

- The version check accepts stable Git `>= 2.40.0` and `< 2.57.0`, including Git for Windows builds.
- `Get-QuietGitCoverage` reports the inventory, implemented handlers and qualification status separately. The [generated command reference](../../../../docs/README-git-command-reference.md) links native forms to their result fields and limitations. Commands or forms without a matching handler require explicit callbacks.
- Handlers for mutations observe local state around one native operation. Their reports describe the changes they can observe.
- What Git writes is read whole. No handler limits the length of a record, of a scalar answer or of an observation, on either stream: a commit message of several megabytes is one field, and memory follows the longest record. Only the version probe keeps its strict check of one short line (`VersionProbeTooLarge`).
- `-MaxRecordBytes` is the caller's guard on one record of the command it asked for. A longer record then fails the analysis with `DecodeOrFramingFailed` (`GitRecordTooLarge`); it does not apply to what a handler observes on its own.
- What a handler hands back has budgets. `status` keeps every change in `Data.Entries` and summarizes them in `Data.Digest`: the list when at most 20 files changed, otherwise the 10 hottest paths. A JSON or YAML delivery then applies the [output budgets](../../../../docs/README-streaming.md#output-budgets) of Core.
- `-NoBudget` lifts both. `quiet -AsJson -NoBudget git status` lists every change in `Digest.Listed` and delivers every entry, whatever their number. Use it on purpose: a repository with 11,000 changed files delivers 11,000 entries.

[Create a handler based on Git](../../../../docs/README-create-git-handler.md) shows how to register and assert one form.

[Git test companion](../../test/Quietly.Git.Tests/README.md) · [Qualification and CI](../../../../docs/README-qualification-github.md) · [Audit index](../../../../docs/README.md#dated-audits-and-evidence)

## Credits

The Quietly Git module uses the MIT license. The separately installed Git executable is distributed under GNU GPL v2. [Module license](LICENSE) · [Git license credits](LICENSE_CREDITS.md)

[Third-party notices](THIRD_PARTY_NOTICES.md) record the sources and licenses for material referenced or adapted by this module. [Repository credits](../../../../CREDITS.md#git)
