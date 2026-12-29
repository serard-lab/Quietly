#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'ScriptsTestRunnerFixture.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestEngine'
    $script:workersPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($runnerModule.Path), 'ScriptsTestWorkers.psm1')
    $script:symbols = Get-QuietTestRunnerSymbols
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
        Mock Test-QuietBuildManifest -ModuleName 'ScriptsTestEngine' { $script:checked.Add($WorkspaceRoot + '|' + $Output); [pscustomobject]@{} }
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
        Mock Test-QuietBuildManifest -ModuleName 'ScriptsTestEngine' { if ($Output.EndsWith('/lib/other')) { throw 'BuildManifestStale: lib/other' } }
        $engine = Resolve-QuietScriptsTestEngine -WorkspaceRoot $workspace.Root
        $engine.Manifest | Should -BeNullOrEmpty
        $engine.Reason | Should -BeExactly 'BuildManifestStale: lib/other'
    }

    It 'runs without the engine when the checkout has no Core manifest' {
        $workspace = New-EngineWorkspace 'missing' -NoManifest
        Mock Test-QuietBuildManifest -ModuleName 'ScriptsTestEngine' { throw 'not reached' }
        $engine = Resolve-QuietScriptsTestEngine -WorkspaceRoot $workspace.Root
        $engine.Manifest | Should -BeNullOrEmpty
        $engine.Reason | Should -BeExactly 'CoreManifestMissing'
        Should -Invoke Test-QuietBuildManifest -ModuleName 'ScriptsTestEngine' -Times 0 -Exactly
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
            '    param([string]$Mode, [switch]$AsObject, [string]$Context, [string]$WorkingDirectory, [int]$TimeoutSeconds, [string]$RecordDelimiter, [int]$MaxRecordBytes, $Data, [scriptblock]$OnOutput, [scriptblock]$OnComplete, [string]$FilePath, [string[]]$ArgumentList)'
            '    [AppDomain]::CurrentDomain.SetData(''QuietLauncherCall'', [pscustomobject]@{ Mode = $Mode; AsObject = [bool]$AsObject; Context = $Context; WorkingDirectory = $WorkingDirectory; TimeoutSeconds = $TimeoutSeconds; RecordDelimiter = $RecordDelimiter; MaxRecordBytes = $MaxRecordBytes; FilePath = $FilePath; ArgumentList = $ArgumentList })'
            '    $runtime = [pscustomobject]@{ Data = $Data }'
            '    foreach ($record in [AppDomain]::CurrentDomain.GetData(''QuietLauncherRecords'')) { & $OnOutput ([pscustomobject]$record) $runtime }'
            '    [pscustomobject]@{ Outcome = [AppDomain]::CurrentDomain.GetData(''QuietLauncherOutcome''); Data = (& $OnComplete $runtime) }'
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
        $call.RecordDelimiter, $call.MaxRecordBytes | Should -BeExactly @('LF', 1048576)
        $expected = & $script:runnerModule { param($module, $request) Get-QuietScriptsWorkerCommand -ModulePath $module -WorkerFunction 'Invoke-QuietScriptsTestWorker' -RequestPath $request } $script:workersPath $result.RequestPath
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
        Get-QuietTestRunnerRequestError -Module $runnerModule -Root $TestDrive -Worker 'Invoke-QuietScriptsTestQuietLauncher' | Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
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
