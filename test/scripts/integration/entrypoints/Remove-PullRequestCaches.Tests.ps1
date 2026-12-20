#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Remove-PullRequestCaches.ps1')
    # A GitHub CLI double first on PATH: it logs each argument vector, answers a listing from a file and fails the
    # deletion of one chosen cache. No request leaves the machine.
    $tools=[IO.Path]::Combine($TestDrive,'tools')
    $null=New-QuietTestFile ([IO.Path]::Combine($tools,'fake.ps1')) @'
[IO.File]::AppendAllText($env:FAKE_GH_LOG,($args -join ' ')+"`n")
if($args[2] -ceq 'DELETE'){if($env:FAKE_GH_FAIL -and ([string]$args[3]).EndsWith('/'+$env:FAKE_GH_FAIL)){exit 1};exit 0}
[Console]::Out.Write([IO.File]::ReadAllText($env:FAKE_GH_LISTING))
'@
    if($IsWindows){
        $null=New-QuietTestFile ([IO.Path]::Combine($tools,'gh.cmd')) "@pwsh -NoProfile -NonInteractive -File `"%~dp0fake.ps1`" %*`n"
    }else{
        $shim=New-QuietTestFile ([IO.Path]::Combine($tools,'gh')) "#!/bin/sh`nexec pwsh -NoProfile -NonInteractive -File `"`$(dirname `"`$0`")/fake.ps1`" `"`$@`"`n"
        [IO.File]::SetUnixFileMode($shim,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute,GroupRead,GroupExecute,OtherRead,OtherExecute')
    }
    $cache={param([long]$Id,[long]$Bytes,[string]$Ref='refs/pull/7/merge')
        [ordered]@{id=$Id;ref=$Ref;key="serard-lab-quietcli-nuget-Linux-X64-$Id";version='v';created_at='2026-12-01T10:00:00Z';size_in_bytes=$Bytes}
    }
    $run={param([object[]]$Caches,[string[]]$Arguments,[string]$Fail='')
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $listing=New-QuietTestFile ([IO.Path]::Combine($case,'listing.json')) (ConvertTo-Json -Depth 5 -Compress -InputObject ([ordered]@{total_count=$Caches.Count;actions_caches=@($Caches)}))
        $log=[IO.Path]::Combine($case,'calls.log')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $Arguments -Environment @{PATH=($tools+[IO.Path]::PathSeparator+$env:PATH);FAKE_GH_LOG=$log;FAKE_GH_LISTING=$listing;FAKE_GH_FAIL=$Fail;NO_COLOR='1';GH_TOKEN=''}
        $calls=@(if([IO.File]::Exists($log)){[IO.File]::ReadAllLines($log)})
        [pscustomobject]@{ExitCode=$result.ExitCode;Error=$result.Error;Output=($result.Output -replace '\s+',' ');Calls=$calls}
    }
    $list='api --method GET repos/owner/repository/actions/caches -f ref=refs/pull/7/merge -f per_page=100 -f page=1'
}

Describe 'Remove-PullRequestCaches entry point' {
    It 'only reports the caches of the pull request without Apply' {
        $result=& $run @((& $cache 11 100),(& $cache 12 250)) @('-Repository','owner/repository','-Number','7')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Calls -join ';'|Should -BeExactly $list
        $result.Output|Should -Match ' Ref : refs/pull/7/merge '
        $result.Output|Should -Match ' Found : 2 '
        $result.Output|Should -Match ' Bytes : 350 '
        $result.Output|Should -Match ' Deleted : 0 '
    }

    It 'deletes every listed cache with Apply' {
        $result=& $run @((& $cache 11 100),(& $cache 12 250)) @('-Repository','owner/repository','-Number','7','-Apply','-Confirm:$false')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Calls -join ';'|Should -BeExactly ($list+';api --method DELETE repos/owner/repository/actions/caches/11;api --method DELETE repos/owner/repository/actions/caches/12')
        $result.Output|Should -Match ' Found : 2 '
        $result.Output|Should -Match ' Deleted : 2 '
        $result.Output|Should -Match ' Failed : 0 '
    }

    It 'previews the deletion without deleting' {
        $result=& $run @((& $cache 11 100),(& $cache 12 250)) @('-Repository','owner/repository','-Number','7','-Apply','-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Calls -join ';'|Should -BeExactly $list
        $result.Output|Should -Match 'What if: .*Delete the GitHub Actions caches of the pull request.*refs/pull/7/merge of owner/repository'
        $result.Output|Should -Match ' Deleted : 0 '
    }

    It 'fails after trying every cache when one deletion fails' {
        $result=& $run @((& $cache 11 100),(& $cache 12 250),(& $cache 13 1)) @('-Repository','owner/repository','-Number','7','-Apply','-Confirm:$false') '12'
        $result.ExitCode|Should -Be 1
        $result.Error|Should -Match 'PullRequestCacheDeleteFailed: 1 of 3'
        @($result.Calls|Where-Object {$_ -clike 'api --method DELETE *'}).Count|Should -Be 3
    }

    It 'deletes nothing when the listing holds a cache of another ref' {
        $result=& $run @((& $cache 11 100),(& $cache 12 250 'refs/heads/develop')) @('-Repository','owner/repository','-Number','7','-Apply','-Confirm:$false')
        $result.ExitCode|Should -Be 1
        $result.Error|Should -Match 'PullRequestCacheListingUnfiltered'
        $result.Calls -join ';'|Should -BeExactly $list
    }

    It 'rejects <Label> before calling GitHub' -ForEach @(
        @{Label='a repository without owner';Arguments=@('-Repository','repository','-Number','7','-Apply','-Confirm:$false')}
        @{Label='a pull request number of zero';Arguments=@('-Repository','owner/repository','-Number','0','-Apply','-Confirm:$false')}
    ) {
        $result=& $run @(,(& $cache 11 100)) $Arguments
        $result.ExitCode|Should -Be 1
        $result.Calls.Count|Should -Be 0
    }
}
