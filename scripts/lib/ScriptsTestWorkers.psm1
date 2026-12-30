#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestShards.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestFailures.psm1')) -DisableNameChecking -ErrorAction Stop

function Invoke-QuietScriptsTestWorker {
    <#
    .SYNOPSIS
    Worker body: imports the pinned Pester, runs the planned files once and saves report, status and summary.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $PSStyle.OutputRendering='PlainText'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $runDirectory=$request.RunDirectory
    $statusPath=[IO.Path]::Combine($runDirectory,'status.json');$summaryPath=[IO.Path]::Combine($runDirectory,'summary.json')
    $status=New-QuietScriptsTestStatus -WorkspaceRoot $request.WorkspaceRoot -Plan $request.Plan -ProcessId $PID
    Write-WorkspaceJson $statusPath $status
    try{
        Set-QuietScriptsTestTemporaryDirectory -Request $request
        $env:QUIETLY_TEST_SEED=[string]$request.Seed
        $env:QUIETLY_SCRIPTS_ROOT=$request.ScriptsRoot
        $env:QUIETLY_WORKSPACE_ROOT=$request.WorkspaceRoot
        # Global: the test files run outside this module (see below) and must resolve Describe/It to the
        # pinned Pester; otherwise PowerShell autoloads another Pester from PSModulePath, which starts its own run.
        Import-Module $request.PesterModulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $loaded=@(Get-Module Pester -All)
        if($loaded.Count -ne 1 -or $loaded.Version -ne [version]'6.3.0'){throw 'ScriptsTestPesterVersionMismatch'}
        Write-Host ("Seed: $($request.Seed) (replay with -Seed $($request.Seed))")
        $configuration=New-PesterConfiguration -Hashtable $request.Configuration
        # The JUnit report is written below, once its texts are XML-safe: Pester's own export fails the whole run on
        # a control character, such as the ANSI colors of an error captured from a child process.
        $junitPath=if($configuration.TestResult.Enabled.Value){$configuration.TestResult.OutputPath.Value}
        $configuration.TestResult.Enabled=$false
        # Pester runs the test files in its caller's session state. Calling it from this module would let
        # the trusted libraries imported here shadow the ones the tests import from QUIETLY_SCRIPTS_ROOT,
        # so it is called from an empty dynamic module whose command lookup falls through to the global scope.
        $testScope=New-Module -Name QuietScriptsTestScope -ScriptBlock {}
        # A work item of a parallel run first announces how many tests it will run: the run shows the expected total.
        # Only a work item's request names Announce and CoverageCommands: strict mode refuses a member read of an absent key.
        if($request['Announce']){Write-Host ('Tests expected: {0}' -f (Measure-QuietScriptsTestCount -Configuration $request.Configuration -Scope $testScope))}
        $result=& $testScope { param($InvokePester,$Configuration) & $InvokePester -Configuration $Configuration } (Get-Command Invoke-Pester) $configuration
        if($null -ne $junitPath -and $null -ne $result){
            $null=Protect-QuietScriptsTestResult -Result $result
            Export-JUnitReport -Result $result -Path $junitPath
        }
        # A coverage group: the run merges these commands with those of the other groups, then applies the threshold.
        if($request['CoverageCommands']){Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'coverage.commands.json')) (ConvertTo-QuietScriptsCoverageCommands -Result $result -ScriptsRoot $request.ScriptsRoot)}
        # A measured single process computes its percentage from the same command lists as merged groups.
        $commands=if($null -ne $request['CoverageTarget']){ConvertTo-QuietScriptsCoverageCommands -Result $result -ScriptsRoot $request.ScriptsRoot}
        $report=ConvertTo-QuietScriptsTestReport -Result $result -Plan $request.Plan -Seed ([int]$request.Seed) -CoverageTarget $request['CoverageTarget'] -CoverageCommands $commands
        Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'report.json')) $report
        # The supervised worker's live output is the primary CI log. Emit structured failure details here:
        # the report is complete at this point, and Pester's detailed output is not reliably forwarded by
        # the worker monitor on every host.
        Write-QuietScriptsTestFailures -Report $report -RunDirectory $runDirectory
        $status=Update-QuietScriptsTestStatus -Status $status -Report $report
    }catch{
        Write-Host ('Worker error: '+$_.Exception.Message)
        $status=Update-QuietScriptsTestStatus -Status $status -ErrorMessage $_.Exception.Message
    }
    Write-WorkspaceJson $statusPath $status
    Write-WorkspaceJson $summaryPath @{State=$status}
}

function Set-QuietScriptsTestTemporaryDirectory {
    <#
    .SYNOPSIS
    Points this worker process's temporary directory (TEMP, TMP, TMPDIR) at the run's own, when the request names one.
    .PARAMETER Request
    Run request (request.json read as a hashtable).
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Request)
    if(!$Request.Contains('TempDirectory') -or [string]::IsNullOrWhiteSpace([string]$Request['TempDirectory'])){return}
    $directory=[string]$Request['TempDirectory']
    [void][IO.Directory]::CreateDirectory($directory)
    $env:TEMP=$directory;$env:TMP=$directory;$env:TMPDIR=$directory
}

function Measure-QuietScriptsTestCount {
    <#
    .SYNOPSIS
    Discovers the tests a run configuration selects, without running them, and returns their count.
    .DESCRIPTION
    Runs Pester's discovery alone (Run.SkipRun), quiet and without coverage or result file, with the same paths and
    filters; a test counts when its filters select it, a skipped one included.
    .PARAMETER Configuration
    Pester configuration of the run, as a hashtable.
    .PARAMETER Scope
    Module whose session state runs the test files, as for the run itself.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Configuration,[Parameter(Mandatory)][psmoduleinfo]$Scope)
    $discovery=New-PesterConfiguration -Hashtable $Configuration
    $discovery.Run.SkipRun=$true;$discovery.Run.PassThru=$true;$discovery.Output.Verbosity='None'
    $discovery.CodeCoverage.Enabled=$false;$discovery.TestResult.Enabled=$false
    $result=& $Scope { param($InvokePester,$Configuration) & $InvokePester -Configuration $Configuration } (Get-Command Invoke-Pester) $discovery
    @($result.Tests|Where-Object ShouldRun).Count
}

function Invoke-QuietScriptsTestCountWorker {
    <#
    .SYNOPSIS
    Discovery worker of a parallel run: counts every test the run selects, across all its files, and saves expected.json.
    .DESCRIPTION
    Runs beside the work items, on the processor the run leaves free, with the same environment and Pester. The parallel
    worker publishes the count as the exact expected total once expected.json exists; until then the total adds up the
    items' own announcements. A failure leaves no expected.json, so the total stays partial.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    Set-QuietScriptsTestTemporaryDirectory -Request $request
    $env:QUIETLY_TEST_SEED=[string]$request.Seed
    $env:QUIETLY_SCRIPTS_ROOT=$request.ScriptsRoot
    $env:QUIETLY_WORKSPACE_ROOT=$request.WorkspaceRoot
    Import-Module $request.PesterModulePath -Force -Global -DisableNameChecking -ErrorAction Stop
    $count=Measure-QuietScriptsTestCount -Configuration $request.Configuration -Scope (New-Module -Name QuietScriptsTestScope -ScriptBlock {})
    Write-WorkspaceJson ([IO.Path]::Combine($request.RunDirectory,'expected.json')) ([ordered]@{Count=$count})
}

function Invoke-QuietScriptsParallelTestWorker {
    <#
    .SYNOPSIS
    Worker body of a parallel run: runs each planned file in its own worker process, longest first, then merges their results.
    .DESCRIPTION
    Earlier runs beside this one record per-file durations (durations.json) that order the files. Prints one progress
    line per finished file and keeps status.json current, then saves the merged report, JUnit, durations, status and
    summary in the run directory. Each file's own logs stay under shards/.
    A coverage run starts one worker per group of files instead (Get-QuietScriptsCoverageGroups), merges the commands
    each group executed and applies the threshold to the whole; it prints the coverage and records no duration, since a
    group times its files together. It deals one group per worker, and at least eight with a coverage plan, so that a
    later run reuses the groups that no change reaches.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $PSStyle.OutputRendering='PlainText'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $runDirectory=$request.RunDirectory
    $statusPath=[IO.Path]::Combine($runDirectory,'status.json');$summaryPath=[IO.Path]::Combine($runDirectory,'summary.json')
    $status=New-QuietScriptsTestStatus -WorkspaceRoot $request.WorkspaceRoot -Plan $request.Plan -ProcessId $PID
    Write-WorkspaceJson $statusPath $status
    # Set before any step can fail: the cleanup below reads it, and strict mode refuses an unset variable.
    $discovery=@{}
    try{
        # Inherited by every file's worker process.
        Set-QuietScriptsTestTemporaryDirectory -Request $request
        $plan=$request.Plan
        $files=[string[]]@($plan.Files)
        $sizes=@{};foreach($file in $files){$sizes[$file]=[IO.FileInfo]::new($file).Length}
        $history=Read-QuietScriptsTestDurations -ReportRoot ([IO.Path]::GetDirectoryName($runDirectory))
        $measured=$null -ne $request.CoverageTarget
        if($measured){
            # A run with a coverage plan deals at least eight groups, whatever its workers: the next run then measures
            # again only the groups that a change reaches. Each process pays the fixed cost of a coverage once more:
            # 66 s on Ubuntu, 91 s on Windows and 98 s on Alpine in hosted run 52214614579, whose three workers ran
            # three groups. Eight groups there would add about two to three minutes to a run that reuses nothing:
            # an estimate, no run measured it yet.
            $count=if($request['CoveragePlan']){[Math]::Max(8,$request.Workers)}else{$request.Workers}
            $items=Get-QuietScriptsCoverageGroups -Files $files -TestsRoot $plan.TestsRoot -Durations $history -Sizes $sizes -Workers $count
        }else{
            $bodies=@{};foreach($file in $files){$bodies[$file]=Get-QuietScriptsTestLines -Path $file}
            # Name and tag filters exclude tests by themselves, which would hide a part's missing tests: such runs keep files whole.
            $filtered=@(@($plan.FullNameFilter)+@($plan.Tag)+@($plan.ExcludeTag)|Where-Object {![string]::IsNullOrWhiteSpace($_)}).Count -gt 0
            $items=Get-QuietScriptsTestShardPlan -Files $files -TestsRoot $plan.TestsRoot -Durations $history -Sizes $sizes -TestLines $bodies -Workers $request.Workers -NoSplit:$filtered
        }
        Write-Host ("Seed: $($request.Seed) (replay with -Seed $($request.Seed))")
        Write-Host ("Parallel: {0} test file(s) as {1} {2} on {3} worker process(es), longest first" -f $files.Count,$items.Count,$(if($measured){'coverage group(s)'}else{'work item(s)'}),$request.Workers)
        $tally=@{Passed=0;Failed=0;Skipped=0;Finished=0}
        # Live state of each started item, by directory: the tests it reported so far and the count it announced.
        $live=@{}
        # One discovery of every file runs beside the items and gives the exact total early; the items' own
        # announcements stand in until it ends, and for good when it fails.
        # The clock covers the discovery's whole wall time, its process start included, until the run reads its count.
        $discovery=@{Count=$null;Path=[IO.Path]::Combine($runDirectory,'expected.json');Clock=[Diagnostics.Stopwatch]::StartNew()}
        Write-Host '[info] Computing # tests...'
        $discovery.Process=Start-QuietScriptsWorkerProcess -ModulePath ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestWorkers.psm1')) -WorkerFunction 'Invoke-QuietScriptsTestCountWorker' -RequestPath $RequestPath -StandardOutput ([IO.Path]::Combine($runDirectory,'discovery.stdout.log')) -StandardError ([IO.Path]::Combine($runDirectory,'discovery.stderr.log'))
        $publish={
            if($null -eq $discovery.Count -and [IO.File]::Exists($discovery.Path)){
                $discovery.Count=[int](Get-Content -LiteralPath $discovery.Path -Raw -Encoding utf8|ConvertFrom-Json).Count
                Write-Host ('[info] Found {0} tests ({1:0.0} s)' -f $discovery.Count,$discovery.Clock.Elapsed.TotalSeconds)
            }
            $passed=$tally.Passed;$failed=$tally.Failed;$skipped=$tally.Skipped;$expected=0;$known=$live.Count -eq $items.Count
            # A saved report has no inconclusive count: every item's live count stands for it, finished or not.
            $inconclusive=0
            foreach($state in $live.Values){
                $inconclusive+=$state.Inconclusive
                if(!$state.Finished){$passed+=$state.Passed;$failed+=$state.Failed;$skipped+=$state.Skipped}
                if($null -eq $state.Expected){$known=$false}else{$expected+=$state.Expected}
            }
            if($null -ne $discovery.Count){$expected=$discovery.Count;$known=$true}
            $status.Passed=$passed;$status.Failed=$failed;$status.Expected=$expected;$status.ExpectedPartial=!$known
            $status.Counters=[ordered]@{Passed=$passed;Failed=$failed;Skipped=$skipped;Inconclusive=$inconclusive;Items=('{0}/{1}' -f $tally.Finished,$items.Count)}
            $status.Case=('{0}/{1}{2} test(s) run; {3}/{4} work item(s) finished' -f ($passed+$failed+$skipped),$expected,$(if(!$known){'+'}),$tally.Finished,$items.Count)
            Write-WorkspaceJson $statusPath $status
        }
        # Every poll publishes the status, at most every 100 ms: a small atomic write.
        $tick={param([object[]]$Running)
            foreach($shard in $Running){
                if(!$live.ContainsKey($shard.Directory)){
                    $label=if($measured){'G{0}' -f ($shard.Index+1)}else{(ConvertTo-QuietScriptsTestKey -Path $shard.Item.File -TestsRoot $plan.TestsRoot)+$(if($shard.Item.Parts -gt 1){' {0}/{1}' -f $shard.Item.Part,$shard.Item.Parts})}
                    $live[$shard.Directory]=New-QuietScriptsTestLiveShard -Path ([IO.Path]::Combine($shard.Directory,'output.log')) -Label $label
                }
                foreach($line in @(Read-QuietScriptsTestLiveShard -State $live[$shard.Directory])){Write-Host $line}
            }
            & $publish
        }
        $progress={param($shard,$done,$total)
            $report=$shard.Report
            $name=(ConvertTo-QuietScriptsTestKey -Path $shard.File -TestsRoot $plan.TestsRoot)+$(if($shard.Item.Parts -gt 1){' part {0}/{1}' -f $shard.Item.Part,$shard.Item.Parts})+$(if($measured){' and {0} more file(s)' -f (@($shard.Item.Files).Count-1)})
            $line=if($report -is [Collections.IDictionary]){
                $tally.Passed+=[int]$report.Passed;$tally.Failed+=[int]$report.Failed;$tally.Skipped+=[int]$report.Skipped
                # The marks of the live lines: U+2713 passed, U+2717 failed, U+221E skipped.
                ('{0} {1}: {2} '+[char]0x2713+', {3} '+[char]0x2717+', {4} '+[char]0x221E) -f $report.State,$name,$report.Passed,$report.Failed,$report.Skipped
            }else{
                $tally.Failed++
                'Crash {0}: {1}' -f $name,$shard.Error
            }
            Write-Host ('[{0}/{1}] {2} ({3:0.0} s)' -f $done,$total,$line,$shard.Seconds)
            # The saved report replaces the item's live counts: it also counts failed blocks and containers.
            # OnTick has read every collected item before.
            $live[$shard.Directory].Finished=$true
            $tally.Finished=$done
            & $publish
        }
        # With the engine, each item's process is a launcher that runs the item's worker through Invoke-Quietly.
        # The launcher is a function of ScriptsTestEngine.psm1; without the engine the item's worker is the one of this library.
        $direct=[string]::IsNullOrWhiteSpace([string]$request['EngineManifest'])
        $shards=Invoke-QuietScriptsTestShards -Request $request -Items $items -ThrottleLimit $request.Workers -ModulePath ([IO.Path]::Combine($PSScriptRoot,$(if($direct){'ScriptsTestWorkers.psm1'}else{'ScriptsTestEngine.psm1'}))) -WorkerFunction $(if($direct){'Invoke-QuietScriptsTestWorker'}else{'Invoke-QuietScriptsTestQuietLauncher'}) -OnShard $progress -OnTick $tick
        $report=if($measured){Merge-QuietScriptsCoverageGroupReports -Plan $plan -Seed ([int]$request.Seed) -Groups $items -Shards $shards -CoverageTarget ([double]$request.CoverageTarget) -CoveragePlan $request['CoveragePlan']}
        else{Merge-QuietScriptsTestShardReports -Plan $plan -Seed ([int]$request.Seed) -Shards $shards}
        Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'report.json')) $report
        $byFile=@{};foreach($shard in $shards){if(!$byFile.ContainsKey($shard.File)){$byFile[$shard.File]=[Collections.Generic.List[object]]::new()};$byFile[$shard.File].Add($shard)}
        # Every planned file ran as at least one work item; a coverage group is listed under its first file, and its other files read nothing.
        # A file without an item of its own reads no entry, and Sort-Object drops the null it pipes.
        $junit=Merge-QuietScriptsJUnitDocuments -Shards @(foreach($file in $files){$byFile[$file]|Sort-Object {$_.Item.Part}})
        $junit.Save([string]$request.Configuration.TestResult.OutputPath)
        # A file's recorded duration is the worker time of all its parts, so the next run plans from the whole file.
        # A coverage group times its files together: it records none.
        if(!$measured){
            $durations=[Collections.Generic.List[object]]::new()
            # Measure-Object outputs nothing for a file without an item, so the sum is taken here; a loop over its absent entry runs no pass.
            foreach($file in $files){
                $seconds=0.0;foreach($shard in $byFile[$file]){$seconds+=[double]$shard.Seconds}
                $durations.Add([ordered]@{Path=(ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $plan.TestsRoot);Seconds=[Math]::Round($seconds,3)})
            }
            Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'durations.json')) ([ordered]@{Files=$durations.ToArray()})
        }
        Write-QuietScriptsTestFailures -Report $report -RunDirectory $runDirectory
        # Last and on one line: the monitor forwards only the latest lines of a burst.
        if($measured){Write-Host (Format-QuietScriptsCoverageSummary -Coverage $report['Coverage'])}
        $status=Update-QuietScriptsTestStatus -Status $status -Report $report
    }catch{
        Write-Host ('Worker error: '+$_.Exception.Message)
        $status=Update-QuietScriptsTestStatus -Status $status -ErrorMessage $_.Exception.Message
    }finally{
        # A discovery slower than the run itself has nothing left to tell. A run that fails before the discovery
        # starts has none: strict mode refuses a read of an absent key.
        $process=$discovery['Process']
        if($process -and !$process.HasExited){$process.Kill($true)}
    }
    Write-WorkspaceJson $statusPath $status
    Write-WorkspaceJson $summaryPath @{State=$status}
}

Export-ModuleMember -Function Invoke-QuietScriptsTestWorker,Measure-QuietScriptsTestCount,Invoke-QuietScriptsTestCountWorker,Invoke-QuietScriptsParallelTestWorker
