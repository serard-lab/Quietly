#requires -Version 7.7
# Real child processes through the engine-independent CI process helper: decoded streams, exit codes, UTF-8 stdin
# without a byte-order mark, stdin kept out of the result, and the deadline.
Set-StrictMode -Version Latest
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

    It 'stops a child that outlives its deadline' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        $result=Invoke-CiProcess -FilePath $script:pwsh -ArgumentList @('-NoProfile','-Command','[Threading.Tasks.Task]::Delay(30000).GetAwaiter().GetResult()') -TimeoutSeconds 1 -OnOutput {param($e,$s)}
        $result.Outcome|Should -BeExactly 'Timeout'
        $clock.Elapsed.TotalSeconds|Should -BeLessThan 25
    }
}
