#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Get-ScriptMutationSurvivors.ps1')
    # A fixture workspace: two configured modules; Sign declares its line 2 equivalent, Size declares nothing.
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'scripts','lib','Sign.psm1')) "# PSMutant-Equivalent: 'zero' -> '': declared inline.`nfunction Get-Sign { 'zero' }`n"
    $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'scripts','lib','Size.psm1')) "function Get-Size { 'zero' }`n"
    $tests=[ordered]@{}
    foreach($name in 'Sign','Size'){
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'test','scripts','unit','lib',"$name.Tests.ps1")) "Describe a { It b { } }`n"
        $tests["scripts/lib/$name.psm1"]=@("test/scripts/unit/lib/$name.Tests.ps1")
    }
    $operators=@('ArithmeticOperator','BinaryOperator','BitwiseOperator','BooleanLiteral','CaseSensitivity','ComparisonOperator','ConditionalBoundary','ConditionForcing','NegationRemoval','NumberBoundary','NumberLiteral','ReturnValue','StringLiteral','StringOperatorRemoval')
    $document=[ordered]@{mutate=@('scripts/lib/Sign.psm1','scripts/lib/Size.psm1');tests=$tests;operators=$operators;sandboxSubtrees=@('scripts','test/scripts','.wsl');coveredLinesOnly=$true;thresholds=[ordered]@{high=100;low=100;break=100}}
    $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'test','scripts','psmutant.config.json')) (ConvertTo-Json -InputObject $document -Depth 5)
    # One batch artifact whose result lists the given survivors.
    $download={param([object[]]$Survivors=@())
        $root=[IO.Path]::Combine($TestDrive,'download-'+[guid]::NewGuid().ToString('N'))
        $result=[ordered]@{SchemaVersion=1;State='Failed';Seed=7;Modules=@('Sign','Size');Passed=$false;Reasons=@();Survivors=@($Survivors)}
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-script-mutation-1','result.json')) ($result|ConvertTo-Json -Depth 6)
        $root
    }
    $survivor={param([string]$Name,[int]$Line)[ordered]@{File="scripts/lib/$Name.psm1";Line=$Line;Function="Get-$Name";Operator='StringLiteral';Description="'zero' -> ''"}}
    # A child pwsh colours its list formatting even when its output is redirected: compare the text without the escapes.
    $list={param([string]$ReportRoot,[string[]]$Extra=@())
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReportRoot',$ReportRoot,'-WorkspaceRoot',$workspace)+$Extra) -TimeoutSeconds 120
        $run.Output=$run.Output -replace '\x1b\[[0-9;]*m',''
        $run
    }
    # Every file below the fixture with its size and write time: a read-only run leaves it equal.
    $snapshot={(Get-ChildItem -LiteralPath $TestDrive -Recurse -File|ForEach-Object {'{0}|{1}|{2}' -f $_.FullName,$_.Length,$_.LastWriteTimeUtc.Ticks}|Sort-Object) -join "`n"}
}

Describe 'Get-ScriptMutationSurvivors.ps1' {
    It 'lists the counted survivors without the declared equivalents and writes nothing' {
        $root=& $download @((& $survivor 'Sign' 2),(& $survivor 'Size' 1))
        $before=& $snapshot
        $run=& $list $root
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $run.Output|Should -Match 'File\s*:\s*scripts/lib/Size\.psm1'
        $run.Output|Should -Not -Match 'Sign\.psm1'
        (& $snapshot)|Should -BeExactly $before
    }

    It 'lists nothing when every survivor is declared' {
        $run=& $list (& $download @(,(& $survivor 'Sign' 2)))
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $run.Output.Trim()|Should -BeNullOrEmpty
    }

    It 'rejects a result.json that is not JSON' {
        $root=& $download
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-script-mutation-2','result.json')) '{ broken'
        $run=& $list $root
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'ScriptMutationShardReportInvalid'
    }

    It 'reads nothing and writes nothing under -WhatIf' {
        $root=& $download @(,(& $survivor 'Size' 1))
        $before=& $snapshot
        $run=& $list $root @('-WhatIf')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $run.Output|Should -Not -Match 'Size\.psm1'
        (& $snapshot)|Should -BeExactly $before
    }
}
