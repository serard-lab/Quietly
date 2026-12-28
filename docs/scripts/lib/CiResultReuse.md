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
| `Get-QuietCiResultCoverageSubject` | Returns `coverage`, the subject that records the coverage of a run of every script test beside its test files. No test file can have that name. |
| `Get-QuietCiResultImpact` | Applies the pull request selection rules to a change: `Get-QuietCiImpact` gives the full, selected and smoke suites; without full tooling, `Get-QuietScriptsImpact` gives the script tests (`TestFiles`) and the mutation targets (`MutationTargets`) that the changed scripts and script inputs (`ScriptInputPaths`) reach. `ScriptsChanged` says whether the change runs the full tooling or holds any script, script test or script input. A changed path that no rule names throws `CiImpactPathUnclassified`, which `Get-QuietCiResultReuse` reports as `ImpactUnavailable`: nothing is reused. |
| `Test-QuietCiResultEntry` | Accepts an entry only for the expected kind and digest, schema 1, unique lowercase tree revisions, baselines and results bound to those trees, unique subjects and positive run numbers. |
| `Get-QuietCiResultReuse` | Splits the subjects into `Reused` and `Run`, with a `Reason`: `NoPreviousResult`, `PreviousResultInvalid`, `Reused`, `Affected`, `RunsWhole` or `ImpactUnavailable: <message>`. With `-Whole`, the subjects are reused together or not at all. |
| `Get-QuietCiResultCoverageGroupReuse` | Splits a run of every script test into the coverage groups whose earlier measurement still stands (`Groups`, with their `Reused` files) and the files to measure again (`Run`). `Reason` is `CoverageGroups`, or `CoverageGroupsUnavailable: <code>` when every file is measured: see [Coverage groups](#coverage-groups). |
| `Get-QuietCiResultEvidenceRefusal` | Says why the evidence kept with a reusable product, core-independence or script mutation result cannot be restored: `MutationEvidenceInvalid` when the entry of a batch recorded the SHA-256 of its `result.json` and the file no longer has it, `EvidenceMissing` without the directory. Nothing when it can. |
| `Get-QuietCiResultEngineCoverage` | Returns the report that a reused engine coverage of one host gives this revision: the saved one, with `Reused` naming the result, the revision and run directory of this run, and no Coverlet file. Nothing unless it is the one reused result, measured at the revision of that result, on this host, with success, and its points still have the recorded hash. |
| `Get-QuietCiResultMutationPlan` | Says, for each script mutation row of one runner, whether the report of an earlier matrix still stands: `Name`, `Row`, `Digest`, the `Directory` of the earlier report and `Reused`, both empty for a batch that runs. A batch runs when its entry cannot be read, when the earlier matrix holds two entries of its name, when a change reaches it or when its `result.json` lost the recorded hash. A row whose name is no batch name throws `CiResultBatchInvalid: <name>`. |
| `New-QuietCiResultEntry` | Binds fresh results to this run and tree, carries reused ones with their own tree and baselines, and drops trees and baselines that no result refers to. |
| `Get-QuietScriptTestGreenFiles` | Lists the script test files of a complete report whose every case passed or was skipped and that no failure names. |
| `Test-QuietScriptTestCoverageGreen` | Says whether a script test report is a complete run that succeeded and met its coverage target: `State` is `Success`, `Partial` is `false` and `Coverage.Met` is `true`. A missing or non-Boolean value is not green. With `-Joined`, for a run that measured some files and joined earlier coverage groups to them, the report is partial by design: it must instead name the groups it joined (`ReusedGroups` above zero) and be complete (`Incomplete` is `false`). |
| `Get-QuietCiResultFreshSubject` | Returns the subjects that this run proved itself, which `Save` records beside the carried ones. Any kind but `script-tests`: every subject that was not carried. Script tests: the green files of the report that were asked and not carried, nothing without a report; and the subject `coverage` when the report is green as a whole, or green with `-Joined` while every file is either green in it or carried with its group. |
| `Read-QuietCiResultReuseReceipts` | Reads the reuse receipts of a run, failing closed with `CiResultReuseReceiptInvalid: <file>`. |

## Reuse rule

A result is reused only when the change from its tree to the current tree selects nothing it depends on, by the rules
that already select a pull request's jobs:

| Kind | Reused unless the change selects |
| --- | --- |
| `product` | its suite (full, selected or smoke) |
| `core-independence` | `Core`, or the full tooling |
| `script-tests`, a test file | that test file, or the full tooling |
| `script-tests`, the subject `coverage` | the full tooling, or any script, script test or script input |
| `script-mutation` | that mutation target, or the full tooling |
| `engine-coverage` | Core, or a new host or measurement context |

Some subjects only make sense together, and their caller passes `-Whole`:

- a run of every script test measures the coverage, which a run of some files cannot;
- a script mutation batch has one report, which judges its modules together.

Such subjects are reused only when every one of them is reusable and the entry holds no other result. Otherwise
nothing is reused as a whole and the reason is `RunsWhole`. The automatic PR test job then asks
`Get-QuietCiResultCoverageGroupReuse` which coverage groups still stand. Mutation batches always stay together.
`-ImpactByRevision` shares earlier decisions only within one matrix plan on one checkout. An `engine-coverage` result
is invalidated by Core impact or a changed measurement context.

## Coverage groups

A run of every script test that recorded its coverage keeps, for each process of the measurement, the test files it
ran and the commands it executed (`CoverageGroups` of the entry). A later run keeps a group, and joins its commands to
those of the files it measures, when both hold:

- every test file of the group is reusable by the rule above;
- no command of the group lies in a library that changed since the tree of the coverage.

The earlier commands prove something only across a change that the measurement can see. Since the tree of the
coverage, each changed path must therefore be one of:

- a measured library, one of `test/scripts/coverage.targets.psd1`: its groups are found by their commands;
- a script test file, `test/scripts/unit/**/*.Tests.ps1` or `test/scripts/integration/**/*.Tests.ps1`: the selection
  rules say which test files it reaches;
- a file under `docs/`, or a Markdown file.

Any other changed path makes every file run (`CiCoverageSharedInputChanged: <path>`): an entry script, a library that
is not measured, a test helper, the coverage targets, a workflow. No command names an entry script, so no group could
show that it ran it.

Every file runs too when the partition cannot be proved. `Reason` is then `CoverageGroupsUnavailable:` and one of:

| Code | Meaning |
| --- | --- |
| `CiCoverageEntryInvalid` | no entry, or an entry of another kind or context |
| `CiCoverageGroupsMissing` | the entry recorded no group, or no result of the coverage |
| `CiCoverageSharedInputChanged: <path>` | a changed path that the measurement cannot see |
| `CiCoverageGroupInvalid` | a group without a file or without its list of commands |
| `CiCoverageFileInvalid: <file>` | a file in two groups, or one that this checkout no longer holds |
| `CiCoveragePartitionUnavailable` | a file of this checkout in no group, no group that stands, or every group standing, which leaves no process to count the commands of this tree |

Every comparison is ordinal. A result keeps its own tree, so a chain of reused results is always compared against the
tree that ran green, never against the tree of a run that only carried it. The tree carries the baselines of the
central build files (`*.props`, `*.targets`, `*.csproj`) and of `test/scripts/psmutant.config.json`, because
`Get-QuietCiImpact` and `Get-QuietScriptsImpact` compare those by content.

## Dependencies and side effects

Imports Ci.Process, CiImpact, ScriptsImpact and ScriptsTests (the measured libraries). `Get-QuietCiTreeListing` runs
git; `New-QuietCiResultEntry` reads the baseline files of the current tree; `Read-QuietCiResultReuseReceipts`,
`Get-QuietCiResultMutationPlan`, `Get-QuietCiResultEvidenceRefusal` and `Get-QuietCiResultEngineCoverage` read a
directory; `Get-QuietCiResultCoverageGroupReuse` reads `test/scripts/coverage.targets.psd1`. Nothing writes a file.
`Get-QuietCiResultMutationPlan` prints one line for an entry that it cannot read.

## Critical review

- Reuse is never weaker than pull request selection, but it is no stronger either: a change under `scripts/` does not
  rerun a product, as it does not select one today. The develop run after the merge requalifies everything.
- The context must name everything a result depends on besides the tree. The caller adds the runner image
  (`ImageOS`, `ImageVersion`) and `RUNNER_OS`, `RUNNER_ARCH`; a job input missing from the context would let a result
  cross contexts.
- An automatic PR row can reuse the coverage groups that no script or test edit reaches. Earlier commands of a changed
  library discard their groups, and a change that the measurement cannot see discards them all. The merge requires
  every file once and checks the combined percentage against the current command set.
- **Coverage groups trust the selection rules for the tests.** A group is kept when the rules reach none of its test
  files and none of its commands lies in a changed library. A test that reads a library without executing one of its
  commands, for example its text, leaves no command: only the selection rules then reach it, as they do for a run of
  selected files. Develop measures everything again after the merge.
- **Fixed defect, before any hosted run.** The decisions of `Use`, `Save` and `Plan` on coverage groups, engine
  coverage evidence, mutation evidence and fresh subjects stood in [Invoke-CiResultCache.ps1](../Invoke-CiResultCache.md),
  where neither the coverage nor PSMutant reads them, and a kept group never looked at a changed entry script. They
  are functions of this library now, which is one of the measured libraries.
- A run of some script tests replaces the entry of its job context with those files alone, so the next run of every
  script test runs them all once before it can be reused again.
- Tests: `test/scripts/unit/lib/CiResultReuse.Tests.ps1` covers every function, with case, boundary and malformed
  input tables. Run alone under coverage on the Windows host, it leaves no command of the library missed. PSMutant
  judges the module, in CI only.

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
