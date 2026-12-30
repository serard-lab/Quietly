#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestLocation'
}

Describe 'Resolve-QuietScriptsTestLocation' {
    BeforeAll {
        function New-Configuration([string]$Location = 'auto', [string]$Image = '', [string]$Runtime = 'auto') {
            [pscustomobject]@{ Runtime = $Runtime; ScriptsTestsLocation = $Location; ScriptsTestsImage = $Image; ScriptsTestsQuietly = 'auto' }
        }
    }
    BeforeEach {
        Mock Get-QuietContainerScriptsTestsImage -ModuleName 'ScriptsTestLocation' { 'sdk:alpine' }
        Mock Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ Engine = 'podman'; Reason = $null } }
        Mock Invoke-QuietContainerScriptsTestsProcess -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ Outcome = 'Success'; Lines = @('sha256:x') } }
    }

    It 'stays on the host for location host, without probing' {
        $placement = Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'host') -WorkspaceRoot 'w'
        $placement.Engine | Should -BeNullOrEmpty
        $placement.Reason | Should -BeExactly 'location: host'
        $placement.Image | Should -BeNullOrEmpty
        $placement.Pull | Should -BeFalse -Because 'a host run pulls no image'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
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
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $Runtime -ceq 'docker' -and $WorkspaceRoot -ceq 'w' }
        Should -Invoke Invoke-QuietContainerScriptsTestsProcess -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'uses the configured image' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container' 'my/image:1') -WorkspaceRoot 'w').Image | Should -BeExactly 'my/image:1'
        Should -Invoke Get-QuietContainerScriptsTestsImage -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'fails when a container is asked and no runtime is found' {
        Mock Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ Engine = $null; Reason = 'runtime: none' } }
        { Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container') -WorkspaceRoot 'w' } | Should -Throw -ExpectedMessage 'ScriptsTestContainerUnavailable: runtime: none'
    }

    It 'stays on the host for auto when no runtime is found' {
        Mock Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ Engine = $null; Reason = 'QuietVirtEngineUnavailable: x' } }
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w').Reason | Should -BeExactly 'QuietVirtEngineUnavailable: x'
    }

    It 'keeps a headless run on its host for auto, without probing' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w' -Headless).Reason | Should -BeExactly 'a -Headless run stays on its host'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'runs an interactive auto run in a container when the image is local, without pulling' {
        $placement = Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w'
        $placement.Engine, $placement.Image, $placement.Pull | Should -Be @('podman', 'sdk:alpine', $false)
        Should -Invoke Invoke-QuietContainerScriptsTestsProcess -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $FilePath -ceq 'podman' -and ($Arguments -join ' ') -ceq 'image inspect --format {{.Id}} sdk:alpine' -and $WorkingDirectory -ceq 'w' -and $TimeoutSeconds -eq 30 }
    }

    It 'stays on the host for auto when the image is not local' {
        Mock Invoke-QuietContainerScriptsTestsProcess -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ Outcome = 'Failed'; Lines = @() } }
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w').Reason | Should -BeExactly 'image not local: sdk:alpine'
    }

    It 'keeps a host-only run on the host for auto and refuses it a container' {
        (Resolve-QuietScriptsTestLocation -Configuration (New-Configuration) -WorkspaceRoot 'w' -HostOnly 'a name selection').Reason | Should -BeExactly 'a name selection'
        { Resolve-QuietScriptsTestLocation -Configuration (New-Configuration 'container') -WorkspaceRoot 'w' -HostOnly 'a name selection' } | Should -Throw -ExpectedMessage 'ScriptsTestContainerUnsupported: a name selection'
        Should -Invoke Resolve-QuietContainerRuntime -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }
}

Describe 'Test-QuietScriptsTestLocationWindowsHost' {
    It 'tells whether this process runs on Windows' {
        & $script:runnerModule { Test-QuietScriptsTestLocationWindowsHost } | Should -Be $IsWindows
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
        $script:fixture = New-QuietTestRunnerFixture -Root $TestDrive
        $script:guestState = 'Success'
        $script:guestCases = @([ordered]@{ Name = 'W.windows only'; Result = 'Skipped'; File = '/workspace/test/scripts/unit/W.Tests.ps1' })
        $script:hostState = 'Success'
        Mock Write-Host -ModuleName 'ScriptsTestLocation' {}
        Mock Test-QuietScriptsTestLocationWindowsHost -ModuleName 'ScriptsTestLocation' { $true }
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest')
            [void][IO.Directory]::CreateDirectory($guest)
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ Cases = $script:guestCases })))
            [pscustomobject]@{ State = $script:guestState; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ State = $script:guestState; Passed = 5; Failed = $(if ($script:guestState -ceq 'Success') { 0 } else { 1 }); Skipped = 1; Partial = $true; Seed = 99 } }
        }
        Mock Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ State = $script:hostState; Passed = 1; Failed = $(if ($script:hostState -ceq 'Success') { 0 } else { 1 }); Incomplete = $false } }
        $script:placement = [pscustomobject]@{ Engine = 'podman'; Image = 'sdk:alpine'; Pull = $false; Reason = $null }
        $script:invokeContainer = { param([hashtable]$Extra = @{}) Invoke-QuietScriptsTestsInContainer -WorkspaceRoot $fixture.Root -TestsRoot $fixture.Tests -ScriptsRoot $fixture.Scripts -Placement $placement -RunDirectory $fixture.Run @Extra }
    }

    It 'runs the selection in the container, then the tests it skipped on the Windows host' {
        $result = & $invokeContainer @{ Kind = 'Unit'; Path = @('unit\lib\', 'unit/W.Tests.ps1'); Seed = 0; Coverage = $true; Headless = $true; TimeoutSeconds = 7200; ThrottleLimit = 3; Quietly = 'off'; NoDefenderExclusion = $true; AllowElevationPrompt = $true; Offline = $true }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter {
            $Image -ceq 'sdk:alpine' -and $ContainerRuntime -ceq 'podman' -and !$Pull -and $Kind -ceq 'Unit' -and ($Path -join ',') -ceq 'unit/lib,unit/W.Tests.ps1' -and $Coverage -and $SkipBuild -and $TimeoutSeconds -eq 6600 -and $ThrottleLimit -eq 3 -and !$Monitor -and
            $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']
        }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter {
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
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -ParameterFilter { "$Object" -ceq 'Location: container (podman, sdk:alpine)' }
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -ParameterFilter { "$Object" -ceq 'Container: Success, 5 passed, 0 failed, 1 skipped' }
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -ParameterFilter { "$Object" -ceq 'Host: 1 test(s) the container skipped run on this Windows host' }
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -ParameterFilter { "$Object" -ceq 'Build: skipped, no selected test requires the engine' }
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly -ParameterFilter { "$Object" -clike 'Container failure details:*' } -Because 'a guest without failures saves no failures.log'
    }

    It 'runs every kind for 1800 seconds with automatic workers and an automatic Quietly when nothing else is asked' {
        $null = & $invokeContainer
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'All' -and $TimeoutSeconds -eq 1800 -and $ThrottleLimit -eq 0 }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'All' -and $TimeoutSeconds -eq 1800 -and $ThrottleLimit -eq 0 -and $Quietly -ceq 'auto' }
    }

    It 'takes a throttle limit from 0 to 64: <Limit>' -ForEach @(
        @{ Limit = -1; Accepted = $false }
        @{ Limit = 0; Accepted = $true }
        @{ Limit = 64; Accepted = $true }
        @{ Limit = 65; Accepted = $false }
    ) {
        if ($Accepted) {
            $null = & $invokeContainer @{ ThrottleLimit = $Limit }
            Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $ThrottleLimit -eq $Limit }
        } else {
            { & $invokeContainer @{ ThrottleLimit = $Limit } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptsTestsInContainer'
            # Invoke-QuietContainerScriptsTests has the same range, and its refusal carries this function's name too.
            Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly -Because 'the value is refused before the run starts'
        }
    }

    It 'sends the integration kind to the container' {
        $null = & $invokeContainer @{ Kind = 'Integration' }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $Kind -ceq 'Integration' }
    }

    It 'refuses a Quietly setting in another case, which would otherwise skip the build that on requires' {
        { & $invokeContainer @{ Quietly = 'ON' } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptsTestsInContainer'
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'points at the host copy of the failures.log the guest saved' {
        $script:guestState = 'Failed'
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest')
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($guest, 'failures.log')) -Text "[FAILED] a.breaks`n"
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), '{"Cases":[]}')
            [pscustomobject]@{ State = 'Failed'; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ State = 'Failed'; Passed = 5; Failed = 1; Skipped = 0; Partial = $false; Seed = 99 } }
        }
        $null = & $invokeContainer
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { "$Object" -ceq ('Container failure details: ' + [IO.Path]::Combine($script:fixture.Run, 'guest', 'failures.log')) }
    }

    It 'builds in the container when <Case>' -ForEach @(
        @{ Case = 'the run must use Quietly'; Quietly = 'on'; Header = $false }
        @{ Case = 'a selected test drives the built engine'; Quietly = 'auto'; Header = $true }
    ) {
        if ($Header) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests, 'integration', 'B.Tests.ps1')) -Text "#ScriptsImpact: RequiresBuild`nDescribe 'b' { }`n" }
        $null = & $invokeContainer @{ Kind = 'All'; Quietly = $Quietly }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { !$SkipBuild -and $Monitor } -Because 'a run that is not headless watches its container'
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly -ParameterFilter { "$Object" -like 'Build: *' }
    }

    It 'sends every path of a comma-joined -Path to the container' {
        $null = & $invokeContainer @{ Path = @('unit\A.Tests.ps1, integration/B.Tests.ps1', 'unit/') }
        Should -Invoke Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { ($Path -join '|') -ceq 'unit/A.Tests.ps1|integration/B.Tests.ps1|unit' }
    }

    It 'fails when the host run fails after a successful container run' {
        $script:hostState = 'Failed'
        $result = & $invokeContainer
        $result.State | Should -BeExactly 'Failed'
        $result.Passed, $result.Failed | Should -Be @(6, 1)
        $result.ExitCode | Should -Be 1
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { !$AllowElevationPrompt -and !$NoDefenderExclusion } -Because 'a host run asks for elevation only when told to'
        $result.Partial | Should -BeTrue -Because 'the guest report is partial even when the run selects every test'
    }

    It 'reports an incomplete host run as incomplete' {
        Mock Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ State = 'Timeout'; Passed = 0; Failed = 0; Incomplete = $true } }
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
        Mock Test-QuietScriptsTestLocationWindowsHost -ModuleName 'ScriptsTestLocation' { $false }
        $result = & $invokeContainer
        $result.Host | Should -BeNullOrEmpty
        $result.Passed | Should -Be 5
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'runs nothing on the host when the container skipped nothing' {
        $script:guestCases = @([ordered]@{ Name = 'A.passes'; Result = 'Passed'; File = '/workspace/test/scripts/unit/A.Tests.ps1' })
        (& $invokeContainer).Host | Should -BeNullOrEmpty
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 0 -Exactly
    }

    It 'reports a container run without report as incomplete, with its error' {
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' { [pscustomobject]@{ State = 'Crash'; Error = 'ContainerScriptsTestsCreateFailed'; RunDirectory = $RunDirectory; Report = $null } }
        $result = & $invokeContainer
        $result.State | Should -BeExactly 'Crash'
        $result.Incomplete | Should -BeTrue
        $result.Passed, $result.Failed | Should -Be @(0, 0)
        Should -Invoke Write-Host -ModuleName 'ScriptsTestLocation' -ParameterFilter { "$Object" -ceq 'Container: Crash (ContainerScriptsTestsCreateFailed)' }
    }

    It 'reuses the seed given when the guest records none' {
        Mock Invoke-QuietContainerScriptsTests -ModuleName 'ScriptsTestLocation' {
            $guest = [IO.Path]::Combine($RunDirectory, 'guest'); [void][IO.Directory]::CreateDirectory($guest)
            [IO.File]::WriteAllText([IO.Path]::Combine($guest, 'report.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ Cases = $script:guestCases })))
            [pscustomobject]@{ State = 'Success'; Error = $null; RunDirectory = $RunDirectory; Report = [pscustomobject]@{ Passed = 1; Failed = 0; Skipped = 1; Partial = $false; Seed = $null } }
        }
        $null = & $invokeContainer @{ Seed = 12 }
        Should -Invoke Invoke-QuietScriptInvokeScriptsTests -ModuleName 'ScriptsTestLocation' -Times 1 -Exactly -ParameterFilter { $Seed -eq 12 }
    }
}
