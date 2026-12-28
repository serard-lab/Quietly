#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop

function Invoke-QuietScriptCommitWorkspace {
<#
.SYNOPSIS
Commits the monorepo once and optionally pushes and follows its existing pull request.
.DESCRIPTION
Before staging, runs Invoke-WorkspaceChecks.ps1: script layout/naming, script docs, workflow receipts/graphs/index,
new-script WhatIf/Confirm support, documentation credits and aggregate credits. The same registry
validates exported staged snapshots with NoAll. Explicit skip switches or SkipCheck report omissions;
NoSyncChecks skips documentation checks but retains independent script layout and safety checks.
ScriptAnalyzer runs as part of the shared registry. An empty test/scripts/ScriptAnalyzer.baseline.json
is allowed because it records no accepted findings; a non-empty baseline must match HEAD. The
analyzer still fails on any finding that is not covered by the baseline.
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
    [string]$WorkspaceRoot = (Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),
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
    $null = $SkipCheck
    $null = $NoScriptContractsCheck
    $null = $NoResourcesCheck
    $null = $NoScriptShouldProcessCheck
    $null = $NoGitHubWorkflowDocsCheck
    $null = $NoSyncChecks
    $null = $NoCreditsCheck
    $null = $NoDocsCreditsCheck
    $null = $NoScriptsReadmeCheck
    $null = $Repository
$ErrorActionPreference = 'Stop'
$WorkspaceRoot = [IO.Path]::GetFullPath($WorkspaceRoot, $PWD.ProviderPath)
$planPath = [IO.Path]::GetFullPath($CiPlanPath, $WorkspaceRoot)
$maxChangedFileBytes = ConvertTo-QuietByteCount $MaxChangedFileSize


$knownCoAuthors = @{Claude = 'Claude Sonnet 5 <noreply@anthropic.com>'; Codex = 'Codex <noreply@openai.com>' }
$trailers = [Collections.Generic.List[string]]::new()
foreach ($entry in $CoAuthoredBy) {
    $resolved = if ($knownCoAuthors.ContainsKey($entry)) { $knownCoAuthors[$entry] } else { $entry }
    $trailer = 'Co-Authored-By: ' + $resolved
    if ($Message.Contains($trailer) -or $trailers.Contains($trailer)) { continue }
    $trailers.Add($trailer)
}
$finalMessage = if ($trailers.Count) { $Message.TrimEnd() + "`n`n" + ($trailers -join "`n") } else { $Message }

if(!$NoAll){Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $WorkspaceRoot}
if (!$NoAll) { Invoke-QuietCommitChecks -Root $WorkspaceRoot }

if (!$NoScriptDocDriftWarning) {
    $tracked = @(if($NoAll){& git -C $WorkspaceRoot diff --cached --name-only}else{try { & git -C $WorkspaceRoot diff --name-only HEAD } catch { @() }})
    $untracked = @(if(!$NoAll){& git -C $WorkspaceRoot ls-files --others --exclude-standard})
    # Git prints every path with forward slashes, on Windows too.
    $changedPaths = @($tracked + $untracked | Where-Object { $_ } | Sort-Object -Unique)
    Test-QuietScriptDocDrift -ChangedPaths $changedPaths
}

if (!$NoCommitFileSnifferWarning) {
    Test-QuietCommitFileSniffer -WorkspaceRoot $WorkspaceRoot -MaxBytes $maxChangedFileBytes
}

if($NoAll){Assert-QuietStagedWorkspaceChecks -WorkspaceRoot $WorkspaceRoot}

if (!$NoAll -and $PSCmdlet.ShouldProcess($WorkspaceRoot, "git add --all --")) {
    $null = Invoke-WorkspaceNative git @('-C', $WorkspaceRoot, 'add', '--all', '--') $WorkspaceRoot
}
if(!$NoAll){Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $WorkspaceRoot}
if ($PSCmdlet.ShouldProcess($WorkspaceRoot, "git commit -m <message>")) {
    Invoke-WorkspaceNative git @('-C', $WorkspaceRoot, 'commit', '-m', $finalMessage) $WorkspaceRoot
    $revision = $null
    $planReady = $false
    try {
        $revision = Get-QuietCommitPlanRevision @('rev-parse','HEAD')
        Write-QuietCommitCiPlan -Revision $revision
        $planReady = $true
    } catch {
        Write-Warning "Commit succeeded ($revision). CI plan generation failed for '$planPath': $($_.Exception.Message)"
    }
    if($Watch -or $MergePullRequest){
        if(!$planReady){throw "CommitWorkspacePullRequestPlanUnavailable: commit $revision succeeded; a matching CI plan is required before pushing."}
        Send-QuietCommitToPullRequest -WorkspaceRoot $WorkspaceRoot -Revision $revision -MergePullRequest:$MergePullRequest -NoBranchDelete:$NoBranchDelete
    }
}

}

function Send-QuietCommitToPullRequest {
    <#
    .SYNOPSIS
    Pushes a new commit to its existing pull request and follows it, once the caller approves that step.
    .DESCRIPTION
    The step has its own approval, after the one of the commit: a preview pushes nothing, and a confirmation
    asked for the commit is asked again for the push. The approved step runs without a further prompt.
    .PARAMETER WorkspaceRoot
    Repository whose current branch is pushed.
    .PARAMETER Revision
    SHA of the commit to deliver.
    .PARAMETER MergePullRequest
    Squash-merges the pull request after its required CI.
    .PARAMETER NoBranchDelete
    Preserves the source branch after the merge.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Revision,[switch]$MergePullRequest,[switch]$NoBranchDelete)
    $action=if($MergePullRequest){'Push, watch and merge the existing pull request after required CI'}else{'Push and watch the existing pull request'}
    if($PSCmdlet.ShouldProcess($Revision,$action)){
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'Merge-PullRequest.psm1')) -DisableNameChecking -ErrorAction Stop
        Invoke-QuietCommitPullRequest -WorkspaceRoot $WorkspaceRoot -Revision $Revision -MergePullRequest:$MergePullRequest -NoBranchDelete:$NoBranchDelete -Confirm:$false
    }
}

function Invoke-QuietCommitChecks {
    <#
    .SYNOPSIS
    Maps compatibility switches to the shared registry, for either working-tree or index validation.
    .PARAMETER Root
    Exact tree or staged snapshot being checked.
    #>
    param([string]$Root)
    $null=Get-QuietWorkspaceProjects $Root
    $skipped=@($SkipCheck)
    if($NoSyncChecks -or $NoScriptsReadmeCheck){$skipped+='ScriptsReadme'}
    if($NoSyncChecks -or $NoDocsCreditsCheck){$skipped+='DocsCredits'}
    if($NoSyncChecks -or $NoCreditsCheck){$skipped+='Credits'}
    if($NoSyncChecks -or $NoGitHubWorkflowDocsCheck){$skipped+='GitHubWorkflowDocs'}
    if($NoScriptShouldProcessCheck){$skipped+='ScriptShouldProcess'}
    if($NoSyncChecks -or $NoResourcesCheck){$skipped+='Resources'}
    if($NoSyncChecks -or $NoScriptContractsCheck){$skipped+='ScriptContracts'}
    Invoke-WorkspaceChecksForCommit -Root $Root -Skipped $skipped
}
function Invoke-QuietWorkspaceRegistry {
    <#
    .SYNOPSIS
    In-process seam that invokes the trusted registry script for the working tree.
    .PARAMETER RegistryPath
    Absolute path of Invoke-WorkspaceChecks.ps1.
    .PARAMETER WorkspaceRoot
    Tree passed to the registry.
    .PARAMETER Skipped
    Registry names to omit explicitly.
    .PARAMETER SyncGitHubWorkflowDocs
    Requests regeneration of the workflow documentation before the check.
    .PARAMETER Preview
    Forwards the WhatIf preference to the registry.
    #>
    param([string]$RegistryPath,[string]$WorkspaceRoot,[string[]]$Skipped,[switch]$SyncGitHubWorkflowDocs,[switch]$Preview)
    & $RegistryPath -WorkspaceRoot $WorkspaceRoot -SkipCheck $Skipped -SyncGitHubWorkflowDocs:$SyncGitHubWorkflowDocs -WhatIf:$Preview
}

function Invoke-WorkspaceChecksForCommit {
    <#
    .SYNOPSIS
    Runs the registry from the trusted script location against the selected tree.
    .PARAMETER Root
    Tree whose content is checked.
    .PARAMETER Skipped
    Explicitly omitted registry names.
    #>
    param([string]$Root,[string[]]$Skipped)
    $registry=[IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),'Invoke-WorkspaceChecks.ps1')
    $skips=@($Skipped|Sort-Object -Unique)
    if ($Root -ceq $WorkspaceRoot) {
        $sync = 'GitHubWorkflowDocs' -cnotin $skips -and (Test-QuietCommitWorkflowChanges -WorkspaceRoot $Root)
        Invoke-QuietWorkspaceRegistry -RegistryPath $registry -WorkspaceRoot $Root -Skipped $skips -SyncGitHubWorkflowDocs:$sync -Preview:$WhatIfPreference
        return
    }
    # A parser loaded from a prepared snapshot locks its DLL on Windows until process exit.
    # Run the trusted registry in a child process before deleting that owned snapshot.
    $skipLiteral=(@($skips|ForEach-Object {"'"+[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($_)+"'"}) -join ',')
    $code="`$ErrorActionPreference='Stop';try{& '"+[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($registry)+"' -WorkspaceRoot '"+[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Root)+"' -SkipCheck @("+$skipLiteral+")|ForEach-Object {[Console]::Out.WriteLine('QUIET_INDEX_CHECK:'+(`$_|ConvertTo-Json -Compress -Depth 4))}}catch{[Console]::Error.WriteLine('QUIET_INDEX_ERROR:'+(`$_.Exception.Message|ConvertTo-Json -Compress));exit 1}"
    $state=@{Failure=$null;Checks=[Collections.Generic.List[object]]::new()}
    $result=Invoke-CiProcess -FilePath (Get-Command pwsh -CommandType Application|Select-Object -First 1).Source -ArgumentList @('-NoProfile','-NonInteractive','-OutputFormat','Text','-EncodedCommand',[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 600 -State $state -OnOutput {
        param($processEvent,$state)
        foreach($line in $processEvent.Text.Split([char]10,[StringSplitOptions]::RemoveEmptyEntries)){
            if($line.StartsWith('QUIET_INDEX_ERROR:',[StringComparison]::Ordinal)){$state.Failure=$line.Substring(18)|ConvertFrom-Json}
            elseif($line.StartsWith('QUIET_INDEX_CHECK:',[StringComparison]::Ordinal)){$state.Checks.Add(($line.Substring(18)|ConvertFrom-Json))}
            else{Write-Host $line}
        }
    }
    if($result.Outcome -ne 'Success'){
        if($state.Failure){throw $state.Failure}
        throw 'CommitWorkspaceIndexChecksFailed'
    }
    $state.Checks.ToArray()
}

function Wait-QuietCommitSnapshotRetry {
    <#
    .SYNOPSIS
    Pauses before the next attempt to delete a snapshot another process still holds.
    .PARAMETER Milliseconds
    Length of the pause.
    #>
    param([Parameter(Mandatory)][int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}

function Remove-QuietCommitSnapshot {
    <#
    .SYNOPSIS
    Deletes a temporary index snapshot, retrying files that a scanner or an exiting child process still holds.
    .DESCRIPTION
    A missing directory is a no-op. On Windows an I/O or access failure is retried up to 9 times, 100 ms apart,
    each attempt deleting what is left; any other failure, and the last one, is raised unchanged.
    .PARAMETER Path
    Absolute snapshot directory, already checked against its dedicated temporary root by the caller.
    #>
    param([Parameter(Mandatory)][string]$Path)
    for($attempt=0;$attempt -le 9;$attempt++){ # coverage: windows-only
        if(![IO.Directory]::Exists($Path)){return}
        try{Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false;return}
        catch{
            $cause=$_.Exception.GetBaseException()
            if(!$IsWindows -or $attempt -ge 9 -or !($cause -is [IO.IOException] -or $cause -is [UnauthorizedAccessException])){throw}
            Wait-QuietCommitSnapshotRetry -Milliseconds 100 # coverage: windows-only
        }
    }
}

function Assert-QuietStagedWorkspaceChecks {
    <#
    .SYNOPSIS
    Checks a prepared index's manifests and policy without staging working-tree changes.
    .PARAMETER WorkspaceRoot
    Repository whose index is exported read-only to an owned temporary snapshot.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $changes=Invoke-CiProcess -FilePath git -ArgumentList @('-C',$WorkspaceRoot,'diff','--cached','--quiet','--exit-code') -WorkingDirectory $WorkspaceRoot
    if($changes.ExitCode -eq 0){throw 'CommitWorkspaceNothingStaged'}
    if($changes.ExitCode -ne 1 -or $changes.Outcome -ne 'Failed'){throw 'CommitWorkspaceIndexUnavailable'}
    $temporaryRoot=[IO.Path]::GetFullPath([IO.Path]::Combine('.tmp','commit-index'),[IO.Path]::GetFullPath($WorkspaceRoot))
    $snapshot=[IO.Path]::GetFullPath(([IO.Path]::Combine($temporaryRoot,([guid]::NewGuid().ToString('N')))))
    [void][IO.Directory]::CreateDirectory($snapshot)
    # The snapshot is no repository. Git must not take the enclosing workspace, which ignores it, for its repository.
    $ceiling=$env:GIT_CEILING_DIRECTORIES
    try{
        $env:GIT_CEILING_DIRECTORIES=$temporaryRoot
        $null=Invoke-WorkspaceNative git @('-C',$WorkspaceRoot,'checkout-index','--all',('--prefix='+($snapshot.Split([IO.Path]::DirectorySeparatorChar) -join '/')+'/')) $WorkspaceRoot
        Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $WorkspaceRoot -BaselineRoot $snapshot -IndexOnly
        Invoke-QuietCommitChecks -Root $snapshot
        Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $WorkspaceRoot -BaselineRoot $snapshot -IndexOnly
    }finally{
        $env:GIT_CEILING_DIRECTORIES=$ceiling
        # The absolute, generated snapshot was checked against its dedicated temporary root above.
        Remove-QuietCommitSnapshot -Path $snapshot
    }
}

function Assert-QuietCommitScriptAnalysisBaseline {
    <#
    .SYNOPSIS
    Allows an empty baseline and otherwise requires it to match HEAD.
    .PARAMETER WorkspaceRoot
    Repository whose HEAD and optional index are checked.
    .PARAMETER BaselineRoot
    Tree whose analyzer baseline is being validated. This is the prepared snapshot with NoAll.
    .PARAMETER IndexOnly
    Compare only the index with HEAD.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$BaselineRoot=$WorkspaceRoot,[switch]$IndexOnly)
    $baselinePath=[IO.Path]::Combine($BaselineRoot,'test','scripts','ScriptAnalyzer.baseline.json')
    if(!(Test-Path -LiteralPath $baselinePath -PathType Leaf)){throw 'CommitWorkspaceScriptAnalysisBaselineInvalid: baseline file is missing.'}
    try{$baseline=Get-Content -LiteralPath $baselinePath -Raw -Encoding utf8|ConvertFrom-Json -ErrorAction Stop}catch{throw 'CommitWorkspaceScriptAnalysisBaselineInvalid: malformed JSON.'}
    if($baseline.SchemaVersion -ne 1 -or [string]::IsNullOrWhiteSpace([string]$baseline.Analyzer) -or $null -eq $baseline.Entries){throw 'CommitWorkspaceScriptAnalysisBaselineInvalid: invalid schema.'}
    if(@($baseline.Entries).Count -eq 0){return}
    $comparisons=if($IndexOnly){@('index')}else{@('worktree','index')}
    foreach($comparison in $comparisons){
        $arguments=@('-C',$WorkspaceRoot,'diff','--quiet','--exit-code')
        # PSMutant-Equivalent: -ceq -> -eq: $comparison is one of the literals worktree and index listed above, and neither differs from index by case only.
        if($comparison -ceq 'index'){$arguments+='--cached'}
        $arguments+=@('HEAD','--','test/scripts/ScriptAnalyzer.baseline.json')
        $result=Invoke-CiProcess -FilePath git -ArgumentList $arguments -WorkingDirectory $WorkspaceRoot
        if($result.Outcome -ceq 'Success' -and $result.ExitCode -eq 0){continue}
        if($result.Outcome -ceq 'Failed' -and $result.ExitCode -eq 1){throw 'CommitWorkspaceScriptAnalysisBaselineChanged: a non-empty test/scripts/ScriptAnalyzer.baseline.json must match HEAD.'}
        throw ('CommitWorkspaceScriptAnalysisBaselineCheckFailed: '+$comparison+' comparison '+$result.Outcome+' exit='+$result.ExitCode)
    }
}

function Test-QuietScriptDocDrift {
    <#
    .SYNOPSIS
    Warns when a changed script file has no matching change to its mirrored doc under docs/scripts/.
    .PARAMETER ChangedPaths
    Repository-relative, forward-slash paths about to be committed (working tree + staged + untracked).
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ChangedPaths)
    $scriptsPrefix = 'scripts/'
    $selfName = 'Commit-Workspace.ps1'
    $changedScripts = @($ChangedPaths | Where-Object {
        $_.StartsWith($scriptsPrefix) -and $_ -match '\.(ps1|psm1)$' -and (Split-Path $_ -Leaf) -ne $selfName
    })
    foreach ($scriptRelative in $changedScripts) {
        $underScripts = $scriptRelative.Substring($scriptsPrefix.Length)
        $docRelative = 'docs/scripts/' + $underScripts.Substring(0, $underScripts.LastIndexOf('.')) + '.md'
        if ($ChangedPaths -notcontains $docRelative) {
            Write-Warning "ScriptDocDrift: $scriptRelative changed without a matching change to $docRelative. Update the doc, or pass -NoScriptDocDriftWarning to override."
        }
    }
}

function Test-QuietBinaryContent {
    <#
    .SYNOPSIS
    Applies the standard git/diff NUL-byte heuristic to a file's leading bytes.
    .PARAMETER Path
    Absolute path of an existing, readable file.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $stream = [IO.File]::OpenRead($Path)
    try {
        $buffer = [byte[]]::new([Math]::Min(8000, $stream.Length))
        $read = $stream.Read($buffer, 0, $buffer.Length)
        return [Array]::IndexOf($buffer, [byte]0, 0, $read) -ge 0
    } finally { $stream.Dispose() }
}

function Test-QuietCommitFileSniffer {
    <#
    .SYNOPSIS
    Warns (non-blocking) about a changed file that is binary content or larger than MaxBytes,
    unless it is already declared binary in .gitattributes.
    .PARAMETER WorkspaceRoot
    Repository whose pending changes (tracked + untracked, as `git status` reports them) are inspected.
    .PARAMETER MaxBytes
    Size threshold in bytes above which a non-exempted file is reported.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot, [Parameter(Mandatory)][long]$MaxBytes)
    # The module lives next to this script's own real location, not under the (possibly disposable
    # or fixture) $WorkspaceRoot being committed - matches the Measure-ColdStart.ps1 guard idiom.
    $moduleRoot = Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent
    foreach($name in @('Core','Git')){
        $moduleName=Get-QuietModuleName $name
        $expected=[IO.Path]::GetFullPath([IO.Path]::Combine((Resolve-QuietWorkspacePath $moduleRoot $moduleName),($moduleName+'.psm1')))
        foreach($loaded in @(Get-Module $moduleName -All)){
            if($loaded.Path -cne $expected){throw ('CommitLocalModulePathMismatch: '+$moduleName+'; start a fresh session.')}
        }
    }
    $coreManifest=[IO.Path]::Combine($moduleRoot,'src/Core/src/Quietly/Quietly.psd1')
    # Git's RequiredModules registration resolves Core commands from the process-global scope.
    # The top-level code of a module reads the preferences of that scope too, never those of this function, and
    # pwsh -File binds the -WhatIf and -Confirm of the entry point there: Core would only preview its quiet alias.
    $savedWhatIf=$global:WhatIfPreference;$savedConfirm=$global:ConfirmPreference
    try{
        # In-memory command registration is required even for a read-only preview.
        $global:WhatIfPreference=$false;$global:ConfirmPreference='None'
        Import-Module $coreManifest -Scope Global -DisableNameChecking -ErrorAction Stop
        if (-not (Get-Module Quietly.Git)) { Import-Module ([IO.Path]::Combine($moduleRoot,'src/Git/src/Quietly.Git/Quietly.Git.psd1')) -DisableNameChecking -ErrorAction Stop }
    }finally{$global:WhatIfPreference=$savedWhatIf;$global:ConfirmPreference=$savedConfirm}
    $status = quiet -AsObject -WorkingDirectory $WorkspaceRoot git status
    if ($status.Outcome -ne 'Success') {
        Write-Warning "CommitFileSniffer: could not read 'git status' via quiet (Outcome=$($status.Outcome)); skipping the binary/oversized-file check."
        return
    }
    foreach ($entry in @($status.Data.Entries)) {
        if ($entry.Kind -eq 'Ignored') { continue }
        if ($entry.Path -isnot [string]) { continue }
        if ($entry.Status -and $entry.Status.Contains('D')) { continue }
        $full = (Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $entry.Path)
        if (!(Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $attr = quiet -AsObject -WorkingDirectory $WorkspaceRoot -- git check-attr binary -- $entry.Path
        # One path and one attribute give one entry; no entry compares as $null.
        if ($attr.Outcome -eq 'Success' -and $attr.Data.Entries.Value -ceq 'set') { continue }
        $size = (Get-Item -LiteralPath $full -Force).Length
        $isBinary = Test-QuietBinaryContent -Path $full
        if ($isBinary -or $size -gt $MaxBytes) {
            $reason = if ($isBinary) { 'binary content' } else { "size $size bytes exceeds $MaxBytes bytes" }
            Write-Warning "CommitFileSniffer: $($entry.Path) ($reason). Mark it binary in .gitattributes if intentional, or pass -NoCommitFileSnifferWarning to override."
        }
    }
}

function Get-QuietCommitPlanRevision {
    <#
    .SYNOPSIS
    Reads and validates a Git revision for the post-commit planner.
    .PARAMETER Arguments
    Git arguments for a query returning one SHA or an optional ref that does not exist.
    #>
    param([string[]]$Arguments)
    $state = @{ Sha = $null }
    $result = Invoke-CiProcess -FilePath git -ArgumentList $Arguments -WorkingDirectory $WorkspaceRoot -State $state -OnOutput {
        param($record, $state)
        if ($record.Stream -ceq 'stdout') { $state.Sha = $record.Text }
    }
    if ($result.Outcome -ceq 'Success' -and $state.Sha -cmatch '\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z') { return $state.Sha }
    if ($result.ExitCode -ne 1 -or '--quiet' -cnotin $Arguments) { throw "CommitWorkspacePlanRevisionUnavailable: $($Arguments -join ' ')" }
}

function Write-QuietCommitCiPlan {
    <#
    .SYNOPSIS
    Generates the Markdown CI forecast from the committed source tree.
    .PARAMETER Revision
    SHA of the newly created commit.
    #>
    param([string]$Revision)
    $delivery = Get-QuietCommitPlanRevision @('rev-parse','--verify','--quiet','refs/remotes/origin/develop')
    $base = if ($delivery) {
        Get-QuietCommitPlanRevision @('merge-base',$delivery,$Revision)
    } else {
        Get-QuietCommitPlanRevision @('rev-parse','--verify','--quiet',($Revision+'^'))
    }
    if (!$base) { $base = '4b825dc642cb6eb9a060e54bf8d69288fbee4904' }

    $temporaryRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $snapshot = [IO.Path]::GetFullPath(('quiet-commit-plan-'+[guid]::NewGuid().ToString('N')), $temporaryRoot)
    $archive = $snapshot+'.tar'
    [void][IO.Directory]::CreateDirectory($snapshot)
    try {
        $null = Invoke-WorkspaceNative git @('archive','--format=tar',('--output='+$archive),$Revision) $WorkspaceRoot
        # PSMutant-Equivalent: $false -> $true: the snapshot directory is created empty above and a Git archive lists each path once, so no file is there to overwrite.
        [System.Formats.Tar.TarFile]::ExtractToDirectory($archive,$snapshot,$false)
        $coreName = 'Quietly'
        $sourceCore = Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $coreName
        $snapshotCore = Resolve-QuietWorkspacePath -WorkspaceRoot $snapshot -RelativePath $coreName
        $parser = [IO.Path]::Combine($sourceCore,'resources/yaml/YamlDotNet.dll')
        if ([IO.File]::Exists($parser)) {
            $destination = [IO.Path]::Combine($snapshotCore,'resources/yaml/YamlDotNet.dll')
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Copy($parser,$destination,$true)
        }
        $planner = [IO.Path]::Combine([IO.Path]::GetDirectoryName($PSScriptRoot),'New-CiImpactPlan.ps1')
        # Loading the snapshot's YAML parser in a child releases its file before Windows cleanup.
        $diagnostics = [Collections.Generic.Queue[string]]::new()
        $result = Invoke-CiProcess -FilePath pwsh -ArgumentList @('-NoProfile','-NonInteractive','-File',$planner,'-WorkspaceRoot',$WorkspaceRoot,'-SourceRoot',$snapshot,'-Base',$base,'-Revision',$Revision,'-MarkdownPath',$planPath) -WorkingDirectory $WorkspaceRoot -State $diagnostics -OnOutput {
            param($record,$state)
            if ($record.Stream -ceq 'stderr') {
                if ($state.Count -eq 8) { $null = $state.Dequeue() }
                $state.Enqueue($record.Text)
            } else { Write-Host $record.Text }
        }
        if ($result.Outcome -cne 'Success' -or ![IO.File]::Exists($planPath)) {
            throw "CommitWorkspacePlanUnavailable ($($result.Outcome)): $($diagnostics -join ' ')"
        }
        Write-Host "CI plan for $Revision written to $planPath"
    } finally {
        # Deleting a file that was never written is a no-op.
        [IO.File]::Delete($archive)
        Remove-QuietCommitSnapshot -Path $snapshot
    }
}

function Test-QuietCommitWorkflowChanges {
    <#
    .SYNOPSIS
    Checks for staged, unstaged or untracked changes under the workflow documentation inputs.
    .PARAMETER WorkspaceRoot
    Git working tree whose pending changes are inspected.
    #>
    param([string]$WorkspaceRoot)
    $state = @{ Changed = $false }
    $result = Invoke-CiProcess -FilePath git -ArgumentList @(
        '--no-optional-locks','status','--porcelain=v1','--untracked-files=all','--no-renames','--',
        'scripts/','.github/workflows/'
    ) -WorkingDirectory $WorkspaceRoot -State $state -OnOutput {
        param($record,$state)
        if ($record.Stream -ceq 'stdout' -and $record.Text) { $state.Changed = $true }
    }
    if ($result.Outcome -cne 'Success') { throw 'CommitWorkspaceWorkflowChangesUnavailable' }
    $state.Changed
}

Export-ModuleMember -Function 'Invoke-QuietScriptCommitWorkspace'
