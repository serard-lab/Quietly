---
kind: scope
scopes: CREDITS.md, docs/**, README*.md, src/**/LICENSE_CREDITS.md
facets: documentation
---
# Credits

Background: [credits and syncing](../docs/README-credits-and-syncing.md).

## Module credits

- Each business module (`Core`, `Git`, `Vagrant`, never a `.Tests` companion) ships its own `LICENSE_CREDITS.md`. It declares the third-party licenses its native dependency uses, with reference links.
- This is part of the module contract, alongside its manifest and declared test companion.
- Preserve attribution and original license text in notices and provenance.

## Root CREDITS.md

The root [CREDITS.md](../CREDITS.md) is generated, never hand-edited.

```powershell
pwsh -NoProfile -File scripts/Sync-Credits.ps1                  # report compliance, no write
pwsh -NoProfile -File scripts/Sync-Credits.ps1 -Apply -WhatIf   # preview the write
pwsh -NoProfile -File scripts/Sync-Credits.ps1 -Apply           # regenerate CREDITS.md
```

- `Sync-Credits.ps1` discovers every business module through `Get-QuietWorkspaceProjects` and aggregates its `LICENSE_CREDITS.md`, each wrapped in its own `module-credits:<Name>:begin/end` marker.
- A new business module is not complete until it ships `LICENSE_CREDITS.md` and `Sync-Credits.ps1 -Apply` has regenerated the root file.
- Run `Sync-DocsCredits.ps1 -Apply` afterwards only if the relative path of `CREDITS.md` changed.

## Credits block in documents

Every `docs/**/*.md` file (recursively, including `agents`, `audits` and `ci`) and every root `README*.md` file ends with a dedicated paragraph linking the mandatory `CREDITS.md`.

```markdown
<!-- credits:begin -->
## Credits

This document is covered by the mandatory CREDITS.md ...
<!-- credits:end -->
```

- The block is identified by its `credits:begin` and `credits:end` markers. Never hand-edit a block out of sync with its generator.

```powershell
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1                  # report compliance, recursively
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -Apply -WhatIf   # preview
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -Apply           # write missing or stale blocks
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -NoRecurse       # only the direct children of docs
```

- A new or renamed Markdown file in those locations passes `-Apply` before it is committed.
- The distributed `docs/agents/AGENTS.md` and `SKILL.md` use the public absolute credits URL.
- The workflows `sync-credits-check.yml` and `sync-credits-apply.yml` run both scripts.
- The `.agents/*.md` files and the root `AGENTS.md` carry no credits block.
