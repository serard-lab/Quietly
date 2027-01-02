# Commit-Workspace.psm1

<!-- script-source:begin -->
Source file: [`lib/Commit-Workspace.psm1`](../../../scripts/lib/Commit-Workspace.psm1)
<!-- script-source:end -->

## Purpose and exported operation

Implements [Commit-Workspace.ps1](../Commit-Workspace.md) through the single exported
`Invoke-QuietScriptCommitWorkspace` command. Importing this library defines commands without
running checks, staging files or creating a commit. Internal helpers share the operation's
parameter scope. Dependencies are explicit imports from `scripts/lib` with
`-DisableNameChecking -ErrorAction Stop`; paths use `System.IO.Path`.

## Usage

Use the entry point from the repository root:

```powershell
./scripts/Commit-Workspace.ps1 -Message 'Enforce automation layout'
./scripts/Commit-Workspace.ps1 -Message 'Preview checkpoint' -WhatIf
./scripts/Commit-Workspace.ps1 -Message 'Commit prepared index' -NoAll
```

`WorkspaceRoot` selects the repository. `Repository` accepts only `Workspace`.
`CoAuthoredBy` is opt-in and deduplicates trailers already present in the message.
The default operation commits locally and writes its forecast. Explicit `-Watch` opts into pushing the new commit to the existing PR and monitoring CI. `-MergePullRequest` includes those steps and then squash-merges once the watcher and required check succeed for the pushed head and its history is linear on the current remote `develop`. The watcher uses a separate window on Windows and the current terminal on other platforms. Selecting either switch authorizes its delivery steps. [Pull request delivery contract](Merge-PullRequest.md)

Each successful commit generates a standalone Markdown plan at `artifacts/plan.md`. Use `-CiPlanPath` to override it. Relative paths are resolved from `WorkspaceRoot`. The comparison starts at the merge base with the locally available `origin/develop`, or the new commit's first parent when that tracking ref is absent. An initial commit uses the empty tree. The planner reads declarations from a temporary snapshot of the new commit, so `-NoAll` excludes unstaged files and changes to CI definitions. The report includes the selected suites, targeted scripts and mutations, and the Core/Git build requirement.

`-WhatIf`, a declined commit and a failed commit leave plan files alone. A planner failure after the commit is reported separately with the intended destination. The report is a local forecast. Hosted CI recomputes the scope for the PR revision. [CI planner](../New-CiImpactPlan.md)

## Shared checks

When the caller requests delivery with `-Watch`, the private `Send-QuietCommitToPullRequest` asks for separate approval to push and follow the new revision. A preview sends nothing.

Prepared-index checks run the trusted registry in a separate PowerShell process with its normal
profile. The process exits before snapshot cleanup, releasing checksum-pinned YAML parser DLLs
on Windows. Explicit skips and the original check failure message are preserved; working-tree
checks continue in the caller process. The timeout fails closed without creating a commit.
The temporary index snapshot, under `.tmp/commit-index`, is then deleted; on Windows a file that a scanner or an exiting process
still holds is retried up to 9 times, 100 ms apart, before the failure is raised.
The child streams progress as text and returns each check record through a JSON envelope; callers
retain the structured `Skipped` records used by preview and omission checks.

The [shared registry](../Invoke-WorkspaceChecks.md) runs ScriptAnalyzer and validates
WorkspaceSolutions, CompanionWorkflows, ScriptLayout, PowerShellSources, PowerShellStrictness,
TestCaseMetadata, ScriptsReadme, GitHubWorkflowDocs, ScriptShouldProcess, ScriptsInventory, Resources,
ScriptContracts, AgentInstructions, DevWorkflowDocs, DocsCredits and Credits. Commit-Workspace allows a valid empty
`test/scripts/ScriptAnalyzer.baseline.json`, since it records no accepted findings. A non-empty
baseline must match `HEAD`, including in the prepared index under `-NoAll`. ScriptAnalyzer still
fails on every finding that is not covered by the baseline.
ScriptLayout rejects invalid Verb-Noun names, functions in entry
points, misplaced modules, Join-Path and imports lacking DisableNameChecking. Legacy preview
waivers do not waive this policy. Check failures stop the commit.

The default mode checks the working tree's manifests and policy, stages all changes and
creates one commit. Pending staged, unstaged or untracked changes under `scripts/` or
`.github/workflows/` make the GitHubWorkflowDocs check regenerate the per-workflow Mermaid
blocks, the workflow index and the tracked workflow map before staging. The generator requires
current authored workflow documents and source SHA-256 receipts.
`NoAll` preserves the working tree and index, exports an isolated prepared
index snapshot and checks that snapshot's manifests and policy. Unstaged fixes cannot
qualify a bad prepared index. Temporary snapshots are removed from their checked owned root.

`SkipCheck` explicitly omits named checks. The compatibility switches are
`NoScriptsReadmeCheck`, `NoDocsCreditsCheck`, `NoCreditsCheck`, `NoGitHubWorkflowDocsCheck`,
`NoScriptShouldProcessCheck`, `NoResourcesCheck` and `NoScriptContractsCheck`.
`NoSyncChecks` skips documentation checks while retaining ScriptLayout and ScriptShouldProcess.
An omitted check is reported as skipped, never as successful.
Omitting GitHubWorkflowDocs also skips automatic workflow documentation regeneration.

## Warnings and parameters

The script/doc drift warning compares changed `.ps1` and `.psm1` paths with their mirrored
Markdown documents. `NoScriptDocDriftWarning` suppresses it. The binary/size warning reads
pending paths through the local built Quietly Core/Git modules, samples file content and
checks `.gitattributes`. `MaxChangedFileSize` defaults to `500KB` and uses
[Common.psm1](Common.md)'s byte-count parser. `NoCommitFileSnifferWarning` suppresses it.
Both warnings are informational and do not independently block a commit. Business output is
not automatically captured; orchestration retains bounded failure diagnostics.

## Preview and effects

Standard WhatIf/Confirm guards staging and commit. WhatIf still runs the
check registry and warnings and reports pending workflow documentation regeneration without
writing the generated files. The registry reports a check that holds its work back under WhatIf
as `Preview`, never as `Success`, and this command returns that state unchanged: a commit preview
does not prove such a check. Which checks do so:
[states under `-WhatIf`](../Invoke-WorkspaceChecks.md#states-under--whatif). A preview whose
checks pass ends with exit code 0, having staged and committed nothing. NoAll preview
also validates an exported index, in a child process that runs every check.
Read-only checks may prepare a missing checksum-pinned
YAML parser only through its own guarded resource contract; preview options cross library
boundaries explicitly. Detailed process/Git failures remain failures and are not retried.

The optional warning uses the checkout's existing verified Core/Git binaries; importing this
library does not rebuild or install them. Native CI orchestration uses the independent
Ci.Process library. This command does not infer authorization for a push or publication.

## Validation and limits

`test/scripts/unit/lib/Commit-Workspace.Tests.ps1` covers the decisions with doubles; PSMutant judges it. Its
import double loads a module, so that it reads the preferences where Core does, with both set in the global scope.
`test/scripts/integration/entrypoints/Commit-Workspace.Tests.ps1` runs the entry point in a fresh pwsh on
disposable Git repositories: commit-once behavior, absence of generated internal source locks, Git/dirty-content
identity, staged manifest, documentation, workflow, preview and resource defects, prepared-index isolation, WhatIf,
explicit omissions and drift warnings, with Unicode and space-separated file names. It compares the state of the
sixteen checks of a preview, and previews once with `pwsh -File`: exit code 0, the held back checks as `Preview`,
nothing staged or committed.
`CommitFileSniffer.Tests.ps1` needs the built product: it covers the binary, oversized, exempted and hidden file
warnings, the silent bootstrap of Core and Git in a fresh process, and a preview started with `pwsh -File`, which
binds the `quiet` alias, reads the pending changes and exits 0. Local, filtered development runs remain
partial evidence; they do not qualify the hosted matrix.

<!-- script-contract:begin -->
## Execution contract

Purpose: Commits the monorepo once and optionally pushes and follows its existing pull request.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

## Restoration review

Commit `ccb22d1` truncated this module to a single stray `}`, which made every script-layout, parser and mutation check fail. The restored file is byte-identical to its last good version in `b35c5a0`, so this review covers the restored behavior rather than a new implementation.

- Findings: none new in the restored body. The parse check of `scripts/lib/Commit-Workspace.psm1:1` passes, and `Invoke-WorkspaceChecksForCommit` (`scripts/lib/Commit-Workspace.psm1:163`) is mutated with the rest of the module by PSMutant (`test/scripts/psmutant.config.json`).
- Known gap: the script/doc drift heuristic (`scripts/lib/Commit-Workspace.psm1:255`) only compares change paths. Any restoration of a `.psm1` therefore warns until its mirrored doc changes, as it did here. This doc change records the review instead of suppressing the warning.
- Verdict: accepted. The restored module passes the shared check registry, and its mutation target lists the commit-check boundary.

## Fresh-session product loading

Core is bound to process-global scope before importing Git, because Git registration resolves Core commands there. Both modules must come from this checkout; a conflicting loaded path requires a fresh session. No profile is changed and imports do not rebuild binaries. The Tooling layout regression previews Commit-Workspace in a clean, profile-disabled child and rejects missing-registration or skipped-sniffer warnings.

Command binding temporarily disables preview/confirmation only while importing inert product definitions, then restores both preferences before business operations. This lets the read-only sniffer bind the exported quiet alias during preview without weakening staging, commit or branch guards.

The two preferences are those of the global scope (`scripts/lib/Commit-Workspace.psm1:452`). The top-level code of a module resolves a variable through its own scope and then the global one, never through the function that imports it, and Core binds its `quiet` alias through the alias provider, which honours both preferences (`src/Core/src/Quietly/Quietly.psm1:16`). The global scope holds them in one launch:

```powershell
pwsh -NoProfile -File scripts/Commit-Workspace.ps1 -Message 'Preview checkpoint' -WhatIf
```

`pwsh -File` runs the entry point in the global scope, so `-WhatIf` and `-Confirm` set its preferences there. A reset that stays inside the sniffer leaves the alias previewed (`What if: Performing the operation "Set Item" on target "Item: quiet Value: Invoke-Quietly"`), and the preview then ends with `The term 'quiet' is not recognized`. A caller that invokes the entry point with `&`, as the test driver does, keeps the global preferences off and never meets this.

- Known gap: the sniffer covers Core's own reading of the global preview preference, which is product behaviour. An interactive session whose `$WhatIfPreference` is on imports Core without its `quiet` alias: `src/Core/src/Quietly/Quietly.psm1:16`.
- Known gap: only the import runs outside the preferences. `quiet git status` and `quiet git check-attr` (`scripts/lib/Commit-Workspace.psm1:459`) run under the global preview preference; they only read, and nothing on their path consults it today.

## Internal sources and external inputs

No workspace source lock is read, refreshed or staged. Git records internal sources; build,
test and package evidence retains actual source hashes and available Git revision/tree.
Dedicated external dependency locks keep their integrity contracts. See
[source identity](../../README-source-identity.md). Commit-Workspace does not launch
Invoke-WorkspaceCi; test execution and checkpoint creation remain separate operations.

<!-- grouped-layout-review:begin -->
The file sniffer validates any already loaded Core/Git module against its catalogue-resolved grouped directory, so using the current local module in the calling session remains supported.
## Grouped workspace contract

Reviewed source: scripts/lib/Commit-Workspace.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

## Mutation gate repair (2026-12-12)

The `CommitWorkflowDocumentation` mutation gate failed in CI because its baseline crashed: the commit checks were nested inside `Invoke-QuietScriptCommitWorkspace`, so `Invoke-WorkspaceChecksForCommit` did not exist at module scope and the unit mocks could not find it. The helpers now live at module scope after the main function, and the main body is otherwise unchanged. The earlier restoration review above is historical evidence and no longer describes the file byte-for-byte.

- Child-process command quoting uses `[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent` instead of hand-written doubled quotes.
- The in-process registry call moved behind `Invoke-QuietWorkspaceRegistry`, a seam that the unit tests mock and that also has a direct test against a fake registry script.
- Unit tests cover the child command, skip escaping, checks and errors from child output, and the in-process sync decision (`test/scripts/unit/lib/Commit-Workspace.Tests.ps1`).
- Evidence: unit file 15/15 passed; `Invoke-ScriptsMutation.ps1 -Target CommitWorkflowDocumentation` killed 73 of 73 mutants (100%, break 100%).
- Verdict: accepted. The change restores the mutation baseline and gate without changing the commit contract.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
