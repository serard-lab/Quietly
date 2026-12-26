# Remove-DuplicateClaudeProjects.ps1

<!-- script-source:begin -->
Source file: [`Remove-DuplicateClaudeProjects.ps1`](../../scripts/Remove-DuplicateClaudeProjects.ps1)
<!-- script-source:end -->

Claude Code keeps one entry per project path in `.claude.json`. On Windows, a folder opened once as `c:/code/app`, as
VS Code does, and once as `C:/code/app` therefore has two. This script removes the second one after a backup, and
`-Undo` puts the backup back.

An entry is removed only when its twin holds the same content. A pair that differs is kept, with a warning, because
each entry may hold its own trust decision, allowed tools or MCP servers. Paths that differ by anything else than the
case of the drive letter are different projects.

## Usage

Close every Claude session, and the editors that host one, before a run without `-WhatIf`.

```powershell
pwsh -NoProfile -File scripts/Remove-DuplicateClaudeProjects.ps1 -WhatIf         # preview; Claude may still run
pwsh -NoProfile -File scripts/Remove-DuplicateClaudeProjects.ps1                 # remove the C:/ entries
pwsh -NoProfile -File scripts/Remove-DuplicateClaudeProjects.ps1 -Undo -WhatIf   # preview the restoration
pwsh -NoProfile -File scripts/Remove-DuplicateClaudeProjects.ps1 -Undo           # put the newest backup back
```

| Parameter | Effect |
| --- | --- |
| `-Keep` | drive letter case of the entry kept: `Lower` (default) or `Upper`; case-sensitive, not with `-Undo` |
| `-Undo` | restores the newest backup instead of removing anything |
| `-Path` | configuration file; defaults to `.claude.json` in the user profile. Set it when `CLAUDE_CONFIG_DIR` moves the file |

The output is one object:

| Property | Removal | `-Undo` |
| --- | --- | --- |
| `Path` | the configuration file | the configuration file |
| `Outcome` | `Updated`, or `Unchanged` when there is nothing to remove | `Restored` |
| `Removed` | the entries removed | empty |
| `Source` | empty | the backup restored |
| `Saved` | the backup, `<file>.<UTC stamp>.bak` | the file it replaced, `<file>.<UTC stamp>.undone` |

`-Undo` turns the backup into the configuration file again, so that backup is used up: a second `-Undo` restores the
one before it, and fails with `ClaudeBackupMissing` when none is left. Whatever Claude Code wrote after the removal is
then only in the `.undone` file.

## Dependencies

- PowerShell 7.7 or later.
- [ClaudeConfiguration.psm1](lib/ClaudeConfiguration.md), which holds all the logic and lists the error codes.

## Side effects

- Writes the configuration file and one copy of its previous content next to it. Every other byte stays as it is.
- Never deletes a `.bak` or `.undone` file. They hold the account data of the original: delete them once the result is good.
- Writes nothing when there is no duplicate, while a `claude` process runs, or under `-WhatIf`.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptRemoveDuplicateClaudeProject` and holds no logic.
- Claude Code may add an entry again when a folder is opened with the other case. Run the script again then.
- Known gaps are listed with the [library](lib/ClaudeConfiguration.md#critical-findings-review).

Verdict: fit for use on a Windows workstation. Elsewhere it finds nothing to remove, since no path has a drive letter.

<!-- script-contract:begin -->
## Execution contract

Purpose: Removes the projects that .claude.json lists twice because of the case of the drive letter, or undoes it with -Undo.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
