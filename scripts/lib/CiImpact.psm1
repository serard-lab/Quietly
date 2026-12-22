#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiCompanions.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiProjectGraph.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietCiImpact {
    <#
    .SYNOPSIS
    Separates affected builds, full qualification and dependent smokes from complete old/new changed paths.
    .PARAMETER WorkspaceRoot
    Checkout owning the inert suite and module catalogues.
    .PARAMETER ChangedPaths
    Complete old/new changed paths without rename collapsing.
    .PARAMETER PreviousFiles
    Baseline XML contents indexed by changed path, including deleted files.
    #>
    [CmdletBinding()]
    param([string]$WorkspaceRoot,[AllowEmptyCollection()][string[]]$ChangedPaths,[hashtable]$PreviousFiles=@{})
    $ErrorActionPreference='Stop'
    foreach($path in $ChangedPaths){if(!$path -or $path.Contains([char]0) -or $path.Contains('\') -or $path.StartsWith('/') -or $path.Split('/') -contains '..'){throw 'CiImpactPathInvalid'}}
    $configuration=Read-QuietCiCompanions $WorkspaceRoot
    $modules=@(Get-QuietWorkspaceProjects $WorkspaceRoot)
    $graph=@(Get-QuietCiProjectGraph $WorkspaceRoot -Evaluate:([bool]($ChangedPaths -match '\.(cs|csproj|props|targets)$').Count))
    $selected=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $smokeCandidates=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $smokes=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $builds=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $reasons=[Collections.Generic.List[object]]::new()
    $scripts=[Collections.Generic.List[string]]::new()
    $tooling=$false;$conservative=$false
    foreach($project in $graph|Where-Object EvaluationFailure){
        $conservative=$true
        foreach($group in $configuration.Companions.Keys){[void]$selected.Add($group)}
        $reasons.Add([pscustomobject]@{Input='MSBuildEvaluation';Package=$null;Project=$project.Path;Companion='*';Action='full';Reason=('EvaluationUnavailable: '+$project.EvaluationFailure)})
    }
    foreach($path in $ChangedPaths){
        # Editor and search settings (.vscode/, the root .ignore and workspace file) are read by no build, test or check.
        if($path -match '^docs/|\.md$|^icons/|^\.github/workflows/(?:scripts-docs|sync-credits)-(?:check|apply)\.yml$' -or [IO.Path]::GetFileName($path) -ceq '.gitignore' -or $path -cmatch '\A(?:\.vscode/.+|\.ignore|[^/]+\.code-workspace)\z'){continue}
        # Repository scripts and their tests never ship in a companion product: only the script tests and mutation
        # targets they reach qualify them (ScriptPaths). Products and the full tooling are a manual dispatch.
        if($path.StartsWith('scripts/',[StringComparison]::Ordinal) -or $path.StartsWith('test/scripts/',[StringComparison]::Ordinal)){$scripts.Add($path);continue}
        $affected=@();$reason='SourceChanged';$packages=@()
        if($path -match '(?:^|/)Directory\.Packages\.props$'){
            $absolute=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $path)
            $after=if(Test-Path -LiteralPath $absolute){[IO.File]::ReadAllText($absolute,[Text.Encoding]::UTF8)}  # a deleted file reads as the empty project
            if($PreviousFiles.ContainsKey($path)){
                $before=[string]$PreviousFiles[$path];$packages=@(Get-QuietChangedPackages $before $after)
                $left=Read-QuietBuildXml $before;$right=Read-QuietBuildXml $after
                foreach($xml in @($left,$right)){foreach($node in @($xml.SelectNodes('//PackageVersion'))){[void]$node.ParentNode.RemoveChild($node)}}
                if($left.OuterXml -ceq $right.OuterXml){
                    # NuGet package identifiers ignore case.
                    $changed=[Collections.Generic.HashSet[string]]::new([string[]]$packages,[StringComparer]::OrdinalIgnoreCase)
                    $affected=@($graph|Where-Object {$_.Imports -ccontains $path -and @($_.Packages|Where-Object {$changed.Contains($_.Name) -and !$_.Version -and !$_.VersionOverride}).Count})
                    $reason='CentralPackageConsumer'
                    if($packages.Count -and @($right.SelectNodes('//CentralPackageTransitivePinningEnabled')|Where-Object {$_.InnerText.Trim() -ine 'false'}).Count){
                        $affected=@($graph|Where-Object {$_.Imports -ccontains $path})
                        $reason='TransitivePinningRequiresResolvedConsumerGraph';$conservative=$true
                    }
                }else{$affected=@($graph|Where-Object {$_.Imports -ccontains $path});$reason='CentralRestorePolicyChanged'}
            }else{$affected=@($graph|Where-Object {$_.Imports -ccontains $path});$reason='BaselineUnavailable';$conservative=$true}
        }elseif($path -match '\.(props|targets)$|(?:^|/)(global\.json|[Nn]u[Gg]et\.[Cc]onfig)$'){
            $affected=@($graph|Where-Object {$path -ceq 'global.json' -or $_.Imports -ccontains $path});$reason='InheritedBuildInput'
        }else{
            $owners=@($modules|Where-Object {$path.StartsWith($_.Path+'/',[StringComparison]::Ordinal) -or $path.StartsWith($_.Name+'/',[StringComparison]::Ordinal)})
            if($owners.Count){
                foreach($owner in $owners){
                    foreach($suite in $configuration.Suites.Keys){
                        if($configuration.Suites[$suite].TestsModule -ceq $owner.Name -or $configuration.Suites[$suite].Group -ceq $owner.SolutionGroup){
                            $group=$configuration.Suites[$suite].Group
                            [void]$selected.Add($group)
                            if(!$owner.IsTest){[void]$smokeCandidates.Add($group)}
                        }
                    }
                    $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$owner.Path;Companion=$owner.SolutionGroup;Action='full';Reason=$reason})
                    if ($path -match '\.(cs|csproj)$') {
                        $affected += @($graph | Where-Object {
                            # Graph paths already use repository separators on every host.
                            $projectDirectory = $_.Path.Substring(0, $_.Path.LastIndexOf('/') + 1)
                            $_.Module -ceq $owner.Name -and $path.StartsWith($projectDirectory, [StringComparison]::Ordinal)
                        })
                    }
                }
            }elseif($path -cnotmatch '\.(?:cs|csproj)\z' -and $path -cmatch '\Asrc/(?<group>[^/]+)/scripts/.' -and $Matches['group'] -cin $configuration.Companions.Keys){
                # A companion's own automation is qualified by its suite and is never loaded by a dependent: no smoke.
                [void]$selected.Add($Matches['group'])
                $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion=$Matches['group'];Action='full';Reason='CompanionAutomationChanged'})
            }elseif($path -match '^\.github/workflows/(?<name>[a-z0-9]+)-ci\.yml$'){
                $workflow=$Matches['name']
                $names=@($configuration.Companions.Keys|Where-Object {$_ -ieq $workflow})
                # Companion names are unique without case, so at most one matches.
                if($names.Count){foreach($name in $names){[void]$selected.Add($name);[void]$smokeCandidates.Add($name)}}elseif($workflow -ceq 'tooling'){$tooling=$true}else{$tooling=$true;$conservative=$true;foreach($name in $configuration.Companions.Keys){[void]$selected.Add($name)}}
            }elseif($path -match '^src/[^/]+/[^/]+\.slnx$|^Quietly\.slnx$'){
                # Solution files only list projects: their builds follow from the project changes themselves.
            }else{
                $tooling=$true;$conservative=$true
                foreach($suite in $configuration.Companions.Keys){[void]$selected.Add($suite)}
                $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion='*';Action='full';Reason='SharedOrUnknownInput'})
            }
        }
        foreach($project in $affected){
            [void]$builds.Add($project.Path)
            # Selection is only ever read through companion names, so a group that is no companion is inert here.
            [void]$selected.Add($project.Group)
            if(!$project.IsTest){[void]$smokeCandidates.Add($project.Group)}
            $reasons.Add([pscustomobject]@{Input=$path;Package=($packages -join ',');Project=$project.Path;Companion=$project.Group;Action='build';Reason=$reason})
        }
    }
    # Reverse C# dependencies require compilation and their owning suite, not every runtime consumer.
    $pending=[Collections.Generic.Queue[string]]::new([string[]]@($builds))
    [string]$current=$null
    while($pending.TryDequeue([ref]$current)){
        $dependents=@(foreach($project in $graph){
            if([Array]::Exists([string[]]@($project.References),[Predicate[string]]{param($reference)[string]::Equals($reference,$current,[StringComparison]::Ordinal)})){
                $project.Path
            }
        })
        foreach($path in ($dependents | Where-Object {$builds.Add($_)})){
            $pending.Enqueue($path)
        }
    }
    foreach($suite in @(Get-QuietCiDependentSmokes $configuration $smokeCandidates)){
        if(!$selected.Contains($suite)){[void]$smokes.Add($suite)}
    }
    # A build also needs its forward dependencies. Do not expand the reverse closure from these prerequisites.
    $pending=[Collections.Generic.Queue[string]]::new([string[]]@($builds))
    while($pending.TryDequeue([ref]$current)){
        foreach($project in ($graph | Where-Object {[string]::Equals($_.Path,$current,[StringComparison]::Ordinal)})){
            foreach($reference in ($project.References | Where-Object {$_} | Where-Object {$builds.Add($_)})){
                $pending.Enqueue($reference)
            }
        }
    }
    $names=@($configuration.Companions.Keys|Where-Object {$selected.Contains($_)})
    foreach($name in $smokes){$reasons.Add([pscustomobject]@{Input='DependencyGraph';Package=$null;Project=$null;Companion=$name;Action='smoke';Reason='ChangedRuntimeDependency'})}
    [pscustomobject]@{SchemaVersion=2;Suite=$(if($names.Count -eq 1){$names}elseif($names.Count){'Selected'}else{'None'});RunProducts=($names.Count -gt 0);RunTooling=$tooling;ChangedPaths=@($ChangedPaths);SelectedSuites=$names;FullSuites=$names;SmokeSuites=@($smokes|Sort-Object);BuildProjects=@($builds|Sort-Object);Reasons=$reasons.ToArray();ConservativeFull=$conservative;ScriptPaths=[string[]]$scripts.ToArray()}
}

function Get-QuietCiDependentSmokes {
    <#
    .SYNOPSIS
    Returns, in catalogue order, the unselected companions whose dependency closure contains a selected one.
    .PARAMETER Configuration
    Companion catalogue.
    .PARAMETER Selected
    Fully qualified companion names.
    #>
    param($Configuration,[Collections.Generic.HashSet[string]]$Selected)
    foreach($suite in $Configuration.Companions.Keys){
        if($Selected.Contains($suite)){continue}
        $closure=Resolve-QuietCiCompanions $Configuration -Suite $suite
        if(@($closure.Dependencies|Where-Object {$Selected.Contains($_)}).Count){$suite}
    }
}

function Get-QuietCiDispatchImpact {
    <#
    .SYNOPSIS
    Selects companion suites and the full tooling for qualification on an explicit manual dispatch, without reading a diff.
    .PARAMETER WorkspaceRoot
    Checkout owning the inert companion catalogue.
    .PARAMETER Suite
    Companion names or Tooling, as items or comma-separated, matched without case; all selects every companion and
    the tooling.
    #>
    [CmdletBinding()]
    param([string]$WorkspaceRoot,[AllowEmptyCollection()][AllowNull()][string[]]$Suite)
    $ErrorActionPreference='Stop'
    $configuration=Read-QuietCiCompanions $WorkspaceRoot
    $all=@($configuration.Companions.Keys)
    $requested=@(foreach($item in @($Suite)){foreach($part in ([string]$item).Split(',')){if($part.Trim()){$part.Trim()}}})
    if(!$requested.Count){throw 'CiDispatchSuiteRequired'}
    $selected=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $tooling=$false
    foreach($name in $requested){
        # Tooling is the full repository tooling workflow (Core without Git, run profiles, every script test and target).
        if($name -ieq 'Tooling'){$tooling=$true;continue}
        if($name -ieq 'all'){$tooling=$true}
        $match=@(if($name -ieq 'all'){$all}else{$all|Where-Object {$_ -ieq $name}})
        if(!$match.Count){throw ('CiDispatchSuiteUnknown: '+$name)}
        foreach($companion in $match){[void]$selected.Add($companion)}
    }
    $names=@($all|Where-Object {$selected.Contains($_)})
    $smokes=@(Get-QuietCiDependentSmokes $configuration $selected)
    $reasons=@(
        foreach($name in $names){[pscustomobject]@{Input='workflow_dispatch';Package=$null;Project=$null;Companion=$name;Action='full';Reason='ManualDispatch'}}
        if($tooling){[pscustomobject]@{Input='workflow_dispatch';Package=$null;Project=$null;Companion='Tooling';Action='full';Reason='ManualDispatch'}}
        foreach($name in $smokes){[pscustomobject]@{Input='DependencyGraph';Package=$null;Project=$null;Companion=$name;Action='smoke';Reason='ChangedRuntimeDependency'}}
    )
    [pscustomobject]@{SchemaVersion=2;Suite=$(if($names.Count -eq 1){$names}elseif($names.Count){'Selected'}else{'None'});RunProducts=($names.Count -gt 0);RunTooling=$tooling;ChangedPaths=@();SelectedSuites=$names;FullSuites=$names;SmokeSuites=@($smokes|Sort-Object);BuildProjects=@();Reasons=$reasons;ConservativeFull=$false;ScriptPaths=[string[]]@()}
}

function Test-QuietDevelopReceipt {
    <#
    .SYNOPSIS
    Accepts successful PR evidence only for the exact merged source tree and originating workflow attempt, with no
    result reused from an earlier run.
    .PARAMETER Receipt
    Parsed bounded artifact document.
    .PARAMETER Tree
    Actual merged commit tree.
    .PARAMETER RunId
    Authoritative successful PR workflow run.
    .PARAMETER RunAttempt
    Authoritative workflow attempt.
    #>
    param($Receipt,[string]$Tree,[string]$RunId,[string]$RunAttempt)
    # A downloaded receipt is untrusted: an absent field rejects it, and strict mode refuses a read of an absent member.
    # Scalars go through $field; the array is read in place, since a script block would unroll it.
    $field={param([string]$Name)if($null -ne $Receipt){$Receipt.PSObject.Properties[$Name]?.Value}}
    $reused=if($null -ne $Receipt){$Receipt.PSObject.Properties['ReusedResults']}
    if($Tree -cnotmatch '\A[a-f0-9]{40}\z' -or (& $field 'Tree') -cne $Tree -or
        (& $field 'Ready') -isnot [bool] -or !(& $field 'Ready') -or [string](& $field 'RunId') -cne $RunId -or [string](& $field 'RunAttempt') -cne $RunAttempt -or
        (& $field 'Windows') -cne 'success' -or (& $field 'Linux') -cne 'success' -or
        (& $field 'PerformanceRequired') -isnot [bool] -or (& $field 'Performance') -cne $(if(& $field 'PerformanceRequired'){'success'}else{'skipped'}) -or
        (& $field 'ToolingRequired') -isnot [bool] -or (& $field 'Tooling') -cne $(if(& $field 'ToolingRequired'){'success'}else{'skipped'}) -or
        (& $field 'ToolingMutation') -cne $(if(& $field 'ToolingRequired'){'success'}else{'skipped'}) -or
        (& $field 'MutationRequired') -isnot [bool] -or (& $field 'Mutation') -cne $(if(& $field 'MutationRequired'){'success'}else{'skipped'}) -or
        $null -eq $reused -or $reused.Value -isnot [object[]] -or $reused.Value.Count){return $false}
    return $true
}
function Add-QuietCiPullRequestSelection {
    <#
    .SYNOPSIS
    Adds explicitly requested PR checks to the existing mandatory plan.
    .PARAMETER Plan
    Calculated impact plan, updated in place.
    .PARAMETER WorkspaceRoot
    Source checkout owning the companion catalogue.
    .PARAMETER Options
    Validated identifiers from the pull request checklist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Plan,
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [AllowEmptyCollection()][string[]]$Options
    )
    if('mutation' -cin $Options){$Plan.RunTooling=$true}
    $requested=@($Options|Where-Object {$_ -cmatch '\A(?:run-profile-mutation|profiling|performance)-'})
    $configuration=if($requested.Count){Read-QuietCiCompanions $WorkspaceRoot}
    $byCompanion=[ordered]@{}
    $companionByOption=@{}
    foreach($option in $requested){
        $separator=$option.LastIndexOf('-')
        $prefix=$option.Substring(0,$separator);$name=$option.Substring($separator+1)
        $capability=if([string]::Equals($prefix,'run-profile-mutation',[StringComparison]::Ordinal)){'Mutation'}else{'Companion'}
        $companion=Get-QuietCompanions -Configuration $configuration -Name $name -Capability $capability
        $companionByOption[$option]=$companion
        if(!$byCompanion.Contains($companion)){$byCompanion[$companion]=@{}}
        $byCompanion[$companion][$prefix]=$true
    }
    $checks=@(foreach($companion in $byCompanion.Keys){
        $selection=$byCompanion[$companion]
        # A selection holds only the requested prefixes: the indexer reads the others as $null where strict mode refuses the member.
        if($selection['performance']){[ordered]@{suite=$companion;campaign='performance'}}
        $mutation=$selection['run-profile-mutation']
        $profiling=$selection['profiling']
        if(!$mutation -and !$profiling){continue}
        $campaign=if($mutation -and $profiling){'profiled-mutation'}elseif($profiling){'profiling'}else{'mutation'}
        [ordered]@{suite=$companion;campaign=$campaign}
    })
    $Plan | Add-Member -NotePropertyMembers ([ordered]@{
        PullRequestOptions=[string[]]@($Options)
        RunReadyToRun='readytorun' -cin $Options
        RenewImageCaches='renew-images-caches' -cin $Options
        RunEngineMutation='engine-mutation' -cin $Options
        RunPreview='preview' -cin $Options
        RunAllScriptMutations='script-mutation' -cin $Options
        ScriptMutationNoInputCache='script-mutation-no-input-cache' -cin $Options
        ScriptTestWorkers=[int[]]@(foreach($option in $Options){if($option -cmatch '\Ascript-tests-workers-(\d+)\z'){[int]$Matches[1]}})
        CompanionChecks=$checks
        MutationParallel='mutation-serial' -cnotin $Options
    })
    if($Plan.RunPreview -and 'Core' -cnotin $Plan.FullSuites){
        if(!$configuration){$configuration=Read-QuietCiCompanions $WorkspaceRoot}
        if(!$configuration.Companions.Contains('Core')){throw 'CiPreviewCoreUnavailable'}
        $selected=[Collections.Generic.HashSet[string]]::new([string[]]@($Plan.FullSuites),[StringComparer]::Ordinal)
        [void]$selected.Add('Core')
        $Plan.FullSuites=@($configuration.Companions.Keys | Where-Object {$selected.Contains($_)})
        $Plan.SelectedSuites=$Plan.FullSuites
        $Plan.SmokeSuites=@(Get-QuietCiDependentSmokes $configuration $selected | Sort-Object)
        $Plan.RunProducts=$true
        $Plan.Suite=if($selected.Count -eq 1){'Core'}else{'Selected'}
    }
    $Plan.Reasons=@($Plan.Reasons)+@(foreach($option in $Options){
        $target=switch -CaseSensitive ($option) {
            'mutation' {'Tooling'}
            'mutation-serial' {'Mutations'}
            'readytorun' {'ReadyToRun'}
            'renew-images-caches' {'Linux images'}
            'engine-mutation' {'Core'}
            'preview' {'Core'}
            # A companion's own campaign; the script tests and script mutation options belong to none.
            default {$companionByOption[$option] ?? 'Scripts'}
        }
        [pscustomobject]@{Input='pull_request.body';Package=$null;Project=$null;Companion=$target;Action=$option;Reason='RequestedByPullRequestChecklist'}
    })
}

Export-ModuleMember -Function Get-QuietCiImpact,Get-QuietCiDispatchImpact,Test-QuietDevelopReceipt,Add-QuietCiPullRequestSelection
