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
    .DESCRIPTION
    Every changed path must fall under a rule. A path that only repository scripts and their tests read is listed in
    ScriptInputPaths; a path that every qualification job reads selects every companion and the full tooling. A
    workflow is a script input: it holds no code that a mutation campaign judges. One that a pull request run executes
    also selects every companion, and WorkflowSuites names those that nothing else selected. A file of a
    local action follows the workflows of a pull request run that use the action, directly or through another action:
    none makes it a script input, linux-images.yml alone also prepares the Linux images (PrepareImages), any other
    workflow makes it a shared input. A path
    below src/<group>/ that no module owns and that the checkout no longer holds comes from a removed or renamed module:
    it selects its companion and smokes the dependents, or every companion and the full tooling when the group is no
    companion. A path that no rule names stops the plan with CiImpactPathUnclassified and the first twenty such paths,
    in ordinal order: nothing is qualified by default, the rule is added instead.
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
    $scriptInputs=[Collections.Generic.List[string]]::new()
    $unclassified=[Collections.Generic.List[string]]::new()
    $tooling=$false;$conservative=$false;$images=$false;$hosted=$false
    # Read by repository scripts and their tests only: the workstation setup, the local container settings, the
    # dependency update schedule and the inventories of the workspace checks.
    $scriptInputPattern='\A(?:'+(@(
        '\.github/dependabot\.yml','\.wsl/.+','\.container\.local\.yaml\.example'
        'build/(?:development-workstation\.lock\.json|script-shouldprocess\.json|vscode-extensions\.json)'
    ) -join '|')+')\z'
    # Read by every qualification job, or by readers that are not traced one by one: the actions and the image recipes,
    # the companion catalogue and the pins, the checkout and container settings, the license that the packages ship.
    $sharedPattern='\A(?:'+(@(
        '\.github/(?:actions|containers)/.+'
        'build/(?:companions\.yaml|ci-images\.lock\.json|core-ci-packages\.[a-z0-9-]+\.lock|engine-mutation-times\.json|powershell-hosts\.lock\.json|vagrant-installers\.lock\.json|zig\.lock\.json)'
        'build-deps-powershell/.+','tools-versions\.[a-z]+\.lock','\.gitattributes','\.editorconfig','\.container\.yaml','LICENSE'
    ) -join '|')+')\z'
    $pullRequestWorkflows=$null;$actionWorkflows=$null
    foreach($project in $graph|Where-Object EvaluationFailure){
        $conservative=$true
        foreach($group in $configuration.Companions.Keys){[void]$selected.Add($group)}
        $reasons.Add([pscustomobject]@{Input='MSBuildEvaluation';Package=$null;Project=$project.Path;Companion='*';Action='full';Reason=('EvaluationUnavailable: '+$project.EvaluationFailure)})
    }
    foreach($path in $ChangedPaths){
        # Editor, agent and search settings (.vscode/, .claude/, the root .ignore and workspace file) are read by no
        # build, test or check.
        if($path -match '^docs/|\.md$|^icons/' -or [IO.Path]::GetFileName($path) -ceq '.gitignore' -or $path -cmatch '\A(?:\.vscode/.+|\.claude/.+|\.ignore|[^/]+\.code-workspace)\z'){continue}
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
            }elseif($path -cmatch '\A\.github/workflows/(?<file>[^/]+\.yml)\z'){
                $workflow=$Matches['file']
                $names=@($configuration.Companions.Keys|Where-Object {($_+'-ci.yml') -ieq $workflow})
                # Companion names are unique without case, so at most one matches.
                if($names.Count){foreach($name in $names){[void]$selected.Add($name);[void]$smokeCandidates.Add($name)}}
                elseif($workflow -ceq 'tooling-ci.yml'){$tooling=$true}
                else{
                    if($null -eq $pullRequestWorkflows){$pullRequestWorkflows=Get-QuietCiPullRequestWorkflows -WorkspaceRoot $WorkspaceRoot}
                    # A workflow holds no code that a mutation campaign judges. The script tests read its file, and a
                    # script mutation target runs when its _inputs name it.
                    $scriptInputs.Add($path)
                    if($pullRequestWorkflows.Contains($workflow)){
                        # A pull request run executes it: its jobs qualify every companion again, once the paths that
                        # select a companion for its own inputs are all read.
                        $hosted=$true;$conservative=$true
                        $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion='*';Action='full';Reason='QualificationWorkflowChanged'})
                    }
                }
            }elseif($path -match '^src/[^/]+/[^/]+\.slnx$|^Quietly\.slnx$'){
                # Solution files only list projects: their builds follow from the project changes themselves.
            }elseif($path -cmatch $scriptInputPattern){
                $scriptInputs.Add($path)
            }elseif($path -cmatch $sharedPattern){
                $scope='Shared'
                if($path.StartsWith('.github/actions/',[StringComparison]::Ordinal)){
                    if($null -eq $pullRequestWorkflows){$pullRequestWorkflows=Get-QuietCiPullRequestWorkflows -WorkspaceRoot $WorkspaceRoot}
                    if($null -eq $actionWorkflows){$actionWorkflows=Get-QuietCiActionWorkflows -WorkspaceRoot $WorkspaceRoot -Workflows $pullRequestWorkflows}
                    $scope=Get-QuietCiActionScope -ActionWorkflows $actionWorkflows -Path $path
                }
                # PSMutant-Equivalent: -ceq -> -eq: the scope is the literal above or one of the three that Get-QuietCiActionScope returns, None, Images and Shared, which differ by more than their case.
                if($scope -ceq 'Shared'){
                    $tooling=$true;$conservative=$true
                    foreach($suite in $configuration.Companions.Keys){[void]$selected.Add($suite)}
                    $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion='*';Action='full';Reason='SharedInputChanged'})
                }else{
                    # No job outside the image preparation runs this action: the script tests read its file, and the
                    # preparation runs when one of its jobs uses the action.
                    $scriptInputs.Add($path)
                    # PSMutant-Equivalent: -ceq -> -eq: Get-QuietCiActionScope returns None, Images or Shared, which differ by more than their case.
                    if($scope -ceq 'Images'){
                        $images=$true
                        $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion='Linux images';Action='images';Reason='ImageActionChanged'})
                    }
                }
            }elseif($path -cmatch '\Asrc/(?<group>[^/]+)/.' -and ![IO.File]::Exists([IO.Path]::Combine($WorkspaceRoot,$path))){
                # The checkout no longer holds the file and none of its modules owns the place: a module or a directory
                # was removed or renamed. Its companion is qualified, and its dependents smoked, as for a source change.
                $group=$Matches['group']
                if($group -cin $configuration.Companions.Keys){
                    [void]$selected.Add($group);[void]$smokeCandidates.Add($group)
                    $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion=$group;Action='full';Reason='CompanionPathRemoved'})
                }else{
                    # Outside a companion nothing in the checkout tells what read the file.
                    $tooling=$true;$conservative=$true
                    foreach($suite in $configuration.Companions.Keys){[void]$selected.Add($suite)}
                    $reasons.Add([pscustomobject]@{Input=$path;Package=$null;Project=$null;Companion='*';Action='full';Reason='OrphanSourceRemoved'})
                }
            }else{
                $unclassified.Add($path)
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
    if($unclassified.Count){
        $names=[string[]]$unclassified.ToArray()
        [Array]::Sort($names,[StringComparer]::Ordinal)
        $shown=[string[]]@($names|Select-Object -First 20)
        throw ('CiImpactPathUnclassified: '+($shown -join ', ')+$(if($names.Count -gt $shown.Count){' (+'+($names.Count-$shown.Count)+' more)'}))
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
    # A changed workflow of the pull request run selects the companions that no other path selected. Nothing that their
    # own campaigns read changed: the caller starts no engine mutation for them.
    $workflowSuites=[string[]]@(if($hosted){$configuration.Companions.Keys|Where-Object {!$selected.Contains($_)}})
    foreach($suite in $workflowSuites){[void]$selected.Add($suite)}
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
    [pscustomobject]@{SchemaVersion=2;Suite=$(if($names.Count -eq 1){$names}elseif($names.Count){'Selected'}else{'None'});RunProducts=($names.Count -gt 0);RunTooling=$tooling;ChangedPaths=@($ChangedPaths);SelectedSuites=$names;FullSuites=$names;SmokeSuites=@($smokes|Sort-Object);BuildProjects=@($builds|Sort-Object);Reasons=$reasons.ToArray();ConservativeFull=$conservative;ScriptPaths=[string[]]$scripts.ToArray();ScriptInputPaths=[string[]]$scriptInputs.ToArray();PrepareImages=$images;WorkflowSuites=$workflowSuites}
}

function Get-QuietCiActionWorkflows {
    <#
    .SYNOPSIS
    Maps each local action to the workflow files of a pull request run that use it, directly or through another local action.
    .DESCRIPTION
    A use is a uses line of a step that names a directory below .github/actions, quoted or not. The action.yml or
    action.yaml of a used action is read for the actions it uses in turn. A file that is missing uses nothing.
    .PARAMETER WorkspaceRoot
    Checkout whose .github directory is read.
    .PARAMETER Workflows
    Workflow file names that a pull request run executes.
    .OUTPUTS
    Ordinal dictionary from the action directory, as .github/actions/<name>, to the ordinal set of workflow file names.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.HashSet[string]]$Workflows)
    $uses='(?m)^[ \t]+(?:-[ \t]+)?uses:[ \t]*["'']?\./(\.github/actions/[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*)/?["'']?[ \t]*(?:#.*)?\r?$'
    $found=[Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]]::new([StringComparer]::Ordinal)
    $pending=[Collections.Generic.Queue[object]]::new()
    foreach($workflow in $Workflows){$pending.Enqueue(@($workflow,[IO.Path]::Combine($WorkspaceRoot,'.github','workflows',$workflow)))}
    $item=$null
    while($pending.TryDequeue([ref]$item)){
        $workflow,$file=$item
        if(![IO.File]::Exists($file)){continue}
        foreach($use in [regex]::Matches([IO.File]::ReadAllText($file,[Text.Encoding]::UTF8),$uses)){
            $action=$use.Groups[1].Value
            $users=$null
            if(!$found.TryGetValue($action,[ref]$users)){$users=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);$found.Add($action,$users)}
            # An action already known for this workflow was read for it: a cycle of actions ends here.
            if(!$users.Add($workflow)){continue}
            foreach($name in 'action.yml','action.yaml'){$pending.Enqueue(@($workflow,[IO.Path]::Combine($WorkspaceRoot,$action,$name)))}
        }
    }
    ,$found
}

function Get-QuietCiActionScope {
    <#
    .SYNOPSIS
    Names what a changed file of a local action selects: None, Images or Shared.
    .DESCRIPTION
    The file belongs to every used action whose directory holds it. None: no workflow of a pull request run uses such
    an action. Images: linux-images.yml alone does. Shared: another workflow does.
    .PARAMETER ActionWorkflows
    Map of Get-QuietCiActionWorkflows.
    .PARAMETER Path
    Changed path below .github/actions.
    #>
    param([Parameter(Mandatory)][Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]]$ActionWorkflows,[Parameter(Mandatory)][string]$Path)
    $scope='None'
    foreach($action in $ActionWorkflows.Keys){
        if(!$Path.StartsWith($action+'/',[StringComparison]::Ordinal)){continue}
        foreach($workflow in $ActionWorkflows[$action]){
            if($workflow -cne 'linux-images.yml'){return 'Shared'}
            $scope='Images'
        }
    }
    $scope
}

function Get-QuietCiPullRequestWorkflows {
    <#
    .SYNOPSIS
    Names the workflow files that a pull request run executes: companions-ci.yml and every workflow it calls, directly or not.
    .DESCRIPTION
    A call is a job-level uses line that names a file of .github/workflows. A workflow file that is missing calls nothing.
    .PARAMETER WorkspaceRoot
    Checkout whose .github/workflows is read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $found=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pending=[Collections.Generic.Queue[string]]::new()
    $pending.Enqueue('companions-ci.yml')
    [string]$name=$null
    while($pending.TryDequeue([ref]$name)){
        if(!$found.Add($name)){continue}
        $path=[IO.Path]::Combine($WorkspaceRoot,'.github','workflows',$name)
        if(![IO.File]::Exists($path)){continue}
        foreach($call in [regex]::Matches([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8),'(?m)^[ \t]+uses:[ \t]*\./\.github/workflows/([A-Za-z0-9._-]+\.yml)[ \t]*(?:#.*)?\r?$')){
            $pending.Enqueue($call.Groups[1].Value)
        }
    }
    ,$found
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
    [pscustomobject]@{SchemaVersion=2;Suite=$(if($names.Count -eq 1){$names}elseif($names.Count){'Selected'}else{'None'});RunProducts=($names.Count -gt 0);RunTooling=$tooling;ChangedPaths=@();SelectedSuites=$names;FullSuites=$names;SmokeSuites=@($smokes|Sort-Object);BuildProjects=@();Reasons=$reasons;ConservativeFull=$false;ScriptPaths=[string[]]@();ScriptInputPaths=[string[]]@();PrepareImages=$false;WorkflowSuites=[string[]]@()}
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
