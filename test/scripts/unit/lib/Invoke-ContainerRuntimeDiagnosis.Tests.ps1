#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:diagnosisModule = Import-QuietTestLibrary -Name 'Invoke-ContainerRuntimeDiagnosis'
    $script:paths = & $diagnosisModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        foreach ($dependency in @('Common', 'RuntimeDiagnosis')) {
            Import-Module ([IO.Path]::Combine($library, "$dependency.psm1")) -DisableNameChecking -ErrorAction Stop
        }
        [pscustomobject]@{
            Library = $library
            Entry = [IO.Path]::GetFullPath([IO.Path]::Combine($library, '../Invoke-ContainerRuntimeDiagnosis.ps1'))
            Workspace = Split-Path ([IO.Path]::GetDirectoryName($library)) -Parent
        }
    }
    $script:core = 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh'
    $script:realWriteJson = & $diagnosisModule { Get-Command Write-WorkspaceJson -CommandType Function }

    # Reports are plain data: a script block in a report value is a defect, refused before serialization would walk it.
    function Test-ReportHasScriptBlock($Value, [int]$Depth = 0) {
        if ($null -eq $Value -or $Depth -gt 10) { return $false }
        if ($Value -is [scriptblock]) { return $true }
        if ($Value -is [string] -or $Value.GetType().IsPrimitive) { return $false }
        $children = if ($Value -is [Collections.IDictionary]) { @($Value.Values) }
        elseif ($Value -is [Collections.IEnumerable]) { @($Value) }
        elseif ($Value -is [Management.Automation.PSCustomObject]) { @($Value.PSObject.Properties.Value) }
        else { @() }
        foreach ($child in $children) { if (Test-ReportHasScriptBlock $child ($Depth + 1)) { return $true } }
        $false
    }
    $script:imageId = 'sha256:' + ('a' * 64)

    function New-DiagnosisWorkspace {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $core, 'engine', 'EngineSession.cs')) -Text "using System;`n    var rid = RuntimeInformation.RuntimeIdentifier;  `nother();`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $core, 'engine', 'TerminalBridge.cs')) -Text "a();`nthrow HostRuntimeMismatch;`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'scripts', 'Invoke-TestWorker.ps1')) -Text "# worker`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $core, 'resources', 'runtime', 'runtimes', 'linux-x64', 'native', 'libe_sqlite3.so')) -Text 'native-x64'
        $root
    }

    function Read-DiagnosisJson([string]$Path) {
        Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -DateKind String
    }

    function Invoke-DiagnosisWorker {
        param([hashtable]$Request = @{}, [string]$Rid = 'linux-x64')
        $values = @{ Image = 'local/image:tag'; ExpectedRuntimeIdentifier = $Rid; RuntimeRoots = @('/usr/lib/dotnet', '/usr/share/dotnet'); ExpectedRuntimeMajor = 10 }
        foreach ($key in $Request.Keys) { $values[$key] = $Request[$key] }
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($run, 'request.json')) -Text ($values | ConvertTo-Json)
        Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'local/image:tag' -ExpectedRuntimeIdentifier $Rid -WorkspaceRoot $workspace -RunDirectory $run -Worker -Confirm:$false
    }

    function Get-DiagnosisFailure([scriptblock]$Action) {
        try { $null = & $Action } catch { return $_.Exception.Message }
        throw 'ExpectedFailure'
    }
}

Describe 'Invoke-QuietScriptInvokeContainerRuntimeDiagnosis' {
    BeforeEach {
        $script:workspace = New-DiagnosisWorkspace
        $script:run = [IO.Path]::Combine($TestDrive, 'runs', [guid]::NewGuid().ToString('N'))
        $script:targetsRoot = $null
        Mock Get-QuietRuntimeTargets -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
            @([pscustomobject]@{ Rid = 'win-x64' }, [pscustomobject]@{ Rid = 'linux-x64' }, [pscustomobject]@{ Rid = 'linux-arm64' }, [pscustomobject]@{ Rid = 'linux-musl-x64' })
        }
        Mock Import-Module -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {}
        $script:started = [Collections.Generic.List[hashtable]]::new()
        Mock Start-Process -ModuleName 'Invoke-ContainerRuntimeDiagnosis' { $script:started.Add($PesterBoundParameters.Clone()); [Diagnostics.Process]::new() }
        $script:waited = $null
        $script:waitState = 'Success'
        Mock Wait-WorkspaceWorker -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
            $script:waited = $PesterBoundParameters.Clone()
            [pscustomobject]@{ State = [pscustomobject]@{ State = $script:waitState; Cleanup = 'RemovedOwnedContainer' }; Diagnosis = [pscustomobject]@{ Decision = 'HostBootstrapFailure' } }
        }
        Mock Get-QuietReportRoot -ModuleName 'Invoke-ContainerRuntimeDiagnosis' { $script:reportRequest = @{ Root = $WorkspaceRoot; Category = $Category }; [IO.Path]::Combine($TestDrive, 'reports') }
        Mock Invoke-CiProcess -ModuleName 'Invoke-ContainerRuntimeDiagnosis' { throw 'UnexpectedPodman' }
    }

    Context 'validation and preview' {
        It 'previews without reading the catalogue or writing' {
            Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -RunDirectory $run -WhatIf
            Should -Invoke Get-QuietRuntimeTargets -ModuleName 'Invoke-ContainerRuntimeDiagnosis' -Times 0 -Exactly
            Test-Path -LiteralPath $run | Should -BeFalse
        }

        It 'names the entry point as the preview target' {
            $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
            $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
            try { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WhatIf } finally { $null = Stop-Transcript }
            $hostText = [IO.File]::ReadAllText($path) -replace '\r?\n', ''
            $hostText | Should -Match ([regex]::Escape('"Execute automation: Invoke-ContainerRuntimeDiagnosis"'))
            $hostText | Should -Match ([regex]::Escape('"' + $paths.Entry + '"'))
        }

        It 'rejects the runtime identifier <Rid>' -ForEach @(@{ Rid = 'linux-x86' }, @{ Rid = "linux-x64`n" }, @{ Rid = 'win-x64' }) {
            { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier $Rid -Confirm:$false } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeContainerRuntimeDiagnosis'
        }

        It 'rejects the CLR major <Major>' -ForEach @(@{ Major = 9 }, @{ Major = 100 }) {
            { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -ExpectedRuntimeMajor $Major -Confirm:$false } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeContainerRuntimeDiagnosis'
        }

        It 'accepts the CLR major <Major> at the edge of the range' -ForEach @(@{ Major = 10 }, @{ Major = 99 }) {
            $null = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -ExpectedRuntimeMajor $Major -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false)
            (Read-DiagnosisJson ([IO.Path]::Combine($run, 'request.json'))).ExpectedRuntimeMajor | Should -Be $Major
        }

        It 'stops at the first step that fails' {
            { Use-QuietTestNonTerminatingError -Module $diagnosisModule -Command 'Assert-QuietDiagnosisRuntimeRoots' -Action { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            Test-Path -LiteralPath $run | Should -BeFalse
        }

        It 'refuses a target the catalogue does not distribute' {
            Mock Get-QuietRuntimeTargets -ModuleName 'Invoke-ContainerRuntimeDiagnosis' { @([pscustomobject]@{ Rid = 'linux-arm64' }, [pscustomobject]@{ Rid = 'LINUX-X64' }) }
            Get-DiagnosisFailure { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -RunDirectory $run -Headless -Confirm:$false } | Should -BeExactly 'DiagnosticTargetNotDistributed'
            Test-Path -LiteralPath $run | Should -BeFalse
        }

        It 'refuses the runtime root <Root>' -ForEach @(@{ Root = 'usr/lib/dotnet' }, @{ Root = '/usr/../etc' }, @{ Root = "/usr/lib`n" }, @{ Root = '/usr/lib dotnet' }, @{ Root = '/' }, @{ Root = '' }) {
            Get-DiagnosisFailure { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -RuntimeRoots @('/usr/lib/dotnet', $Root) -RunDirectory $run -Headless -Confirm:$false } | Should -BeExactly 'DiagnosticRuntimeRootInvalid'
            Test-Path -LiteralPath $run | Should -BeFalse
        }
    }

    Context 'launcher' {
        It 'loads its helper libraries from the library directory' {
            $null = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false)
            foreach ($helper in 'Common.psm1', 'RuntimeDiagnosis.psm1') {
                Should -Invoke Import-Module -ModuleName 'Invoke-ContainerRuntimeDiagnosis' -ParameterFilter { $Name -ceq [IO.Path]::Combine($paths.Library, $helper) } -Times 1 -Exactly
            }
        }

        It 'writes the request, starts a hidden headless worker and returns its summary' {
            $output = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'my image' -ExpectedRuntimeIdentifier linux-arm64 -RuntimeRoots @('/opt/dotnet') -ExpectedRuntimeMajor 11 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false)
            $output.Count | Should -Be 1
            $output[0].State | Should -BeExactly 'Success'
            $output[0].Decision | Should -BeExactly 'HostBootstrapFailure'
            $output[0].RunDirectory | Should -BeExactly $run
            $output[0].Cleanup | Should -BeExactly 'RemovedOwnedContainer'
            $request = Read-DiagnosisJson ([IO.Path]::Combine($run, 'request.json'))
            $request.Image | Should -BeExactly 'my image'
            $request.ExpectedRuntimeIdentifier | Should -BeExactly 'linux-arm64'
            @($request.RuntimeRoots) | Should -BeExactly @('/opt/dotnet')
            $request.ExpectedRuntimeMajor | Should -Be 11
            $started.Count | Should -Be 1
            $runner = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
            $started[0].FilePath | Should -BeExactly $runner
            @($started[0].ArgumentList) | Should -BeExactly @('-NoProfile', '-File', "`"$($paths.Entry)`"", '-WorkspaceRoot', "`"$workspace`"", '-RunDirectory', "`"$run`"", '-Image', '"my image"', '-ExpectedRuntimeIdentifier', 'linux-arm64', '-Worker')
            $started[0].PassThru | Should -BeTrue
            $started[0].RedirectStandardOutput | Should -BeExactly ([IO.Path]::Combine($run, 'worker.stdout.log'))
            $started[0].RedirectStandardError | Should -BeExactly ([IO.Path]::Combine($run, 'worker.stderr.log'))
            $started[0].WindowStyle | Should -Be $(if ($IsWindows) { 'Hidden' } else { $null })
            $waited.Runner | Should -BeExactly $runner
            $waited.RunDirectory | Should -BeExactly $run
            $waited.WorkspaceRoot | Should -BeExactly $workspace
            $waited.TimeoutSeconds | Should -Be 600
            $waited.Monitor | Should -BeNullOrEmpty
            $waited.Worker | Should -Not -BeNullOrEmpty
        }

        It 'generates a run directory under the runtime-diagnosis report root' {
            $output = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -Headless -Confirm:$false)
            $reportRequest.Root | Should -BeExactly $workspace
            $reportRequest.Category | Should -BeExactly 'runtime-diagnosis'
            $output[0].RunDirectory | Should -Match ('\A' + [regex]::Escape([IO.Path]::Combine($TestDrive, 'reports')) + '[\\/][0-9a-f]{32}\z')
            Test-Path -LiteralPath ([IO.Path]::Combine($output[0].RunDirectory, 'request.json')) | Should -BeTrue
            @((Read-DiagnosisJson ([IO.Path]::Combine($output[0].RunDirectory, 'request.json'))).RuntimeRoots) | Should -BeExactly @('/usr/lib/dotnet', '/usr/share/dotnet')
            (Read-DiagnosisJson ([IO.Path]::Combine($output[0].RunDirectory, 'request.json'))).ExpectedRuntimeMajor | Should -Be 10
        }

        It 'defaults to the checkout containing the library' {
            $null = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -Headless -Confirm:$false)
            $reportRequest.Root | Should -BeExactly $paths.Workspace
            $waited.WorkspaceRoot | Should -BeExactly $paths.Workspace
            $started[0].ArgumentList[4] | Should -BeExactly ('"' + $paths.Workspace + '"')
        }

        It 'resolves a relative run directory against the current location' {
            Push-Location -LiteralPath $TestDrive
            try { $output = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory 'relative-run' -Headless -Confirm:$false) }
            finally { Pop-Location }
            $output[0].RunDirectory | Should -BeExactly ([IO.Path]::Combine($TestDrive, 'relative-run'))
            Test-Path -LiteralPath ([IO.Path]::Combine($TestDrive, 'relative-run', 'request.json')) | Should -BeTrue
        }

        It 'refuses an existing run directory' {
            $null = New-Item -ItemType Directory -Path $run -Force
            Get-DiagnosisFailure { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false } | Should -BeExactly 'RuntimeDiagnosisRunExists'
            $started.Count | Should -Be 0
        }

        It 'returns the summary before failing an incomplete diagnosis' {
            $script:waitState = 'Crash'
            $script:collected = [Collections.Generic.List[object]]::new()
            Get-DiagnosisFailure { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false | ForEach-Object { $script:collected.Add($_) } } | Should -BeExactly "Runtime diagnosis incomplete: $run"
            $collected.Count | Should -Be 1
            $collected[0].State | Should -BeExactly 'Crash'
        }

        It 'starts a hidden worker and opens the visible monitor on a Windows host' {
            # Start-Process is a double, so the Windows branch runs on every host.
            $output = Invoke-QuietTestAsPlatform -Module $diagnosisModule -Platform Windows -ScriptBlock {
                , @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false)
            }
            $started[0].FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh.exe'))
            $started[0].WindowStyle | Should -Be 'Hidden'
            $monitorPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($paths.Library), 'Watch-Tests.ps1')
            $output[0] | Should -BeExactly ('Monitor: pwsh -NoProfile -File "' + $monitorPath + '" -RunDirectory "' + $run + '"')
            $output[1].State | Should -BeExactly 'Success'
            $started.Count | Should -Be 2
            $started[1].FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh.exe'))
            $started[1].WindowStyle | Should -Be 'Normal'
            $started[1].PassThru | Should -BeTrue
            @($started[1].ArgumentList) | Should -BeExactly @('-NoProfile', '-File', ('"' + $monitorPath + '"'), '-RunDirectory', ('"' + $run + '"'))
            $started[1].RedirectStandardError | Should -BeExactly ([IO.Path]::Combine($run, 'monitor.stderr.log'))
            $waited.Monitor | Should -Not -BeNullOrEmpty
        }

        It 'refuses a local run on a Unix host and starts a headless worker there without a window style' {
            Invoke-QuietTestAsPlatform -Module $diagnosisModule -Platform Linux -ScriptBlock {
                Get-DiagnosisFailure { Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false } | Should -BeExactly 'Launch locally from Windows for the visible diagnostic monitor.'
                Test-Path -LiteralPath $run | Should -BeFalse
                $output = @(Invoke-QuietScriptInvokeContainerRuntimeDiagnosis -Image 'x' -ExpectedRuntimeIdentifier linux-x64 -WorkspaceRoot $workspace -RunDirectory $run -Headless -Confirm:$false)
                $output[-1].State | Should -BeExactly 'Success'
            }
            $started.Count | Should -Be 1
            $started[0].FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh'))
            $started[0].ContainsKey('WindowStyle') | Should -BeFalse
        }

        It 'opens the monitor on the run and returns its reopening command' {
            $scripts = [IO.Path]::Combine($TestDrive, 'scripts root')
            $opened = & $diagnosisModule { param($Runner, $Scripts, $Run) Start-QuietDiagnosisMonitor $Runner $Scripts $Run } 'monitor-runner' $scripts $run
            $monitorPath = [IO.Path]::Combine($scripts, 'Watch-Tests.ps1')
            $opened.Command | Should -BeExactly ('Monitor: pwsh -NoProfile -File "' + $monitorPath + '" -RunDirectory "' + $run + '"')
            $opened.Process | Should -BeOfType ([Diagnostics.Process])
            $started.Count | Should -Be 1
            $started[0].FilePath | Should -BeExactly 'monitor-runner'
            $started[0].WindowStyle | Should -Be 'Normal'
            $started[0].PassThru | Should -BeTrue
            @($started[0].ArgumentList) | Should -BeExactly @('-NoProfile', '-File', ('"' + $monitorPath + '"'), '-RunDirectory', ('"' + $run + '"'))
            $started[0].RedirectStandardError | Should -BeExactly ([IO.Path]::Combine($run, 'monitor.stderr.log'))
        }
    }

    Context 'worker' {
        BeforeEach {
            $null = New-Item -ItemType Directory -Path $run -Force
            $script:world = @{ Id = $imageId; Architecture = 'amd64'; Os = 'linux'; Fail = @(); Throw = @(); Probes = @{}; Exec = @() }
            foreach ($variant in @('Default', 'Root0', 'Root1')) { $world.Probes[$variant] = @{ Phase = 'Complete'; RuntimeIdentifier = 'linux-x64'; Variant = $variant } }
            $script:podman = [Collections.Generic.List[object]]::new()
            $script:snapshots = [Collections.Generic.List[object]]::new()
            Mock Write-WorkspaceJson -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
                if (Test-ReportHasScriptBlock $Value) { throw "ReportContainsScriptBlock: $Path" }
                & $script:realWriteJson -Path $Path -Value $Value
            }
            $world.OsLines = $null
            Mock Invoke-CiProcess -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
                $arguments = @($ArgumentList)
                $key = $arguments -join ' '
                $script:podman.Add([pscustomobject]@{ FilePath = $FilePath; Arguments = $arguments; TimeoutSeconds = $TimeoutSeconds })
                $statusPath = [IO.Path]::Combine($run, 'status.json')
                if ([IO.File]::Exists($statusPath)) { $script:snapshots.Add([pscustomobject]@{ Key = $key; Status = (Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json -AsHashtable -DateKind String) }) }
                if (@($world.Throw | Where-Object { $key -like $_ }).Count) { throw "PodmanThrew: $key" }
                $lines = switch -Regex ($key) {
                    '\Aimage inspect --format \{\{\.Id\}\} ' { @($world.Id) }
                    '\Aimage inspect --format \{\{\.Architecture\}\} ' { @($world.Architecture) }
                    '\Aimage inspect --format \{\{\.Os\}\} ' { if ($world.OsLines) { @($world.OsLines) } else { @($world.Os) } }
                    '\Aexec ' { @($world.Exec) }
                    '\Acp [^ ]+:/diagnostic/(?<variant>\w+)\.json (?<destination>.+)\z' {
                        $probe = $world.Probes[$Matches.variant]
                        if ($probe) { [IO.File]::WriteAllText($Matches.destination, ($probe | ConvertTo-Json)) }
                        @()
                    }
                    default { @() }
                }
                foreach ($line in @($lines)) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $State }
                $failing = @($world.Fail | Where-Object { $key -like $_ }).Count -gt 0
                [pscustomobject]@{ Outcome = $(if ($failing) { 'Failed' } else { 'Success' }); ExitCode = $(if ($failing) { 125 } else { 0 }); ElapsedMs = 7 }
            }
            $script:staged = $null
            Mock Copy-QuietRuntimeProbeInputs -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
                $script:staged = $PesterBoundParameters.Clone()
                $null = New-QuietTestFile -Path ([IO.Path]::Combine($Destination, 'Probe-ContainerRuntime.ps1')) -Text 'probe'
                $null = New-QuietTestFile -Path ([IO.Path]::Combine($Destination, 'lib', 'RuntimeDiagnosis.psm1')) -Text 'library'
            }
            $script:diagnosed = $null
            Mock Get-QuietRuntimeDiagnosis -ModuleName 'Invoke-ContainerRuntimeDiagnosis' {
                $script:diagnosed = $PesterBoundParameters.Clone()
                [ordered]@{ Decision = 'NativeResourceSelected'; Major = $ExpectedRuntimeMajor }
            }
        }

        It 'probes the default and each runtime root in one owned networkless container' {
            Invoke-DiagnosisWorker -Request @{ ExpectedRuntimeMajor = 11 }
            $calls = @($podman | ForEach-Object { $_.Arguments -join ' ' })
            $create = @($podman | Where-Object { $_.Arguments[0] -ceq 'create' })[0].Arguments
            $name = $create[4]
            $name | Should -Match '\Aquietcli-runtime-[0-9a-f]{12}\z'
            $create[6] | Should -Match ('\Aorg\.frenchexdev\.quietcli2\.owner=' + $name.Substring(17) + '[0-9a-f]{20}\z')
            $stage = [IO.Path]::Combine($run, 'inputs')
            $calls | Should -BeExactly @(
                'image inspect --format {{.Id}} local/image:tag'
                "image inspect --format {{.Architecture}} $imageId"
                "image inspect --format {{.Os}} $imageId"
                "create --pull=never --network=none --name $name --label $($create[6]) --entrypoint /bin/sh $imageId -c sleep 540"
                "cp $($stage.Replace('\', '/'))/. ${name}:/diagnostic"
                "start $name"
                "exec $name pwsh -NoProfile -File /diagnostic/Probe-ContainerRuntime.ps1 -OutputPath /diagnostic/Default.json -AssetsRoot /diagnostic/assets -ExpectedRuntimeIdentifier linux-x64"
                "cp ${name}:/diagnostic/Default.json $([IO.Path]::Combine($run, 'Default.json'))"
                "exec --env DOTNET_ROOT=/usr/lib/dotnet --env DOTNET_ROOT_X64=/usr/lib/dotnet $name pwsh -NoProfile -File /diagnostic/Probe-ContainerRuntime.ps1 -OutputPath /diagnostic/Root0.json -AssetsRoot /diagnostic/assets -ExpectedRuntimeIdentifier linux-x64"
                "cp ${name}:/diagnostic/Root0.json $([IO.Path]::Combine($run, 'Root0.json'))"
                "exec --env DOTNET_ROOT=/usr/share/dotnet --env DOTNET_ROOT_X64=/usr/share/dotnet $name pwsh -NoProfile -File /diagnostic/Probe-ContainerRuntime.ps1 -OutputPath /diagnostic/Root1.json -AssetsRoot /diagnostic/assets -ExpectedRuntimeIdentifier linux-x64"
                "cp ${name}:/diagnostic/Root1.json $([IO.Path]::Combine($run, 'Root1.json'))"
                "rm --force $name"
            )
            @($podman | Where-Object { $_.FilePath -cne 'podman' -or $_.TimeoutSeconds -ne 60 }).Count | Should -Be 0
            $staged.ScriptsRoot | Should -BeExactly ([IO.Path]::GetDirectoryName($paths.Library))
            $staged.Destination | Should -BeExactly $stage
            $staged.Confirm | Should -BeFalse
            Should -Invoke Import-Module -ModuleName 'Invoke-ContainerRuntimeDiagnosis' -ParameterFilter { $Name -ceq [IO.Path]::Combine($stage, 'lib/RuntimeDiagnosis.psm1') -and $Force } -Times 1 -Exactly
            $diagnosed.ExpectedRuntimeIdentifier | Should -BeExactly 'linux-x64'
            $diagnosed.ExpectedRuntimeMajor | Should -Be 11
            $diagnosed.Image.Id | Should -BeExactly $imageId
            $diagnosed.Image.Architecture | Should -BeExactly 'amd64'
            $diagnosed.Image.Os | Should -BeExactly 'linux'
            @($diagnosed.Observations.Name) | Should -BeExactly @('Default', 'Root0', 'Root1')
            @($diagnosed.Observations.RuntimeRoot) | Should -BeExactly @($null, '/usr/lib/dotnet', '/usr/share/dotnet')
            @($diagnosed.Observations.Outcome) | Should -BeExactly @('Success', 'Success', 'Success')
            $diagnosed.Observations[1].Probe.Variant | Should -BeExactly 'Root0'
            $diagnosed.Observations[2].Execution.Arguments[2] | Should -BeExactly 'DOTNET_ROOT=/usr/share/dotnet'

            $summary = Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))
            $summary.Qualification | Should -BeExactly 'DiagnosticOnly'
            $summary.Diagnosis.Decision | Should -BeExactly 'NativeResourceSelected'
            $summary.Image.Id | Should -BeExactly $imageId
            $summary.State.State | Should -BeExactly 'Success'
            $summary.State.Case | Should -BeExactly 'NativeResourceSelected'
            $summary.State.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
            $summary.State.Error | Should -BeNullOrEmpty
            $summary.State.ContainerId | Should -BeExactly $name
            $summary.State.Platform | Should -BeExactly 'linux-x64'
            $summary.State.Project | Should -BeExactly 'FrenchExDev2.QuietCli.Core.PoSh'
            $summary.State.Task | Should -BeExactly 'Container runtime and RID diagnosis'
            $summary.State.Workspace | Should -BeExactly $workspace
            $summary.State.ProjectDirectory | Should -BeExactly ([IO.Path]::Combine($workspace, 'src', 'Core', 'src', 'FrenchExDev2.QuietCli.Core.PoSh'))
            $summary.State.ProcessId | Should -Be $PID
            [DateTimeOffset]::ParseExact($summary.State.FinishedUtc, 'o', [Globalization.CultureInfo]::InvariantCulture) | Should -BeGreaterOrEqual ([DateTimeOffset]::ParseExact($summary.State.StartedUtc, 'o', [Globalization.CultureInfo]::InvariantCulture))
            @($summary.State.Runs.Identity) | Should -BeExactly @("$name/Default", "$name/Root0", "$name/Root1")
            @($summary.State.Runs.State) | Should -BeExactly @('Success', 'Success', 'Success')
            @($summary.State.Runs.Platform) | Should -BeExactly @('linux-x64', 'linux-x64', 'linux-x64')
            foreach ($runRow in $summary.State.Runs) { foreach ($stamp in $runRow.StartedUtc, $runRow.FinishedUtc) { [DateTimeOffset]::ParseExact($stamp, 'o', [Globalization.CultureInfo]::InvariantCulture).Offset | Should -Be ([TimeSpan]::Zero) } }
            $first = $snapshots[0].Status
            $first.State | Should -BeExactly 'Running'
            $first.Case | Should -BeExactly 'Inspect immutable image'
            $first.Cleanup | Should -BeExactly 'NotCreated'
            $first.FinishedUtc | Should -BeNullOrEmpty
            $first.Runs.Count | Should -Be 0
            $first.Platform | Should -BeExactly 'linux-x64'
            $probing = @($snapshots | Where-Object { $_.Key -like 'exec *Root0.json*' })[0].Status
            $probing.Case | Should -BeExactly 'Probe Root0 /usr/lib/dotnet'
            $probing.Runs[1].State | Should -BeExactly 'Running'
            $probing.Runs[1].Platform | Should -BeExactly '-'
            $probing.Runs[1].FinishedUtc | Should -BeNullOrEmpty
            $probing.Runs[0].State | Should -BeExactly 'Success'
            @($snapshots | Where-Object { $_.Key -like 'exec *Default.json*' })[0].Status.Case | Should -BeExactly 'Probe Default '
            (Read-DiagnosisJson ([IO.Path]::Combine($run, 'status.json'))).State | Should -BeExactly 'Success'
            (Read-DiagnosisJson ([IO.Path]::Combine($run, 'diagnosis.json'))).Decision | Should -BeExactly 'NativeResourceSelected'
            $commands = @(Read-DiagnosisJson ([IO.Path]::Combine($run, 'commands.json')))
            $commands.Count | Should -Be 13
            $commands[0].Outcome | Should -BeExactly 'Success'
            $commands[0].ExitCode | Should -Be 0
            $commands[0].ElapsedMs | Should -Be 7
            @($commands[0].Diagnostics) | Should -BeExactly @($imageId)
        }

        It 'records the source bindings, native assets and staged scripts' {
            Invoke-DiagnosisWorker
            $inputs = Read-DiagnosisJson ([IO.Path]::Combine($run, 'inputs.json'))
            $inputs.Image.Id | Should -BeExactly $imageId
            $source = [IO.Path]::Combine($workspace, $core, 'resources', 'runtime', 'runtimes', 'linux-x64', 'native', 'libe_sqlite3.so')
            @($inputs.Assets).Count | Should -Be 1
            $inputs.Assets[0].Rid | Should -BeExactly 'linux-x64'
            $inputs.Assets[0].SHA256 | Should -BeExactly (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
            [IO.File]::ReadAllText([IO.Path]::Combine($run, 'inputs', 'assets', 'linux-x64', 'libe_sqlite3.so')) | Should -BeExactly 'native-x64'
            Test-Path -LiteralPath ([IO.Path]::Combine($run, 'inputs', 'assets', 'linux-arm64')) | Should -BeFalse
            $assets = @(Read-DiagnosisJson ([IO.Path]::Combine($run, 'inputs', 'assets', 'assets.json')))
            $assets[0].Rid | Should -BeExactly 'linux-x64'
            @($inputs.SourceBindings.Path) | Should -BeExactly @("$core/engine/EngineSession.cs", "$core/engine/TerminalBridge.cs", 'scripts/Invoke-TestWorker.ps1')
            $inputs.SourceBindings[0].SHA256 | Should -BeExactly (Get-FileHash -LiteralPath ([IO.Path]::Combine($workspace, $core, 'engine', 'EngineSession.cs')) -Algorithm SHA256).Hash
            @($inputs.SourceBindings[0].RelevantLines).Count | Should -Be 1
            $inputs.SourceBindings[0].RelevantLines[0].Line | Should -Be 2
            $inputs.SourceBindings[0].RelevantLines[0].Text | Should -BeExactly 'var rid = RuntimeInformation.RuntimeIdentifier;'
            $inputs.SourceBindings[1].RelevantLines[0].Line | Should -Be 2
            $inputs.SourceBindings[1].RelevantLines[0].Text | Should -BeExactly 'throw HostRuntimeMismatch;'
            @($inputs.SourceBindings[2].RelevantLines).Count | Should -Be 0
            @($inputs.Scripts.Path) | Should -BeExactly @('Probe-ContainerRuntime.ps1')
            $inputs.Scripts[0].SHA256 | Should -BeExactly (Get-FileHash -LiteralPath ([IO.Path]::Combine($run, 'inputs', 'Probe-ContainerRuntime.ps1')) -Algorithm SHA256).Hash
        }

        It 'uses the ARM64 runtime variable for an arm64 image' {
            $world.Architecture = 'arm64'
            Invoke-DiagnosisWorker -Request @{ RuntimeRoots = @('/opt/dotnet') }
            $exec = @($podman | Where-Object { $_.Arguments[0] -ceq 'exec' })
            $exec.Count | Should -Be 2
            @($exec[1].Arguments[1..4]) | Should -BeExactly @('--env', 'DOTNET_ROOT=/opt/dotnet', '--env', 'DOTNET_ROOT_ARM64=/opt/dotnet')
        }

        It 'probes only the default without runtime roots' {
            Invoke-DiagnosisWorker -Request @{ RuntimeRoots = @() }
            @($podman | Where-Object { $_.Arguments[0] -ceq 'exec' }).Count | Should -Be 1
        }

        It 'refuses a request root that bypassed the launcher' {
            Get-DiagnosisFailure { Invoke-DiagnosisWorker -Request @{ RuntimeRoots = @('/usr/lib', '/x/../etc') } } | Should -BeExactly 'DiagnosticRuntimeRootInvalid'
            $podman.Count | Should -Be 0
        }

        It 'bounds each command to 20 diagnostics of at most 2000 characters' {
            $world.Exec = @(('a' * 1999), ('b' * 2000), ('c' * 2001)) + @(1..30 | ForEach-Object { "line $_" })
            Invoke-DiagnosisWorker -Request @{ RuntimeRoots = @() }
            $exec = @(Read-DiagnosisJson ([IO.Path]::Combine($run, 'commands.json')) | Where-Object { $_.Arguments[0] -ceq 'exec' })[0]
            @($exec.Diagnostics).Count | Should -Be 20
            $exec.Diagnostics[0].Length | Should -Be 1999
            $exec.Diagnostics[1].Length | Should -Be 2000
            $exec.Diagnostics[2] | Should -BeExactly ('c' * 2000)
            $exec.Diagnostics[19] | Should -BeExactly 'line 17'
        }

        It 'records a failed variant when <Case>' -ForEach @(
            @{ Case = 'the probe command fails'; Setup = { $world.Fail = @('exec *Root0.json*') }; Platform = 'linux-x64' }
            @{ Case = 'the probe report cannot be copied'; Setup = { $world.Fail = @('cp *:/diagnostic/Root0.json *') }; Platform = '-' }
            @{ Case = 'the probe is incomplete'; Setup = { $world.Probes['Root0'] = @{ Phase = 'Bootstrap'; RuntimeIdentifier = 'linux-x64' } }; Platform = 'linux-x64' }
            @{ Case = 'the probe has no identifier'; Setup = { $world.Probes['Root0'] = @{ Phase = 'Bootstrap' } }; Platform = '-' }
        ) {
            . $Setup
            Invoke-DiagnosisWorker
            @($diagnosed.Observations.Outcome) | Should -BeExactly @('Success', 'Failed', 'Success')
            $summary = Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))
            @($summary.State.Runs.State) | Should -BeExactly @('Success', 'Failed', 'Success')
            $summary.State.Runs[1].Platform | Should -BeExactly $Platform
            $summary.State.State | Should -BeExactly 'Success'
        }

        It 'keeps the last observed platform in the run state' {
            $world.Probes['Root1'].RuntimeIdentifier = 'linux-musl-x64'
            Invoke-DiagnosisWorker
            (Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))).State.Platform | Should -BeExactly 'linux-musl-x64'
        }

        It 'crashes without a container when <Case>' -ForEach @(
            @{ Case = 'the image is unavailable'; Setup = { $world.Fail = @('image inspect --format {{.Id}} *') }; Expected = 'DiagnosticImageUnavailable'; Inspections = 1 }
            @{ Case = 'the architecture is unavailable'; Setup = { $world.Fail = @('image inspect --format {{.Architecture}} *') }; Expected = 'DiagnosticImageUnavailable'; Inspections = 2 }
            @{ Case = 'the identity is not a digest'; Setup = { $world.Id = 'A' * 64 }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 1 }
            @{ Case = 'the identity has a second line'; Setup = { $world.Id = "$('a' * 64)`nextra" }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 1 }
            @{ Case = 'the image is not Linux'; Setup = { $world.Os = 'windows' }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 3 }
            @{ Case = 'the OS spans two lines'; Setup = { $world.OsLines = @('li', 'nux') }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 3 }
            @{ Case = 'the OS is repeated on two lines'; Setup = { $world.OsLines = @('linux', 'linux') }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 3 }
            @{ Case = 'the OS is spelled in another case'; Setup = { $world.Os = 'Linux' }; Expected = 'DiagnosticImageIdentityInvalid'; Inspections = 3 }
            @{ Case = 'the container cannot be created'; Setup = { $world.Fail = @('create *') }; Expected = 'DiagnosticContainerCreateFailed'; Inspections = 3 }
        ) {
            . $Setup
            Get-DiagnosisFailure { Invoke-DiagnosisWorker } | Should -BeExactly "RuntimeDiagnosisWorkerFailed: Crash; $run"
            @($podman | Where-Object { $_.Arguments[0] -ceq 'image' }).Count | Should -Be $Inspections
            @($podman | Where-Object { $_.Arguments[0] -ceq 'rm' }).Count | Should -Be 0
            $summary = Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))
            $summary.State.State | Should -BeExactly 'Crash'
            $summary.State.Error | Should -BeExactly $Expected
            $summary.State.Cleanup | Should -BeExactly 'NotCreated'
            $summary.Diagnosis | Should -BeNullOrEmpty
            (Read-DiagnosisJson ([IO.Path]::Combine($run, 'status.json'))).State | Should -BeExactly 'Crash'
            Test-Path -LiteralPath ([IO.Path]::Combine($run, 'commands.json')) | Should -BeTrue
        }

        It 'removes the owned container after <Case>' -ForEach @(
            @{ Case = 'a staging failure'; Fail = 'cp *:/diagnostic'; Expected = 'DiagnosticStagingFailed' }
            @{ Case = 'a start failure'; Fail = 'start *'; Expected = 'DiagnosticContainerStartFailed' }
        ) {
            $world.Fail = @($Fail)
            Get-DiagnosisFailure { Invoke-DiagnosisWorker } | Should -BeExactly "RuntimeDiagnosisWorkerFailed: Crash; $run"
            $podman[-1].Arguments[0..1] | Should -BeExactly @('rm', '--force')
            $summary = Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))
            $summary.State.Error | Should -BeExactly $Expected
            $summary.State.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
            @($podman | Where-Object { $_.Arguments[0] -ceq 'exec' }).Count | Should -Be 0
        }

        It 'fails a completed diagnosis whose cleanup <Case>' -ForEach @(
            @{ Case = 'is not confirmed'; Setup = { $world.Fail = @('rm *') }; Error = 'Owned diagnostic container cleanup failed' }
            @{ Case = 'throws'; Setup = { $world.Throw = @('rm *') }; Error = 'PodmanThrew: rm --force *' }
        ) {
            . $Setup
            Get-DiagnosisFailure { Invoke-DiagnosisWorker } | Should -BeExactly "RuntimeDiagnosisWorkerFailed: Failed; $run"
            $summary = Read-DiagnosisJson ([IO.Path]::Combine($run, 'summary.json'))
            $summary.State.State | Should -BeExactly 'Failed'
            $summary.State.Cleanup | Should -BeExactly 'Unconfirmed'
            $summary.State.Error | Should -BeLike $Error
            $summary.Diagnosis.Decision | Should -BeExactly 'NativeResourceSelected'
        }
    }
}
