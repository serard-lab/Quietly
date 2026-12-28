#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiCompanions.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietCompanionProfiles {
    <#
    .SYNOPSIS
    Derives explicit workflow parameters from discovered groups and the qualification catalogue.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $modules=@(Get-QuietWorkspaceProjects $WorkspaceRoot)
    if(!(Get-QuietCiCompanionCataloguePath $WorkspaceRoot)){
        if(@($modules|Where-Object {$_.Path.StartsWith('src/',[StringComparison]::Ordinal)}).Count){throw 'CompanionCiCatalogueRequired'}
        return # Isolated legacy manifest fixtures do not declare CI profiles.
    }
    $configuration=Read-QuietCiCompanions $WorkspaceRoot
    # Strict mode refuses member enumeration on an empty list, so each module gives its own group.
    foreach($group in @($modules|ForEach-Object {$_.SolutionGroup}|Sort-Object -Unique)){
        $members=@($modules|Where-Object SolutionGroup -CEQ $group)
        $declaration=$configuration.Companions[$group]
        if($null -eq $declaration){throw ('CompanionCiProfileMissing: '+$group)}
        [pscustomobject]@{
            Suite=$group;Root='src/'+$group;SolutionPath='src/'+$group+'/'+$group+'.slnx'
            SourcePath=$(if($declaration.SourcePath){$declaration.SourcePath.Substring(0,$declaration.SourcePath.LastIndexOf('/'))}elseif(@($members|Where-Object {!$_.IsTest}).Count){'src/'+$group+'/src'}else{''})
            TestPath=$(if($declaration.TestPath){$declaration.TestPath.Substring(0,$declaration.TestPath.LastIndexOf('/'))}else{'src/'+$group+'/test'})
            Sources=@($members|Where-Object {!$_.IsTest}|ForEach-Object {$_.Path});Tests=@($members|Where-Object IsTest|ForEach-Object {$_.Path})
            CollectPerformance=(@($configuration.Suites.Values|Where-Object {$_.Group -ceq $group -and $_.CoreEvidence}).Count -gt 0)
        }
    }
}

function Sync-QuietCompanionWorkflows {
    <#
    .SYNOPSIS
    Checks that every discovered group has a CI profile and its companion paths and images, then checks or
    writes the companion checkboxes of the pull request template.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    .PARAMETER Apply
    Writes the pull request template. Default checks without writes.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[switch]$Apply)
    # The workflows warm only overlay images; a companion image outside that contract fails first.
    # Without a catalogue there is no image to check: profiles then either reject a grouped workspace
    # (CompanionCiCatalogueRequired) or, for a legacy fixture, declare nothing.
    if(Get-QuietCiCompanionCataloguePath $WorkspaceRoot){
        $configuration=Read-QuietCiCompanions $WorkspaceRoot
        foreach($companion in $configuration.Companions.Values){
            foreach($path in @($companion.SourcePath,$companion.TestPath)){
                if($path -and ![IO.Directory]::Exists([IO.Path]::Combine($WorkspaceRoot,$path))){
                    throw ('CiCompanionPathMissing: '+$path)
                }
            }
        }
        $null=Assert-QuietCiCompanionImages -WorkspaceRoot $WorkspaceRoot -Configuration $configuration
        if([IO.Path]::GetFileName($configuration.Path) -ceq 'companions.yaml'){
            Import-Module ([IO.Path]::Combine($PSScriptRoot,'PullRequestChecklist.psm1')) -DisableNameChecking -ErrorAction Stop
            $templatePath=[IO.Path]::Combine($WorkspaceRoot,'.github','pull_request_template.md')
            $current=[regex]::Replace([IO.File]::ReadAllText($templatePath,[Text.Encoding]::UTF8),'\r(?=\n)',[string]::Empty)
            $expected=Expand-QuietPullRequestTemplate -Template $current -Configuration $configuration
            if($expected -cne $current){
                if(!$Apply){throw 'CompanionPullRequestTemplateDrift'}
                if($PSCmdlet.ShouldProcess($templatePath,'Synchronize the companion checkboxes')){
                    [IO.File]::WriteAllText($templatePath,$expected,[Text.UTF8Encoding]::new($false))
                }
            }
        }
    }
    $null=@(Get-QuietCompanionProfiles $WorkspaceRoot)
}

function Assert-QuietCompanionProfile {
    <#
    .SYNOPSIS
    Rejects caller paths that disagree with the discovered companion profile.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    .PARAMETER Suite
    Discovered companion or explicit All.
    .PARAMETER SolutionPath
    Optional explicit solution path.
    .PARAMETER SourcePath
    Optional explicit source container.
    .PARAMETER TestPath
    Optional explicit test container.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Suite,[string]$SolutionPath,[string]$SourcePath,[string]$TestPath)
    if($Suite -ceq 'All'){if($SolutionPath -or $SourcePath -or $TestPath){throw 'AllDoesNotHaveCompanionPaths'};return}
    $candidates=@(Get-QuietCompanionProfiles $WorkspaceRoot|Where-Object Suite -CEQ $Suite)
    if($candidates.Count -ne 1){throw ('CompanionProfileUnknown: '+$Suite)}
    $runProfile=$($candidates)
    foreach($name in @('SolutionPath','SourcePath','TestPath')){
        $value=Get-Variable -Name $name -ValueOnly
        if($value -and $value -cne $runProfile.$name){throw ('CompanionProfilePathMismatch: '+$name)}
    }
}

function Get-QuietCompanionsCiComponentChecks {
    <#
    .SYNOPSIS
    Lists, as Invoke-ComponentCheck.ps1 arguments, the reusable workflow calls companions-ci.yml makes for a plan.
    .DESCRIPTION
    The plan job validates each of them once with -ValidateOnly. companions-ci.yml then calls ci.yml and
    workspace-component-ci.yml with prevalidated, and the validation job of those workflows is skipped.
    .PARAMETER Products
    Rows of the product matrix: suite, solution_path, source_path and test_path.
    .PARAMETER SmokeSuites
    Companions of the grouped smoke; none means no smoke call.
    .PARAMETER CompanionChecks
    Selected campaigns: suite and campaign.
    #>
    param([object[]]$Products=@(),[string[]]$SmokeSuites=@(),[object[]]$CompanionChecks=@())
    foreach($row in $Products){
        [ordered]@{Suite=[string]$row.suite;QualificationMode='full';SolutionPath=[string]$row.solution_path;SourcePath=[string]$row.source_path;TestPath=[string]$row.test_path}
    }
    if($SmokeSuites.Count){[ordered]@{Suite='SmokeBatch';QualificationMode='smoke';SuitesJson=(ConvertTo-Json -InputObject $SmokeSuites -Compress)}}
    foreach($check in $CompanionChecks){[ordered]@{Suite=[string]$check.suite;Campaign=[string]$check.campaign}}
}
Export-ModuleMember -Function Get-QuietCompanionProfiles,Sync-QuietCompanionWorkflows,Assert-QuietCompanionProfile,Get-QuietCompanionsCiComponentChecks
