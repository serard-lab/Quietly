# Remove-QuietTags.psm1

<!-- script-source:begin -->
Source file: [`lib/Remove-QuietTags.psm1`](../../../scripts/lib/Remove-QuietTags.psm1)
<!-- script-source:end -->

Implements [Remove-QuietTags.ps1](../Remove-QuietTags.md). Exports only "Invoke-QuietScriptRemoveQuietTags". Imported without name checking; import defines the command without running the operation.

# Remove-QuietTags.ps1

## Purpose and usage

Delete every local and GitHub tag in one explicitly selected checkout. The configured
remote must identify the selected GitHub repository, and the checkout root must match.

```powershell
./scripts/Remove-QuietTags.ps1 -PlanOnly
./scripts/Remove-QuietTags.ps1 -WhatIf
./scripts/Remove-QuietTags.ps1 -Confirm
```

`WorkspaceRoot` defaults to this checkout, `Repository` to `serard-lab/Quietly`,
and `Remote` to `origin`. `ReportPath` selects a new JSON file in an existing directory;
omitting it generates a unique receipt in the system temporary directory.

## Dependencies and side effects

Uses this checkout's built Core/Git modules and the `quiet` facade for every native call.
Module identity checks normalize absolute paths before comparing directory separators.
Core exports are imported into process-global scope so Git's required-module registration can resolve them.
Git reads local refs; authenticated GitHub CLI enumerates and deletes remote refs through
the GitHub REST API. No release, branch, package or source commit is deleted.
WhatIf returns before imports, native calls, network access or writes. PlanOnly reads
metadata without writing a receipt or deleting refs. Metadata collection is bounded to
2 MiB per command; malformed/incomplete metadata fails before deletion.

Real execution saves original reference/object identities before deletion, records progress,
deletes GitHub refs first, then local refs using their expected old object IDs, and requires
both inventories to be empty. A failure preserves partial progress and is never retried.
The receipt contains metadata; it is not an archive of annotated tag objects or commits.

## Critical review and verdict

`scripts/lib/Remove-QuietTags.psm1` guards execution before effects and validates the remote
identity before mutations. Local expected-object deletion rejects concurrent ref changes.
The GitHub deletion loop at `scripts/lib/Remove-QuietTags.psm1` uses an endpoint with no compare-and-swap guard: concurrent remote changes
between enumeration and deletion are not isolated. Final enumeration detects remaining
tags but cannot prevent a later writer from creating new ones. No protection rule is disabled:
the repository ruleset `release tags are immutable` makes GitHub refuse the deletion of a tag
`Quietly/v*` or `Quietly.*/v*`, which fails the run at that tag. See the
[release guide](../../README-preview-releases.md#repository-setup-and-receipts).

This is an explicitly destructive administrative operation. Preview execution is tested
against an absent checkout; real execution verifies both tag inventories after deletion.
That evidence does not qualify every authentication, protection or concurrency condition.

## Unit tests and mutation

`test/scripts/unit/lib/Remove-QuietTags.Tests.ps1` drives the library through a module-scoped
`quiet` double backed by stateful local/GitHub tag sets, with `Get-Module`/`Import-Module`
doubles, so no product module, Git process or GitHub request is involved. It covers both
WhatIf operations, parameter validation and defaults, the Core-global/Git-local import
contract including case-sensitive path mismatches, checkout and remote identity (accepted and
rejected URL forms), metadata parsing (non-tag, short/long/upper-case object IDs, duplicates,
blank lines), command failure signals, the 2 MiB bound, deletion order and URI escaping,
receipt progress after every step, failure and remaining-reference receipts, receipt path
guards and the default temporary receipt. PSMutant mutates
`Remove-QuietTags.psm1` against those tests and requires 100 % (`test/scripts/psmutant.config.json`).

Writing the tests found that the receipt was serialized with CRLF on Windows, contrary to the
repository's LF rule. Every save now goes through one nested `Save-QuietTagRemovalReceipt`
function that writes UTF-8 without BOM, LF line endings and a final newline.



## Line endings

Its JSON output is normalized to LF through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local `Replace` chain. `ConvertTo-Json` escapes CR inside strings, so the written bytes are unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Removes all local and GitHub tags from one verified checkout, preserving a metadata receipt.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/Remove-QuietTags.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
