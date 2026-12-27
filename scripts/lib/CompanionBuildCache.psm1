#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietCompanionBuildKey {
    <#
    .SYNOPSIS
    Computes a target-specific cache key from compiled source closures and effective package declarations.
    .PARAMETER WorkspaceRoot
    Checkout owning the source graph.
    .PARAMETER Suite
    Selected suite and its technical module dependencies.
    .PARAMETER RuntimeIdentifier
    Actual build target.
    .PARAMETER ReadyToRun
    Separates precompiled publications from portable smoke preparations.
    #>
    param([string]$WorkspaceRoot,[string]$Suite,[string]$RuntimeIdentifier,[switch]$ReadyToRun)
    $modules=@(Get-QuietWorkspaceBuildSelection $WorkspaceRoot -Suite $Suite)
    $projects=@(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $modules|Select-Object -ExpandProperty Project -Unique)
    $inputs=@(foreach($project in $projects){Get-QuietBinaryInputs $WorkspaceRoot $project})
    $digest=Get-QuietManifestDigest $inputs
    'quietly-build-v3-'+$RuntimeIdentifier+'-'+$Suite+'-'+$ReadyToRun.ToString().ToLowerInvariant()+'-'+$digest
}

function Test-QuietReusableBuild {
    <#
    .SYNOPSIS
    Accepts existing outputs only after their sources, payload hashes, configuration and requested RID slots match.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    .PARAMETER Modules
    Exact module dependency closure.
    .PARAMETER Configuration
    Requested compiler configuration.
    .PARAMETER RuntimeIdentifier
    Required engine publications.
    .PARAMETER ReadyToRunRuntimeIdentifier
    Required precompiled engine publications, and precompiled slots of every shipped library distribution.
    #>
    param([string]$WorkspaceRoot,[string[]]$Modules,[string]$Configuration,[string[]]$RuntimeIdentifier,[string[]]$ReadyToRunRuntimeIdentifier)
    try{
        # PSMutant-Equivalent: -cin -> -in: The caller takes the module names from the same discovery, which refuses two modules whose names differ by case only, so ignoring case selects the same modules.
        $shipped=@(Get-QuietWorkspaceProjects $WorkspaceRoot|Where-Object {$_.Name -cin $Modules -and !$_.IsTest}|ForEach-Object {$_.Name})
        foreach($distribution in Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $Modules){
            $manifest=Test-QuietBuildManifest $WorkspaceRoot $distribution.Output
            if($manifest.Configuration -cne $Configuration){return $false}
            # PSMutant-Equivalent: -cnotin -> -notin: Both names come from the same discovery, which refuses two modules whose names differ by case only, so ignoring case skips the same distributions.
            if($distribution.Package -cnotin $shipped){continue}
            # The portable manifest names the slots its loader routes to.
            foreach($rid in $ReadyToRunRuntimeIdentifier){if($rid -cnotin @($manifest.ReadyToRunTargets)){return $false}}
            if($distribution.Project -ceq 'src/Core/src/Quietly/engine/Quietly.Engine.csproj'){continue}
            foreach($rid in $ReadyToRunRuntimeIdentifier){
                $slot=Test-QuietBuildManifest $WorkspaceRoot ($distribution.Output+'/'+$rid)
                if($slot.Configuration -cne $Configuration -or !$slot.ReadyToRun){return $false}
            }
        }
        foreach($rid in $RuntimeIdentifier){
            $manifest=Test-QuietBuildManifest $WorkspaceRoot ('src/Core/src/Quietly/lib/engine/'+$rid)
            if($manifest.Configuration -cne $Configuration -or ($rid -cin $ReadyToRunRuntimeIdentifier -and !$manifest.ReadyToRun)){return $false}
        }

        return $true
    }catch{return $false}
}
Export-ModuleMember -Function Get-QuietCompanionBuildKey,Test-QuietReusableBuild
