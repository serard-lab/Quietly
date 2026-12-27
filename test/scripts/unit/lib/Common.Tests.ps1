#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $commonModule = Import-QuietTestLibrary -Name 'Common'
    $script:pwshPath = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
    # Linux pwsh rejects -WindowStyle, so only Windows starts helper processes hidden.
    $script:hiddenWindow = if ($IsWindows) { @{ WindowStyle = 'Hidden' } } else { @{} }
    $script:hiddenWindowText = if ($IsWindows) { ' -WindowStyle Hidden' } else { '' }
}

Describe 'Common library interface' {
    It 'exposes the shared workspace functions including the delegated commands' {
        $expected = @(
            'Assert-QuietPtyPublications', 'Assert-QuietRuntimePublication', 'ConvertFrom-QuietEnvLiteral'
            'ConvertTo-CiArgument', 'ConvertTo-QuietByteCount', 'Get-QuietBinaryInputs'
            'Get-QuietElfHeader', 'Get-QuietEnvValue', 'Get-QuietListedSourcePaths', 'Get-QuietManifestDigest'
            'Get-QuietPeMachine', 'Get-QuietProjectAssembly', 'Get-QuietReadyToRunTargets', 'Get-QuietReportRoot', 'Get-QuietRuntimeTargets'
            'Get-QuietSourceFiles', 'Get-QuietWorkspaceBuildProjects', 'Get-QuietWorkspaceBuildSelection'
            'Get-QuietWorkspaceDotNetHost', 'Get-QuietWorkspaceIdentity', 'Get-QuietWorkspacePackages'
            'Get-QuietWorkspaceProjects', 'Get-QuietWorkspaceSuiteNames', 'Get-QuietWorkspaceSuiteSelection'
            'Get-QuietWorkspaceTestSuites', 'Invoke-CiProcess', 'Invoke-WorkspaceNative'
            'New-QuietWorkspaceSuiteParameter', 'Read-QuietEnvText', 'Read-QuietRepositoryValue'
            'Resolve-QuietVirtEngine', 'Set-QuietEnvValue', 'Start-CiProcess'
            'Stop-WorkspaceWorker', 'Test-QuietBuildManifest', 'Test-QuietReadyToRunImage'
            'Wait-WorkspaceWorker', 'Write-QuietBuildManifest', 'Write-WorkspaceFailureDiagnostics'
            'Write-WorkspaceJson'
        )
        @($commonModule.ExportedFunctions.Keys | Sort-Object -CaseSensitive) | Should -BeExactly @($expected | Sort-Object -CaseSensitive)
    }

    It 'uses the console redirection flag to select color output' {
        & $commonModule { Test-QuietWorkspaceColorOutput } | Should -Be (![Console]::IsOutputRedirected)
    }
}

Describe 'ConvertTo-QuietByteCount' {
    It 'parses plain bytes and decimal and binary units' {
        (& $commonModule { ConvertTo-QuietByteCount '750' }) | Should -Be 750
        (& $commonModule { ConvertTo-QuietByteCount '500KB' }) | Should -Be 500000
        (& $commonModule { ConvertTo-QuietByteCount '2 GB' }) | Should -Be 2000000000
        (& $commonModule { ConvertTo-QuietByteCount '1 MiB' }) | Should -Be 1048576
        (& $commonModule { ConvertTo-QuietByteCount '2GiB' }) | Should -Be 2147483648
        (& $commonModule { ConvertTo-QuietByteCount '1.5KiB' }) | Should -Be 1536
        (& $commonModule { ConvertTo-QuietByteCount '1TB' }) | Should -Be 1000000000000
        (& $commonModule { ConvertTo-QuietByteCount '0' }) | Should -Be 0
    }

    It 'applies the multiplier of <Size>' -ForEach @(
        @{Size='3KB';Expected=3000L}
        @{Size='3KiB';Expected=3072L}
        @{Size='3MB';Expected=3000000L}
        @{Size='3MiB';Expected=3145728L}
        @{Size='3GB';Expected=3000000000L}
        @{Size='3GiB';Expected=3221225472L}
        @{Size='3TB';Expected=3000000000000L}
        @{Size='3TiB';Expected=3298534883328L}
        @{Size='3tib';Expected=3298534883328L}
    ) {
        (& $commonModule { param($s) ConvertTo-QuietByteCount $s } $Size) | Should -Be $Expected
    }

    It 'is case-insensitive and ignores surrounding whitespace' {
        (& $commonModule { ConvertTo-QuietByteCount '  1mib ' }) | Should -Be 1048576
    }

    It 'rejects <Size>' -ForEach @(
        @{Size='10 XB'}
        @{Size='-1'}
        @{Size='   '}
        @{Size='1 KB extra'}
        @{Size='abc'}
        @{Size='5XB'}
    ) {
        { & $commonModule { param($s) ConvertTo-QuietByteCount $s } $Size } | Should -Throw '*QuietByteCountInvalid*'
    }

    It 'names the rejected value exactly' {
        { & $commonModule { ConvertTo-QuietByteCount '-5' } } | Should -Throw -ExpectedMessage 'QuietByteCountInvalid: -5'
    }

    It 'rejects an empty value at binding' {
        { & $commonModule { ConvertTo-QuietByteCount '' } } | Should -Throw
    }
}

Describe 'Resolve-QuietVirtEngine' {
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive,'engine-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:root)
        $script:installed = @()
        Mock Get-Command -ModuleName 'Common' {
            if ($Name -in $script:installed) { [pscustomobject]@{Name=$Name} }
        }
    }

    It 'returns an explicit engine in lower case without checking installation, before the dotenv key' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'.env'),"QUIET_CONTAINER_RUNTIME=podman`n")
        (& $commonModule { param($r) Resolve-QuietVirtEngine -ContainerRuntime 'DOCKER' -WorkspaceRoot $r } $script:root) | Should -BeExactly 'docker'
    }

    It 'accepts podman from the dotenv key' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'.env'),"QUIET_CONTAINER_RUNTIME=podman`n")
        $script:installed = @('docker')
        (& $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root) | Should -BeExactly 'podman'
    }

    It 'requires an explicitly selected engine to be installed when Available is set' {
        { & $commonModule { param($r) Resolve-QuietVirtEngine -ContainerRuntime 'podman' -Available -WorkspaceRoot $r } $script:root } |
            Should -Throw '*QuietVirtEngineUnavailable: podman*'
    }

    It 'uses the checkout dotenv key before application discovery' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'.env'),"QUIET_CONTAINER_RUNTIME=docker`n")
        $script:installed = @('podman','docker')
        (& $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root) | Should -BeExactly 'docker'
    }

    It 'requires the exact runtime spelling in the checkout configuration' {
        Mock Get-QuietEnvValue -ModuleName Common { 'Docker' }
        { Resolve-QuietVirtEngine -WorkspaceRoot $root } | Should -Throw 'QuietVirtEngineConfigurationInvalid:*'
    }

    It 'rejects a dotenv engine that is neither podman nor docker' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'.env'),"QUIET_CONTAINER_RUNTIME=nerdctl`n")
        { & $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root } | Should -Throw '*QuietVirtEngineConfigurationInvalid*'
    }

    It 'discovers Podman before Docker when nothing is configured' {
        $script:installed = @('docker','podman')
        (& $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root) | Should -BeExactly 'podman'

        $script:installed = @('docker')
        (& $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root) | Should -BeExactly 'docker'
    }

    It 'fails explicitly when no engine is installed' {
        $script:installed = @()
        { & $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root } | Should -Throw '*QuietVirtEngineUnavailable*'
    }

    Context 'the configured Podman machine' {
        BeforeAll {
            # The configuration reader loads on first use: load it now so that it can be doubled.
            & $commonModule { param($path) Import-Module $path -DisableNameChecking -ErrorAction Stop } ([IO.Path]::Combine([IO.Path]::GetDirectoryName($commonModule.Path), 'ContainerConfiguration.psm1'))
        }
        BeforeEach {
            Mock Use-QuietContainerMachine -ModuleName 'Common' { 'machine-connection' }
        }

        It 'points a resolved Podman at the checkout machine: <Case>' -ForEach @(
            @{ Case = 'explicit'; Runtime = 'Podman'; Installed = @() }
            @{ Case = 'discovered'; Runtime = ''; Installed = @('podman', 'docker') }
        ) {
            $script:installed = $Installed
            (& $commonModule { param($r, $e) Resolve-QuietVirtEngine -ContainerRuntime $e -WorkspaceRoot $r } $script:root $Runtime) | Should -BeExactly 'podman' -Because 'the engine name stays the result'
            Should -Invoke Use-QuietContainerMachine -ModuleName 'Common' -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $script:root }
        }

        It 'leaves Docker alone' {
            $script:installed = @('docker')
            (& $commonModule { param($r) Resolve-QuietVirtEngine -WorkspaceRoot $r } $script:root) | Should -BeExactly 'docker'
            Should -Invoke Use-QuietContainerMachine -ModuleName 'Common' -Times 0 -Exactly
        }

        It 'resolves Podman from a copy outside its module once the configuration reader is loaded' {
            # A copy has no $PSScriptRoot of its own: it must use the loaded reader instead of importing it again.
            Import-Module ([IO.Path]::Combine([IO.Path]::GetDirectoryName($commonModule.Path), 'ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
            function Use-QuietContainerMachine { param($WorkspaceRoot) $script:usedRoot = $WorkspaceRoot }
            $script:usedRoot = $null
            $copy = [scriptblock]::Create($commonModule.ExportedFunctions['Resolve-QuietVirtEngine'].ScriptBlock.ToString())
            & $copy -ContainerRuntime podman -WorkspaceRoot $script:root | Should -BeExactly 'podman'
            $script:usedRoot | Should -BeExactly $script:root
        }

        It 'fails when the machine cannot be used' {
            Mock Use-QuietContainerMachine -ModuleName 'Common' { throw 'ContainerMachineNotRunning: dev' }
            { & $commonModule { param($r) Resolve-QuietVirtEngine -ContainerRuntime podman -WorkspaceRoot $r } $script:root } | Should -Throw -ExpectedMessage 'ContainerMachineNotRunning: dev'
        }
    }
}

Describe 'Invoke-WorkspaceNative' {
    BeforeAll {
        # Runs a real pwsh tool while the console streams and Write-Host are captured; returns the result or the error.
        $script:runNative = { param([string]$Script, [string]$LogPath, [int]$TimeoutSeconds = 60)
            $out = [IO.StringWriter]::new(); $err = [IO.StringWriter]::new()
            $savedOut = [Console]::Out; $savedErr = [Console]::Error
            $hosted = [Collections.Generic.List[string]]::new()
            Mock Write-Host -ModuleName 'Common' { $hosted.Add([string]$Object) }
            [Console]::SetOut($out); [Console]::SetError($err)
            $result = $null; $failure = $null
            try {
                $parameters = @{ FilePath = $pwshPath; Arguments = @('-NoProfile', '-NonInteractive', '-Command', $Script); WorkingDirectory = $TestDrive; TimeoutSeconds = $TimeoutSeconds }
                if ($LogPath) { $parameters.LogPath = $LogPath }
                $result = & $commonModule { param($parameters) Invoke-WorkspaceNative @parameters } $parameters
            } catch { $failure = $_.Exception.Message }
            finally { [Console]::SetOut($savedOut); [Console]::SetError($savedErr) }
            [pscustomobject]@{ Result = $result; Failure = $failure; Out = $out.ToString(); Err = $err.ToString(); Hosted = @($hosted) }
        }
    }

    It 'echoes every line, counts them and returns the outcome' {
        $run = & $runNative "'one'; [Console]::Error.WriteLine('two'); ''; 'three'"
        $run.Failure | Should -BeNullOrEmpty
        $run.Result.Tool | Should -BeExactly $pwshPath
        $run.Result.Outcome | Should -BeExactly 'Success'
        $run.Result.Lines | Should -Be 4
        $run.Result.LogPath | Should -BeNullOrEmpty
        @($run.Out -split '\r?\n' | Where-Object { $_ }) | Should -Be @('one', 'three')
        $run.Err.Trim() | Should -BeExactly 'two'
        $run.Hosted | Should -Be @(('Progress: Execute ' + $pwshPath + ' for the current workspace operation.'), ('Summary: ' + $pwshPath + ' = Success; observed lines=4'))
    }

    It 'appends every line with its stream to the log file and releases it' {
        $log = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'nested', 'tool.log')
        $null = New-QuietTestFile -Path $log -Text "earlier`n"
        $run = & $runNative "'one'; [Console]::Error.WriteLine('two')" $log
        $run.Result.LogPath | Should -BeExactly $log
        $lines = @([IO.File]::ReadAllLines($log))
        $lines[0] | Should -BeExactly 'earlier' -Because 'the log is appended to'
        # Both streams are drained concurrently: only the order within one stream is kept.
        @($lines | Select-Object -Skip 1 | Sort-Object) | Should -Be @('[stderr] two', '[stdout] one')
        $stream = [IO.File]::Open($log, 'Open', 'ReadWrite', 'None'); $stream.Dispose()
    }

    It 'creates the directory of a new log file' {
        $log = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'tool.log')
        $null = & $runNative "'one'" $log
        @([IO.File]::ReadAllLines($log)) | Should -Be @('[stdout] one')
        [IO.File]::ReadAllBytes($log)[0] | Should -Be ([byte][char]'[') -Because 'a new log is UTF-8 without a byte order mark'
    }

    It 'writes each line to the log as soon as it is produced' {
        $log = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'tool.log')
        # The tool reads its own log while it still runs: the first line is already there.
        $read = "`$s = [IO.FileStream]::new('$($log.Replace("'", "''"))', 'Open', 'Read', 'ReadWrite'); `$r = [IO.StreamReader]::new(`$s); 'seen:' + `$r.ReadToEnd().Trim(); `$r.Dispose()"
        $run = & $runNative "'first'; Start-Sleep -Milliseconds 1500; $read" $log
        $run.Failure | Should -BeNullOrEmpty
        $run.Out | Should -Match 'seen:\[stdout\] first'
    }

    It 'keeps a diagnostic line of exactly 1024 characters whole' {
        $run = & $runNative "'y' * 1024; exit 3"
        @($run.Hosted | Select-Object -Skip 2) | Should -Be @('y' * 1024)
    }

    It 'keeps the first 1024 characters of a 1025-character diagnostic' {
        $run = & $runNative "'a' + ('b' * 1023) + 'c'; exit 3"
        @($run.Hosted | Select-Object -Skip 2) | Should -BeExactly @('a' + ('b' * 1023) + '…')
    }

    It 'prints the last ten non-blank lines, truncated, and names the log of a failed tool' {
        $log = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'tool.log')
        $run = & $runNative "1..12 | ForEach-Object { 'line ' + `$_; '   ' }; 'x' * 1100; exit 3" $log
        $run.Failure | Should -BeExactly "Workspace operation failed: $pwshPath (Failed) - full log: $log"
        $printed = @($run.Hosted | Select-Object -Skip 2)
        $printed.Count | Should -Be 10
        $printed[0..8] | Should -Be @(4..12 | ForEach-Object { "line $_" })
        $printed[9] | Should -BeExactly (('x' * 1024) + '…')
        $stream = [IO.File]::Open($log, 'Open', 'ReadWrite', 'None'); $stream.Dispose()
    }

    It 'names no log when the failed tool had none' {
        $run = & $runNative 'exit 2'
        $run.Failure | Should -BeExactly "Workspace operation failed: $pwshPath (Failed)"
        $run.Hosted[1] | Should -BeExactly ('Summary: ' + $pwshPath + ' = Failed; observed lines=0')
    }

    It 'applies the deadline' {
        $run = & $runNative 'Start-Sleep -Seconds 30' -TimeoutSeconds 1
        $run.Failure | Should -BeExactly "Workspace operation failed: $pwshPath (Timeout)"
    }
}

Describe 'Wait-WorkspaceWorker' {
    BeforeAll {
        $script:newRun = {
            $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($run)
            $run
        }
        # A real worker process; a Child worker starts its own child and records its PID in child.pid of the run.
        $script:startWorker = { param([string]$Run, [double]$Seconds = 0, [switch]$Child)
            $script = "Start-Sleep -Milliseconds $([int]($Seconds * 1000))"
            if ($Child) {
                $script = "`$c = Start-Process -FilePath '$($pwshPath.Replace("'", "''"))' -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 60' -PassThru$hiddenWindowText; [IO.File]::WriteAllText('$([IO.Path]::Combine($Run, 'child.pid').Replace("'", "''"))', [string]`$c.Id); $script"
            }
            Start-Process -FilePath $pwshPath -ArgumentList '-NoProfile', '-NonInteractive', '-Command', $script -PassThru @hiddenWindow
        }
        $script:exitedProcess = {
            $process = Start-Process -FilePath $pwshPath -ArgumentList '-NoProfile', '-NonInteractive', '-Command', 'exit 0' -PassThru @hiddenWindow
            $process.WaitForExit()
            $process
        }
        # The child of a stopped worker, or nothing once it is gone. The kill reaches the whole tree, but only the worker
        # itself is awaited: on a loaded Linux host, a killed child stays listed until the init process collects it
        # (measured: up to 100 ms). A child that nobody killed lives 60 seconds, far longer than this wait.
        $script:remainingChild = { param([string]$Run)
            $id = [int][IO.File]::ReadAllText([IO.Path]::Combine($Run, 'child.pid'))
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while (($child = Get-Process -Id $id -ErrorAction SilentlyContinue) -and $clock.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 20 }
            $child
        }
        $script:write = { param([string]$Run, [string]$Name, [string]$Text) [IO.File]::WriteAllText([IO.Path]::Combine($Run, $Name), $Text) }
        $script:read = { param([string]$Run, [string]$Name) Get-Content -LiteralPath ([IO.Path]::Combine($Run, $Name)) -Raw | ConvertFrom-Json -DateKind String }
        # Supervises the worker with Write-Host, the poll and the monitor launch replaced; each restarted monitor is the
        # next of Monitors (none: Start-Process returns nothing, which ends further restarts). Exited monitors are
        # created before the worker, whose short life must not be spent on their pwsh starts under load.
        $script:supervise = { param($Worker, [string]$Run, [hashtable]$Extra = @{}, [object[]]$Monitors = @(), [switch]$Verbose)
            $hosted = [Collections.Generic.List[string]]::new()
            $polls = [Collections.Generic.List[int]]::new()
            $starts = [Collections.Generic.List[object]]::new()
            $queue = [Collections.Generic.Queue[object]]::new()
            foreach ($monitor in $Monitors) { $queue.Enqueue($monitor) }
            Mock Write-Host -ModuleName 'Common' { $hosted.Add([string]$Object) }
            Mock Wait-QuietWorkspacePoll -ModuleName 'Common' { $polls.Add(1); Start-Sleep -Milliseconds 50 }
            Mock Start-Process -ModuleName 'Common' {
                $starts.Add([pscustomobject]@{ FilePath = $FilePath; ArgumentList = @($ArgumentList); WindowStyle = [string]$WindowStyle; RedirectStandardError = $RedirectStandardError; PassThru = [bool]$PassThru })
                if ($queue.Count) { $queue.Dequeue() }
            }
            $parameters = @{ Worker = $Worker; RunDirectory = $Run; WorkspaceRoot = $Run; Runner = 'fixture-pwsh'; TimeoutSeconds = 30 }
            foreach ($key in $Extra.Keys) { $parameters[$key] = $Extra[$key] }
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $output = @(& $commonModule { param($parameters, $verbose) if ($verbose) { $VerbosePreference = 'Continue' }; Wait-WorkspaceWorker @parameters 2>&1 4>&1 } $parameters ([bool]$Verbose))
            [pscustomobject]@{
                Summary = @($output | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] -and $_ -isnot [Management.Automation.ErrorRecord] })[0]
                Verbose = @($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | ForEach-Object {$_.Message})
                Errors = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object {$_.Exception.Message})
                Hosted = @($hosted); Polls = $polls.Count; Starts = @($starts); Seconds = $clock.Elapsed.TotalSeconds
            }
        }
        $script:iso = '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        $script:running = '{"State":"Running","Project":"P","Task":"T","Passed":0,"Failed":0}'
        $script:saved = '{"State":{"State":"Success","Project":"P","Task":"T","Passed":3,"Failed":0}}'
    }

    It 'saves a crash summary with the default identity when the worker exits without any report' {
        $run = & $newRun
        $worker = & $exitedProcess
        $outcome = & $supervise $worker $run
        $state = (& $read $run 'summary.json').State
        $state.State | Should -BeExactly 'Crash'
        $state.Passed | Should -Be 0
        $state.Failed | Should -Be 1
        $state.Project | Should -BeExactly 'Quietly.Tests'
        $state.Task | Should -BeExactly 'Companion tests'
        $state.Workspace | Should -BeExactly $run
        $state.ProjectDirectory | Should -BeExactly $run
        $state.Platform | Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
        $state.ProcessId | Should -Be $worker.Id
        $state.StartedUtc | Should -Match $iso
        $state.FinishedUtc | Should -Match $iso
        $state.Case | Should -BeExactly 'Worker terminated without a complete report'
        $state.Error | Should -BeExactly 'See worker.stderr.log; owned native processes may need explicit cleanup.'
        $state.PSObject.Properties.Name | Should -Not -Contain 'Cleanup'
        (& $read $run 'status.json').State | Should -BeExactly 'Crash'
        $outcome.Summary.State.State | Should -BeExactly 'Crash'
        $outcome.Hosted | Should -Be @('Summary: {"Project":"Quietly.Tests","Task":"Companion tests","State":"Crash","Passed":0,"Failed":1,"Error":"See worker.stderr.log; owned native processes may need explicit cleanup."}')
        $outcome.Polls | Should -Be 0 -Because 'a worker that already exited is not polled'
    }

    It 'keeps the saved status, fills only its missing identity and flags an unconfirmed container cleanup' {
        $run = & $newRun
        & $write $run 'status.json' '{"State":"Running","Project":"Custom","Task":"","Passed":2,"Failed":1,"ContainerId":"c1"}'
        $worker = & $exitedProcess
        $null = & $supervise $worker $run
        $state = (& $read $run 'status.json')
        $state.State | Should -BeExactly 'Crash'
        $state.Project | Should -BeExactly 'Custom' -Because 'a recorded identity is kept'
        $state.Task | Should -BeExactly 'Companion tests' -Because 'an empty identity field is filled'
        $state.Workspace | Should -BeExactly $run
        $state.Passed | Should -Be 2
        $state.Failed | Should -Be 2 -Because 'the crash counts as one more failure'
        $state.Cleanup | Should -BeExactly 'Unconfirmed: worker terminated before cleanup receipt'
    }

    It 'returns the summary the worker saved and leaves its status untouched' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' $running
        $outcome = & $supervise (& $exitedProcess) $run
        $outcome.Summary.State.State | Should -BeExactly 'Success'
        $outcome.Summary.State.Passed | Should -Be 3
        (& $read $run 'status.json').State | Should -BeExactly 'Running'
        $outcome.Hosted | Should -Be @('Summary: {"Project":"P","Task":"T","State":"Success","Passed":3,"Failed":0,"Error":null}')
    }

    It 'prints the newest report lines as they are while the worker runs, and nothing else' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'worker.stdout.log' "o1`no2`no3`no4`no5`n`no7`no8`n"
        & $write $run 'worker.stderr.log' "e1`n"
        $worker = & $startWorker $run 2
        $outcome = & $supervise $worker $run
        $outcome.Hosted.Count | Should -Be 5
        $outcome.Hosted[0..3] | Should -Be @('o5', 'o7', 'o8', 'e1') -Because 'the loop shows the last four new lines of each stream, without blank lines'
        $outcome.Hosted[4] | Should -BeLike 'Summary: *'
        $outcome.Polls | Should -BeGreaterThan 1
    }

    It 'colors the test marks of the relayed lines on a terminal, and only there' {
        $check = [string][char]0x2713; $cross = [string][char]0x2717; $escape = [string][char]27
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'worker.stdout.log' "[a][$check][one]`n[a][$cross][two]`n"
        Mock Test-QuietWorkspaceColorOutput -ModuleName 'Common' { $true }
        $worker = & $startWorker $run 2
        $outcome = & $supervise $worker $run
        $outcome.Hosted[0..1] | Should -Be @("[a][$escape[32m$check$escape[0m][one]", "[a][$escape[31m$cross$escape[0m][two]")
        Mock Test-QuietWorkspaceColorOutput -ModuleName 'Common' { $false }
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'worker.stdout.log' "[a][$check][one]`n"
        $plain = & $supervise (& $startWorker $run 2) $run
        $plain.Hosted[0] | Should -BeExactly "[a][$check][one]" -Because 'a redirected output keeps the plain line'
    }

    It 'prints the last six new lines when the worker has already exited' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'worker.stdout.log' "o1`no2`no3`no4`no5`n`no7`no8`n"
        & $write $run 'worker.stderr.log' "e1`n"
        $outcome = & $supervise (& $exitedProcess) $run
        $outcome.Hosted[0..5] | Should -Be @('o3', 'o4', 'o5', 'o7', 'o8', 'e1')
        $outcome.Hosted.Count | Should -Be 7
    }

    It 'refreshes jobs at ten seconds and times out only after the deadline' {
        $run = & $newRun
        & $write $run 'status.json' '{"State":"Running","Case":"Job case","Runs":[]}'
        # Start, then three polls. The refreshes at 0 and 10 also sample the next refresh time.
        $script:samples = [Collections.Generic.Queue[int]]::new([int[]]@(0, 0,0,0, 9,10, 10,10,11))
        Mock Get-QuietWorkspacePollTime -ModuleName Common {
            [DateTimeOffset]::UnixEpoch.AddSeconds($(if($script:samples.Count){$script:samples.Dequeue()}else{11}))
        }
        $worker = & $startWorker $run 60
        try {
            $outcome = & $supervise $worker $run @{ ShowRemoteJobs = $true; TimeoutSeconds = 10 }
            $outcome.Polls | Should -Be 2
            @($outcome.Hosted | Where-Object { $_ -ceq 'Job case' }) | Should -HaveCount 2
            $outcome.Summary.State.State | Should -BeExactly 'Timeout'
        } finally { if(!$worker.HasExited){$worker.Kill($true)} }
    }

    It 'does not refresh jobs at nine seconds' {
        $run = & $newRun
        & $write $run 'status.json' '{"State":"Running","Case":"Job case","Runs":[]}'
        # Start, the refresh at 0, then a poll at nine seconds before the deadline passes at eleven.
        $script:samples = [Collections.Generic.Queue[int]]::new([int[]]@(0, 0,0,0, 9,11))
        Mock Get-QuietWorkspacePollTime -ModuleName Common {
            [DateTimeOffset]::UnixEpoch.AddSeconds($(if($script:samples.Count){$script:samples.Dequeue()}else{11}))
        }
        $worker = & $startWorker $run 60
        try {
            $outcome = & $supervise $worker $run @{ ShowRemoteJobs = $true; TimeoutSeconds = 10 }
            @($outcome.Hosted | Where-Object { $_ -ceq 'Job case' }) | Should -HaveCount 1 -Because 'the next refresh is due at ten seconds'
            $outcome.Summary.State.State | Should -BeExactly 'Timeout'
        } finally { if(!$worker.HasExited){$worker.Kill($true)} }
    }

    It 'shows the remote jobs of the saved status only when asked' {
        $status = '{"State":"Running","Case":"Job case","Runs":[{"State":"success"},{"State":"failure"},{"State":"success"}]}'
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' $status
        $outcome = & $supervise (& $startWorker $run 1) $run @{ ShowRemoteJobs = $true }
        $outcome.Hosted[0..2] | Should -Be @('Job case', '[jobs] failure: 1', '[jobs] success: 2')
        $outcome.Hosted.Count | Should -Be 4

        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' $status
        $outcome = & $supervise (& $startWorker $run 1) $run
        $outcome.Hosted.Count | Should -Be 1 -Because 'without ShowRemoteJobs only the summary is printed'
    }

    It 'prints no blank case line for remote jobs without a case' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' '{"State":"Running","Runs":[{"State":"queued"}]}'
        $outcome = & $supervise (& $startWorker $run 1) $run @{ ShowRemoteJobs = $true }
        $outcome.Hosted[0] | Should -BeExactly '[jobs] queued: 1'
        $outcome.Hosted.Count | Should -Be 2
    }

    It 'shows no remote jobs without a saved status' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        $outcome = & $supervise (& $startWorker $run 1) $run @{ ShowRemoteJobs = $true }
        $outcome.Hosted.Count | Should -Be 1
        $outcome.Errors | Should -BeNullOrEmpty -Because 'a missing status is read as nothing, not as an error'
    }

    It 'shows no remote jobs for a status that holds null, without reading a member of it' {
        # A missing status reads as no value at all; a null document reads as $null, whose members strict mode refuses.
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' 'null'
        $outcome = & $supervise (& $startWorker $run 1) $run @{ ShowRemoteJobs = $true }
        $outcome.Hosted.Count | Should -Be 1
        $outcome.Errors | Should -BeNullOrEmpty
    }

    It 'leaves a running monitor alone' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        $monitor = & $startWorker $run 30
        try { $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor } }
        finally { $monitor.Kill($true); $monitor.Dispose() }
        $outcome.Starts.Count | Should -Be 0
    }

    It 'reopens a closed monitor without profile while the run has no terminal report' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' $running
        $monitor = & $exitedProcess
        $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor }
        $outcome.Starts.Count | Should -Be 1 -Because 'the restarted monitor is not a process, which ends further restarts'
        $monitorPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($commonModule.Path)), 'Watch-Tests.ps1')
        $start = $outcome.Starts[0]
        $start.FilePath | Should -BeExactly 'fixture-pwsh'
        $start.WindowStyle | Should -BeExactly 'Normal'
        $start.PassThru | Should -BeTrue
        $start.ArgumentList | Should -Be @('-NoProfile', '-File', ('"' + $monitorPath + '"'), '-RunDirectory', ('"' + $run + '"'))
        $start.RedirectStandardError | Should -BeExactly ([IO.Path]::Combine($run, 'monitor-restart-1.stderr.log'))
        $outcome.Summary.State.State | Should -BeExactly 'Success'
    }

    It 'does not reopen a monitor closed after the terminal report (<State>)' -ForEach @(
        @{ State = 'Success' }; @{ State = 'Failed' }; @{ State = 'Crash' }; @{ State = 'Timeout' }; @{ State = 'Cancelled' }
    ) {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' ('{"State":"' + $State + '"}')
        $monitor = & $exitedProcess
        $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor }
        $outcome.Starts.Count | Should -Be 0
    }

    It 'reopens a monitor when the terminal status has no summary yet' {
        $run = & $newRun
        & $write $run 'status.json' '{"State":"Success"}'
        $monitor = & $exitedProcess
        $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor }
        $outcome.Starts.Count | Should -Be 1
    }

    It 'reopens a monitor when the status cannot be read, and says why' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' '{broken'
        $monitor = & $exitedProcess
        $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor } -Verbose
        $outcome.Starts.Count | Should -Be 1
        @($outcome.Verbose | Where-Object { $_ -like 'Unreadable status while checking the monitor: *' }).Count | Should -BeGreaterThan 0
    }

    It 'reopens a monitor before any status exists, without reporting an unreadable status' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        $monitor = & $exitedProcess
        $outcome = & $supervise (& $startWorker $run 1) $run @{ Monitor = $monitor } -Verbose
        $outcome.Starts.Count | Should -Be 1
        @($outcome.Verbose | Where-Object { $_ -like 'Unreadable status*' }).Count | Should -Be 0 -Because 'a missing status is expected, not unreadable'
    }

    It 'stops the worker tree after three monitor restarts' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        & $write $run 'status.json' $running
        # The exited monitors start first: under load, their pwsh starts must not use up the worker's lifetime.
        $monitor = & $exitedProcess
        $restarted = @((& $exitedProcess), (& $exitedProcess), (& $exitedProcess), (& $exitedProcess))
        $worker = & $startWorker $run 60 -Child
        $childFile = [IO.Path]::Combine($run, 'child.pid')
        for ($i = 0; $i -lt 400 -and ![IO.File]::Exists($childFile); $i++) { Start-Sleep -Milliseconds 50 }
        $outcome = & $supervise $worker $run @{ Monitor = $monitor } -Monitors $restarted
        $outcome.Starts.Count | Should -Be 3
        @($outcome.Starts | ForEach-Object {$_.RedirectStandardError}) | Should -Be @(1..3 | ForEach-Object { [IO.Path]::Combine($run, "monitor-restart-$_.stderr.log") })
        $worker.HasExited | Should -BeTrue
        $outcome.Seconds | Should -BeLessThan 15 -Because 'the worker is stopped, not awaited'
        & $remainingChild $run | Should -BeNullOrEmpty -Because 'its children are stopped too'
        $state = (& $read $run 'summary.json').State
        $state.State | Should -BeExactly 'Crash'
        $state.Case | Should -BeExactly 'Visible monitor failed after three bounded restarts'
        $state.Error | Should -BeExactly 'See monitor*.stderr.log. The owned worker was stopped to prevent repeated windows.'
    }

    It 'stops the worker tree at its deadline and records a timeout over its saved summary' {
        $run = & $newRun
        & $write $run 'summary.json' $saved
        $worker = & $startWorker $run 60 -Child
        $childFile = [IO.Path]::Combine($run, 'child.pid')
        for ($i = 0; $i -lt 400 -and ![IO.File]::Exists($childFile); $i++) { Start-Sleep -Milliseconds 50 }
        $outcome = & $supervise $worker $run @{ TimeoutSeconds = 2 }
        $worker.HasExited | Should -BeTrue
        $outcome.Seconds | Should -BeLessThan 15
        & $remainingChild $run | Should -BeNullOrEmpty -Because 'its children are stopped too'
        $state = (& $read $run 'summary.json').State
        $state.State | Should -BeExactly 'Timeout'
        $state.Case | Should -BeExactly 'Worker terminated without a complete report'
        $outcome.Summary.State.State | Should -BeExactly 'Timeout'
    }
}

Describe 'Write-WorkspaceFailureDiagnostics' {
    It 'prints the terminal state and at most eight failing cases with their count' {
        $cases = 1..10 | ForEach-Object { [pscustomobject]@{Name="case $_";State='Failed';Error='boom'} }
        $summary = [pscustomobject]@{State=[pscustomobject]@{Project='P';Platform='linux';State='Failed';Passed=0;Failed=10;Error='x'};Suites=@([pscustomobject]@{Cases=$cases})}

        $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
        ($lines | Where-Object { $_ -like 'CI terminal state:*' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -like 'CI failed case:*' }).Count | Should -Be 8
        ($lines | Where-Object { $_ -like 'CI reports:*' }) | Should -Match 'failed cases shown: 8/10'
    }

    It 'truncates an oversized case message to 2048 characters' {
        $huge = 'x' * 5000
        $summary = [pscustomobject]@{State=[pscustomobject]@{Project='P';Platform='linux';State='Failed';Passed=0;Failed=1;Error='x'};Suites=@([pscustomobject]@{Cases=@([pscustomobject]@{Name='big';State='Failed';Error=$huge})})}

        $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
        $caseLine = $lines | Where-Object { $_ -like 'CI failed case:*' }
        $caseLine.Length | Should -BeLessThan 2200
        $caseLine | Should -Match '…$'
    }

    It 'keeps a case message of exactly 2048 characters whole and truncates one more' {
        # {"Name":"n","State":"Failed","Error":"…"} is 40 characters around its error text.
        foreach ($length in 2048, 2049) {
            $case = [pscustomobject]@{Name='n';State='Failed';Error=('e' * ($length - 40))}
            $summary = [pscustomobject]@{State=[pscustomobject]@{State='Failed'};Suites=@([pscustomobject]@{Cases=@($case)})}
            $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
            $message = ($case | Select-Object Name,State,Error | ConvertTo-Json -Compress)
            $message.Length | Should -Be $length
            $expected = if ($length -eq 2048) { $message } else { $message.Substring(0, 2048) + '…' }
            ($lines | Where-Object { $_ -like 'CI failed case:*' }) | Should -BeExactly ('CI failed case: ' + $expected)
        }
    }

    It 'reads a summary without suites as holding no case' {
        $summary = [pscustomobject]@{State=[pscustomobject]@{State='Crash'}}
        $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
        $lines[-1] | Should -BeExactly "CI reports: $TestDrive | failed cases shown: 0/0"
        $summary = [pscustomobject]@{State=[pscustomobject]@{State='Crash'};Suites=@([pscustomobject]@{Name='empty'})}
        $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
        $lines[-1] | Should -BeExactly "CI reports: $TestDrive | failed cases shown: 0/0" -Because 'a suite without cases holds no failed case'
    }

    It 'prints no case lines when every case passed' {
        $summary = [pscustomobject]@{State=[pscustomobject]@{Project='P';Platform='linux';State='Success';Passed=2;Failed=0;Error=$null};Suites=@([pscustomobject]@{Cases=@([pscustomobject]@{Name='ok';State='Passed';Error=$null})})}
        $lines = @(& $commonModule { param($s,$r) Write-WorkspaceFailureDiagnostics -Summary $s -RunDirectory $r } $summary $TestDrive 6>&1 | ForEach-Object { "$($_.MessageData)" })
        @($lines | Where-Object { $_ -like 'CI failed case:*' }).Count | Should -Be 0
        ($lines | Where-Object { $_ -like 'CI reports:*' }) | Should -Match 'failed cases shown: 0/0'
    }
}

Describe 'Test-QuietWorkspaceWindowsHost' {
    It 'tells whether this process runs on Windows' {
        & $commonModule { Test-QuietWorkspaceWindowsHost } | Should -Be $IsWindows
    }
}

Describe 'Stop-WorkspaceWorker' {
    BeforeAll {
        # An owned stand-in worker: pwsh running <workspace>/scripts/Invoke-TestWorker.ps1 for the run directory.
        $script:startOwned = { param([string]$Script = 'Start-Sleep -Seconds 60')
            $workspace = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
            $worker = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'scripts', 'Invoke-TestWorker.ps1')) -Text "param(`$RunDirectory)`n$Script`n"
            $run = [IO.Path]::Combine($workspace, 'run')
            $null = [IO.Directory]::CreateDirectory($run)
            $process = Start-Process -FilePath $pwshPath -ArgumentList @('-NoProfile', '-NonInteractive', '-File', ('"' + $worker + '"'), '-RunDirectory', ('"' + $run + '"')) -PassThru @hiddenWindow
            [pscustomobject]@{ Workspace = $workspace; Run = $run; Process = $process }
        }
        $script:writeStatus = { param($Owned, [hashtable]$Override = @{})
            $status = [ordered]@{ State = 'Running'; Workspace = $Owned.Workspace; ProcessId = $Owned.Process.Id; StartedUtc = $Owned.Process.StartTime.ToUniversalTime().ToString('o'); Project = 'P' }
            foreach ($entry in $Override.GetEnumerator()) { $status[$entry.Key] = $entry.Value }
            [IO.File]::WriteAllText([IO.Path]::Combine($Owned.Run, 'status.json'), ($status | ConvertTo-Json))
        }
        $script:stopOwned = { param($Owned, [hashtable]$Extra = @{})
            & $commonModule { param($owned, $extra) Stop-WorkspaceWorker -WorkspaceRoot $owned.Workspace -RunDirectory $owned.Run -Confirm:$false @extra } $Owned $Extra
        }
        $script:read = { param($Owned, [string]$Name) Get-Content -LiteralPath ([IO.Path]::Combine($Owned.Run, $Name)) -Raw | ConvertFrom-Json -DateKind String }
    }
    AfterEach { if ($script:owned -and !$script:owned.Process.HasExited) { $script:owned.Process.Kill($true) } ; $script:owned = $null }

    It 'refuses cancellation outside Windows' {
        Mock Test-QuietWorkspaceWindowsHost -ModuleName 'Common' { $false }
        { & $commonModule { param($d) Stop-WorkspaceWorker -WorkspaceRoot $d -RunDirectory $d } $TestDrive } | Should -Throw -ExpectedMessage 'WorkspaceWorkerCancellationRequiresWindows'
    }

    It 'leaves a run that already ended untouched (<State>)' -ForEach @(
        @{ State = 'Success' }; @{ State = 'Failed' }; @{ State = 'Crash' }; @{ State = 'Timeout' }; @{ State = 'Cancelled' }
    ) {
        Mock Test-QuietWorkspaceWindowsHost -ModuleName Common { $true }
        $run = [IO.Path]::Combine($TestDrive, 'finished-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        Set-Content -LiteralPath ([IO.Path]::Combine($run, 'status.json')) -Encoding utf8 -Value ('{"State":"' + $State + '","Workspace":"x","ProcessId":1,"StartedUtc":"2026-12-12T00:00:00Z"}')
        $result = & $commonModule { param($r, $d) Stop-WorkspaceWorker -WorkspaceRoot $r -RunDirectory $d } $TestDrive $run
        $result.State | Should -BeExactly $State
        $result.Stopped | Should -BeFalse
        $result.RunDirectory | Should -BeExactly $run
        Test-Path -LiteralPath ([IO.Path]::Combine($run, 'summary.json')) | Should -BeFalse
    }

    It 'checks the ownership of a run that has not ended, on any host' {
        Mock Test-QuietWorkspaceWindowsHost -ModuleName Common { $true }
        $run = [IO.Path]::Combine($TestDrive, 'running-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        Set-Content -LiteralPath ([IO.Path]::Combine($run, 'status.json')) -Encoding utf8 -Value ('{"State":"Running","Workspace":"' + ([IO.Path]::Combine($TestDrive, 'other').Replace('\', '\\')) + '","ProcessId":1,"StartedUtc":"2026-12-12T00:00:00Z"}')
        { & $commonModule { param($r, $d) Stop-WorkspaceWorker -WorkspaceRoot $r -RunDirectory $d } $TestDrive $run } | Should -Throw -ExpectedMessage 'WorkspaceWorkerOwnershipMismatch'
    }

    It 'accepts the ownership of its workspace recorded in another case, then looks for the worker, on any host' {
        Mock Test-QuietWorkspaceWindowsHost -ModuleName Common { $true }
        $run = [IO.Path]::Combine($TestDrive, 'running-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        # Windows paths ignore case. No process has the highest identifier, so the lookup after the ownership check fails.
        $recorded = $TestDrive.ToUpperInvariant().Replace('\', '\\')
        Set-Content -LiteralPath ([IO.Path]::Combine($run, 'status.json')) -Encoding utf8 -Value ('{"State":"Running","Workspace":"' + $recorded + '","ProcessId":' + [int]::MaxValue + ',"StartedUtc":"2026-12-12T00:00:00Z"}')
        { & $commonModule { param($r, $d) Stop-WorkspaceWorker -WorkspaceRoot $r -RunDirectory $d } $TestDrive $run } | Should -Throw -ErrorId 'NoProcessFoundForGivenId,Microsoft.PowerShell.Commands.GetProcessCommand'
    }

    It 'saves the cancellation and stops the whole worker tree' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned "`$child = Start-Process -FilePath '$($pwshPath.Replace("'", "''"))' -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 60' -PassThru$hiddenWindowText; [IO.File]::WriteAllText([IO.Path]::Combine(`$RunDirectory, 'child.pid'), [string]`$child.Id); Start-Sleep -Seconds 60"
        $childFile = [IO.Path]::Combine($owned.Run, 'child.pid')
        for ($i = 0; $i -lt 200 -and ![IO.File]::Exists($childFile); $i++) { Start-Sleep -Milliseconds 50 }
        & $writeStatus $owned
        $result = & $stopOwned $owned @{ Reason = 'Fixture reason' }
        $result.State | Should -BeExactly 'Cancelled'
        $result.Stopped | Should -BeTrue
        $result.RunDirectory | Should -BeExactly $owned.Run
        $owned.Process.HasExited | Should -BeTrue -Because 'the worker is awaited'
        Get-Process -Id ([int][IO.File]::ReadAllText($childFile)) -ErrorAction SilentlyContinue | Should -BeNullOrEmpty -Because 'its children are stopped too'
        $status = & $read $owned 'status.json'
        $status.State | Should -BeExactly 'Cancelled'
        $status.Case | Should -BeExactly 'Cancelled by explicit request'
        $status.Error | Should -BeExactly 'Fixture reason'
        $status.Project | Should -BeExactly 'P'
        $status.FinishedUtc | Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        [DateTimeOffset]::Parse($status.FinishedUtc, [Globalization.CultureInfo]::InvariantCulture) | Should -BeGreaterThan ([DateTimeOffset]::UtcNow.AddMinutes(-1))
        $summary = & $read $owned 'summary.json'
        $summary.State.State | Should -BeExactly 'Cancelled'
        @($summary.Suites).Count | Should -Be 0
        $summary.Cancellation.Reason | Should -BeExactly 'Fixture reason'
        $summary.Cancellation.Qualified | Should -BeFalse
    }

    It 'records the default reason' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned
        $null = & $stopOwned $owned
        (& $read $owned 'status.json').Error | Should -BeExactly 'Cancelled by user request.'
    }

    It 'changes nothing under WhatIf' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned
        $result = & $commonModule { param($owned) Stop-WorkspaceWorker -WorkspaceRoot $owned.Workspace -RunDirectory $owned.Run -WhatIf } $owned
        $result | Should -BeNullOrEmpty
        $owned.Process.HasExited | Should -BeFalse
        (& $read $owned 'status.json').State | Should -BeExactly 'Running'
        Test-Path -LiteralPath ([IO.Path]::Combine($owned.Run, 'summary.json')) | Should -BeFalse
    }

    It 'accepts a start time exactly thirty seconds away' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned @{ StartedUtc = $owned.Process.StartTime.ToUniversalTime().AddSeconds(30).ToString('o') }
        (& $stopOwned $owned).Stopped | Should -BeTrue
    }

    It 'recognizes a worker launched with forward-slash paths' -Skip:(-not $IsWindows) {
        $workspace = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
        $worker = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'scripts', 'Invoke-TestWorker.ps1')) -Text "param(`$RunDirectory)`nStart-Sleep -Seconds 60`n"
        $run = [IO.Path]::Combine($workspace, 'run')
        $null = [IO.Directory]::CreateDirectory($run)
        $process = Start-Process -FilePath $pwshPath -ArgumentList @('-NoProfile', '-NonInteractive', '-File', ('"' + $worker.Replace('\', '/') + '"'), '-RunDirectory', ('"' + $run.Replace('\', '/') + '"')) -PassThru @hiddenWindow
        $script:owned = [pscustomobject]@{ Workspace = $workspace; Run = $run; Process = $process }
        & $writeStatus $owned
        (& $stopOwned $owned).Stopped | Should -BeTrue
    }

    It 'describes the WhatIf operation with the worker and its run' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned
        $command = "Import-Module '$($commonModule.Path.Replace("'", "''"))' -DisableNameChecking -ErrorAction Stop; Stop-WorkspaceWorker -WorkspaceRoot '$($owned.Workspace.Replace("'", "''"))' -RunDirectory '$($owned.Run.Replace("'", "''"))' -WhatIf"
        $output = & $pwshPath -NoProfile -NonInteractive -Command $command 2>&1 | Out-String
        $output | Should -Match ([regex]::Escape('"Save cancellation and stop the owned worker tree" on target "PID ' + $owned.Process.Id + '; ' + $owned.Run + '"'))
        $owned.Process.HasExited | Should -BeFalse
    }

    It 'accepts a start time recorded within thirty seconds' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned @{ StartedUtc = $owned.Process.StartTime.ToUniversalTime().AddSeconds(-25).ToString('o') }
        (& $stopOwned $owned).Stopped | Should -BeTrue
    }

    It 'recognizes its workspace recorded in another case' -Skip:(-not $IsWindows) {
        # Windows paths ignore case: the same workspace in capitals is still the owner.
        $script:owned = & $startOwned
        & $writeStatus $owned @{ Workspace = $owned.Workspace.ToUpperInvariant() }
        (& $stopOwned $owned).Stopped | Should -BeTrue
        $owned.Process.HasExited | Should -BeTrue
    }

    It 'recognizes a pwsh worker whose process name is in another case' -Skip:(-not $IsWindows) {
        $script:owned = & $startOwned
        & $writeStatus $owned
        # The real worker, seen under the name PWSH: identifier, start time and stop still reach the process itself.
        Mock Get-Process -ModuleName Common {
            $worker = [psobject]::new($script:owned.Process)
            Add-Member -InputObject $worker -NotePropertyName ProcessName -NotePropertyValue 'PWSH' -Force
            $worker
        }
        (& $stopOwned $owned).Stopped | Should -BeTrue
        $owned.Process.HasExited | Should -BeTrue
        Should -Invoke Get-Process -ModuleName Common -Exactly 1 -ParameterFilter { @($Id) -contains $script:owned.Process.Id }
    }

    It 'refuses a worker that it cannot prove it owns: <Case>' -Skip:(-not $IsWindows) -ForEach @(
        @{ Case = 'another workspace'; Override = @{ Workspace = 'elsewhere' } }
        @{ Case = 'a start time 31 seconds away'; Shift = -31 }
        @{ Case = 'a later start time'; Shift = 31 }
        @{ Case = 'another run directory'; Arguments = 'other' }
        @{ Case = 'another script'; Script = 'other' }
        @{ Case = 'a process that is not pwsh'; Native = $true }
    ) {
        if ($Native) {
            $workspace = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
            $run = [IO.Path]::Combine($workspace, 'run')
            $null = [IO.Directory]::CreateDirectory($run)
            $worker = [IO.Path]::Combine($workspace, 'scripts', 'Invoke-TestWorker.ps1')
            # cmd.exe names the expected script and run in its command line, but it is not pwsh.
            $process = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', ('ping -n 60 127.0.0.1 >nul & rem "' + $worker + '" "' + $run + '"') -PassThru @hiddenWindow
            $script:owned = [pscustomobject]@{ Workspace = $workspace; Run = $run; Process = $process }
        } elseif ($Script -or $Arguments) {
            $workspace = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
            $run = [IO.Path]::Combine($workspace, 'run')
            $null = [IO.Directory]::CreateDirectory($run)
            $name = if ($Script) { 'Invoke-OtherWorker.ps1' } else { 'Invoke-TestWorker.ps1' }
            $worker = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'scripts', $name)) -Text "param(`$RunDirectory)`nStart-Sleep -Seconds 60`n"
            $target = if ($Arguments) { [IO.Path]::Combine($workspace, 'other') } else { $run }
            $process = Start-Process -FilePath $pwshPath -ArgumentList @('-NoProfile', '-File', ('"' + $worker + '"'), '-RunDirectory', ('"' + $target + '"')) -PassThru @hiddenWindow
            $script:owned = [pscustomobject]@{ Workspace = $workspace; Run = $run; Process = $process }
        } else {
            $script:owned = & $startOwned
        }
        $override = if ($Override) { $Override } elseif ($Shift) { @{ StartedUtc = $owned.Process.StartTime.ToUniversalTime().AddSeconds($Shift).ToString('o') } } else { @{} }
        & $writeStatus $owned $override
        { & $stopOwned $owned } | Should -Throw -ExpectedMessage 'WorkspaceWorkerOwnershipMismatch'
        $owned.Process.HasExited | Should -BeFalse
        Test-Path -LiteralPath ([IO.Path]::Combine($owned.Run, 'summary.json')) | Should -BeFalse
    }
}
