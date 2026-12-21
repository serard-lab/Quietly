#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Select-MutationSeed.ps1')
    # A GitHub CLI double first on PATH: it logs each argument vector and answers the listing from a file. No request
    # leaves the machine.
    $tools=[IO.Path]::Combine($TestDrive,'tools')
    $null=New-QuietTestFile ([IO.Path]::Combine($tools,'fake.ps1')) @'
[IO.File]::AppendAllText($env:FAKE_GH_LOG,($args -join ' ')+"`n")
[Console]::Out.Write([IO.File]::ReadAllText($env:FAKE_GH_LISTING))
'@
    if($IsWindows){
        $null=New-QuietTestFile ([IO.Path]::Combine($tools,'gh.cmd')) "@pwsh -NoProfile -NonInteractive -File `"%~dp0fake.ps1`" %*`n"
    }else{
        $shim=New-QuietTestFile ([IO.Path]::Combine($tools,'gh')) "#!/bin/sh`nexec pwsh -NoProfile -NonInteractive -File `"`$(dirname `"`$0`")/fake.ps1`" `"`$@`"`n"
        [IO.File]::SetUnixFileMode($shim,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute,GroupRead,GroupExecute,OtherRead,OtherExecute')
    }
    $name='serard-lab-quietcli-script-mutation-seed-Linux-batch-01'
    $artifact={param([long]$Id,[long]$Run,[string]$Branch,[long]$Head=1,[string]$Created='2026-12-20T10:00:00Z')
        [ordered]@{id=$Id;name=$name;size_in_bytes=40;expired=$false;created_at=$Created;workflow_run=[ordered]@{id=$Run;head_branch=$Branch;head_repository_id=$Head}}
    }
    $run={param([object[]]$Artifacts,[string[]]$Arguments,[string]$Listing)
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        if(!$Listing){$Listing=ConvertTo-Json -Depth 5 -Compress -InputObject ([ordered]@{total_count=$Artifacts.Count;artifacts=@($Artifacts)})}
        $file=New-QuietTestFile ([IO.Path]::Combine($case,'listing.json')) $Listing
        $log=[IO.Path]::Combine($case,'calls.log')
        $output=[IO.Path]::Combine($case,'github-output')
        $arguments=@($Arguments|ForEach-Object {if($_ -ceq '<output>'){$output}else{$_}})
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $arguments -Environment @{PATH=($tools+[IO.Path]::PathSeparator+$env:PATH);FAKE_GH_LOG=$log;FAKE_GH_LISTING=$file;NO_COLOR='1';GH_TOKEN=''}
        [pscustomobject]@{
            ExitCode=$result.ExitCode;Error=$result.Error;Output=($result.Output -replace '\s+',' ')
            Calls=@(if([IO.File]::Exists($log)){[IO.File]::ReadAllLines($log)})
            GitHubOutput=$(if([IO.File]::Exists($output)){[IO.File]::ReadAllText($output)})
        }
    }
    $base=@('-Repository','owner/repository','-Name',$name,'-RepositoryId','1','-HeadRepositoryId','1','-Branch','fix/x')
    $list="api --method GET repos/owner/repository/actions/artifacts -f name=$name -f per_page=100 -f page=1"
}

Describe 'Select-MutationSeed entry point' {
    It 'writes the artifact and the run of the seed of its own branch to the GitHub outputs' {
        $result=& $run @((& $artifact 41 9001 'develop' -Created '2026-12-21T10:00:00Z'),(& $artifact 42 9002 'fix/x')) ($base+@('-TrustedBranch','develop','-OutputPath','<output>','-Confirm:$false'))
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Calls -join ';'|Should -BeExactly $list
        $result.GitHubOutput|Should -BeExactly "artifact-id=42`nrun-id=9002`n"
        $result.Output|Should -Match 'Mutation seed: artifact 42 of run 9002, branch fix/x, saved 2026-12-20T10:00:00\.0000000\+00:00'
    }

    It 'falls back to a trusted branch' {
        $result=& $run @(,(& $artifact 41 9001 'develop')) ($base+@('-TrustedBranch','develop','-OutputPath','<output>','-Confirm:$false'))
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.GitHubOutput|Should -BeExactly "artifact-id=41`nrun-id=9001`n"
    }

    It 'says there is none and writes no output when no seed may be restored' {
        $result=& $run @((& $artifact 41 9001 'develop'),(& $artifact 43 9003 'fix/x' -Head 99)) ($base+@('-OutputPath','<output>','-Confirm:$false'))
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Output|Should -Match "Mutation seed: none for $name"
        $result.GitHubOutput|Should -BeNullOrEmpty
    }

    It 'only prints the selection without an output file, and under WhatIf' {
        $printed=& $run @(,(& $artifact 42 9002 'fix/x')) $base
        $printed.ExitCode|Should -Be 0 -Because ($printed.Output+$printed.Error)
        $printed.Output|Should -Match 'Mutation seed: artifact 42 of run 9002'
        $preview=& $run @(,(& $artifact 42 9002 'fix/x')) ($base+@('-OutputPath','<output>','-WhatIf'))
        $preview.ExitCode|Should -Be 0 -Because ($preview.Output+$preview.Error)
        $preview.Output|Should -Match 'What if: .*Write the run of the mutation seed to the GitHub outputs'
        $preview.GitHubOutput|Should -BeNullOrEmpty
    }

    It 'fails without output on a listing it cannot read' {
        $result=& $run @() ($base+@('-OutputPath','<output>','-Confirm:$false')) 'gh: not found'
        $result.ExitCode|Should -Be 1
        $result.Error|Should -Match 'MutationSeedListingInvalid'
        $result.GitHubOutput|Should -BeNullOrEmpty
    }

    It 'rejects <Label> before calling GitHub' -ForEach @(
        @{Label='a repository without owner';Arguments=@('-Repository','repository','-Name','seed','-RepositoryId','1','-HeadRepositoryId','1','-Branch','fix/x')}
        @{Label='a repository id of zero';Arguments=@('-Repository','owner/repository','-Name','seed','-RepositoryId','0','-HeadRepositoryId','1','-Branch','fix/x')}
        @{Label='a name with a slash';Arguments=@('-Repository','owner/repository','-Name','seed/x','-RepositoryId','1','-HeadRepositoryId','1','-Branch','fix/x')}
    ) {
        $result=& $run @() $Arguments
        $result.ExitCode|Should -Be 1
        $result.Calls.Count|Should -Be 0
    }
}
