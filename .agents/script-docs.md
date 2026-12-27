---
kind: scope
scopes: docs/scripts/**, scripts/**
facets: documentation
---
# Every script has a doc

Background: [README-scripts-have-docs](../docs/README-scripts-have-docs.md).

## Mapping

Every file under `scripts/` (`*.ps1`, `*.psm1`, recursively, including `lib/` and `RunProfiles/`) has a Markdown doc under `docs/scripts/` that mirrors its subdirectory.

| Script | Doc |
| --- | --- |
| `scripts/Get-AgentInstructions.ps1` | `docs/scripts/Get-AgentInstructions.md` |
| `scripts/lib/AgentInstructions.psm1` | `docs/scripts/lib/AgentInstructions.md` |
| `scripts/RunProfiles/bar.profile.psd1` | `docs/scripts/RunProfiles/bar.profile.md` |

Find an existing doc, or confirm that one is missing, from the generated index [docs/scripts/README.md](../docs/scripts/README.md). Never guess a doc path from a file name: the index is the source of truth.

## Content

Update the doc in the same change when you add, rename, move or materially change a script: parameters, side effects, dependencies, known gaps.

1. Purpose.
2. Usage, with commands.
3. Dependencies.
4. Side effects.
5. Critical findings review: bugs, violations of these instructions, design smells, missing validation, test-coverage gaps, each with a `file:line` reference.
6. Verdict.

Generated blocks are never hand-edited:

| Block | Generator |
| --- | --- |
| `script-contract` | `Sync-ScriptContracts.ps1 -Apply` |
| `credits` | `Sync-DocsCredits.ps1 -Apply`, see [credits](credits.md) |

## Gate

```powershell
pwsh -NoProfile -File scripts/Sync-ScriptsReadme.ps1                  # gate: reports, never writes
pwsh -NoProfile -File scripts/Sync-ScriptsReadme.ps1 -Apply -WhatIf   # preview the index write
pwsh -NoProfile -File scripts/Sync-ScriptsReadme.ps1 -Apply           # regenerate docs/scripts/README.md
```

- Without arguments it throws `ScriptsDocsMissing` as soon as one script has no doc, or `ScriptsReadmeNonCompliant` when the index is stale.
- `-Apply` regenerates the index once every script is documented. It cannot write a missing doc.
- The workflows `scripts-docs-check.yml` and `scripts-docs-apply.yml` run it.
- `Commit-Workspace.ps1` reports script and doc drift as a non-blocking warning.
