# Get-AgentInstructions.ps1

<!-- script-source:begin -->
Source file: [`Get-AgentInstructions.ps1`](../../scripts/Get-AgentInstructions.ps1)
<!-- script-source:end -->

## Purpose and usage

Prints the inventory of the repository development instructions for agents: the root [`AGENTS.md`](../../AGENTS.md) and every `.agents/*.md` file, with its kind, scopes, facets and size. Use it to see which file approaches its limit and should be split, and what an agent loads for a given scope or facet.

```powershell
./scripts/Get-AgentInstructions.ps1                 # aligned Markdown table
./scripts/Get-AgentInstructions.ps1 -AsObject       # measured records, for a pipeline
./scripts/Get-AgentInstructions.ps1 -AsObject | Sort-Object Tokens -Descending | Select-Object Path,Tokens -First 5
```

| Option | Behavior |
| --- | --- |
| `WorkspaceRoot` | Checkout or exported staged snapshot to inspect. Defaults to the parent of this scripts directory. |
| `AsObject` | Returns the records of `Get-QuietAgentInstructionFiles` instead of the table. |

Shape of the output, with illustrative sizes:

```text
| File               | Kind  | Scopes       | Facets  | Lines | Bytes | Tokens | Budget |
| ------------------ | ----- | ------------ | ------- | ----: | ----: | -----: | -----: |
| AGENTS.md          | root  |              |         |    60 |  4100 |   1025 |    69% |
| .agents/scripts.md | scope | `scripts/**` | testing |    48 |  3300 |    825 |    55% |
| .agents/testing.md | facet | `**`         | testing |    52 |  3900 |    975 |    65% |
| Total              |       |              |         |   160 | 11300 |   2825 |        |
```

| Column | Meaning |
| --- | --- |
| `Kind` | `root` for `AGENTS.md`, otherwise the `kind` of the front matter: `scope`, `facet` or `procedure`. |
| `Scopes`, `Facets` | The front matter lists. |
| `Lines`, `Bytes` | Line count and size on disk. |
| `Tokens` | Estimate of one token per four characters, rounded up. |
| `Budget` | Share of the per-file token limit used by the file, rounded up. Over 100% fails [Test-AgentInstructions](Test-AgentInstructions.md). |

`AGENTS.md` is the only file loaded in every session. The total is the cost of reading everything, which no task requires.

## Dependencies and side effects

Delegates to [AgentInstructions.psm1](lib/AgentInstructions.md). It reads `AGENTS.md` and `.agents/`, writes nothing, starts no process and uses no network. `-WhatIf` returns before any read. A workspace without `AGENTS.md` fails with `AgentInstructionsRootMissing`.

## Critical review and verdict

- **Report, not gate.** It prints files that violate the rules as they are, including a misplaced entry with zero sizes. Run [Test-AgentInstructions](Test-AgentInstructions.md) for the verdict.
- **Tokens are an estimate.** The count is not the output of a model tokenizer.
- **Text output.** The default output is text lines for a terminal or a pull request comment; use `-AsObject` for further processing.

Tests: `test/scripts/integration/entrypoints/AgentInstructionsEntryPoints.Tests.ps1` runs both output modes, the missing-root failure and the `-WhatIf` preview in a child process. The formatting is covered by `test/scripts/unit/lib/AgentInstructions.Tests.ps1`.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Prints a Markdown table of AGENTS.md and .agents/*.md: file, kind, scopes, facets, lines, bytes, tokens and budget.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
