#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestWorkers'
    $script:libraryPath = $runnerModule.Path
    $script:enginePath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($runnerModule.Path), 'ScriptsTestEngine.psm1')
    $script:symbols = Get-QuietTestRunnerSymbols
    # The doubles of the report builders return this report.
    $script:report = { param([string]$State = 'Success', [int]$Passed = 2, [int]$Failed = 0) [ordered]@{ State = $State; Passed = $Passed; Failed = $Failed; Skipped = 0; Failures = @(if ($Failed) { @{ Name = 'a.broken'; File = 'A.Tests.ps1'; Message = 'boom'; StackTrace = '' } }) } }
}

# The workers run here in this process, over doubles. Their child-process tests are in the Processes,
# ParallelProcess and ParallelCoverage files, which psmutant.config.json lists after this one: a mutant
# runs the test files of its module in that order until a test fails, so most mutants die in seconds.
Describe 'Set-QuietScriptsTestTemporaryDirectory' {
    BeforeEach { $script:saved = @{ TEMP = $env:TEMP; TMP = $env:TMP; TMPDIR = $env:TMPDIR } }
    AfterEach { $env:TEMP = $saved.TEMP; $env:TMP = $saved.TMP; $env:TMPDIR = $saved.TMPDIR }

    It 'points TEMP, TMP and TMPDIR at the requested directory and creates it' {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'tmp')
        & $runnerModule { param($directory) Set-QuietScriptsTestTemporaryDirectory -Request @{ TempDirectory = $directory } } $directory
        $env:TEMP, $env:TMP, $env:TMPDIR | Should -Be @($directory, $directory, $directory)
        [IO.Directory]::Exists($directory) | Should -BeTrue
    }

    It 'changes nothing when the request names no directory (<Case>)' -ForEach @(
        @{ Case = 'absent'; Request = @{} }
        @{ Case = 'null'; Request = @{ TempDirectory = $null } }
        @{ Case = 'blank'; Request = @{ TempDirectory = '   ' } }
    ) {
        & $runnerModule { param($request) Set-QuietScriptsTestTemporaryDirectory -Request $request } $Request
        $env:TEMP, $env:TMP, $env:TMPDIR | Should -Be @($saved.TEMP, $saved.TMP, $saved.TMPDIR)
    }
}

Describe 'Measure-QuietScriptsTestCount' {
    It 'discovers only, quietly and without coverage or result file, and counts the tests its filters select' {
        $script:discovery = $null
        $doubles = @{ 'Get-Command' = { param($Name) { param($Configuration) $script:discovery = $Configuration; [pscustomobject]@{ Tests = @([pscustomobject]@{ ShouldRun = $true }, [pscustomobject]@{ ShouldRun = $false }, [pscustomobject]@{ ShouldRun = $true }) } } } }
        $configuration = @{ Run = @{ Path = @('x.Tests.ps1') }; Filter = @{ FullName = @('*keep*') }; CodeCoverage = @{ Enabled = $true }; TestResult = @{ Enabled = $true }; Output = @{ Verbosity = 'Detailed' } }
        $scope = New-Module -Name QuietMeasureScope -ScriptBlock {}
        $count = Use-QuietTestFunctionDouble -Module $runnerModule -Doubles $doubles -Action { Measure-QuietScriptsTestCount -Configuration $configuration -Scope $scope }
        $count | Should -Be 2
        $discovery.Run.SkipRun.Value | Should -BeTrue
        $discovery.Run.PassThru.Value | Should -BeTrue
        $discovery.Output.Verbosity.Value | Should -BeExactly 'None'
        $discovery.CodeCoverage.Enabled.Value | Should -BeFalse
        $discovery.TestResult.Enabled.Value | Should -BeFalse
        @($discovery.Run.Path.Value) | Should -Be @('x.Tests.ps1')
        @($discovery.Filter.FullName.Value) | Should -Be @('*keep*')
        $configuration.CodeCoverage.Enabled | Should -BeTrue -Because 'the run keeps its own configuration'
    }
}

Describe 'Invoke-QuietScriptsTestWorker in process' {
    BeforeEach {
        $script:pesterVersion = '6.3.0'
        $script:junitPath = $null; $script:junitExports = 0
        $script:pesterSeen = $null
        $script:reportCommands = 'unset'
        $script:single = @{
            'Import-Module' = { param($Name, [switch]$Force, [switch]$Global, [switch]$DisableNameChecking) $script:importedPester = $Name }
            'Get-Module' = { param($Name, [switch]$All) [pscustomobject]@{ Version = [version]$script:pesterVersion } }
            'Get-Command' = { param($Name) { param($Configuration) $script:pesterSeen = $Configuration; [pscustomobject]@{ Result = 'Passed' } } }
            'Protect-QuietScriptsTestResult' = { param($Result) $Result }
            'Export-JUnitReport' = { param($Result, $Path) $script:junitPath = $Path; $script:junitExports++ }
            'ConvertTo-QuietScriptsCoverageCommands' = { param($Result, $ScriptsRoot) [ordered]@{ Executed = @('lib/Target.psm1:1'); Missed = @() } }
            'ConvertTo-QuietScriptsTestReport' = { param($Result, $Plan, $Seed, $CoverageTarget, $CoverageCommands) $script:reportCommands = $CoverageCommands; $script:reportTarget = $CoverageTarget; & $script:report 'Failed' 1 1 }
        }
    }

    It 'runs the pinned Pester, exports JUnit and the group commands, and saves report, status and summary' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestWorker' @{ CoverageCommands = $true } $single
        $script:importedPester | Should -BeExactly 'fixture/Pester.psd1'
        $script:pesterSeen.TestResult.Enabled.Value | Should -BeFalse -Because 'the worker writes the JUnit report itself'
        $script:junitPath | Should -BeExactly ([IO.Path]::Combine($run.Run, 'results.junit.xml'))
        $run.Commands.Executed | Should -Be @('lib/Target.psm1:1')
        $run.Report.Failed | Should -Be 1
        $run.Status.State | Should -BeExactly 'Failed'
        $run.Summary.State.State | Should -BeExactly 'Failed'
        $run.Lines | Should -Contain 'Seed: 77 (replay with -Seed 77)'
        $run.Lines | Should -Contain '[FAILED] a.broken'
        @($run.Lines | Where-Object { $_ -like 'Tests expected:*' }).Count | Should -Be 0 -Because 'only a work item of a parallel run announces its count'
        $script:reportCommands | Should -BeNullOrEmpty -Because 'a group without a target of its own leaves the percentage to the merged run'
    }

    It 'computes the percentage of a measured single process from its command lists' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestWorker' @{ CoverageTarget = 100 } $single
        @($script:reportCommands.Executed) | Should -Be @('lib/Target.psm1:1')
        $script:reportTarget | Should -Be 100 -Because 'the report measures against the target the request names'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'announces the count of a work item before running its tests' {
        $single['Measure-QuietScriptsTestCount'] = { param($Configuration, $Scope) $script:measuredScope = $Scope; $script:pesterSeen | Should -BeNullOrEmpty -Because 'the count comes first'; 7 }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestWorker' @{ Announce = $true } $single
        $run.Lines | Should -Contain 'Tests expected: 7'
        $script:measuredScope.Name | Should -BeExactly 'QuietScriptsTestScope' -Because 'discovery runs the test files where the run does'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'writes no JUnit report or commands when neither is requested' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestWorker' @{ Configuration = @{ Run = @{ Path = @('x') }; TestResult = @{ Enabled = $false } } } $single
        $script:junitExports | Should -Be 0
        $run.Commands | Should -BeNullOrEmpty
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'records a crash when another Pester is loaded' {
        $script:pesterVersion = '5.7.1'
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestWorker' @{} $single
        $run.Status.State | Should -BeExactly 'Crash'
        $run.Status.Error | Should -BeExactly 'ScriptsTestPesterVersionMismatch'
        $run.Lines | Should -Contain 'Worker error: ScriptsTestPesterVersionMismatch'
        $run.Report | Should -BeNullOrEmpty
    }

    It 'stops at the request it cannot read' {
        Get-QuietTestRunnerRequestError -Module $runnerModule -Root $TestDrive -Worker 'Invoke-QuietScriptsTestWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
    }
}

Describe 'Invoke-QuietScriptsTestCountWorker in process' {
    It 'counts in the run environment with the pinned Pester and saves expected.json' {
        $script:countSeen = $null
        $doubles = @{
            'Import-Module' = { param($Name, [switch]$Force, [switch]$Global, [switch]$DisableNameChecking) $script:importedPester = $Name }
            'Measure-QuietScriptsTestCount' = { param($Configuration, $Scope)
                $script:countSeen = [pscustomobject]@{ Paths = @($Configuration.Run.Path); Scope = $Scope.Name; Seed = $env:QUIETLY_TEST_SEED; Scripts = $env:QUIETLY_SCRIPTS_ROOT; Workspace = $env:QUIETLY_WORKSPACE_ROOT; Temp = $env:TEMP }
                9 }
        }
        $savedTemp = $env:TEMP; $savedTmp = $env:TMP; $savedTmpDir = $env:TMPDIR
        $temporary = [IO.Path]::Combine($TestDrive, 'discovery-' + [guid]::NewGuid().ToString('N'))
        try { $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsTestCountWorker' @{ TempDirectory = $temporary } $doubles }
        finally { $env:TEMP = $savedTemp; $env:TMP = $savedTmp; $env:TMPDIR = $savedTmpDir }
        (Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'expected.json')) -Raw | ConvertFrom-Json).Count | Should -Be 9
        $script:importedPester | Should -BeExactly 'fixture/Pester.psd1'
        $countSeen.Paths | Should -Be @($run.Plan.Files)
        $countSeen.Scope | Should -BeExactly 'QuietScriptsTestScope' -Because 'discovery runs the test files where the run does'
        $countSeen.Seed | Should -BeExactly '77'
        $countSeen.Scripts | Should -Not -BeNullOrEmpty
        $countSeen.Workspace | Should -Not -BeNullOrEmpty
        $countSeen.Temp | Should -BeExactly $temporary
        $run.Lines | Should -BeNullOrEmpty
    }

    It 'stops at the request it cannot read' {
        Get-QuietTestRunnerRequestError -Module $runnerModule -Root $TestDrive -Worker 'Invoke-QuietScriptsTestCountWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
    }
}

Describe 'Invoke-QuietScriptsParallelTestWorker in process' {
    BeforeEach {
        $script:shardRequests = @()
        # The first item's live output, its saved report and every item's worker time.
        $script:firstLog = "Tests expected: 2`nDescribing Live`n  [+] one 5ms`n  [-] two 3ms (2ms|1ms)`n  [?] three 1ms`n"
        $script:firstReport = { & $script:report 'Success' 2 0 }
        $script:shardSeconds = 1.25
        $script:discoveryStart = $null; $script:discoveryKilled = $null
        # The whole-run discovery: by default its process has already exited without a count.
        $script:newDiscovery = { param([bool]$Exited)
            $process = [pscustomobject]@{ HasExited = $Exited }
            $process | Add-Member -MemberType ScriptMethod -Name Kill -Value { param($Tree) $script:discoveryKilled = $Tree }
            $process }
        $script:parallel = @{
            'Read-QuietScriptsTestDurations' = { param($ReportRoot) @{} }
            'Start-QuietScriptsWorkerProcess' = { param($ModulePath, $WorkerFunction, $RequestPath, $StandardOutput, $StandardError)
                $script:discoveryStart = [pscustomobject]@{ ModulePath = $ModulePath; WorkerFunction = $WorkerFunction; RequestPath = $RequestPath; StandardOutput = $StandardOutput; StandardError = $StandardError }
                & $script:newDiscovery $true }
            'Invoke-QuietScriptsTestShards' = { param($Request, $Items, $ThrottleLimit, $ModulePath, $WorkerFunction, $OnShard, $OnTick)
                $script:shardRequests += @([pscustomobject]@{ Items = @($Items); ModulePath = $ModulePath; WorkerFunction = $WorkerFunction })
                $root = [IO.Path]::Combine($TestDrive, 'shards-' + [guid]::NewGuid().ToString('N'))
                $running = @(for ($index = 0; $index -lt $Items.Count; $index++) {
                    $directory = [IO.Path]::Combine($root, [string]$index)
                    # The first item announces its tests and reports them; the second announces later and dies.
                    $log = if ($index -eq 0) { $script:firstLog } else { "Pester v6.3.0`n" }
                    $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'output.log')) -Text $log
                    [pscustomobject]@{ Item = $Items[$index]; Index = $index; Directory = $directory }
                })
                $statusPath = [IO.Path]::Combine($Request.RunDirectory, 'status.json')
                # The first poll sees only the first item, the next one both.
                $null = & $OnTick @($running[0])
                $script:liveFirst = [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json
                $null = & $OnTick $running
                $script:liveStarted = [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json
                if ($running.Count -gt 1) { [IO.File]::AppendAllText([IO.Path]::Combine($running[1].Directory, 'output.log'), "Tests expected: 0`n") }
                $null = & $OnTick $running
                $script:liveAll = [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json
                $shards = @(for ($index = 0; $index -lt $Items.Count; $index++) {
                    $item = $Items[$index]
                    $file = if ($item.Files) { @($item.Files)[0] } else { $item.File }
                    $result = if ($index -eq 0) { & $script:firstReport } else { $null }
                    [pscustomobject]@{ File = $file; Item = $item; Directory = $running[$index].Directory; Report = $result; Error = $(if ($null -eq $result) { 'worker exited with 3' }); Seconds = $script:shardSeconds }
                })
                $done = 0
                foreach ($shard in $shards) {
                    $done++; & $OnShard $shard $done $shards.Count
                    if ($done -eq 1) { $script:liveFinished = [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json }
                    if ($done -eq 2) { $script:liveCrashed = [IO.File]::ReadAllText($statusPath) | ConvertFrom-Json }
                }
                $shards
            }
            'Merge-QuietScriptsTestShardReports' = { param($Plan, $Seed, $Shards) & $script:report 'Failed' 2 1 }
            'Merge-QuietScriptsCoverageGroupReports' = { param($Plan, $Seed, $Groups, $Shards, $CoverageTarget) $merged = & $script:report 'Success' 2 0; $merged['Coverage'] = @{ Percent = 100 }; $merged }
            'Merge-QuietScriptsJUnitDocuments' = { param($Shards) $script:junitShards = @($Shards); [xml]'<testsuites />' }
            'Format-QuietScriptsCoverageSummary' = { param($Coverage) 'Coverage: fixture {0} %' -f $Coverage.Percent }
        }
    }

    It 'reports each finished work item and a crashed one, then saves the merged results and durations' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $script:shardRequests[0].ModulePath | Should -BeExactly $script:libraryPath
        $script:shardRequests[0].WorkerFunction | Should -BeExactly 'Invoke-QuietScriptsTestWorker' -Because 'a run without the engine starts each worker itself'
        $run.Lines | Should -Contain 'Parallel: 2 test file(s) as 2 work item(s) on 2 worker process(es), longest first'
        @($run.Lines | Where-Object { $_ -match '^\[1/2\] Success .*: 2 \u2713, 0 \u2717, 0 \u221e \(1[.,]3 s\)$' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match '^\[2/2\] Crash .*: worker exited with 3' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match ' part \d' }).Count | Should -Be 0 -Because 'a whole file has no part'
        @($run.Lines | Where-Object { $_ -like 'Coverage:*' }).Count | Should -Be 0 -Because 'nothing was measured'
        $run.Lines | Should -Contain 'Seed: 77 (replay with -Seed 77)'
        @($script:junitShards.File) | Should -Be @($run.Plan.Files) -Because 'the merged JUnit keeps the order of the plan'
        $run.Report.State | Should -BeExactly 'Failed'
        $run.Status.State | Should -BeExactly 'Failed'
        @($run.Durations.Files).Count | Should -Be 2
        [IO.File]::Exists([IO.Path]::Combine($run.Run, 'results.junit.xml')) | Should -BeTrue
    }

    It 'runs each work item through the Quietly launcher when the request names an engine' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{ EngineManifest = 'C:/core/Core.psd1' } $parallel
        $script:shardRequests[0].WorkerFunction | Should -BeExactly 'Invoke-QuietScriptsTestQuietLauncher'
        $script:shardRequests[0].ModulePath | Should -BeExactly $script:enginePath -Because 'the launcher is a function of the engine library'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'prints each test of a running item as it ends and keeps the counts and the expected total current' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($run.Lines | Where-Object { $_ -like '*test(s) expected' }).Count | Should -Be 0 -Because 'an item counts silently; only a discovered run total is printed'
        $key = @($run.Lines | Where-Object { $_.EndsWith('][Live > one] 5ms') })
        $key.Count | Should -Be 1
        $label = $key[0].Substring(4, $key[0].IndexOf(']', 4) - 4)
        $label | Should -Not -Match ' \d+/\d+$' -Because 'a whole file is named by its key alone'
        $run.Lines | Should -Contain "[$($symbols.Passed)][$label][Live > one] 5ms"
        $run.Lines | Should -Contain "[$($symbols.Failed)][$label][Live > two] 3ms"
        $liveFirst.Passed, $liveFirst.Failed, $liveFirst.Expected | Should -Be @(1, 1, 2)
        @($liveFirst.Counters.PSObject.Properties.Name) | Should -BeExactly @('Passed', 'Failed', 'Skipped', 'Inconclusive', 'Items') -Because 'the monitor shows these columns'
        @($liveFirst.Counters.PSObject.Properties.Value) | Should -Be @(1, 1, 0, 1, '0/2')
        $liveFirst.ExpectedPartial | Should -BeTrue -Because 'the second item has not started'
        $liveFirst.Case | Should -BeExactly '2/2+ test(s) run; 0/2 work item(s) finished'
        $liveStarted.ExpectedPartial | Should -BeTrue -Because 'the second item started without announcing its count'
        $liveStarted.Case | Should -BeExactly '2/2+ test(s) run; 0/2 work item(s) finished'
        $liveAll.ExpectedPartial | Should -BeFalse -Because 'every item announced its count'
        $liveAll.Case | Should -BeExactly '2/2 test(s) run; 0/2 work item(s) finished'
        $liveFinished.Passed, $liveFinished.Failed | Should -Be @(2, 0) -Because 'a finished item counts its saved report instead of its live results'
        $liveFinished.Case | Should -BeExactly '2/2 test(s) run; 1/2 work item(s) finished'
        @($liveFinished.Counters.PSObject.Properties.Value) | Should -Be @(2, 0, 0, 1, '1/2') -Because 'a finished item keeps its live inconclusive count'
        $run.Status.Expected | Should -Be 2
        $script:discoveryStart.WorkerFunction | Should -BeExactly 'Invoke-QuietScriptsTestCountWorker'
        $script:discoveryStart.ModulePath | Should -BeExactly $script:libraryPath
        $script:discoveryStart.RequestPath | Should -BeExactly ([IO.Path]::Combine($run.Run, 'request.json'))
        $script:discoveryStart.StandardOutput | Should -BeExactly ([IO.Path]::Combine($run.Run, 'discovery.stdout.log'))
        $script:discoveryStart.StandardError | Should -BeExactly ([IO.Path]::Combine($run.Run, 'discovery.stderr.log'))
        $script:discoveryKilled | Should -BeNullOrEmpty -Because 'a discovery that exited is not stopped'
        @($run.Lines | Where-Object { $_ -ceq '[info] Computing # tests...' }).Count | Should -Be 1 -Because 'the discovery is announced once, when it starts'
        @($run.Lines | Where-Object { $_ -like '`[info`] Found*' }).Count | Should -Be 0 -Because 'a discovery without a count finds nothing to print'
    }

    It 'takes the exact total from the discovery of every file once it is saved, then stops a discovery still running' {
        $parallel['Start-QuietScriptsWorkerProcess'] = { param($ModulePath, $WorkerFunction, $RequestPath, $StandardOutput, $StandardError)
            [IO.File]::WriteAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($RequestPath), 'expected.json'), '{"Count":5}')
            & $script:newDiscovery $false }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $found = @($run.Lines | Where-Object { $_ -cmatch '\A\[info\] Found 5 tests \(\d+[.,]\d s\)\z' })
        $found.Count | Should -Be 1 -Because 'the count is announced once, with the time the discovery took'
        $run.Lines.IndexOf('[info] Computing # tests...') | Should -BeLessThan $run.Lines.IndexOf($found[0])
        $liveFirst.Expected, $liveFirst.ExpectedPartial | Should -Be @(5, $false) -Because 'the discovery outranks the items that have not announced yet'
        $liveFirst.Case | Should -BeExactly '2/5 test(s) run; 0/2 work item(s) finished'
        $run.Status.Expected | Should -Be 5
        $script:discoveryKilled | Should -BeTrue -Because 'the run stops the discovery tree it started'
    }

    It 'runs coverage groups, prints the coverage and records no duration' {
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100; CoveragePlan = @{Groups=@()} } $parallel
        $run.Lines | Should -Contain 'Parallel: 2 test file(s) as 2 coverage group(s) on 2 worker process(es), longest first'
        @($run.Lines | Where-Object { $_ -match ' and 0 more file\(s\): 2 \u2713, 0 \u2717, 0 \u221e ' }).Count | Should -Be 1
        $run.Lines | Should -Contain "[$($symbols.Passed)][G1][Live > one] 5ms"
        $run.Lines[-1] | Should -BeExactly 'Coverage: fixture 100 %'
        $run.Durations | Should -BeNullOrEmpty
        $run.Status.State | Should -BeExactly 'Success'
    }

    It 'asks for <Expected> coverage groups with <Count> workers and <Case>' -ForEach @(
        @{ Case = 'a coverage plan, which needs at least eight'; Count = 2; Plan = $true; Expected = 8 }
        @{ Case = 'a coverage plan, one group per worker beyond eight'; Count = 9; Plan = $true; Expected = 9 }
        @{ Case = 'no coverage plan'; Count = 2; Plan = $false; Expected = 2 }
    ) {
        $script:groupWorkers = $null
        $parallel['Get-QuietScriptsCoverageGroups'] = { param($Files, $TestsRoot, $Durations, $Sizes, $Workers)
            $script:groupWorkers = $Workers
            @($Files | ForEach-Object { [pscustomobject]@{ File = $_; Files = @($_); Part = 1; Parts = 1 } }) }
        $request = @{ CoverageTarget = 100; Workers = $Count }
        if ($Plan) { $request['CoveragePlan'] = @{ Groups = @() } }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' $request $parallel
        $script:groupWorkers | Should -Be $Expected
        $run.Lines | Should -Contain "Parallel: 2 test file(s) as 2 coverage group(s) on $Count worker process(es), longest first" -Because 'the groups outnumber the workers, which stay as many'
    }

    It 'plans the items from the sizes and test lines of the files, and splits none under <Name>' -ForEach @(
        @{ Name = 'no filter'; Filter = @{}; NoSplit = $false }
        @{ Name = 'test names'; Filter = @{ FullNameFilter = @('a.first') }; NoSplit = $true }
        @{ Name = 'tags'; Filter = @{ Tag = @('slow') }; NoSplit = $true }
        @{ Name = 'excluded tags'; Filter = @{ ExcludeTag = @('slow') }; NoSplit = $true }
    ) {
        $script:planned = $null
        $parallel['Get-QuietScriptsTestShardPlan'] = { param($Files, $TestsRoot, $Durations, $Sizes, $TestLines, $Workers, [switch]$NoSplit)
            $script:planned = [pscustomobject]@{ Sizes = $Sizes; TestLines = $TestLines; NoSplit = [bool]$NoSplit }
            @($Files | ForEach-Object { [pscustomobject]@{ File = $_; Part = 1; Parts = 1; Seconds = 1 } }) }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel $Filter
        $run.Status.State | Should -BeExactly 'Failed' -Because 'the fixture ends with one failure, not with a crash'
        $script:planned.NoSplit | Should -Be $NoSplit
        foreach ($file in $run.Plan.Files) {
            $script:planned.Sizes[$file] | Should -Be ([IO.FileInfo]::new($file).Length)
            @($script:planned.TestLines[$file]) | Should -Be @(1) -Because 'its only test is on the first line'
        }
    }

    It 'counts the skipped tests of a running item and the failed and skipped tests of a finished one' {
        $script:firstLog = "Tests expected: 2`nDescribing Live`n  [+] one 5ms`n  [-] two 3ms (2ms|1ms)`n  [!] three is skipped`n"
        $script:firstReport = { $saved = & $script:report 'Failed' 3 2; $saved['Skipped'] = 4; $saved }
        $null = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($liveFirst.Counters.PSObject.Properties.Value) | Should -Be @(1, 1, 1, 0, '0/2')
        $liveFirst.Case | Should -BeExactly '3/2+ test(s) run; 0/2 work item(s) finished'
        @($liveFinished.Counters.PSObject.Properties.Value) | Should -Be @(3, 2, 4, 0, '1/2') -Because 'the saved report of a finished item counts its failed and skipped tests'
        $liveFinished.Case | Should -BeExactly '9/2 test(s) run; 1/2 work item(s) finished'
    }

    It 'counts an item whose worker died as one failure in the run status' {
        $null = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $liveCrashed.Passed, $liveCrashed.Failed | Should -Be @(2, 1) -Because 'a dead worker saved no report to count'
        @($liveCrashed.Counters.PSObject.Properties.Value) | Should -Be @(2, 1, 0, 1, '2/2')
        $liveCrashed.Case | Should -BeExactly '3/2 test(s) run; 2/2 work item(s) finished'
    }

    It 'records each file''s duration to the millisecond' {
        $script:shardSeconds = 1.23456
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($run.Durations.Files.Seconds) | Should -Be @(1.235, 1.235)
    }

    It 'sends no entry to the JUnit merge for a file whose coverage group is listed under another' {
        $parallel['Get-QuietScriptsCoverageGroups'] = { param($Files, $TestsRoot, $Durations, $Sizes, $Workers)
            [pscustomobject]@{ File = $Files[0]; Files = $Files; Part = 1; Parts = 1 } }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100 } $parallel
        $script:junitShards.Count | Should -Be 1 -Because 'the second file has no item of its own'
        $script:junitShards[0].File | Should -BeExactly $run.Plan.Files[0]
    }

    It 'names a coverage group after its first file and counts the others' {
        $parallel['Get-QuietScriptsCoverageGroups'] = { param($Files, $TestsRoot, $Durations, $Sizes, $Workers)
            $script:groupSizes = $Sizes
            [pscustomobject]@{ File = $Files[0]; Files = $Files; Part = 1; Parts = 1 }
            [pscustomobject]@{ File = $Files[1]; Files = @($Files[1]); Part = 1; Parts = 1 } }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100 } $parallel
        @($run.Lines | Where-Object { $_ -match '^\[1/2\] Success .* and 1 more file\(s\): 2 ' }).Count | Should -Be 1
        $script:groupSizes.Count | Should -Be 2
    }

    It 'merges the parts of a file in their order and records their summed duration' {
        $parallel['Get-QuietScriptsTestShardPlan'] = { param($Files, $TestsRoot, $Durations, $Sizes, $TestLines, $Workers, [switch]$NoSplit)
            @(2, 1 | ForEach-Object { [pscustomobject]@{ File = $Files[0]; Part = $_; Parts = 2; Seconds = 1 } }) }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($script:junitShards | ForEach-Object { $_.Item.Part }) | Should -Be @(1, 2)
        $run.Durations.Files[0].Seconds | Should -Be 2.5 -Because 'both parts ran for 1.25 s'
    }

    It 'names each part of a split test file' {
        $parallel['Get-QuietScriptsTestShardPlan'] = { param($Files, $TestsRoot, $Durations, $Sizes, $TestLines, $Workers, [switch]$NoSplit)
            @(1, 2 | ForEach-Object { [pscustomobject]@{ File = $Files[0]; Part = $_; Parts = 2; Seconds = 1 } }) }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($run.Lines | Where-Object { $_ -match ' part 1/2: 2 \u2713, 0 \u2717, 0 \u221e ' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match ' part 2/2: worker exited' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match '^\[\u2713\]\[[^\]]+ 1/2\]\[Live > one\] 5ms$' }).Count | Should -Be 1
    }

    It 'records a crash when the shard runner fails' {
        $parallel['Invoke-QuietScriptsTestShards'] = { param($Request, $Items, $ThrottleLimit, $ModulePath, $WorkerFunction, $OnShard, $OnTick) throw 'FixtureShardsFailed' }
        $run = Invoke-QuietTestRunnerWorker -Module $runnerModule -Root $TestDrive 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $run.Status.State | Should -BeExactly 'Crash'
        $run.Lines | Should -Contain 'Worker error: FixtureShardsFailed'
    }

    It 'stops at the request it cannot read' {
        Get-QuietTestRunnerRequestError -Module $runnerModule -Root $TestDrive -Worker 'Invoke-QuietScriptsParallelTestWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
    }
}
