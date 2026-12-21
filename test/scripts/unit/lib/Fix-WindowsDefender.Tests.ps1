#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $module = Import-QuietTestLibrary -Name Fix-WindowsDefender
    & $module {
        function script:Add-MpPreference {
            [CmdletBinding()]
            param([string[]]$ExclusionPath, [string[]]$ExclusionProcess, [string]$ExclusionExtension)
            throw 'UnexpectedDefenderWrite'
        }

        function script:Get-MpPreference { throw 'UnexpectedDefenderRead' }

        function script:Remove-MpPreference {
            [CmdletBinding()]
            param([string[]]$ExclusionPath)
            throw 'UnexpectedDefenderRemoval'
        }
    }
}

AfterAll {
    & $module {
        Remove-Item -LiteralPath 'Function:script:Add-MpPreference', 'Function:script:Get-MpPreference', 'Function:script:Remove-MpPreference'
    }
}

Describe 'Invoke-QuietScriptFixWindowsDefender' {
    BeforeEach {
        Mock -ModuleName Fix-WindowsDefender Test-Path { $false }
        Mock -ModuleName Fix-WindowsDefender Add-MpPreference {}
        Mock -ModuleName Fix-WindowsDefender Get-MpPreference {
            [pscustomobject]@{
                ExclusionPath = @('fixture-path')
                ExclusionProcess = @('fixture-process')
                ExclusionExtension = @('vhdx')
                OtherPreference = 'not selected'
            }
        }
        $previousUserProfile = $env:USERPROFILE
        $previousLocalAppData = $env:LOCALAPPDATA
        $previousAppData = $env:APPDATA
        $env:USERPROFILE = [IO.Path]::Combine($TestDrive, 'profile[1]')
        $env:LOCALAPPDATA = [IO.Path]::Combine($TestDrive, 'local')
        $env:APPDATA = [IO.Path]::Combine($TestDrive, 'roaming')
    }

    AfterEach {
        $env:USERPROFILE = $previousUserProfile
        $env:LOCALAPPDATA = $previousLocalAppData
        $env:APPDATA = $previousAppData
    }

    It 'adds only present literal paths plus the existing process and extension defaults' {
        $expectedPaths = @(
            'C:\code'
            [IO.Path]::Combine($env:USERPROFILE, 'source', 'repos')
            [IO.Path]::Combine($env:USERPROFILE, '.nuget', 'packages')
            [IO.Path]::Combine($env:USERPROFILE, '.vscode-insiders')
            [IO.Path]::Combine($env:LOCALAPPDATA, 'npm-cache')
            [IO.Path]::Combine($env:LOCALAPPDATA, 'Programs', 'Microsoft VS Code Insiders')
            [IO.Path]::Combine($env:APPDATA, 'Code - Insiders')
            [IO.Path]::Combine([IO.Path]::GetTempPath(), 'QuietCli2')
        )
        Mock -ModuleName Fix-WindowsDefender Test-Path { $true } -ParameterFilter { $LiteralPath -in $expectedPaths }

        $result = Invoke-QuietScriptFixWindowsDefender -Confirm:$false

        Should -Invoke -ModuleName Fix-WindowsDefender Test-Path -Exactly -Times 9
        Should -Invoke -ModuleName Fix-WindowsDefender Test-Path -Exactly -Times 1 -ParameterFilter {
            $LiteralPath -ceq 'C:\Program Files\dotnet'
        }
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 1 -ParameterFilter {
            ($ExclusionPath -join '|') -ceq ($expectedPaths -join '|') -and
                ($ExclusionProcess -join '|') -ceq 'dotnet.exe|MSBuild.exe|VBCSCompiler.exe|node.exe|code.exe|Code - Insiders.exe|git.exe|codex.exe|claude.exe' -and
                $ExclusionExtension -ceq 'vhdx' -and $ErrorAction -eq 'Stop'
        }
        Should -Invoke -ModuleName Fix-WindowsDefender Get-MpPreference -Exactly -Times 1
        $result.ExclusionPath | Should -Be 'fixture-path'
        $result.ExclusionProcess | Should -Be 'fixture-process'
        $result.ExclusionExtension | Should -Be 'vhdx'
        $result.PSObject.Properties.Name | Should -Not -Contain 'OtherPreference'
    }

    It 'omits the path argument when profile variables and candidate paths are absent' {
        $env:USERPROFILE = $null
        $env:LOCALAPPDATA = $null
        $env:APPDATA = $null

        $null = Invoke-QuietScriptFixWindowsDefender -Confirm:$false

        Should -Invoke -ModuleName Fix-WindowsDefender Test-Path -Exactly -Times 3
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 1 -ParameterFilter {
            $null -eq $ExclusionPath -and $ExclusionExtension -ceq 'vhdx' -and $ExclusionProcess.Count -eq 9
        }
    }

    It 'passes a single present path' {
        $env:USERPROFILE = $null
        $env:LOCALAPPDATA = $null
        $env:APPDATA = $null
        Mock -ModuleName Fix-WindowsDefender Test-Path { $true } -ParameterFilter { $LiteralPath -ceq 'C:\Program Files\dotnet' }

        $null = Invoke-QuietScriptFixWindowsDefender -Confirm:$false

        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 1 -ParameterFilter {
            ($ExclusionPath -join '|') -ceq 'C:\Program Files\dotnet'
        }
    }

    It 'does not query paths or touch Defender in preview' {
        $transcript = [IO.Path]::Combine($TestDrive, 'defender-preview.txt')
        Start-Transcript -LiteralPath $transcript -UseMinimalHeader | Out-Null
        try {
            @(Invoke-QuietScriptFixWindowsDefender -WhatIf).Count | Should -Be 0
        } finally {
            Stop-Transcript | Out-Null
        }

        $preview = Get-Content -LiteralPath $transcript -Raw -Encoding utf8
        $preview | Should -Match 'Microsoft Defender Antivirus'
        $preview | Should -Match 'Add development path, process and VHDX exclusions'

        Should -Invoke -ModuleName Fix-WindowsDefender Test-Path -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Get-MpPreference -Exactly -Times 0
    }

    It 'surfaces a write failure without reading stale preferences' {
        Mock -ModuleName Fix-WindowsDefender Add-MpPreference { throw 'FixtureDefenderWriteFailed' }

        { Invoke-QuietScriptFixWindowsDefender -Confirm:$false } |
            Should -Throw -ExpectedMessage '*FixtureDefenderWriteFailed*'
        Should -Invoke -ModuleName Fix-WindowsDefender Get-MpPreference -Exactly -Times 0
    }
}

Describe 'Test-QuietDefenderExclusionSupported' {
    It 'requires Windows and the Defender cmdlets, and answers one boolean: <Case>' -ForEach @(
        @{ Case = 'both present'; Windows = $true; Cmdlets = $true; Expected = $true }
        @{ Case = 'another platform'; Windows = $false; Cmdlets = $true; Expected = $false }
        @{ Case = 'no Defender cmdlets'; Windows = $true; Cmdlets = $false; Expected = $false }
    ) {
        Mock -ModuleName Fix-WindowsDefender Test-QuietWindowsPlatform { $Windows }
        Mock -ModuleName Fix-WindowsDefender Get-Command { if ($Cmdlets) { [pscustomobject]@{ Name = 'Add-MpPreference' } } } -ParameterFilter { $Name -ceq 'Add-MpPreference' }
        $answer = @(Test-QuietDefenderExclusionSupported)
        $answer.Count | Should -Be 1
        $answer[0] | Should -BeOfType [bool]
        $answer[0] | Should -Be $Expected
        Should -Invoke -ModuleName Fix-WindowsDefender Get-Command -Exactly -Times ([int]$Windows)
    }
}

Describe 'Temporary Defender exclusions' {
    BeforeAll {
        $script:previewRun = { param([scriptblock]$Action)
            $transcript = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
            Start-Transcript -LiteralPath $transcript -UseMinimalHeader | Out-Null
            try { $output = @(& $Action) } finally { Stop-Transcript | Out-Null }
            [pscustomobject]@{ Output = $output; Text = Get-Content -LiteralPath $transcript -Raw -Encoding utf8 }
        }
        # A short hidden native process stands for the guardian; it ends after Seconds.
        $script:startProcess = { param([int]$Seconds)
            $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($env:SystemRoot, 'System32', 'cmd.exe'), "/c ping -n $($Seconds + 1) 127.0.0.1 >nul")
            $info.CreateNoWindow = $true; $info.UseShellExecute = $false
            [Diagnostics.Process]::Start($info)
        }
    }

    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, 'reports')
        $script:path = [IO.Path]::Combine($root, "run'" + [guid]::NewGuid().ToString('N'), 'tmp')
        $null = [IO.Directory]::CreateDirectory($path)
        Mock -ModuleName Fix-WindowsDefender Test-QuietDefenderExclusionSupported { $true }
        Mock -ModuleName Fix-WindowsDefender Test-QuietProcessElevated { $true }
        Mock -ModuleName Fix-WindowsDefender Start-QuietElevatedProcess { throw 'UnexpectedElevation' }
        Mock -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess { throw 'UnexpectedDetachedStart' }
        Mock -ModuleName Fix-WindowsDefender Add-MpPreference {}
        Mock -ModuleName Fix-WindowsDefender Remove-MpPreference {}
        Mock -ModuleName Fix-WindowsDefender Get-MpPreference {
            [pscustomobject]@{ ExclusionPath = @(
                'C:\code'
                $null
                [IO.Path]::Combine($script:root, 'run-old', 'tmp')
                [IO.Path]::Combine($script:root.ToUpperInvariant(), 'RUN-OLDER', 'tmp')
                [IO.Path]::Combine($script:root, 'run-old', 'other')
                [IO.Path]::Combine($script:root, 'run-old', 'TMP')
                [IO.Path]::Combine($script:root, 'tmp')
                [IO.Path]::Combine($TestDrive, 'elsewhere', 'run', 'tmp')
                [IO.Path]::Combine($script:root, 'a', 'b', 'tmp')
            ) }
        }
        $script:addRunExclusion = { param([string]$StaleRoot) & (Get-Module Fix-WindowsDefender) { param($Path, $StaleRoot) Add-QuietDefenderRunExclusion -Path $Path -StaleRoot $StaleRoot } $path $StaleRoot }
    }

    It 'removes the exclusions interrupted runs left, then excludes the run directory' {
        & $addRunExclusion ($root + [IO.Path]::DirectorySeparatorChar)
        $removed = [Collections.Generic.List[string]]::new()
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 2 -ParameterFilter { $removed.Add($ExclusionPath[0]); $ErrorAction -eq 'Stop' }
        $removed | Should -Be @([IO.Path]::Combine($root, 'run-old', 'tmp'), [IO.Path]::Combine($root.ToUpperInvariant(), 'RUN-OLDER', 'tmp'))
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 1 -ParameterFilter { ($ExclusionPath -join '|') -ceq $path -and $ErrorAction -eq 'Stop' }
    }

    It 'surfaces a failed stale removal before adding anything' {
        Mock -ModuleName Fix-WindowsDefender Remove-MpPreference { throw 'FixtureRemovalFailed' }
        { & $addRunExclusion $root } | Should -Throw -ExpectedMessage '*FixtureRemovalFailed*'
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 0
    }

    It 'changes nothing and returns nothing: <Case>' -ForEach @(
        @{ Case = 'no Defender here'; Supported = $false; Elevated = $true; Prompt = $true; Preview = $false }
        @{ Case = 'unelevated without a prompt'; Supported = $true; Elevated = $false; Prompt = $false; Preview = $false }
        @{ Case = 'elevated preview'; Supported = $true; Elevated = $true; Prompt = $false; Preview = $true }
        @{ Case = 'unelevated preview'; Supported = $true; Elevated = $false; Prompt = $true; Preview = $true }
    ) {
        Mock -ModuleName Fix-WindowsDefender Test-QuietDefenderExclusionSupported { $Supported }
        Mock -ModuleName Fix-WindowsDefender Test-QuietProcessElevated { $Elevated }
        $run = & $previewRun { Enter-QuietDefenderTemporaryExclusion -Path $path -StaleRoot $root -AllowElevationPrompt:$Prompt -WhatIf:$Preview -Confirm:$false }
        $run.Output.Count | Should -Be 0
        if ($Preview) { $run.Text | Should -Match 'Exclude from Microsoft Defender Antivirus scanning until the run ends' }
        else { $run.Text | Should -Not -Match 'Exclude from Microsoft Defender' }
        Should -Invoke -ModuleName Fix-WindowsDefender Get-MpPreference -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Start-QuietElevatedProcess -Exactly -Times 0
        Should -Invoke -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess -Exactly -Times 0
    }

    It 'releases nothing under preview' {
        # Without a guardian or a release event, anything but the preview would fail.
        $exclusion = [pscustomobject]@{ Path = $path; Guardian = $null; Release = $null; SignalDirectory = $null }
        (& $previewRun { Exit-QuietDefenderTemporaryExclusion -Exclusion $exclusion -WhatIf }).Text | Should -Match 'Remove the Microsoft Defender Antivirus exclusion of the run'
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 0
    }

    Context 'through an elevated guardian outside the process tree' -Skip:(!$IsWindows) {
        BeforeEach {
            Mock -ModuleName Fix-WindowsDefender Test-QuietProcessElevated { $false }
            $script:mode = 'ok'
            $script:probe = $null
            $script:guardian = $null
            $script:starter = $null
            # The stand-in guardian answers as the real one would: outcome file, ready event, then a process that ends.
            $script:standIn = { param([string]$Command)
                $script:command = $Command
                if ($script:mode -ceq 'declined') { throw 'The operation was canceled by the user.' }
                $name = [regex]::Match($Command, "-EventName '([^']+)'").Groups[1].Value
                $signals = [regex]::Match($Command, "-SignalDirectory '((?:[^']|'')+)'").Groups[1].Value.Replace("''", "'")
                $script:probe = [Threading.EventWaitHandle]::OpenExisting($name + '-release')
                # Only the exact 'ok' means excluded; 'OK' is a failure message like any other.
                $answer = switch -CaseSensitive ($script:mode) { 'ok' { 'ok' } 'case' { 'OK' } 'failed' { 'FixtureGuardianFailed' } }
                if ($answer) {
                    [IO.File]::WriteAllText([IO.Path]::Combine($signals, 'defender-exclusion.ready'), $answer)
                    $ready = [Threading.EventWaitHandle]::OpenExisting($name + '-ready'); [void]$ready.Set(); $ready.Dispose()
                }
                $script:guardian = & $startProcess $(if ($script:mode -ceq 'silent') { 5 } else { 0 })
                $script:guardian
            }
            Mock -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess { & $script:standIn $Command }
            # Unelevated, the elevation prompt starts the starter, which passes the guardian command on, Base64-encoded.
            Mock -ModuleName Fix-WindowsDefender Start-QuietElevatedProcess {
                $script:starter = $Command
                & $script:standIn ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String([regex]::Match($Command, ' -EncodedCommand ([A-Za-z0-9+/=]+)$').Groups[1].Value)))
            }
        }

        AfterEach {
            if ($probe) { $probe.Dispose() }
        }

        It 'starts one guardian and returns it, its release event and the signal directory: <Case>' -ForEach @(
            @{ Case = 'elevated, started directly'; Elevated = $true }
            @{ Case = 'unelevated, through one elevation prompt'; Elevated = $false }
        ) {
            Mock -ModuleName Fix-WindowsDefender Test-QuietProcessElevated { $Elevated }
            $exclusion = Enter-QuietDefenderTemporaryExclusion -Path $path -StaleRoot $root -AllowElevationPrompt:(!$Elevated) -Confirm:$false
            $exclusion.Path | Should -BeExactly $path
            $exclusion.Guardian | Should -Be $guardian
            $exclusion.Release | Should -BeOfType [Threading.EventWaitHandle]
            $exclusion.SignalDirectory | Should -BeExactly ([IO.Path]::GetDirectoryName($path))
            $quote = { param([string]$Text) "'" + $Text.Replace("'", "''") + "'" }
            $import = 'Import-Module ' + (& $quote ([IO.Path]::Combine([IO.Path]::GetDirectoryName((Get-Module Fix-WindowsDefender).Path), 'Fix-WindowsDefender.psm1'))) + ' -DisableNameChecking -ErrorAction Stop; '
            $command | Should -BeLike ($import + 'Invoke-QuietDefenderExclusionGuardian -Path ' + (& $quote $path) + ' -StaleRoot ' + (& $quote $root) + " -OwnerProcessId $PID -SignalDirectory " + (& $quote $exclusion.SignalDirectory) + " -EventName 'Local\QuietCliDefender-*'")
            $command | Should -Match "-EventName 'Local\\QuietCliDefender-[0-9a-f]{32}'$"
            if ($Elevated) { $starter | Should -BeNullOrEmpty }
            else { $starter | Should -BeExactly ($import + 'Invoke-QuietDefenderGuardianStarter -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))) }
            $probe.WaitOne(0) | Should -BeFalse -Because 'the guardian keeps the exclusion until the run ends'
            $eventName = [regex]::Match($command, "-EventName '([^']+)'").Groups[1].Value
            { [Threading.EventWaitHandle]::OpenExisting($eventName + '-ready') } | Should -Throw -Because 'the ready event is released once answered'
            Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 0
            Should -Invoke -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess -Exactly -Times $(if ($Elevated) { 1 } else { 0 })
            Should -Invoke -ModuleName Fix-WindowsDefender Start-QuietElevatedProcess -Exactly -Times $(if ($Elevated) { 0 } else { 1 })
            $exclusion.Release.Dispose(); $exclusion.Guardian.Dispose()
        }

        It 'throws and releases a guardian that cannot exclude: <Case>' -ForEach @(
            @{ Case = 'the guardian failed'; Mode = 'failed'; Timeout = 30; Message = 'DefenderExclusionGuardianFailed: FixtureGuardianFailed' }
            @{ Case = 'the guardian answered OK, not ok'; Mode = 'case'; Timeout = 30; Message = 'DefenderExclusionGuardianFailed: OK' }
            @{ Case = 'the guardian ended without answering'; Mode = 'ended'; Timeout = 30; Message = 'DefenderExclusionGuardianFailed: the elevated guardian ended before excluding the directory' }
            @{ Case = 'no answer in time'; Mode = 'silent'; Timeout = 1; Message = 'DefenderExclusionGuardianFailed: no elevated answer within 1 seconds' }
        ) {
            $script:mode = $Mode
            try {
                { Enter-QuietDefenderTemporaryExclusion -Path $path -StaleRoot $root -AllowElevationPrompt -ElevationTimeoutSeconds $Timeout -Confirm:$false } | Should -Throw -ExpectedMessage $Message
                $probe.WaitOne(0) | Should -BeTrue -Because 'a guardian that excludes later is released at once'
                $eventName = [regex]::Match($command, "-EventName '([^']+)'").Groups[1].Value
                { [Threading.EventWaitHandle]::OpenExisting($eventName + '-ready') } | Should -Throw -Because 'the ready event is released'
            } finally { if ($guardian) { try { $guardian.Kill() } catch { $null = $_ } } }
        }

        It 'propagates a declined elevation prompt' {
            $script:mode = 'declined'
            { Enter-QuietDefenderTemporaryExclusion -Path $path -StaleRoot $root -AllowElevationPrompt -Confirm:$false } | Should -Throw -ExpectedMessage 'The operation was canceled by the user.'
        }

        It 'releases the guardian and requires its removal report: <Case>' -ForEach @(
            @{ Case = 'removed'; Released = 'removed'; Seconds = 0; Timeout = 1; Message = $null }
            @{ Case = 'removed by a guardian that ends within the wait'; Released = 'removed'; Seconds = 1; Timeout = 30; Message = $null }
            @{ Case = 'removal failed'; Released = 'FixtureRemovalFailed'; Seconds = 0; Timeout = 1; Message = 'DefenderExclusionRemovalFailed: FixtureRemovalFailed' }
            @{ Case = 'Removed, not removed'; Released = 'Removed'; Seconds = 0; Timeout = 1; Message = 'DefenderExclusionRemovalFailed: Removed' }
            @{ Case = 'no report'; Released = $null; Seconds = 0; Timeout = 1; Message = 'DefenderExclusionRemovalFailed: the elevated guardian reported nothing' }
            @{ Case = 'guardian still running'; Released = 'removed'; Seconds = 5; Timeout = 1; Message = 'DefenderExclusionGuardianTimeout: the elevated guardian did not end within 1 seconds' }
        ) {
            $signals = [IO.Path]::GetDirectoryName($path)
            if ($Released) { [IO.File]::WriteAllText([IO.Path]::Combine($signals, 'defender-exclusion.released'), $Released) }
            $release = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset)
            $process = & $startProcess $Seconds
            # The exclusion disposes the process object, so its identifier is kept for the cleanup below.
            $guardianId = $process.Id
            # A guardian meant to have ended has ended before the one-second wait starts, however loaded the machine is.
            if (!$Seconds) { $process.WaitForExit(60000) | Should -BeTrue }
            $probe = $release
            $exclusion = [pscustomobject]@{ Path = $path; Guardian = $process; Release = $release; SignalDirectory = $signals }
            try {
                if ($Message) { { Exit-QuietDefenderTemporaryExclusion -Exclusion $exclusion -TimeoutSeconds $Timeout -Confirm:$false } | Should -Throw -ExpectedMessage $Message }
                else { Exit-QuietDefenderTemporaryExclusion -Exclusion $exclusion -TimeoutSeconds $Timeout -Confirm:$false }
                { $release.WaitOne(0) } | Should -Throw -Because 'the release event is disposed after being set'
                $process.Id | Should -BeNullOrEmpty -Because 'the guardian process object is disposed'
                Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 0
            } finally {
                $probe = $null
                # Never look up a null identifier: it becomes process 0, and killing process 0 on Linux kills the
                # whole process group of the test run.
                if ($guardianId) { try { [Diagnostics.Process]::GetProcessById($guardianId).Kill() } catch { $null = $_ } }
            }
        }
    }
}

Describe 'Start-QuietElevatedProcess' {
    It 'starts the elevation prompt as a hidden pwsh running the given command' {
        Mock -ModuleName Fix-WindowsDefender Start-Process { 'started' }
        & (Get-Module Fix-WindowsDefender) { Start-QuietElevatedProcess -Command "Write-Output 'é'" } | Should -BeExactly 'started'
        Should -Invoke -ModuleName Fix-WindowsDefender Start-Process -Exactly -Times 1 -ParameterFilter {
            $FilePath -ceq [IO.Path]::Combine($PSHOME, 'pwsh.exe') -and $Verb -ceq 'RunAs' -and $WindowStyle -eq 'Hidden' -and $PassThru -and
                ($ArgumentList[0..2] -join ' ') -ceq '-NoProfile -NonInteractive -EncodedCommand' -and
                [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($ArgumentList[3])) -ceq "Write-Output 'é'"
        }
    }
}

Describe 'Start-QuietDetachedProcess' -Skip:(!$IsWindows) {
    It 'asks WMI for a hidden pwsh running the given command and returns its process' {
        Mock -ModuleName Fix-WindowsDefender Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0; ProcessId = 4242 } }
        Mock -ModuleName Fix-WindowsDefender Get-Process { 'started' }
        & (Get-Module Fix-WindowsDefender) { Start-QuietDetachedProcess -Command "Write-Output 'é'" } | Should -BeExactly 'started'
        $expected = '"' + [IO.Path]::Combine($PSHOME, 'pwsh.exe') + '" -NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("Write-Output 'é'"))
        Should -Invoke -ModuleName Fix-WindowsDefender Invoke-CimMethod -Exactly -Times 1 -ParameterFilter {
            $ClassName -ceq 'Win32_Process' -and $MethodName -ceq 'Create' -and $ErrorAction -eq 'Stop' -and $Arguments.Count -eq 2 -and
                $Arguments.CommandLine -ceq $expected -and $Arguments.ProcessStartupInformation.CimClass.CimClassName -ceq 'Win32_ProcessStartup' -and
                $Arguments.ProcessStartupInformation.ShowWindow -eq 0
        }
        Should -Invoke -ModuleName Fix-WindowsDefender Get-Process -Exactly -Times 1 -ParameterFilter { $Id -eq 4242 -and $ErrorAction -eq 'Stop' }
    }

    It 'throws the WMI error code of a process it could not create' {
        Mock -ModuleName Fix-WindowsDefender Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 9; ProcessId = $null } }
        Mock -ModuleName Fix-WindowsDefender Get-Process { throw 'UnexpectedLookup' }
        { & (Get-Module Fix-WindowsDefender) { Start-QuietDetachedProcess -Command 'exit' } } | Should -Throw -ExpectedMessage 'DetachedProcessFailed: Win32_Process.Create returned 9'
    }

    It 'keeps its process running when the process tree of its caller is killed' {
        $marker = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $quote = { param([string]$Text) "'" + $Text.Replace("'", "''") + "'" }
        $caller = 'Import-Module {0} -DisableNameChecking -ErrorAction Stop; $detached = & (Get-Module Fix-WindowsDefender) {{ Start-QuietDetachedProcess -Command ''Start-Sleep -Seconds 60'' }}; [IO.File]::WriteAllText({1}, [string]$detached.Id); Start-Sleep -Seconds 60' -f (& $quote (Get-Module Fix-WindowsDefender).Path), (& $quote $marker)
        $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($PSHOME, 'pwsh.exe'))
        foreach ($argument in '-NoProfile', '-NonInteractive', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($caller))) { $info.ArgumentList.Add($argument) }
        $info.CreateNoWindow = $true; $info.UseShellExecute = $false
        $parent = [Diagnostics.Process]::Start($info)
        $detached = $null
        try {
            $deadline = [DateTimeOffset]::UtcNow.AddSeconds(60)
            while (![IO.File]::Exists($marker) -and !$parent.HasExited -and [DateTimeOffset]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
            [IO.File]::Exists($marker) | Should -BeTrue -Because 'the caller reports the detached process'
            $detached = [Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText($marker))
            (Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $($detached.Id)").ParentProcessId | Should -Not -Be $parent.Id
            $parent.Kill($true); $parent.WaitForExit()
            $detached.HasExited | Should -BeFalse -Because 'the process tree of its caller does not hold it'
        } finally {
            try { $parent.Kill($true) } catch { $null = $_ }
            if ($detached) { try { $detached.Kill() } catch { $null = $_ }; $detached.Dispose() }
            $parent.Dispose()
        }
    }
}

Describe 'Invoke-QuietDefenderGuardianStarter' -Skip:(!$IsWindows) {
    It 'starts the decoded guardian command outside the tree, waits for it to end, then releases it' {
        $script:started = $null
        Mock -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess {
            $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($env:SystemRoot, 'System32', 'cmd.exe'), '/c ping -n 2 127.0.0.1 >nul')
            $info.CreateNoWindow = $true; $info.UseShellExecute = $false
            $script:started = [Diagnostics.Process]::Start($info)
            $script:id = $script:started.Id
            $script:started
        }
        Invoke-QuietDefenderGuardianStarter -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("Write-Output 'é'")))
        Should -Invoke -ModuleName Fix-WindowsDefender Start-QuietDetachedProcess -Exactly -Times 1 -ParameterFilter { $Command -ceq "Write-Output 'é'" }
        { [Diagnostics.Process]::GetProcessById($id) } | Should -Throw -Because 'the starter returns only once the guardian ended'
        $started.Id | Should -BeNullOrEmpty -Because 'the starter releases the guardian process object'
    }
}

Describe 'Invoke-QuietDefenderExclusionGuardian' -Skip:(!$IsWindows) {
    BeforeEach {
        $script:signals = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($signals)
        $script:runs = [IO.Path]::Combine($TestDrive, 'runs')
        $script:path = [IO.Path]::Combine($runs, 'run', 'tmp')
        $script:name = 'Local\QuietCliDefenderTest-' + [guid]::NewGuid().ToString('N')
        $script:ready = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, $name + '-ready')
        $script:release = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, $name + '-release')
        Mock -ModuleName Fix-WindowsDefender Get-MpPreference { [pscustomobject]@{ ExclusionPath = @([IO.Path]::Combine($script:runs, 'old', 'tmp')) } }
        Mock -ModuleName Fix-WindowsDefender Add-MpPreference {}
        Mock -ModuleName Fix-WindowsDefender Remove-MpPreference {}
        $script:read = { param([string]$Name) $file = [IO.Path]::Combine($signals, $Name); if ([IO.File]::Exists($file)) { [IO.File]::ReadAllText($file) } }
    }

    AfterEach { $ready.Dispose(); $release.Dispose() }

    It 'excludes, reports, waits for the release, then removes the exclusion and reports again' {
        [void]$release.Set()
        Invoke-QuietDefenderExclusionGuardian -Path $path -StaleRoot $runs -OwnerProcessId $PID -SignalDirectory $signals -EventName $name
        & $read 'defender-exclusion.ready' | Should -BeExactly 'ok'
        $ready.WaitOne(0) | Should -BeTrue
        & $read 'defender-exclusion.released' | Should -BeExactly 'removed'
        # Once the launcher side closes its own handles, a named event survives only if the guardian leaked one.
        $ready.Dispose(); $release.Dispose()
        { [Threading.EventWaitHandle]::OpenExisting($name + '-ready') } | Should -Throw
        { [Threading.EventWaitHandle]::OpenExisting($name + '-release') } | Should -Throw
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 1 -ParameterFilter { ($ExclusionPath -join '|') -ceq $path }
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 1 -ParameterFilter { ($ExclusionPath -join '|') -ceq ([IO.Path]::Combine($runs, 'old', 'tmp')) }
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 1 -ParameterFilter { ($ExclusionPath -join '|') -ceq $path -and $ErrorAction -eq 'Stop' }
    }

    It 'removes the exclusion when the run process ends without releasing it' {
        $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($env:SystemRoot, 'System32', 'cmd.exe'), '/c ping -n 2 127.0.0.1 >nul')
        $info.CreateNoWindow = $true; $info.UseShellExecute = $false
        $owner = [Diagnostics.Process]::Start($info)
        try { Invoke-QuietDefenderExclusionGuardian -Path $path -StaleRoot $runs -OwnerProcessId $owner.Id -SignalDirectory $signals -EventName $name }
        finally { $owner.Dispose() }
        $release.WaitOne(0) | Should -BeFalse
        & $read 'defender-exclusion.released' | Should -BeExactly 'removed'
    }

    It 'reports a failed exclusion and removes nothing: <Failure>' -ForEach @(
        @{ Failure = 'FixtureAddFailed' }
        # Only the exact 'ok' means excluded: a failure whose message reads OK is still a failure.
        @{ Failure = 'OK' }
    ) {
        $script:failure = $Failure
        Mock -ModuleName Fix-WindowsDefender Add-MpPreference { throw $script:failure }
        # Released in advance: a guardian that went on waiting would return and remove instead of hanging.
        [void]$release.Set()
        Invoke-QuietDefenderExclusionGuardian -Path $path -StaleRoot $runs -OwnerProcessId $PID -SignalDirectory $signals -EventName $name
        & $read 'defender-exclusion.ready' | Should -BeExactly $Failure
        $ready.WaitOne(0) | Should -BeTrue
        & $read 'defender-exclusion.released' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Fix-WindowsDefender Remove-MpPreference -Exactly -Times 0 -ParameterFilter { ($ExclusionPath -join '|') -ceq $path }
    }

    It 'reports a failed removal' {
        [void]$release.Set()
        Mock -ModuleName Fix-WindowsDefender Remove-MpPreference { throw 'FixtureRemoveFailed' } -ParameterFilter { ($ExclusionPath -join '|') -ceq $path }
        Invoke-QuietDefenderExclusionGuardian -Path $path -StaleRoot $runs -OwnerProcessId $PID -SignalDirectory $signals -EventName $name
        & $read 'defender-exclusion.released' | Should -BeExactly 'FixtureRemoveFailed'
    }

    It 'changes nothing when the run is gone: <Case>' -ForEach @(
        @{ Case = 'no events'; Events = $false; Owner = 'self' }
        @{ Case = 'no owner process'; Events = $true; Owner = 'gone' }
    ) {
        $owner = if ($Owner -ceq 'self') { $PID } else { $gone = & { $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($env:SystemRoot, 'System32', 'cmd.exe'), '/c exit 0'); $info.CreateNoWindow = $true; $info.UseShellExecute = $false; [Diagnostics.Process]::Start($info) }; $gone.WaitForExit(); $id = $gone.Id; $gone.Dispose(); $id }
        $eventName = if ($Events) { $name } else { 'Local\QuietCliDefenderTest-absent-' + [guid]::NewGuid().ToString('N') }
        { Invoke-QuietDefenderExclusionGuardian -Path $path -StaleRoot $runs -OwnerProcessId $owner -SignalDirectory $signals -EventName $eventName } | Should -Throw
        Should -Invoke -ModuleName Fix-WindowsDefender Add-MpPreference -Exactly -Times 0
        & $read 'defender-exclusion.ready' | Should -BeNullOrEmpty
    }
}
Describe 'Defender host probes and handle release' {
    It 'tells whether the process runs on Windows' {
        & $module { Test-QuietWindowsPlatform } | Should -Be $IsWindows
    }

    It 'tells whether the Windows process is elevated' -Skip:(!$IsWindows) {
        & $module { Test-QuietProcessElevated } | Should -BeOfType ([bool])
    }

    It 'waits for a process through a borrowed handle that leaves the process usable' -Skip:(!$IsWindows) {
        $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($env:SystemRoot, 'System32', 'cmd.exe'), '/c exit 3')
        $info.CreateNoWindow = $true; $info.UseShellExecute = $false
        $process = [Diagnostics.Process]::Start($info)
        try {
            $wait = & $module { param($Process) New-QuietProcessWaitHandle -Process $Process } $process
            $wait.WaitOne(60000) | Should -BeTrue -Because 'the handle is signaled when the process exits'
            $wait.Dispose()
            # An owning wait handle would have closed the process handle: the process object could no longer wait or read its exit code.
            $process.WaitForExit(60000) | Should -BeTrue
            $process.ExitCode | Should -Be 3
        } finally { $process.Dispose() }
    }

    It 'releases every handle newest first even when one release fails' {
        $released = [Collections.Generic.List[string]]::new()
        $first = [IO.MemoryStream]::new()
        $failing = [ThrowingDefenderTestHandle]::new($released)
        $handles = [Collections.Generic.List[IDisposable]]::new()
        $handles.Add($first)
        $handles.Add($failing)
        & $module { param($List) Close-QuietHandles -Handles $List } $handles
        @($released) | Should -BeExactly @('failing')
        $first.CanRead | Should -BeFalse
    }

    It 'reports the release that failed and nothing else' {
        $handles = [Collections.Generic.List[IDisposable]]::new()
        $handles.Add([IO.MemoryStream]::new())
        $handles.Add([ThrowingDefenderTestHandle]::new([Collections.Generic.List[string]]::new()))
        $messages = @(& $module { param($List) Close-QuietHandles -Handles $List -Verbose 4>&1 } $handles | ForEach-Object { $_.Message })
        $messages | Should -BeExactly @('Ignored handle release error: release refused')
        $none = @(& $module { param($List) Close-QuietHandles -Handles $List -Verbose 4>&1 } ([Collections.Generic.List[IDisposable]]::new()))
        $none.Count | Should -Be 0
    }

    It 'exports the commands of the exclusion and keeps its adapters private' {
        @($module.ExportedFunctions.Keys | Sort-Object) | Should -BeExactly @('Enter-QuietDefenderTemporaryExclusion', 'Exit-QuietDefenderTemporaryExclusion', 'Invoke-QuietDefenderExclusionGuardian', 'Invoke-QuietDefenderGuardianStarter', 'Invoke-QuietScriptFixWindowsDefender', 'Test-QuietDefenderExclusionSupported')
    }
}

class ThrowingDefenderTestHandle : IDisposable {
    [Collections.Generic.List[string]]$Released
    ThrowingDefenderTestHandle([Collections.Generic.List[string]]$released) { $this.Released = $released }
    [void] Dispose() { $this.Released.Add('failing'); throw 'release refused' }
}
