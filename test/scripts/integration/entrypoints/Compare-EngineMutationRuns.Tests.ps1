#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Compare-EngineMutationRuns.ps1')
    # A GitHub CLI double first on PATH: it logs each argument vector and answers from a file. No request leaves the machine.
    $tools=[IO.Path]::Combine($TestDrive,'tools')
    $null=New-QuietTestFile ([IO.Path]::Combine($tools,'fake.ps1')) @'
[IO.File]::AppendAllText($env:FAKE_GH_LOG,$args[3]+"`n")
[Console]::Out.Write([IO.File]::ReadAllText($env:FAKE_GH_LISTING))
'@
    if($IsWindows){
        $null=New-QuietTestFile ([IO.Path]::Combine($tools,'gh.cmd')) "@pwsh -NoProfile -NonInteractive -File `"%~dp0fake.ps1`" %*`n"
    }else{
        $shim=New-QuietTestFile ([IO.Path]::Combine($tools,'gh')) "#!/bin/sh`nexec pwsh -NoProfile -NonInteractive -File `"`$(dirname `"`$0`")/fake.ps1`" `"`$@`"`n"
        [IO.File]::SetUnixFileMode($shim,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute,GroupRead,GroupExecute,OtherRead,OtherExecute')
    }
    $compare={param([string]$Listing,[string[]]$Extra=@())
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $file=New-QuietTestFile ([IO.Path]::Combine($case,'listing.json')) $Listing
        $log=[IO.Path]::Combine($case,'calls.log')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-RunId','7,8','-Repository','owner/repository')+$Extra) -Environment @{PATH=($tools+[IO.Path]::PathSeparator+$env:PATH);FAKE_GH_LOG=$log;FAKE_GH_LISTING=$file;NO_COLOR='1';GH_TOKEN=''} -TimeoutSeconds 120
        [pscustomobject]@{ExitCode=$result.ExitCode;Text=($result.Output+$result.Error);Calls=@(if([IO.File]::Exists($log)){[IO.File]::ReadAllLines($log)})}
    }
    $listing='{"jobs":[{"name":"Engine mutation (batch 3 of 24)","conclusion":"success","started_at":"2026-12-20T10:00:00Z","completed_at":"2026-12-20T10:12:30Z"}]}'
}

Describe 'Compare-EngineMutationRuns.ps1' {
    It 'shows the figures of every run' {
        $result=& $compare $listing
        $result.ExitCode|Should -Be 0 -Because $result.Text
        $result.Calls -join ' '|Should -BeExactly 'repos/owner/repository/actions/runs/7/jobs repos/owner/repository/actions/runs/8/jobs'
        $result.Text|Should -Match 'RunId\s*: 7\s'
        $result.Text|Should -Match 'RunId\s*: 8\s'
        $result.Text|Should -Match 'Longest\s*: 12[.,]5\s'
    }

    It 'previews without a request' {
        $result=& $compare $listing @('-WhatIf')
        $result.ExitCode|Should -Be 0 -Because $result.Text
        $result.Calls.Count|Should -Be 0
    }

    It 'fails on a run without a batch' {
        $result=& $compare '{"jobs":[]}'
        $result.ExitCode|Should -Not -Be 0
        $result.Text|Should -Match 'EngineMutationRunWithoutBatches: 7'
    }
}
