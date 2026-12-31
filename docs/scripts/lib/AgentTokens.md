# AgentTokens.psm1

<!-- script-source:begin -->
Source file: [`lib/AgentTokens.psm1`](../../../scripts/lib/AgentTokens.psm1)
<!-- script-source:end -->

Implements [Measure-AgentTokens.ps1](../Measure-AgentTokens.md). Importing it defines the commands without running anything.

## Purpose and usage

| Export | Behavior |
| --- | --- |
| `Get-QuietAgentTokenCounts -WorkspaceRoot <root>` | Returns `{Path; Tokens}` for every `*.md` file under `.agents`, in ordinal order, with `/` separators. Throws `AgentFilesMissing: <directory>` when there is none. |
| `Format-QuietAgentTokenTable -File <records>` | Returns the lines of an aligned Markdown table that ends with a `Total` row. |

## Dependencies and side effects

Uses [Resources.psm1](Resources.md) to verify the three tokenizer libraries against Core's `resources/dependencies.lock.json`, to restore a missing or altered one, and to load `Microsoft.ML.Tokenizers`. The files are looked for first, so a workspace without any causes no download. The counted files are only read.

## Critical review and verdict

- **The loaded library stays in the process.** .NET does not unload it. Run the script in its own `pwsh`, as every script here.
- **Dependencies are resolved by .NET.** `Microsoft.ML.Tokenizers` finds the vocabulary library in its own directory, so both dependencies are verified before it is loaded.
- **Lenient decoding.** Invalid UTF-8 is counted with replacement characters.

Tests: `test/scripts/unit/lib/AgentTokens.Tests.ps1`, with a stand-in tokenizer; mutation target `AgentTokens`, coverage target `lib/AgentTokens.psm1`.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Counts the tokens of every Markdown file under .agents with the pinned o200k_base tokenizer.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
