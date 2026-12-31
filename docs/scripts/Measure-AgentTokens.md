# Measure-AgentTokens.ps1

<!-- script-source:begin -->
Source file: [`Measure-AgentTokens.ps1`](../../scripts/Measure-AgentTokens.ps1)
<!-- script-source:end -->

## Purpose and usage

Prints how many tokens each `.agents/*.md` file takes, and their total, counted by the `o200k_base` tokenizer that Core pins. [Get-AgentInstructions](Get-AgentInstructions.md) estimates one token per four characters instead: it needs no library, and the size limits are defined on that estimate.

```powershell
pwsh -NoProfile -File scripts/Measure-AgentTokens.ps1
```

| Option | Behavior |
| --- | --- |
| `WorkspaceRoot` | Checkout that holds `.agents` and the pinned resources of Core. Defaults to the parent of this scripts directory. |

Shape of the output, with illustrative counts:

```text
| File               | Tokens (o200k_base) |
| ------------------ | ------------------: |
| .agents/scripts.md |                 825 |
| .agents/testing.md |                 975 |
| Total              |                1800 |
```

## Dependencies and side effects

Delegates to [AgentTokens.psm1](lib/AgentTokens.md). It starts no process and does not load the product engine. When a tokenizer library is missing or altered, it restores the pinned package into Core's `resources/` directory, which downloads it from NuGet unless it is cached; otherwise it writes nothing. `-WhatIf` returns before any read. A workspace without a Markdown file under `.agents` fails with `AgentFilesMissing`.

## Critical review and verdict

- **The count is exact for `o200k_base` only.** Other models, Claude included, use other tokenizers, so their own counts differ.
- **`AGENTS.md` is not counted.** The script covers the `.agents` directory; [Get-AgentInstructions](Get-AgentInstructions.md) covers both.
- **Report, not gate.** [Test-AgentInstructions](Test-AgentInstructions.md) enforces the size limits.

Tests: `test/scripts/integration/entrypoints/AgentTokens.Tests.ps1` runs the report, an altered library, the missing files and the `-WhatIf` preview in a child process, with stand-in libraries. No automated test counts with the real tokenizer.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Prints how many tokens each .agents/*.md file takes, and their total, counted by a real tokenizer.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
