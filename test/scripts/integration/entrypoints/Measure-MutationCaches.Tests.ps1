#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Measure-MutationCaches.ps1')
    # A listing as gh api --paginate --slurp writes it: two pages, both key forms, and a cache of another kind.
    $cache={param([string]$Key,[long]$Bytes,[string]$Created,[string]$Ref='refs/pull/7/merge')
        [ordered]@{id=1;ref=$Ref;key=$Key;version='v';last_accessed_at=$Created;created_at=$Created;size_in_bytes=$Bytes}
    }
    $pages=@(
        [ordered]@{total_count=5;actions_caches=@(
            (& $cache 'serard-lab-quietcli-script-mutation-Linux-CiImpact-300-1' 500 '2026-12-12T17:10:40.766547Z')
            (& $cache 'serard-lab-quietcli-script-mutation-Linux-CiImpact-200-1' 500 '2026-12-11T17:10:40Z')
            (& $cache 'serard-lab-quietcli-nuget-Linux-X64-abc' 469000000 '2026-12-01T10:00:00Z' 'refs/heads/develop')
        )}
        [ordered]@{total_count=5;actions_caches=@(
            (& $cache 'serard-lab-quietcli-script-mutation-Linux-CiImpact-100-1' 400 '2026-12-10T17:10:40Z')
            (& $cache 'Linux-quietcli-script-mutation-ScriptMutation-100-1' 900 '2026-12-10T17:11:40Z')
        )}
    )
    $directory=[IO.Path]::Combine($TestDrive,'listing')
    $listing=New-QuietTestFile ([IO.Path]::Combine($directory,'caches.json')) ((ConvertTo-Json -Depth 5 -InputObject $pages)+"`n")
    # Every file below the directory, with its hash: a read-only run leaves this text unchanged.
    # The child formats its report for a console: no colour, and wrapped lines joined again.
    $run={param([string[]]$Arguments)
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $Arguments -Environment @{NO_COLOR='1'}
        # A narrow console (as on Linux without a terminal) also wraps inside a value: Compact drops every blank.
        [pscustomobject]@{ExitCode=$result.ExitCode;Error=$result.Error;Output=($result.Output -replace '\s+',' ');Compact=($result.Output -replace '\s+','')}
    }
    $snapshot={@(Get-ChildItem -LiteralPath $directory -Recurse -File|Sort-Object FullName|ForEach-Object {$_.FullName+'='+(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}) -join ';'}
}

Describe 'Measure-MutationCaches entry point' {
    It 'reports the totals and the groups of a saved listing, and writes nothing' {
        $before=& $snapshot
        $result=& $run @('-Path',$listing)
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Error|Should -BeNullOrEmpty
        $result.Output|Should -Match ' Entries : 4 '
        $result.Output|Should -Match ' Groups : 2 '
        $result.Output|Should -Match ' SameSizeAsPrevious : 1 '
        $result.Output|Should -Match ' DistinctSizes : 3 '
        $result.Output|Should -Match ' Bytes : 2300 '
        $result.Compact|Should -Match 'Target=CiImpact;Os=Linux;Ref=refs/pull/7/merge;Entries=3;SameSizeAsPrevious=1;DistinctSizes=2;Bytes=1400;LastBytes=500;'
        $result.Compact|Should -Match 'Target=ScriptMutation;Os=Linux;Ref=refs/pull/7/merge;Entries=1;SameSizeAsPrevious=0;DistinctSizes=1;Bytes=900;LastBytes=900;'
        (& $snapshot)|Should -BeExactly $before
    }

    It 'lists only the requested number of groups' {
        $result=& $run @('-Path',$listing,'-Top','1')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Output|Should -Match ' Groups : 2 '
        $result.Output|Should -Match 'Target=CiImpact;'
        $result.Output|Should -Not -Match 'Target=ScriptMutation;'
    }

    It 'fails with <Code> for <Label>' -ForEach @(
        @{Label='a missing listing';Name='absent.json';Text=$null;Code='MutationCacheListingMissing'}
        @{Label='a listing that is not JSON';Name='broken.json';Text='{"actions_caches":[';Code='MutationCacheListingInvalid: json'}
        @{Label='a page without caches';Name='page.json';Text='{"total_count":0}';Code='MutationCacheListingInvalid: page'}
        @{Label='a mutation cache without size';Name='entry.json';Text='{"actions_caches":[{"key":"serard-lab-quietcli-script-mutation-Linux-A-1-1","ref":"r","created_at":"2026-12-01T10:00:00Z"}]}';Code='MutationCacheListingInvalid: entry'}
    ) {
        $path=[IO.Path]::Combine($TestDrive,$Name)
        if($null -ne $Text){$null=New-QuietTestFile $path $Text}
        $result=& $run @('-Path',$path)
        $result.ExitCode|Should -Be 1
        $result.Error|Should -Match ([regex]::Escape($Code))
        $result.Output|Should -Not -Match 'Entries'
    }

    It 'rejects a list of zero groups before reading' {
        $result=& $run @('-Path',$listing,'-Top','0')
        $result.ExitCode|Should -Be 1
        $result.Error|Should -Match 'Top'
    }

    It 'previews without reading the listing' {
        # A missing listing fails every real run: the preview returns before any import or read.
        $before=& $snapshot
        $result=& $run @('-Path',([IO.Path]::Combine($directory,'absent.json')),'-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $result.Error|Should -BeNullOrEmpty
        $result.Output|Should -Match 'What if: .*Read a saved GitHub Actions cache listing'
        $result.Output|Should -Not -Match 'Entries'
        (& $snapshot)|Should -BeExactly $before
    }
}
