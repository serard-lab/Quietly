#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Measure-EngineQualification.ps1')
    # Every file below the fixture, with its hash: a refused or previewed run leaves this text unchanged.
    $script:snapshot={param([string]$Root)@(Get-ChildItem -LiteralPath $Root -Recurse -Force|Sort-Object FullName|ForEach-Object {$_.FullName+'='+$(if($_.PSIsContainer){'dir'}else{(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash})}) -join ';'}
    $script:run={param([string[]]$Arguments)
        $result=Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList $Arguments -Environment @{NO_COLOR='1'} -TimeoutSeconds 300
        [pscustomobject]@{ExitCode=$result.ExitCode;Text=(($result.Output+$result.Error) -replace '\s+',' ')}
    }
}

Describe 'Measure-EngineQualification entry point' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'README.md')) 'fixture'
        $script:tools=[IO.Path]::Combine($script:workspace,'tools')
        $script:out=[IO.Path]::Combine($script:workspace,'out')
    }

    It 'previews without creating a run directory or a tool cache' {
        $before=& $script:snapshot $script:workspace
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-Measure','Coverage,Mutation','-RunDirectory',$script:out,'-ToolsDirectory',$script:tools,'-WhatIf')
        $result.ExitCode|Should -Be 0 -Because $result.Text
        $result.Text|Should -Match 'What if: .*Execute automation: Measure-EngineQualification'
        (& $script:snapshot $script:workspace)|Should -BeExactly $before
        [IO.Directory]::Exists([IO.Path]::Combine($script:workspace,'artifacts'))|Should -BeFalse
    }

    It 'refuses <Case> before any tool, process or write' -ForEach @(
        @{Case='a selection without mutation';Arguments=@('-Mutate','**/A.cs');Pattern='EngineMutateRequiresMutation'}
        @{Case='an unknown measure in a comma list';Arguments=@('-Measure','Coverage,Speed');Pattern='Speed'}
        @{Case='a batch without its count';Arguments=@('-Measure','Mutation','-Batch','1');Pattern='EngineBatchIncomplete'}
        @{Case='a merge beside a measurement option';Arguments=@('-Merge','batches','-Measure','Mutation','-Offline');Pattern='EngineMergeConflictsWithMeasure: Measure, ToolsDirectory, Offline'}
        @{Case='a reuse without its batch';Arguments=@('-Measure','Mutation','-Reuse','previous');Pattern='EngineReuseRequiresBatch'}
        @{Case='a reuse of a coverage';Arguments=@('-Batch','1','-BatchCount','2','-Reuse','previous');Pattern='EngineReuseRequiresBatch'}
        @{Case='a reuse beside a campaign option';Arguments=@('-Measure','Mutation','-Batch','1','-BatchCount','2','-Reuse','previous','-Offline');Pattern='EngineReuseConflictsWithMeasure: ToolsDirectory, Offline'}
        @{Case='a GitHub output without a reuse';Arguments=@('-OutputPath','outputs');Pattern='EngineOutputPathRequiresReuse'}
        @{Case='the pending batches of a plan without a merge';Arguments=@('-Measure','Mutation','-Batch','1','-BatchCount','2','-Pending','[1]');Pattern='EnginePendingRequiresMerge'}
    ) {
        $before=& $script:snapshot $script:workspace
        $result=& $script:run (@('-WorkspaceRoot',$script:workspace,'-RunDirectory',$script:out,'-ToolsDirectory',$script:tools)+$Arguments)
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match $Pattern
        (& $script:snapshot $script:workspace)|Should -BeExactly $before
    }

    It 'fails offline on an empty tool cache with the cache code, after creating only its run directory' {
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-RunDirectory',$script:out,'-ToolsDirectory',$script:tools,'-Offline')
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match 'ProfilerOfflineCacheMiss'
        @(Get-ChildItem -LiteralPath $script:out -Force).Count|Should -Be 0
        [IO.File]::Exists([IO.Path]::Combine($script:tools,'coverlet.console','coverlet.console.10.1.1.nupkg'))|Should -BeFalse
    }

    It 'merges the batch reports of the checkout into one report, and appends it to the summary file, <Case>' -ForEach @(
        @{Case='without a target';Survived=0;Target=@();ExitCode=0;Gate=$null}
        @{Case='with a target it meets';Survived=0;Target=@('-Target','100');ExitCode=0;Gate='Target 100 %: met.'}
        @{Case='with a target it misses, then fails';Survived=1;Target=@('-Target','99.5');ExitCode=1;Gate='Target 99.5 %: not met: killed mutants 80 %.'}
    ) {
        $git={param([string[]]$Arguments)$output=& git -C $script:workspace -c user.name=fixture -c user.email=fixture@example.invalid -c core.autocrlf=false @Arguments 2>&1;if($LASTEXITCODE){throw ($output -join "`n")};$output}
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','A.cs')) ('x'*20)
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','Sub','B.cs')) ('x'*10)
        $null=& $git @('init','-q')
        $null=& $git @('add','-A')
        $null=& $git @('commit','-q','-m','fixture')
        $revision=[string](& $git @('rev-parse','HEAD'))
        $batches=[IO.Path]::Combine($TestDrive,'batches-'+[guid]::NewGuid().ToString('N'))
        $index=0
        foreach($file in 'src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Sub/B.cs'){
            $index++
            $survivors=if($index -eq 2){$Survived}else{0}
            $report=[ordered]@{SchemaVersion=1;Revision=$revision;Dirty=$false;Host='win-x64';Tools=[ordered]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'}
                Batch=[ordered]@{Index=$index;Count=2;Files=@($file)};Coverage=$null
                Mutation=[ordered]@{Outcome='Success';ProcessOutcome='Success';Concurrency=4;Mutation=[ordered]@{Counts=[ordered]@{Killed=2;Survived=$survivors;NoCoverage=0;Timeout=0;CompileError=0;RuntimeError=0;Ignored=0;Pending=0};Total=2+$survivors;Files=@($file);Undetected=@()}}}
            $null=New-QuietTestFile ([IO.Path]::Combine($batches,'batch'+$index,'engine-qualification.json')) (ConvertTo-Json -InputObject $report -Depth 10)
        }
        $summary=[IO.Path]::Combine($TestDrive,'summary-'+[guid]::NewGuid().ToString('N')+'.md')
        $null=New-QuietTestFile $summary "previous`n"
        $result=& $script:run (@('-WorkspaceRoot',$script:workspace,'-Merge',$batches,'-RunDirectory',$script:out,'-SummaryPath',$summary)+$Target)
        $result.ExitCode|Should -Be $ExitCode -Because $result.Text
        $json=[IO.File]::ReadAllText([IO.Path]::Combine($script:out,'engine-qualification.json'))|ConvertFrom-Json
        $json.Mutation.Mutation.Total|Should -Be (4+$Survived)
        $json.Mutation.Mutation.StrykerScore|Should -Be $(if($Survived){80}else{100})
        $text=[IO.File]::ReadAllText($summary)
        $text|Should -Match '\Aprevious\n# Engine coverage and mutation\n'
        $text|Should -Match 'Selection: every engine source, merged from 2 batches\. Process: Success\.'
        [IO.Directory]::Exists($script:tools)|Should -BeFalse -Because 'a merge downloads no tool'
        if($Gate){$text.EndsWith("`n"+$Gate+"`n")|Should -BeTrue -Because $text}else{$text|Should -Not -Match 'Target'}
        # The error view wraps a long message to the console width, with a '| ' prefix on each line: compare without them.
        $compact=$result.Text -replace '[\s|]',''
        if($ExitCode){$compact|Should -Match ([regex]::Escape((('EngineQualificationBelowTarget: '+$Gate) -replace '\s','')))}else{$compact|Should -Not -Match 'EngineQualificationBelowTarget'}
    }

    It 'merges, after a rerun, the report that the plan of this attempt names for each batch' {
        $git={param([string[]]$Arguments)$output=& git -C $script:workspace -c user.name=fixture -c user.email=fixture@example.invalid -c core.autocrlf=false @Arguments 2>&1;if($LASTEXITCODE){throw ($output -join "`n")};$output}
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','A.cs')) ('x'*20)
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','Sub','B.cs')) ('x'*10)
        $null=& $git @('init','-q')
        $null=& $git @('add','-A')
        $null=& $git @('commit','-q','-m','fixture')
        $revision=[string](& $git @('rev-parse','HEAD'))
        $batches=[IO.Path]::Combine($TestDrive,'batches-'+[guid]::NewGuid().ToString('N'))
        # Batch 1 has the report of a job of the first attempt, with 2 kills, and the one the plan restores now, with 5.
        $report={param([int]$Index,[string]$File,[int]$Killed,[bool]$Planned)
            $value=[ordered]@{SchemaVersion=1;Revision=$revision;Dirty=$false;Host='win-x64';Tools=[ordered]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'}
                Batch=[ordered]@{Index=$Index;Count=2;Files=@($File)};Planned=$Planned;Coverage=$null
                Mutation=[ordered]@{Outcome='Success';ProcessOutcome='Success';Concurrency=4;Mutation=[ordered]@{Counts=[ordered]@{Killed=$Killed;Survived=0;NoCoverage=0;Timeout=0;CompileError=0;RuntimeError=0;Ignored=0;Pending=0};Total=$Killed;Files=@($File);Undetected=@()}}}
            ConvertTo-Json -InputObject $value -Depth 10
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($batches,'serard-lab-quietly-engine-mutation-Windows-batch1','engine-qualification.json')) (& $report 1 'src/Core/src/Quietly/engine/A.cs' 2 $false)
        $null=New-QuietTestFile ([IO.Path]::Combine($batches,'serard-lab-quietly-engine-mutation-Windows-batch-reused','batch-1','engine-qualification.json')) (& $report 1 'src/Core/src/Quietly/engine/A.cs' 5 $true)
        $null=New-QuietTestFile ([IO.Path]::Combine($batches,'serard-lab-quietly-engine-mutation-Windows-batch2','engine-qualification.json')) (& $report 2 'src/Core/src/Quietly/engine/Sub/B.cs' 2 $false)
        $merge=@('-WorkspaceRoot',$script:workspace,'-Merge',$batches)
        $planned=& $script:run ($merge+@('-RunDirectory',$script:out,'-Pending','[2]','-Target','100'))
        $planned.ExitCode|Should -Be 0 -Because $planned.Text
        ([IO.File]::ReadAllText([IO.Path]::Combine($script:out,'engine-qualification.json'))|ConvertFrom-Json).Mutation.Mutation.Total|Should -Be 7 -Because 'batch 1 is read from the plan and batch 2 from its job'
        # Without the batches that the plan left, both reports of batch 1 count.
        $every=[IO.Path]::Combine($script:workspace,'every')
        $refused=& $script:run ($merge+@('-RunDirectory',$every))
        $refused.ExitCode|Should -Not -Be 0
        $refused.Text|Should -Match 'EngineMergeBatchDuplicate: 1'
        [IO.Directory]::Exists($every)|Should -BeFalse
        $invalid=& $script:run ($merge+@('-RunDirectory',$every,'-Pending','[3]'))
        $invalid.ExitCode|Should -Not -Be 0
        $invalid.Text|Should -Match 'EngineMergePendingInvalid: \[3\]'
        [IO.Directory]::Exists($every)|Should -BeFalse
    }

    It 'reuses the previous report of a batch until an input of the campaign changes' {
        $git={param([string[]]$Arguments)$output=& git -C $script:workspace -c user.name=fixture -c user.email=fixture@example.invalid -c core.autocrlf=false @Arguments 2>&1;if($LASTEXITCODE){throw ($output -join "`n")};$output}
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','A.cs')) ('x'*20)
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','B.cs')) ('x'*10)
        $null=& $git @('init','-q')
        $null=& $git @('add','-A')
        $null=& $git @('commit','-q','-m','fixture')
        $library=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib','EngineQualification.psm1')
        $inputs=& pwsh -NoProfile -Command "Import-Module '$library' -DisableNameChecking; Get-QuietEngineMutationInputs -WorkspaceRoot '$script:workspace' -BatchCount 2 -Concurrency 4"
        $inputs|Should -Match '\A[0-9A-F]{64}\z'
        $file='src/Core/src/Quietly/engine/A.cs'
        $report=[ordered]@{SchemaVersion=1;Revision='old111';Dirty=$false;Host='win-x64';StartedUtc=[DateTime]::UtcNow.ToString('o');Batch=[ordered]@{Index=1;Count=2;Files=@($file)};MutationInputs=$inputs
            Mutation=[ordered]@{Outcome='Success';ProcessOutcome='Success';Partial=$true;Concurrency=4;Mutation=[ordered]@{Counts=[ordered]@{Killed=2;Survived=0;NoCoverage=0;Timeout=0;CompileError=0;RuntimeError=0;Ignored=0;Pending=0};Total=2;OutOfSelection=0;Files=@($file);StrykerScore=100;KilledPercent=100;Undetected=@()}}}
        $previous=[IO.Path]::Combine($TestDrive,'previous-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($previous,'engine-qualification.json')) (ConvertTo-Json -InputObject $report -Depth 10)
        $outputs=[IO.Path]::Combine($TestDrive,'outputs-'+[guid]::NewGuid().ToString('N'))
        $summary=[IO.Path]::Combine($TestDrive,'summary-'+[guid]::NewGuid().ToString('N')+'.md')
        $arguments=@('-WorkspaceRoot',$script:workspace,'-Measure','Mutation','-Batch','1','-BatchCount','2','-Concurrency','4','-Reuse',$previous,'-OutputPath',$outputs,'-SummaryPath',$summary,'-Target','100')
        # A new commit that leaves the campaign alone keeps the report.
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'README.md')) 'changed'
        $null=& $git @('commit','-q','-a','-m','unrelated')
        $result=& $script:run ($arguments+@('-RunDirectory',$script:out))
        $result.ExitCode|Should -Be 0 -Because $result.Text
        [IO.File]::ReadAllText($outputs)|Should -BeExactly "reused=true`n"
        $json=[IO.File]::ReadAllText([IO.Path]::Combine($script:out,'engine-qualification.json'))|ConvertFrom-Json
        $json.Revision|Should -BeExactly ([string](& $git @('rev-parse','HEAD')))
        $json.Reused.Revision|Should -BeExactly 'old111'
        $text=[IO.File]::ReadAllText($summary)
        $text|Should -Match '(?m)^No mutant ran in this run: '
        $text.EndsWith("`nTarget 100 %: met.`n")|Should -BeTrue -Because $text
        $report.Host=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        $null=New-QuietTestFile ([IO.Path]::Combine($previous,'engine-qualification.json')) (ConvertTo-Json -InputObject $report -Depth 10)
        $planFile=$outputs+'.matrix'
        $matrix=@('-WorkspaceRoot',$script:workspace,'-Measure','Mutation','-PlanBatches','-BatchCount','2','-Concurrency','4','-Reuse',$previous,'-OutputPath',$planFile)
        $planned=& $script:run ($matrix+@('-RunDirectory',($script:out+'-matrix')))
        $planned.ExitCode|Should -Be 0 -Because $planned.Text
        [IO.File]::ReadAllText($planFile)|Should -BeExactly "pending=[2]`nreused_count=1`n"
        $restored=[IO.File]::ReadAllText([IO.Path]::Combine($script:out+'-matrix','batch-1','engine-qualification.json'))|ConvertFrom-Json
        $restored.Planned|Should -BeTrue -Because 'the merge tells the report of a plan from the report of a batch job'
        $json.Planned|Should -BeFalse -Because 'the job of the batch restored the first report'
        # An engine source of the other batch changes the inputs of this one too.
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine','B.cs')) ('y'*10)
        $again=[IO.Path]::Combine($script:workspace,'again')
        $result=& $script:run ($arguments+@('-RunDirectory',$again))
        $result.ExitCode|Should -Be 0 -Because $result.Text
        $result.Text|Should -Match 'an input of the campaign changed'
        [IO.File]::ReadAllText($outputs)|Should -BeExactly "reused=true`nreused=false`n"
        [IO.Directory]::Exists($again)|Should -BeFalse
        [IO.File]::ReadAllText($summary)|Should -BeExactly $text
        [IO.Directory]::Exists([IO.Path]::Combine($script:workspace,'.cache'))|Should -BeFalse -Because 'a reuse downloads no tool'
    }

    It 'joins the coverage of two hosts into one report, <Case>' -ForEach @(
        @{Case='covered in full by the union, with a target it meets';LinuxHits=1;ExitCode=0;Gate='Target 100 %: met.'}
        @{Case='with a line no host covered, then fails its target';LinuxHits=0;ExitCode=1;Gate='Target 100 %: not met: lines 66.67 %.'}
    ) {
        $git={param([string[]]$Arguments)$output=& git -C $script:workspace -c user.name=fixture -c user.email=fixture@example.invalid -c core.autocrlf=false @Arguments 2>&1;if($LASTEXITCODE){throw ($output -join "`n")};$output}
        $null=& $git @('init','-q')
        $null=& $git @('add','-A')
        $null=& $git @('commit','-q','-m','fixture')
        $revision=[string](& $git @('rev-parse','HEAD'))
        $hosts=[IO.Path]::Combine($TestDrive,'hosts-'+[guid]::NewGuid().ToString('N'))
        # Each host covers its own platform line; line 1 runs on both.
        foreach($entry in @(@{Name='win-x64';Lines=[ordered]@{'1'=1;'2'=1;'3'=0}},@{Name='linux-x64';Lines=[ordered]@{'1'=1;'2'=0;'3'=$LinuxHits}})){
            $directory=[IO.Path]::Combine($hosts,'serard-lab-quietly-engine-coverage-host-'+$entry.Name)
            $report=[ordered]@{SchemaVersion=1;Revision=$revision;Dirty=$false;Host=$entry.Name;Tools=[ordered]@{Coverlet='coverlet.console 10.1.1';Stryker=$null};Batch=$null;Mutation=$null
                Coverage=[ordered]@{Outcome='Success';Modes=@([ordered]@{Name='default';Outcome='Success';Passed=1;Failed=0;FailedCases=@();Summary=$true});Points='coverage/points.json'}}
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,'engine-qualification.json')) (ConvertTo-Json -InputObject $report -Depth 10)
            $points=[ordered]@{SchemaVersion=1;Files=[ordered]@{'src/Core/src/Quietly/engine/A.cs'=[ordered]@{Lines=$entry.Lines;Branches=[ordered]@{}}}}
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,'coverage','points.json')) (ConvertTo-Json -InputObject $points -Depth 10)
        }
        $summary=[IO.Path]::Combine($TestDrive,'summary-'+[guid]::NewGuid().ToString('N')+'.md')
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-Merge',$hosts,'-RunDirectory',$script:out,'-SummaryPath',$summary,'-Target','100')
        $result.ExitCode|Should -Be $ExitCode -Because $result.Text
        $json=[IO.File]::ReadAllText([IO.Path]::Combine($script:out,'engine-qualification.json'))|ConvertFrom-Json
        $json.Coverage.Coverage.LinesValid|Should -Be 3
        $json.Coverage.Coverage.LinesCovered|Should -Be (2+$LinuxHits)
        [IO.File]::Exists([IO.Path]::Combine($script:out,'coverage','points.json'))|Should -BeTrue
        $text=[IO.File]::ReadAllText($summary)
        $text|Should -Match '(?m)^\| linux-x64 default \| Success \| 1 \| 0 \|$'
        $text.EndsWith("`n"+$Gate+"`n")|Should -BeTrue -Because $text
        [IO.Directory]::Exists($script:tools)|Should -BeFalse -Because 'a merge downloads no tool'
    }

    It 'refuses a run directory that already holds a file' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:out,'previous.json')) '{}'
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-RunDirectory',$script:out,'-ToolsDirectory',$script:tools,'-Offline')
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match 'EngineRunDirectoryNotEmpty'
        [IO.Directory]::Exists($script:tools)|Should -BeFalse
    }
}
