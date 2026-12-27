# Test-AgentInstructions.ps1

<!-- script-source:begin -->
Source file: [`Test-AgentInstructions.ps1`](../../scripts/Test-AgentInstructions.ps1)
<!-- script-source:end -->

## Purpose and usage

Blocking check of the repository development instructions for agents: the root [`AGENTS.md`](../../AGENTS.md) and the flat `.agents/*.md` files it routes to. It validates the decomposition and keeps every file small. A file over the limit holds too many concepts and must be split. These are not the distributed product instructions of [`docs/agents`](../agents/README.md).

```powershell
./scripts/Test-AgentInstructions.ps1
./scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions
./scripts/Get-AgentInstructions.ps1      # sizes and budgets, to see which file to split
```

| Option | Behavior |
| --- | --- |
| `WorkspaceRoot` | Checkout or exported staged snapshot to inspect. Defaults to the parent of this scripts directory. |

Every `.agents/*.md` file starts with a three-key front matter:

```markdown
---
kind: scope
scopes: scripts/**, test/scripts/**
facets: testing, documentation
---
```

- `kind` is `scope` (where you work: a set of paths), `facet` (what you do: one aspect of making software) or `procedure` (how to perform one task: numbered steps and an end condition).
- `scopes` lists the paths the file governs, or that a procedure touches; `**` means everywhere.
- `facets` lists the facet files that apply; a facet file lists its own name.

| Rule | Violation text |
| --- | --- |
| At most 120 lines per file, `AGENTS.md` included | `<n> lines exceed 120; split it into smaller concepts` |
| At most about 1500 tokens per file (one token per four characters) | `about <n> tokens exceed 1500; split it into smaller concepts` |
| At most 400 characters per line: a longer bullet packs several rules into one | `a line of <n> characters exceeds 400; give each rule its own bullet` |
| `.agents` holds only flat `lower-kebab-case.md` files | `only flat lower-kebab-case Markdown files are allowed` |
| LF line endings | `CR characters are not allowed; use LF line endings` |
| No line starts with `@` followed by a path character (a letter, a digit, `_`, `.`, `~` or `/`) | `@ imports are not allowed; use a Markdown link` |
| Front matter has exactly `kind`, `scopes`, `facets`, once each | `front matter line is invalid: <line>`, `front matter key is missing: <key>` |
| `kind` is `scope`, `facet` or `procedure` | `kind must be scope, facet or procedure` |
| A procedure has at least one numbered step: a line that starts with digits, a dot and a space | `a procedure needs numbered steps` |
| A procedure has a line that is exactly `## Done when` | `a procedure needs a "## Done when" section` |
| `AGENTS.md` links to every `.agents` file | `AGENTS.md does not link to it` |
| `AGENTS.md` routes a linked file under the heading of its kind, `## Scopes`, `## Facets` or `## Procedures`, and under no other | `AGENTS.md does not route it under its <heading> heading`, `AGENTS.md routes it under <heading>, but its kind is <kind>` |
| A link under `## Scopes` names at least one scope between backticks, and only scopes that the front matter of its target declares | `the Scopes route to <path> names no scope between backticks`, `the Scopes route to <path> names <scope>, which is not a scope of that file` |
| A facet file lists its own name | `a facet file lists its own name in facets` |
| The `scopes` of a facet file is `**` | `a facet applies to every path: its scopes is **` |
| Every listed facet is an existing facet file | `unknown facet <name>` |
| `scopes` is not empty | `scopes is empty; use ** for everywhere` |
| The path before the first wildcard of a scope exists inside the workspace | `scope matches nothing in the workspace: <scope>` |
| Every relative Markdown link resolves | `broken link <path>` |
| Every cited `RAC-<AREA>-<NNN>` has a table row in `.agents/rac.md` | `<id> is not explained in .agents/rac.md` |
| Every cited `.ps1`, `.psm1` or `.yml` file exists | `cited file <path> does not exist` |
| `.agents/rac.md` explains each identifier once, and another file cites it | `<id> is explained more than once`, `<id> is cited by no other file` |
| `.agents/workflows.md` names every file of `.github/workflows` between backticks, when both exist | `workflow <name> is not listed` |

A route is a Markdown link that stands under one of the three headings of `AGENTS.md`, down to the next level-two heading. The rule on scopes compares text: the route `src/Core/**` matches the scope `src/Core/**` and no other spelling.

A citation is a path that ends with `.ps1`, `.psm1` or `.yml`, wherever it stands, code fences included. It exists when a file has that path from the workspace root, or when a file under `scripts/`, `test/scripts/` or `.github/` ends with it on a directory boundary, in the same case: `Thing.psm1` and `lib/Thing.psm1` both name `scripts/lib/Thing.psm1`. A name that holds a placeholder, a wildcard or a variable (`<Name>.ps1`, `Test-*.ps1`, `$name.ps1`) is not a citation, and a path under `.claude_tmp/` or `.tmp/` names a scratch file, which is not checked.

All violations are reported in one `AgentInstructionsInvalid: <file>: <violation>; ...` error, in file order, followed by the unlisted workflows in ordinal order, then by the violations of the requirement index. The violations of the routes that name a wrong scope are those of `AGENTS.md`. A file with a defect of its own (name, line endings, import, front matter) reports only that defect until it is fixed.

## Dependencies and side effects

Delegates to [AgentInstructions.psm1](lib/AgentInstructions.md). The check reads `AGENTS.md`, `.agents/`, the file names of `.github/workflows`, the file paths under `scripts/`, `test/scripts/` and `.github/`, and tests the existence of linked, scoped and cited paths. It writes nothing, starts no process and uses no network. `-WhatIf` returns before any read.

The check is registered as `AgentInstructions` in [Invoke-WorkspaceChecks](Invoke-WorkspaceChecks.md), so it runs standalone, in Commit-Workspace (including the exported prepared index of `-NoAll`) and in the `source-checks` job of `companions-ci.yml`, on every pull request and develop push, whatever changed. `-NoSyncChecks` retains it; `-SkipCheck AgentInstructions` reports an explicit omission.

A workspace without `AGENTS.md`, `.agents/` and `src/` (an isolated commit fixture) is not applicable: the check returns `State = 'NotApplicable'`. A workspace with `.agents/` or `src/` must ship `AGENTS.md` and fails with `AgentInstructionsRootMissing`, so deleting the file never turns the check off.

## Critical review and verdict

- **Tokens are an estimate.** One token per four characters is a stable, tokenizer-independent proxy. A model tokenizer gives a different count, usually within a few tens of percent for English Markdown.
- **Size is a proxy for concepts.** The limit forces a split; it cannot tell whether the split follows a real concept boundary. That stays a review question.
- **The line limit is a proxy too.** It stops a bullet that packs several rules, and cannot tell a long rule from a long table row.
- **A listed workflow is only named.** The check proves that `.agents/workflows.md` holds the file name, not that its row is right.
- **Routes are compared as text, in one direction.** A route names scopes that its file declares. The check evaluates no glob, so it does not prove that every file whose scopes match a path is routed from that path: `src/**` and `src/Core/**` are two unrelated texts. The front matter stays the complete list.
- **A citation is found by pattern and proves existence only.** Other file types, parameters and function names are not checked. A bare name is accepted when any file of the three trees has it, so two files with the same name are not told apart. On Windows, a path from the root is found whatever its case; the Linux run of the same check rejects it.
- **A deliberate counter-example needs a placeholder.** A name that must not exist, such as a badly named script, is written with a placeholder or without its extension.
- **Links are found by pattern.** A `](target)` sequence inside a code fence or inline code is treated as a link. Write examples without that sequence.
- **Scopes are existence checks.** Only the literal path before the first wildcard is tested, not the glob itself. A scope pointing at an ignored local directory passes locally and fails in CI.
- **Requirement ranges.** `RAC-PS-001…004` cites only `RAC-PS-001`; cite each identifier in full where a file owns it.
- **Procedures are checked for shape only.** One numbered line and the heading satisfy the rule; whether the steps are right and the end condition is verifiable stays a review question.
- **Not skipped by `-NoSyncChecks`.** Commit-Workspace has no dedicated `-No*Check` switch for this check.

Tests: `test/scripts/unit/lib/AgentInstructions.Tests.ps1` covers every rule with exact messages, the size boundaries, a generated-decomposition property with injected defects and a hostile-content fuzz campaign. `test/scripts/integration/entrypoints/AgentInstructionsEntryPoints.Tests.ps1` runs the entry point and the registry entry in a child process and proves that neither writes. The `AgentInstructions` mutation target has `Break = 100`.

Verdict: fit for purpose as a structural gate.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks the decomposition and the size limits of AGENTS.md and .agents/*.md without changing any file.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
