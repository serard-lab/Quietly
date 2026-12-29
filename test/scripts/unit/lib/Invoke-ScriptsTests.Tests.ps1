#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'Invoke-ScriptsTests'
    $script:workersPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($runnerModule.Path), 'ScriptsTestWorkers.psm1')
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
        $script:fixture = New-QuietTestRunnerFixture -Root $TestDrive
        $script:workerState = 'Success'
        $script:workerReport = @{ Incomplete = $false }
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' {}
        Mock Write-QuietScriptsTestFailureSummary -ModuleName 'Invoke-ScriptsTests' {}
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
            $ModulePath -ceq $script:workersPath -and $WorkerFunction -ceq 'Invoke-QuietScriptsParallelTestWorker' -and $Headless -and $TimeoutSeconds -eq 77 -and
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
        Mock Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' { [pscustomobject]@{ Manifest = $null; Reason = 'fixture' } }
        Mock Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' { 1 }
        $run = { Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run -ThrottleLimit $Limit }
        if ($Accepted) {
            $null = & $run
            Should -Invoke Get-QuietScriptsTestWorkerCount -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter { $ThrottleLimit -eq $Limit }
        } else {
            $run | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeScriptsTests'
            # Get-QuietScriptsTestWorkerCount has the same range, and its refusal carries this function's name too.
            Should -Invoke Resolve-QuietScriptsTestEngine -ModuleName 'Invoke-ScriptsTests' -Times 0 -Exactly -Because 'the value is refused before the run starts'
        }
    }

    It 'lists the failures of the saved report itself once the worker has ended' {
        $script:workerState = 'Failed'
        $script:workerReport = [ordered]@{ Incomplete = $false; Failures = @([ordered]@{ Name = 'a.breaks'; File = 'unit/A.Tests.ps1'; Message = 'Expected 2, but got 1.'; StackTrace = 'stack' }) }
        $result = Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Seed 1 -Headless -RunDirectory $fixture.Run
        $result.State | Should -BeExactly 'Failed'
        Should -Invoke Write-QuietScriptsTestFailureSummary -ModuleName 'Invoke-ScriptsTests' -Times 1 -Exactly -ParameterFilter {
            $FailuresLog -ceq [IO.Path]::Combine([IO.Path]::GetFullPath($script:fixture.Run), 'failures.log') -and
            @($Report.Failures).Count -eq 1 -and $Report.Failures[0].Name -ceq 'a.breaks' -and $Report.Failures[0].Message -ceq 'Expected 2, but got 1.'
        }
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
        $script:fixture = New-QuietTestRunnerFixture -Root $TestDrive
        Mock Write-Host -ModuleName 'Invoke-ScriptsTests' {}
        Mock Write-QuietScriptsTestFailureSummary -ModuleName 'Invoke-ScriptsTests' {}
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
