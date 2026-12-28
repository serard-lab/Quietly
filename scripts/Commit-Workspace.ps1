#requires -Version 7.7
<#
.SYNOPSIS
Commits the monorepo once and optionally pushes and follows its existing pull request.
.DESCRIPTION
Before staging, runs Invoke-WorkspaceChecks.ps1: script layout/naming, script docs, workflow receipts/graphs/index,
new-script WhatIf/Confirm support, documentation credits and aggregate credits. The same registry
validates exported staged snapshots with NoAll. Explicit skip switches or SkipCheck report omissions;
NoSyncChecks skips documentation checks but retains independent script layout and safety checks.
ScriptAnalyzer runs in that registry. A valid empty test/scripts/ScriptAnalyzer.baseline.json is
allowed; a non-empty baseline must match HEAD. Uncovered findings still fail ScriptAnalyzer.
When scripts/ or .github/workflows/ changes are pending, the default mode regenerates the GitHub
workflow graphs, index and map before staging. Review and update workflow source receipts first.
After a successful commit, writes the selective CI plan for that commit to CiPlanPath.
Separately, warns (does not block) when a script file about to be committed (working tree, staged
or untracked, relative to $WorkspaceRoot) has no matching change to its mirrored doc under
docs/scripts/ - the doc Sync-ScriptsReadme.ps1 requires to exist, but whose content it never
inspects for staleness. Pass -NoScriptDocDriftWarning to override (silence) that warning; it never
blocks the commit on its own regardless.
Also warns (does not block) when a changed file - from its own `quiet git status` call, the one
intentional use of the quiet module in this otherwise quiet-independent script - is binary content
or larger than -MaxChangedFileSize, unless .gitattributes already marks it binary. Pass
-NoCommitFileSnifferWarning to override (silence) that warning; it never blocks the commit either.
Fully supports -WhatIf/-Confirm (SupportsShouldProcess): with -WhatIf, the checks that only read and
both warnings still run and report as they would for a real commit, but nothing is staged and no
commit is created. A check that holds its work back under -WhatIf is reported as Preview, never as
Success: the preview does not prove it. The file warning binds the quiet command outside the preview
and confirmation preferences, also when pwsh -File makes them those of the global scope.
With -NoAll, the working tree and index are never refreshed or staged. An isolated temporary index
snapshot supplies the manifest and documentation checks, including during WhatIf preview.
.PARAMETER Message
Required commit message, without trailers.
.PARAMETER WorkspaceRoot
Quietly monorepo root.
.PARAMETER CiPlanPath
Markdown plan destination. Relative paths are anchored in WorkspaceRoot, with artifacts/plan.md as the default.
.PARAMETER Watch
Push the new commit to its existing pull request and follow its GitHub run.
.PARAMETER MergePullRequest
Implies Watch and squash-merges the verified pull request after verifying its rebase and required CI.
.PARAMETER NoBranchDelete
Preserve the source branch with MergePullRequest.
.PARAMETER Repository
Only Workspace exists; retained to reject accidental requests for independent module commits.
.PARAMETER CoAuthoredBy
Opt-in, no trailer by default. Co-Authored-By trailers appended after the message, one per
contributing agent explicitly named by the caller; each entry is either `Name <email>` or a known
agent name from `$knownCoAuthors` (see docs/agents/README.md for the documented list). Skips an
entry already present verbatim in Message so a caller-supplied trailer is never duplicated.
.PARAMETER NoAll
Commits only the prepared index without staging any file.
Validates manifests and source/documentation policy in an isolated index snapshot before committing.
Internal source identity belongs to Git and execution evidence, not a committed source lock.
.PARAMETER NoScriptsReadmeCheck
Skips the scripts/README documentation-coverage gate (Sync-ScriptsReadme.ps1).
.PARAMETER NoDocsCreditsCheck
Skips the docs credits-block gate (Sync-DocsCredits.ps1).
.PARAMETER NoCreditsCheck
Skips the aggregated CREDITS.md gate (Sync-Credits.ps1).
.PARAMETER NoSyncChecks
Skips documentation checks, including GitHub workflow, resource and script review documentation.
The ScriptLayout and ScriptShouldProcess checks remain active unless explicitly skipped.
.PARAMETER NoResourcesCheck
Skips generated resource inventory and dependency documentation validation.
.PARAMETER NoScriptContractsCheck
Skips obsolete objective-boilerplate detection and full script preview review validation.
.PARAMETER NoGitHubWorkflowDocsCheck
Skips workflow document validation and automatic graph, index and map regeneration.
.PARAMETER NoScriptShouldProcessCheck
Skips the new-script WhatIf/Confirm policy check.
.PARAMETER SkipCheck
Names in the shared Invoke-WorkspaceChecks registry to skip explicitly; each skip is reported.
.PARAMETER NoScriptDocDriftWarning
Overrides (silences) the script/doc drift warning described above. The warning is informational
only; it never blocks the commit whether this switch is passed or not.
.PARAMETER MaxChangedFileSize
Human-readable size (see Common.psm1's ConvertTo-QuietByteCount: "500KB", "1MiB", "2GiB", or a bare
integer for raw bytes) above which a changed file is flagged by the binary/size sniffer. Default
"500KB".
.PARAMETER NoCommitFileSnifferWarning
Overrides (silences) the binary/oversized-file warning described above. The warning is
informational only; it never blocks the commit whether this switch is passed or not.
.EXAMPLE
./scripts/Commit-Workspace.ps1 -Message "Add Build-Workspace DRY refactor" -CoAuthoredBy Claude
Runs every sync gate and the drift warning, then stages and commits as usual.
.EXAMPLE
./scripts/Commit-Workspace.ps1 -Message "Quick fix" -NoSyncChecks -NoScriptDocDriftWarning
Skips every documentation-sync gate and the drift warning; still stages and commits.
.EXAMPLE
./scripts/Commit-Workspace.ps1 -Message "Preview" -WhatIf
Runs the gates that only read and reports script/doc drift, but refreshes nothing, stages nothing
and commits nothing. A gate reported as Preview did not run.
.EXAMPLE
./scripts/Commit-Workspace.ps1 -Message "Commit selected changes" -NoAll
Validates and commits the prepared index; preserves unstaged changes.
.EXAMPLE
./scripts/Commit-Workspace.ps1 -Message "Vendor a tool" -MaxChangedFileSize 2MiB
Raises the binary/oversized-file sniffer's threshold to 2 MiB for this run only.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Message,
    [string]$WorkspaceRoot = (Split-Path $PSScriptRoot -Parent),
    [ValidateNotNullOrWhiteSpace()][string]$CiPlanPath = 'artifacts/plan.md',
    [switch]$Watch,
    [switch]$MergePullRequest,
    [switch]$NoBranchDelete,
    [ValidateSet('Workspace')][string]$Repository = 'Workspace',
    [string[]]$CoAuthoredBy = $null,
    [switch]$NoAll,
    [switch]$NoScriptsReadmeCheck,
    [switch]$NoDocsCreditsCheck,
    [switch]$NoCreditsCheck,
    [switch]$NoSyncChecks,
    [switch]$NoGitHubWorkflowDocsCheck,
    [switch]$NoScriptShouldProcessCheck,
    [switch]$NoResourcesCheck,
    [switch]$NoScriptContractsCheck,
    [string[]]$SkipCheck=@(),
    [switch]$NoScriptDocDriftWarning,
    [string]$MaxChangedFileSize = '500KB',
    [switch]$NoCommitFileSnifferWarning
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Commit-Workspace.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptCommitWorkspace @PSBoundParameters
