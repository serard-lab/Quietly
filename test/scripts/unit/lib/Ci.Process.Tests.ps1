#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $ciProcessModule=Import-QuietTestLibrary -Name Ci.Process
}

Describe 'ConvertTo-CiArgument' {
    It 'quotes empty and ordinary values without changing their content' {
        ConvertTo-CiArgument -Value '' | Should -BeExactly '""'
        ConvertTo-CiArgument -Value 'plain' | Should -BeExactly '"plain"'
    }

    It 'quotes whitespace and escapes embedded quotes' {
        ConvertTo-CiArgument -Value 'two words' | Should -BeExactly '"two words"'
        ConvertTo-CiArgument -Value 'a"b' | Should -BeExactly '"a\"b"'
    }

    It 'doubles backslashes before quotes and at the closing boundary' {
        ConvertTo-CiArgument -Value 'a\"b' | Should -BeExactly '"a\\\"b"'
        ConvertTo-CiArgument -Value 'folder\' | Should -BeExactly '"folder\\"'
    }

    It 'preserves backslashes that do not precede a quote' {
        ConvertTo-CiArgument -Value 'a\b\c' | Should -BeExactly '"a\b\c"'
    }
}

Describe 'Initialize-CiConsoleEncoding' {
    It 'honours each user profile unless the host explicitly disables it' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'sample-profile.ps1')) ''
        $missing=[IO.Path]::Combine($TestDrive,'missing-profile.ps1')
        $test={param($Info,[string[]]$Arguments)
            & $ciProcessModule {param($Data,$Line) Test-CiConsoleEncodingRequired -ProfileInfo $Data -CommandLine $Line} $Info $Arguments
        }
        & $test $null @('pwsh')|Should -BeTrue
        & $test @{CurrentUserAllHosts=$missing;CurrentUserCurrentHost=$missing} @('pwsh')|Should -BeTrue
        foreach($key in 'CurrentUserAllHosts','CurrentUserCurrentHost'){
            $info=@{CurrentUserAllHosts=$missing;CurrentUserCurrentHost=$missing}
            $info[$key]=$path
            & $test $info @('pwsh','-File','file.ps1')|Should -BeFalse
            & $test $info @('pwsh','-NoProfile')|Should -BeTrue
            & $test $info @('pwsh','-nop')|Should -BeTrue
        }
    }

    It 'switches a profile-less session from another code page to UTF-8 without BOM' {
        $modulePath=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib','Ci.Process.psm1').Replace("'","''")
        $command="[Console]::OutputEncoding=[Text.Encoding]::ASCII; Import-Module '$modulePath' -DisableNameChecking -ErrorAction Stop; Initialize-CiConsoleEncoding; [Console]::OutputEncoding.WebName; [Console]::OutputEncoding.GetPreamble().Length"
        $output=@(& ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command $command)
        $LASTEXITCODE | Should -Be 0
        $output | Should -Be @('utf-8','0')
    }

    It 'leaves the code page of a session whose profile applies' {
        $modulePath=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib','Ci.Process.psm1').Replace("'","''")
        # The child runs without its profile; the module is told that one applies, as in a normal interactive session.
        $command="[Console]::OutputEncoding=[Text.Encoding]::ASCII; Import-Module '$modulePath' -DisableNameChecking -ErrorAction Stop; & (Get-Module Ci.Process) { function script:Test-CiConsoleEncodingRequired { `$false } }; Initialize-CiConsoleEncoding; [Console]::OutputEncoding.WebName"
        $output=@(& ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command $command)
        $LASTEXITCODE | Should -Be 0
        $output | Should -Be @('us-ascii')
    }
}

Describe 'Start-CiProcess' {
    It 'does not start a process when ShouldProcess declines the operation' {
        $application=[Environment]::ProcessPath
        Mock -ModuleName $ciProcessModule.Name Start-CiProcessInstance { throw 'ShouldProcessWasBypassed' }
        $transcript=[IO.Path]::Combine($TestDrive,'ci-launch-preview.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=Start-CiProcess -FilePath $application -WhatIf}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)|Should -BeLike '*Start owned process with inherited output streams*'
        Should -Invoke Start-CiProcessInstance -Exactly -Times 0 -ModuleName $ciProcessModule.Name
    }

    It 'keeps the first application found and retains empty arguments without shell parsing' {
        $doubles=@{'Get-Command'={ [pscustomobject]@{Source='first'};[pscustomobject]@{Source='second'} }}
        $start=Use-QuietTestFunctionDouble -Module $ciProcessModule -Doubles $doubles -Action {
            & $ciProcessModule { New-CiProcessStartInfo -FilePath tool -ArgumentList @('','a b','a"b') -WorkingDirectory 'directory' }
        }
        $start.FileName|Should -BeExactly 'first'
        $start.ArgumentList|Should -BeExactly @('','a b','a"b')
        $start.WorkingDirectory|Should -BeExactly 'directory'
        $start.UseShellExecute|Should -BeFalse
        $start.CreateNoWindow|Should -BeTrue
    }

    It 'starts the requested application with its exact argument vector' {
        $application=[Environment]::ProcessPath
        $process=Start-CiProcess -FilePath $application -ArgumentList @('-NoProfile','-Command','exit 23') -WorkingDirectory $TestDrive
        try {
            $process | Should -BeOfType ([Diagnostics.Process])
            $process.StartInfo.FileName | Should -BeExactly $application
            $process.StartInfo.UseShellExecute | Should -BeFalse
            $process.StartInfo.CreateNoWindow | Should -BeTrue
            $process.StartInfo.ArgumentList.Count | Should -Be 3
            $process.StartInfo.ArgumentList[2] | Should -BeExactly 'exit 23'
            $process.WaitForExit(10000) | Should -BeTrue
            $process.ExitCode | Should -Be 23
        } finally {
            $process.Dispose()
        }
    }

    It 'throws the stable start failure and disposes the owned process when Start returns false' {
        $script:ciProcessDisposed = $false
        Mock -ModuleName $ciProcessModule.Name Start-CiProcessInstance { $false }
        Mock -ModuleName $ciProcessModule.Name Invoke-DisposeCiProcessInstance { $script:ciProcessDisposed = $true }
        { Start-CiProcess -FilePath ([Environment]::ProcessPath) } |
            Should -Throw -ExpectedMessage 'CiProcessStartFailed'
        $script:ciProcessDisposed | Should -BeTrue
    }

    It 'disposes the owned process and rethrows the original start exception' {
        $script:ciProcessDisposed = $false
        $failure = [InvalidOperationException]::new('synthetic process start failure')
        Mock -ModuleName $ciProcessModule.Name Start-CiProcessInstance { throw $failure }
        Mock -ModuleName $ciProcessModule.Name Invoke-DisposeCiProcessInstance { $script:ciProcessDisposed = $true }
        { Start-CiProcess -FilePath ([Environment]::ProcessPath) } |
            Should -Throw -ExpectedMessage 'synthetic process start failure'
        $script:ciProcessDisposed | Should -BeTrue
    }

    It 'rejects a path that does not resolve to an application' {
        { Start-CiProcess -FilePath ([IO.Path]::Combine($TestDrive,'missing-executable')) } |
            Should -Throw
    }
}

Describe 'Stop-CiProcessTree' {
    It 'requests termination of the owned tree' {
        $child=[Diagnostics.Process]::new()
        try{
            $child|Add-Member -NotePropertyName EntireTree -NotePropertyValue $null
            $child|Add-Member -MemberType ScriptMethod -Name Kill -Force -Value {param([bool]$Tree) $this.EntireTree=$Tree}
            & $ciProcessModule {param($Child) Stop-CiProcessTree -Process $Child} $child
            $child.EntireTree|Should -BeTrue
        }finally{$child.Dispose()}
    }

    It 'reports a process it cannot kill only as verbose output' {
        $verbose = & $ciProcessModule { Stop-CiProcessTree -Process ([Diagnostics.Process]::new()) -Verbose 4>&1 }
        @($verbose) | Should -HaveCount 1
        "$($verbose[0])" | Should -BeLike 'Ignored cleanup or optional metadata error: *'
    }
}

Describe 'Invoke-DisposeCiProcessInstance' {
    It 'disposes the process object' {
        $process = [Diagnostics.Process]::new()
        $disposed = [Diagnostics.Process].GetField('_disposed', [Reflection.BindingFlags]'NonPublic,Instance')
        $disposed.GetValue($process) | Should -BeFalse
        & $ciProcessModule { param($Value) Invoke-DisposeCiProcessInstance -Process $Value } $process
        $disposed.GetValue($process) | Should -BeTrue
    }
}

Describe 'Get-CiProcessSurvivor' {
    BeforeAll {
        $script:moment=[datetime]::new(2026,1,2,3,4,5)
        $script:newListed={param($Name,$Id,$Start,$ParentId) [pscustomobject]@{ProcessName=$Name;Id=$Id;StartTime=$Start;Parent=$(if($ParentId){[pscustomobject]@{Id=$ParentId}})}}
        $script:survivors={
            param([object[]]$Listed)
            $script:listed=$Listed
            Use-QuietTestFunctionDouble -Module $ciProcessModule -Doubles @{'Get-Process'={ $script:listed }} -Action {
                & $ciProcessModule {param($Moment) Get-CiProcessSurvivor -Since $Moment} $script:moment
            }
        }
    }

    It 'names the processes started since the moment, that moment included, and leaves out older ones' {
        $listed=@((& $newListed old 1 $moment.AddSeconds(-1) 9),(& $newListed same 2 $moment 8),(& $newListed orphan 3 $moment.AddSeconds(1) $null))
        & $survivors $listed|Should -BeExactly 'same 2 (parent 8), orphan 3 (parent )'
    }

    It 'leaves out a process whose start time cannot be read' {
        $hidden=[pscustomobject]@{ProcessName='hidden';Id=4;Parent=$null}
        $hidden|Add-Member -MemberType ScriptProperty -Name StartTime -Value {throw 'Access is denied'}
        & $survivors @($hidden,(& $newListed seen 5 $moment 6))|Should -BeExactly 'seen 5 (parent 6)'
    }

    It 'says that it found none' {
        & $survivors @(& $newListed old 1 $moment.AddSeconds(-1) 9)|Should -BeExactly 'none found'
    }

    It 'names twenty processes at most' {
        $listed=@(1..21|ForEach-Object {& $newListed p $_ $moment 1})
        ((& $survivors $listed) -split ', ')|Should -HaveCount 20
    }
}

Describe 'Owned CI process streams' {
    BeforeEach {
        $script:child=[pscustomobject]@{
            StartInfo=$null
            StandardInput=[IO.StringWriter]::new()
            StandardOutput=[IO.StringReader]::new('')
            StandardError=[IO.StringReader]::new('')
            ExitCode=0
            HasExited=$true
            Stops=0
            Disposed=$false
            Started=$true
            WaitTask=[Threading.Tasks.Task]::CompletedTask
        }
        $script:child|Add-Member -MemberType ScriptMethod -Name WaitForExitAsync -Value { $this.WaitTask }
        $script:records=[Collections.Generic.List[object]]::new()
        $script:limits=$null
        $script:since=$null
        # Limits short enough to wait out in a test.
        $script:shortLimits=[pscustomobject]@{BufferChars=4096;InputTimeout=[TimeSpan]::FromSeconds(5);ExitTimeout=[TimeSpan]::FromSeconds(3);ExitPoll=[TimeSpan]::FromMilliseconds(50);DrainTimeout=[TimeSpan]::FromMilliseconds(500)}
        # A stream that returns its chunks, one per read, then stays open without any output.
        $script:newHeldStream={
            param([string[]]$Chunks=@(),[int]$DelayMs=0)
            $stream=[pscustomobject]@{Chunks=[Collections.Generic.Queue[string]]::new($Chunks);DelayMs=$DelayMs;Never=[Threading.Tasks.TaskCompletionSource[int]]::new()}
            $stream|Add-Member -MemberType ScriptMethod -Name ReadAsync -Value {
                param($Buffer,$Index,$Count)
                if(!$this.Chunks.Count){return $this.Never.Task}
                if($this.DelayMs){Start-Sleep -Milliseconds $this.DelayMs}
                $chunk=$this.Chunks.Dequeue()
                $chunk.CopyTo(0,$Buffer,$Index,$chunk.Length)
                [Threading.Tasks.Task]::FromResult([int]$chunk.Length)
            }
            $stream
        }
        $script:invokeChild={
            param([hashtable]$Extra=@{})
            $doubles=@{
                'New-CiProcessInstance'={ $script:child }
                'Start-CiProcessInstance'={ $script:child.Started }
                'Stop-CiProcessTree'={ $script:child.Stops++ }
                'Invoke-DisposeCiProcessInstance'={ $script:child.Disposed=$true }
                'Get-CiProcessSurvivor'={ param([datetime]$Since) $script:since=$Since; 'stub 42 (parent 7)' }
            }
            if($script:limits){$doubles['Get-CiProcessStreamLimits']={ $script:limits }}
            Use-QuietTestFunctionDouble -Module $ciProcessModule -Doubles $doubles -Action {
                Invoke-CiProcess -FilePath ([Environment]::ProcessPath) -OnOutput {param($Record,$State) $State.Add($Record)} -State $script:records @Extra
            }
        }
    }

    It 'uses the expected stream capacities and timeouts' {
        $limits=& $ciProcessModule {Get-CiProcessStreamLimits}
        $limits.BufferChars|Should -Be 4096
        $limits.InputTimeout.TotalSeconds|Should -Be 5
        $limits.ExitTimeout.TotalSeconds|Should -Be 3
        $limits.ExitPoll.TotalSeconds|Should -Be 1
        $limits.DrainTimeout.TotalSeconds|Should -Be 10
    }

    It 'sends exactly 16 KiB as UTF-8 without a BOM and keeps it outside the result' {
        $payload='é'*8192
        $result=& $script:invokeChild @{InputText=$payload}
        $script:child.StartInfo.RedirectStandardInput|Should -BeTrue
        $script:child.StartInfo.StandardInputEncoding.WebName|Should -BeExactly 'utf-8'
        $script:child.StartInfo.StandardInputEncoding.GetPreamble().Length|Should -Be 0
        $script:child.StandardInput.ToString()|Should -BeExactly $payload
        ($result|ConvertTo-Json)|Should -Not -BeLike '*éééé*'
        $result.Outcome|Should -BeExactly 'Success'
        $result.ExitCode|Should -Be 0
        $script:child.Stops|Should -Be 0
        $script:child.Disposed|Should -BeTrue
    }

    It 'reports a nonzero exit and forwards both final records, including a record spanning buffers' {
        $script:child.ExitCode=23
        $script:child.StandardOutput=[IO.StringReader]::new(("first"+[char]13+[char]10+[char]10+('a'*8193)))
        $script:child.StandardError=[IO.StringReader]::new('last error')
        $result=& $script:invokeChild
        $result.Outcome|Should -BeExactly 'Failed'
        $result.ExitCode|Should -Be 23
        $script:child.StartInfo.RedirectStandardInput|Should -BeFalse
        $script:child.StartInfo.StandardInputEncoding|Should -BeNullOrEmpty
        ($script:records|Where-Object Stream -CEQ stdout).Text|Should -BeExactly @('first','',('a'*8193))
        ($script:records|Where-Object Stream -CEQ stderr).Text|Should -BeExactly 'last error'
    }

    It 'accepts records exactly at the limit with and without a final newline' {
        $script:child.StandardOutput=[IO.StringReader]::new(('a'*1024)+[char]10+('b'*1024))
        $null=& $script:invokeChild @{MaxRecordChars=1024}
        $script:records.Text|Should -BeExactly @(('a'*1024),('b'*1024))
    }

    It 'keeps the trailing spaces and tabs of a record and drops only its carriage return' {
        $script:child.StandardOutput=[IO.StringReader]::new("spaced  "+[char]13+[char]10+"tabbed"+[char]9+[char]10)
        $null=& $script:invokeChild
        $script:records.Text|Should -BeExactly @("spaced  ",("tabbed"+[char]9))
    }

    It 'times out a child that keeps writing past the deadline, without stopping one that has exited' {
        # Each read takes 100 ms and returns one character, never the end of the stream before 40 reads.
        $chatty=[pscustomobject]@{Calls=0}
        $chatty|Add-Member -MemberType ScriptMethod -Name ReadAsync -Value {
            param($Buffer,$Index,$Count)
            $this.Calls++
            if($this.Calls -gt 40){return [Threading.Tasks.Task]::FromResult([int]0)}
            Start-Sleep -Milliseconds 100
            $Buffer[$Index]='x'
            [Threading.Tasks.Task]::FromResult([int]1)
        }
        $script:child.StandardOutput=$chatty
        $result=& $script:invokeChild @{TimeoutSeconds=1}
        $result.Outcome|Should -BeExactly 'Timeout'
        $chatty.Calls|Should -BeLessThan 40
        $script:child.Stops|Should -Be 0
    }

    It 'keeps the exit code <Code> of a process that exited while its output is held open' -ForEach @(
        @{Code=0;Outcome='Success'}
        @{Code=9;Outcome='Failed'}
    ) {
        $script:limits=$script:shortLimits
        $script:child.ExitCode=$Code
        $script:child.StandardOutput=& $script:newHeldStream @("whole"+[char]10+"cut")
        $before=[datetime]::Now
        $output=@(& $script:invokeChild @{TimeoutSeconds=20} 3>&1)
        $warning=@($output|Where-Object {$_ -is [Management.Automation.WarningRecord]})
        $result=$output|Where-Object {$_ -isnot [Management.Automation.WarningRecord]}
        $result.Outcome|Should -BeExactly $Outcome
        $result.ExitCode|Should -Be $Code
        $result.ElapsedMs|Should -BeGreaterThan 450
        $result.ElapsedMs|Should -BeLessThan 15000
        $script:records.Text|Should -BeExactly @('whole','cut')
        $script:records.Stream|Should -BeExactly @('stdout','stdout')
        $warning|Should -HaveCount 1
        $warning[0].Message|Should -BeExactly ('CiProcessOutputHeld: '+$script:child.StartInfo.FileName+' has exited but another process holds its output open; started since: stub 42 (parent 7)')
        $script:since|Should -BeGreaterOrEqual $before
        $script:child.Stops|Should -Be 0
        $script:child.Disposed|Should -BeTrue
    }

    It 'emits no empty record for held streams that stay silent' {
        $script:limits=$script:shortLimits
        $script:child.StandardOutput=& $script:newHeldStream
        $script:child.StandardError=& $script:newHeldStream
        $null=& $script:invokeChild @{TimeoutSeconds=20} 3>$null
        $script:records.Count|Should -Be 0
    }

    It 'reads output that keeps arriving after the exit for longer than the allowed silence' {
        $script:limits=$script:shortLimits
        $script:child.StandardOutput=& $script:newHeldStream @(1..8|ForEach-Object {"$_"+[char]10}) 100
        $null=& $script:invokeChild @{TimeoutSeconds=20} 3>$null
        $script:records.Text|Should -BeExactly @(1..8|ForEach-Object {"$_"})
    }

    It 'waits for the deadline, not for the allowed silence, while the process runs' {
        $script:limits=$script:shortLimits
        $script:child.HasExited=$false
        $script:child.StandardOutput=& $script:newHeldStream
        $output=@(& $script:invokeChild @{TimeoutSeconds=1} 3>&1)
        $warning=@($output|Where-Object {$_ -is [Management.Automation.WarningRecord]})
        $result=$output|Where-Object {$_ -isnot [Management.Automation.WarningRecord]}
        $result.Outcome|Should -BeExactly 'Timeout'
        $result.ElapsedMs|Should -BeGreaterThan 950
        $warning|Should -HaveCount 1
        $warning[0].Message|Should -BeExactly ('CiProcessTimeout: '+$script:child.StartInfo.FileName+' still runs at its deadline; started since: stub 42 (parent 7)')
    }

    It 'notices an exit that comes while the output is already silent' {
        $script:limits=$script:shortLimits
        $script:child.StandardOutput=& $script:newHeldStream
        # Runs for its first three looks, then has exited.
        $script:looks=0
        $script:child.PSObject.Properties.Remove('HasExited')
        $script:child|Add-Member -MemberType ScriptProperty -Name HasExited -Value { $script:looks++; $script:looks -gt 3 }
        $output=@(& $script:invokeChild @{TimeoutSeconds=20} 3>$null)
        $output[0].Outcome|Should -BeExactly 'Success'
        $output[0].ElapsedMs|Should -BeLessThan 15000
    }

    It 'reports a timeout when the deadline comes before the allowed silence ends' {
        $script:child.StandardOutput=& $script:newHeldStream
        $output=@(& $script:invokeChild @{TimeoutSeconds=1} 3>&1)
        $output|Should -HaveCount 1
        $output[0].Outcome|Should -BeExactly 'Timeout'
        $script:child.Stops|Should -Be 0
    }

    It 'disposes an unstarted process without attempting termination' {
        $script:child.Started=$false
        $script:child.HasExited=$false
        {& $script:invokeChild}|Should -Throw -ExpectedMessage 'CiProcessStartFailed'
        $script:child.Stops|Should -Be 0
        $script:child.Disposed|Should -BeTrue
    }

    It 'preserves a stream timeout when the child outlives the exit grace period' {
        $blocked=[pscustomobject]@{Pending=[Threading.Tasks.Task]::Delay(3000)}
        $blocked|Add-Member -MemberType ScriptMethod -Name ReadAsync -Value { $this.Pending }
        $script:child.StandardOutput=$blocked
        $script:child.HasExited=$false
        $script:child.WaitTask=[Threading.Tasks.Task]::FromException([TimeoutException]::new())
        $result=& $script:invokeChild @{TimeoutSeconds=1}
        $result.Outcome|Should -BeExactly 'Timeout'
        $result.ExitCode|Should -Be -1
        $script:child.Stops|Should -Be 2
        $script:child.Disposed|Should -BeTrue
    }
}

Describe 'Invoke-CiProcess' {
    BeforeAll {
        $script:pwsh = [Environment]::ProcessPath
        $script:collect = { param($record, $state) $state.Add($record.Stream + ':' + $record.Text) }
    }

    It 'refuses standard input over 16 KiB before starting the tool' {
        { Invoke-CiProcess -FilePath $pwsh -ArgumentList @('-NoProfile', '-Command', 'exit 0') -InputText ('x' * 16385) } | Should -Throw -ExpectedMessage 'CiInputTooLarge'
    }

    It 'writes each stream to the matching console stream without an observer' {
        $out = [IO.StringWriter]::new(); $err = [IO.StringWriter]::new()
        $savedOut = [Console]::Out; $savedErr = [Console]::Error
        [Console]::SetOut($out); [Console]::SetError($err)
        try { $result = Invoke-CiProcess -FilePath $pwsh -ArgumentList @('-NoProfile', '-Command', "[Console]::Out.WriteLine('ci-out'); [Console]::Error.WriteLine('ci-err')") -TimeoutSeconds 60 }
        finally { [Console]::SetOut($savedOut); [Console]::SetError($savedErr) }
        $result.Outcome | Should -BeExactly 'Success'
        $out.ToString().Trim() | Should -BeExactly 'ci-out'
        $err.ToString().Trim() | Should -BeExactly 'ci-err'
    }

    It 'refuses a record longer than the limit <Case>' -ForEach @(
        # One write of the raw stream: Console.Out on Unix flushes every 256 characters, so the reader could
        # see the record grow past the limit before its line break and fail on the other check.
        @{ Case = 'before its line break'; Script = '$o = [Console]::OpenStandardOutput(); $b = [Text.Encoding]::ASCII.GetBytes(("x" * 2000) + [char]10); $o.Write($b, 0, $b.Length); $o.Flush()' }
        @{ Case = 'without a line break'; Script = "[Console]::Out.Write('x' * 6000)" }
    ) {
        $lines = [Collections.Generic.List[string]]::new()
        { Invoke-CiProcess -FilePath $pwsh -ArgumentList @('-NoProfile', '-Command', $Script) -TimeoutSeconds 60 -MaxRecordChars 1024 -OnOutput $collect -State $lines } | Should -Throw -ExpectedMessage 'CiRecordTooLarge'
        $lines.Count | Should -Be 0
    }

    It 'fails when the tool closes its streams but does not exit within 3 seconds' {
        # The tool closes both output handles and keeps running, so reading ends before the process does.
        if ($IsWindows) {
            $file = $pwsh
            $arguments = @('-NoProfile', '-Command', 'Add-Type -Namespace W -Name K -MemberDefinition ''[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int n); [System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);''; [void][W.K]::CloseHandle([W.K]::GetStdHandle(-11)); [void][W.K]::CloseHandle([W.K]::GetStdHandle(-12)); Start-Sleep 30')
        }
        else {
            $file = 'sh'
            $arguments = @('-c', 'exec >&- 2>&-; sleep 30')
        }
        $lines = [Collections.Generic.List[string]]::new()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $failure = { Invoke-CiProcess -FilePath $file -ArgumentList $arguments -TimeoutSeconds 60 -OnOutput $collect -State $lines } | Should -Throw -PassThru
        $failure.Exception.GetBaseException() | Should -BeOfType ([TimeoutException])
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 25
    }
}
