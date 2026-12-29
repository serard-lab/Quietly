#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    # First: importing the library under test from a copy (-ScriptsRoot) unloads the runner's own, and with it the functions
    # that this file imported.
    $script:pesterPath = & (Import-QuietTestLibrary -Name 'RunToolCache') { param($root) (Initialize-QuietTestTools -WorkspaceRoot $root -Tool pester -Offline).PesterModulePath } (Get-QuietTestWorkspaceRoot)
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestWorkers'
}

Describe 'Invoke-QuietScriptsParallelTestWorker measuring coverage' {
    BeforeAll {
        # The worker runs in a process of its own: see Invoke-QuietTestParallelRunnerProcess.
        $script:worker = @{ Module = $runnerModule; PesterModulePath = $pesterPath; Root = $TestDrive }
        $script:read = { param([string]$Run, [string]$Name) Get-Content -LiteralPath ([IO.Path]::Combine($Run, $Name)) -Raw | ConvertFrom-Json }
        $call = { param([string]$Function) "Describe '$Function' { It 'calls it' { Import-Module ([IO.Path]::Combine(`$env:QUIETLY_SCRIPTS_ROOT, 'lib', 'Target.psm1')) -Force; $Function | Should -BeGreaterThan 0 } }`n" }
        # A and B weigh the same and lead; C is the smallest and joins the first group, as light and as small as the second.
        $script:measuredSources = [ordered]@{ 'unit/A.Tests.ps1' = (& $call 'Get-One'); 'unit/B.Tests.ps1' = (& $call 'Get-Two'); 'unit/C.Tests.ps1' = "Describe 'c' { It 'p' { } }`n" }
        $script:covered = Invoke-QuietTestParallelRunnerProcess @worker -Sources $measuredSources -CoverageTarget 50
    }

    It 'combines a real earlier group with a fresh process and loses the changed group''s old hits' {
        $inventory = @('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1')
        $cold = Invoke-QuietTestParallelRunnerProcess @worker -Sources $measuredSources -CoverageTarget 50 -CoveragePlan @{ Files = $inventory; Groups = @() }
        $all = & $read $cold.Run 'report.json'
        $all.CoverageGroups.Count | Should -Be 3
        $earlier = @($all.CoverageGroups | Where-Object { 'unit/A.Tests.ps1' -cnotin $_.Files })
        $sources = [ordered]@{}
        foreach ($key in $measuredSources.Keys) { $sources[$key] = $measuredSources[$key] }
        $sources['unit/A.Tests.ps1'] = "Describe 'a' { It 'no longer calls Get-One' { 1 | Should -Be 1 } }"
        $warm = Invoke-QuietTestParallelRunnerProcess @worker -Sources $sources -Filter @{Path=@('unit/A.Tests.ps1')} -CoverageTarget 50 -CoveragePlan @{ Files = $inventory; Groups = $earlier }
        $report = & $read $warm.Run 'report.json'
        $report.ReusedGroups | Should -Be 2
        $report.Passed | Should -Be 1
        $report.Partial | Should -BeTrue
        $report.Coverage.Executed | Should -Be 1
        $report.Coverage.Analyzed | Should -Be 3
        $report.State | Should -BeExactly 'Failed'
    }

    It 'runs one worker per group of files and merges the commands that any group executed' {
        $report = & $read $covered.Run 'report.json'
        $report.State | Should -BeExactly 'Success'
        $report.Passed, $report.Failed | Should -Be @(3, 0)
        @($report.Files | ForEach-Object { [IO.Path]::GetFileName($_) }) | Should -Be @('A.Tests.ps1', 'B.Tests.ps1', 'C.Tests.ps1')
        $report.Coverage.Percent, $report.Coverage.Target, $report.Coverage.Analyzed, $report.Coverage.Executed | Should -Be @(66.67, 50, 3, 2)
        $report.Coverage.Met | Should -BeTrue
        @($report.Coverage.Missed) | Should -BeLike ([IO.Path]::Combine('lib', 'Target.psm1') + ':3:*')
        (& $read $covered.Run 'status.json').State | Should -BeExactly 'Success'
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($covered.Run, 'shards')) -Directory).Count | Should -Be 2
        $junit = [xml](Get-Content -LiteralPath ([IO.Path]::Combine($covered.Run, 'results.junit.xml')) -Raw)
        @($junit.DocumentElement.testsuite).Count | Should -Be 3 -Because 'each file keeps its suite, whatever its group'
    }

    It 'says which files each group ran and what the run covered, and records no duration' {
        $covered.Output | Should -Match 'Parallel: 3 test file\(s\) as 2 coverage group\(s\) on 2 worker process\(es\), longest first'
        $covered.Output | Should -Match '\[\d/2\] Success unit/A\.Tests\.ps1 and 1 more file\(s\): 2 \u2713, 0 \u2717, 0 \u221e'
        $covered.Output | Should -Match '\[\d/2\] Success unit/B\.Tests\.ps1 and 0 more file\(s\): 1 \u2713, 0 \u2717, 0 \u221e'
        $covered.Output | Should -Match 'Coverage: 66\.67 % of 3 command\(s\), target 50 %; missed lib.Target\.psm1:3:'
        Test-Path -LiteralPath ([IO.Path]::Combine($covered.Run, 'durations.json')) | Should -BeFalse -Because 'a group times its files together'
    }

    It 'fails a run whose merged coverage misses the threshold, though every test passed' {
        $missed = Invoke-QuietTestParallelRunnerProcess @worker -Sources $measuredSources -CoverageTarget 90
        $report = & $read $missed.Run 'report.json'
        $report.Passed, $report.Failed | Should -Be @(3, 0)
        $report.Coverage.Met | Should -BeFalse
        $report.State | Should -BeExactly 'Failed'
        (& $read $missed.Run 'status.json').State | Should -BeExactly 'Failed'
    }
}
