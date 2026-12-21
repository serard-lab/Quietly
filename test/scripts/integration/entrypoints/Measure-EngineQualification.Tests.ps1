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

    It 'refuses a run directory that already holds a file' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:out,'previous.json')) '{}'
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-RunDirectory',$script:out,'-ToolsDirectory',$script:tools,'-Offline')
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match 'EngineRunDirectoryNotEmpty'
        [IO.Directory]::Exists($script:tools)|Should -BeFalse
    }
}
