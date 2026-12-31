#requires -Version 7.7
Set-StrictMode -Version Latest
# Real child processes through the engine-independent CI process helper: decoded streams, exit codes, UTF-8 stdin
# without a byte-order mark, stdin kept out of the result, and the deadline.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name Ci.Process
    $script:pwsh=[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
}

Describe 'Invoke-CiProcess with real child processes' {
    It 'decodes UTF-8 stdout and stderr separately and reports a failing exit code' {
        $state=@{stdout='';stderr=''}
        $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command','[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); [Console]::Out.Write("sortie-é"); [Console]::Error.Write("diagnostic-λ"); exit 7') -State $state -OnOutput {param($e,$s)$s[$e.Stream]+=$e.Text}
        $result.Outcome|Should -BeExactly 'Failed'
        $result.ExitCode|Should -Be 7
        $state.stdout|Should -BeExactly 'sortie-é'
        $state.stderr|Should -BeExactly 'diagnostic-λ'
    }

    It 'feeds stdin to the child without exposing it in the result' {
        $state=@{Text=''}
        $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command','$value=[Console]::In.ReadToEndAsync().GetAwaiter().GetResult(); [Console]::Out.Write($value)') -InputText 'ci-stdin-sentinel' -State $state -OnOutput {param($e,$s)$s.Text+=$e.Text}
        $result.Outcome|Should -BeExactly 'Success'
        $state.Text|Should -BeExactly 'ci-stdin-sentinel'
        ($result|ConvertTo-Json -Compress)|Should -Not -BeLike '*ci-stdin-sentinel*'
    }

    It 'writes stdin as UTF-8 bytes without a byte-order mark' {
        $raw=@{Hex=''}
        $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command','$memory=[IO.MemoryStream]::new(); [void][Console]::OpenStandardInput().CopyToAsync($memory).GetAwaiter().GetResult(); [Console]::Out.Write([Convert]::ToHexString($memory.ToArray())); $memory.Dispose()') -InputText 'é' -State $raw -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){$s.Hex+=$e.Text}}
        $result.Outcome|Should -BeExactly 'Success'
        $raw.Hex|Should -BeExactly 'C3A9'
    }

    It 'returns the exit code of a child that ended while a process it left running holds its output open' {
        $state=@{Lines=[Collections.Generic.List[string]]::new()}
        # The survivor inherits both streams, as a process that a mutant leaves running inherits those of Stryker.
        $command='$start=[Diagnostics.ProcessStartInfo]::new([Environment]::ProcessPath); $start.UseShellExecute=$false; foreach($a in "-NoProfile","-Command","Start-Sleep 90"){$start.ArgumentList.Add($a)}; [Console]::Out.WriteLine([Diagnostics.Process]::Start($start).Id); [Console]::Out.Write("unterminated"); exit 7'
        $clock=[Diagnostics.Stopwatch]::StartNew()
        try{
            $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command',$command) -TimeoutSeconds 60 -State $state -OnOutput {param($e,$s)$s.Lines.Add($e.Text)} -WarningVariable warnings 3>$null
            $clock.Stop()
            $survivor=[int]$state.Lines[0]
            $result.Outcome|Should -BeExactly 'Failed'
            $result.ExitCode|Should -Be 7
            $state.Lines[1]|Should -BeExactly 'unterminated'
            $clock.Elapsed.TotalSeconds|Should -BeLessThan 45
            @($warnings)|Should -HaveCount 1
            [string]$warnings[0]|Should -BeLike ('CiProcessOutputHeld: *'+$survivor+' *')
            # The survivor is reported, never stopped: it no longer belongs to the tree of an owned process.
            Get-Process -Id $survivor -ErrorAction Ignore|Should -Not -BeNullOrEmpty
        }finally{
            if($state.Lines.Count){Stop-Process -Id ([int]$state.Lines[0]) -Force -Confirm:$false -ErrorAction Ignore}
        }
    }

    It 'stops a child that outlives its deadline' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command','[Threading.Tasks.Task]::Delay(30000).GetAwaiter().GetResult()') -TimeoutSeconds 1 -OnOutput {param($e,$s)}
        $result.Outcome|Should -BeExactly 'Timeout'
        $clock.Elapsed.TotalSeconds|Should -BeLessThan 25
    }
}
