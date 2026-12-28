#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Get-EngineMutationDrift.ps1')
    # A workspace outside Git with one engine source, its table and one downloaded batch report.
    $newWorkspace={param([string]$Report)
        $root=[IO.Path]::Combine($TestDrive,'workspace-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Core','src','Quietly','engine','A.cs')) 'x'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','engine-mutation-times.json')) '{"SchemaVersion":1,"Files":{"src/Core/src/Quietly/engine/A.cs":40}}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'reports','batch1','engine-qualification.json')) $Report
        $root
    }
    $report='{"SchemaVersion":1,"Batch":{"Index":6,"Count":24,"Files":["src/Core/src/Quietly/engine/A.cs"]},"Mutation":{"Outcome":"Success","TestedSeconds":60}}'
    $drift={param([string]$Root,[string[]]$Extra=@())$run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReportRoot',[IO.Path]::Combine($Root,'reports'),'-WorkspaceRoot',$Root)+$Extra) -Environment @{NO_COLOR='1'} -TimeoutSeconds 120;[pscustomobject]@{ExitCode=$run.ExitCode;Text=($run.Output+$run.Error)}}
    $listFiles={param([string]$Root)@(Get-ChildItem -LiteralPath $Root -Recurse -File|ForEach-Object {$_.FullName+' '+(Get-FileHash -LiteralPath $_.FullName).Hash}) -join "`n"}
}

Describe 'Get-EngineMutationDrift.ps1' {
    It 'shows the prediction beside the measured time and writes nothing' {
        $root=& $newWorkspace $report
        $before=& $listFiles $root
        $run=& $drift $root
        $run.ExitCode|Should -Be 0 -Because $run.Text
        $run.Text|Should -Match 'Batch\s*: 6\s'
        $run.Text|Should -Match 'PredictedSeconds\s*: 40\s'
        $run.Text|Should -Match 'MeasuredSeconds\s*: 60\s'
        (& $listFiles $root)|Should -BeExactly $before
    }

    It 'previews without reading the reports' {
        $run=& $drift (& $newWorkspace '{ broken') @('-WhatIf')
        $run.ExitCode|Should -Be 0 -Because $run.Text
        $run.Text|Should -Not -Match 'PredictedSeconds'
    }

    It 'fails on a report that is not JSON' {
        $run=& $drift (& $newWorkspace '{ broken')
        $run.ExitCode|Should -Not -Be 0
        $run.Text|Should -Match 'EngineMutationTimesInputMalformed'
    }
}
