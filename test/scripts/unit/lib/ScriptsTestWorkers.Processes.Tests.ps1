#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    # First: importing the library under test from a copy (-ScriptsRoot) unloads the runner's own, and with it the functions
    # that this file imported.
    $script:pesterPath = & (Import-QuietTestLibrary -Name 'RunToolCache') { param($root) (Initialize-QuietTestTools -WorkspaceRoot $root -Tool pester -Offline).PesterModulePath } (Get-QuietTestWorkspaceRoot)
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestWorkers'
    $script:libraryPath = $runnerModule.Path
}

Describe 'Measure-QuietScriptsTestCount' {
    It 'counts with the real Pester the tests its filters select, a skipped one included, without running any' {
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'Count.Tests.ps1')) -Text "Describe 'd' { It 'keep one' { throw 'ran' }; It 'keep two' -Skip { }; It 'drop' { } }`n"
        $runner = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'count.ps1')) -Text (@(
                'param($Pester, $Library, $Path)'
                'Import-Module $Pester -Force -Global'
                'Import-Module $Library -DisableNameChecking'
                "Measure-QuietScriptsTestCount -Configuration @{ Run = @{ Path = @(`$Path) }; Filter = @{ FullName = @('*keep*') }; Output = @{ Verbosity = 'Detailed' } } -Scope (New-Module -ScriptBlock {})"
            ) -join "`n")
        $pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $output = @(& $pwsh -NoProfile -NonInteractive -File $runner (Get-Module Pester).Path $libraryPath $path 2>&1)
        $output | Should -Be @('2') -Because 'discovery prints nothing and runs no test'
    }
}

Describe 'Invoke-QuietScriptsTestCountWorker' {
    It 'counts with the real Pester every test the run selects and saves expected.json, running none' {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $first = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'tests', 'A.Tests.ps1')) -Text "Describe 'a' { It 'one' { throw 'ran' }; It 'case <n>' -ForEach @(@{ n = 1 }, @{ n = 2 }) { } }`n"
        $second = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'tests', 'B.Tests.ps1')) -Text "Describe 'b' { It 'sees the run' { }; It 'skipped' -Skip { } }`n"
        $run = [IO.Path]::Combine($root, 'run')
        $null = [IO.Directory]::CreateDirectory($run)
        $request = [ordered]@{ WorkspaceRoot = $root; ScriptsRoot = $root; RunDirectory = $run; TempDirectory = [IO.Path]::Combine($run, 'tmp'); Seed = 5; PesterModulePath = (Get-Module Pester).Path; Configuration = @{ Run = @{ Path = @($first, $second) }; Output = @{ Verbosity = 'Detailed' } } }
        $requestPath = [IO.Path]::Combine($run, 'request.json')
        [IO.File]::WriteAllText($requestPath, ($request | ConvertTo-Json -Depth 8))
        $command = "Import-Module '$($libraryPath.Replace("'", "''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietScriptsTestCountWorker -RequestPath '$($requestPath.Replace("'", "''"))'"
        $pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $output = @(& $pwsh -NoProfile -NonInteractive -Command $command 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
        $output | Should -BeNullOrEmpty -Because 'discovery prints nothing and runs no test'
        (Get-Content -LiteralPath ([IO.Path]::Combine($run, 'expected.json')) -Raw | ConvertFrom-Json).Count | Should -Be 5
        [IO.Directory]::Exists($request.TempDirectory) | Should -BeTrue -Because 'the discovery uses the run temporary directory'
    }
}

Describe 'Worker request errors' {
    It 'stops at once when the request cannot be read (<Worker>)' -ForEach @(
        @{ Worker = 'Invoke-QuietScriptsTestWorker' }
        @{ Worker = 'Invoke-QuietScriptsParallelTestWorker' }
        @{ Worker = 'Invoke-QuietScriptsTestCountWorker' }
    ) {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($directory)
        $pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $missing = [IO.Path]::Combine($directory, 'missing', 'request.json')
        $command = "Set-Location -LiteralPath '$($directory.Replace("'", "''"))'; [Environment]::CurrentDirectory = '$($directory.Replace("'", "''"))'; Import-Module '$($libraryPath.Replace("'", "''"))' -DisableNameChecking -ErrorAction Stop; $Worker -RequestPath '$($missing.Replace("'", "''"))'"
        $output = & $pwsh -NoProfile -NonInteractive -Command $command 2>&1 | Out-String
        # The host wraps the error at its width, wherever that falls in the path: compare without the white space.
        ($output -replace '\s+', '') | Should -Match 'missing.request\.json'
        @(Get-ChildItem -LiteralPath $directory -Force) | Should -BeNullOrEmpty -Because 'nothing is written once the request is unreadable'
    }
}

Describe 'Invoke-QuietScriptsTestWorker' {
    BeforeAll {
        # The worker imports Pester globally, so it runs in its own process, as under the supervisor.
        $script:pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        # CoverageCommands makes the worker a coverage group: it measures the fixture library and saves its commands.
        function Invoke-RunnerWorker([string]$TestSource, [string]$PesterModulePath = $script:pesterPath, [switch]$NoTestResult, [string]$WorkingDirectory = $TestDrive, [switch]$CoverageCommands) {
            $fixture = New-QuietTestRunnerFixture -Root $TestDrive
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'unit', 'A.Tests.ps1')) -Text $TestSource
            $plan = & $script:runnerModule { param($tests) Get-QuietScriptsTestPlan -TestsRoot $tests -Kind Unit } $fixture.Tests
            $null = [IO.Directory]::CreateDirectory($fixture.Run)
            $targets = if ($CoverageCommands) { [pscustomobject]@{ Paths = @([IO.Path]::Combine($fixture.Scripts, 'lib', 'Target.psm1')); Threshold = 100 } }
            $configuration = & $script:runnerModule { param($plan, $run, $targets) New-QuietScriptsPesterConfiguration -Plan $plan -RunDirectory $run -CoverageTargets $targets } $plan $fixture.Run $targets
            if ($NoTestResult) { $configuration.TestResult.Enabled = $false }
            $request = [ordered]@{ WorkspaceRoot = $fixture.Root; ScriptsRoot = $fixture.Scripts; RunDirectory = $fixture.Run; Seed = 4242; PesterModulePath = $PesterModulePath; Plan = $plan; CoverageTarget = $null; CoverageCommands = [bool]$CoverageCommands; Configuration = $configuration }
            $requestPath = [IO.Path]::Combine($fixture.Run, 'request.json')
            [IO.File]::WriteAllText($requestPath, ($request | ConvertTo-Json -Depth 12))
            $command = "Set-Location -LiteralPath '$($WorkingDirectory.Replace("'", "''"))'; [Environment]::CurrentDirectory = '$($WorkingDirectory.Replace("'", "''"))'; Import-Module '$($script:libraryPath.Replace("'", "''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietScriptsTestWorker -RequestPath '$($requestPath.Replace("'", "''"))'"
            $output = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1 | Out-String
            [pscustomobject]@{
                Output = $output; Run = $fixture.Run
                Status = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'status.json')) -Raw | ConvertFrom-Json
                Summary = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'summary.json')) -Raw | ConvertFrom-Json
            }
        }
    }

    It 'runs the planned files with the pinned Pester and saves report, JUnit, status and summary' {
        $run = Invoke-RunnerWorker "Describe 'a' { It 'sees the seed and scripts root' { `$env:QUIETLY_TEST_SEED | Should -BeExactly '4242'; `$env:QUIETLY_SCRIPTS_ROOT | Should -Not -BeNullOrEmpty } }`n"
        $run.Status.State | Should -BeExactly 'Success'
        $run.Status.Passed | Should -Be 1
        $run.Summary.State.State | Should -BeExactly 'Success'
        (Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'report.json')) -Raw | ConvertFrom-Json).Passed | Should -Be 1
        Test-Path -LiteralPath ([IO.Path]::Combine($run.Run, 'results.junit.xml')) | Should -Be $true
        $run.Output | Should -Match 'Seed: 4242 \(replay with -Seed 4242\)'
        $run.Output | Should -Not -Match 'Failed test details'
        Test-Path -LiteralPath ([IO.Path]::Combine($run.Run, 'coverage.commands.json')) | Should -BeFalse -Because 'only a coverage group saves its commands'
    }

    It 'saves the commands a coverage group executed and missed, without a threshold of its own' {
        $run = Invoke-RunnerWorker "Describe 'a' { It 'runs nothing of the library' { 1 | Should -Be 1 } }`n" -CoverageCommands
        $run.Status.State | Should -BeExactly 'Success' -Because 'the threshold applies to the merged groups only'
        $commands = Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'coverage.commands.json')) -Raw | ConvertFrom-Json
        @($commands.Executed).Count | Should -Be 0
        @($commands.Missed) | Should -BeLike ([IO.Path]::Combine('lib', 'Target.psm1') + ':1:*')
        (Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'report.json')) -Raw | ConvertFrom-Json).Coverage | Should -BeNullOrEmpty
    }

    It 'prints structured details of each failure' {
        $run = Invoke-RunnerWorker "Describe 'a' { It 'breaks' { 1 | Should -Be 2 } }`n"
        $run.Status.State | Should -BeExactly 'Failed'
        $run.Status.Failed | Should -Be 1
        $run.Output | Should -Match 'Failed test details \(1 failure\(s\)\):'
        $run.Output | Should -Match '\[FAILED\] a\.breaks'
        $run.Output | Should -Match '  File: .*A\.Tests\.ps1'
        $run.Output | Should -Match '  Message: Expected 2, but got 1\.'
        $run.Output | Should -Not -Match '  Stack trace:' -Because 'the console keeps the message; the trace stays in failures.log'
        [IO.File]::ReadAllText([IO.Path]::Combine($run.Run, 'failures.log')) | Should -Match '  Stack trace:'
        [xml](Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'results.junit.xml')) -Raw) | Should -Not -BeNullOrEmpty
    }

    It 'lists the tests a failed BeforeAll failed, the block that holds its error and a failed AfterAll' {
        $run = Invoke-RunnerWorker "Describe 'setup' {`n    BeforeAll { throw 'setup boom' }`n    It 'first' { }`n    It 'second' { }`n}`nDescribe 'teardown' {`n    AfterAll { throw 'teardown boom' }`n    It 'passes' { }`n}`n"
        $run.Status.State | Should -BeExactly 'Failed'
        $report = Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'report.json')) -Raw | ConvertFrom-Json
        $report.Failed | Should -Be 4 -Because 'two tests and two blocks failed'
        @($report.Failures | ForEach-Object { $_.Name + ': ' + $_.Message }) | Should -Be @(
            'setup.first: Failed without an error record of its own: a BeforeAll of its block failed'
            'setup.second: Failed without an error record of its own: a BeforeAll of its block failed'
            'setup: RuntimeException: setup boom'
            'teardown: RuntimeException: teardown boom'
        )
        @($report.Failures | ForEach-Object { [IO.Path]::GetFileName($_.File) } | Sort-Object -Unique) | Should -Be @('A.Tests.ps1')
        $run.Output | Should -Match 'Failed test details \(4 failure\(s\)\):'
    }

    It 'records a crash when the requested Pester is not the pinned version' {
        $fake = [IO.Path]::Combine($TestDrive, 'fake-pester', 'Pester')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fake, 'Pester.psd1')) -Text "@{ ModuleVersion = '5.0.0'; RootModule = 'Pester.psm1'; FunctionsToExport = @() }`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fake, 'Pester.psm1')) -Text "`n"
        $run = Invoke-RunnerWorker "Describe 'a' { It 'p' { } }`n" -PesterModulePath ([IO.Path]::Combine($fake, 'Pester.psd1'))
        $run.Status.State | Should -BeExactly 'Crash'
        $run.Status.Error | Should -BeExactly 'ScriptsTestPesterVersionMismatch'
        $run.Summary.State.State | Should -BeExactly 'Crash'
        $run.Output | Should -Match 'Worker error: ScriptsTestPesterVersionMismatch'
        Test-Path -LiteralPath ([IO.Path]::Combine($run.Run, 'report.json')) | Should -Be $false
    }

    It 'writes no JUnit report when the configuration disables it' {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($directory)
        $run = Invoke-RunnerWorker "Describe 'a' { It 'p' { } }`n" -NoTestResult -WorkingDirectory $directory
        $run.Status.State | Should -BeExactly 'Success'
        Test-Path -LiteralPath ([IO.Path]::Combine($run.Run, 'results.junit.xml')) | Should -Be $false
        @(Get-ChildItem -LiteralPath $directory -Force) | Should -BeNullOrEmpty -Because 'no report is written relative to the working directory'
    }

    It 'saves a readable JUnit report of a failure whose message holds control characters' {
        $run = Invoke-RunnerWorker "Describe 'a' { It 'breaks' { throw ('colored ' + [char]27 + '[31m text ' + [char]1) } }`n"
        $run.Status.State | Should -BeExactly 'Failed'
        $run.Status.Failed | Should -Be 1
        $junit = [xml](Get-Content -LiteralPath ([IO.Path]::Combine($run.Run, 'results.junit.xml')) -Raw)
        $junit.DocumentElement.failures | Should -Be '1'
    }
}
