# AgentInstructions.psm1

<!-- script-source:begin -->
Source file: [`lib/AgentInstructions.psm1`](../../../scripts/lib/AgentInstructions.psm1)
<!-- script-source:end -->

Implements [Test-AgentInstructions.ps1](../Test-AgentInstructions.md) and [Get-AgentInstructions.ps1](../Get-AgentInstructions.md) for the repository development instructions (`AGENTS.md` and `.agents/*.md`). Importing it defines the commands without running anything. The distributed product instructions belong to [AgentDocuments.psm1](AgentDocuments.md).

## Purpose and usage

| Export | Behavior |
| --- | --- |
| `Get-QuietAgentInstructionLimits` | Returns `{MaxLines = 120; MaxTokens = 1500; MaxLineLength = 400}`, the single source of the per-file and per-line limits. |
| `Get-QuietAgentInstructionFiles -WorkspaceRoot <root>` | Returns one record for `AGENTS.md`, then one per entry of `.agents/` in ordinal order. Throws `AgentInstructionsRootMissing` without `AGENTS.md`. |
| `Test-QuietAgentInstructionFiles -WorkspaceRoot <root>` | Applies the rules listed in [Test-AgentInstructions](../Test-AgentInstructions.md). Returns `{Check = 'AgentInstructions'; Files; Tokens; State}` with `State` `Success` or `NotApplicable`, or throws `AgentInstructionsInvalid: ...` with every violation. |
| `Format-QuietAgentInstructionTable -File <records>` | Returns the lines of an aligned Markdown table, with a `Budget` column and a `Total` row. |

A record has these properties:

| Property | Content |
| --- | --- |
| `Path`, `Name` | Workspace-relative path with `/` separators; file name without extension. |
| `Kind` | `root` for `AGENTS.md`, otherwise the front matter `kind` (several values are joined with `,`). |
| `Scopes`, `Facets` | Trimmed, non-empty items of the comma-separated front matter lists. |
| `Lines`, `Bytes`, `Tokens` | Line count, size on disk, and `ceiling(characters / 4)`. |
| `LongestLine` | Length of the longest line, in characters, without its line feed. |
| `Links` | Workspace-relative targets of the relative Markdown links, without anchor. URLs and pure anchors are ignored. |
| `Routes` | The links that stand under a `## Scopes`, `## Facets` or `## Procedures` heading, in order. Each has `Section` (the first word of the heading), `Target` (as in `Links`) and `Patterns` (the texts between backticks in the link text). The check reads those of `AGENTS.md`. |
| `Citations` | Distinct paths that end with `.ps1`, `.psm1` or `.yml`, in ordinal order. A name preceded by a placeholder, a wildcard, a variable or a path separator that the pattern cannot follow is left out. |
| `Requirements` | Distinct `RAC-<AREA>-<NNN>` identifiers cited, sorted. |
| `Explains` | Identifiers that start a table row (`| RAC-PS-001 |`), in order, duplicates kept. |
| `Steps`, `DoneWhen` | Number of numbered list lines (digits, a dot and a space at the start of a line), and whether a line is exactly `## Done when`. A `procedure` file needs both. |
| `Problems` | Defects of the file itself: name, CR characters, `@` import, front matter. |

An entry of `.agents/` that is a directory or is not named `lower-kebab-case.md` is not read: its record has empty lists, zero sizes and one problem.

## Dependencies and side effects

Uses only .NET file APIs; no other library, native executable, product engine or network. It reads the supplied tree and writes nothing. The workflow rule lists the file names of `.github/workflows`, without reading the files, and reads `.agents/workflows.md` a second time. The citation rule lists the paths of every file under `scripts`, `test/scripts` and `.github`, once per run and without reading them, and joins them into one text that each citation is searched in. A link or scope base is checked with `File.Exists` and `Directory.Exists`, which answer false for a name the file system rejects; `Test-Path` would raise an untyped error on Linux for a component longer than 255 bytes.

## Critical review and verdict

- **Front matter is not YAML.** Only `key: a, b` lines with the three known keys are accepted. This keeps the parser inert and total; quoting and nested values are rejected as invalid lines.
- **A duplicate key keeps the first value** and reports the second line, so the record stays stable while the file is being fixed.
- **Link targets end at whitespace, `)`, `#` or a control character.** The fuzz campaign found that a null character in a target reached `GetFullPath` and raised an untyped error; the regression is `ends a link target at a control character`.
- **Lenient decoding.** Invalid UTF-8 is read with replacement characters and is not reported.
- **A workflow is listed by its file name between backticks.** The rule finds the name anywhere in `.agents/workflows.md`, not only in its table, and does not check what the row says about the workflow.
- **The line limit counts characters, not rules.** A table row or a command counts like a bullet.
- **A heading is cut by pattern.** A line that starts with two hashes and a space opens a part, inside a code fence too; a link belongs to the part it stands in. A link text holds no bracket and no line feed, so a route with a bracket in its label is read as a link without patterns.
- **A citation needs a boundary before it.** A name that follows a letter, a digit, `<`, `>`, `*`, `$`, `.`, `/`, `\` or `-` is not the start of a path, which is how placeholders, wildcards, variables, URLs and Windows paths are left out. A real path written after one of these characters is not checked.
- **A bare citation is a text search.** It is accepted when the joined paths of the three trees hold `/<citation>` at the end of a line: the search is ordinal, with no index to build and no glob.
- **Limits are code, not configuration.** Changing them is a reviewed change to `Get-QuietAgentInstructionLimits` and its test.

Tests: `test/scripts/unit/lib/AgentInstructions.Tests.ps1`, mutation target `AgentInstructions` (`Break = 100`; its equivalent mutants are declared above their line and in `test/scripts/psmutant.config.json`), coverage target `lib/AgentInstructions.psm1`.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the size limits of one repository agent instruction file; a larger file holds too many concepts.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
