#requires -Version 7.7
<#
.SYNOPSIS
Writes an explained selective PR/develop CI plan from the complete Git diff and XML dependencies.
.PARAMETER WorkspaceRoot
Selected checkout.
.PARAMETER SourceRoot
Optional materialized tree of Revision for reading source definitions separately from the Git checkout.
.PARAMETER Base
Immutable PR base or push-before revision; required unless the event is workflow_dispatch.
.PARAMETER Revision
Immutable workflow revision.
.PARAMETER WorkingTree
Compare the current checkout to Base, including non-ignored untracked files and the current contents of tracked files.
.PARAMETER Event
pull_request or push recompute their own selective impact plan from the diff; workflow_dispatch qualifies -Suite instead.
.PARAMETER Suite
workflow_dispatch only: companion names, as items or comma-separated, or all.
.PARAMETER PullRequestBody
Raw Markdown from a pull request, also accepted for a working-tree preview.
.PARAMETER Draft
pull_request only: the pull request is a draft. The plan explains every selection, but its outputs start no campaign:
only the plan and the source checks run until the pull request is ready for review.
.PARAMETER OutputPath
GitHub job output file and standard report bundle.
.PARAMETER MarkdownPath
Standalone Markdown report. Relative paths are anchored in WorkspaceRoot.
.PARAMETER AsObject
Returns the plan object and allows the output path to be omitted.
.PARAMETER AsYaml
Returns the plan as YAML and allows the output path to be omitted.
#>
[CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='Revision')]
param(
    [string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),
    [Parameter(ParameterSetName='Revision')][ValidateNotNullOrWhiteSpace()][string]$SourceRoot,
    [ValidatePattern('\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z')][string]$Base,
    [Parameter(Mandatory,ParameterSetName='Revision')][ValidatePattern('\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z')][string]$Revision,
    [Parameter(Mandatory,ParameterSetName='WorkingTree')][switch]$WorkingTree,
    [Parameter(ParameterSetName='Revision')][Alias('Event')][ValidateSet('pull_request','push','workflow_dispatch')][string]$processEvent='pull_request',
    [Parameter(ParameterSetName='Revision')][string[]]$Suite,
    [AllowNull()][AllowEmptyString()][string]$PullRequestBody,
    [Parameter(ParameterSetName='Revision')][switch]$Draft,
    [AllowNull()][AllowEmptyString()][string]$OutputPath,
    [ValidateNotNullOrWhiteSpace()][string]$MarkdownPath,
    [switch]$AsObject,
    [switch]$AsYaml
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($AsObject -and $AsYaml){throw 'CiImpactOutputFormatConflict: use either -AsObject or -AsYaml.'}
$writeFiles=![string]::IsNullOrWhiteSpace($OutputPath)
if(!$writeFiles -and !$MarkdownPath -and !$AsObject -and !$AsYaml){throw 'CiImpactOutputPathRequired: supply -OutputPath or -MarkdownPath, or use -AsObject or -AsYaml.'}
$localPreview=[bool]$WorkingTree
if(!$localPreview -and !$Revision){throw 'CiImpactRevisionRequired'}
$dispatch=$processEvent -ceq 'workflow_dispatch'
if($dispatch -and $Base){throw 'CiImpactDispatchTakesNoBase'}
if(!$dispatch -and !$Base){throw 'CiImpactBaseRequired'}
if(!$dispatch -and $PSBoundParameters.ContainsKey('Suite')){throw 'CiImpactSuiteRequiresDispatch'}
if($processEvent -cne 'pull_request' -and $PSBoundParameters.ContainsKey('PullRequestBody')){throw 'CiImpactBodyRequiresPullRequest'}
if($processEvent -cne 'pull_request' -and $Draft){throw 'CiImpactDraftRequiresPullRequest'}
$candidate=if($localPreview){'working-tree'}else{$Revision}
$action=if($writeFiles -or $MarkdownPath){'Resolve changed suites and save the CI execution plan'}else{'Resolve changed suites'}
if(!$PSCmdlet.ShouldProcess($candidate,$action)){return}
$WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.ProviderPath)
$sourceTree=if($SourceRoot){[IO.Path]::GetFullPath($SourceRoot,$WorkspaceRoot)}else{$WorkspaceRoot}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiImpact.psm1')) -ErrorAction Stop -DisableNameChecking
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CompanionWorkflows.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiPlanReport.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptsImpact.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PullRequestChecklist.psm1')) -DisableNameChecking -ErrorAction Stop
if($dispatch){
    # A manual run qualifies the requested companions in full; it never reads a diff.
    $plan=Get-QuietCiDispatchImpact -WorkspaceRoot $sourceTree -Suite $Suite
    $baseLabel='manual-dispatch'
}else{
    $baseLabel=$Base
    $state=@{Text=[Text.StringBuilder]::new()}
    $diffArguments=@('diff','--no-renames','--name-only','-z',$Base)
    $diffArguments=if($localPreview){@('--no-optional-locks')+$diffArguments+@('--')}else{$diffArguments+@($Revision,'--')}
    $appendPaths={param($e,$s)if($e.Stream -eq 'stdout'){if($s.Text.Length){[void]$s.Text.Append([char]10)};[void]$s.Text.Append($e.Text)}}
    $diff=Invoke-CiProcess -FilePath git -ArgumentList $diffArguments -WorkingDirectory $WorkspaceRoot -State $state -OnOutput $appendPaths
    if($diff.Outcome -ne 'Success'){throw 'CiImpactCompleteDiffRequired'}
    $paths=@($state.Text.ToString().Split([char]0,[StringSplitOptions]::RemoveEmptyEntries))
    if($localPreview){
        [void]$state.Text.Clear()
        $untracked=Invoke-CiProcess -FilePath git -ArgumentList @('--no-optional-locks','ls-files','-z','--others','--exclude-standard','--') -WorkingDirectory $WorkspaceRoot -State $state -OnOutput $appendPaths
        if($untracked.Outcome -ne 'Success'){throw 'CiImpactCompleteUntrackedListRequired'}
        $paths+=@($state.Text.ToString().Split([char]0,[StringSplitOptions]::RemoveEmptyEntries))
        $paths=@($paths | Select-Object -Unique)
    }
    $previous=@{}
    foreach($path in $paths|Where-Object {$_ -match '\.(props|targets|csproj)$' -or $_ -ceq 'test/scripts/psmutant.config.json'}){
        $content=@{Text=[Text.StringBuilder]::new()}
        $observed=Invoke-CiProcess -FilePath git -ArgumentList @('show',($Base+':'+$path)) -WorkingDirectory $WorkspaceRoot -State $content -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){[void]$s.Text.AppendLine($e.Text)}}
        if($observed.Outcome -eq 'Success'){$previous[$path]=$content.Text.ToString()}
    }
    $plan=Get-QuietCiImpact -WorkspaceRoot $sourceTree -ChangedPaths $paths -PreviousFiles $previous
}
$selection=Read-QuietPullRequestChecklist $PullRequestBody
Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $sourceTree -Options $selection.Selected
# Script changes alone run only the script tests and mutation targets they reach; the full tooling runs them all.
$scriptsImpact=if(!$plan.RunTooling -and (@($plan.ScriptPaths).Count -or @($plan.ScriptInputPaths).Count)){
    Get-QuietScriptsImpact -WorkspaceRoot $sourceTree -ChangedPaths @($plan.ScriptPaths) -InputPaths @($plan.ScriptInputPaths) -PreviousMutationConfig $previous['test/scripts/psmutant.config.json']
}
$scope=if($plan.RunTooling){'full'}elseif($plan.RunAllScriptMutations -or $plan.ScriptTestWorkers.Count -or ($scriptsImpact -and ($scriptsImpact.TestFiles.Count -or $scriptsImpact.MutationTargets.Count))){'scripts'}else{'none'}
$plan|Add-Member -NotePropertyName ToolingScope -NotePropertyValue $scope
if($scriptsImpact){
    $plan.Reasons=@($plan.Reasons)+@(foreach($reason in $scriptsImpact.Reasons){
        $source,$why=$reason.Reason -split ': ',2
        [pscustomobject]@{Input=$source;Package=$null;Project=$reason.Name;Companion='Scripts';Action=$reason.Selection;Reason=$why}
    })
}
$profiles=@(Get-QuietCompanionProfiles $sourceTree)
$rows=@(foreach($name in $plan.FullSuites){
    $runProfile=@($profiles|Where-Object Suite -CEQ $name)
    if($runProfile.Count -ne 1){throw ('CiPlanProfileMissing: '+$name)}
    $modules=@(Get-QuietWorkspaceBuildSelection $sourceTree -Suite $name)
    $roots=@(Get-QuietWorkspaceProjects $sourceTree|Where-Object Name -CIn $modules|ForEach-Object {$_.Path+'/'})
    $projects=@($plan.BuildProjects|Where-Object {$path=$_;@($roots|Where-Object {$path.StartsWith($_,[StringComparison]::Ordinal)}).Count})
    # A Preview request requires an unrestricted Core build, including on a dependency-only change.
    $preview=$name -ceq 'Core' -and $plan.RunPreview
    if($preview){$projects=@()}
    [ordered]@{suite=$name;solution_path=$runProfile[0].SolutionPath;source_path=$runProfile[0].SourcePath;test_path=$runProfile[0].TestPath;collect_performance=$runProfile[0].CollectPerformance;run_preview=$preview;build_projects_json=(ConvertTo-Json -InputObject @($projects) -Compress)}
})
# Every reusable call companions-ci.yml makes for this plan is validated here, once and before anything is written, by
# the command the validation job of that call would run: the workflow then passes prevalidated and that job is skipped.
$componentCheck=[IO.Path]::Combine($PSScriptRoot,'Invoke-ComponentCheck.ps1')
foreach($call in Get-QuietCompanionsCiComponentChecks -Products $rows -SmokeSuites @($plan.SmokeSuites|Where-Object {$_}) -CompanionChecks @($plan.CompanionChecks|Where-Object {$_})){
    & $componentCheck -WorkspaceRoot $sourceTree @call -ValidateOnly -Confirm:$false
}
$values="suite=$($plan.Suite)`nrun_products=$($plan.RunProducts.ToString().ToLowerInvariant())`nrun_tooling=$(($scope -cne 'none').ToString().ToLowerInvariant())`n"
# ReadyToRun also consumes Core. A renewal or an action of the image preparation alone prepares every declared image chain.
$imageSuites=@(@($plan.FullSuites)+$(if($plan.RunReadyToRun){'Core'}) | Where-Object {$_} | Sort-Object -Unique)
if(($plan.RenewImageCaches -or $plan.PrepareImages) -and !$imageSuites.Count){
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiCompanions.psm1')) -DisableNameChecking -ErrorAction Stop
    $imageSuites=@((Read-QuietCiCompanions $sourceTree).Companions.Keys | Sort-Object -Unique)
}
$engineCoverage=[bool]($plan.RunProducts -and 'Core' -cin @($plan.FullSuites))
# A changed workflow alone qualifies Core on sources that the campaign of the engine has already judged.
$engineMutation=$engineCoverage -and 'Core' -cnotin @($plan.WorkflowSuites)
$outputs=@{
    image_suites=(ConvertTo-Json -InputObject $imageSuites -Compress)
    renew_image_caches=$plan.RenewImageCaches.ToString().ToLowerInvariant()
    # The image job runs for the products and ReadyToRun that load its images, for a renewal, and for a changed action
    # that its jobs alone use.
    run_images=([bool]($plan.RunProducts -or $plan.RunReadyToRun -or $plan.RenewImageCaches -or $plan.PrepareImages)).ToString().ToLowerInvariant()
    matrix=(@{include=$rows}|ConvertTo-Json -Depth 6 -Compress)
    smoke_suites=(ConvertTo-Json -InputObject @($plan.SmokeSuites) -Compress)
    run_smokes=($plan.SmokeSuites.Count -gt 0).ToString().ToLowerInvariant()
    run_readytorun=$plan.RunReadyToRun.ToString().ToLowerInvariant()
    # The C# engine is measured with Core: its coverage on every run that qualifies Core, and its mutation campaign
    # too, unless a changed workflow alone selected Core. Checking Engine mutation testing adds the campaign to any
    # other pull request. The required check waits for both, and a run that measures the coverage starts the campaign
    # only once the coverage passed.
    run_engine_coverage=$engineCoverage.ToString().ToLowerInvariant()
    run_engine_mutation=($engineMutation -or $plan.RunEngineMutation).ToString().ToLowerInvariant()
    companion_checks=(@{include=$plan.CompanionChecks}|ConvertTo-Json -Depth 4 -Compress)
    run_companion_checks=($plan.CompanionChecks.Count -gt 0).ToString().ToLowerInvariant()
    mutation_parallel=$plan.MutationParallel.ToString().ToLowerInvariant()
    pr_ci_options=ConvertTo-Json -InputObject $selection.Selected -Compress
    script_mutation_no_input_cache=$plan.ScriptMutationNoInputCache.ToString().ToLowerInvariant()
    tooling_scope=$scope
    script_test_workers=ConvertTo-Json -InputObject $plan.ScriptTestWorkers -Compress
    # Requested worker counts regroup the files: only a run of every test puts them together.
    script_tests=$(if($scope -ceq 'full' -or $plan.ScriptTestWorkers.Count -or ($scriptsImpact -and $scriptsImpact.AllTests)){'all'}elseif($scriptsImpact){ConvertTo-Json -InputObject @($scriptsImpact.TestFiles) -Compress}else{'[]'})
    script_mutation_targets=$(if($scope -ceq 'full' -or $plan.RunAllScriptMutations -or ($scriptsImpact -and $scriptsImpact.AllTargets)){'all'}elseif($scriptsImpact){ConvertTo-Json -InputObject @($scriptsImpact.MutationTargets) -Compress}else{'[]'})
}
$scriptSelection=if($scope -ceq 'scripts' -or (($localPreview -or $MarkdownPath) -and $scope -ceq 'full')){
    Resolve-QuietScriptsCiSelection -WorkspaceRoot $sourceTree -Scope $scope -Tests $outputs.script_tests -Targets $outputs.script_mutation_targets -Workers $outputs.script_test_workers
}else{
    # No scripts selection selects nothing; strict mode refuses to read the fields of $null.
    [pscustomobject]@{TestFiles=[string[]]@();MutationTargets=[string[]]@();RequiresBuild=$false}
}
$outputs.tooling_requires_build=($scope -ceq 'full' -or $scriptSelection.RequiresBuild).ToString().ToLowerInvariant()
# Every campaign tests the built distributions, mutation included, that of the engine too: only its mutants compile in
# the job itself.
$componentRequiresBuild=@($plan.CompanionChecks | Where-Object {$_}).Count -gt 0
$outputs.run_shared_build=($plan.RunProducts -or $plan.SmokeSuites.Count -or $plan.RunReadyToRun -or $componentRequiresBuild -or
    $outputs.run_engine_mutation -ceq 'true' -or
    $outputs.tooling_requires_build -ceq 'true').ToString().ToLowerInvariant()
$outputs.draft=([bool]$Draft).ToString().ToLowerInvariant()
$plan|Add-Member -NotePropertyName Draft -NotePropertyValue ([bool]$Draft)
if($Draft){
    # A draft still gets its plan and its source checks. Every campaign waits until the pull request
    # is ready for review: the selection above stays in the report, only the outputs that start a job are turned off.
    foreach($key in @('run_smokes','run_readytorun','run_companion_checks','renew_image_caches','run_images','run_shared_build','run_engine_coverage','run_engine_mutation')){$outputs[$key]='false'}
    $values="suite=$($plan.Suite)`nrun_products=false`nrun_tooling=false`n"
}
if($localPreview -or $MarkdownPath){
    $plan|Add-Member -NotePropertyMembers ([ordered]@{
        RunScriptTooling=[bool]($scriptSelection.TestFiles.Count -or $scriptSelection.MutationTargets.Count)
        ScriptTests=[string[]]@($scriptSelection.TestFiles | Where-Object {$_})
        ScriptMutationTargets=[string[]]@($scriptSelection.MutationTargets | Where-Object {$_})
        ScriptTestsRequireBuild=[bool]$scriptSelection.RequiresBuild
    })
}
if($MarkdownPath){
    $MarkdownPath=[IO.Path]::GetFullPath($MarkdownPath,$WorkspaceRoot)
    Write-QuietCiPlanReport -Plan $plan -Base $baseLabel -Revision $candidate -MarkdownPath $MarkdownPath -Confirm:$false
}
$delivery=if($AsYaml){
    # The companion catalogue has already loaded the pinned YamlDotNet assembly.
    # Project the PowerShell object to ordered mappings and sequences before serialization.
    $json=ConvertTo-Json -InputObject $plan -Depth 12 -Compress -WarningAction Stop
    $mapping=ConvertFrom-Json -InputObject $json -AsHashtable -DateKind String
    [YamlDotNet.Serialization.SerializerBuilder]::new().WithQuotingNecessaryStrings($true).Build().Serialize($mapping)
}else{$plan}
if($writeFiles){
    $summaryPath=if(!$localPreview){$env:GITHUB_STEP_SUMMARY}
    $directory=[IO.Path]::Combine($WorkspaceRoot,'artifacts/ci-plan')
    Write-QuietCiPlanReport -Plan $plan -Base $baseLabel -Revision $candidate -Directory $directory -SummaryPath $summaryPath -Confirm:$false
    [IO.File]::AppendAllText($OutputPath,$values,[Text.UTF8Encoding]::new($false))
    foreach($key in @($outputs.Keys|Sort-Object)){[IO.File]::AppendAllText($OutputPath,($key+'='+$outputs[$key]+[char]10),[Text.UTF8Encoding]::new($false))}
}
if($writeFiles -or $AsObject -or $AsYaml){$delivery}
