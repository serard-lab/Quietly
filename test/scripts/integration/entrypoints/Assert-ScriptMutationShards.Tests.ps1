#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Assert-ScriptMutationShards.ps1')
    # A fixture workspace: two modules in the PSMutant configuration, each with its unit test, as the CI batches would run them.
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    $tests=[ordered]@{}
    foreach($name in 'Sign','Size'){
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'scripts','lib',"$name.psm1")) "function Get-$name { 'zero' }`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'test','scripts','unit','lib',"$name.Tests.ps1")) "Describe a { It b { } }`n"
        $tests["scripts/lib/$name.psm1"]=@("test/scripts/unit/lib/$name.Tests.ps1")
    }
    $operators=@('ArithmeticOperator','BinaryOperator','BitwiseOperator','BooleanLiteral','CaseSensitivity','ComparisonOperator','ConditionalBoundary','ConditionForcing','NegationRemoval','NumberBoundary','NumberLiteral','ReturnValue','StringLiteral','StringOperatorRemoval')
    $document=[ordered]@{mutate=@('scripts/lib/Sign.psm1','scripts/lib/Size.psm1');tests=$tests;operators=$operators;sandboxSubtrees=@('scripts','test/scripts','.wsl');coveredLinesOnly=$true;thresholds=[ordered]@{high=100;low=100;break=100}}
    $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'test','scripts','psmutant.config.json')) (ConvertTo-Json -InputObject $document -Depth 5)
    # Each row is @{Batch; Name; State?; Passed?; File?}; rows sharing a batch number land in the same result.json.
    $download={param([object[]]$Rows=@())
        $root=[IO.Path]::Combine($TestDrive,'download-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        foreach($group in @($Rows|Group-Object {$_.Batch})){
            $first=$group.Group[0]
            $files=@($group.Group|ForEach-Object {[ordered]@{Name=$_.Name;File=$(if($_.ContainsKey('File')){$_.File}else{"scripts/lib/$($_.Name).psm1"});Score=100;Total=4;Killed=4;Survived=0;TimedOut=0}})
            $result=[ordered]@{SchemaVersion=1;State=$(if($first.ContainsKey('State')){$first.State}else{'Success'});Seed=7;Modules=@($group.Group.Name);Passed=$(if($first.ContainsKey('Passed')){$first.Passed}else{$true});Reasons=@();Files=$files}
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-script-mutation-'+$group.Name,'result.json')) ($result|ConvertTo-Json -Depth 6)
        }
        $root
    }
    $assert={param([string]$ReportRoot,[string]$OutputPath,[string[]]$Extra=@())
        Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReportRoot',$ReportRoot,'-OutputPath',$OutputPath,'-WorkspaceRoot',$workspace)+$Extra) -TimeoutSeconds 120
    }
}

Describe 'Assert-ScriptMutationShards.ps1' {
    It 'writes a completion receipt when the batches cover every module, each passing' {
        $root=& $download @(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size'})
        $output=[IO.Path]::Combine($TestDrive,'complete','receipt.json')
        $run=& $assert $root $output
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $receipt=[IO.File]::ReadAllText($output)|ConvertFrom-Json
        $receipt.SchemaVersion|Should -Be 1
        $receipt.Passed|Should -BeTrue
        (@($receipt.Targets.Name) -join ',')|Should -BeExactly 'Sign,Size'
        (@($receipt.Targets.File) -join ',')|Should -BeExactly 'scripts/lib/Sign.psm1,scripts/lib/Size.psm1'
    }

    It 'ignores the other files of an artifact, PSMutant''s report.json included' {
        $root=& $download @(@{Batch=0;Name='Sign'},@{Batch=0;Name='Size'})
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-script-mutation-0','report.json')) 'not json'
        $run=& $assert $root ([IO.Path]::Combine($TestDrive,'others','receipt.json'))
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
    }

    It 'fails without a receipt when <Case>' -ForEach @(
        @{Case='a batch is missing';Rows=@(@{Batch=0;Name='Sign'});Issue='ScriptMutationShardMissing: Size'}
        @{Case='a batch failed its gate';Rows=@(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size';State='Failed';Passed=$false});Issue='ScriptMutationShardFailed: Size'}
        @{Case='a batch timed out';Rows=@(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size';State='Timeout';Passed=$false});Issue='ScriptMutationShardFailed: Size'}
        @{Case='a module ran in two batches';Rows=@(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size'},@{Batch=2;Name='Sign'});Issue='ScriptMutationShardDuplicate: Sign'}
        @{Case='a module was reported for another file';Rows=@(@{Batch=0;Name='Sign';File='scripts/lib/Old.psm1'},@{Batch=1;Name='Size'});Issue='ScriptMutationShardStale: Sign'}
        @{Case='no batch reported';Rows=@();Issue='ScriptMutationShardReportsMissing'}
    ) {
        $root=& $download $Rows
        $output=[IO.Path]::Combine($TestDrive,'failed-'+[guid]::NewGuid().ToString('N'),'receipt.json')
        $run=& $assert $root $output
        $run.ExitCode|Should -Not -Be 0 -Because $Case
        ($run.Output+$run.Error)|Should -Match ([regex]::Escape($Issue))
        [IO.File]::Exists($output)|Should -BeFalse
    }

    It 'rejects a result.json that is not JSON' {
        $root=& $download @(@{Batch=0;Name='Sign'})
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-script-mutation-1','result.json')) '{ broken'
        $output=[IO.Path]::Combine($TestDrive,'broken','receipt.json')
        $run=& $assert $root $output
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'ScriptMutationShardReportInvalid'
        [IO.File]::Exists($output)|Should -BeFalse
    }

    It 'requires only the selected module when -Target narrows the campaign' {
        $root=& $download @(@{Batch=0;Name='Size'})
        $output=[IO.Path]::Combine($TestDrive,'selected','receipt.json')
        $run=& $assert $root $output @('-Target','Size')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $receipt=[IO.File]::ReadAllText($output)|ConvertFrom-Json
        (@($receipt.Targets.Name) -join ',')|Should -BeExactly 'Size'
    }

    It 'fails without a receipt for a selected <Case>' -ForEach @(
        @{Case='unknown module';Rows=@(@{Batch=0;Name='Sign'});Target='Nope';Issue='ScriptMutationTargetUnknown: Nope'}
        @{Case='module in another case';Rows=@(@{Batch=0;Name='Sign'});Target='sign';Issue='ScriptMutationTargetUnknown: sign'}
        @{Case='empty selection';Rows=@(@{Batch=0;Name='Sign'});Target=',';Issue='ScriptMutationTargetSelectionEmpty'}
        @{Case='missing batch';Rows=@(@{Batch=0;Name='Sign'});Target='Size';Issue='ScriptMutationShardMissing: Size'}
        @{Case='unselected batch';Rows=@(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size'});Target='Size';Issue='ScriptMutationShardUnknown: Sign'}
    ) {
        $root=& $download $Rows
        $output=[IO.Path]::Combine($TestDrive,'selected-'+[guid]::NewGuid().ToString('N'),'receipt.json')
        $run=& $assert $root $output @('-Target',$Target)
        $run.ExitCode|Should -Not -Be 0 -Because $Case
        ($run.Output+$run.Error)|Should -Match ([regex]::Escape($Issue))
        [IO.File]::Exists($output)|Should -BeFalse
    }

    It 'refuses to overwrite an existing receipt' {
        $root=& $download @(@{Batch=0;Name='Sign'},@{Batch=1;Name='Size'})
        $output=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'existing','receipt.json')) 'previous'
        $run=& $assert $root $output
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'ScriptMutationCompletionReceiptExists'
        [IO.File]::ReadAllText($output)|Should -BeExactly 'previous'
    }

    It 'reads nothing and writes nothing under -WhatIf' {
        $output=[IO.Path]::Combine($TestDrive,'whatif','receipt.json')
        $run=& $assert ([IO.Path]::Combine($TestDrive,'absent')) $output @('-WhatIf')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($output))|Should -BeFalse
    }
}
