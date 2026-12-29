#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietScriptGetQuietReleasePlan {
<#
.SYNOPSIS
Validates a module-specific publication tag and optionally writes bounded GitHub job outputs.
.PARAMETER Tag
Exact pushed tag, such as Quietly/v0.2.0-preview; must match its script module and manifest.
.PARAMETER WorkspaceRoot
Selected Quietly source checkout.
.PARAMETER OutputPath
Optional GitHub output file receiving the validated module and version.
.PARAMETER ReadBatch
Reads the annotated tag and verifies every batch tag points to Revision on origin before emitting leader outputs.
.PARAMETER Revision
Exact workflow commit required with ReadBatch. WhatIf makes no Git or remote probes.
.PARAMETER DeliveryBranch
With ReadBatch, branch of origin that must contain Revision, such as develop: a tag on a commit that no pull request
merged into it is refused. The branch is fetched from origin, which also serves a shallow checkout of the tag. A name
that is not a plain branch name, the empty name included, is refused.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Tag,[string]$WorkspaceRoot=(Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),[string]$OutputPath,[switch]$ReadBatch,[string]$Revision,[string]$DeliveryBranch)
$ErrorActionPreference='Stop'
# The name is checked here, not by an attribute of the parameter: an attribute sits on a line that no command runs,
# so the script mutation could not judge its pattern. A name that is given is checked even when it is empty.
if($PSBoundParameters.ContainsKey('DeliveryBranch')){
    if($DeliveryBranch -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._/-]*\z'){throw 'ReleaseDeliveryBranchInvalid'}
    if(!$ReadBatch){throw 'ReleaseDeliveryBranchRequiresReadBatch'}
}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
$plan=Resolve-QuietGalleryReleaseTag -WorkspaceRoot $WorkspaceRoot -Tag $Tag
$batchOutputs=''
if($ReadBatch){
    if(!$PSCmdlet.ShouldProcess($Tag,'Read annotated release batch and verify remote tag commits')){return}
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
    function Read-ReleaseGitMetadata {
        <#
        .SYNOPSIS
        Reads bounded administrative tag metadata with exact arguments.
        .PARAMETER Arguments
        Git argument vector; no shell expansion or retry.
        #>
        param([string[]]$Arguments)
        $state=@{Text=[Text.StringBuilder]::new()}
        $result=Invoke-CiProcess -FilePath git -ArgumentList $Arguments -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 60 -State $state -OnOutput {
            param($processEvent,$state)
            if($processEvent.Stream -ne 'stdout'){return}
            if($state.Text.Length+$processEvent.Text.Length -gt 65536){throw 'ReleaseMetadataLimitExceeded'}
            [void]$state.Text.AppendLine($processEvent.Text)
        }
        if($result.Outcome -ne 'Success'){throw 'ReleaseMetadataUnavailable'}
        $state.Text.ToString()
    }
    if($Revision -cnotmatch '\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z'){throw 'ReleaseBatchRevisionRequired'}
    $annotation=Read-ReleaseGitMetadata @('for-each-ref','--format=%(contents)','--',('refs/tags/'+$Tag))
    $batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $WorkspaceRoot -Tag $Tag -Revision $Revision -Annotation $annotation
    $refs=@($batch.Tags|ForEach-Object {'refs/tags/'+$_;'refs/tags/'+$_+'^{}'})
    $remote=Read-ReleaseGitMetadata (@('ls-remote','origin')+$refs)
    $observed=@{}
    foreach($line in $remote -split '\r?\n'){if($line -match '\A([a-f0-9]{40}|[a-f0-9]{64})\s+(refs/tags/.+)\z'){$observed[$Matches[2]]=$Matches[1]}}
    foreach($member in $batch.Tags){
        $ref='refs/tags/'+$member
        $actual=if($observed.ContainsKey($ref+'^{}')){$observed[$ref+'^{}']}else{$observed[$ref]}
        if($actual -cne $Revision){throw ('ReleaseBatchRemoteTagMismatch: '+$member)}
    }
    if($DeliveryBranch){
        # The checkout of a tag holds its commit alone: the fetch brings the branch down to that commit when the branch
        # contains it, and the whole branch otherwise. Either way the commits left outside the branch answer.
        $delivered='refs/remotes/origin/'+$DeliveryBranch
        $null=Read-ReleaseGitMetadata @('fetch','--no-tags','--quiet','origin',('+refs/heads/'+$DeliveryBranch+':'+$delivered))
        if(Read-ReleaseGitMetadata @('rev-list','--max-count=1',$Revision,('^'+$delivered),'--')){
            throw ('ReleaseRevisionNotOnDeliveryBranch: '+$Revision+' is not contained in origin/'+$DeliveryBranch+'; tag a commit that a pull request merged into '+$DeliveryBranch+'.')
        }
    }
    $batchOutputs="is_leader=$($batch.IsLeader.ToString().ToLowerInvariant())`nrelease_tags=$($batch.Tags|ConvertTo-Json -Compress -AsArray)`n"
    $plan|Add-Member -NotePropertyName Batch -NotePropertyValue $batch
}
if($OutputPath -and $PSCmdlet.ShouldProcess($OutputPath,'Append validated Gallery release outputs')){
    [IO.File]::AppendAllText([IO.Path]::GetFullPath($OutputPath,$PWD.Path),"module=$($plan.Module)`ncomponent=$($plan.Component)`nversion=$($plan.Version)`n"+$batchOutputs,[Text.UTF8Encoding]::new($false))
}
$plan

}
Export-ModuleMember -Function 'Invoke-QuietScriptGetQuietReleasePlan'
