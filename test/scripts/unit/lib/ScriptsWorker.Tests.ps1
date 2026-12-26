#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'ScriptsWorker'
    # The doubles keep the replaced functions in the module scope; strict mode refuses to read that variable before it is set.
    & $script:module {$script:originals=@{}}
    # The mutation worker loads its own ScriptsWorker, so doubles replace adapters inside the imported module itself.
    $script:replace={param([string]$Name,[scriptblock]$Body) & $script:module {param($Name,$Body) if(!$script:originals){$script:originals=@{}}; if(!$script:originals.ContainsKey($Name)){$script:originals[$Name]=(Get-Item -LiteralPath ('Function:'+$Name)).ScriptBlock}; Set-Item -LiteralPath ('Function:script:'+$Name) -Value $Body} $Name $Body}
    # Starts only a worker (-EncodedCommand) and records anything else, the monitor included. Keying on the worker rather
    # than on the monitor means that a mutant that opens the monitor of a headless run, or breaks the monitor options,
    # never starts a real window that outlives the test and holds its files.
    $script:started=[Collections.Generic.List[hashtable]]::new()
    $script:safeStart={param([hashtable]$Options) if ($Options.ArgumentList -ccontains '-EncodedCommand') { return Start-Process @Options } $script:started.Add($Options)}
    $script:restore={& $script:module {if($script:originals){foreach($entry in @($script:originals.GetEnumerator())){Set-Item -LiteralPath ('Function:script:'+$entry.Key) -Value $entry.Value}; $script:originals=@{}}}}
    # A worker module in the test drive, so the real hidden pwsh worker runs a known function; the quote checks path escaping.
    $script:workerModule=New-QuietTestFile ([IO.Path]::Combine($TestDrive,"worker's lib",'Fake.Worker.psm1')) @'
function Invoke-FakeWorker {
    param([string]$RequestPath)
    $request=Get-Content -LiteralPath $RequestPath -Raw|ConvertFrom-Json
    if($request.Mode -eq 'sleep'){Start-Sleep -Seconds 120}
    if($request.Mode -eq 'crash'){exit 3}
    [Console]::Out.WriteLine('é worker output')
    Set-Content -LiteralPath ([IO.Path]::Combine($request.Run,'summary.json')) -Encoding utf8 -Value '{"State":{"State":"Success","Passed":2,"Failed":0}}'
}
Export-ModuleMember -Function Invoke-FakeWorker
'@
    $script:newRun={
        param([string]$Mode)
        $run=[IO.Path]::Combine($TestDrive,"run '$Mode' "+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        $request=[IO.Path]::Combine($run,'request.json')
        @{Mode=$Mode;Run=$run}|ConvertTo-Json|Set-Content -LiteralPath $request -Encoding utf8
        [pscustomobject]@{Run=$run;Request=$request}
    }
}

Describe 'Launch options' {
    AfterEach { & $restore }

    It 'runs workers and monitors with the pwsh of this installation: <Case>' -ForEach @(
        @{ Case = 'Windows'; Windows = $true; Name = 'pwsh.exe' }
        @{ Case = 'another platform'; Windows = $false; Name = 'pwsh' }
    ) {
        & $replace 'Test-QuietScriptsWindowsHost' ([scriptblock]::Create('$' + $Windows.ToString().ToLowerInvariant()))
        & $module { Get-QuietScriptsRunnerPath } | Should -BeExactly ([IO.Path]::Combine($PSHOME, $Name))
    }

    It 'starts a worker without profile or prompts, in UTF-8, logging to two files, hidden only on Windows: <Case>' -ForEach @(
        @{ Case = 'Windows'; Windows = $true }
        @{ Case = 'another platform'; Windows = $false }
    ) {
        & $replace 'Test-QuietScriptsWindowsHost' ([scriptblock]::Create('$' + $Windows.ToString().ToLowerInvariant()))
        $options = & $module { New-QuietScriptsWorkerStartOptions -ModulePath "C:\it's\lib.psm1" -WorkerFunction 'Invoke-Fake' -RequestPath "C:\run's\request.json" -StandardOutput 'out.log' -StandardError 'err.log' }
        @($options.Keys | Sort-Object) | Should -Be @(@('ArgumentList', 'FilePath', 'PassThru', 'RedirectStandardError', 'RedirectStandardOutput') + @(if ($Windows) { 'WindowStyle' }) | Sort-Object)
        $options.FilePath | Should -BeExactly (& $module { Get-QuietScriptsRunnerPath })
        $options.ArgumentList[0..4] | Should -Be @('-NoProfile', '-NonInteractive', '-OutputFormat', 'Text', '-EncodedCommand')
        $options.ArgumentList.Count | Should -Be 6
        [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($options.ArgumentList[5])) | Should -BeExactly "[Console]::OutputEncoding=[Text.UTF8Encoding]::new(`$false); `$OutputEncoding=[Console]::OutputEncoding; Import-Module 'C:\it''s\lib.psm1' -DisableNameChecking -ErrorAction Stop; Invoke-Fake -RequestPath 'C:\run''s\request.json'"
        $options.PassThru | Should -BeTrue
        $options.RedirectStandardOutput, $options.RedirectStandardError | Should -Be @('out.log', 'err.log')
        if ($Windows) { $options.WindowStyle | Should -BeExactly 'Hidden' }
    }

    It 'opens the visible monitor on the run directory without profile' {
        $run = [IO.Path]::Combine($TestDrive, 'run one')
        $options = & $module { param($run) New-QuietScriptsMonitorStartOptions -RunDirectory $run } $run
        $monitorPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($module.Path)), 'Watch-Tests.ps1')
        $options.FilePath | Should -BeExactly (& $module { Get-QuietScriptsRunnerPath })
        $options.WindowStyle | Should -BeExactly 'Normal'
        $options.ArgumentList | Should -Be @('-NoProfile', '-File', ('"' + $monitorPath + '"'), '-RunDirectory', ('"' + $run + '"'))
        $options.RedirectStandardError | Should -BeExactly ([IO.Path]::Combine($run, 'monitor.stderr.log'))
        $options.PassThru | Should -BeTrue
    }

    It 'opens the monitor only without -Headless: <Case>' -ForEach @(
        @{ Case = 'interactive'; Headless = $false; Monitors = 1 }
        @{ Case = 'headless'; Headless = $true; Monitors = 0 }
    ) {
        $fixture = & $script:newRun 'success'
        $script:started.Clear()
        & $replace 'Start-QuietScriptsProcess' $safeStart
        $summary = Invoke-QuietScriptsSupervisedWorker -ModulePath $script:workerModule -WorkerFunction 'Invoke-FakeWorker' -RequestPath $fixture.Request -RunDirectory $fixture.Run -WorkspaceRoot $TestDrive -Headless:$Headless -TimeoutSeconds 120
        $summary.State.State | Should -BeExactly 'Success'
        $started.Count | Should -Be $Monitors
        if ($Monitors) { ($started[0].ArgumentList -join ' ') | Should -BeExactly ((& $module { param($run) New-QuietScriptsMonitorStartOptions -RunDirectory $run } $fixture.Run).ArgumentList -join ' ') }
    }
}

Describe 'Invoke-QuietScriptsSupervisedWorker' {
    BeforeEach { $script:started.Clear(); & $replace 'Start-QuietScriptsProcess' $safeStart }
    AfterEach { & $restore; $script:started.Count | Should -Be 0 -Because 'a headless run opens no monitor' }
    It 'runs the worker function in a hidden UTF-8 pwsh and returns its saved summary' {
        $fixture=& $script:newRun 'success'
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath $script:workerModule -WorkerFunction 'Invoke-FakeWorker' -RequestPath $fixture.Request -RunDirectory $fixture.Run -WorkspaceRoot $TestDrive -Headless -TimeoutSeconds 120
        $summary.State.State|Should -BeExactly 'Success'
        $summary.State.Passed|Should -Be 2
        [IO.File]::ReadAllText([IO.Path]::Combine($fixture.Run,'worker.stdout.log'),[Text.UTF8Encoding]::new($false,$true))|Should -Match 'é worker output'
        Test-Path -LiteralPath ([IO.Path]::Combine($fixture.Run,'monitor.stderr.log'))|Should -BeFalse -Because 'a headless run opens no monitor'
    }

    It 'records a crash when the worker exits without a summary' {
        $fixture=& $script:newRun 'crash'
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath $script:workerModule -WorkerFunction 'Invoke-FakeWorker' -RequestPath $fixture.Request -RunDirectory $fixture.Run -WorkspaceRoot $TestDrive -Headless -TimeoutSeconds 120
        $summary.State.State|Should -BeExactly 'Crash'
    }

    It 'terminates a worker past its deadline' {
        $fixture=& $script:newRun 'sleep'
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath $script:workerModule -WorkerFunction 'Invoke-FakeWorker' -RequestPath $fixture.Request -RunDirectory $fixture.Run -WorkspaceRoot $TestDrive -Headless -TimeoutSeconds 3
        $summary.State.State|Should -BeExactly 'Timeout'
    }

    It 'rejects a worker function name that could inject code: <Name>' -ForEach @(@{Name='Invoke-Fake;Remove-Item x'},@{Name='1Invoke'},@{Name='Invoke Fake'}) {
        $fixture=& $script:newRun 'success'
        {Invoke-QuietScriptsSupervisedWorker -ModulePath $script:workerModule -WorkerFunction $Name -RequestPath $fixture.Request -RunDirectory $fixture.Run -WorkspaceRoot $TestDrive -Headless -TimeoutSeconds 5}|Should -Throw
    }
}

Describe 'Start-QuietScriptsWorkerProcess' {
    BeforeEach { $script:started.Clear(); & $replace 'Start-QuietScriptsProcess' $safeStart }
    AfterEach { & $restore; $script:started.Count | Should -Be 0 -Because 'only the worker starts' }
    It 'starts the worker function in a hidden pwsh that writes UTF-8 to the two given logs' {
        $paths=& $script:newRun 'start'
        $output=[IO.Path]::Combine($paths.Run,'out.log');$errors=[IO.Path]::Combine($paths.Run,'err.log')
        $process=Start-QuietScriptsWorkerProcess -ModulePath $script:workerModule -WorkerFunction 'Invoke-FakeWorker' -RequestPath $paths.Request -StandardOutput $output -StandardError $errors
        try{$process.WaitForExit(60000)|Should -BeTrue}finally{$process.Dispose()}
        [IO.File]::ReadAllText($output,[Text.UTF8Encoding]::new($false,$true))|Should -Match 'é worker output'
        [IO.File]::Exists($errors)|Should -BeTrue
        (Get-Content -LiteralPath ([IO.Path]::Combine($paths.Run,'summary.json')) -Raw|ConvertFrom-Json).State.Passed|Should -Be 2
    }

    It 'rejects a worker function name that could inject code' {
        {Start-QuietScriptsWorkerProcess -ModulePath $script:workerModule -WorkerFunction 'Invoke-Fake;exit' -RequestPath 'r' -StandardOutput 'o' -StandardError 'e'}|Should -Throw
    }
}

Describe 'Start-QuietScriptsProcess' {
    It 'starts the process its options describe and returns it' {
        $options=@{FilePath=(& $script:module {Get-QuietScriptsRunnerPath});ArgumentList=@('-NoProfile','-NonInteractive','-Command','exit 7');PassThru=$true;NoNewWindow=$true}
        $process=& $script:module {param($Options) Start-QuietScriptsProcess -Options $Options} $options
        try{
            $process|Should -BeOfType [Diagnostics.Process]
            $process.WaitForExit(60000)|Should -BeTrue
            $process.ExitCode|Should -Be 7
        }finally{$process.Dispose()}
    }
}

Describe 'Remove-QuietScriptsTemporaryDirectory' {
    It 'deletes a tree holding read-only files and ignores a missing directory' {
        $root = [IO.Path]::Combine($TestDrive, 'tree')
        $nested = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'a', 'b', 'object')) -Text 'x'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'plain.txt')) -Text 'y'
        [IO.File]::SetAttributes($nested, [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden)
        Remove-QuietScriptsTemporaryDirectory -Path $root
        [IO.Directory]::Exists($root) | Should -Be $false
        { Remove-QuietScriptsTemporaryDirectory -Path $root } | Should -Not -Throw
    }
}

Describe 'Get-QuietScriptsWorkerCommand' {
    It 'starts the runner without profile or prompts, as plain text, with one encoded command' {
        $command = Get-QuietScriptsWorkerCommand -ModulePath 'C:/lib/W.psm1' -WorkerFunction 'Invoke-FixtureWorker' -RequestPath 'C:/run/request.json'
        $command.FilePath | Should -BeExactly (& $script:module { Get-QuietScriptsRunnerPath })
        $command.ArgumentList.Count | Should -Be 6
        ($command.ArgumentList[0..4] -join ' ') | Should -BeExactly '-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand'
        [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($command.ArgumentList[5])) | Should -BeExactly ("[Console]::OutputEncoding=[Text.UTF8Encoding]::new(`$false); `$OutputEncoding=[Console]::OutputEncoding; Import-Module 'C:/lib/W.psm1' -DisableNameChecking -ErrorAction Stop; Invoke-FixtureWorker -RequestPath 'C:/run/request.json'")
    }

    It 'doubles the quotes of both paths, so the worker receives them unchanged' {
        $command = Get-QuietScriptsWorkerCommand -ModulePath "C:/it's/W.psm1" -WorkerFunction 'Invoke-FixtureWorker' -RequestPath "C:/run/o'clock.json"
        [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($command.ArgumentList[5])) | Should -BeLike "*Import-Module 'C:/it''s/W.psm1' -DisableNameChecking*Invoke-FixtureWorker -RequestPath 'C:/run/o''clock.json'"
    }

    It 'runs the worker function of the module with the request path, writing UTF-8' {
        $directory = [IO.Path]::Combine($TestDrive, "worker's command")
        [void][IO.Directory]::CreateDirectory($directory)
        $module = [IO.Path]::Combine($directory, 'Fixture.psm1')
        [IO.File]::WriteAllText($module, "function Invoke-FixtureWorker { param([string]`$RequestPath) 'request=' + `$RequestPath + ' encoding=' + [Console]::OutputEncoding.WebName + ' text=' + [char]0x2713 }`n")
        $request = [IO.Path]::Combine($directory, "o'clock.json")
        $command = Get-QuietScriptsWorkerCommand -ModulePath $module -WorkerFunction 'Invoke-FixtureWorker' -RequestPath $request
        $previous = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
            $output = @(& $command.FilePath @($command.ArgumentList))
        } finally { [Console]::OutputEncoding = $previous }
        $LASTEXITCODE | Should -Be 0
        $output | Should -Be @('request=' + $request + ' encoding=utf-8 text=' + [char]0x2713)
    }

    It 'refuses the worker function name <Name>' -ForEach @(@{Name = 'Invoke-X; Remove-Item'}, @{Name = '1Invoke'}, @{Name = "Invoke-X'"}) {
        { Get-QuietScriptsWorkerCommand -ModulePath 'm.psm1' -WorkerFunction $Name -RequestPath 'r.json' } | Should -Throw
    }
}