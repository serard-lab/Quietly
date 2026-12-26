#requires -Version 7.7
<#
.SYNOPSIS
Emits a revision-bound qualification receipt only after every required job succeeds.
.DESCRIPTION
The receipt lists every result a job of this run reused from an earlier green run (ReusedResults). Reuse never
qualifies a delivery: with any reused result the gate still accepts the run, but writes no qualified_sha.
.PARAMETER Suite
Selected companion scope. Local full qualification includes native mutation.
.PARAMETER Revision
Exact workflow commit, never a mutable branch name.
.PARAMETER WindowsResult
Aggregate Windows matrix result supplied by GitHub needs.
.PARAMETER LinuxResult
Aggregate Linux matrix result supplied by GitHub needs.
.PARAMETER PerformanceResult
Matrix profiling/readable-report job result; required for scopes declaring Core evidence.
.PARAMETER IndependenceResult
Result of the job that builds Core without the Git companion and runs its suite (Test-CoreIndependence.ps1);
required for scopes declaring Core evidence.
.PARAMETER SkipTty
Explicit GitHub CI scope excluding TTY/PTY campaigns; recorded as excluded, never passed.
.PARAMETER MutationResult
Native mutation job result supplied by GitHub needs.
.PARAMETER ToolingResult
Repository automation result.
.PARAMETER ToolingMutationResult
Result of the PSMutant script mutation batches.
.PARAMETER ToolingCompletionResult
Result of the check that every selected module has a complete PSMutant report.
.PARAMETER ToolingWorkflowResult
Overall reusable workflow result, including setup and artifact failures.
.PARAMETER RequireTooling
Requires both tooling campaigns before accepting this revision.
.PARAMETER ReuseDirectory
Optional directory of the reuse receipts that jobs of this run published (Invoke-CiResultCache.ps1 -Action Use).
.PARAMETER ReceiptPath
Saved qualification decision, including unsuccessful decisions.
.PARAMETER OutputPath
GitHub step output file. The qualified_sha output is appended only on success without a reused result.
.PARAMETER WorkspaceRoot
Checkout whose suite declarations decide whether Core native evidence is required.
#>
[CmdletBinding(SupportsShouldProcess)]param(
    [string]$Suite='All',
    [switch]$SkipTty,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{40}$')][string]$Revision,
    [Parameter(Mandatory)][string]$WindowsResult,
    [Parameter(Mandatory)][string]$LinuxResult,
    [string]$PerformanceResult='skipped',
    [string]$IndependenceResult='skipped',
    [Parameter(Mandatory)][string]$MutationResult,
    [string]$ToolingResult='skipped',[string]$ToolingMutationResult='skipped',[switch]$RequireTooling,
    [AllowEmptyString()][string]$ToolingCompletionResult='skipped',[AllowEmptyString()][string]$ToolingWorkflowResult='skipped',
    [string]$ReuseDirectory,
    [Parameter(Mandatory)][string]$ReceiptPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent)
)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Assert-QualificationGate')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiCompanions.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiResultReuse.psm1')) -DisableNameChecking -ErrorAction Stop
$selection=Resolve-QuietCiCompanions (Read-QuietCiCompanions $WorkspaceRoot) -Suite $Suite
$mutationRequired=!$SkipTty -and $selection.HasCoreEvidence
$mutationExpected=if($mutationRequired){'success'}else{'skipped'}
$performanceRequired=$selection.HasCoreEvidence
$performanceExpected=if($performanceRequired){'success'}else{'skipped'}
$toolingExpected=if($RequireTooling){'success'}else{'skipped'}
$toolingReady=if($RequireTooling){$ToolingWorkflowResult -ceq 'success' -and $ToolingResult -ceq 'success' -and $ToolingMutationResult -ceq 'success' -and $ToolingCompletionResult -ceq 'success'}else{$ToolingWorkflowResult -ceq 'skipped' -and $ToolingCompletionResult -ceq 'skipped'}
$ready=$WindowsResult -ceq 'success' -and $LinuxResult -ceq 'success' -and $MutationResult -ceq $mutationExpected -and $PerformanceResult -ceq $performanceExpected -and $IndependenceResult -ceq $performanceExpected -and $ToolingResult -ceq $toolingExpected -and $ToolingMutationResult -ceq $toolingExpected -and $toolingReady
$tree=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','HEAD^{tree}')
$reused=@(if($ReuseDirectory){foreach($receipt in (Read-QuietCiResultReuseReceipts -Directory $ReuseDirectory)){foreach($result in @($receipt.Results)){[ordered]@{Job=$receipt.Job;Kind=$receipt.Kind;Subject=$result.Subject;Revision=$result.Revision;RunId=[string]$result.RunId}}}})
[void][IO.Directory]::CreateDirectory((Split-Path ([IO.Path]::GetFullPath($ReceiptPath,$PWD.Path)) -Parent))
Write-WorkspaceJson $ReceiptPath @{Revision=$Revision;Tree=$tree;Suite=$Suite;Ready=$ready;Windows=$WindowsResult;Linux=$LinuxResult;Performance=$PerformanceResult;PerformanceRequired=$performanceRequired;Independence=$IndependenceResult;IndependenceRequired=$performanceRequired;Mutation=$MutationResult;MutationRequired=$mutationRequired;Tooling=$ToolingResult;ToolingMutation=$ToolingMutationResult;ToolingCompletion=$ToolingCompletionResult;ToolingWorkflow=$ToolingWorkflowResult;ToolingRequired=[bool]$RequireTooling;ReusedResults=$reused;RunId=$env:GITHUB_RUN_ID;RunAttempt=$env:GITHUB_RUN_ATTEMPT;TtyQualification=$(if($SkipTty){'Excluded'}elseif($mutationRequired){'Required for selected Core evidence'}else{'Not required by selected suites'})}
if(!$ready){throw 'QualificationRejected: every required job must succeed for this revision.'}
if($reused.Count){Write-Host "Qualification accepted with $($reused.Count) reused results: qualified_sha withheld, reuse never qualifies a delivery.";return}
[void][IO.File]::AppendAllTextAsync($OutputPath,("qualified_sha=$Revision`n"),[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
