# CiResultReuse.psm1

<!-- script-source:begin -->
Source file: [`lib/CiResultReuse.psm1`](../../../scripts/lib/CiResultReuse.psm1)
<!-- script-source:end -->

## Purpose and usage

Decides which green job results of earlier pull request runs a new run may reuse, and builds the cache entry that
records them. [Invoke-CiResultCache.ps1](../Invoke-CiResultCache.md) is the only caller in a workflow.

```powershell
$identity=Get-QuietCiResultContext -Kind product -Context @{suite='Git';rid='linux-x64'}
$tree=Get-QuietCiTreeListing -WorkspaceRoot $root
$decision=Get-QuietCiResultReuse -WorkspaceRoot $root -Entry $entry -Kind product -Digest $identity.Digest -Subject @('Git') -CurrentTree $tree
$next=New-QuietCiResultEntry -Kind product -Digest $identity.Digest -Context $identity.Context -Previous $entry -Carried $decision.Reused -Fresh @() -Revision $sha -RunId 7 -RunAttempt 1 -CurrentTree $tree -WorkspaceRoot $root
```

| Function | Contract |
| --- | --- |
| `Get-QuietCiResultContext` | Canonical context of one job: names sorted ordinally, Booleans in lowercase, integers invariant, any other non-text value refused (`CiResultContextInvalid: <name>`). The digest is the first 32 hex digits of the SHA-256 of its compact JSON. The cache prefix is `serard-lab-quietly-results-v1-<kind>-<digest>-`. |
| `ConvertFrom-QuietCiTreeListing` | Reads `git ls-tree -r` lines into an ordinal path-to-object dictionary. A quoted path, a malformed line or a repeated path throws `CiResultTreeInvalid`. |
| `Get-QuietCiTreeListing` | Lists `HEAD` with `core.quotePath=false`. A failed git throws `CiResultTreeUnavailable`. |
| `Compare-QuietCiTreeListing` | Returns the paths added, removed or changed (object or mode), in ordinal order. |
| `Get-QuietCiResultImpact` | Applies the pull request selection rules to a change: `Get-QuietCiImpact` gives the full, selected and smoke suites; without full tooling, `Get-QuietScriptsImpact` gives the script tests the changed scripts and script inputs (`ScriptInputPaths`) reach. A changed path that no rule names throws `CiImpactPathUnclassified`, which `Get-QuietCiResultReuse` reports as `ImpactUnavailable`: nothing is reused. |
| `Test-QuietCiResultEntry` | Accepts an entry only for the expected kind and digest, schema 1, unique lowercase tree revisions, baselines and results bound to those trees, unique subjects and positive run numbers. |
| `Get-QuietCiResultReuse` | Splits the subjects into `Reused` and `Run`, with a `Reason`: `NoPreviousResult`, `PreviousResultInvalid`, `Reused`, `Affected` or `ImpactUnavailable: <message>`. |
| `New-QuietCiResultEntry` | Binds fresh results to this run and tree, carries reused ones with their own tree and baselines, and drops trees and baselines that no result refers to. |
| `Get-QuietScriptTestGreenFiles` | Lists the script test files of a complete report whose every case passed or was skipped and that no failure names. |
| `Read-QuietCiResultReuseReceipts` | Reads the reuse receipts of a run, failing closed with `CiResultReuseReceiptInvalid: <file>`. |

## Reuse rule

A result is reused only when the change from its tree to the current tree selects nothing it depends on, by the rules
that already select a pull request's jobs:

| Kind | Reused unless the change selects |
| --- | --- |
| `product` | its suite (full, selected or smoke) |
| `core-independence` | `Core`, or the full tooling |
| `script-tests` | that test file, or the full tooling |

Every comparison is ordinal. A result keeps its own tree, so a chain of reused results is always compared against the
tree that ran green, never against the tree of a run that only carried it. The tree carries the baselines of the
central build files (`*.props`, `*.targets`, `*.csproj`) and of `test/scripts/psmutant.config.json`, because
`Get-QuietCiImpact` and `Get-QuietScriptsImpact` compare those by content.

## Dependencies and side effects

Imports Ci.Process, CiImpact and ScriptsImpact. `Get-QuietCiTreeListing` runs git; `New-QuietCiResultEntry` reads the
baseline files of the current tree; `Read-QuietCiResultReuseReceipts` reads a directory. Nothing writes.

## Critical review

- Reuse is never weaker than pull request selection, but it is no stronger either: a change under `scripts/` does not
  rerun a product, as it does not select one today. The develop run after the merge requalifies everything.
- The context must name everything a result depends on besides the tree. The caller adds the runner image
  (`ImageOS`, `ImageVersion`) and `RUNNER_OS`, `RUNNER_ARCH`; a job input missing from the context would let a result
  cross contexts.
- Tests: `test/scripts/unit/lib/CiResultReuse.Tests.ps1` covers every function, with case, boundary and malformed
  input tables. PSMutant judges the module.

## Verdict

A fail-closed reuse decision bound to the exact job context and to the selection rules in force. It never qualifies a
delivery: the qualification gate withholds `qualified_sha` from any run that reused a result.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the kinds of job result the cache knows.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
