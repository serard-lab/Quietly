#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    $script:symbols = @{ Passed = [string][char]0x2713; Failed = [string][char]0x2717; Skipped = [string][char]0x221E; Inconclusive = '?' }
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'Invoke-ScriptsTests'
    $script:libraryPath = $runnerModule.Path
    function New-RunnerFixture {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $tests = [IO.Path]::Combine($root, 'test', 'scripts')
        $scripts = [IO.Path]::Combine($root, 'scripts')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($tests, 'unit', 'A.Tests.ps1')) -Text "Describe 'a' { It 'passes' { 1 | Should -Be 1 } }`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($tests, 'integration', 'B.Tests.ps1')) -Text "Describe 'b' { It 'passes' { 1 | Should -Be 1 } }`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($scripts, 'lib', 'Target.psm1')) -Text "function Get-Target { 1 }`n"
        [pscustomobject]@{ Root = $root; Tests = $tests; Scripts = $scripts; Run = [IO.Path]::Combine($root, 'run') }
    }
    # Runs a worker of the library in this process. Pester, the shard runner and the report builders are doubles: the
    # child-process tests run them for real, and a second Pester run would disturb the one that executes this file.
    # Filter adds name or tag filters to the plan.
    function Invoke-WorkerInProcess([string]$Worker, [hashtable]$Request, [hashtable]$Doubles, [hashtable]$Filter = @{}) {
        $fixture = New-RunnerFixture
        $null = [IO.Directory]::CreateDirectory($fixture.Run)
        $plan = & $script:runnerModule { param($tests, $filter) Get-QuietScriptsTestPlan -TestsRoot $tests -Kind All @filter } $fixture.Tests $Filter
        $full = [ordered]@{ WorkspaceRoot = $fixture.Root; ScriptsRoot = $fixture.Scripts; RunDirectory = $fixture.Run; Seed = 77; PesterModulePath = 'fixture/Pester.psd1'; Plan = $plan; CoverageTarget = $null; Workers = 2; Configuration = @{ Run = @{ Path = @($plan.Files) }; TestResult = @{ Enabled = $true; OutputPath = [IO.Path]::Combine($fixture.Run, 'results.junit.xml') } } }
        foreach ($key in $Request.Keys) { $full[$key] = $Request[$key] }
        $requestPath = [IO.Path]::Combine($fixture.Run, 'request.json')
        [IO.File]::WriteAllText($requestPath, ($full | ConvertTo-Json -Depth 12))
        $script:hostLines = [Collections.Generic.List[string]]::new()
        $all = @{ 'Write-Host' = { param($Object) $script:hostLines.Add([string]$Object) } }
        foreach ($key in $Doubles.Keys) { $all[$key] = $Doubles[$key] }
        $saved = @{ Rendering = $PSStyle.OutputRendering; Seed = $env:QUIETLY_TEST_SEED; Scripts = $env:QUIETLY_SCRIPTS_ROOT; Workspace = $env:QUIETLY_WORKSPACE_ROOT }
        try {
            Use-QuietTestFunctionDouble -Module $script:runnerModule -Doubles $all -Action {
                & $script:runnerModule { param($Name, $Path) & $Name -RequestPath $Path } $Worker $requestPath
            }
        } finally {
            $PSStyle.OutputRendering = $saved.Rendering; $env:QUIETLY_TEST_SEED = $saved.Seed; $env:QUIETLY_SCRIPTS_ROOT = $saved.Scripts; $env:QUIETLY_WORKSPACE_ROOT = $saved.Workspace
        }
        $read = { param($Name) $path = [IO.Path]::Combine($fixture.Run, $Name); if ([IO.File]::Exists($path)) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json } }
        [pscustomobject]@{ Run = $fixture.Run; Plan = $plan; Lines = @($script:hostLines); Status = & $read 'status.json'; Summary = & $read 'summary.json'; Report = & $read 'report.json'; Commands = & $read 'coverage.commands.json'; Durations = & $read 'durations.json' }
    }
    # Error id of a worker given a request that does not exist: the read itself must stop it, not a later consequence.
    $script:unreadable = { param([string]$Worker)
        $rendering = $PSStyle.OutputRendering
        $missing = [IO.Path]::Combine($TestDrive, 'missing-' + [guid]::NewGuid().ToString('N'), 'request.json')
        try { $null = & $script:runnerModule { param($Name, $Path) & $Name -RequestPath $Path } $Worker $missing; 'none' }
        catch { $_.FullyQualifiedErrorId }
        finally { $PSStyle.OutputRendering = $rendering }
    }
    $script:report = { param([string]$State = 'Success', [int]$Passed = 2, [int]$Failed = 0) [ordered]@{ State = $State; Passed = $Passed; Failed = $Failed; Skipped = 0; Failures = @(if ($Failed) { @{ Name = 'a.broken'; File = 'A.Tests.ps1'; Message = 'boom'; StackTrace = '' } }) } }
}

Describe 'Split-QuietScriptsTestPath' {
    It 'splits <Case>' -ForEach @(
        @{ Case = 'comma-joined paths'; Path = @('a,b'); Expected = 'a|b' }
        @{ Case = 'several values, trimmed'; Path = @(' a ', 'b , c'); Expected = 'a|b|c' }
        @{ Case = 'blank entries away'; Path = @('', ',', ' ,a,'); Expected = 'a' }
        @{ Case = 'nothing into nothing'; Path = @(); Expected = '' }
    ) {
        $split = @(Split-QuietScriptsTestPath -Path $Path)
        $split -join '|' | Should -BeExactly $Expected
        $split | ForEach-Object { $_ | Should -BeOfType [string] }
    }
}

Describe 'Invoke-QuietScriptInvokeScriptsTests' {
    BeforeEach {
        $script:fixture = New-RunnerFixture
        $script:workerState = 'Success'
        $script:workerReport = @{ Incomplete = $false }
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' {}
        Mock Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ PesterModulePath = 'C:/tools/Pester.psd1' } }
        # Never touch the real Defender preferences, even from an elevated session.
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { $null }
        Mock Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' {}
        Mock Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' {
            if ($null -ne $script:workerReport) {
                [IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory, 'report.json'), ($script:workerReport | ConvertTo-Json))
            }
            [pscustomobject]@{ State = [pscustomobject]@{ State = $script:workerState; Passed = 3; Failed = $(if ($script:workerState -ceq 'Success') { 0 } else { 2 }) } }
        }
    }

    It 'selects every path of a comma-joined -Path, as pwsh -File passes it' {
        Mock Get-QuietScriptsTestPlan -ModuleName 'Invoke-ScriptsTests' { throw 'planned' }
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Path 'unit/A.Tests.ps1,integration/B.Tests.ps1' -Headless -RunDirectory $fixture.Run } | Should -Throw -ExpectedMessage 'planned'
        Should -Invoke Get-QuietScriptsTestPlan -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { ($Path -join '|') -ceq 'unit/A.Tests.ps1|integration/B.Tests.ps1' -and $Kind -ceq 'All' }
    }

    It 'rejects a missing scripts root before preparing anything' {
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot ([IO.Path]::Combine($fixture.Root, 'missing')) -Headless -RunDirectory $fixture.Run } |
            Should -Throw -ExpectedMessage 'ScriptsTestPathInvalid: scripts-root'
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'rejects an existing run <Kind>' -ForEach @(
        @{ Kind = 'directory' }
        @{ Kind = 'file' }
    ) {
        if ($Kind -eq 'directory') { $null = [IO.Directory]::CreateDirectory($fixture.Run) } else { $null = New-QuietTestFile -Path $fixture.Run -Text "x`n" }
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Headless -RunDirectory $fixture.Run } |
            Should -Throw -ExpectedMessage 'TestRunDirectoryExists'
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'resolves a relative run directory against the current location, not the process directory' {
        # Push-Location moves the PowerShell location only: the process directory stays where the host started.
        Push-Location -LiteralPath $fixture.Root
        try { $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory 'relative-run' }
        finally { Pop-Location }
        $result.RunDirectory | Should -BeExactly ([IO.Path]::Combine($fixture.Root, 'relative-run'))
        $request = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Root, 'relative-run', 'request.json')) -Raw | ConvertFrom-Json -AsHashtable
        $request.TempDirectory | Should -BeExactly ([IO.Path]::Combine($fixture.Root, 'relative-run', 'tmp'))
    }

    It 'writes the request and returns the supervised outcome of a complete run' {
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 4242 -Headless -RunDirectory $fixture.Run -TimeoutSeconds 77 -Offline -ThrottleLimit 1
        $result.State | Should -BeExactly 'Success'
        $result.Passed | Should -Be 3
        $result.Failed | Should -Be 0
        $result.Partial | Should -Be $false
        $result.Seed | Should -Be 4242
        $result.RunDirectory | Should -BeExactly ([IO.Path]::GetFullPath($fixture.Run))
        $result.Report | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'report.json'))
        $result.Incomplete | Should -Be $false
        $result.ExitCode | Should -Be 0
        $request = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json -AsHashtable
        $request.WorkspaceRoot | Should -BeExactly ([IO.Path]::GetFullPath($fixture.Root))
        $request.ScriptsRoot | Should -BeExactly ([IO.Path]::GetFullPath($fixture.Scripts))
        $request.Seed | Should -Be 4242
        $request.PesterModulePath | Should -BeExactly 'C:/tools/Pester.psd1'
        $request.CoverageTarget | Should -BeNullOrEmpty
        $request.Workers | Should -Be 1
        $request.TempDirectory | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'tmp'))
        # Created for the workers, deleted when the run ends.
        [IO.Directory]::Exists($request.TempDirectory) | Should -Be $false
        @($request.Plan.Files | ForEach-Object { [IO.Path]::GetFileName($_) }) | Should -Be @('B.Tests.ps1', 'A.Tests.ps1')
        $request.Configuration.TestResult.OutputPath | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'results.junit.xml'))
        $request.Configuration.Contains('CodeCoverage') | Should -Be $false
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Offline -and $Tool -ceq 'pester' -and $WorkspaceRoot -ceq ([IO.Path]::GetFullPath($script:fixture.Root)) }
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter {
            $ModulePath -ceq $script:libraryPath -and $WorkerFunction -ceq 'Invoke-QuietScriptsParallelTestWorker' -and $Headless -and $TimeoutSeconds -eq 77 -and
            $RequestPath -ceq ([IO.Path]::Combine($script:fixture.Run, 'request.json')) -and $WorkspaceRoot -ceq ([IO.Path]::GetFullPath($script:fixture.Root))
        }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq "Scripts tests: kind=All files=2 workers=1 seed=4242 partial=False run=$([IO.Path]::GetFullPath($script:fixture.Run))" }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -ParameterFilter { "$Object" -clike 'Failures (*' }
    }

    It 'runs every kind for 1800 seconds with the automatic number of workers when nothing else is asked' {
        Mock Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' { 1 }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        Should -Invoke Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $ThrottleLimit -eq 0 -and $FileCount -eq 2 }
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 1800 }
        (Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json).TimeoutSeconds | Should -Be 1800
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -clike 'Scripts tests: kind=All files=2 workers=1 seed=1 *' }
    }

    It 'takes a throttle limit from 0 to 64: <Limit>' -ForEach @(
        @{ Limit = -1; Accepted = $false }
        @{ Limit = 0; Accepted = $true }
        @{ Limit = 64; Accepted = $true }
        @{ Limit = 65; Accepted = $false }
    ) {
        Mock Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' { 1 }
        $run = { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -ThrottleLimit $Limit }
        if ($Accepted) {
            $null = & $run
            Should -Invoke Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $ThrottleLimit -eq $Limit }
        } else {
            $run | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeScriptsTests'
            Should -Invoke Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        }
    }

    It 'lists the failures of the saved report itself once the worker has ended' {
        $script:workerState = 'Failed'
        $script:workerReport = [ordered]@{ Incomplete = $false; Failures = @([ordered]@{ Name = 'a.breaks'; File = 'unit/A.Tests.ps1'; Message = 'Expected 2, but got 1.'; StackTrace = 'stack' }) }
        $script:printed = [Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' { $script:printed.Add([string]$Object) }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        $result.State | Should -BeExactly 'Failed'
        $run = [IO.Path]::GetFullPath($fixture.Run)
        @($printed | Select-Object -Last 4) | Should -Be @('Failures (1):', '[FAILED] a.breaks (A.Tests.ps1)', '  Expected 2, but got 1.', ('Failure details: ' + [IO.Path]::Combine($run, 'failures.log')))
    }

    It 'runs the files in parallel workers, coverage included, and one worker through the same live path' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'coverage.targets.psd1')) -Text "@{ Threshold = 85; Paths = @('lib/Target.psm1') }`n"
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -ThrottleLimit 8
        (Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json).Workers | Should -Be 2
        $covered = [IO.Path]::Combine($fixture.Root, 'covered')
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $covered -ThrottleLimit 8 -Coverage
        (Get-Content -LiteralPath ([IO.Path]::Combine($covered, 'request.json')) -Raw | ConvertFrom-Json).Workers | Should -Be 2 -Because 'a coverage run measures groups of files in parallel'
        $single = [IO.Path]::Combine($fixture.Root, 'single')
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $single -ThrottleLimit 1 -Coverage
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $WorkerFunction -ceq 'Invoke-QuietScriptsParallelTestWorker' -and $RunDirectory -ceq ([IO.Path]::GetFullPath($script:fixture.Run)) }
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $WorkerFunction -ceq 'Invoke-QuietScriptsParallelTestWorker' -and $RunDirectory -ceq $covered }
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $WorkerFunction -ceq 'Invoke-QuietScriptsParallelTestWorker' -and $RunDirectory -ceq $single }
        (Get-Content -LiteralPath ([IO.Path]::Combine($single, 'request.json')) -Raw | ConvertFrom-Json).Workers | Should -Be 1
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 2 -Exactly -ParameterFilter { $Object -clike 'Scripts tests: kind=All files=2 workers=2 seed=1 *' }
    }

    It 'excludes the run temporary directory from Defender until the run ends, deletes it first, even when it fails: <Case>' -ForEach @(
        @{ Case = 'headless run'; Guardian = 'headless guardian'; Headless = $true; Prompt = $false }
        @{ Case = 'interactive run'; Guardian = 'interactive guardian'; Headless = $false; Prompt = $false }
        @{ Case = 'interactive run told to ask for elevation'; Guardian = 'starter'; Headless = $false; Prompt = $true }
        @{ Case = 'headless run told to ask for elevation'; Guardian = 'headless starter'; Headless = $true; Prompt = $true }
    ) {
        $script:existedAtExit = $null
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Path = $Path; Guardian = $Guardian } }
        Mock Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { $script:existedAtExit = [IO.Directory]::Exists($Exclusion.Path) }
        Mock Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' {
            # A fixture git object a test left behind is read-only: the deletion must still succeed.
            $request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
            $object = [IO.Path]::Combine($request.TempDirectory, 'fixture', 'objects', 'ab')
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($object)); [IO.File]::WriteAllText($object, 'x')
            [IO.File]::SetAttributes($object, [IO.FileAttributes]::ReadOnly)
            throw 'FixtureWorkerFailed'
        }
        # Defender exists only on Windows: the host check is a double, so every host runs the Windows flow.
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless:$Headless -AllowElevationPrompt:$Prompt -RunDirectory $fixture.Run } | Should -Throw -ExpectedMessage 'FixtureWorkerFailed'
        $temporary = [IO.Path]::Combine([IO.Path]::GetFullPath($fixture.Run), 'tmp')
        [IO.Directory]::Exists($temporary) | Should -Be $false
        $script:existedAtExit | Should -Be $false
        # Only the switch lets the run ask for elevation: a monitor alone never does.
        Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Path -ceq $temporary -and $StaleRoot -ceq [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($script:fixture.Run)) -and $AllowElevationPrompt -eq $Prompt -and $null -ne $Confirm -and !$Confirm.IsPresent }
        Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Exclusion.Path -ceq $temporary -and $Exclusion.Guardian -eq $Guardian -and $null -ne $Confirm -and !$Confirm.IsPresent }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq "Defender exclusion: $temporary until the run ends (elevated guardian)" }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq 'Defender exclusion: removed' }
    }

    It 'reports an exclusion that could not be applied or removed, and a directory it could not delete, and runs anyway' {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { throw 'FixtureDenied' }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        $result.State | Should -BeExactly 'Success'
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq 'Defender exclusion: not applied (FixtureDenied)' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -clike 'Defender exclusion:*' }
        Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Path = $Path; Guardian = $null } }
        Mock Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { throw 'FixtureBusy' }
        Mock Remove-QuietScriptsTemporaryDirectory -ModuleName 'Invoke-ScriptsTests' { throw 'FixtureLocked' }
        $second = [IO.Path]::Combine([IO.Path]::GetFullPath($fixture.Root), 'second')
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $second
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq 'Defender exclusion: removal failed (FixtureBusy); the next run removes it' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq "Temporary directory: removal failed (FixtureLocked); delete $([IO.Path]::Combine($second, 'tmp'))" }
        Should -Invoke Remove-QuietScriptsTemporaryDirectory -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Path -ceq [IO.Path]::Combine($second, 'tmp') }
    }

    It 'says why no exclusion was applied: <Case>' -ForEach @(
        @{ Case = 'unelevated Headless run'; Headless = $true; Prompt = $false; Reason = 'needs an elevated session, or -AllowElevationPrompt' }
        @{ Case = 'unelevated interactive run'; Headless = $false; Prompt = $false; Reason = 'needs an elevated session, or -AllowElevationPrompt' }
        @{ Case = 'interactive run told to ask, without Defender'; Headless = $false; Prompt = $true; Reason = 'needs Microsoft Defender and its PowerShell cmdlets' }
        @{ Case = 'Headless run told to ask, without Defender'; Headless = $true; Prompt = $true; Reason = 'needs Microsoft Defender and its PowerShell cmdlets' }
    ) {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        Mock Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ State = [pscustomobject]@{ State = 'Success' } } }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless:$Headless -AllowElevationPrompt:$Prompt -RunDirectory $fixture.Run
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Object -ceq "Defender exclusion: not applied ($Reason)" }
        Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'never lets a run ask for elevation unless -AllowElevationPrompt is given: <Case>' -ForEach @(
        @{ Case = 'interactive run'; Headless = $false }
        @{ Case = 'Headless run'; Headless = $true }
    ) {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless:$Headless -RunDirectory $fixture.Run
        Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly
        Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { !$AllowElevationPrompt }
    }

    It 'leaves Defender alone with -NoDefenderExclusion and still deletes the temporary directory' {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -NoDefenderExclusion
        [IO.Directory]::Exists([IO.Path]::Combine($fixture.Run, 'tmp')) | Should -Be $false
        Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -ParameterFilter { $Object -clike 'Defender exclusion:*' }
    }

    It 'marks a selected run partial and maps a failed state to exit code 1' {
        $script:workerState = 'Failed'
        $script:workerReport = @{ Incomplete = $true }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Kind Unit -Path 'unit' -Seed 1 -Headless -RunDirectory $fixture.Run
        $result.Partial | Should -Be $true
        $result.Failed | Should -Be 2
        $result.Incomplete | Should -Be $true
        $result.ExitCode | Should -Be 1
    }

    It 'reports a run without report as incomplete' {
        $script:workerState = 'Timeout'
        $script:workerReport = $null
        # Stop turns an attempt to read the missing report into a failure.
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -ErrorAction Stop
        $result.State | Should -BeExactly 'Timeout'
        $result.Incomplete | Should -Be $true
        $result.ExitCode | Should -Be 1
    }

    It 'generates and records a positive seed when none is given' {
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Headless -RunDirectory $fixture.Run
        $result.Seed | Should -BeGreaterThan 0
        (Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json).Seed | Should -Be $result.Seed
    }

    It 'draws the seed from 1 and the run directory name from six hexadecimal digits' {
        # Returns the lowest value of a range and the highest below a bound.
        if (-not ('QuietEdgeRandom' -as [type])) { Add-Type -TypeDefinition 'public sealed class QuietEdgeRandom : System.Random { public override int Next(int minValue, int maxValue) { return minValue; } public override int Next(int maxValue) { return maxValue - 1; } }' }
        $reports = [IO.Path]::Combine($fixture.Root, 'reports')
        Mock Get-QuietReportRoot -ModuleName 'Invoke-ScriptsTests' { $reports }
        Mock Get-QuietScriptsTestRandom -ModuleName 'Invoke-ScriptsTests' { [QuietEdgeRandom]::new() }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Headless
        $result.Seed | Should -Be 1
        [IO.Path]::GetFileName($result.RunDirectory) | Should -Match '\A\d{8}-\d{6}-ffffff\z'
    }

    It 'draws from the shared random source' {
        [object]::ReferenceEquals((& $script:runnerModule { Get-QuietScriptsTestRandom }), [Random]::Shared) | Should -BeTrue
    }

    It 'creates a unique run directory under the scripts-tests report root by default' {
        $reports = [IO.Path]::Combine($fixture.Root, 'reports')
        Mock Get-QuietReportRoot -ModuleName 'Invoke-ScriptsTests' { $reports }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless
        [IO.Path]::GetDirectoryName($result.RunDirectory) | Should -BeExactly $reports
        [IO.Path]::GetFileName($result.RunDirectory) | Should -Match '\A\d{8}-\d{6}-[0-9a-f]{6}\z'
        Should -Invoke Get-QuietReportRoot -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Category -ceq 'scripts-tests' -and $WorkspaceRoot -ceq ([IO.Path]::GetFullPath($script:fixture.Root)) }
    }

    It 'enables coverage on the declared targets' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'coverage.targets.psd1')) -Text "@{ Threshold = 85; Paths = @('lib/Target.psm1') }`n"
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Coverage -Headless -RunDirectory $fixture.Run
        $request = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json -AsHashtable
        $request.CoverageTarget | Should -Be 85
        $request.Configuration.CodeCoverage.Path | Should -Be @([IO.Path]::Combine($fixture.Scripts, 'lib', 'Target.psm1'))
        $request.Configuration.CodeCoverage.CoveragePercentTarget | Should -Be 85
    }

    It 'validates the current inventory for incremental coverage: <Case>' -ForEach @(
        @{ Case='complete'; Files=@('integration/B.Tests.ps1','unit/A.Tests.ps1'); Measure=$true; Problem='' }
        @{ Case='duplicate'; Files=@('unit/A.Tests.ps1','unit/A.Tests.ps1','integration/B.Tests.ps1'); Measure=$true; Problem='ScriptsCoverageInventoryChanged' }
        @{ Case='wrong case'; Files=@('integration/b.Tests.ps1','unit/A.Tests.ps1'); Measure=$true; Problem='ScriptsCoverageInventoryChanged' }
        @{ Case='no coverage'; Files=@(); Measure=$false; Problem='ScriptsCoveragePlanRequiresCoverage' }
    ) {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'coverage.targets.psd1')) -Text "@{ Threshold = 100; Paths = @('lib/Target.psm1') }`n"
        $path = [IO.Path]::Combine($fixture.Root, 'plan.json')
        $null = New-QuietTestFile -Path $path -Text (ConvertTo-Json @{Files=$Files;Groups=@()})
        $invoke = { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Coverage:$Measure -CoveragePlan $path -Headless -RunDirectory $fixture.Run }
        if($Problem){$invoke | Should -Throw "*$Problem*"}
        else{
            $null = & $invoke
            $request = Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json
            $request.CoveragePlan.Files | Should -BeExactly $Files
        }
    }

    It 'refuses a coverage plan for a coverage run that is not the complete one: <Case>' -ForEach @(
        @{ Case='another kind'; Selection=@{ Kind='Unit' } }
        @{ Case='the kind All in another case'; Selection=@{ Kind='all' } }
        @{ Case='a tag'; Selection=@{ Tag=@('slow') } }
        @{ Case='an excluded tag'; Selection=@{ ExcludeTag=@('slow') } }
        @{ Case='a name filter'; Selection=@{ FullNameFilter=@('a.first') } }
    ) {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'coverage.targets.psd1')) -Text "@{ Threshold = 100; Paths = @('lib/Target.psm1') }`n"
        $path = [IO.Path]::Combine($fixture.Root, 'plan.json')
        # The inventory is the current one, so only the selection can refuse the plan.
        $null = New-QuietTestFile -Path $path -Text (ConvertTo-Json @{Files=@('integration/B.Tests.ps1','unit/A.Tests.ps1');Groups=@()})
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Coverage -CoveragePlan $path -Headless -RunDirectory $fixture.Run @Selection } |
            Should -Throw -ExpectedMessage 'ScriptsCoveragePlanRequiresCoverage'
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'opens the visible monitor only on Windows' {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -RunDirectory $fixture.Run
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { !$Headless }
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $false }
        { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -RunDirectory ([IO.Path]::Combine($fixture.Root, 'elsewhere')) } |
            Should -Throw -ExpectedMessage 'Use the Windows host launcher for a visible local monitor; Headless is reserved for CI.'
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly
    }

    It 'runs Headless elsewhere than Windows without any Defender exclusion' {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $false }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        $result.State | Should -BeExactly 'Success'
        Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -ParameterFilter { $Object -clike 'Defender exclusion:*' }
    }
}

# This block directly follows the first one of the same function: mutation testing weighs running a function's blocks
# first on the tests that precede its first block only, so slow tests between the two would run for every mutant.
Describe 'Invoke-QuietScriptInvokeScriptsTests with a Quietly setting' {
    BeforeEach {
        $script:fixture = New-RunnerFixture
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' {}
        Mock Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ PesterModulePath = 'C:/tools/Pester.psd1' } }
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' { $null }
        Mock Exit-QuietDefenderTemporaryExclusion -ModuleName 'Invoke-ScriptsTests' {}
        Mock Invoke-QuietScriptsSupervisedWorker -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ State = [pscustomobject]@{ State = 'Success'; Passed = 1; Failed = 0 } } }
        $script:invokeRun = { param([string]$Setting) Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -Quietly $Setting }
        $script:readRequest = { Get-Content -LiteralPath ([IO.Path]::Combine($fixture.Run, 'request.json')) -Raw | ConvertFrom-Json -AsHashtable }
    }

    It 'never looks for the engine when off' {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { throw 'not reached' }
        $null = & $invokeRun 'off'
        (& $readRequest).EngineManifest | Should -BeNullOrEmpty
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Runner: direct processes (Quietly engine unavailable: quietly: off)' }
    }

    It 'uses a current engine when <Setting>' -ForEach @(@{ Setting = 'auto' }, @{ Setting = 'on' }) {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = 'C:/core/Core.psd1'; Reason = $null } }
        $null = & $invokeRun $Setting
        (& $readRequest).EngineManifest | Should -BeExactly 'C:/core/Core.psd1'
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Runner: Invoke-Quietly (C:/core/Core.psd1)' }
    }

    It 'looks for the engine, as auto does, when no setting is given' {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = 'C:/core/Core.psd1'; Reason = $null } }
        $null = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        (& $readRequest).EngineManifest | Should -BeExactly 'C:/core/Core.psd1'
    }

    It 'runs without the engine when auto finds none' {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = $null; Reason = 'StaleBuild: engine' } }
        $null = & $invokeRun 'auto'
        (& $readRequest).EngineManifest | Should -BeNullOrEmpty
    }

    It 'refuses a setting in another case, which would otherwise bypass on' {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = $null; Reason = 'StaleBuild: engine' } }
        { & $invokeRun 'ON' } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeScriptsTests'
        [IO.Directory]::Exists($fixture.Run) | Should -BeFalse
    }

    It 'fails before any effect when on finds no engine' {
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = $null; Reason = 'StaleBuild: engine' } }
        { & $invokeRun 'on' } | Should -Throw -ExpectedMessage 'ScriptsTestQuietlyUnavailable: StaleBuild: engine'
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        [IO.Directory]::Exists($fixture.Run) | Should -BeFalse
    }
}

# The tests in process come before the child-process tests of the same worker, and their blocks name the worker too:
# mutation testing runs the blocks that name the mutated function first, in file order, so most mutants die in seconds.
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestWorker' @{ CoverageCommands = $true } $single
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestWorker' @{ CoverageTarget = 100 } $single
        @($script:reportCommands.Executed) | Should -Be @('lib/Target.psm1:1')
        $script:reportTarget | Should -Be 100 -Because 'the report measures against the target the request names'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'announces the count of a work item before running its tests' {
        $single['Measure-QuietScriptsTestCount'] = { param($Configuration, $Scope) $script:measuredScope = $Scope; $script:pesterSeen | Should -BeNullOrEmpty -Because 'the count comes first'; 7 }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestWorker' @{ Announce = $true } $single
        $run.Lines | Should -Contain 'Tests expected: 7'
        $script:measuredScope.Name | Should -BeExactly 'QuietScriptsTestScope' -Because 'discovery runs the test files where the run does'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'writes no JUnit report or commands when neither is requested' {
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestWorker' @{ Configuration = @{ Run = @{ Path = @('x') }; TestResult = @{ Enabled = $false } } } $single
        $script:junitExports | Should -Be 0
        $run.Commands | Should -BeNullOrEmpty
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'records a crash when another Pester is loaded' {
        $script:pesterVersion = '5.7.1'
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestWorker' @{} $single
        $run.Status.State | Should -BeExactly 'Crash'
        $run.Status.Error | Should -BeExactly 'ScriptsTestPesterVersionMismatch'
        $run.Lines | Should -Contain 'Worker error: ScriptsTestPesterVersionMismatch'
        $run.Report | Should -BeNullOrEmpty
    }

    It 'stops at the request it cannot read' {
        & $script:unreadable 'Invoke-QuietScriptsTestWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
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
        try { $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsTestCountWorker' @{ TempDirectory = $temporary } $doubles }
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
        & $script:unreadable 'Invoke-QuietScriptsTestCountWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{ EngineManifest = 'C:/core/Core.psd1' } $parallel
        $script:shardRequests[0].WorkerFunction | Should -BeExactly 'Invoke-QuietScriptsTestQuietLauncher'
        $run.Report | Should -Not -BeNullOrEmpty
    }

    It 'prints each test of a running item as it ends and keeps the counts and the expected total current' {
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $found = @($run.Lines | Where-Object { $_ -cmatch '\A\[info\] Found 5 tests \(\d+[.,]\d s\)\z' })
        $found.Count | Should -Be 1 -Because 'the count is announced once, with the time the discovery took'
        $run.Lines.IndexOf('[info] Computing # tests...') | Should -BeLessThan $run.Lines.IndexOf($found[0])
        $liveFirst.Expected, $liveFirst.ExpectedPartial | Should -Be @(5, $false) -Because 'the discovery outranks the items that have not announced yet'
        $liveFirst.Case | Should -BeExactly '2/5 test(s) run; 0/2 work item(s) finished'
        $run.Status.Expected | Should -Be 5
        $script:discoveryKilled | Should -BeTrue -Because 'the run stops the discovery tree it started'
    }

    It 'runs coverage groups, prints the coverage and records no duration' {
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100; CoveragePlan = @{Groups=@()} } $parallel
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' $request $parallel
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
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel $Filter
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
        $null = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($liveFirst.Counters.PSObject.Properties.Value) | Should -Be @(1, 1, 1, 0, '0/2')
        $liveFirst.Case | Should -BeExactly '3/2+ test(s) run; 0/2 work item(s) finished'
        @($liveFinished.Counters.PSObject.Properties.Value) | Should -Be @(3, 2, 4, 0, '1/2') -Because 'the saved report of a finished item counts its failed and skipped tests'
        $liveFinished.Case | Should -BeExactly '9/2 test(s) run; 1/2 work item(s) finished'
    }

    It 'records each file''s duration to the millisecond' {
        $script:shardSeconds = 1.23456
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($run.Durations.Files.Seconds) | Should -Be @(1.235, 1.235)
    }

    It 'sends no entry to the JUnit merge for a file whose coverage group is listed under another' {
        $parallel['Get-QuietScriptsCoverageGroups'] = { param($Files, $TestsRoot, $Durations, $Sizes, $Workers)
            [pscustomobject]@{ File = $Files[0]; Files = $Files; Part = 1; Parts = 1 } }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100 } $parallel
        $script:junitShards.Count | Should -Be 1 -Because 'the second file has no item of its own'
        $script:junitShards[0].File | Should -BeExactly $run.Plan.Files[0]
    }

    It 'names a coverage group after its first file and counts the others' {
        $parallel['Get-QuietScriptsCoverageGroups'] = { param($Files, $TestsRoot, $Durations, $Sizes, $Workers)
            $script:groupSizes = $Sizes
            [pscustomobject]@{ File = $Files[0]; Files = $Files; Part = 1; Parts = 1 }
            [pscustomobject]@{ File = $Files[1]; Files = @($Files[1]); Part = 1; Parts = 1 } }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{ CoverageTarget = 100 } $parallel
        @($run.Lines | Where-Object { $_ -match '^\[1/2\] Success .* and 1 more file\(s\): 2 ' }).Count | Should -Be 1
        $script:groupSizes.Count | Should -Be 2
    }

    It 'merges the parts of a file in their order and records their summed duration' {
        $parallel['Get-QuietScriptsTestShardPlan'] = { param($Files, $TestsRoot, $Durations, $Sizes, $TestLines, $Workers, [switch]$NoSplit)
            @(2, 1 | ForEach-Object { [pscustomobject]@{ File = $Files[0]; Part = $_; Parts = 2; Seconds = 1 } }) }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($script:junitShards | ForEach-Object { $_.Item.Part }) | Should -Be @(1, 2)
        $run.Durations.Files[0].Seconds | Should -Be 2.5 -Because 'both parts ran for 1.25 s'
    }

    It 'names each part of a split test file' {
        $parallel['Get-QuietScriptsTestShardPlan'] = { param($Files, $TestsRoot, $Durations, $Sizes, $TestLines, $Workers, [switch]$NoSplit)
            @(1, 2 | ForEach-Object { [pscustomobject]@{ File = $Files[0]; Part = $_; Parts = 2; Seconds = 1 } }) }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        @($run.Lines | Where-Object { $_ -match ' part 1/2: 2 \u2713, 0 \u2717, 0 \u221e ' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match ' part 2/2: worker exited' }).Count | Should -Be 1
        @($run.Lines | Where-Object { $_ -match '^\[\u2713\]\[[^\]]+ 1/2\]\[Live > one\] 5ms$' }).Count | Should -Be 1
    }

    It 'records a crash when the shard runner fails' {
        $parallel['Invoke-QuietScriptsTestShards'] = { param($Request, $Items, $ThrottleLimit, $ModulePath, $WorkerFunction, $OnShard, $OnTick) throw 'FixtureShardsFailed' }
        $run = Invoke-WorkerInProcess 'Invoke-QuietScriptsParallelTestWorker' @{} $parallel
        $run.Status.State | Should -BeExactly 'Crash'
        $run.Lines | Should -Contain 'Worker error: FixtureShardsFailed'
    }

    It 'stops at the request it cannot read' {
        & $script:unreadable 'Invoke-QuietScriptsParallelTestWorker' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
    }
}

Describe 'Invoke-QuietScriptsTestWorker' {
    BeforeAll {
        # The worker imports Pester globally, so it runs in its own process, as under the supervisor.
        $workspace = Get-QuietTestWorkspaceRoot
        $script:pesterPath = & $runnerModule { param($root) (Initialize-QuietTestTools -WorkspaceRoot $root -Tool pester -Offline).PesterModulePath } $workspace
        $script:pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        # CoverageCommands makes the worker a coverage group: it measures the fixture library and saves its commands.
        function Invoke-RunnerWorker([string]$TestSource, [string]$PesterModulePath = $script:pesterPath, [switch]$NoTestResult, [string]$WorkingDirectory = $TestDrive, [switch]$CoverageCommands) {
            $fixture = New-RunnerFixture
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
Describe 'Invoke-QuietScriptsParallelTestWorker' {
    BeforeAll {
        $workspace = Get-QuietTestWorkspaceRoot
        $script:pesterPath = & $runnerModule { param($root) (Initialize-QuietTestTools -WorkspaceRoot $root -Tool pester -Offline).PesterModulePath } $workspace
        $script:pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        # Runs the parallel worker in its own process over a fixture whose files are given as relative path => text.
        # History records earlier per-file durations in a sibling run; Filter adds plan name or tag filters; Workers is the request's worker count.
        # CoverageTarget (0 to 100) makes it a coverage run over a three-function fixture library.
        function Invoke-ParallelRunnerWorker([System.Collections.Specialized.OrderedDictionary]$Sources, [hashtable]$History = @{}, [hashtable]$Filter = @{}, [int]$Workers = 2, [double]$CoverageTarget = -1, [hashtable]$CoveragePlan) {
            $fixture = New-RunnerFixture
            $targets = if ($CoverageTarget -ge 0) { [pscustomobject]@{ Paths = @([IO.Path]::Combine($fixture.Scripts, 'lib', 'Target.psm1')); Threshold = $CoverageTarget } }
            if ($targets) { [IO.File]::WriteAllText($targets.Paths[0], "function Get-One { 1 }`nfunction Get-Two { 2 }`nfunction Get-Three { 3 }`n") }
            [IO.File]::Delete([IO.Path]::Combine($fixture.Tests, 'unit', 'A.Tests.ps1'))
            [IO.File]::Delete([IO.Path]::Combine($fixture.Tests, 'integration', 'B.Tests.ps1'))
            foreach ($entry in $Sources.GetEnumerator()) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, $entry.Key)) -Text ($entry.Value.Replace('<RUN>', $fixture.Run.Replace("'", "''"))) }
            if ($History.Count) {
                $previous = [IO.Path]::Combine($fixture.Root, 'previous')
                $null = New-QuietTestFile -Path ([IO.Path]::Combine($previous, 'durations.json')) -Text (@{ Files = @(foreach ($entry in $History.GetEnumerator()) { @{ Path = $entry.Key; Seconds = $entry.Value } }) } | ConvertTo-Json -Depth 4)
            }
            $plan = & $runnerModule { param($tests, $filter) Get-QuietScriptsTestPlan -TestsRoot $tests -Kind All @filter } $fixture.Tests $Filter
            $null = [IO.Directory]::CreateDirectory($fixture.Run)
            $temporary = [IO.Path]::Combine($fixture.Run, 'tmp')
            $configuration = & $runnerModule { param($plan, $run, $targets) New-QuietScriptsPesterConfiguration -Plan $plan -RunDirectory $run -CoverageTargets $targets } $plan $fixture.Run $targets
            $request = [ordered]@{ WorkspaceRoot = $fixture.Root; ScriptsRoot = $fixture.Scripts; RunDirectory = $fixture.Run; Seed = 4242; PesterModulePath = $pesterPath; Plan = $plan; CoverageTarget = $(if ($targets) { $CoverageTarget }); Workers = $Workers; TempDirectory = $temporary; Configuration = $configuration }
        if ($CoveragePlan) { $request['CoveragePlan'] = $CoveragePlan }
            $requestPath = [IO.Path]::Combine($fixture.Run, 'request.json')
            [IO.File]::WriteAllText($requestPath, ($request | ConvertTo-Json -Depth 12))
            $command = "Import-Module '$($libraryPath.Replace("'", "''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietScriptsParallelTestWorker -RequestPath '$($requestPath.Replace("'", "''"))'"
            $output = & $pwsh -NoProfile -NonInteractive -Command $command 2>&1 | Out-String
            [pscustomobject]@{ Run = $fixture.Run; Output = $output; Temporary = $temporary; Probe = [IO.Path]::Combine($fixture.Root, 'probe') }
        }
        $script:read = { param([string]$Run, [string]$Name) Get-Content -LiteralPath ([IO.Path]::Combine($Run, $Name)) -Raw | ConvertFrom-Json }
        # A: two tests, split in two parts by its recorded 100 s; B: one failure; C: its worker dies (and it is the largest
        # file without a recorded duration, so it starts first); D: reads the run status once another item has finished.
        $sources = [ordered]@{
            'unit/A.Tests.ps1'        = "Describe 'a' {`n    It 'first' { [IO.File]::WriteAllText('<RUN>/../probe-temp', [IO.Path]::GetTempPath()) }`n    It 'second' { 1 | Should -Be 1 }`n}`n"
            'integration/B.Tests.ps1' = "Describe 'b' { It 'breaks' { 1 | Should -Be 2 } }`n"
            'unit/C.Tests.ps1'        = "[Environment]::Exit(3)`n" + ('#' * 4000) + "`n"
            'unit/D.Tests.ps1'        = "Describe 'd' { It 'sees the progress' {`n    `$case = ''`n    for (`$attempt = 0; `$attempt -lt 100 -and `$case -notmatch 'work item'; `$attempt++) {`n        try { `$case = [string](Get-Content -LiteralPath '<RUN>/status.json' -Raw | ConvertFrom-Json).Case } catch { }`n        Start-Sleep -Milliseconds 100`n    }`n    [IO.File]::WriteAllText('<RUN>/../probe-case', `$case)`n} }`n"
        }
        $script:main = Invoke-ParallelRunnerWorker -Sources $sources -History @{ 'unit/A.Tests.ps1' = 100 }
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
        $filtered = Invoke-ParallelRunnerWorker -Sources $sources -History @{ 'unit/A.Tests.ps1' = 100 } -Filter $Filter
        $filtered.Output | Should -Match "Parallel: 1 test file\(s\) as $Items work item\(s\)"
    }

    Context 'measuring coverage' {
        BeforeAll {
            $call = { param([string]$Function) "Describe '$Function' { It 'calls it' { Import-Module ([IO.Path]::Combine(`$env:QUIETLY_SCRIPTS_ROOT, 'lib', 'Target.psm1')) -Force; $Function | Should -BeGreaterThan 0 } }`n" }
            # A and B weigh the same and lead; C is the smallest and joins the first group, as light and as small as the second.
            $script:measuredSources = [ordered]@{ 'unit/A.Tests.ps1' = (& $call 'Get-One'); 'unit/B.Tests.ps1' = (& $call 'Get-Two'); 'unit/C.Tests.ps1' = "Describe 'c' { It 'p' { } }`n" }
            $script:covered = Invoke-ParallelRunnerWorker -Sources $measuredSources -CoverageTarget 50
        }

        It 'combines a real earlier group with a fresh process and loses the changed group''s old hits' {
            $inventory = @('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1')
            $cold = Invoke-ParallelRunnerWorker -Sources $measuredSources -CoverageTarget 50 -CoveragePlan @{ Files = $inventory; Groups = @() }
            $all = & $read $cold.Run 'report.json'
            $all.CoverageGroups.Count | Should -Be 3
            $earlier = @($all.CoverageGroups | Where-Object { 'unit/A.Tests.ps1' -cnotin $_.Files })
            $sources = [ordered]@{}
            foreach ($key in $measuredSources.Keys) { $sources[$key] = $measuredSources[$key] }
            $sources['unit/A.Tests.ps1'] = "Describe 'a' { It 'no longer calls Get-One' { 1 | Should -Be 1 } }"
            $warm = Invoke-ParallelRunnerWorker -Sources $sources -Filter @{Path=@('unit/A.Tests.ps1')} -CoverageTarget 50 -CoveragePlan @{ Files = $inventory; Groups = $earlier }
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
            $missed = Invoke-ParallelRunnerWorker -Sources $measuredSources -CoverageTarget 90
            $report = & $read $missed.Run 'report.json'
            $report.Passed, $report.Failed | Should -Be @(3, 0)
            $report.Coverage.Met | Should -BeFalse
            $report.State | Should -BeExactly 'Failed'
            (& $read $missed.Run 'status.json').State | Should -BeExactly 'Failed'
        }
    }

    It 'records a crash when the work cannot be planned' {
        $sources = [ordered]@{ 'unit/A.Tests.ps1' = "Describe 'a' { It 'p' { } }`n" }
        $broken = Invoke-ParallelRunnerWorker -Sources $sources -Workers 0
        $broken.Output | Should -Match 'Worker error: .*Workers'
        (& $read $broken.Run 'status.json').State | Should -BeExactly 'Crash'
        (& $read $broken.Run 'summary.json').State.State | Should -BeExactly 'Crash'
        Test-Path -LiteralPath ([IO.Path]::Combine($broken.Run, 'report.json')) | Should -Be $false
    }
}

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

Describe 'Write-QuietScriptsTestFailures' {
    BeforeAll {
        $script:lines = [Collections.Generic.List[string]]::new()
        $script:printFailures = { param($Report, [string]$Run = [IO.Path]::Combine($TestDrive, 'unused'))
            $lines.Clear()
            Mock Write-Host -ModuleName 'Invoke-ScriptsTests' { $script:lines.Add([string]$Object) }
            & $runnerModule { param($report, $run) Write-QuietScriptsTestFailures -Report $report -RunDirectory $run } $Report $Run
            , @($lines)
        }
    }

    It 'prints nothing for a run without failures' {
        (& $printFailures @{ Failed = 0; Failures = @(@{ Name = 'x' }) }).Count | Should -Be 0
    }

    It 'points at the full report when no failure record is available' {
        $printed = & $printFailures @{ Failed = 2; Failures = @() } ([IO.Path]::Combine($TestDrive, 'run'))
        $printed | Should -Be @('Failed test details (0 failure(s)):', ('No per-test error records were available. Full report: {0}' -f [IO.Path]::Combine($TestDrive, 'run', 'report.json')))
    }

    It 'prints the name, file and message of each failure and keeps the stack traces in failures.log' {
        $run = [IO.Path]::Combine($TestDrive, 'failures-' + [guid]::NewGuid().ToString('N'))
        $printed = & $printFailures @{ Failed = 2; Failures = @(@{ Name = 'a.one'; File = 'A.Tests.ps1'; Message = 'boom'; StackTrace = "at line 3`r`nat line 9`r`n" }, @{ Name = 'a.two'; File = 'A.Tests.ps1'; Message = 'bang'; StackTrace = "at line 4`t" }) } $run
        $log = [IO.Path]::Combine($run, 'failures.log')
        $printed | Should -Be @('Failed test details (2 failure(s)):', '[FAILED] a.one', '  File: A.Tests.ps1', '  Message: boom', '[FAILED] a.two', '  File: A.Tests.ps1', '  Message: bang', "Failure details: $log")
        # Only the trailing line breaks go: the rest of a stack trace, trailing white space included, is kept as written.
        [IO.File]::ReadAllText($log) | Should -BeExactly "[FAILED] a.one`n  File: A.Tests.ps1`n  Message: boom`n  Stack trace:`nat line 3`nat line 9`n[FAILED] a.two`n  File: A.Tests.ps1`n  Message: bang`n  Stack trace:`nat line 4`t`n"
        [IO.File]::ReadAllBytes($log)[0] | Should -Be ([byte][char]'[') -Because 'the log has no byte order mark'
    }

    It 'prints only the name of a failure whose details are blank' {
        $run = [IO.Path]::Combine($TestDrive, 'bare-' + [guid]::NewGuid().ToString('N'))
        $printed = & $printFailures @{ Failed = 1; Failures = @{ Name = 'a.bare'; File = ' '; Message = ''; StackTrace = $null } } $run
        $printed | Should -Be @('Failed test details (1 failure(s)):', '[FAILED] a.bare', "Failure details: $([IO.Path]::Combine($run, 'failures.log'))")
        [IO.File]::ReadAllText([IO.Path]::Combine($run, 'failures.log')) | Should -BeExactly "[FAILED] a.bare`n"
    }
}

Describe 'Write-QuietScriptsTestFailureSummary' {
    BeforeAll {
        $script:summaryLines = [Collections.Generic.List[string]]::new()
        $script:printSummary = { param($Report, [int]$Limit = 20)
            $summaryLines.Clear()
            Mock Write-Host -ModuleName 'Invoke-ScriptsTests' { $script:summaryLines.Add([string]$Object) }
            & $runnerModule { param($report, $limit) Write-QuietScriptsTestFailureSummary -Report $report -FailuresLog 'run/failures.log' -Limit $limit } $Report $Limit
            , @($summaryLines)
        }
        # A report as the launcher reads it back from report.json.
        $script:readBack = { param([object[]]$Failures) ([ordered]@{ Failed = $Failures.Count; Failures = $Failures } | ConvertTo-Json -Depth 4 | ConvertFrom-Json) }
    }

    It 'prints nothing for <Case>' -ForEach @(
        @{ Case = 'no report'; Report = $null }
        @{ Case = 'a report without failures'; Report = [pscustomobject]@{ Failed = 0 } }
        @{ Case = 'an empty failure list'; Report = [pscustomobject]@{ Failed = 1; Failures = @() } }
        @{ Case = 'a list of null entries'; Report = [pscustomobject]@{ Failed = 1; Failures = @($null) } }
    ) {
        (& $printSummary $Report).Count | Should -Be 0
    }

    It 'lists each failure with its file name and the first line of its message, then the log' {
        $report = & $readBack @(
            [ordered]@{ Name = 'a.one'; File = '/workspace/test/scripts/unit/A.Tests.ps1'; Message = "Expected 2, but got 1.`r`nat line 3"; StackTrace = 'stack' }
            [ordered]@{ Name = 'b'; File = ' '; Message = "  `n"; StackTrace = '' }
        )
        $printed = & $printSummary $report
        $printed | Should -Be @('Failures (2):', '[FAILED] a.one (A.Tests.ps1)', '  Expected 2, but got 1.', '[FAILED] b', 'Failure details: run/failures.log')
    }

    It 'reads a report that is a dictionary' {
        $printed = & $printSummary @{ Failures = @(@{ Name = 'd.one'; File = 'D.Tests.ps1'; Message = 'boom' }) }
        $printed | Should -Be @('Failures (1):', '[FAILED] d.one (D.Tests.ps1)', '  boom', 'Failure details: run/failures.log')
    }

    It 'prints at most <Limit> failures and says how many more the log holds' -ForEach @(
        @{ Limit = 1; Count = 3; More = '… and 2 more' }
        @{ Limit = 2; Count = 3; More = '… and 1 more' }
        @{ Limit = 3; Count = 3; More = $null }
    ) {
        $report = & $readBack @(foreach ($index in 1..$Count) { [ordered]@{ Name = "t.$index"; File = ''; Message = '' } })
        $printed = & $printSummary $report $Limit
        $printed[0] | Should -BeExactly "Failures ($Count):"
        @($printed | Where-Object { $_ -clike '`[FAILED`]*' }) | Should -Be @(foreach ($index in 1..$Limit) { "[FAILED] t.$index" })
        (@($printed | Where-Object { $_ -clike '…*' }) -join '|') | Should -BeExactly ([string]$More)
        $printed[-1] | Should -BeExactly 'Failure details: run/failures.log'
    }

    It 'takes a limit from 1 to 1000: <Limit>' -ForEach @(
        @{ Limit = 0; Accepted = $false }
        @{ Limit = 1000; Accepted = $true }
        @{ Limit = 1001; Accepted = $false }
    ) {
        $report = & $readBack @([ordered]@{ Name = 't.1'; File = ''; Message = '' })
        if ($Accepted) { $printed = & $printSummary $report $Limit; $printed | Should -Be @('Failures (1):', '[FAILED] t.1', 'Failure details: run/failures.log') }
        else { { & $printSummary $report $Limit } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Write-QuietScriptsTestFailureSummary' }
    }

    It 'cuts a message line longer than 200 characters' {
        $printed = & $printSummary (& $readBack @([ordered]@{ Name = 'long'; File = ''; Message = ('x' * 200) + 'y' }))
        $printed[2] | Should -BeExactly ('  ' + ('x' * 200) + '…')
        (& $printSummary (& $readBack @([ordered]@{ Name = 'fits'; File = ''; Message = ('x' * 200) })))[2] | Should -BeExactly ('  ' + ('x' * 200))
    }

    It 'defaults to twenty failures' {
        $report = & $readBack @(foreach ($index in 1..21) { [ordered]@{ Name = "t.$index"; File = ''; Message = '' } })
        $summaryLines.Clear()
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' { $script:summaryLines.Add([string]$Object) }
        & $runnerModule { param($report) Write-QuietScriptsTestFailureSummary -Report $report -FailuresLog 'log' } $report
        @($summaryLines | Where-Object { $_ -clike '`[FAILED`]*' }).Count | Should -Be 20
        $summaryLines | Should -Contain '… and 1 more'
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
Describe 'Resolve-QuietScriptsTestEngine' {
    BeforeAll {
        function New-EngineWorkspace([string]$Name, [switch]$NoManifest) {
            $root = [IO.Path]::Combine($TestDrive, $Name)
            $module = [IO.Path]::Combine($root, 'src', 'Core', 'src', 'Quietly')
            [void][IO.Directory]::CreateDirectory($module)
            if (!$NoManifest) {
                [IO.File]::WriteAllText([IO.Path]::Combine($module, 'Quietly.psd1'), "@{ ModuleVersion = '1.0.0'; PrivateData = @{ Quietly = @{ BuildProjects = @(@{ Project = 'engine/E.csproj'; Outputs = @{ 'net11.0' = 'lib/engine'; 'net12.0' = 'lib/next' } }, @{ Project = 'other/O.csproj'; Outputs = @{ 'net11.0' = 'lib/other' } }) } } }`n")
            }
            # The resolver returns the full path, with the platform's separators.
            [pscustomobject]@{ Root = $root; Manifest = [IO.Path]::Combine($module, 'Quietly.psd1') }
        }
    }

    It 'returns the Core manifest when every declared build output is current' {
        $workspace = New-EngineWorkspace 'current'
        $script:checked = [Collections.Generic.List[string]]::new()
        Mock Test-QuietBuildManifest -ModuleName 'Invoke-ScriptsTests' { $script:checked.Add($WorkspaceRoot + '|' + $Output); [pscustomobject]@{} }
        $engine = Resolve-QuietScriptsTestEngine -WorkspaceRoot $workspace.Root
        $engine.Manifest | Should -BeExactly $workspace.Manifest
        $engine.Reason | Should -BeNullOrEmpty
        @($script:checked | Sort-Object -CaseSensitive) | Should -Be @(
            ($workspace.Root + '|src/Core/src/Quietly/lib/engine'),
            ($workspace.Root + '|src/Core/src/Quietly/lib/next'),
            ($workspace.Root + '|src/Core/src/Quietly/lib/other'))
    }

    It 'runs without the engine, and says why, when one build output is stale' {
        $workspace = New-EngineWorkspace 'stale'
        Mock Test-QuietBuildManifest -ModuleName 'Invoke-ScriptsTests' { if ($Output.EndsWith('/lib/other')) { throw 'BuildManifestStale: lib/other' } }
        $engine = Resolve-QuietScriptsTestEngine -WorkspaceRoot $workspace.Root
        $engine.Manifest | Should -BeNullOrEmpty
        $engine.Reason | Should -BeExactly 'BuildManifestStale: lib/other'
    }

    It 'runs without the engine when the checkout has no Core manifest' {
        $workspace = New-EngineWorkspace 'missing' -NoManifest
        Mock Test-QuietBuildManifest -ModuleName 'Invoke-ScriptsTests' { throw 'not reached' }
        $engine = Resolve-QuietScriptsTestEngine -WorkspaceRoot $workspace.Root
        $engine.Manifest | Should -BeNullOrEmpty
        $engine.Reason | Should -BeExactly 'CoreManifestMissing'
        Should -Invoke Test-QuietBuildManifest -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }
}

Describe 'Invoke-QuietScriptsTestQuietLauncher' {
    BeforeAll {
        # A stand-in engine: its Invoke-Quietly feeds the scripted child lines to the launcher's callbacks.
        $script:engineDirectory = [IO.Path]::Combine($TestDrive, 'fake-engine')
        [void][IO.Directory]::CreateDirectory($script:engineDirectory)
        $script:engineManifest = [IO.Path]::Combine($script:engineDirectory, 'FakeEngine.psm1')
        [IO.File]::WriteAllText($script:engineManifest, @(
            'function Invoke-Quietly {'
            '    param([string]$Mode, [switch]$AsObject, [string]$Context, [string]$WorkingDirectory, [int]$TimeoutSeconds, [string]$RecordDelimiter, [int]$MaxRecordBytes, $Data, [scriptblock]$Output, [scriptblock]$Complete, [string]$FilePath, [string[]]$ArgumentList)'
            '    [AppDomain]::CurrentDomain.SetData(''QuietLauncherCall'', [pscustomobject]@{ Mode = $Mode; AsObject = [bool]$AsObject; Context = $Context; WorkingDirectory = $WorkingDirectory; TimeoutSeconds = $TimeoutSeconds; RecordDelimiter = $RecordDelimiter; MaxRecordBytes = $MaxRecordBytes; FilePath = $FilePath; ArgumentList = $ArgumentList })'
            '    $runtime = [pscustomobject]@{ Data = $Data }'
            '    foreach ($record in [AppDomain]::CurrentDomain.GetData(''QuietLauncherRecords'')) { & $Output ([pscustomobject]$record) $runtime }'
            '    [pscustomobject]@{ Outcome = [AppDomain]::CurrentDomain.GetData(''QuietLauncherOutcome''); Data = (& $Complete $runtime) }'
            '}'
        ) -join "`n")
        function Invoke-Launcher([string]$Name, [string]$EngineManifest = $script:engineManifest, [scriptblock]$Prepare = {}) {
            $run = [IO.Path]::Combine($TestDrive, $Name)
            [void][IO.Directory]::CreateDirectory($run)
            $requestPath = [IO.Path]::Combine($run, 'request.json')
            [IO.File]::WriteAllText($requestPath, (ConvertTo-Json -InputObject ([ordered]@{ EngineManifest = $EngineManifest; TimeoutSeconds = 321; WorkspaceRoot = $TestDrive; RunDirectory = $run })))
            & $Prepare $run
            $out = [IO.StringWriter]::new(); $err = [IO.StringWriter]::new()
            $previousOut = [Console]::Out; $previousError = [Console]::Error
            try {
                [Console]::SetOut($out); [Console]::SetError($err)
                Invoke-QuietScriptsTestQuietLauncher -RequestPath $requestPath
            } finally { [Console]::SetOut($previousOut); [Console]::SetError($previousError) }
            [pscustomobject]@{
                Run = $run; RequestPath = $requestPath
                OutText = $out.ToString()
                Out = @($out.ToString().Split([Environment]::NewLine, [StringSplitOptions]::RemoveEmptyEntries))
                Error = @($err.ToString().Split([Environment]::NewLine, [StringSplitOptions]::RemoveEmptyEntries))
                Status = [IO.Path]::Combine($run, 'status.json')
            }
        }
    }
    AfterEach {
        Remove-Module FakeEngine -ErrorAction SilentlyContinue
        foreach ($name in 'QuietLauncherCall', 'QuietLauncherRecords', 'QuietLauncherOutcome') { [AppDomain]::CurrentDomain.SetData($name, $null) }
    }

    It 'runs the item worker through the engine and relays only its parsed tests and its announcement' {
        [AppDomain]::CurrentDomain.SetData('QuietLauncherOutcome', 'Success')
        [AppDomain]::CurrentDomain.SetData('QuietLauncherRecords', @(
            @{ Stream = 'stdout'; Text = "Tests expected: 2`r`n" }, @{ Stream = 'stdout'; Text = 'Pester v6.0.0' }, @{ Stream = 'stdout'; Text = 'Describing Alpha' }
            @{ Stream = 'stdout'; Text = '  [+] first 3ms' }, @{ Stream = 'stderr'; Text = "child warning`n" }, @{ Stream = 'stdout'; Text = '  [-] second 4ms' }))
        $result = Invoke-Launcher 'relay'
        $result.Out | Should -BeExactly @('Tests expected: 2', "[$($symbols.Passed)][Alpha > first] 3ms", "[$($symbols.Failed)][Alpha > second] 4ms")
        $result.OutText | Should -BeExactly ((@('Tests expected: 2', "[$($symbols.Passed)][Alpha > first] 3ms", "[$($symbols.Failed)][Alpha > second] 4ms") -join [Environment]::NewLine) + [Environment]::NewLine) -Because 'a child line that parses to nothing writes no blank line'
        $result.Error | Should -Be @('child warning')
        [IO.File]::Exists($result.Status) | Should -BeFalse -Because 'a successful launcher leaves the status to the child'
        $call = [AppDomain]::CurrentDomain.GetData('QuietLauncherCall')
        $call.Mode, $call.AsObject, $call.Context, $call.WorkingDirectory, $call.TimeoutSeconds | Should -Be @('Script', $true, 'scripts-tests', $TestDrive, 321)
        $call.RecordDelimiter, $call.MaxRecordBytes | Should -Be @("`n", 1048576)
        $expected = & $script:runnerModule { param($module, $request) Get-QuietScriptsWorkerCommand -ModulePath $module -WorkerFunction 'Invoke-QuietScriptsTestWorker' -RequestPath $request } $script:libraryPath $result.RequestPath
        $call.FilePath | Should -BeExactly $expected.FilePath
        $call.ArgumentList | Should -Be $expected.ArgumentList
    }

    It 'reports an outcome other than Success and saves it when the child saved nothing' {
        [AppDomain]::CurrentDomain.SetData('QuietLauncherOutcome', 'TimedOut')
        [AppDomain]::CurrentDomain.SetData('QuietLauncherRecords', @())
        $result = Invoke-Launcher 'timed-out'
        $result.Error | Should -Be @('Invoke-Quietly outcome: TimedOut')
        (Get-Content -LiteralPath $result.Status -Raw | ConvertFrom-Json).Error | Should -BeExactly 'Invoke-Quietly outcome: TimedOut'
    }

    It 'reports an outcome that names Success in another case' {
        [AppDomain]::CurrentDomain.SetData('QuietLauncherOutcome', 'success')
        [AppDomain]::CurrentDomain.SetData('QuietLauncherRecords', @())
        $result = Invoke-Launcher 'lowercase-outcome'
        $result.Error | Should -Be @('Invoke-Quietly outcome: success')
    }

    It 'stops at the request it cannot read' {
        & $script:unreadable 'Invoke-QuietScriptsTestQuietLauncher' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
    }

    It 'reports an engine that cannot load and saves the reason' {
        $result = Invoke-Launcher 'no-engine' -EngineManifest ([IO.Path]::Combine($TestDrive, 'absent', 'Engine.psd1'))
        $result.Error.Count | Should -Be 1
        $result.Error[0] | Should -BeLike 'Quietly launcher: *'
        (Get-Content -LiteralPath $result.Status -Raw | ConvertFrom-Json).Error | Should -BeExactly $result.Error[0]
        $result.Out | Should -Be @()
    }

    It 'keeps what the child saved: <Case>' -ForEach @(
        @{ Case = 'its report'; File = 'report.json'; Text = '{"State":"Failed"}' }
        @{ Case = 'its own error'; File = 'status.json'; Text = '{"State":"Crash","Error":"WorkerCrashed"}' }
    ) {
        [AppDomain]::CurrentDomain.SetData('QuietLauncherOutcome', 'Failed')
        [AppDomain]::CurrentDomain.SetData('QuietLauncherRecords', @())
        $result = Invoke-Launcher ('kept-' + $File) -Prepare { param($run) [IO.File]::WriteAllText([IO.Path]::Combine($run, $File), $Text) }
        $result.Error | Should -Be @('Invoke-Quietly outcome: Failed')
        [IO.File]::ReadAllText([IO.Path]::Combine($result.Run, $File)) | Should -BeExactly $Text
        if ($File -ceq 'report.json') { [IO.File]::Exists($result.Status) | Should -BeFalse }
    }

    It 'saves its reason over a status that holds no error' {
        [AppDomain]::CurrentDomain.SetData('QuietLauncherOutcome', 'Failed')
        [AppDomain]::CurrentDomain.SetData('QuietLauncherRecords', @())
        $result = Invoke-Launcher 'blank-status' -Prepare { param($run) [IO.File]::WriteAllText([IO.Path]::Combine($run, 'status.json'), '{"State":"Running","Error":" "}') }
        (Get-Content -LiteralPath $result.Status -Raw | ConvertFrom-Json).Error | Should -BeExactly 'Invoke-Quietly outcome: Failed'
    }
}

Describe 'Resolve-QuietScriptsTestLocation' {
    BeforeAll {
        function New-Configuration([string]$Location = 'auto', [string]$Image = '', [string]$Runtime = 'auto') {
            [pscustomobject]@{ Runtime = $Runtime; ScriptsTestsLocation = $Location; ScriptsTestsImage = $Image; ScriptsTestsQuietly = 'auto' }
        }
    }
    BeforeEach {
        Mock Get-QuietContainerScriptsTestsImage -ModuleName 'Invoke-ScriptsTests' { 'sdk:alpine' }
        Mock Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Engine = 'podman'; Reason = $null } }
        Mock Invoke-QuietContainerScriptsTestsProcess -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Outcome = 'Success'; Lines = @('sha256:x') } }
    }

    It 'stays on the host for location host, without probing' {
        $placement = Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'host') -WorkspaceRoot 'w'
        $placement.Engine | Should -BeNullOrEmpty
        $placement.Reason | Should -BeExactly 'location: host'
        $placement.Image | Should -BeNullOrEmpty
        $placement.Pull | Should -BeFalse -Because 'a host run pulls no image'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'lets an explicit location override the configuration' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container') -Location 'Host' -WorkspaceRoot 'w').Reason | Should -BeExactly 'location: host'
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'host') -Location 'container' -WorkspaceRoot 'w').Engine | Should -BeExactly 'podman'
    }

    It 'takes an explicit auto over the configuration' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'host') -Location 'auto' -WorkspaceRoot 'w' -Headless).Reason | Should -BeExactly 'a -Headless run stays on its host'
    }

    It 'runs in a container when asked, pulling a missing image' {
        $placement = Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container' -Runtime 'docker') -WorkspaceRoot 'w' -Headless
        $placement.Engine, $placement.Image, $placement.Pull | Should -Be @('podman', 'sdk:alpine', $true)
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Runtime -ceq 'docker' -and $WorkspaceRoot -ceq 'w' }
        Should -Invoke Invoke-QuietContainerScriptsTestsProcess -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'uses the configured image' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container' 'my/image:1') -WorkspaceRoot 'w').Image | Should -BeExactly 'my/image:1'
        Should -Invoke Get-QuietContainerScriptsTestsImage -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'fails when a container is asked and no runtime is found' {
        Mock Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Engine = $null; Reason = 'runtime: none' } }
        { Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container') -WorkspaceRoot 'w' } | Should -Throw -ExpectedMessage 'ScriptsTestContainerUnavailable: runtime: none'
    }

    It 'stays on the host for auto when no runtime is found' {
        Mock Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Engine = $null; Reason = 'QuietVirtEngineUnavailable: x' } }
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w').Reason | Should -BeExactly 'QuietVirtEngineUnavailable: x'
    }

    It 'keeps a headless run on its host for auto, without probing' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w' -Headless).Reason | Should -BeExactly 'a -Headless run stays on its host'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'runs an interactive auto run in a container when the image is local, without pulling' {
        $placement = Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w'
        $placement.Engine, $placement.Image, $placement.Pull | Should -Be @('podman', 'sdk:alpine', $false)
        Should -Invoke Invoke-QuietContainerScriptsTestsProcess -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $FilePath -ceq 'podman' -and ($Arguments -join ' ') -ceq 'image inspect --format {{.Id}} sdk:alpine' -and $WorkingDirectory -ceq 'w' -and $TimeoutSeconds -eq 30 }
    }

    It 'stays on the host for auto when the image is not local' {
        Mock Invoke-QuietContainerScriptsTestsProcess -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Outcome = 'Failed'; Lines = @() } }
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w').Reason | Should -BeExactly 'image not local: sdk:alpine'
    }

    It 'keeps a host-only run on the host for auto and refuses it a container' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w' -HostOnly 'a name selection').Reason | Should -BeExactly 'a name selection'
        { Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container') -WorkspaceRoot 'w' -HostOnly 'a name selection' } | Should -Throw -ExpectedMessage 'ScriptsTestContainerUnsupported: a name selection'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }
}

Describe 'Get-QuietScriptsTestSkippedSelection' {
    It 'selects the skipped tests by file and escaped full name' {
        $report = [IO.Path]::Combine($TestDrive, 'skipped-report.json')
        [IO.File]::WriteAllText($report, (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ Cases = @(
                        [ordered]@{ Name = 'B.skips [here]*'; Result = 'Skipped'; File = '/workspace/test/scripts/unit/lib/B.Tests.ps1' }
                        [ordered]@{ Name = 'A.passes'; Result = 'Passed'; File = '/workspace/test/scripts/unit/lib/A.Tests.ps1' }
                        [ordered]@{ Name = 'A.skips'; Result = 'Skipped'; File = 'C:\w\test\scripts\unit\lib\A.Tests.ps1' }
                        [ordered]@{ Name = 'B.again'; Result = 'Skipped'; File = '/workspace/test/scripts/unit/lib/B.Tests.ps1' }
                        [ordered]@{ Name = 'C.outside'; Result = 'Skipped'; File = '/elsewhere/C.Tests.ps1' }
                        [ordered]@{ Name = ''; Result = 'Skipped'; File = '/workspace/test/scripts/unit/D.Tests.ps1' }
                        [ordered]@{ Name = 'E.at the root'; Result = 'Skipped'; File = '/test/scripts/unit/E.Tests.ps1' }
                        # Pester writes Skipped exactly: another case is no result of its own.
                        [ordered]@{ Name = 'F.lowercase'; Result = 'skipped'; File = '/workspace/test/scripts/unit/F.Tests.ps1' }
                        'not a case'
                    ) })))
        $selection = Get-QuietScriptsTestSkippedSelection -ReportPath $report
        $selection.Path | Should -Be @('unit/E.Tests.ps1', 'unit/lib/A.Tests.ps1', 'unit/lib/B.Tests.ps1')
        $selection.FullNameFilter | Should -Be @('B.skips `[here`]`*', 'A.skips', 'B.again', 'E.at the root')
    }

    It 'selects nothing from a <Case>' -ForEach @(@{ Case = 'missing report'; Text = $null }, @{ Case = 'unreadable report'; Text = '{' }, @{ Case = 'report without cases'; Text = '{"State":"Crash"}' }, @{ Case = 'list document'; Text = '[1]' }) {
        $report = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.json')
        if ($null -ne $Text) { [IO.File]::WriteAllText($report, $Text) }
        $selection = Get-QuietScriptsTestSkippedSelection -ReportPath $report
        $selection.Path.Count + $selection.FullNameFilter.Count | Should -Be 0
    }
}

Describe 'Invoke-QuietScriptsTestsInContainer' {
    BeforeEach {
        $script:fixture = New-RunnerFixture
        $script:guestState = 'Success'
        $script:guestCases = @([ordered]@{ Name = 'W.windows only'; Result = 'Skipped'; File = '/workspace/test/scripts/unit/W.Tests.ps1' })
        $script:hostState = 'Success'
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' {}
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $true }
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest')
            [void][IO.Directory]::CreateDirectory($guest)
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ Cases = $script:guestCases })))
            [pscustomobject]@{ State = $script:guestState; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ State = $script:guestState; Passed = 5; Failed = $(if ($script:guestState -ceq 'Success') { 0 } else { 1 }); Skipped = 1; Partial = $true; Seed = 99 } }
        }
        Mock Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ State = $script:hostState; Passed = 1; Failed = $(if ($script:hostState -ceq 'Success') { 0 } else { 1 }); Incomplete = $false } }
        $script:placement = [pscustomobject]@{ Engine = 'podman'; Image = 'sdk:alpine'; Pull = $false; Reason = $null }
        $script:invokeContainer = { param([hashtable]$Extra = @{}) Invoke-QuietScriptsTestsInContainer -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Placement $placement -RunDirectory $fixture.Run @Extra }
    }

    It 'runs the selection in the container, then the tests it skipped on the Windows host' {
        $result = & $invokeContainer @{ Kind = 'Unit'; Path = @('unit\lib\', 'unit/W.Tests.ps1'); Seed = 0; Coverage = $true; Headless = $true; TimeoutSeconds = 7200; ThrottleLimit = 3; Quietly = 'off'; NoDefenderExclusion = $true; AllowElevationPrompt = $true; Offline = $true }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter {
            $Image -ceq 'sdk:alpine' -and $ContainerRuntime -ceq 'podman' -and !$Pull -and $Kind -ceq 'Unit' -and ($Path -join ',') -ceq 'unit/lib,unit/W.Tests.ps1' -and $Coverage -and $SkipBuild -and $TimeoutSeconds -eq 6600 -and $ThrottleLimit -eq 3 -and !$Monitor -and
            $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']
        }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter {
            ($Path -join ',') -ceq 'unit/W.Tests.ps1' -and ($FullNameFilter -join ',') -ceq 'W.windows only' -and $Seed -eq 99 -and !$Coverage -and $Headless -and $Offline -and $NoDefenderExclusion -and $AllowElevationPrompt -and
            $ThrottleLimit -eq 3 -and $Quietly -ceq 'off' -and $TimeoutSeconds -eq 7200 -and $RunDirectory -ceq ([IO.Path]::Combine($fixture.Run, 'host')) -and $Kind -ceq 'Unit'
        }
        $result.State | Should -BeExactly 'Success'
        $result.Passed, $result.Failed | Should -Be @(6, 0) -Because 'the counts add up both runs'
        $result.Location | Should -BeExactly 'Container'
        $result.Container.Passed | Should -Be 5
        $result.Host.Passed | Should -Be 1
        $result.Partial | Should -BeTrue
        $result.Seed | Should -Be 99
        $result.Report | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'guest', 'report.json'))
        $result.Incomplete | Should -BeFalse
        $result.ExitCode | Should -Be 0
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Location: container (podman, sdk:alpine)' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Container: Success, 5 passed, 0 failed, 1 skipped' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Host: 1 test(s) the container skipped run on this Windows host' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Build: skipped, no selected test requires the engine' }
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -ParameterFilter { "$Object" -clike 'Container failure details:*' } -Because 'a guest without failures saves no failures.log'
    }

    It 'runs every kind for 1800 seconds with automatic workers and an automatic Quietly when nothing else is asked' {
        $null = & $invokeContainer
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'All' -and $TimeoutSeconds -eq 1800 -and $ThrottleLimit -eq 0 }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'All' -and $TimeoutSeconds -eq 1800 -and $ThrottleLimit -eq 0 -and $Quietly -ceq 'auto' }
    }

    It 'takes a throttle limit from 0 to 64: <Limit>' -ForEach @(
        @{ Limit = -1; Accepted = $false }
        @{ Limit = 0; Accepted = $true }
        @{ Limit = 64; Accepted = $true }
        @{ Limit = 65; Accepted = $false }
    ) {
        if ($Accepted) {
            $null = & $invokeContainer @{ ThrottleLimit = $Limit }
            Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $ThrottleLimit -eq $Limit }
        } else {
            { & $invokeContainer @{ ThrottleLimit = $Limit } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptsTestsInContainer'
            Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
        }
    }

    It 'sends the integration kind to the container' {
        $null = & $invokeContainer @{ Kind = 'Integration' }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'Integration' }
    }

    It 'refuses a Quietly setting in another case, which would otherwise skip the build that on requires' {
        { & $invokeContainer @{ Quietly = 'ON' } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptsTestsInContainer'
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'points at the host copy of the failures.log the guest saved' {
        $script:guestState = 'Failed'
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest')
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($guest, 'failures.log')) -Text "[FAILED] a.breaks`n"
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), '{"Cases":[]}')
            [pscustomobject]@{ State = 'Failed'; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ State = 'Failed'; Passed = 5; Failed = 1; Skipped = 0; Partial = $false; Seed = 99 } }
        }
        $null = & $invokeContainer
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { "$Object" -ceq ('Container failure details: ' + [IO.Path]::Combine($script:fixture.Run, 'guest', 'failures.log')) }
    }

    It 'builds in the container when <Case>' -ForEach @(
        @{ Case = 'the run must use Quietly'; Quietly = 'on'; Header = $false }
        @{ Case = 'a selected test drives the built engine'; Quietly = 'auto'; Header = $true }
    ) {
        if ($Header) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'integration', 'B.Tests.ps1')) -Text "#ScriptsImpact: RequiresBuild`nDescribe 'b' { }`n" }
        $null = & $invokeContainer @{ Kind = 'All'; Quietly = $Quietly }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { !$SkipBuild -and $Monitor } -Because 'a run that is not headless watches its container'
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -ParameterFilter { "$Object" -like 'Build: *' }
    }

    It 'sends every path of a comma-joined -Path to the container' {
        $null = & $invokeContainer @{ Path = @('unit\A.Tests.ps1, integration/B.Tests.ps1', 'unit/') }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { ($Path -join '|') -ceq 'unit/A.Tests.ps1|integration/B.Tests.ps1|unit' }
    }

    It 'fails when the host run fails after a successful container run' {
        $script:hostState = 'Failed'
        $result = & $invokeContainer
        $result.State | Should -BeExactly 'Failed'
        $result.Passed, $result.Failed | Should -Be @(6, 1)
        $result.ExitCode | Should -Be 1
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { !$AllowElevationPrompt -and !$NoDefenderExclusion } -Because 'a host run asks for elevation only when told to'
        $result.Partial | Should -BeTrue -Because 'the guest report is partial even when the run selects every test'
    }

    It 'reports an incomplete host run as incomplete' {
        Mock Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ State = 'Timeout'; Passed = 0; Failed = 0; Incomplete = $true } }
        $result = & $invokeContainer
        $result.Incomplete | Should -BeTrue
        $result.State | Should -BeExactly 'Timeout'
    }

    It 'keeps a guest state that names Success in another case over a failed host run' {
        $script:guestState = 'success'
        $script:hostState = 'Failed'
        $result = & $invokeContainer
        $result.State | Should -BeExactly 'success'
        $result.ExitCode | Should -Be 1
    }

    It 'keeps the container failure first when both runs fail' {
        $script:guestState = 'Crash'
        $script:hostState = 'Failed'
        (& $invokeContainer).State | Should -BeExactly 'Crash'
    }

    It 'runs nothing on a host that is not Windows' {
        Mock Test-QuietScriptsTestsWindowsHost -ModuleName 'Invoke-ScriptsTests' { $false }
        $result = & $invokeContainer
        $result.Host | Should -BeNullOrEmpty
        $result.Passed | Should -Be 5
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'runs nothing on the host when the container skipped nothing' {
        $script:guestCases = @([ordered]@{ Name = 'A.passes'; Result = 'Passed'; File = '/workspace/test/scripts/unit/A.Tests.ps1' })
        (& $invokeContainer).Host | Should -BeNullOrEmpty
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly
    }

    It 'reports a container run without report as incomplete, with its error' {
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ State = 'Crash'; Error = 'ContainerScriptsTestsCreateFailed'; RunDirectory = $RunDirectory; Report = $null } }
        $result = & $invokeContainer
        $result.State | Should -BeExactly 'Crash'
        $result.Incomplete | Should -BeTrue
        $result.Passed, $result.Failed | Should -Be @(0, 0)
        Should -Invoke Write-Host -ModuleName 'Invoke-ScriptsTests' -ParameterFilter { "$Object" -ceq 'Container: Crash (ContainerScriptsTestsCreateFailed)' }
    }

    It 'reuses the seed given when the guest records none' {
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'Invoke-ScriptsTests' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest'); [void][IO.Directory]::CreateDirectory($guest)
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ Cases = $script:guestCases })))
            [pscustomobject]@{ State = 'Success'; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ Passed = 1; Failed = 0; Skipped = 1; Partial = $false; Seed = $null } }
        }
        $null = & $invokeContainer @{ Seed = 12 }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $Seed -eq 12 }
    }
}
