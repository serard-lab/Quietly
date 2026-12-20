#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeDiscovery {
    # Test data builders: a complete declaration whose single field is replaced, to test each validation alone.
    $script:declaration={param([string]$Field,[string]$Value)
        $fields=[ordered]@{SchemaVersion='1';DefaultMode="'Ordered'";DefaultReason="'Long enough text'";MaxParallelCases='2';Cases='@{}'}
        if($Field){$fields[$Field]=$Value}
        'PrivateData = @{ QuietCli = @{ TestExecution = @{ '+(($fields.GetEnumerator()|ForEach-Object {$_.Key+' = '+$_.Value})-join '; ')+' } } }'
    }
    $script:caseDeclaration={param([string]$Entry) & $script:declaration 'Cases' "@{ a = $Entry }"}
}
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:schedulingModule=Import-QuietTestLibrary -Name 'TestCaseScheduling'
    $script:reason='Explained reason for this choice.'
    $script:manifest={param([string]$PrivateData)
        New-QuietTestFile ([IO.Path]::Combine($TestDrive,'m-'+[guid]::NewGuid().ToString('N'),'Box.Tests.psd1')) "@{ RootModule = 'Box.Tests.psm1'; $PrivateData }"
    }
    $script:policy={param([string]$Cases='@{}',[string]$Extra='')
        "PrivateData = @{ QuietCli = @{ TestExecution = @{ SchemaVersion = 1; DefaultMode = 'Ordered'; DefaultReason = '$($script:reason)'; MaxParallelCases = 4; Cases = $Cases$Extra } } }"
    }
    # A complete declaration whose single field is replaced, to test each validation alone.
    $script:declaration={param([string]$Field,[string]$Value)
        $fields=[ordered]@{SchemaVersion='1';DefaultMode="'Ordered'";DefaultReason="'Long enough text'";MaxParallelCases='2';Cases='@{}'}
        if($Field){$fields[$Field]=$Value}
        'PrivateData = @{ QuietCli = @{ TestExecution = @{ '+(($fields.GetEnumerator()|ForEach-Object {$_.Key+' = '+$_.Value})-join '; ')+' } } }'
    }
    $script:caseDeclaration={param([string]$Entry) & $script:declaration 'Cases' "@{ a = $Entry }"}
    # Owned worker fixture following the shared worker protocol; behaviour is chosen by case name, or by the
    # specs/<name>.json file of the workspace: a summary text (__PID__ and __NAME__ replaced), an exit code and padding.
    $script:worker=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Invoke-FixtureWorker.ps1')) @'
param($WorkspaceRoot,$RunDirectory,$Suite,$Case,[switch]$CaseWorker,$MaxConcurrency,[switch]$SkipTty,$ExpectedRuntimeIdentifier)
$name=[Management.Automation.WildcardPattern]::Unescape($Case)
$record=@{Arguments=@([Environment]::GetCommandLineArgs()|Select-Object -Skip 1);Case=$Case;Suite=$Suite;CaseWorker=[bool]$CaseWorker;MaxConcurrency=$MaxConcurrency;SkipTty=[bool]$SkipTty;Expected=$ExpectedRuntimeIdentifier;WorkingDirectory=[Environment]::CurrentDirectory;ProcessId=$PID}
[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'arguments.json'),($record|ConvertTo-Json))
$specPath=[IO.Path]::Combine($WorkspaceRoot,'specs',$name+'.json')
if([IO.File]::Exists($specPath)){
    $spec=Get-Content -LiteralPath $specPath -Raw|ConvertFrom-Json
    if($spec.SleepSeconds){Start-Sleep -Seconds $spec.SleepSeconds}
    $text=$spec.Summary.Replace('__PID__',[string]$PID).Replace('__NAME__',$name)
    if($spec.PadTo){$text+=' '*([int]$spec.PadTo-[Text.Encoding]::UTF8.GetByteCount($text))}
    [IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'summary.json'),$text)
    exit ([int]$spec.Exit)
}
if($name -like 'tree*'){$hidden=if($IsWindows){@{WindowStyle='Hidden'}}else{@{}};$child=Start-Process -FilePath ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 60' -PassThru @hidden;[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'child.pid'),[string]$child.Id);Start-Sleep -Seconds 60}
if($name -like 'slow*'){Start-Sleep -Seconds 60}
if($name -like 'wait*'){Start-Sleep -Milliseconds 1500}
if($name -like 'silent*'){exit 0}
$passed=$name -like 'pass*' -or $name -like 'wait*'
$claimed=if($name -like 'liar*'){$true}else{$passed}
$summary=@{
    State=@{State=$(if($claimed){'Success'}else{'Failed'});Passed=[int]$claimed;Failed=[int](!$claimed);ProcessId=$PID;Platform='fixture-rid'}
    Suites=@(@{Partial=$true;Incomplete=$false;Passed=[int]$claimed;Failed=[int](!$claimed);Cases=@(@{Name=$name;State=$(if($claimed){'Passed'}else{'Failed'});Error=$(if($claimed){$null}else{'expected failure'})})})
}
[IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory,'summary.json'),($summary|ConvertTo-Json -Depth 6))
exit $(if($passed){0}else{1})
'@
    $script:case={param([string]$Name,[int]$Index,[int]$Timeout=120) [pscustomobject]@{Name=$Name;Index=$Index;Mode='IsolatedProcess';TimeoutSeconds=$Timeout}}
    # A summary text matching the protocol, with one field overridden by a path such as 'State.Passed' or 'Suites'.
    $script:summaryText={param([hashtable]$Override=@{})
        $summary=@{State=@{State='Success';Passed=1;Failed=0;ProcessId='__PID__';Platform='fixture-rid'};Suites=@(@{Partial=$true;Incomplete=$false;Passed=1;Failed=0;Cases=@(@{Name='__NAME__';State='Passed';Error=$null})})}
        foreach($entry in $Override.GetEnumerator()){
            $parts=$entry.Key.Split('.')
            $target=$summary
            # Plain assignments: an if-expression would unroll a one-element array.
            foreach($part in @($parts|Select-Object -SkipLast 1)){if($part -match '^\d+$'){$target=$target[[int]$part]}else{$target=$target[$part]}}
            $target[$parts[-1]]=$entry.Value
        }
        ($summary|ConvertTo-Json -Depth 8 -Compress).Replace('"__PID__"','__PID__')
    }
    $script:newWorkspace={param([hashtable]$Specs=@{})
        $workspace=[IO.Path]::Combine($TestDrive,'w-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace,'specs'))
        foreach($entry in $Specs.GetEnumerator()){
            $spec=@{Summary=(& $summaryText);Exit=0;PadTo=0;SleepSeconds=0}
            foreach($key in $entry.Value.Keys){$spec[$key]=$entry.Value[$key]}
            [IO.File]::WriteAllText([IO.Path]::Combine($workspace,'specs',$entry.Key+'.json'),($spec|ConvertTo-Json -Compress))
        }
        $workspace
    }
    # Runs the scheduler in its own runspace under a watchdog, so a scheduler that never returns fails the test instead
    # of hanging the run. Adapter doubles record every started process and every pause. OnCase is source text run there
    # with the shared state as its fourth argument; CancelAfterRunning cancels the token once that many workers have started.
    $script:runCases={param([string]$Workspace,[object[]]$Cases,[hashtable]$Options=@{},[string]$OnCase,[int]$CancelAfterRunning=0,[switch]$NoCallback,[switch]$Substitute)
        $run=[IO.Path]::Combine($Workspace,'run')
        [void][IO.Directory]::CreateDirectory($run)
        $shared=@{Processes=[Collections.Generic.List[object]]::new();Waits=[Collections.Generic.List[int]]::new();Events=[Collections.Generic.List[object]]::new();Source=[Threading.CancellationTokenSource]::new();CancelAfter=$CancelAfterRunning;NoCallback=[bool]$NoCallback;Substitute=[bool]$Substitute}
        $parameters=@{WorkspaceRoot=$Workspace;RunDirectory=$run;Cases=$Cases;WorkerPath=$worker;Confirm=$false}
        # A null option removes the parameter, so the scheduler applies its own default.
        foreach($key in $Options.Keys){if($null -eq $Options[$key]){$parameters.Remove($key)}else{$parameters[$key]=$Options[$key]}}
        # Once a scheduler has hung, every later run fails at once: a looping mutant must fail fast, not time out.
        if($script:schedulerHung){throw 'TestCaseWorkersHung: an earlier run did not return'}
        $runner=[powershell]::Create()
        $stopped=$true;$failure=$null;$results=@()
        try{
            $null=$runner.AddScript({
                param($Library,$Parameters,$Shared,$OnCase)
                $ErrorActionPreference='Stop'
                $module=Import-Module $Library -DisableNameChecking -PassThru -ErrorAction Stop
                & $module {
                    param($shared)
                    $script:QuietShared=$shared
                    $script:quietRealStart=${function:script:Start-QuietTestCaseProcess}
                    ${function:script:Start-QuietTestCaseProcess}={param($Runner,$Arguments,$WorkingDirectory)
                        # Substitute records the requested launch but starts a process that exits at once.
                        $launch=if($script:QuietShared.Substitute){@('-NoProfile','-NonInteractive','-Command','exit 0')}else{$Arguments}
                        $process=& $script:quietRealStart -Runner $Runner -Arguments $launch -WorkingDirectory $WorkingDirectory
                        $script:QuietShared.Processes.Add([pscustomobject]@{Id=$process.Id;Process=$process;Runner=$Runner;Arguments=$Arguments;WorkingDirectory=$WorkingDirectory})
                        $process
                    }
                    ${function:script:Wait-QuietTestCasePoll}={param($Milliseconds) $script:QuietShared.Waits.Add($Milliseconds);[void][Threading.Tasks.Task]::Delay(50).GetAwaiter().GetResult()}
                } $Shared
                $Parameters.CancellationToken=$Shared.Source.Token
                if($Shared.NoCallback){return Invoke-QuietTestCaseWorkers @Parameters}
                $user=if($OnCase){[scriptblock]::Create($OnCase)}
                $Parameters.OnCase={param($Name,$State,$Result)
                    $Shared.Events.Add([pscustomobject]@{Name=$Name;State=$State;Result=$Result})
                    if($Shared.CancelAfter -and @($Shared.Events|Where-Object State -CEQ 'Running').Count -ge $Shared.CancelAfter){$Shared.Source.Cancel()}
                    if($user){& $user $Name $State $Result $Shared}
                }.GetNewClosure()
                Invoke-QuietTestCaseWorkers @Parameters
            }).AddArgument($schedulingModule.Path).AddArgument($parameters).AddArgument($shared).AddArgument($OnCase)
            $async=$runner.BeginInvoke()
            if(!$async.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(60))){
                $stopping=$runner.BeginStop($null,$null)
                $stopped=$stopping.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(10))
                $script:schedulerHung=$true
                throw 'TestCaseWorkersHung: the scheduler did not return within 60 seconds'
            }
            try{$results=@($runner.EndInvoke($async))}catch{$failure=$_.Exception.InnerException ?? $_.Exception}
            if(!$failure -and $runner.HadErrors){$failure=[Exception]::new('TestCaseWorkersErrors: '+(@($runner.Streams.Error)-join '; '))}
        }finally{
            if($stopped){$runner.Dispose()}
        }
        [pscustomobject]@{Run=$run;Results=$results;Result=$(if($results.Count -eq 1){$results[0]});Failure=$(if($failure){$failure.Message});Shared=$shared}
    }
    # A released Process no longer reports its Id.
    $script:released={param($Outcome) @($Outcome.Shared.Processes|Where-Object {$null -ne $(try{$_.Process.Id}catch{$null})}).Count -eq 0}
    $script:alive={param([int]$Id) $null -ne (Get-Process -Id $Id -ErrorAction SilentlyContinue)}
    # A killed tree's grandchild ends just after the worker the scheduler waited for: true once it is gone, within ten
    # seconds. A grandchild nothing killed sleeps 60 seconds and stays.
    $script:exited={param([int]$Id) $clock=[Diagnostics.Stopwatch]::StartNew();while((& $alive $Id) -and $clock.Elapsed.TotalSeconds -lt 10){Start-Sleep -Milliseconds 100};!(& $alive $Id)}
    $script:arguments={param([string]$Directory) Get-Content -LiteralPath ([IO.Path]::Combine($Directory,'arguments.json')) -Raw|ConvertFrom-Json}
}

Describe 'Get-QuietTestExecutionPolicy' {
    It 'defaults to ordered execution without a declaration' {
        foreach($privateData in '','PrivateData = @{}',"PrivateData = @{ QuietCli = @{ Tests = 'x' } }"){
            $policy=Get-QuietTestExecutionPolicy -ManifestPath (& $script:manifest $privateData) -CaseNames @('a')
            $policy.SchemaVersion|Should -Be 1
            $policy.DefaultMode|Should -BeExactly 'Ordered'
            $policy.DefaultReason|Should -BeExactly 'No scheduling declaration: preserve case order.'
            $policy.MaxParallelCases|Should -Be 1
            $policy.Cases.Count|Should -Be 0
            $policy.Cases|Should -BeOfType [hashtable]
        }
    }

    It 'returns a valid declared policy' {
        $cases="@{ a = @{ Mode = 'IsolatedProcess'; Reason = '$($script:reason)'; TimeoutSeconds = 30 }; b = @{ Mode = 'Exclusive'; Reason = '$($script:reason)' } }"
        $policy=Get-QuietTestExecutionPolicy -ManifestPath (& $script:manifest (& $script:policy $cases)) -CaseNames @('a','b','c')
        $policy.MaxParallelCases|Should -Be 4
        $policy.Cases.a.TimeoutSeconds|Should -Be 30
        $policy.Cases.b.Mode|Should -BeExactly 'Exclusive'
    }

    It 'accepts the boundary values (<Label>)' -ForEach @(
        @{Label='one parallel case';Field='MaxParallelCases';Value='1'}
        @{Label='32 parallel cases';Field='MaxParallelCases';Value='32'}
        @{Label='a ten-character default reason';Field='DefaultReason';Value="'  ten chars.  '"}
        @{Label='an ordered case';Field='Cases';Value="@{ a = @{ Mode = 'Ordered'; Reason = 'Long enough text' } }"}
        @{Label='an isolated case';Field='Cases';Value="@{ a = @{ Mode = 'IsolatedProcess'; Reason = 'Long enough text' } }"}
        @{Label='a ten-character case reason';Field='Cases';Value="@{ a = @{ Mode = 'Exclusive'; Reason = ' ten chars. ' } }"}
        @{Label='a one-second timeout';Field='Cases';Value="@{ a = @{ Mode = 'Exclusive'; Reason = 'Long enough text'; TimeoutSeconds = 1 } }"}
        @{Label='a two-hour timeout';Field='Cases';Value="@{ a = @{ Mode = 'Exclusive'; Reason = 'Long enough text'; TimeoutSeconds = 7200 } }"}
    ){
        $policy=Get-QuietTestExecutionPolicy -ManifestPath (& $script:manifest (& $script:declaration $Field $Value)) -CaseNames @('a')
        $policy.SchemaVersion|Should -Be 1
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='non-hashtable private data';PrivateData="PrivateData = 'x'";Error='TestExecutionPolicyPrivateDataInvalid'}
        @{Label='non-hashtable QuietCli data';PrivateData="PrivateData = @{ QuietCli = 'x' }";Error='TestExecutionPolicyPrivateDataInvalid'}
        @{Label='a scalar policy';PrivateData="PrivateData = @{ QuietCli = @{ TestExecution = 'Parallel' } }";Error='TestExecutionPolicyInvalid'}
        @{Label='a policy with a missing field';PrivateData="PrivateData = @{ QuietCli = @{ TestExecution = @{ SchemaVersion = 1 } } }";Error='TestExecutionPolicyInvalid'}
        @{Label='a policy with an unknown field';PrivateData="PrivateData = @{ QuietCli = @{ TestExecution = @{ SchemaVersion = 1; DefaultMode = 'Ordered'; DefaultReason = 'Long enough text'; MaxParallelCases = 2; Other = @{} } } }";Error='TestExecutionPolicyFieldInvalid'}
        @{Label='a field in another case';PrivateData="PrivateData = @{ QuietCli = @{ TestExecution = @{ schemaVersion = 1; DefaultMode = 'Ordered'; DefaultReason = 'Long enough text'; MaxParallelCases = 2; Cases = @{} } } }";Error='TestExecutionPolicyFieldInvalid'}
        @{Label='a textual schema';PrivateData=(& $script:declaration 'SchemaVersion' "'1'");Error='TestExecutionPolicyInvalid'}
        @{Label='another schema';PrivateData=(& $script:declaration 'SchemaVersion' '2');Error='TestExecutionPolicyInvalid'}
        @{Label='a parallel default';PrivateData=(& $script:declaration 'DefaultMode' "'IsolatedProcess'");Error='TestExecutionPolicyInvalid'}
        @{Label='a default mode in another case';PrivateData=(& $script:declaration 'DefaultMode' "'ordered'");Error='TestExecutionPolicyInvalid'}
        @{Label='a non-text default reason';PrivateData=(& $script:declaration 'DefaultReason' '12345678901');Error='TestExecutionPolicyInvalid'}
        @{Label='a short default reason';PrivateData=(& $script:declaration 'DefaultReason' "'  nine chrs  '");Error='TestExecutionPolicyInvalid'}
        @{Label='a textual parallel count';PrivateData=(& $script:declaration 'MaxParallelCases' "'2'");Error='TestExecutionPolicyInvalid'}
        @{Label='too many parallel cases';PrivateData=(& $script:declaration 'MaxParallelCases' '33');Error='TestExecutionPolicyInvalid'}
        @{Label='no parallel case';PrivateData=(& $script:declaration 'MaxParallelCases' '0');Error='TestExecutionPolicyInvalid'}
        @{Label='non-hashtable cases';PrivateData=(& $script:declaration 'Cases' "'a'");Error='TestExecutionPolicyInvalid'}
        @{Label='an orphan override';PrivateData=(& $script:caseDeclaration '@{ Mode = ''Exclusive''; Reason = ''Long enough text'' }').Replace('@{ a = ','@{ z = ');Error='TestExecutionPolicyOrphan: z'}
        @{Label='an override in another case';PrivateData=(& $script:caseDeclaration '@{ Mode = ''Exclusive''; Reason = ''Long enough text'' }').Replace('@{ a = ','@{ A = ');Error='TestExecutionPolicyOrphan: A'}
        @{Label='a scalar case';PrivateData=(& $script:caseDeclaration "'Exclusive'");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='a case without mode';PrivateData=(& $script:caseDeclaration "@{ Reason = 'Long enough text' }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='a case without reason';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive' }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='an unknown case mode';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Parallel'; Reason = 'Long enough text' }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='a case mode in another case';PrivateData=(& $script:caseDeclaration "@{ Mode = 'exclusive'; Reason = 'Long enough text' }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='a non-text case reason';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 12345678901 }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='a short case reason';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = '  nine chrs  ' }");Error='TestExecutionPolicyCaseInvalid: a'}
        @{Label='an unknown case field';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 'Long enough text'; Retries = 2 }");Error='TestExecutionPolicyCaseFieldInvalid: a'}
        @{Label='a case field in another case';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 'Long enough text'; timeoutSeconds = 2 }");Error='TestExecutionPolicyCaseFieldInvalid: a'}
        @{Label='a zero timeout';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 'Long enough text'; TimeoutSeconds = 0 }");Error='TestExecutionPolicyTimeoutInvalid: a'}
        @{Label='an excessive timeout';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 'Long enough text'; TimeoutSeconds = 7201 }");Error='TestExecutionPolicyTimeoutInvalid: a'}
        @{Label='a textual timeout';PrivateData=(& $script:caseDeclaration "@{ Mode = 'Exclusive'; Reason = 'Long enough text'; TimeoutSeconds = '30' }");Error='TestExecutionPolicyTimeoutInvalid: a'}
    ) {
        {Get-QuietTestExecutionPolicy -ManifestPath (& $script:manifest $PrivateData) -CaseNames @('a')}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a manifest that is not valid UTF-8' {
        $path=[IO.Path]::Combine($TestDrive,'bad-'+[guid]::NewGuid().ToString('N')+'.psd1')
        # Valid data syntax with an invalid byte sequence inside a string: only the strict UTF-8 read rejects it.
        [IO.File]::WriteAllBytes($path,[byte[]](0x40,0x7B,0x20,0x41,0x20,0x3D,0x20,0x27,0xC3,0x28,0x27,0x20,0x7D))
        Import-PowerShellDataFile -LiteralPath $path|Should -Not -BeNullOrEmpty -Because 'the lenient reader accepts the file'
        {Get-QuietTestExecutionPolicy -ManifestPath $path -CaseNames @('a')}|Should -Throw
    }
}

Describe 'Get-QuietTestExecutionPlan' {
    BeforeEach {
        $policy=@{SchemaVersion=1;DefaultMode='Ordered';DefaultReason='Default reason text';MaxParallelCases=3;Cases=@{
            i1=@{Mode='IsolatedProcess';Reason='Independent case one';TimeoutSeconds=40}
            i2=@{Mode='IsolatedProcess';Reason='Independent case two'}
            i3=@{Mode='IsolatedProcess';Reason='Independent case three'}
            x=@{Mode='Exclusive';Reason='Needs the machine alone'}
            y=@{Mode='Exclusive';Reason='Needs the machine alone too'}
        }}
    }

    It 'groups only adjacent isolated cases and keeps every barrier' {
        $plan=Get-QuietTestExecutionPlan -CaseNames @('o1','i1','i2','x','i3','o2') -Policy $policy -MaxConcurrency 8
        $plan.SchemaVersion|Should -Be 1
        $plan.InternalConcurrency|Should -Be 1
        $plan.MaxConcurrency|Should -Be 3
        $plan.Cases|Should -Be 6
        @($plan.Stages|ForEach-Object {$_.Mode})|Should -Be @('Ordered','IsolatedProcess','Exclusive','IsolatedProcess','Ordered')
        @($plan.Stages[1].Cases|ForEach-Object {$_.Name})|Should -Be @('i1','i2')
        @($plan.Stages[1].Cases|ForEach-Object {$_.Index})|Should -Be @(1,2)
        $plan.Stages[1].Cases[0].Mode|Should -BeExactly 'IsolatedProcess'
        $plan.Stages[1].Cases[0].Reason|Should -BeExactly 'Independent case one'
        $plan.Stages[1].Cases[0].TimeoutSeconds|Should -Be 40
        $plan.Stages[1].Cases[1].TimeoutSeconds|Should -Be 300
        $plan.Stages[3].Cases[0].Index|Should -Be 4
        $plan.Stages[0].Cases[0].Reason|Should -BeExactly 'Default reason text'
        $plan.Stages[0].Cases[0].Mode|Should -BeExactly 'Ordered'
        $plan.Stages[4].Cases[0].Index|Should -Be 5
    }

    It 'opens with an isolated group and never groups exclusive or ordered cases' {
        $plan=Get-QuietTestExecutionPlan -CaseNames @('i1','i2','x','y','a','b') -Policy $policy -MaxConcurrency 2
        $plan.MaxConcurrency|Should -Be 2 -Because 'the caller budget is below the declared maximum'
        @($plan.Stages|ForEach-Object {$_.Mode})|Should -Be @('IsolatedProcess','Exclusive','Exclusive','Ordered','Ordered')
        @($plan.Stages|ForEach-Object {$_.Cases.Count})|Should -Be @(2,1,1,1,1)
    }

    It 'never groups consecutive ordered cases' {
        $plan=Get-QuietTestExecutionPlan -CaseNames @('a','b') -Policy $policy
        $plan.Stages|Should -HaveCount 2
        $plan.MaxConcurrency|Should -Be 1
    }

    It 'keeps a mode spelled in another case as a barrier' {
        $policy.Cases.i1.Mode='isolatedprocess';$policy.Cases.i2.Mode='isolatedprocess'
        $plan=Get-QuietTestExecutionPlan -CaseNames @('i1','i2','i3') -Policy $policy -MaxConcurrency 8
        @($plan.Stages|ForEach-Object {$_.Cases.Count})|Should -Be @(1,1,1)
    }

    It 'closes an isolated group at each barrier' {
        $plan=Get-QuietTestExecutionPlan -CaseNames @('i1','x','i2','i3','a','i1') -Policy $policy -MaxConcurrency 8
        @($plan.Stages|ForEach-Object {$_.Cases.Count})|Should -Be @(1,1,2,1,1)
        $plan.Stages[2].Cases|Should -BeOfType ([pscustomobject])
        @($plan.Stages[2].Cases|ForEach-Object {$_.Name})|Should -Be @('i2','i3')
    }

    It 'plans an empty selection' {
        $plan=Get-QuietTestExecutionPlan -CaseNames @() -Policy $policy
        $plan.Cases|Should -Be 0
        @($plan.Stages)|Should -HaveCount 0
    }
}

Describe 'Invoke-QuietTestCaseWorkers' {
    It 'runs bounded isolated workers and validates each terminal receipt' {
        $workspace=& $newWorkspace
        $cases=@((& $script:case 'pass [one]' 0),(& $script:case 'fail two' 1),(& $script:case 'silent three' 2),(& $script:case 'liar four' 3))
        $outcome=& $runCases $workspace $cases @{MaxConcurrency=2;SuiteName='Box';SkipTty=$true} "param(`$name,`$state,`$result) 'callback output'"
        $outcome.Failure|Should -BeNullOrEmpty
        $outcome.Results.Count|Should -Be 1 -Because 'callback output is discarded'
        $result=$outcome.Result
        @($result.Cases|ForEach-Object {$_.Name})|Should -Be @('pass [one]','fail two','silent three','liar four')
        @($result.Cases|ForEach-Object {$_.State})|Should -Be @('Passed','Failed','Failed','Failed')
        $result.Cases[1].Error|Should -BeExactly 'expected failure'
        $result.Cases[2].Error|Should -BeExactly 'TestCaseWorkerInfrastructure: TestCaseWorkerSummaryMissingOrOversized'
        $result.Cases[3].Error|Should -BeExactly 'TestCaseWorkerInfrastructure: TestCaseWorkerOutcomeMismatch'
        $result.MaxActive|Should -Be 2
        $result.MaxConcurrency|Should -Be 2
        $result.InternalConcurrency|Should -Be 1
        @($result.NotStarted)|Should -HaveCount 0
        $events=@($outcome.Shared.Events)
        @($events|Where-Object State -CEQ 'Running')|Should -HaveCount 4
        @($events|Where-Object State -CNE 'Running')|Should -HaveCount 4
        $directory=$result.Cases[0].RunDirectory
        $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('pass [one]'))).Substring(0,12).ToLowerInvariant()
        $directory|Should -BeExactly ([IO.Path]::Combine($outcome.Run,"core-cases/0000-$digest"))
        $arguments=& $script:arguments $directory
        @($arguments.Arguments)|Should -Be @('-NoProfile','-File',$worker,'-WorkspaceRoot',$workspace,'-RunDirectory',$directory,'-Suite','Box','-Case','pass `[one`]','-CaseWorker','-MaxConcurrency','1','-SkipTty')
        $arguments.WorkingDirectory.TrimEnd('\','/')|Should -BeExactly $workspace.TrimEnd('\','/')
        $outcome.Shared.Processes[0].Runner|Should -BeExactly ([IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'})))
        $first=$result.Cases[0]
        $first.ExecutionMode|Should -BeExactly 'IsolatedProcess'
        $first.InternalConcurrency|Should -Be 1
        $first.WorkerProcessId|Should -Be $arguments.ProcessId
        $first.StartedUtc|Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z' -Because 'times are round-trip ISO 8601'
        $first.FinishedUtc|Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        [DateTimeOffset]::Parse($first.FinishedUtc)|Should -BeGreaterOrEqual ([DateTimeOffset]::Parse($first.StartedUtc))
        $running=@($events|Where-Object {$_.Name -ceq 'pass [one]' -and $_.State -ceq 'Running'})[0].Result
        $running.WorkerProcessId|Should -Be $first.WorkerProcessId
        $running.RunDirectory|Should -BeExactly $directory
        $running.InternalConcurrency|Should -Be 1
        $terminal=@($events|Where-Object {$_.Name -ceq 'pass [one]' -and $_.State -ceq 'Passed'})[0].Result
        $terminal.Name|Should -BeExactly 'pass [one]'
        $receiptBytes=[IO.File]::ReadAllBytes([IO.Path]::Combine($directory,'case-result.json'))
        $receiptBytes[0]|Should -Be ([byte][char]'{') -Because 'the receipt is UTF-8 without a byte order mark'
        $receiptBytes[-1]|Should -Be 10 -Because 'the receipt ends with one LF'
        $receiptBytes[-2]|Should -Be ([byte][char]'}')
        $receipt=[Text.Encoding]::UTF8.GetString($receiptBytes)|ConvertFrom-Json
        $receipt.Name|Should -BeExactly 'pass [one]'
        $receipt.State|Should -BeExactly 'Passed'
        $receipt.ExecutionMode|Should -BeExactly 'IsolatedProcess'
        Test-Path -LiteralPath ([IO.Path]::Combine($directory,'case-result.json.tmp'))|Should -BeFalse
        & $released $outcome|Should -BeTrue
        $outcome.Shared.Waits.Count|Should -BeGreaterThan 0
        @($outcome.Shared.Waits|Sort-Object -Unique)|Should -Be @(50) -Because 'every pause between two passes lasts 50 ms'
    }

    It 'runs without a callback' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @((& $script:case 'pass alone' 0)) -NoCallback
        $outcome.Failure|Should -BeNullOrEmpty
        $outcome.Result.Cases[0].State|Should -BeExactly 'Passed'
    }

    It 'forwards the expected runtime identifier and accepts a worker that reports it' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @(& $script:case 'pass rid' 0) @{ExpectedRuntimeIdentifier='fixture-rid'}
        $outcome.Result.Cases[0].State|Should -BeExactly 'Passed'
        @((& $script:arguments $outcome.Result.Cases[0].RunDirectory).Arguments)[-2..-1]|Should -Be @('-ExpectedRuntimeIdentifier','fixture-rid')
        @((& $script:arguments $outcome.Result.Cases[0].RunDirectory).Arguments)|Should -Not -Contain '-SkipTty'
        (& $script:arguments $outcome.Result.Cases[0].RunDirectory).Suite|Should -BeExactly 'Core'
    }

    It 'rejects a worker reporting another runtime identifier' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @(& $script:case 'pass rid' 0) @{ExpectedRuntimeIdentifier='linux-arm64'}
        $outcome.Result.Cases[0].Error|Should -BeExactly 'TestCaseWorkerInfrastructure: TestCaseWorkerIdentityMismatch'
    }

    It 'rejects a worker whose summary <Label>' -ForEach @(
        @{Label='holds no suite';Spec=@{Override=@{Suites=@()}};Error='TestCaseWorkerSuiteCountInvalid'}
        @{Label='holds two suites';Spec=@{Suites2=$true};Error='TestCaseWorkerSuiteCountInvalid'}
        @{Label='holds two cases';Spec=@{Cases2=$true};Error='TestCaseWorkerSelectionMismatch'}
        @{Label='names another case';Spec=@{Override=@{'Suites.0.Cases.0.Name'='other'}};Error='TestCaseWorkerSelectionMismatch'}
        @{Label='names the case in another case';Spec=@{Override=@{'Suites.0.Cases.0.Name'='CUSTOM'}};Error='TestCaseWorkerSelectionMismatch'}
        @{Label='is not partial';Spec=@{Override=@{'Suites.0.Partial'=$false}};Error='TestCaseWorkerSelectionMismatch'}
        @{Label='is incomplete';Spec=@{Override=@{'Suites.0.Incomplete'=$true}};Error='TestCaseWorkerSelectionMismatch'}
        # Each outcome check is tested alone: every other count, state and exit code agrees with the altered field.
        @{Label='reports a skipped case';Spec=@{Override=@{'Suites.0.Cases.0.State'='Skipped';'Suites.0.Passed'=0;'Suites.0.Failed'=1;'State.Passed'=0;'State.Failed'=1;'State.State'='Failed'};Exit=1};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='reports a passed case in another case';Spec=@{Override=@{'Suites.0.Cases.0.State'='passed';'Suites.0.Passed'=0;'Suites.0.Failed'=1;'State.Passed'=0;'State.Failed'=1;'State.State'='Failed'};Exit=1};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='counts no passed case';Spec=@{Override=@{'Suites.0.Passed'=0;'State.Passed'=0}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='counts a failed case';Spec=@{Override=@{'Suites.0.Failed'=1;'State.Failed'=1}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='totals another passed count';Spec=@{Override=@{'State.Passed'=2}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='totals another failed count';Spec=@{Override=@{'State.Failed'=1}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='reports a failed state';Spec=@{Override=@{'State.State'='Failed'}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='reports a state in another case';Spec=@{Override=@{'State.State'='success'}};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='comes from a worker that exited with an error';Spec=@{Exit=1};Error='TestCaseWorkerOutcomeMismatch'}
        @{Label='names another process';Spec=@{Override=@{'State.ProcessId'=1}};Error='TestCaseWorkerIdentityMismatch'}
        @{Label='exceeds 4 MiB';Spec=@{PadTo=4194305};Error='TestCaseWorkerSummaryMissingOrOversized'}
        @{Label='is not JSON';Spec=@{Text='{broken'};Error='*'}
    ){
        $summary=& $summaryText $(if($Spec.Override){$Spec.Override}else{@{}})
        if($Spec.Suites2){$summary=$summary.Replace('"Suites":[','"Suites":[{"Partial":true,"Incomplete":false,"Passed":0,"Failed":0,"Cases":[]},')}
        # The extra case follows the expected one, so only the case count rejects it.
        if($Spec.Cases2){$summary=[regex]::Replace($summary,'("Cases":\[\{[^\]]*\})\]','$1,{"Name":"other","State":"Passed"}]')}
        if($Spec.Text){$summary=$Spec.Text}
        $workspace=& $newWorkspace @{custom=@{Summary=$summary;Exit=$(if($Spec.Exit){$Spec.Exit}else{0});PadTo=$(if($Spec.PadTo){$Spec.PadTo}else{0})}}
        $outcome=& $runCases $workspace @(& $script:case 'custom' 0)
        $outcome.Failure|Should -BeNullOrEmpty
        $outcome.Result.Cases[0].State|Should -BeExactly 'Failed'
        $outcome.Result.Cases[0].Error|Should -BeLike "TestCaseWorkerInfrastructure: $Error"
    }

    It 'accepts a summary of exactly 4 MiB' {
        $workspace=& $newWorkspace @{custom=@{Summary=(& $summaryText);PadTo=4194304}}
        $outcome=& $runCases $workspace @(& $script:case 'custom' 0)
        (Get-Item -LiteralPath ([IO.Path]::Combine($outcome.Result.Cases[0].RunDirectory,'summary.json'))).Length|Should -Be 4194304
        $outcome.Result.Cases[0].State|Should -BeExactly 'Passed'
    }
    It 'accepts a failed case whose summary agrees' {
        $override=@{'Suites.0.Cases.0.State'='Failed';'Suites.0.Cases.0.Error'='why';'Suites.0.Passed'=0;'Suites.0.Failed'=1;'State.Passed'=0;'State.Failed'=1;'State.State'='Failed'}
        $workspace=& $newWorkspace @{custom=@{Summary=(& $summaryText $override);Exit=1}}
        $outcome=& $runCases $workspace @(& $script:case 'custom' 0)
        $outcome.Result.Cases[0].State|Should -BeExactly 'Failed'
        $outcome.Result.Cases[0].Error|Should -BeExactly 'why'
    }

    It 'stops admission after the first failure, drains admitted cases and reports cases not started' {
        $workspace=& $newWorkspace
        $cases=@((& $script:case 'fail first' 0),(& $script:case 'wait second' 1),(& $script:case 'pass third' 2),(& $script:case 'pass fourth' 3))
        $outcome=& $runCases $workspace $cases @{MaxConcurrency=2;StopOnFirstFailure=$true}
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Result.Cases|ForEach-Object {$_.Name})|Should -Be @('fail first','wait second')
        @($outcome.Result.Cases|ForEach-Object {$_.State})|Should -Be @('Failed','Passed')
        $outcome.Result.NotStarted|Should -Be @('pass third','pass fourth')
        & $released $outcome|Should -BeTrue
    }

    It 'goes on after a failure without StopOnFirstFailure' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @((& $script:case 'fail first' 0),(& $script:case 'pass second' 1)) @{MaxConcurrency=1}
        @($outcome.Result.Cases|ForEach-Object {$_.State})|Should -Be @('Failed','Passed')
        $outcome.Result.MaxActive|Should -Be 1
    }

    It 'kills a worker tree that exceeds its timeout' {
        $workspace=& $newWorkspace
        # The timeout must leave the worker time to start and write its child's id: four cold pwsh start-ups measured
        # now, six seconds at least, follow the load of the machine and stay below the worker's 60 seconds.
        $startup=[Diagnostics.Stopwatch]::StartNew();& ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -NoProfile -NonInteractive -Command 'exit 0';$startup.Stop()
        $timeout=[Math]::Min(30,[Math]::Max(6,[int][Math]::Ceiling(4*$startup.Elapsed.TotalSeconds)))
        $outcome=& $runCases $workspace @(& $script:case 'tree case' 0 $timeout)
        $outcome.Result.Cases[0].State|Should -BeExactly 'Failed'
        $outcome.Result.Cases[0].Error|Should -BeExactly 'TestCaseWorkerTimeout'
        & $alive $outcome.Shared.Processes[0].Id|Should -BeFalse
        $childFile=[IO.Path]::Combine($outcome.Result.Cases[0].RunDirectory,'child.pid')
        [IO.File]::Exists($childFile)|Should -BeTrue -Because 'the worker started its child before the timeout'
        & $exited ([int][IO.File]::ReadAllText($childFile))|Should -BeTrue -Because 'the timeout kills the whole worker tree'
        & $released $outcome|Should -BeTrue
    }

    It 'stops and releases running workers when cancelled during the run' {
        $workspace=& $newWorkspace
        # Cancels once the second worker has started its own child process. Under PSMutant every worker runs this suite at
        # once, so the wait follows the load, up to 40 seconds: the scheduler blocks meanwhile, under a 60-second watchdog.
        $cancel="param(`$name,`$state,`$result,`$shared) if(`$state -ceq 'Running' -and `$name -ceq 'tree two'){`$file=[IO.Path]::Combine(`$result.RunDirectory,'child.pid');`$clock=[Diagnostics.Stopwatch]::StartNew();while(![IO.File]::Exists(`$file) -and `$clock.Elapsed.TotalSeconds -lt 40){Start-Sleep -Milliseconds 50};`$shared.Source.Cancel()}"
        $outcome=& $runCases $workspace @((& $script:case 'slow one' 0),(& $script:case 'tree two' 1),(& $script:case 'pass three' 2)) @{MaxConcurrency=2} $cancel
        $outcome.Failure|Should -Match 'cancel'
        $outcome.Shared.Processes.Count|Should -Be 2
        foreach($process in $outcome.Shared.Processes){& $alive $process.Id|Should -BeFalse}
        $childFile=[IO.Path]::Combine(@($outcome.Shared.Processes[1].Arguments)[6],'child.pid')
        [IO.File]::Exists($childFile)|Should -BeTrue -Because 'the second worker started its child within 40 seconds, before the cancel'
        & $exited ([int][IO.File]::ReadAllText($childFile))|Should -BeTrue -Because 'the cancel kills the whole worker tree'
        & $released $outcome|Should -BeTrue
    }

    It 'stops admission as soon as the token is cancelled' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @((& $script:case 'slow one' 0),(& $script:case 'slow two' 1)) @{MaxConcurrency=2} -CancelAfterRunning 1
        $outcome.Failure|Should -Match 'cancel'
        $outcome.Shared.Processes.Count|Should -Be 1 -Because 'no worker is admitted after cancellation'
    }

    It 'rejects <Label> before starting any worker' -ForEach @(
        @{Label='an ordered case';Cases={@([pscustomobject]@{Name='a';Index=0;Mode='Ordered';TimeoutSeconds=10})}}
        @{Label='an isolated mode in another case';Cases={@([pscustomobject]@{Name='a';Index=0;Mode='isolatedprocess';TimeoutSeconds=10})}}
        @{Label='a duplicate case';Cases={@((& $script:case 'a' 0),(& $script:case 'A' 1))}}
        @{Label='a zero timeout';Cases={@(& $script:case 'a' 0 0)}}
        @{Label='an excessive timeout';Cases={@(& $script:case 'a' 0 7201)}}
        @{Label='a negative index';Cases={@(& $script:case 'a' -1)}}
    ) {
        $run=[IO.Path]::Combine($TestDrive,'run-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        {Invoke-QuietTestCaseWorkers -WorkspaceRoot $TestDrive -RunDirectory $run -Cases (& $Cases) -WorkerPath $script:worker -Confirm:$false}|Should -Throw -ExpectedMessage 'TestCaseWorkerSelectionInvalid'
        @(Get-ChildItem -LiteralPath $run)|Should -HaveCount 0
    }

    It 'accepts the boundary timeouts and the first index' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @((& $script:case 'pass low' 0 1),(& $script:case 'pass high' 1 7200))
        # Both are admitted; a one-second case may still time out on a loaded machine.
        $outcome.Failure|Should -BeNullOrEmpty
        @($outcome.Result.Cases|ForEach-Object {$_.Name})|Should -Be @('pass low','pass high')
        $outcome.Result.Cases[1].State|Should -BeExactly 'Passed'
    }

    It 'refuses to reuse an existing case directory' {
        $workspace=& $newWorkspace
        $first=& $runCases $workspace @(& $script:case 'pass again' 0)
        $first.Result.Cases[0].State|Should -BeExactly 'Passed'
        $second=& $runCases $workspace @(& $script:case 'pass again' 0)
        $second.Failure|Should -BeExactly 'TestCaseWorkerDirectoryExists'
        $second.Shared.Processes.Count|Should -Be 0
    }

    It 'stops before admission when cancelled' {
        $run=[IO.Path]::Combine($TestDrive,'run-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        $source=[Threading.CancellationTokenSource]::new();$source.Cancel()
        {Invoke-QuietTestCaseWorkers -WorkspaceRoot $TestDrive -RunDirectory $run -Cases @(& $script:case 'pass' 0) -WorkerPath $script:worker -CancellationToken $source.Token -Confirm:$false}|Should -Throw
        @(Get-ChildItem -LiteralPath $run)|Should -HaveCount 0
    }

    It 'starts the shared test worker by default' {
        $workspace=& $newWorkspace
        $outcome=& $runCases $workspace @(& $script:case 'pass default' 0) @{WorkerPath=$null} -Substitute
        $outcome.Result.Cases[0].State|Should -BeExactly 'Failed'
        @($outcome.Shared.Processes[0].Arguments)[2]|Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetDirectoryName($schedulingModule.Path),'../Invoke-TestWorker.ps1'))
    }

    It 'describes the WhatIf operation and its run directory' {
        $pwsh=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
        $command="Import-Module '$($schedulingModule.Path.Replace("'","''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietTestCaseWorkers -WorkspaceRoot 'fixture-root' -RunDirectory 'fixture-run' -Cases @([pscustomobject]@{Name='a';Index=0;Mode='IsolatedProcess';TimeoutSeconds=10}) -WhatIf"
        $output=& $pwsh -NoProfile -NonInteractive -Command $command 2>&1|Out-String
        $output|Should -Match 'Run explicitly isolated test cases with bounded child workers'
        $output|Should -Match 'fixture-run'
    }

    It 'starts nothing under WhatIf' {
        $run=[IO.Path]::Combine($TestDrive,'run-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($run)
        $result=Invoke-QuietTestCaseWorkers -WorkspaceRoot $TestDrive -RunDirectory $run -Cases @(& $script:case 'pass' 0) -WorkerPath $script:worker -WhatIf
        $result|Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $run)|Should -HaveCount 0
    }
}

Describe 'Invoke-QuietTestCaseWorkers in process' {
    # The runs above go through a watchdog runspace, which coverage does not measure. These run the scheduler and its
    # real adapters in the test process; every case has its own short timeout, so none can hang the run.
    BeforeAll {
        $script:runHere={param([string]$Workspace,[object[]]$Cases,[hashtable]$Options=@{})
            $run=[IO.Path]::Combine($Workspace,'run')
            [void][IO.Directory]::CreateDirectory($run)
            $parameters=@{WorkspaceRoot=$Workspace;RunDirectory=$run;Cases=$Cases;WorkerPath=$worker;Confirm=$false}+$Options
            Invoke-QuietTestCaseWorkers @parameters
        }
    }

    It 'validates every terminal receipt and reports each case' {
        $workspace=& $newWorkspace @{suites=@{Summary=(& $summaryText @{Suites=@()})};other=@{Summary=(& $summaryText @{'Suites.0.Cases.0.Name'='else'})};identity=@{Summary=(& $summaryText @{'State.ProcessId'=1})}}
        $cases=@((& $script:case 'pass one' 0 30),(& $script:case 'fail two' 1 30),(& $script:case 'silent three' 2 30),(& $script:case 'liar four' 3 30),(& $script:case 'suites' 4 30),(& $script:case 'other' 5 30),(& $script:case 'identity' 6 30))
        $script:caseEvents=[Collections.Generic.List[string]]::new()
        $result=& $script:runHere $workspace $cases @{MaxConcurrency=3;SkipTty=$true;ExpectedRuntimeIdentifier='fixture-rid';OnCase={param($Name,$State,$Result) $script:caseEvents.Add("$Name|$State")}}
        @($result.Cases.State)|Should -Be @('Passed','Failed','Failed','Failed','Failed','Failed','Failed')
        @($result.Cases.Error)[2..6]|Should -Be @('TestCaseWorkerInfrastructure: TestCaseWorkerSummaryMissingOrOversized','TestCaseWorkerInfrastructure: TestCaseWorkerOutcomeMismatch','TestCaseWorkerInfrastructure: TestCaseWorkerSuiteCountInvalid','TestCaseWorkerInfrastructure: TestCaseWorkerSelectionMismatch','TestCaseWorkerInfrastructure: TestCaseWorkerIdentityMismatch')
        @($script:caseEvents|Where-Object {$_ -like '*|Running'})|Should -HaveCount 7
        [IO.File]::Exists([IO.Path]::Combine($result.Cases[0].RunDirectory,'case-result.json'))|Should -BeTrue
    }

    It 'rejects a worker reporting the runtime identifier in another case' {
        $workspace=& $newWorkspace
        $result=& $script:runHere $workspace @(& $script:case 'pass rid' 0 30) @{ExpectedRuntimeIdentifier='FIXTURE-RID'}
        $result.Cases[0].Error|Should -BeExactly 'TestCaseWorkerInfrastructure: TestCaseWorkerIdentityMismatch'
    }

    It 'pauses for the duration it is given' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        & $script:schedulingModule {Wait-QuietTestCasePoll -Milliseconds 60}
        $clock.ElapsedMilliseconds|Should -BeGreaterOrEqual 45
    }

    It 'stops admission after the first failure and reports the cases not started' {
        $workspace=& $newWorkspace
        $result=& $script:runHere $workspace @((& $script:case 'fail first' 0 30),(& $script:case 'pass later' 1 30)) @{MaxConcurrency=1;StopOnFirstFailure=$true}
        @($result.Cases.Name)|Should -Be @('fail first')
        @($result.NotStarted)|Should -Be @('pass later')
    }

    It 'kills a worker that exceeds its timeout' {
        $workspace=& $newWorkspace
        $result=& $script:runHere $workspace @(& $script:case 'slow one' 0 2)
        $result.Cases[0].State|Should -BeExactly 'Failed'
        $result.Cases[0].Error|Should -BeExactly 'TestCaseWorkerTimeout'
        Get-Process -Id $result.Cases[0].WorkerProcessId -ErrorAction SilentlyContinue|Should -BeNullOrEmpty
    }

    It 'stops and releases a running worker when cancelled' {
        $workspace=& $newWorkspace
        $script:cancellation=[Threading.CancellationTokenSource]::new()
        $script:startedWorker=0
        try{
            $failure=try{& $script:runHere $workspace @(& $script:case 'slow one' 0 60) @{CancellationToken=$script:cancellation.Token;OnCase={param($Name,$State,$Result) if($State -ceq 'Running'){$script:startedWorker=$Result.WorkerProcessId;$script:cancellation.Cancel()}}};$null}catch{$_}
        }finally{$script:cancellation.Dispose()}
        $failure.Exception.GetBaseException()|Should -BeOfType ([OperationCanceledException])
        Get-Process -Id $script:startedWorker -ErrorAction SilentlyContinue|Should -BeNullOrEmpty
    }

    It 'refuses to reuse an existing case directory' {
        $workspace=& $newWorkspace
        $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('pass one'))).Substring(0,12).ToLowerInvariant()
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace,'run',"core-cases/0000-$digest"))
        {& $script:runHere $workspace @(& $script:case 'pass one' 0 30)}|Should -Throw -ExpectedMessage 'TestCaseWorkerDirectoryExists'
    }
}

Describe 'Get-QuietTestCaseRunner' {
    It 'names the PowerShell executable of <Platform>' -ForEach @(@{ Platform = 'Windows'; Name = 'pwsh.exe' }, @{ Platform = 'Linux'; Name = 'pwsh' }) {
        Invoke-QuietTestAsPlatform -Module $script:schedulingModule -Platform $Platform -ScriptBlock { & $script:schedulingModule { Get-QuietTestCaseRunner } } | Should -BeExactly ([IO.Path]::Combine($PSHOME, $Name))
    }
}
