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

Describe 'Invoke-QuietScriptsParallelTestWorker' {
    BeforeAll {
        # The worker runs in a process of its own: see Invoke-QuietTestParallelRunnerProcess.
        $script:worker = @{ Module = $runnerModule; PesterModulePath = $pesterPath; Root = $TestDrive }
        $script:read = { param([string]$Run, [string]$Name) Get-Content -LiteralPath ([IO.Path]::Combine($Run, $Name)) -Raw | ConvertFrom-Json }
        # A: two tests, split in two parts by its recorded 100 s; B: one failure; C: its worker dies (and it is the largest
        # file without a recorded duration, so it starts first); D: reads the run status once another item has finished.
        $sources = [ordered]@{
            'unit/A.Tests.ps1'        = "Describe 'a' {`n    It 'first' { [IO.File]::WriteAllText('<RUN>/../probe-temp', [IO.Path]::GetTempPath()) }`n    It 'second' { 1 | Should -Be 1 }`n}`n"
            'integration/B.Tests.ps1' = "Describe 'b' { It 'breaks' { 1 | Should -Be 2 } }`n"
            'unit/C.Tests.ps1'        = "[Environment]::Exit(3)`n" + ('#' * 4000) + "`n"
            'unit/D.Tests.ps1'        = "Describe 'd' { It 'sees the progress' {`n    `$case = ''`n    for (`$attempt = 0; `$attempt -lt 100 -and `$case -notmatch 'work item'; `$attempt++) {`n        try { `$case = [string](Get-Content -LiteralPath '<RUN>/status.json' -Raw | ConvertFrom-Json).Case } catch { }`n        Start-Sleep -Milliseconds 100`n    }`n    [IO.File]::WriteAllText('<RUN>/../probe-case', `$case)`n} }`n"
        }
        $script:main = Invoke-QuietTestParallelRunnerProcess @worker -Sources $sources -History @{ 'unit/A.Tests.ps1' = 100 }
    }

    It 'splits a long file, runs every item in its own worker and merges report, JUnit, status and summary' {
        $report = & $read $main.Run 'report.json'
        $report.Passed | Should -Be 3
        $report.Failed | Should -BeGreaterOrEqual 2 -Because 'the failure and the worker that died both count'
        @($report.Files | ForEach-Object { [IO.Path]::GetFileName($_) }) | Should -Be @('B.Tests.ps1', 'A.Tests.ps1', 'C.Tests.ps1', 'D.Tests.ps1')
        (& $read $main.Run 'summary.json').State.State | Should -BeExactly (& $read $main.Run 'status.json').State
        $junit = [xml](Get-Content -LiteralPath ([IO.Path]::Combine($main.Run, 'results.junit.xml')) -Raw)
        @($junit.DocumentElement.testsuite | Where-Object { $_.name -like '*A.Tests.ps1' }).Count | Should -Be 2 -Because 'both parts of the split file are kept'
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($main.Run, 'shards')) -Directory).Count | Should -Be 5
        $main.Output | Should -Match 'Parallel: 4 test file\(s\) as 5 work item\(s\) on 2 worker process\(es\), longest first'
        $main.Output | Should -Not -Match 'Worker error|Coverage:' -Because 'a run without coverage reports none and ends normally'
    }

    It 'starts the largest file without a recorded duration first' {
        $first = Get-Content -LiteralPath ([IO.Path]::Combine($main.Run, 'shards', '0000', 'request.json')) -Raw | ConvertFrom-Json
        [IO.Path]::GetFileName(@($first.Plan.Files)[0]) | Should -BeExactly 'C.Tests.ps1'
    }

    It 'prints one line per finished item, its part and its crash, and the failure details' {
        $main.Output | Should -Match 'Seed: 4242 \(replay with -Seed 4242\)'
        $main.Output | Should -Match '\[\d/5\] Failed integration/B\.Tests\.ps1: 0 \u2713, 1 \u2717, 0 \u221e \(\d'
        $main.Output | Should -Match '\[\d/5\] Success unit/A\.Tests\.ps1 part 1/2: 1 \u2713, 0 \u2717, 0 \u221e'
        $main.Output | Should -Match '\[\d/5\] Success unit/A\.Tests\.ps1 part 2/2: 1 \u2713, 0 \u2717, 0 \u221e'
        $main.Output | Should -Match '\[\d/5\] Success unit/D\.Tests\.ps1: 1 \u2713, 0 \u2717, 0 \u221e'
        $main.Output | Should -Match '\[\d/5\] Crash unit/C\.Tests\.ps1: the worker saved no report'
        $main.Output | Should -Match '\[FAILED\] b\.breaks'
    }

    It 'keeps the run status current while items finish' {
        [IO.File]::ReadAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($main.Run), 'probe-case')) | Should -Match '\A\d+/\d+\+? test\(s\) run; [0-4]/5 work item\(s\) finished\z' -Because 'every poll publishes the status, also before the first item finishes'
    }

    It 'records the duration of each whole file once' {
        $durations = @((& $read $main.Run 'durations.json').Files)
        @($durations.Path | Sort-Object) | Should -Be @('integration/B.Tests.ps1', 'unit/A.Tests.ps1', 'unit/C.Tests.ps1', 'unit/D.Tests.ps1')
    }

    It 'gives the workers the run temporary directory' {
        [IO.Path]::TrimEndingDirectorySeparator([IO.File]::ReadAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($main.Run), 'probe-temp'))) | Should -BeExactly $main.Temporary
    }

    It 'splits a long file only when the run filters nothing (<Name>)' -ForEach @(
        @{ Name = 'no filter'; Filter = @{}; Items = 2 }
        @{ Name = 'test names'; Filter = @{ FullNameFilter = @('nothing.matches') }; Items = 1 }
        @{ Name = 'tags'; Filter = @{ Tag = @('nothing') }; Items = 1 }
        @{ Name = 'excluded tags'; Filter = @{ ExcludeTag = @('nothing') }; Items = 1 }
    ) {
        # Two tests on separate lines: without the filter, the recorded 100 s would split the file in two.
        $sources = [ordered]@{ 'unit/A.Tests.ps1' = "Describe 'a' {`n    It 'first' { }`n    It 'second' { }`n}`n" }
        $filtered = Invoke-QuietTestParallelRunnerProcess @worker -Sources $sources -History @{ 'unit/A.Tests.ps1' = 100 } -Filter $Filter
        $filtered.Output | Should -Match "Parallel: 1 test file\(s\) as $Items work item\(s\)"
    }

    It 'records a crash when the work cannot be planned' {
        $sources = [ordered]@{ 'unit/A.Tests.ps1' = "Describe 'a' { It 'p' { } }`n" }
        $broken = Invoke-QuietTestParallelRunnerProcess @worker -Sources $sources -Workers 0
        $broken.Output | Should -Match 'Worker error: .*Workers'
        (& $read $broken.Run 'status.json').State | Should -BeExactly 'Crash'
        (& $read $broken.Run 'summary.json').State.State | Should -BeExactly 'Crash'
        Test-Path -LiteralPath ([IO.Path]::Combine($broken.Run, 'report.json')) | Should -Be $false
    }
}
