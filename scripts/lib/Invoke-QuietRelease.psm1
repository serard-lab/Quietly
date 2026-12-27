#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReleaseGit.psm1')) -DisableNameChecking -ErrorAction Stop
function Invoke-QuietScriptInvokeQuietRelease {
<#
.SYNOPSIS
Releases modules end to end: version commit on a release/* branch, pull request, required CI, merge commit, then tags.
.DESCRIPTION
Wires the release flow to the checkout's quiet Git facade, Commit-Workspace, Push-Workspace and the GitHub CLI.
See Invoke-QuietRelease.ps1 for the operator contract.
.PARAMETER WorkspaceRoot
Clean Quietly checkout; defaults to this script's checkout.
.PARAMETER Module
Discovered component aliases, full package names or All.
.PARAMETER Version
Common requested base or full version; preview counters remain independent per package.
.PARAMETER Preview
Explicit positive preview number, or null to detect the next numeric preview from local and remote tags.
.PARAMETER NextPreview
Detects the next numeric preview independently for every selected package.
.PARAMETER Message
Optional release commit message.
.PARAMETER Remote
Configured Git remote, origin by default.
.PARAMETER DeliveryBranch
Protected branch receiving the release pull request, develop by default.
.PARAMETER Resume
Receipt of an unfinished release flow to continue with its recorded request.
.PARAMETER Merge
Merges the pull request with a merge commit once the required check succeeds.
.PARAMETER PollSeconds
Interval between pull request observations, 30 seconds by default.
.PARAMETER TimeoutMinutes
Bound on waiting for the check and the merge, 360 minutes by default, since the check of a release that changes Core
waits for the engine mutation campaign; a timeout is resumable.
#>
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High',DefaultParameterSetName='Start')]
param(
    [string]$WorkspaceRoot=(Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),
    [Parameter(ParameterSetName='Start')][string[]]$Module=@('Core'),
    [Parameter(Mandatory,ParameterSetName='Start')][string]$Version,
    [Parameter(ParameterSetName='Start')][Nullable[int]]$Preview,
    [Parameter(ParameterSetName='Start')][switch]$NextPreview,
    [Parameter(ParameterSetName='Start')][string]$Message,
    [Parameter(ParameterSetName='Start')][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Remote='origin',
    [Parameter(ParameterSetName='Start')][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._/-]*\z')][string]$DeliveryBranch='develop',
    [Parameter(Mandatory,ParameterSetName='Resume')][string]$Resume,
    [switch]$Merge,
    [ValidateRange(5,3600)][int]$PollSeconds=30,
    [ValidateRange(0,1440)][double]$TimeoutMinutes=360
)
$ErrorActionPreference='Stop'
$sourceRoot=Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent
# Git's RequiredModules registration resolves Core commands from the process-global scope, so Core is
# imported globally first. Registration is in-memory only, so it also runs under -WhatIf.
$savedWhatIf=$WhatIfPreference;$savedConfirm=$ConfirmPreference
try{
    $WhatIfPreference=$false;$ConfirmPreference='None'
    foreach($component in @('Core','Git')){
        $name=Get-QuietModuleName $component
        $path=[IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath $name),($name+'.psm1'))
        $loaded=Get-Module -Name $name -All
        if($loaded -and @($loaded|Where-Object {![StringComparer]::OrdinalIgnoreCase.Equals($_.Path,$path)}).Count){throw "ReleaseFlowUnexpectedModulePath: $name; start a fresh PowerShell session."}
        $manifest=(Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath "$name/$name.psd1")
        # PSMutant-Equivalent: -ceq -> -eq: The component is one of the two literals Core and Git of the loop, which do not differ by case only.
        if($component -ceq 'Core'){Import-Module $manifest -Scope Global -ErrorAction Stop -DisableNameChecking}
        elseif(!$loaded){Import-Module $manifest -ErrorAction Stop -DisableNameChecking}
        if(![StringComparer]::OrdinalIgnoreCase.Equals((Get-Module -Name $name).Path,$path)){throw "ReleaseFlowUnexpectedModulePath: $name"}
    }
}finally{$WhatIfPreference=$savedWhatIf;$ConfirmPreference=$savedConfirm}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReleaseFlow.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop
$WorkspaceRoot=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path))
$scriptDirectory=[IO.Path]::GetDirectoryName($PSScriptRoot)

function Invoke-QuietReleaseGit {
    <#
    .SYNOPSIS
    Runs one explicit Git operation of the release flow through the shared bounded release Git runner.
    .PARAMETER Arguments
    Exact native arguments; no shell expansion or implicit retries.
    #>
    param([string[]]$Arguments)
    Invoke-QuietReleaseGitOperation -WorkspaceRoot $WorkspaceRoot -Label 'release-flow' -FailureCode 'ReleaseFlowGitFailed' -Arguments $Arguments
}

$repository=(Invoke-QuietReleaseGit @('rev-parse','--show-toplevel')).Value
$comparison=if($IsWindows){[StringComparison]::OrdinalIgnoreCase}else{[StringComparison]::Ordinal} # coverage: windows-only
if(!$WorkspaceRoot.Equals([IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($repository)),$comparison)){throw 'ReleaseFlowWorkspaceMustBeRepositoryRoot'}
$options=@{WorkspaceRoot=$WorkspaceRoot;Merge=$Merge;PollSeconds=$PollSeconds;TimeoutMinutes=$TimeoutMinutes
    GitCommand={param($arguments) Invoke-QuietReleaseGit -Arguments $arguments}
    CommitCommand={
        param($root,$message,$paths)
        Add-QuietReleaseCommitPaths -GitCommand {param($arguments) Invoke-QuietReleaseGit -Arguments $arguments} -Paths $paths
        & ([IO.Path]::Combine($scriptDirectory,'Commit-Workspace.ps1')) -WorkspaceRoot $root -NoAll -Message $message -Confirm:$false|Out-Null
    }
    PushBranchCommand={
        param($root,$remote,$branch)
        if($branch -cnotmatch '\Arelease/'){throw 'ReleaseFlowPushRestrictedToReleaseBranches'}
        & ([IO.Path]::Combine($scriptDirectory,'Push-Workspace.ps1')) -WorkspaceRoot $root -Remote $remote -Branch $branch -Confirm:$false|Out-Null
    }
    GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $WorkspaceRoot gh $arguments}}
# PSMutant-Equivalent: -ceq -> -eq: PowerShell reports the declared name of the parameter set, Start or Resume, never in another case.
if($PSCmdlet.ParameterSetName -ceq 'Resume'){
    $options.Resume=$Resume
    $action='Resume the release flow recorded in '+$Resume+'; merge='+[bool]$Merge
}else{
    foreach($key in @('Module','Version','NextPreview','Message','Remote','DeliveryBranch')){if($PSBoundParameters.ContainsKey($key)){$options[$key]=$PSBoundParameters[$key]}}
    if($PSBoundParameters.ContainsKey('Preview')){$options.Preview=$Preview;$options.PreviewSpecified=$true}
    $action='Release '+(@($Module) -join ',')+' '+$Version+' through a release/* pull request into '+$DeliveryBranch+'; merge='+[bool]$Merge+'; tags follow the merge'
}
# One confirmation covers the whole flow; WhatIf delegates to the flow's local-only provisional plan.
if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,$action)){
    if($WhatIfPreference){Invoke-QuietReleaseFlow @options -WhatIf}
    return
}
Invoke-QuietReleaseFlow @options -WhatIf:$false -Confirm:$false

}
Export-ModuleMember -Function 'Invoke-QuietScriptInvokeQuietRelease'
