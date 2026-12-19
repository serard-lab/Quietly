# WorkspaceLayout.psm1

<!-- script-source:begin -->
Source file: [`lib/WorkspaceLayout.psm1`](../../../scripts/lib/WorkspaceLayout.psm1)
<!-- script-source:end -->

## Purpose and usage

Resolves module identities independently of grouped physical paths and provides explicit migration helpers.

It also owns the naming convention of the modules, in one place:

| Solution group | Module | Test companion |
| --- | --- | --- |
| `Core` | `Quietly` | `Quietly.Tests` |
| any other, such as `Git` | `Quietly.Git` | `Quietly.Git.Tests` |

- `Get-QuietModuleName -Group <string> [-Test]` builds the name of a group.
- `ConvertFrom-QuietModuleName -Name <string>` reads the group and the test flag back, and returns nothing for any other name. The match is exact in case. A group starts with a capital letter, so the root solution file `Quietly.slnx` is not a module, and `Quietly.Tests` is the test companion of Core, never a group named `Tests`.

```powershell
Import-Module ./scripts/lib/WorkspaceLayout.psm1 -DisableNameChecking
```

## Dependencies and side effects

The conventional grouped path is resolved before a bounded catalogue scan; isolated flat fixtures remain supported. A grouped module path can resolve to an existing flat module in such a fixture; an existing grouped directory always retains its explicit location. Module identities are globally unique. Migration helpers support ShouldProcess and reject destination collisions and workspace escapes.

## Critical review

- The implementation in scripts/lib/WorkspaceLayout.psm1 keeps executable orchestration in entry points and helper functions in libraries; imports do not start business operations.
- The `test/scripts` Pester tests cover generated membership, preview behavior, selective package consumption, malformed XML and selection; PSMutant judges the libraries. CompanionSmoke.Tests.psm1 exercises actual imports and native integration.
- Hosted Windows/Linux matrix and cache-transfer evidence must be read from the revision's CI artifacts; local checks do not establish unexecuted targets.
- Fixed defect: `Repair-QuietWorkspaceReferences` called WorkspaceProjects functions that only `Move-QuietWorkspaceProjects` imported, so a direct call in a fresh session failed. It now imports WorkspaceProjects itself. `test/scripts/unit/lib/WorkspaceLayout.Tests.ps1` covers this in a child process, alongside the exported layout, membership and migration helpers. The same file covers both naming functions: every row of the table above, the names they refuse and the round trip from a group to its name and back.
- Fixed defect: `Move-QuietWorkspaceProjects` wrote rewritten manifests and files with a non-strict encoding while it read them strictly. One strict UTF-8 encoding without a byte-order mark now serves both. An undecodable file stops the migration before any directory moves, instead of being rewritten with replacement characters. The library no longer re-reads the project catalogue after confirmation, because that result was never used.
- Known gap: a Markdown link to a module directory itself (`[x](../Quietly.Box)`, without a child path) is not rebased, because only targets under the directory are mapped and the literal rewrites require a trailing `/`. The completed monorepo migration did not depend on it.
- Mutation: `WorkspaceLayout` is a PSMutant module of `test/scripts/psmutant.config.json`. The former engine found two equivalent mutants: the `break` after the first matching move, and the guard that skips the full-path rewrite when the previous path is the bare module name. An equivalent that PSMutant reports is declared in that file with its proof. The tests cover every reviewed text extension, backslash input, the preference for the conventional group over the checkout root, markdown-only link rebasing, the parent-relative depth, byte-exact unchanged files, BOM-free output and the exact WhatIf messages.

## Verdict

Explicit source-bound automation with a checked scope. Read the selected run's saved reports for qualification evidence.

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Resolves a module identity or its child path in a grouped checkout or an isolated legacy fixture.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
