#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-ScriptsMutation.ps1')
    $tools=[IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'.cache','test-tools')
    $available=[IO.File]::Exists([IO.Path]::Combine($tools,'Pester','Pester.psd1')) -and [IO.File]::Exists([IO.Path]::Combine($tools,'PSMutant','PSMutant.psd1'))
    $operators=@('ArithmeticOperator','BinaryOperator','BitwiseOperator','BooleanLiteral','CaseSensitivity','ComparisonOperator','ConditionalBoundary','ConditionForcing','NegationRemoval','NumberBoundary','NumberLiteral','ReturnValue','StringLiteral','StringOperatorRemoval')
    $library=@'
function Get-Sign {
    param([int]$Value)
    if($Value -gt 0){return 'positive'}
    if($Value -lt 0){return 'negative'}
    'zero'
}
Export-ModuleMember -Function Get-Sign
'@
    # Each test imports its module from the tree it lies in, so PSMutant's sandbox copy runs the mutated module.
    $import={param([string]$Name)"BeforeAll { Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','..','..','..','scripts','lib','$Name.psm1')) -Force -DisableNameChecking -ErrorAction Stop }`n"}
    $cases="@(@{Value=1;Expected='positive'},@{Value=7;Expected='positive'},@{Value=0;Expected='zero'},@{Value=-1;Expected='negative'},@{Value=-7;Expected='negative'})"
    $bodies=@{
        Strong="Describe 'Get-Sign' { It 'classifies <Value>' -ForEach $cases { Get-Sign `$Value | Should -BeExactly `$Expected } }`n"
        Weak="Describe 'Get-Sign' { It 'classifies 5' { Get-Sign 5 | Should -BeExactly 'positive' } }`n"
        Failing="Describe 'Get-Sign' { It 'is wrong' { Get-Sign 5 | Should -BeExactly 'zero' } }`n"
        # Every mutant pays four seconds, so a short deadline stops the campaign part way.
        Slow="BeforeAll { Start-Sleep -Seconds 4 }`nDescribe 'Get-Sign' { It 'classifies <Value>' -ForEach $cases { Get-Sign `$Value | Should -BeExactly `$Expected } }`n"
    }
    # A workspace whose modules share the Sign library and differ by their tests; Strong's tests read build/pins.json.
    $newWorkspace={param([string[]]$Names,[scriptblock]$Edit={})
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $tests=[ordered]@{}
        foreach($name in $Names){
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib',"$name.psm1")) $library
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'test','scripts','unit','lib',"$name.Tests.ps1")) ((& $import $name)+$bodies[$name])
            $tests["scripts/lib/$name.psm1"]=@("test/scripts/unit/lib/$name.Tests.ps1")
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','pins.json')) "{}`n"
        $document=[ordered]@{
            mutate=@($Names|ForEach-Object {"scripts/lib/$_.psm1"});tests=$tests;operators=$operators;sandboxSubtrees=@('scripts','test/scripts','.wsl')
            coveredLinesOnly=$true;thresholds=[ordered]@{high=100;low=100;break=100};reportPath='artifacts/script-mutation/report.json'
            '_inputs'=[ordered]@{}
        }
        if($Names -ccontains 'Strong'){$document['_inputs']['scripts/lib/Strong.psm1']=@('build/**')}
        & $Edit $document
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'test','scripts','psmutant.config.json')) (ConvertTo-Json -InputObject $document -Depth 6)
        $root
    }
    # The cache lives under the fixture workspace and the tools come from the repository cache. The campaign's
    # temporary directory lies under this test run's own, which its runner already excludes from Defender: the nested
    # campaign never changes the Defender preferences.
    $run={param([string]$Workspace,[string[]]$Arguments=@(),[string]$RunName='run')
        $runDirectory=[IO.Path]::Combine($Workspace,$RunName)
        $workers=if($Arguments -ccontains '-Workers'){@()}else{@('-Workers','2')}
        $outcome=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$Workspace,'-ToolsDirectory',$tools,'-RunDirectory',$runDirectory,'-CacheDirectory',[IO.Path]::Combine($Workspace,'cache'),'-Headless','-Offline','-Seed','4242')+$workers+@('-NoDefenderExclusion')+$Arguments) -TimeoutSeconds 900
        $reportPath=[IO.Path]::Combine($runDirectory,'report.json')
        $outcome|Add-Member -NotePropertyName RunDirectory -NotePropertyValue $runDirectory
        $outcome|Add-Member -NotePropertyName Report -NotePropertyValue $(if([IO.File]::Exists($reportPath)){Get-Content -LiteralPath $reportPath -Raw|ConvertFrom-Json}else{$null})
        $outcome|Add-Member -NotePropertyName Status -NotePropertyValue $(if([IO.File]::Exists([IO.Path]::Combine($runDirectory,'status.json'))){Get-Content -LiteralPath ([IO.Path]::Combine($runDirectory,'status.json')) -Raw|ConvertFrom-Json}else{$null})
        $outcome|Add-Member -NotePropertyName Log -NotePropertyValue ($outcome.Output+$outcome.Error+$(if([IO.File]::Exists([IO.Path]::Combine($runDirectory,'worker.stdout.log'))){[IO.File]::ReadAllText([IO.Path]::Combine($runDirectory,'worker.stdout.log'))}))
        $outcome
    }
    $file={param($Outcome,[string]$Name) @($Outcome.Report.perFile|Where-Object file -CEQ "scripts/lib/$Name.psm1")[0]}
    $slots={param([string]$Workspace) $cache=[IO.Path]::Combine($Workspace,'cache');@(if([IO.Directory]::Exists($cache)){[IO.Directory]::GetDirectories($cache)})}
}

Describe 'Invoke-ScriptsMutation.ps1' {
    BeforeEach {
        if(!$available){Set-ItResult -Skipped -Because 'the pinned Pester and PSMutant are not cached (run Initialize-TestTools.ps1)'}
    }

    It 'kills every mutant with a strong test and reports the survivors of a weak one' {
        # The one test of Weak never passes 0, so this mutant survives: declared, it is listed as Survived but not counted.
        $workspace=& $newWorkspace @('Strong','Weak') {param($d) $d.equivalents=[ordered]@{'scripts/lib/Weak.psm1:Get-Sign:-gt -> -ge'='Fixture declaration: the only test of Weak never reaches zero.'}}
        $outcome=& $run $workspace
        $outcome.ExitCode|Should -Be 1 -Because 'the weak module is below 100 %'
        $outcome.Report|Should -Not -BeNullOrEmpty -Because $outcome.Log
        $strong=& $file $outcome 'Strong';$weak=& $file $outcome 'Weak'
        $strong.total|Should -BeGreaterThan 10
        $strong.score|Should -Be 100
        $strong.survived|Should -Be 0
        $weak.survived|Should -BeGreaterThan 0
        $weak.score|Should -BeLessThan 100
        $outcome.Report.skippedAsUncovered|Should -BeGreaterThan 0 -Because 'the weak test never reaches the negative and zero branches'
        $outcome.Status.State|Should -BeExactly 'Failed'
        $outcome.Status.Error|Should -BeExactly 'BelowThreshold'
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($outcome.RunDirectory,'report.md'))
        $markdown|Should -Match '\| Strong \| 100 % \|'
        $markdown|Should -Match '## Survivors'
        $markdown|Should -Match '- scripts/lib/Weak\.psm1:\d+ Get-Sign '
        $markdown|Should -Not -Match '- scripts/lib/Strong\.psm1:'
        $outcome.Output|Should -Match 'Scripts mutation: modules=Strong,Weak workers=2 seed=4242 cache=empty'
        $outcome.Output|Should -Match 'Mutation gate: Weak \d+(\.\d+)? %, [1-9]\d* survived'
        $judged=Get-Content -LiteralPath ([IO.Path]::Combine($outcome.RunDirectory,'result.json')) -Raw|ConvertFrom-Json
        $judged.State|Should -BeExactly 'Failed'
        $judged.Passed|Should -BeFalse
        @($judged.Modules)|Should -Be @('Strong','Weak')
        @($judged.Files.Name)|Should -Be @('Strong','Weak')
        $judged.Survived|Should -Be $weak.survived
        @($judged.Survivors).Count|Should -Be $weak.survived
        @($outcome.Report.mutants|Where-Object {$_.Status -ceq 'Survived'}).Count|Should -Be ($weak.survived+1) -Because 'PSMutant lists the declared equivalent too'
        $judged.Equivalent|Should -Be 1
        $outcome.Output|Should -Match 'Declared equivalent: 1 surviving mutants'
        [IO.Directory]::Exists([IO.Path]::Combine($outcome.RunDirectory,'tmp'))|Should -BeFalse
        foreach($name in 'Strong','Weak'){[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'scripts','lib',"$name.psm1"))|Should -BeExactly $library.Replace("`r`n","`n")}
    }

    It 'reuses the verdicts of unchanged files and drops them when an _inputs file changes' {
        $workspace=& $newWorkspace @('Strong')
        $first=& $run $workspace @('-Target','Strong') 'run-1'
        $first.ExitCode|Should -Be 0 -Because $first.Log
        $first.Output|Should -Match 'cache=empty'
        $total=(& $file $first 'Strong').total
        $second=& $run $workspace @('-Target','Strong') 'run-2'
        $second.ExitCode|Should -Be 0 -Because $second.Log
        $second.Output|Should -Match 'cache=restored'
        $second.Report.reused|Should -Be $total -Because 'nothing changed'
        $second.Output|Should -Match "Reused: $total verdicts"
        [IO.File]::WriteAllText([IO.Path]::Combine($workspace,'build','pins.json'),"{`"changed`":true}`n")
        $third=& $run $workspace @('-Target','Strong') 'run-3'
        $third.ExitCode|Should -Be 0 -Because $third.Log
        $third.Output|Should -Match 'cache=stale'
        [int]$third.Report.reused|Should -Be 0
        [IO.File]::AppendAllText([IO.Path]::Combine($workspace,'scripts','lib','Strong.psm1'),"`n# edited`n")
        $fourth=& $run $workspace @('-Target','Strong') 'run-4'
        $fourth.ExitCode|Should -Be 0 -Because $fourth.Log
        $fourth.Output|Should -Match 'cache=restored'
        [int]$fourth.Report.reused|Should -Be 0 -Because 'PSMutant evaluates again a file whose key changed'
        $fifth=& $run $workspace @('-Target','Strong','-RefreshCache') 'run-5'
        $fifth.ExitCode|Should -Be 0 -Because $fifth.Log
        $fifth.Output|Should -Match 'cache=refresh'
        [int]$fifth.Report.reused|Should -Be 0 -Because 'a refresh restores no previous report'
        $sixth=& $run $workspace @('-Target','Strong') 'run-6'
        $sixth.Output|Should -Match 'cache=restored'
        $sixth.Report.reused|Should -Be $total -Because 'the refresh saved its report'
    }

    It 'records a crash and no report when the unmutated tests fail' {
        $workspace=& $newWorkspace @('Failing')
        $outcome=& $run $workspace
        $outcome.ExitCode|Should -Be 1
        $outcome.Status.State|Should -BeExactly 'Crash' -Because $outcome.Log
        $outcome.Status.Error|Should -Not -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($outcome.RunDirectory,'report.md'))|Should -Match '(?m)^- no report$'
        @(& $slots $workspace).Count|Should -Be 0
    }

    It 'stops at its deadline with a partial report, then resumes it to a complete one' {
        $workspace=& $newWorkspace @('Slow')
        $stopped=& $run $workspace @('-Workers','1','-TimeoutSeconds','60') 'stopped'
        $stopped.ExitCode|Should -Be 1
        $stopped.Report|Should -Not -BeNullOrEmpty -Because $stopped.Log
        $stopped.Report.mode|Should -BeExactly 'Partial'
        $stopped.Output|Should -Match 'Mutation gate: mode Partial'
        @(& $slots $workspace).Count|Should -Be 0 -Because 'a partial report seeds no later run'
        $resumed=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-ToolsDirectory',$tools,'-RunDirectory',[IO.Path]::Combine($workspace,'resumed'),'-Headless','-Offline','-Workers','1','-NoDefenderExclusion','-Resume',$stopped.RunDirectory) -TimeoutSeconds 900
        $resumed.ExitCode|Should -Be 0 -Because ($resumed.Output+$resumed.Error)
        $resumed.Output|Should -Match 'seed=4242 cache=off' -Because 'a resumed campaign keeps the earlier seed and never reads the cache'
        $report=Get-Content -LiteralPath ([IO.Path]::Combine($workspace,'resumed','report.json')) -Raw|ConvertFrom-Json
        $report.PSObject.Properties['mode']?.Value|Should -BeNullOrEmpty
        @($report.perFile)[0].score|Should -Be 100
    }

    It 'rejects <Case> before creating the run directory' -ForEach @(
        @{Case='an unknown target';Edit={};Arguments=@('-Target','Nope');Expected='ScriptMutationTargetUnknown: Nope'}
        @{Case='a configuration without every operator';Edit={param($d) $d.operators=@('BooleanLiteral')};Arguments=@();Expected='ScriptMutationConfigInvalid: operators'}
        @{Case='a threshold below 100';Edit={param($d) $d.thresholds['break']=90};Arguments=@();Expected='ScriptMutationConfigInvalid: threshold'}
        @{Case='a resumed run without a report';Edit={};Arguments=@('-Resume','previous');Expected='ScriptMutationResumeInvalid: '}
        @{Case='-RefreshCache with -NoCache';Edit={};Arguments=@('-RefreshCache','-NoCache');Expected='ScriptMutationCacheOptionsConflict'}
    ) {
        $workspace=& $newWorkspace @('Strong') $Edit
        $outcome=& $run $workspace $Arguments
        $outcome.ExitCode|Should -Be 1
        # The error view colours the message and wraps it at the console width, at a space or after a colon, with the
        # colour codes around the line break (seen on Linux).
        (($outcome.Output+$outcome.Error) -replace '\x1b\[[0-9;]*m','' -replace '\s+',' ')|Should -Match ([regex]::Escape($Expected))
        [IO.Directory]::Exists($outcome.RunDirectory)|Should -BeFalse
    }

    It 'writes nothing with -WhatIf' {
        $workspace=& $newWorkspace @('Strong')
        $outcome=& $run $workspace @('-WhatIf')
        $outcome.ExitCode|Should -Be 0
        [IO.Directory]::Exists($outcome.RunDirectory)|Should -BeFalse
        [IO.Directory]::Exists([IO.Path]::Combine($workspace,'cache'))|Should -BeFalse
    }
}
