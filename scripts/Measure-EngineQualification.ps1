#requires -Version 7.7
<#
.SYNOPSIS
Measures the line and branch coverage (coverlet.console) and, on request, the mutation score (Stryker.NET) of the C# engine, and reports each one apart.
.DESCRIPTION
Coverage runs the four modes of the built C# engine case runner on a scratch copy. Mutation is a campaign: it runs
only with -Measure Mutation, on a scratch copy of the engine sources, through the MSTest adapter of the cases. A
campaign can be split into batches (-Batch, -BatchCount) run by separate jobs, whose reports -Merge combines into one
report of the whole engine; -Merge also joins the coverage reports of several hosts, each of which covers only its own
platform branches. Each writes engine-qualification.json and report.md; none builds, commits or publishes
anything.
.PARAMETER Measure
Coverage (default), Mutation, or both, in exactly that case: another case is refused.
.PARAMETER Mutate
Stryker mutate globs that bound a mutation run, for example '**/RecallOptions.cs'; the result is then partial.
.PARAMETER Batch
Mutates only this batch, from 1, of the engine sources split by measured time into -BatchCount batches; requires
-Measure Mutation and excludes -Mutate.
.PARAMETER BatchCount
Number of batches the mutation campaign is split into.
.PARAMETER Merge
engine-qualification.json files, or directories that hold them, to merge into one report instead of measuring: the
coverage reports of several hosts, joined line by line and arm by arm, or the batches of one mutation campaign, all
present, each once. Every report must be of this revision.
.PARAMETER Reuse
Directory of the previous report of the batch. The script then only checks whether that report still stands for this
checkout: if so it writes the report of this revision from it, else it says why and measures nothing. Requires
-Measure Mutation, -Batch and -BatchCount.
.PARAMETER OutputPath
GitHub output file, normally GITHUB_OUTPUT, that -Reuse appends reused=true or reused=false to.
.PARAMETER PlanBatches
Inspect an earlier merged campaign before expanding the mutation matrix. Write the remaining batch numbers to OutputPath.
.PARAMETER Concurrency
Stryker workers (default 2).
.PARAMETER StrykerVerbosity
Console log level of Stryker during a mutation run: info (default), or debug and trace, which log each test
session so a long run shows where it is.
.PARAMETER RunDirectory
New output directory; defaults to artifacts/engine-qualification/<UTC stamp>.
.PARAMETER ToolsDirectory
Cache of the pinned tools; defaults to .cache/engine-tools.
.PARAMETER Offline
Requires the pinned tools to be cached already.
.PARAMETER TimeoutSeconds
Deadline of each coverage mode (at most 3600) and of the mutation campaign (default 7200).
.PARAMETER SummaryPath
Markdown file the report is appended to as well, such as $env:GITHUB_STEP_SUMMARY.
.PARAMETER Target
Percentage, 0 to 100, that the measured lines, branches and killed mutants must each reach; the script throws after
its report when one falls short. Without it, no figure fails the run.
.PARAMETER WorkspaceRoot
Repository root; defaults to the parent of this scripts directory.
.EXAMPLE
./scripts/Measure-EngineQualification.ps1
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Measure Mutation -Batch 3 -BatchCount 8 -Concurrency 4
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Measure Mutation -Batch 3 -BatchCount 8 -Concurrency 4 -Reuse .cache/engine-mutation
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Merge artifacts/engine-mutation-batches -Target 100
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Merge artifacts/engine-coverage-hosts -Target 100
#>
[CmdletBinding(SupportsShouldProcess)]
param([string[]]$Measure=@('Coverage'),[string[]]$Mutate=@(),[ValidateRange(1,64)][int]$Batch,[ValidateRange(1,64)][int]$BatchCount,[string[]]$Merge=@(),[string]$Reuse,[switch]$PlanBatches,[string]$OutputPath,[ValidateRange(1,64)][int]$Concurrency=2,[ValidateSet('info','debug','trace',IgnoreCase=$false)][string]$StrykerVerbosity='info',[string]$RunDirectory,[string]$ToolsDirectory,[switch]$Offline,[ValidateRange(60,7200)][int]$TimeoutSeconds=7200,[string]$SummaryPath,[ValidateRange(0,100)][double]$Target,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Measure-EngineQualification')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineQualification.psm1')) -DisableNameChecking -ErrorAction Stop
# -File passes a comma list as one string: split it here so CI and a terminal name the values the same way.
$Measure=@($Measure|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_}|Select-Object -Unique)
$Mutate=@($Mutate|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_})
$Merge=@($Merge|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_})
if($OutputPath -and !$Reuse){throw 'EngineOutputPathRequiresReuse'}
if($PlanBatches){
    if(!$Reuse -or !$OutputPath -or !$RunDirectory -or !$BatchCount -or $Batch -or $Merge.Count -or $Mutate.Count -or ($Measure -join ',') -cne 'Mutation'){throw 'EngineBatchPlanInvalid'}
    $previous=@{}
    if([IO.Directory]::Exists($Reuse)){
        foreach($file in Get-ChildItem -LiteralPath $Reuse -Filter engine-qualification.json -Recurse -File){
            try{
                $document=[IO.File]::ReadAllText($file.FullName)|ConvertFrom-Json -Depth 64 -DateKind String
                $index=[int]$document.Batch.Index
                if($document.Batch.Count -eq $BatchCount -and $document.Host -ceq [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier){
                    $previous[$index]=$file.DirectoryName
                }
            }catch{Write-Host 'Ignoring an unreadable batch report.'}
        }
    }
    $pending=[Collections.Generic.List[int]]::new()
    $shared=@{}
    foreach($index in 1..$BatchCount){
        if($previous.ContainsKey($index)){
            $destination=[IO.Path]::Combine($RunDirectory,"batch-$index")
            $restored=Restore-QuietEngineMutationBatch -WorkspaceRoot $WorkspaceRoot -Path $previous[$index] -Batch $index -BatchCount $BatchCount -Concurrency $Concurrency -RunDirectory $destination -Campaign $shared
            if($restored){continue}
        }
        $pending.Add($index)
    }
    $json=ConvertTo-Json -InputObject $pending.ToArray() -Compress
    [IO.File]::AppendAllText($OutputPath,"pending=$json`nreused_count=$($BatchCount-$pending.Count)`n",[Text.UTF8Encoding]::new($false))
    if($SummaryPath){[IO.File]::AppendAllText($SummaryPath,"Engine mutation reuses $($BatchCount-$pending.Count) of $BatchCount batches. Scheduled batches: $json.`n")}
    return
}
$outcome=if($Merge.Count){
    # A merge measures nothing: an option of a measurement beside it would be silently ignored.
    $bound=$PSBoundParameters
    $measuring=@('Measure','Mutate','Batch','BatchCount','Concurrency','StrykerVerbosity','ToolsDirectory','Offline','TimeoutSeconds','Reuse'|Where-Object {$bound.ContainsKey($_)})
    if($measuring.Count){throw ('EngineMergeConflictsWithMeasure: '+($measuring -join ', '))}
    Merge-QuietEngineQualification -WorkspaceRoot $WorkspaceRoot -Path $Merge -RunDirectory $RunDirectory
}elseif($Reuse){
    if(($Measure -join ',') -cne 'Mutation' -or !$PSBoundParameters.ContainsKey('Batch') -or !$PSBoundParameters.ContainsKey('BatchCount')){throw 'EngineReuseRequiresBatch: name -Measure Mutation, -Batch and -BatchCount'}
    # A reuse runs no tool: an option of the campaign beside it would be silently ignored.
    $bound=$PSBoundParameters
    $running=@('Mutate','StrykerVerbosity','ToolsDirectory','Offline','TimeoutSeconds'|Where-Object {$bound.ContainsKey($_)})
    if($running.Count){throw ('EngineReuseConflictsWithMeasure: '+($running -join ', '))}
    Restore-QuietEngineMutationBatch -WorkspaceRoot $WorkspaceRoot -Path $Reuse -Batch $Batch -BatchCount $BatchCount -Concurrency $Concurrency -RunDirectory $RunDirectory
}else{
    $batching=@{}
    foreach($name in 'Batch','BatchCount'){if($PSBoundParameters.ContainsKey($name)){$batching[$name]=$PSBoundParameters[$name]}}
    Invoke-QuietEngineQualification -WorkspaceRoot $WorkspaceRoot -Measure $Measure -Mutate $Mutate @batching -Concurrency $Concurrency -StrykerVerbosity $StrykerVerbosity -RunDirectory $RunDirectory -ToolsDirectory $ToolsDirectory -Offline:$Offline -TimeoutSeconds $TimeoutSeconds
}
if($OutputPath){[IO.File]::AppendAllText([IO.Path]::GetFullPath($OutputPath),$(if($outcome){"reused=true`n"}else{"reused=false`n"}),[Text.UTF8Encoding]::new($false))}
if(!$outcome){return}
# The gate line follows the report in the summary, so a job that fails on the target shows why.
$shortfall=@()
$gate=$null
if($PSBoundParameters.ContainsKey('Target')){
    $shortfall=@(Get-QuietEngineQualificationShortfall -Outcome $outcome -Target $Target)
    $percent=$Target.ToString([Globalization.CultureInfo]::InvariantCulture)
    $gate=if($shortfall.Count){'Target {0} %: not met: {1}.' -f $percent,($shortfall -join ', ')}else{'Target {0} %: met.' -f $percent}
}
if(![string]::IsNullOrWhiteSpace($SummaryPath)){[IO.File]::AppendAllText([IO.Path]::GetFullPath($SummaryPath),[IO.File]::ReadAllText($outcome.Markdown)+"`n"+$(if($gate){$gate+"`n"}),[Text.UTF8Encoding]::new($false))}
$outcome
if($outcome.Failed){throw "Engine measurement failed. See $($outcome.Markdown)"}
if($shortfall.Count){throw ('EngineQualificationBelowTarget: '+$gate)}
