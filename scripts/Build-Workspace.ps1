#requires -Version 7.7
<#
.SYNOPSIS
Builds the solution and prepares declared distributions; does not run tests or publish packages.
.PARAMETER WorkspaceRoot
Monorepo containing global.json, Quietly.slnx and discovered module manifests.
.PARAMETER Configuration
Build configuration, Release by default.
.PARAMETER RuntimeIdentifier
Engine distributions to embed. Windows and Linux x64/ARM64, including musl, are published by default.
.PARAMETER ReadyToRun
States the default explicitly: each ReadyToRunRuntimeIdentifier gets a Crossgen2 net11.0 engine, and every shipped
library distribution, such as the Git parser, a precompiled <output>/<rid> slot. Portable IL fallbacks remain available.
.PARAMETER NoReadyToRun
Publishes the RID engines as IL and no library slot, as the IL baseline of the ReadyToRun benchmark needs.
.PARAMETER ReadyToRunRuntimeIdentifier
RIDs to precompile. Defaults to every published RuntimeIdentifier that this host's Crossgen2 can compile: all six on
Windows x64, the four Linux RIDs on a Linux host, the host RID elsewhere. The other RIDs stay IL.
.PARAMETER SolutionOnly
Rebuilds Quietly.slnx without publishing distributions or updating package binaries.
.PARAMETER Suite
Builds only the selected test suite and its transitive module dependencies. All builds the complete solution.
.PARAMETER Project
Explicit affected project paths from the CI graph; each must belong to the selected module closure.
.PARAMETER ReuseVerifiedBuild
Reuses verified distributions while restoring the selected solution's package graph for downstream offline tests.
.PARAMETER RequireVerifiedBuild
Restores the selected solution's package graph for offline tests and fails if the supplied distributions cannot be reused.
.PARAMETER ReadyToRunBaselineDirectory
Workspace-relative directory for the IL apphosts and engine assemblies used in paired profiling.
#>
[CmdletBinding(SupportsShouldProcess)]param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[ValidateSet('Release','Debug')][string]$Configuration='Release',[Alias('WindowsRuntimeIdentifier')][ValidateSet('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')][string[]]$RuntimeIdentifier=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64'),[switch]$ReadyToRun,[switch]$NoReadyToRun,[ValidateSet('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')][string[]]$ReadyToRunRuntimeIdentifier=@(),[switch]$SolutionOnly,[string]$Suite='All',[switch]$ReuseVerifiedBuild,[string[]]$Project=@(),[switch]$RequireVerifiedBuild,[string]$ReadyToRunBaselineDirectory)
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop

if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Build-Workspace')){return}
$ErrorActionPreference='Stop'
if($RequireVerifiedBuild){
    if($SolutionOnly -or $Project.Count -or $ReadyToRunBaselineDirectory){throw 'RequireVerifiedBuildIncompatibleOptions'}
    $ReuseVerifiedBuild=$true
}
if($ReadyToRun -and $NoReadyToRun){throw 'ReadyToRunSwitchConflict'}
if($NoReadyToRun -and $ReadyToRunRuntimeIdentifier.Count){throw 'ReadyToRunSwitchConflict'}
if($ReadyToRunBaselineDirectory){
    if($NoReadyToRun -or $SolutionOnly -or $ReuseVerifiedBuild -or $ReadyToRunBaselineDirectory -cnotmatch '\Aartifacts/[a-zA-Z0-9_-]+\z'){throw 'ReadyToRunBaselineDirectoryInvalid'}
    if(Test-Path -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,$ReadyToRunBaselineDirectory))){throw 'ReadyToRunBaselineDirectoryExists'}
}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspacePublication.psm1')) -DisableNameChecking -ErrorAction Stop
$selectedModules=@(Get-QuietWorkspaceBuildSelection $WorkspaceRoot -Suite $Suite)
# Test runners are never shipped, so they are never precompiled.
$shippedModules=@(Get-QuietWorkspaceProjects $WorkspaceRoot|Where-Object {$_.Name -cin $selectedModules -and !($_.PSObject.Properties['IsTest'] -and $_.IsTest)}|ForEach-Object {$_.Name})
$declaredProjectPaths=@(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $selectedModules|Select-Object -ExpandProperty Project -Unique)
$unpublishedRequests=@($Project|Where-Object {$_ -cnotin $declaredProjectPaths})
# ReadyToRun is the default: what a local build publishes is what ships.
$precompileExplicit=$PSBoundParameters.ContainsKey('ReadyToRun') -or $PSBoundParameters.ContainsKey('ReadyToRunRuntimeIdentifier')
# By default, every published RID that this host's Crossgen2 can compile: all six on Windows x64, the Linux ones on Linux.
if(!$NoReadyToRun -and !$ReadyToRunRuntimeIdentifier.Count){$hostTargets=@(Get-QuietReadyToRunTargets $WorkspaceRoot);$ReadyToRunRuntimeIdentifier=@($RuntimeIdentifier|Where-Object {$_ -cin $hostTargets})}
$reuseComplete=$false
if($ReuseVerifiedBuild -and !$SolutionOnly -and !$unpublishedRequests.Count){
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CompanionBuildCache.psm1')) -DisableNameChecking -ErrorAction Stop
    $reuseComplete=Test-QuietReusableBuild -WorkspaceRoot $WorkspaceRoot -Modules $selectedModules -Configuration $Configuration -RuntimeIdentifier $RuntimeIdentifier -ReadyToRunRuntimeIdentifier $ReadyToRunRuntimeIdentifier
}
if($RequireVerifiedBuild -and !$reuseComplete){throw "RequiredVerifiedBuildMissing: $Suite"}
$solutionPath=[IO.Path]::Combine($WorkspaceRoot,'Quietly.slnx')
if($Suite -cne 'All'){
    [xml]$selectedSolution=Get-Content -LiteralPath $solutionPath -Raw -Encoding utf8
    $selectedRoots=@(Get-QuietWorkspaceProjects $WorkspaceRoot | Where-Object Name -CIn $selectedModules | ForEach-Object {$_.Path+'/'})
    $paths=@($selectedSolution.SelectNodes('//Project')|ForEach-Object {$_.GetAttribute('Path').Replace('\','/')}|Where-Object {$candidate=$_;@($selectedRoots|Where-Object {$candidate.StartsWith($_,[StringComparison]::Ordinal)}).Count -gt 0})
    if(!$paths.Count){throw 'WorkspaceBuildSelectionEmpty'}
    foreach($path in $paths){
        $projectPath=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $path)
        $projectXml=[xml]::new();$projectXml.XmlResolver=$null;$projectXml.LoadXml([IO.File]::ReadAllText($projectPath,[Text.Encoding]::UTF8))
        foreach($reference in $projectXml.SelectNodes('//ProjectReference')){
            $resolved=[IO.Path]::GetFullPath($reference.GetAttribute('Include'),[IO.Path]::GetDirectoryName($projectPath))
            $relative=[IO.Path]::GetRelativePath($WorkspaceRoot,$resolved).Replace('\','/')
            if($relative -cnotin $paths){throw ('WorkspaceBuildUndeclaredProjectReference: '+$relative)}
        }
    }
    $solutionDirectory=[IO.Path]::Combine($WorkspaceRoot,('artifacts/build-selection/'+[guid]::NewGuid().ToString('N')))
    [void][IO.Directory]::CreateDirectory($solutionDirectory)
    $solutionPath=[IO.Path]::Combine($solutionDirectory,'Selected.slnx')
    $document=[xml]::new();$document.XmlResolver=$null;$document.LoadXml('<Solution />')
    foreach($path in $paths){
        $buildProject=$document.CreateElement('Project');$buildProject.SetAttribute('Path',[IO.Path]::GetFullPath(((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $path))));$null=$document.DocumentElement.AppendChild($buildProject)
    }
    [IO.File]::WriteAllText($solutionPath,$document.OuterXml,[Text.UTF8Encoding]::new($false))
}
if($SolutionOnly){
    if($precompileExplicit -or $NoReadyToRun -or $PSBoundParameters.ContainsKey('RuntimeIdentifier')){throw 'SolutionOnlyDoesNotPublishRuntimeTargets'}
    Invoke-WorkspaceNative dotnet @('build',$solutionPath,'-c',$Configuration,'--nologo') $WorkspaceRoot
    return
}
foreach($rid in $ReadyToRunRuntimeIdentifier){if($rid -notin $RuntimeIdentifier){throw ('ReadyToRunTargetNotPublished: '+$rid)}}
Assert-QuietPtyPublications $WorkspaceRoot
[xml]$membership=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'Quietly.slnx')) -Raw -Encoding utf8
$selectedRoots=@(Get-QuietWorkspaceProjects $WorkspaceRoot|Where-Object Name -CIn $selectedModules|ForEach-Object {$_.Path+'/'})
foreach($requested in $Project){
    if($requested -cnotin @($membership.SelectNodes('//Project')|ForEach-Object {$_.GetAttribute('Path')}) -or !@($selectedRoots|Where-Object {$requested.StartsWith($_,[StringComparison]::Ordinal)}).Count){throw ('WorkspaceRequestedProjectOutsideSelection: '+$requested)}
}
if($ReuseVerifiedBuild){
    # Binary caches do not contain obj/project.assets.json. Restore the full selected
    # closure before reducing compilation to stale/unpublished projects or returning.
    Invoke-WorkspaceNative dotnet @('restore',$solutionPath,('-p:Configuration='+$Configuration),'--nologo') $WorkspaceRoot
    if($reuseComplete){Write-Host ('Summary: Reused verified build for '+$Suite);return}
}
$distributions=@(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $selectedModules)
if($ReuseVerifiedBuild){
    $distributions=@($distributions|Where-Object {
        $shipped=$_.Package -cin $shippedModules
        try{
            $manifest=Test-QuietBuildManifest $WorkspaceRoot $_.Output
            # A portable manifest names the slots its loader may route to: one that misses a requested slot is stale.
            $manifest.Configuration -cne $Configuration -or ($shipped -and @($ReadyToRunRuntimeIdentifier|Where-Object {$_ -cnotin @($manifest.PSObject.Properties['ReadyToRunTargets']?.Value)}).Count)
        }catch{$true}
    })
    $staleProjects=@(@($distributions.Project)+@($unpublishedRequests)|Sort-Object -Unique)
    if($staleProjects.Count){
        $selectionDirectory=[IO.Path]::Combine($WorkspaceRoot,('artifacts/build-selection/'+[guid]::NewGuid().ToString('N')))
        [void][IO.Directory]::CreateDirectory($selectionDirectory)
        $solutionPath=[IO.Path]::Combine($selectionDirectory,'Stale.slnx')
        $selection=[xml]::new();$selection.XmlResolver=$null;$selection.LoadXml('<Solution />')
        foreach($path in $staleProjects){
            $node=$selection.CreateElement('Project');$node.SetAttribute('Path',[IO.Path]::GetFullPath($path,$WorkspaceRoot));[void]$selection.DocumentElement.AppendChild($node)
        }
        [IO.File]::WriteAllText($solutionPath,$selection.OuterXml,[Text.UTF8Encoding]::new($false))
    }
}
[xml]$solution=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'Quietly.slnx')) -Raw -Encoding utf8
$solutionProjects=@($solution.SelectNodes('//Project') | ForEach-Object {$_.GetAttribute('Path').Replace('\','/')})
$snapshots=@{}
foreach($distribution in $distributions){
    if($distribution.Project -cnotin $solutionProjects){throw ('WorkspaceBuildProjectNotInSolution: '+$distribution.Project)}
    $snapshots[$distribution.Output]=@(Get-QuietBinaryInputs $WorkspaceRoot $distribution.Project)
}
if(!$ReuseVerifiedBuild -or $distributions.Count -or $unpublishedRequests.Count){Invoke-WorkspaceNative dotnet @('build',$solutionPath,'-c',$Configuration,'--nologo') $WorkspaceRoot}
foreach($distribution in $distributions){
    # Publish only copies the solution's portable outputs and dependencies; compilation is disabled.
    Invoke-WorkspacePublication @('publish',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $distribution.Project)),'-f',$distribution.TargetFramework,'-c',$Configuration,'--no-build','-o',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $distribution.Output)),'--nologo') $WorkspaceRoot
    $slots=if($distribution.Package -cin $shippedModules){$ReadyToRunRuntimeIdentifier}else{@()}
    Write-QuietBuildManifest $WorkspaceRoot $distribution.Project $distribution.Output -Inputs $snapshots[$distribution.Output] -Configuration $Configuration -ReadyToRunTargets @($slots)
}
# Architecture-specific publications require their own compiler/Crossgen2 settings.
foreach($rid in $RuntimeIdentifier){
    $buildProject='src/Core/src/Quietly/engine/Quietly.Engine.csproj'
    $output='src/Core/src/Quietly/lib/engine/'+$rid
    if($ReuseVerifiedBuild){try{$existing=Test-QuietBuildManifest $WorkspaceRoot $output;if($existing.Configuration -ceq $Configuration -and ($rid -cnotin $ReadyToRunRuntimeIdentifier -or $existing.ReadyToRun)){continue}}catch{$null = $_.Exception.Message; Write-Verbose ('Ignored cleanup or optional metadata error: ' + $_.Exception.Message)}}
    $target=Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Rid -CEQ $rid
    $architecture=$target.PlatformTarget
    $inputs=@(Get-QuietBinaryInputs $WorkspaceRoot $buildProject)
    $publishArguments=@('publish',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $buildProject)),'-f','net11.0','-c',$Configuration,'-r',$rid,'--self-contained','false',('-p:PlatformTarget='+$architecture),'-o',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $output)),'--nologo')
    $precompiled=$rid -in $ReadyToRunRuntimeIdentifier
    $publishArguments+=('-p:PublishReadyToRun='+$precompiled.ToString().ToLowerInvariant())
    Invoke-WorkspacePublication $publishArguments $WorkspaceRoot
    Assert-QuietRuntimePublication ((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $output)) $target
    Write-QuietBuildManifest $WorkspaceRoot $buildProject $output -Inputs $inputs -Configuration $Configuration -RuntimeIdentifier $rid -PlatformTarget $architecture -ReadyToRun:$precompiled
    if($ReadyToRunBaselineDirectory -and $precompiled){
        $baselineOutput="$ReadyToRunBaselineDirectory/$rid"
        $baselinePath=Resolve-QuietWorkspacePath $WorkspaceRoot $baselineOutput
        $publishArguments[-1]='-p:PublishReadyToRun=false'
        $publishArguments[[Array]::IndexOf($publishArguments,'-o')+1]=$baselinePath
        Invoke-WorkspacePublication $publishArguments $WorkspaceRoot
        Assert-QuietRuntimePublication $baselinePath $target
        Write-QuietBuildManifest $WorkspaceRoot $buildProject $baselineOutput -Inputs $inputs -Configuration $Configuration -RuntimeIdentifier $rid -PlatformTarget $architecture
    }
}
# A shipped library, such as the Git parser, gets one precompiled slot per RID beside its portable IL build: <output>/<rid>.
$libraryEngine='src/Core/src/Quietly/engine/Quietly.Engine.csproj'
foreach($distribution in @(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object {$_.Package -cin $shippedModules -and $_.Project -cne $libraryEngine})){
    $shape=Get-QuietProjectAssembly $WorkspaceRoot $distribution.Project
    if($shape.Executable){throw ('ReadyToRunLibraryExpected: '+$distribution.Project)}
    foreach($rid in $ReadyToRunRuntimeIdentifier){
        $output=$distribution.Output+'/'+$rid
        if($ReuseVerifiedBuild){try{$existing=Test-QuietBuildManifest $WorkspaceRoot $output;if($existing.Configuration -ceq $Configuration -and $existing.ReadyToRun){continue}}catch{$null = $_.Exception.Message; Write-Verbose ('Ignored cleanup or optional metadata error: ' + $_.Exception.Message)}}
        $target=Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Rid -CEQ $rid
        $inputs=@(Get-QuietBinaryInputs $WorkspaceRoot $distribution.Project)
        Invoke-WorkspacePublication @('publish',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $distribution.Project)),'-f',$distribution.TargetFramework,'-c',$Configuration,'-r',$rid,'--self-contained','false',('-p:PlatformTarget='+$target.PlatformTarget),'-o',((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $output)),'--nologo','-p:PublishReadyToRun=true') $WorkspaceRoot
        Assert-QuietRuntimePublication ((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $output)) $target -Assembly $shape.Assembly -Library
        Write-QuietBuildManifest $WorkspaceRoot $distribution.Project $output -Inputs $inputs -Configuration $Configuration -RuntimeIdentifier $rid -PlatformTarget $target.PlatformTarget -ReadyToRun
    }
}
