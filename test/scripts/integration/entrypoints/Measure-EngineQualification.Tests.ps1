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

    It 'refuses a run directory that already holds a file' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:out,'previous.json')) '{}'
        $result=& $script:run @('-WorkspaceRoot',$script:workspace,'-RunDirectory',$script:out,'-ToolsDirectory',$script:tools,'-Offline')
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match 'EngineRunDirectoryNotEmpty'
        [IO.Directory]::Exists($script:tools)|Should -BeFalse
    }
}
