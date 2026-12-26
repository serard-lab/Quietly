#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:workersModule=Import-QuietTestLibrary -Name CiCompanionWorkers
    $script:validCore=[pscustomobject]@{Failed=0;Partial=$false;Incomplete=$false}

    # A stand-in companion worker. Its behavior comes from spec-<Suite>.json in the workspace: receipts to publish,
    # an optional release file to wait for, an optional number of started peers to wait for, a sleep, the summary text and the exit code. It records its own command
    # line, working directory and PID, and appends start/end events to a shared log.
    $script:fakeWorker=[IO.Path]::Combine($TestDrive,'fake','Invoke-FakeCompanion.ps1')
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($fakeWorker))
    [IO.File]::WriteAllText($fakeWorker,@'
param([string]$WorkspaceRoot,[string]$RunDirectory,[string]$Suite,[int]$MaxConcurrency,[switch]$SkipTty,[string]$ExpectedRuntimeIdentifier)
function Add-FakeLog([string]$Text){
    # Exclusive: on Linux two AppendAllText calls can open the file together, and one line then overwrites the other.
    $bytes=[Text.Encoding]::UTF8.GetBytes($Text+"`n")
    for($attempt=0;$attempt -lt 200;$attempt++){
        try{$stream=[IO.FileStream]::new([IO.Path]::Combine($WorkspaceRoot,'log.txt'),[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::None)}catch [IO.IOException]{Start-Sleep -Milliseconds 5;continue}
        try{$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
        return
    }
    throw 'FakeLogBusy'
}
$spec=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,"spec-$Suite.json")) -Raw|ConvertFrom-Json
Add-FakeLog ('start {0} {1}' -f $Suite,[DateTime]::UtcNow.Ticks)
$record=@{Arguments=@([Environment]::GetCommandLineArgs()|Select-Object -Skip 1);Directory=[Environment]::CurrentDirectory;ProcessId=$PID}
[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'invocation.json'),($record|ConvertTo-Json -Compress))
foreach($receipt in @($spec.Receipts)){
    if($null -eq $receipt){continue}
    $directory=[IO.Path]::Combine($RunDirectory,'core-cases',$receipt.Directory)
    [void][IO.Directory]::CreateDirectory($directory)
    if($null -ne $receipt.Text){$temporary=[IO.Path]::Combine($RunDirectory,[guid]::NewGuid().ToString('N'));[IO.File]::WriteAllText($temporary,$receipt.Text);[IO.File]::Move($temporary,[IO.Path]::Combine($directory,'case-result.json'))}
}
if($spec.Release){
    $release=[IO.Path]::Combine($WorkspaceRoot,"release-$Suite")
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while(!(Test-Path -LiteralPath $release) -and $clock.Elapsed.TotalSeconds -lt 20){Start-Sleep -Milliseconds 50}
}
if($spec.Child){$hidden=if($IsWindows){@{WindowStyle='Hidden'}}else{@{}};$child=Start-Process -FilePath ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 60' -PassThru @hidden;[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'child.pid'),[string]$child.Id)}
# Peers: wait until that many workers have started, so admitted workers overlap whatever the start-up time of pwsh.
if($spec.Peers){
    $log=[IO.Path]::Combine($WorkspaceRoot,'log.txt');$clock=[Diagnostics.Stopwatch]::StartNew()
    while($clock.Elapsed.TotalSeconds -lt 15){
        $started=try{@([IO.File]::ReadAllLines($log)|Where-Object {$_ -like 'start *'}).Count}catch [IO.IOException]{0}
        if($started -ge $spec.Peers){break}
        Start-Sleep -Milliseconds 50
    }
}
if($spec.SleepMilliseconds){Start-Sleep -Milliseconds $spec.SleepMilliseconds}
if($null -ne $spec.Summary){[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'summary.json'),$spec.Summary)}
Add-FakeLog ('end {0} {1}' -f $Suite,[DateTime]::UtcNow.Ticks)
exit ([int]$spec.Exit)
'@,[Text.UTF8Encoding]::new($false))

    $script:summary={param([int]$Passed=1,[string]$State='Success',[int]$Failed=0,[int]$Suites=1)
        @{State=@{State=$State;Passed=$Passed;Failed=$Failed};Suites=@(for($i=0;$i -lt $Suites;$i++){@{Name="s$i"}})}|ConvertTo-Json -Depth 5 -Compress}
    $script:receipt={param([string]$Directory,$Text) @{Directory=$Directory;Text=$Text}}
    $script:newWorkspace={param([hashtable]$Specs)
        $workspace=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($workspace)
        foreach($entry in $Specs.GetEnumerator()){
            $spec=@{Receipts=@();Release=$false;SleepMilliseconds=0;Peers=0;Child=$false;Summary=(& $summary);Exit=0}
            foreach($key in $entry.Value.Keys){$spec[$key]=$entry.Value[$key]}
            [IO.File]::WriteAllText([IO.Path]::Combine($workspace,"spec-$($entry.Key).json"),($spec|ConvertTo-Json -Depth 6 -Compress))
        }
        $workspace
    }

    # The scheduler runs in its own runspace under a watchdog, so a scheduler that never returns fails the test
    # instead of hanging the run. Adapter doubles record every started process, its disposal and every pause.
    $script:runWorkers={param([string]$Workspace,[string[]]$Names,[hashtable]$Options=@{},[string]$OnProgress,[switch]$Substitute)
        $run=[IO.Path]::Combine($Workspace,'run')
        $shared=@{Processes=[Collections.Generic.List[object]]::new();Waits=[Collections.Generic.List[int]]::new();Seen=[Collections.Generic.List[string]]::new();Substitute=[bool]$Substitute}
        $parameters=@{WorkspaceRoot=$Workspace;RunDirectory=$run;Selections=@($Names|ForEach-Object {[pscustomobject]@{Name=$_}});CoreSummary=$validCore;WorkerPath=$fakeWorker;Confirm=$false}
        # A null option removes the parameter, so the scheduler applies its own default.
        foreach($key in $Options.Keys){if($null -eq $Options[$key]){$parameters.Remove($key)}else{$parameters[$key]=$Options[$key]}}
        # Once a scheduler has hung, every later run fails at once: a looping mutant must fail fast, not time out.
        if($script:schedulerHung){throw 'CompanionWorkersHung: an earlier run did not return'}
        $runner=[powershell]::Create()
        $stopped=$true
        $failure=$null
        $results=@()
        try{
            $null=$runner.AddScript({
                param($Library,$Parameters,$Shared,$OnProgress)
                $ErrorActionPreference='Stop'
                $module=Import-Module $Library -DisableNameChecking -PassThru -ErrorAction Stop
                & $module {
                    param($shared)
                    $script:QuietShared=$shared
                    $script:quietRealStart=${function:script:Start-QuietCiCompanionProcess}
                    ${function:script:Start-QuietCiCompanionProcess}={param($Runner,$Arguments,$WorkingDirectory)
                        # Substitute records the requested launch but starts a process that exits at once.
                        $launch=if($script:QuietShared.Substitute){@('-NoProfile','-NonInteractive','-Command','exit 0')}else{$Arguments}
                        $process=& $script:quietRealStart -Runner $Runner -Arguments $launch -WorkingDirectory $WorkingDirectory
                        $script:QuietShared.Processes.Add([pscustomobject]@{Id=$process.Id;Process=$process;Runner=$Runner;Arguments=$Arguments;WorkingDirectory=$WorkingDirectory})
                        $process
                    }
                    ${function:script:Wait-QuietCiCompanionPoll}={param([int]$Milliseconds) $script:QuietShared.Waits.Add($Milliseconds);[void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()}
                } $Shared
                # The callback source receives the shared state as its third argument.
                if($OnProgress){$user=[scriptblock]::Create($OnProgress);$Parameters.OnProgress={param($passed,$failed) & $user $passed $failed $Shared}.GetNewClosure()}
                Invoke-QuietCiCompanionWorkers @Parameters|ForEach-Object {$_}
            }).AddArgument($workersModule.Path).AddArgument($parameters).AddArgument($shared).AddArgument($OnProgress)
            $async=$runner.BeginInvoke()
            if(!$async.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(40))){
                $stopping=$runner.BeginStop($null,$null)
                $stopped=$stopping.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(10))
                $script:schedulerHung=$true
                throw 'CompanionWorkersHung: the scheduler did not return within 40 seconds'
            }
            try{$results=@($runner.EndInvoke($async))}catch{$failure=$_.Exception.InnerException ?? $_.Exception}
            if(!$failure -and $runner.HadErrors){$failure=[Exception]::new('CompanionWorkersErrors: '+(@($runner.Streams.Error)-join '; '))}
        }finally{
            if($stopped){$runner.Dispose()}
        }
        $log=$(if([IO.File]::Exists([IO.Path]::Combine($Workspace,'log.txt'))){[IO.File]::ReadAllLines([IO.Path]::Combine($Workspace,'log.txt'))}else{@()})
        [pscustomobject]@{Run=$run;Results=$results;Failure=$(if($failure){$failure.Message});Shared=$shared;Log=$log}
    }
    $script:invocation={param([string]$Run,[string]$Name)
        Get-Content -LiteralPath ([IO.Path]::Combine($Run,'companions',$Name,'invocation.json')) -Raw|ConvertFrom-Json}
    $script:peak={param([string[]]$Log)
        $events=@($Log|ForEach-Object {$kind,$name,$ticks=$_ -split ' ';[pscustomobject]@{Delta=$(if($kind -eq 'start'){1}else{-1});Ticks=[long]$ticks}}|Sort-Object Ticks,Delta)
        $current=0;$max=0;foreach($change in $events){$current+=$change.Delta;$max=[Math]::Max($max,$current)};$max}
    # A released Process no longer reports its Id.
    $script:released={param($Outcome) @($Outcome.Shared.Processes|Where-Object {$null -ne $(try{$_.Process.Id}catch{$null})}).Count -eq 0}
    $script:alive={param([int]$Id) $null -ne (Get-Process -Id $Id -ErrorAction SilentlyContinue)}
    $script:progress={param($Worker) & $workersModule {param($Worker) Read-QuietCiCompanionProgress -Worker $Worker} $Worker}
    $script:newProgressWorker={
        $directory=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        [pscustomobject]@{Name='Git';Directory=$directory;Receipts=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);CaseStates=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)}
    }
    $script:writeReceipt={param($Worker,[string]$Case,$Text)
        $directory=[IO.Path]::Combine($Worker.Directory,'core-cases',$Case)
        [void][IO.Directory]::CreateDirectory($directory)
        if($null -ne $Text){[IO.File]::WriteAllText([IO.Path]::Combine($directory,'case-result.json'),$Text)}
    }
}

Describe 'Invoke-QuietCiCompanionWorkers prerequisites' {
    It 'rejects a missing, failed, partial or incomplete Core result before creating worker directories (<Case>)' -ForEach @(
        @{Case='null';Core=$null;Message='*CoreSummary*null*'}
        @{Case='no Failed property';Core=[pscustomobject]@{Partial=$false;Incomplete=$false};Message='CompanionFanoutRequiresSuccessfulCompleteCore'}
        @{Case='failed';Core=[pscustomobject]@{Failed=1;Partial=$false;Incomplete=$false};Message='CompanionFanoutRequiresSuccessfulCompleteCore'}
        @{Case='partial';Core=[pscustomobject]@{Failed=0;Partial=$true;Incomplete=$false};Message='CompanionFanoutRequiresSuccessfulCompleteCore'}
        @{Case='incomplete';Core=[pscustomobject]@{Failed=0;Partial=$false;Incomplete=$true};Message='CompanionFanoutRequiresSuccessfulCompleteCore'}
    ){
        $runDirectory=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        {Invoke-QuietCiCompanionWorkers -WorkerPath $fakeWorker -WorkspaceRoot $TestDrive -RunDirectory $runDirectory -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary $Core -Confirm:$false}|
            Should -Throw -ExpectedMessage $Message
        Test-Path -LiteralPath $runDirectory|Should -BeFalse
    }

    It 'accepts a Core result without Partial or Incomplete properties' {
        # Through the watchdog: even an empty selection runs the scheduler loop.
        $outcome=& $runWorkers (& $newWorkspace @{}) @() @{CoreSummary=[pscustomobject]@{Failed=0}}
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Results)|Should -BeNullOrEmpty
    }

    It 'rejects an invalid or duplicate selection before starting a process (<Case>)' -ForEach @(
        @{Case='duplicate in another case';Names=@('Git','git')}
        @{Case='Core';Names=@('Core')}
        @{Case='core in lower case';Names=@('core')}
        @{Case='Core in upper case';Names=@('CORE')}
        @{Case='lower-case start';Names=@('git')}
        @{Case='leading digit';Names=@('1Git')}
        @{Case='punctuation';Names=@('Git-Tests')}
        @{Case='trailing line break';Names=@("Git`n")}
        @{Case='empty';Names=@('')}
    ){
        $runDirectory=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        {Invoke-QuietCiCompanionWorkers -WorkerPath $fakeWorker -WorkspaceRoot $TestDrive -RunDirectory $runDirectory -Selections @($Names|ForEach-Object {[pscustomobject]@{Name=$_}}) -CoreSummary $validCore -Confirm:$false}|
            Should -Throw -ExpectedMessage 'CompanionWorkerSelectionInvalid'
        Test-Path -LiteralPath $runDirectory|Should -BeFalse
    }

    It 'honors WhatIf without creating worker directories or launching processes' {
        $runDirectory=[IO.Path]::Combine($TestDrive,'what-if')
        $null=Invoke-QuietCiCompanionWorkers -WorkerPath $fakeWorker -WorkspaceRoot $TestDrive -RunDirectory $runDirectory -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary $validCore -WhatIf
        Test-Path -LiteralPath $runDirectory|Should -BeFalse
    }

    It 'returns no results when the accepted selection is empty' {
        $outcome=& $runWorkers (& $newWorkspace @{}) @()
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Results)|Should -BeNullOrEmpty
        $outcome.Shared.Processes.Count|Should -Be 0
    }
}

Describe 'Invoke-QuietCiCompanionWorkers runs' {
    It 'starts each worker with the exact argument vector, in the workspace, and returns summaries in selection order' {
        # Git finishes last: results still follow the declared order.
        $workspace=& $newWorkspace @{Git=@{SleepMilliseconds=1200;Summary=(& $summary 3)};Vagrant=@{Summary=(& $summary 2)}}
        $outcome=& $runWorkers $workspace @('Git','Vagrant')
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Results|ForEach-Object {$_.State.Passed})|Should -Be @(3,2)
        $git=& $invocation $outcome.Run 'Git'
        $directory=[IO.Path]::Combine($outcome.Run,'companions/Git')
        @($git.Arguments)|Should -Be @('-NoProfile','-File',$fakeWorker,'-WorkspaceRoot',$workspace,'-RunDirectory',$directory,'-Suite','Git','-MaxConcurrency','1')
        $git.Directory.TrimEnd('\','/')|Should -Be $workspace.TrimEnd('\','/')
        $started=@($outcome.Shared.Processes)
        $started.Count|Should -Be 2
        $started[0].Runner|Should -Be ([IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'})))
        $started[0].WorkingDirectory|Should -Be $workspace
        & $released $outcome|Should -BeTrue -Because 'every finished worker is released'
        $outcome.Shared.Waits.Count|Should -BeGreaterThan 0 -Because 'the scheduler pauses while workers run'
        @($outcome.Shared.Waits|Sort-Object -Unique)|Should -Be @(100) -Because 'every pause between two passes lasts 100 ms'
    }

    It 'forwards SkipTty and the expected runtime identifier' {
        $workspace=& $newWorkspace @{Git=@{}}
        $outcome=& $runWorkers $workspace @('Git') @{SkipTty=$true;ExpectedRuntimeIdentifier='linux-arm64'}
        $outcome.Failure|Should -BeNullOrEmpty
        @((& $invocation $outcome.Run 'Git').Arguments)[-3..-1]|Should -Be @('-SkipTty','-ExpectedRuntimeIdentifier','linux-arm64')
    }

    It 'shares the worker budget among the admitted slots (max <Max>, budget <Budget>, <Count> suites)' -ForEach @(
        @{Max=2;Budget=0;Count=3;Expected=2;Internal='1'}
        @{Max=4;Budget=8;Count=2;Expected=2;Internal='4'}
        @{Max=4;Budget=2;Count=3;Expected=2;Internal='1'}
        @{Max=2;Budget=5;Count=2;Expected=2;Internal='2'}
        @{Max=1;Budget=6;Count=2;Expected=1;Internal='6'}
        @{Max=3;Budget=1;Count=2;Expected=1;Internal='1'}
        @{Max=3;Budget=0;Count=1;Expected=1;Internal='1'}
    ){
        $names=@('Alpha','Beta','Gamma')[0..($Count-1)]
        $specs=@{};foreach($name in $names){$specs[$name]=@{SleepMilliseconds=900;Peers=$Expected}}
        $workspace=& $newWorkspace $specs
        $outcome=& $runWorkers $workspace $names @{MaxConcurrency=$Max;WorkerBudget=$Budget}
        $outcome.Failure|Should -BeNullOrEmpty
        foreach($name in $names){@((& $invocation $outcome.Run $name).Arguments)[10]|Should -Be $Internal}
        & $peak $outcome.Log|Should -Be $Expected
        @($outcome.Results).Count|Should -Be $Count
    }

    It 'reports progress from case receipts of running workers and from finished summaries' {
        $receipts=@((& $receipt 'a' '{"Name":"one","State":"Passed"}'),(& $receipt 'b' '{"Name":"two","State":"Failed"}'),(& $receipt 'c' $null))
        $workspace=& $newWorkspace @{Git=@{Receipts=$receipts;Release=$true;Summary=(& $summary 5)}}
        # The worker waits until progress has shown both receipts; the callback's own output is discarded.
        $release=[IO.Path]::Combine($workspace,'release-Git')
        $callback="param(`$passed,`$failed,`$shared) `$shared.Seen.Add(`"`$passed/`$failed`"); if(`$passed -eq 1 -and `$failed -eq 1){[IO.File]::WriteAllText('$release','')}; 'callback output'"
        $outcome=& $runWorkers $workspace @('Git') @{} $callback
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Results).Count|Should -Be 1
        $outcome.Results[0].State.Passed|Should -Be 5
        $seen=@($outcome.Shared.Seen)
        $seen|Should -Contain '1/1'
        $seen[-1]|Should -Be '5/0' -Because 'the last pass counts the finished summary only'
        @($seen|Where-Object {$_ -notin @('0/0','1/0','0/1','1/1','5/0')})|Should -BeNullOrEmpty -Because 'each receipt is counted once'
        $seen.Count|Should -BeLessThan 300 -Because 'the scheduler pauses between passes'
    }

    It 'adds the counts of several finished workers' {
        $workspace=& $newWorkspace @{Alpha=@{Summary=(& $summary 2)};Beta=@{SleepMilliseconds=600;Summary=(& $summary 3)}}
        $outcome=& $runWorkers $workspace @('Alpha','Beta') @{} 'param($passed,$failed,$shared) $shared.Seen.Add("$passed/$failed")'
        $outcome.Failure|Should -BeNullOrEmpty
        $outcome.Shared.Seen[-1]|Should -Be '5/0'
    }

    It 'refuses a worker directory that already exists' {
        $workspace=& $newWorkspace @{Git=@{}}
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace,'run','companions','Git'))
        $outcome=& $runWorkers $workspace @('Git')
        $outcome.Failure|Should -Be 'CompanionWorkerDirectoryExists'
        $outcome.Shared.Processes.Count|Should -Be 0
    }

    It 'fails a worker that <Case>' -ForEach @(
        @{Case='exits with an error';Spec=@{Exit=3};Message='CompanionWorkerFailed: Git'}
        @{Case='saves no summary';Spec=@{Summary=$null};Message='CompanionWorkerSummaryMissing: Git'}
        @{Case='reports a failed state';Spec=@{Summary='{"State":{"State":"Failed","Passed":1,"Failed":0},"Suites":[{}]}'};Message='CompanionWorkerFailed: Git'}
        @{Case='reports a state in another case';Spec=@{Summary='{"State":{"State":"success","Passed":1,"Failed":0},"Suites":[{}]}'};Message='CompanionWorkerFailed: Git'}
        @{Case='reports failed cases';Spec=@{Summary='{"State":{"State":"Success","Passed":1,"Failed":2},"Suites":[{}]}'};Message='CompanionWorkerFailed: Git'}
        @{Case='reports no suite';Spec=@{Summary='{"State":{"State":"Success","Passed":1,"Failed":0},"Suites":[]}'};Message='CompanionWorkerFailed: Git'}
        @{Case='reports two suites';Spec=@{Summary='{"State":{"State":"Success","Passed":1,"Failed":0},"Suites":[{},{}]}'};Message='CompanionWorkerFailed: Git'}
    ){
        $workspace=& $newWorkspace @{Git=$Spec}
        $outcome=& $runWorkers $workspace @('Git')
        $outcome.Failure|Should -Be $Message
        $outcome.Shared.Processes.Count|Should -Be 1
        & $released $outcome|Should -BeTrue -Because 'a failed worker is still released'
    }

    It 'stops and releases every running worker when one exceeds its deadline' {
        $workspace=& $newWorkspace @{Git=@{SleepMilliseconds=30000;Child=$true};Vagrant=@{SleepMilliseconds=30000}}
        # The deadline must leave the Git worker time to start and write its child's id. Four cold pwsh start-ups
        # measured now, eight seconds at least, follow the load of the machine and stay far below the 30 seconds.
        $startup=[Diagnostics.Stopwatch]::StartNew();& ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -NoProfile -NonInteractive -Command 'exit 0';$startup.Stop()
        $timeout=[Math]::Min(20,[Math]::Max(8,[int][Math]::Ceiling(4*$startup.Elapsed.TotalSeconds)))
        $clock=[Diagnostics.Stopwatch]::StartNew()
        $outcome=& $runWorkers $workspace @('Git','Vagrant') @{TimeoutSeconds=$timeout}
        $clock.Elapsed.TotalSeconds|Should -BeLessThan ($timeout+17)
        $outcome.Failure|Should -Be 'CompanionWorkerTimeout: Git'
        $ids=@($outcome.Shared.Processes.Id)
        $ids.Count|Should -Be 2
        foreach($id in $ids){& $alive $id|Should -BeFalse -Because 'the deadline stops the whole tree before returning'}
        & $alive ([int][IO.File]::ReadAllText([IO.Path]::Combine($outcome.Run,'companions','Git','child.pid')))|Should -BeFalse -Because 'the child processes of a worker are stopped too'
        & $released $outcome|Should -BeTrue
    }

    It 'stops a running worker when another one fails' {
        $workspace=& $newWorkspace @{Alpha=@{Exit=1};Beta=@{SleepMilliseconds=30000}}
        $outcome=& $runWorkers $workspace @('Alpha','Beta')
        $outcome.Failure|Should -Be 'CompanionWorkerFailed: Alpha'
        $beta=($outcome.Shared.Processes|Where-Object {$_.Arguments -contains 'Beta'}).Id
        & $alive $beta|Should -BeFalse
        & $released $outcome|Should -BeTrue
    }
    It 'starts the shared test worker by default' {
        $workspace=& $newWorkspace @{}
        $outcome=& $runWorkers $workspace @('Git') @{WorkerPath=$null} -Substitute
        $outcome.Failure|Should -Be 'CompanionWorkerSummaryMissing: Git'
        @($outcome.Shared.Processes[0].Arguments)[2]|Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetDirectoryName($workersModule.Path),'../Invoke-TestWorker.ps1'))
    }

    It 'describes the operation it previews' {
        $pwsh=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
        $command="Import-Module '$($workersModule.Path.Replace("'","''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietCiCompanionWorkers -WorkspaceRoot 'fixture-root' -RunDirectory 'fixture-run' -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary ([pscustomobject]@{Failed=0}) -WhatIf"
        $output=& $pwsh -NoProfile -NonInteractive -Command $command 2>&1|Out-String
        $output|Should -Match 'Run isolated companion suites after Core'
        $output|Should -Match 'fixture-root'
    }
}

Describe 'Read-QuietCiCompanionProgress' {
    It 'counts nothing before the worker publishes case receipts' {
        $worker=& $newProgressWorker
        $result=& $progress $worker
        $result.Passed,$result.Failed|Should -Be @(0,0)
    }

    It 'counts each receipt once and skips a case directory without a receipt' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' '{"Name":"one","State":"Passed"}'
        & $writeReceipt $worker 'b' '{"Name":"two","State":"Failed"}'
        & $writeReceipt $worker 'c' $null
        $first=& $progress $worker
        $first.Passed,$first.Failed|Should -Be @(1,1)
        & $writeReceipt $worker 'd' '{"Name":"three","State":"Passed"}'
        $second=& $progress $worker
        $second.Passed,$second.Failed|Should -Be @(2,1)
        $worker.Receipts.Count|Should -Be 3
        $worker.CaseStates['two']|Should -BeExactly 'Failed'
    }

    It 'ignores a receipt it already counted, even if rewritten' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' '{"Name":"one","State":"Passed"}'
        $null=& $progress $worker
        & $writeReceipt $worker 'a' 'not json'
        $again=& $progress $worker
        $again.Passed,$again.Failed|Should -Be @(1,0)
    }

    It 'never reopens a counted receipt, even one another process holds exclusively' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' '{"Name":"cas-é漢-1","State":"Passed"}'
        & $writeReceipt $worker 'b' '{"Name":"cas-é漢-2","State":"Failed"}'
        $null=& $progress $worker
        $held=[IO.File]::Open([IO.Path]::Combine($worker.Directory,'core-cases','a','case-result.json'),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
        try{$again=& $progress $worker}finally{$held.Dispose()}
        $again.Passed,$again.Failed|Should -Be @(1,1)
        $worker.CaseStates['cas-é漢-1']|Should -BeExactly 'Passed'
    }

    It 'rejects an invalid receipt (<Case>)' -ForEach @(
        @{Case='missing name';Text='{"State":"Passed"}'}
        @{Case='blank name';Text='{"Name":"  ","State":"Passed"}'}
        @{Case='numeric name';Text='{"Name":7,"State":"Passed"}'}
        @{Case='skipped state';Text='{"Name":"one","State":"Skipped"}'}
        @{Case='lower-case state';Text='{"Name":"one","State":"passed"}'}
    ){
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' $Text
        {& $progress $worker}|Should -Throw -ExpectedMessage 'CompanionCaseReceiptInvalid: Git'
    }

    It 'rejects a null receipt without reading a member of it' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' 'null'
        # Stop makes a strict-mode read of a member of null terminating, so only the receipt check may fail.
        {& $workersModule {param($Worker) $ErrorActionPreference='Stop'; Read-QuietCiCompanionProgress -Worker $Worker} $worker}|Should -Throw -ExpectedMessage 'CompanionCaseReceiptInvalid: Git'
    }

    It 'rejects two receipts naming the same case' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' '{"Name":"one","State":"Passed"}'
        & $writeReceipt $worker 'b' '{"Name":"one","State":"Failed"}'
        {& $progress $worker}|Should -Throw -ExpectedMessage 'CompanionCaseReceiptInvalid: Git'
    }

    It 'fails on a receipt that is not JSON' {
        $worker=& $newProgressWorker
        & $writeReceipt $worker 'a' '{broken'
        {& $progress $worker}|Should -Throw
    }
}

Describe 'Invoke-QuietCiCompanionWorkers in process' {
    # The runs above go through a watchdog runspace, which coverage does not measure. These run the scheduler and its
    # real adapters in the test process; the scheduler's own deadline bounds every case.
    It 'runs the workers, reports progress and returns the summaries in selection order' {
        $workspace=& $newWorkspace @{Git=@{Receipts=@(& $receipt 'c1' '{"Name":"one","State":"Passed"}');SleepMilliseconds=300};Vagrant=@{}}
        $script:progress=[Collections.Generic.List[string]]::new()
        $summaries=@(Invoke-QuietCiCompanionWorkers -WorkspaceRoot $workspace -RunDirectory ([IO.Path]::Combine($workspace,'run')) -Selections @([pscustomobject]@{Name='Git'},[pscustomobject]@{Name='Vagrant'}) -CoreSummary $validCore -WorkerPath $fakeWorker -SkipTty -ExpectedRuntimeIdentifier 'linux-x64' -TimeoutSeconds 120 -OnProgress {param($Passed,$Failed) $script:progress.Add("$Passed/$Failed")} -Confirm:$false)
        $summaries|Should -HaveCount 2
        @($summaries.State.State)|Should -Be @('Success','Success')
        $script:progress[-1]|Should -BeExactly '2/0'
        $invocation=Get-Content -LiteralPath ([IO.Path]::Combine($workspace,'run','companions','Git','invocation.json')) -Raw|ConvertFrom-Json
        $invocation.Arguments|Should -Contain '-SkipTty'
        $invocation.Arguments|Should -Contain 'linux-x64'
    }

    It 'stops a worker past its deadline and releases it' {
        $workspace=& $newWorkspace @{Git=@{SleepMilliseconds=30000}}
        {Invoke-QuietCiCompanionWorkers -WorkspaceRoot $workspace -RunDirectory ([IO.Path]::Combine($workspace,'run')) -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary $validCore -WorkerPath $fakeWorker -TimeoutSeconds 10 -Confirm:$false}|Should -Throw -ExpectedMessage 'CompanionWorkerTimeout: Git'
        # The deadline leaves a loaded host time to start pwsh, so the worker records its PID before it is stopped.
        $record=[IO.Path]::Combine($workspace,'run','companions','Git','invocation.json')
        Test-Path -LiteralPath $record|Should -BeTrue
        $id=(Get-Content -LiteralPath $record -Raw|ConvertFrom-Json).ProcessId
        $id|Should -BeGreaterThan 0
        Get-Process -Id $id -ErrorAction SilentlyContinue|Should -BeNullOrEmpty
    }

    It 'fails a worker that <Case>' -ForEach @(
        @{Case='exits with an error';Spec=@{Exit=3};Message='CompanionWorkerFailed: Git'}
        @{Case='saves no summary';Spec=@{Summary=$null};Message='CompanionWorkerSummaryMissing: Git'}
    ) {
        $workspace=& $newWorkspace @{Git=$Spec}
        {Invoke-QuietCiCompanionWorkers -WorkspaceRoot $workspace -RunDirectory ([IO.Path]::Combine($workspace,'run')) -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary $validCore -WorkerPath $fakeWorker -TimeoutSeconds 120 -Confirm:$false}|Should -Throw -ExpectedMessage $Message
    }

    It 'refuses a worker directory that already exists' {
        $workspace=& $newWorkspace @{Git=@{}}
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace,'run','companions','Git'))
        {Invoke-QuietCiCompanionWorkers -WorkspaceRoot $workspace -RunDirectory ([IO.Path]::Combine($workspace,'run')) -Selections @([pscustomobject]@{Name='Git'}) -CoreSummary $validCore -WorkerPath $fakeWorker -TimeoutSeconds 120 -Confirm:$false}|Should -Throw -ExpectedMessage 'CompanionWorkerDirectoryExists'
    }

    It 'pauses for the duration it is given' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        & $workersModule {Wait-QuietCiCompanionPoll -Milliseconds 60}
        $clock.ElapsedMilliseconds|Should -BeGreaterOrEqual 45
    }

    It 'returns the PowerShell of this host as the runner' {
        $expected=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
        & $workersModule {Get-QuietCiCompanionRunner}|Should -BeExactly $expected
    }

    It 'names the PowerShell executable of <Platform>' -ForEach @(@{Platform='Windows';Name='pwsh.exe'},@{Platform='Linux';Name='pwsh'}) {
        Invoke-QuietTestAsPlatform -Module $workersModule -Platform $Platform -ScriptBlock {& $workersModule {Get-QuietCiCompanionRunner}}|Should -BeExactly ([IO.Path]::Combine($PSHOME,$Name))
    }
}
