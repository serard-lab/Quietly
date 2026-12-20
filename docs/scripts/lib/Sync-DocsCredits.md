# Sync-DocsCredits.psm1

<!-- script-source:begin -->
Source file: [`lib/Sync-DocsCredits.psm1`](../../../scripts/lib/Sync-DocsCredits.psm1)
<!-- script-source:end -->

Implements `Invoke-QuietScriptSyncDocsCredits` and exports `Format-QuietDocsCreditsBlock -Link` so generators can add the same block with LF line endings. Import defines the commands without running the operation. [Sync-DocsCredits.ps1](../Sync-DocsCredits.md)

# Sync-DocsCredits.ps1

## Purpose

The repository requires a credits footer in every `docs/**/*.md` file and every root
`README*.md` file. The generated footer links to the
mandatory `CREDITS.md` (produced by `Sync-Credits.ps1`). This solves the problem of license
attribution being easy to omit or let drift as documentation grows — instead of trusting every doc
author to remember the paragraph, this script can both audit (default) and repair (`-Apply`) every
document in one pass. It is the natural second step after `Sync-Credits.ps1`
(`CREDITS.md`'s own header explicitly says "Every `docs/*.md` file links back to it ... checked and
written by `scripts/Sync-DocsCredits.ps1`", confirmed in `scripts/lib/Sync-Credits.psm1:112-113`), and is
almost certainly run in the same CI gate/apply pairing pattern as `Sync-Credits.ps1` (its behavior is
symmetric: no `-Apply` reports only, `-Apply` writes, `-Apply -WhatIf` previews).

The two distributed files `docs/agents/AGENTS.md` and `docs/agents/SKILL.md` use the public absolute
`https://github.com/FrenchExDev2/Quietly/blob/HEAD/CREDITS.md` link. They are copied
into consumer projects without the repository's credits file, so a relative link would violate their
self-contained contract. Other documentation retains its relative credits link. After changing
AGENTS.md, regenerate SKILL.md with `Sync-SkillDocument.ps1` and check both sync gates again.

## Usage

```
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$DocsPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'docs'),
    [string]$RootPath = (Split-Path $PSScriptRoot -Parent),
    [string]$CreditsPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'CREDITS.md'),
    [switch]$NoRecurse,
    [switch]$Apply
)
```

- `DocsPath` (string, optional) — documentation directory scanned recursively for `*.md`. Defaults to
  `docs` at the repository root.
- `RootPath` (string, optional) — repository root scanned for `README*.md`. Defaults
  to the script's parent directory.
- `CreditsPath` (string, optional) — the mandatory credits file every document must link to. Defaults
  to `CREDITS.md` at the repository root.
- `NoRecurse` (switch, optional) — restricts `DocsPath` scanning to its direct children only, skipping
  subfolders such as `agents`, `audits`, `ci`.
- `Apply` (switch, optional, default `$false`) — without it, only reports; with it, writes the missing
  or stale block into every non-compliant file (honors `-WhatIf`/`-Confirm`).

Examples (from the doc comment):

```powershell
./scripts/Sync-DocsCredits.ps1                # report only
./scripts/Sync-DocsCredits.ps1 -Apply -WhatIf # preview writes
./scripts/Sync-DocsCredits.ps1 -Apply         # write into every non-compliant file
```

## Dependencies

- Uses PowerShell filesystem cmdlets, its bundled Markdig parser, and asynchronous UTF-8 file I/O.
- No external process is shelled out to; public absolute links are generated without network access.
- Filesystem assumptions: `DocsPath`, `RootPath`, and `CreditsPath` must already exist (explicit
  `throw` guards at lines 54-56) — it does not create `docs/` or `CREDITS.md` itself.

## Side effects

- Report mode (default) classifies each file as `Missing`, `Stale` or `UpToDate`. An
  `UpToDate` file has one current block followed only by optional whitespace.
- `-Apply` uses `ShouldProcess` per file, removes complete generated blocks and writes one at
  the end. It preserves the order and text of the document body, including fenced code examples.
  The new block uses the document's line ending and the file is written as UTF-8 without a BOM.
- Throws `DocsCreditsNonCompliant: ...` (lines 110-112) listing every file still non-compliant after
  the run, which fails the calling CI job in check mode.

## Findings

- **Portability regression fixed:** the generated relative footer previously made the distributed
  agent documents fail `Test-QuietAgentDocumentSet` in
  `Quietly.Tests/AgentInstructions.Tests.ps1:68`. The generator now uses an
  absolute public link for exactly those two portable documents. Existing independent tests still
  reject relative links and hand-edited generated SKILL bodies; that contract was not weakened.

- `Get-QuietDocsCreditsBlocks` pairs the generated markers among top-level HTML blocks.
  It preserves Markdown examples and leaves unmatched markers in the document body.
- DESIGN: The relative-path computation for the credits link (`$relativeDir`, line 85) is computed as
  `GetRelativePath(file.DirectoryName, credits-directory)`; for a file directly inside `docs/agents/`,
  this correctly produces `../../CREDITS.md`-style paths, but there is no test or assertion in the
  script itself that the resulting relative link is syntactically valid Markdown or resolves — a
  malformed relative-path edge case (e.g. a doc file sitting on a different drive on Windows, which
  `GetRelativePath` handles by returning the absolute path unchanged) would silently embed an absolute
  local filesystem path into a committed Markdown file instead of throwing. Low likelihood given the
  current fixed directory layout, but worth a guard given this script's whole job is link correctness.
- Coverage: `test/scripts/integration/entrypoints/Commit-Workspace.Tests.ps1` exercises this script's real fixture generation and gate
  wiring, including staged documentation. `AgentInstructions.Tests.ps1` independently checks the
  self-contained distributed result and rejects relative-link document mutants.
  `Sync-DocsCredits.Tests.ps1` covers footer placement, preservation of Markdown and preview behavior.
  `ReadmeRelocation.Tests.ps1` checks recursive docs scanning, root README coverage and exclusion of
  files outside those locations.
- No security concern: operates only on repository-local Markdown files with no secrets or network
  involvement.

## Verdict

The check enforces the footer position. Applying it repairs misplaced blocks while preserving the
surrounding document.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks or writes the mandatory CREDITS.md paragraph in docs and root READMEs.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
