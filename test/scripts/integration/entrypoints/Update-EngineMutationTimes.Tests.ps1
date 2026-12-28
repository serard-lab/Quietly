#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Update-EngineMutationTimes.ps1')
    # A workspace outside Git with two engine sources, and one downloaded batch report.
    $newWorkspace={param([string]$Report)
        $root=[IO.Path]::Combine($TestDrive,'workspace-'+[guid]::NewGuid().ToString('N'))
        foreach($name in 'A.cs','B.cs'){$null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Core','src','Quietly','engine',$name)) ('x'*10)}
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','engine-mutation-times.json')) '{"SchemaVersion":1,"Files":{"src/Core/src/Quietly/engine/A.cs":30,"src/Core/src/Quietly/engine/B.cs":10}}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'reports','batch1','engine-qualification.json')) $Report
        $root
    }
    $report='{"SchemaVersion":1,"Batch":{"Index":1,"Count":1,"Files":["src/Core/src/Quietly/engine/A.cs","src/Core/src/Quietly/engine/B.cs"]},"Mutation":{"Outcome":"Success","TestedSeconds":80}}'
    $update={param([string]$Root,[string[]]$Extra=@())Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReportRoot',[IO.Path]::Combine($Root,'reports'),'-WorkspaceRoot',$Root)+$Extra) -TimeoutSeconds 120}
    $readTable={param([string]$Root)[IO.File]::ReadAllText([IO.Path]::Combine($Root,'build','engine-mutation-times.json'))}
}

Describe 'Update-EngineMutationTimes.ps1' {
    It 'writes the shared batch time of every source' {
        $root=& $newWorkspace $report
        $run=& $update $root
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $files=((& $readTable $root)|ConvertFrom-Json -AsHashtable)['Files']
        $files['src/Core/src/Quietly/engine/A.cs']|Should -Be 60
        $files['src/Core/src/Quietly/engine/B.cs']|Should -Be 20
    }

    It 'previews without a change' {
        $root=& $newWorkspace $report
        $before=& $readTable $root
        $run=& $update $root @('-WhatIf')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        (& $readTable $root)|Should -BeExactly $before
    }

    It 'fails without a change on a report that is not JSON' {
        $root=& $newWorkspace '{ broken'
        $before=& $readTable $root
        $run=& $update $root
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'EngineMutationTimesInputMalformed'
        (& $readTable $root)|Should -BeExactly $before
    }
}
