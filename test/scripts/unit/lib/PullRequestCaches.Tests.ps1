#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'PullRequestCaches'
    $script:seed=Get-QuietTestSeed
    $script:ref='refs/pull/7/merge'
    # One cache as GitHub lists it; a null argument leaves the field out.
    $script:cache={param($Id,$Bytes=10,$Ref='refs/pull/7/merge',$Key='key',$Created='2026-12-01T10:00:00Z')
        $entry=[ordered]@{}
        if($null -ne $Id){$entry['id']=$Id}
        if($null -ne $Ref){$entry['ref']=$Ref}
        if($null -ne $Key){$entry['key']=$Key}
        if($null -ne $Bytes){$entry['size_in_bytes']=$Bytes}
        if($null -ne $Created){$entry['created_at']=$Created}
        $entry
    }
    # A content hash as the image workflows put in their keys.
    $script:hash={param([int]$Seed)('{0:x2}' -f ($Seed%256))*32}
    $script:page={param([object[]]$Caches=@())
        ConvertTo-Json -Depth 5 -Compress -InputObject ([ordered]@{total_count=$Caches.Count;actions_caches=@($Caches)})
    }
    $script:range={param([long]$First,[long]$Last) @($First..$Last|ForEach-Object {& $script:cache $_})}
    # A GitHub CLI double: answers a listing from $script:pages, fails the deletions named in $script:failing.
    $script:command={param($arguments)
        $script:calls.Add($arguments -join ' ')
        if($arguments[2] -ceq 'DELETE'){
            if(($arguments[3] -replace '\A.*/','') -in $script:failing){throw 'PullRequestMetadataUnavailable: gh'}
            return ''
        }
        $number=[int](@($arguments|Where-Object {$_ -clike 'page=*'})[0] -replace '\Apage=','')
        if($number -le $script:pages.Count){$script:pages[$number-1]}
    }
    $script:listing={param([int]$Page) "api --method GET repos/owner/repository/actions/caches -f ref=refs/pull/7/merge -f per_page=100 -f page=$Page"}
}

Describe 'Get-QuietPullRequestCaches' {
    BeforeEach {
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:failing=@()
        $script:pages=@()
    }

    It 'lists the caches of the pull request with one request for a short page' {
        $script:pages=@((& $script:page @((& $script:cache 12022236451 34694 $script:ref 'serard-lab-quietcli-nuget-Linux-X64-abc'),(& $script:cache 1 0 $script:ref ''))))
        $caches=@(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command)
        $script:calls -join ';'|Should -BeExactly (& $script:listing 1)
        $caches.Count|Should -Be 2
        @($caches[0].PSObject.Properties.Name) -join ','|Should -BeExactly 'Id,Key,Bytes,Created'
        $caches[0].Created|Should -BeOfType ([datetimeoffset])
        $caches[0].Created|Should -Be ([datetimeoffset]::new(2026,12,1,10,0,0,[timespan]::Zero))
        $caches[0].Id|Should -Be 12022236451
        $caches[0].Id|Should -BeOfType ([long])
        $caches[0].Key|Should -BeExactly 'serard-lab-quietcli-nuget-Linux-X64-abc'
        $caches[0].Bytes|Should -Be 34694
        $caches[0].Bytes|Should -BeOfType ([long])
        $caches[1].Id|Should -Be 1
        $caches[1].Key|Should -BeExactly ''
        $caches[1].Bytes|Should -Be 0
    }

    It 'lists nothing for an empty page' {
        $script:pages=@((& $script:page @()))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Count|Should -Be 0
        $script:calls.Count|Should -Be 1
    }

    It 'asks for the next page after a full one, and stops at the first short one' {
        $script:pages=@((& $script:page (& $script:range 1 100)),(& $script:page (& $script:range 101 200)),(& $script:page (& $script:range 201 203)),(& $script:page (& $script:range 900 950)))
        $caches=@(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command)
        $caches.Id -join ','|Should -BeExactly ((1..203) -join ',')
        $script:calls -join ';'|Should -BeExactly ((& $script:listing 1),(& $script:listing 2),(& $script:listing 3) -join ';')
    }

    It 'stops after one request for 99 caches and asks again after exactly 100' {
        $script:pages=@((& $script:page (& $script:range 1 99)),(& $script:page (& $script:range 500 500)))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Count|Should -Be 99
        $script:calls.Count|Should -Be 1
        $script:calls.Clear()
        $script:pages=@((& $script:page (& $script:range 1 100)),(& $script:page @()))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Count|Should -Be 100
        $script:calls.Count|Should -Be 2
    }

    It 'lists a cache once when a page repeats it' {
        $script:pages=@((& $script:page (& $script:range 1 100)),(& $script:page (& $script:range 100 102)))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Id -join ','|Should -BeExactly ((1..102) -join ',')
    }

    It 'gives up after one hundred full pages' {
        $full=& $script:page (& $script:range 1 100)
        $script:pages=@(1..101|ForEach-Object {$full})
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingTooLong'
        $script:calls.Count|Should -Be 100
        $script:calls[99]|Should -BeExactly (& $script:listing 100)
    }

    It 'accepts a hundredth page that is short' {
        $full=& $script:page (& $script:range 1 100)
        $script:pages=@(1..99|ForEach-Object {$full})+@((& $script:page (& $script:range 101 101)))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Count|Should -Be 101
        $script:calls.Count|Should -Be 100
    }

    It 'refuses a listing that holds a cache of <Label>' -ForEach @(
        @{Label='the default branch';Ref='refs/heads/develop'}
        @{Label='another pull request';Ref='refs/pull/70/merge'}
        @{Label='the same pull request in another case';Ref='refs/pull/7/Merge'}
        @{Label='the head of the pull request';Ref='refs/pull/7/head'}
        @{Label='no ref';Ref=$null}
    ) {
        $script:pages=@((& $script:page @((& $script:cache 1),(& $script:cache 2 10 $Ref))))
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingUnfiltered'
    }

    It 'refuses a listing that is <Label>' -ForEach @(
        @{Label='empty';Text=''}
        @{Label='not JSON';Text='gh: not found'}
        @{Label='truncated';Text='{"actions_caches":['}
        @{Label='an array';Text='[]'}
        @{Label='an array of pages';Text='[{"actions_caches":[]}]'}
        @{Label='a number';Text='5'}
        @{Label='an object without caches';Text='{"total_count":0}'}
        @{Label='an object with null caches';Text='{"actions_caches":null}'}
        @{Label='an object with one cache outside an array';Text='{"actions_caches":{"id":1,"ref":"refs/pull/7/merge","key":"k","size_in_bytes":1}}'}
        @{Label='nested deeper than a listing';Text='{"actions_caches":[{"a":{"b":{"c":{"d":{"e":{"f":{"g":{"h":1}}}}}}}}]}'}
    ) {
        $script:pages=@($Text)
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'
    }

    It 'reads a listing nested <Depth> containers deep: <Outcome>' -ForEach @(
        @{Depth=8;Outcome='listed'}
        @{Depth=9;Outcome='refused'}
    ) {
        # The page, its list and the cache are three containers; the others nest under a field GitHub could add.
        $nested=('{"x":'*($Depth-3))+'1'+('}'*($Depth-3))
        $script:pages=@('{"actions_caches":[{"id":1,"ref":"refs/pull/7/merge","key":"k","size_in_bytes":1,"created_at":"2026-12-01T10:00:00Z","extra":'+$nested+'}]}')
        if($Outcome -ceq 'listed'){@(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command).Count|Should -Be 1}
        else{{Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'}
    }

    It 'refuses a later page that is not JSON instead of reading the page before it again' {
        $script:pages=@((& $script:page (& $script:range 1 100)),'gh: not found')
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'
        $script:calls.Count|Should -Be 2
    }

    It 'refuses a cache <Label>' -ForEach @(
        @{Label='that is a number';Entry=5}
        @{Label='without id';Entry=@{ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a text id';Entry=@{id='12';ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with an id of zero';Entry=@{id=0;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a negative id';Entry=@{id=-4;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a fractional id';Entry=@{id=1.5;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='without size';Entry=@{id=1;ref='refs/pull/7/merge';key='k';created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a negative size';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=-1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a text size';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes='1';created_at='2026-12-01T10:00:00Z'}}
        @{Label='without key';Entry=@{id=1;ref='refs/pull/7/merge';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a numeric key';Entry=@{id=1;ref='refs/pull/7/merge';key=7;size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='without creation date';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='with a numeric creation date';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at=20261201}}
        @{Label='with a creation date without zone';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00'}}
        @{Label='with a creation date in another zone';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00+01:00'}}
        @{Label='with a creation date followed by a line break';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at="2026-12-01T10:00:00Z`n"}}
        @{Label='with a creation date preceded by a space';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at=' 2026-12-01T10:00:00Z'}}
        @{Label='with an impossible creation date';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-02-30T10:00:00Z'}}
        @{Label='with eight fraction digits';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00.12345678Z'}}
        # The date parser reads this date: only the exact-case pattern refuses it.
        @{Label='with a lowercase separator and zone';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01t10:00:00z'}}
    ) {
        $script:pages=@((ConvertTo-Json -Depth 5 -Compress -InputObject @{actions_caches=@(,$Entry)}))
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'
    }

    It 'refuses a null cache without reading a member of it' {
        $script:pages=@('{"actions_caches":[null]}')
        # Stop makes a strict-mode read of a member of null terminating, so only the shape check may fail.
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command -ErrorAction Stop}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'
    }

    It 'checks the shape of a cache before its ref' {
        $script:pages=@((ConvertTo-Json -Depth 5 -Compress -InputObject @{actions_caches=@(,@{id=0;ref='refs/heads/develop';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'})}))
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheListingInvalid'
    }

    It 'lets a failure of the GitHub CLI through' {
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand {param($arguments) throw 'PullRequestMetadataUnavailable: gh'}}|Should -Throw -ExpectedMessage 'PullRequestMetadataUnavailable: gh'
    }

    It 'rejects the repository <Repository>' -ForEach @(
        @{Repository='repository'}
        @{Repository='owner/repository/extra'}
        @{Repository='owner/repo sitory'}
        @{Repository='owner/repository?ref=x'}
        @{Repository="owner/repository`n"}
        @{Repository='/repository'}
        @{Repository='owner/'}
    ) {
        {Get-QuietPullRequestCaches -Repository $Repository -Number 7 -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Get-QuietPullRequestCaches'
        {Remove-QuietPullRequestCaches -Repository $Repository -Number 7 -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Remove-QuietPullRequestCaches'
        $script:calls.Count|Should -Be 0
    }

    It 'accepts the repository <Repository>' -ForEach @(@{Repository='serard-lab/Quietly'},@{Repository='o_1/r-2.x'}) {
        $script:pages=@((& $script:page @()))
        $null=Get-QuietPullRequestCaches -Repository $Repository -Number 7 -GitHubCommand $script:command
        $script:calls[0]|Should -BeExactly "api --method GET repos/$Repository/actions/caches -f ref=refs/pull/7/merge -f per_page=100 -f page=1"
    }

    It 'rejects the pull request number <Number>' -ForEach @(@{Number=0},@{Number=-7}) {
        {Get-QuietPullRequestCaches -Repository 'owner/repository' -Number $Number -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Get-QuietPullRequestCaches'
        {Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number $Number -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Remove-QuietPullRequestCaches'
    }

    It 'names the scope of the requested pull request' {
        $script:pages=@((& $script:page @(,(& $script:cache 1 10 'refs/pull/2147483647/merge'))))
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 2147483647 -GitHubCommand $script:command).Id|Should -Be 1
        $script:calls[0]|Should -BeExactly 'api --method GET repos/owner/repository/actions/caches -f ref=refs/pull/2147483647/merge -f per_page=100 -f page=1'
    }

    It 'reads a creation date with <Label> as a UTC instant' -ForEach @(
        @{Label='seven fraction digits';Text='2026-12-21T03:27:08.8842231Z';Ticks=8842231}
        @{Label='one fraction digit';Text='2026-12-21T03:27:08.8Z';Ticks=8000000}
        @{Label='no fraction';Text='2026-12-21T03:27:08Z';Ticks=0}
    ) {
        $script:pages=@((& $script:page @(,(& $script:cache 1 10 $script:ref 'k' $Text))))
        $created=@(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command)[0].Created
        $created|Should -Be ([datetimeoffset]::new(2026,12,21,3,27,8,[timespan]::Zero).AddTicks($Ticks))
        $created.Offset|Should -Be ([timespan]::Zero)
    }

    It 'runs the GitHub CLI through the bounded process helper by default' {
        Mock Invoke-QuietPullRequestTool -ModuleName $script:module.Name {
            $script:calls.Add($FilePath+' '+($ArgumentList -join ' '))
            $script:roots=@($script:roots)+@($WorkspaceRoot)
            & $script:page @(,(& $script:cache 5))
        }
        $script:roots=@()
        @(Get-QuietPullRequestCaches -Repository 'owner/repository' -Number 7).Id|Should -Be 5
        $script:calls -join ';'|Should -BeExactly ('gh '+(& $script:listing 1))
        [IO.Directory]::Exists($script:roots[0])|Should -BeTrue
    }
}

Describe 'Remove-QuietPullRequestCaches' {
    BeforeEach {
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:failing=@()
        $script:pages=@((& $script:page @((& $script:cache 11 100),(& $script:cache 12 250),(& $script:cache 13 3000000000))))
        $script:deletions={@($script:calls|Where-Object {$_ -clike 'api --method DELETE *'})}
    }

    It 'only reports without Apply' {
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -GitHubCommand $script:command
        @($report.PSObject.Properties.Name) -join ','|Should -BeExactly 'Repository,Ref,Found,Bytes,Kept,Deleted,Failed'
        $report.Kept|Should -Be 0 -Because 'without a family every cache is selected and none is kept'
        $report.Repository|Should -BeExactly 'owner/repository'
        $report.Ref|Should -BeExactly 'refs/pull/7/merge'
        $report.Found|Should -Be 3
        $report.Bytes|Should -Be 3000000350
        $report.Bytes|Should -BeOfType ([long])
        $report.Deleted|Should -Be 0
        $report.Failed|Should -Be 0
        (& $script:deletions).Count|Should -Be 0
        $script:calls.Count|Should -Be 1
    }

    It 'deletes every listed cache with Apply, in listing order' {
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command
        (& $script:deletions) -join ';'|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/caches/11;api --method DELETE repos/owner/repository/actions/caches/12;api --method DELETE repos/owner/repository/actions/caches/13'
        $script:calls[0]|Should -BeExactly (& $script:listing 1)
        $report.Found|Should -Be 3
        $report.Deleted|Should -Be 3
        $report.Failed|Should -Be 0
        $report.Bytes|Should -Be 3000000350
    }

    It 'previews the deletion without deleting' {
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -WhatIf -GitHubCommand $script:command
        (& $script:deletions).Count|Should -Be 0
        $report.Found|Should -Be 3
        $report.Deleted|Should -Be 0
    }

    It 'names the scope, the repository and the number of caches in its WhatIf message' {
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -WhatIf -GitHubCommand $script:command}finally{$null=Stop-Transcript}
        ([IO.File]::ReadAllText($transcript) -replace '\s+',' ')|Should -BeLike '*What if: Performing the operation "Delete 3 GitHub Actions caches" on target "refs/pull/7/merge of owner/repository".*'
    }

    It 'reports zeros for a pull request without cache' {
        $script:pages=@((& $script:page @()))
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command
        $report.Found|Should -Be 0
        $report.Bytes|Should -Be 0
        $report.Bytes|Should -BeOfType ([long])
        $report.Deleted|Should -Be 0
        $script:calls.Count|Should -Be 1
    }

    It 'deletes a single cache' {
        $script:pages=@((& $script:page @(,(& $script:cache 42 9))))
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command
        (& $script:deletions) -join ';'|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/caches/42'
        $report.Found|Should -Be 1
        $report.Deleted|Should -Be 1
        $report.Bytes|Should -Be 9
    }

    It 'keeps deleting after a failure, then fails with the count' {
        $script:failing=@('12')
        {Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheDeleteFailed: 1 of 3'
        (& $script:deletions).Count|Should -Be 3
        $script:calls[-1]|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/caches/13'
        $script:failing=@('11','12','13')
        {Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command}|Should -Throw -ExpectedMessage 'PullRequestCacheDeleteFailed: 3 of 3'
    }

    It 'deletes nothing when the listing <Label>' -ForEach @(
        @{Label='holds a cache of another ref';Caches=@(@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'},@{id=2;ref='refs/heads/develop';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'});Code='PullRequestCacheListingUnfiltered'}
        @{Label='holds a malformed cache';Caches=@(@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'},@{id=0;ref='refs/pull/7/merge';key='k';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'});Code='PullRequestCacheListingInvalid'}
    ) {
        $script:pages=@((ConvertTo-Json -Depth 5 -Compress -InputObject @{actions_caches=@($Caches)}))
        {Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false -GitHubCommand $script:command}|Should -Throw -ExpectedMessage $Code
        (& $script:deletions).Count|Should -Be 0
    }

    It 'runs the listing and the deletions through the bounded process helper by default' {
        Mock Invoke-QuietPullRequestTool -ModuleName $script:module.Name {
            $script:calls.Add($FilePath+' '+($ArgumentList -join ' '))
            if($ArgumentList[2] -ceq 'GET'){& $script:page @(,(& $script:cache 5))}
        }
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply -Confirm:$false
        $script:calls -join ';'|Should -BeExactly ('gh '+(& $script:listing 1)+';gh api --method DELETE repos/owner/repository/actions/caches/5')
        $report.Deleted|Should -Be 1
    }

    It 'deletes exactly the listed caches, whatever the pages and the failures' {
        $null=Invoke-QuietProperty -Name 'pull-request-caches-delete-exactly-listed' -Seed $script:seed -Count 40 -Generator {param($random)
            $count=$random.Next(0,230)
            [pscustomobject]@{Count=$count;Failing=[string[]]@(1..3|ForEach-Object {[string]$random.Next(1,260)}|Sort-Object -Unique);Apply=($random.Next(0,4) -gt 0)}
        } -Property {param($case)
            $script:calls=[Collections.Generic.List[string]]::new()
            $ids=@(if($case.Count){1..$case.Count})
            $script:pages=@(for($start=0;$start -le $case.Count;$start+=100){& $script:page @($ids|Select-Object -Skip $start -First 100|ForEach-Object {& $script:cache $_ 2})})
            $script:failing=@($case.Failing)
            $expectedFailures=@($case.Failing|Where-Object {[int]$_ -le $case.Count}).Count
            $report=$null;$failure=$null
            try{$report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -Apply:$case.Apply -Confirm:$false -GitHubCommand $script:command}catch{$failure=$_.Exception.Message}
            $deleted=@($script:calls|Where-Object {$_ -clike 'api --method DELETE *'}|ForEach-Object {$_ -replace '\A.*/',''})
            if(!$case.Apply){
                if($deleted.Count -or $failure -or $report.Found -ne $case.Count -or $report.Bytes -ne 2*$case.Count){throw 'a report-only run deleted or misreported'}
                return
            }
            if(($deleted -join ',') -cne ($ids -join ',')){throw 'the deletions are not the listed caches'}
            if($expectedFailures){if($failure -cne "PullRequestCacheDeleteFailed: $expectedFailures of $($case.Count)"){throw "unexpected failure: $failure"}}
            elseif($failure -or $report.Deleted -ne $case.Count -or $report.Failed -ne 0){throw "unexpected outcome: $failure"}
        }
    }
}

Describe 'Remove-QuietPullRequestCaches -SupersededFamily' {
    BeforeAll {
        $script:families=@('serard-lab-quietcli-buildkit-v2','serard-lab-quietcli-ci-archive-v1')
        $script:key={param([string]$Family,[string]$Scope,[int]$Seed,[string]$Suffix='')$Family+'-'+$Scope+'-'+(& $script:hash $Seed)+$Suffix}
        $script:deleted={@($script:calls|Where-Object {$_ -clike 'api --method DELETE *'}|ForEach-Object {[long]($_ -replace '\A.*/','')})}
        $script:remove={param([object[]]$Caches,[string[]]$Family=$script:families)
            $script:pages=@((& $script:page $Caches))
            Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -SupersededFamily $Family -Apply -Confirm:$false -GitHubCommand $script:command
        }
    }
    BeforeEach {
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:failing=@()
    }

    It 'keeps the newest cache of each family and target, and deletes the older ones in listing order' {
        $report=& $script:remove @(
            (& $script:cache 1 100 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 200 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-musl-x64' 2) '2026-12-20T02:00:00Z')
            (& $script:cache 3 300 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 3) '2026-12-21T01:00:00Z')
            (& $script:cache 4 400 $script:ref (& $script:key 'serard-lab-quietcli-ci-archive-v1' 'linux-x64' 4) '2026-12-19T01:00:00Z')
            (& $script:cache 5 500 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-musl-x64' 5) '2026-12-19T02:00:00Z')
            (& $script:cache 6 600 $script:ref (& $script:key 'serard-lab-quietcli-ci-archive-v1' 'linux-x64' 6) '2026-12-21T05:00:00Z')
            (& $script:cache 7 700 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 7) '2026-12-19T09:00:00Z')
        )
        (& $script:deleted) -join ','|Should -BeExactly '1,4,5,7'
        $report.Found|Should -Be 4
        $report.Bytes|Should -Be 1700
        $report.Kept|Should -Be 3 -Because 'buildkit linux-x64, buildkit linux-musl-x64 and the linux-x64 archive each keep one'
        $report.Deleted|Should -Be 4
    }

    It 'leaves a cache of another family or of an unknown shape alone' {
        $report=& $script:remove @(
            (& $script:cache 1 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 2) '2026-12-21T01:00:00Z')
            (& $script:cache 3 1 $script:ref (& $script:key 'serard-lab-quietcli-nuget' 'Linux-X64' 3) '2026-12-01T01:00:00Z')
            (& $script:cache 4 1 $script:ref (& $script:key 'serard-lab-quietcli-nuget' 'Linux-X64' 4) '2026-12-02T01:00:00Z')
            (& $script:cache 5 1 $script:ref 'serard-lab-quietcli-buildkit-v2-linux-x64-abc' '2026-12-01T01:00:00Z')
            (& $script:cache 6 1 $script:ref ('serard-lab-quietcli-buildkit-v2-linux-x64-'+(& $script:hash 171).ToUpperInvariant()) '2026-12-01T01:00:00Z')
            (& $script:cache 7 1 $script:ref ('serard-lab-quietcli-buildkit-v2-'+(& $script:hash 7)) '2026-12-01T01:00:00Z')
            (& $script:cache 8 1 $script:ref ('Xserard-lab-quietcli-buildkit-v2-linux-x64-'+(& $script:hash 8)) '2026-12-01T01:00:00Z')
            (& $script:cache 9 1 $script:ref ('serard-lab-quietcli-buildkit-v2-linux-x64-'+(& $script:hash 9)+'0') '2026-12-01T01:00:00Z')
            (& $script:cache 10 1 $script:ref ('serard-lab-quietcli-buildkit-v2-linux-x64-'+(& $script:hash 10)+"-renew`n") '2026-12-01T01:00:00Z')
            (& $script:cache 11 1 $script:ref ('serard-lab-quietcli-buildkit-v2-linux x64-'+(& $script:hash 11)) '2026-12-01T01:00:00Z')
            (& $script:cache 12 1 $script:ref ('serard-lab-quietcli-buildkit-v2--'+(& $script:hash 12)) '2026-12-01T01:00:00Z')
        )
        (& $script:deleted) -join ','|Should -BeExactly '1'
        $report.Kept|Should -Be 1
    }

    It 'reads a renewed archive key as one of its family and target' {
        $report=& $script:remove @(
            (& $script:cache 1 1 $script:ref (& $script:key 'serard-lab-quietcli-ci-archive-v1' 'linux-arm64' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 1 $script:ref (& $script:key 'serard-lab-quietcli-ci-archive-v1' 'linux-arm64' 2 '-renew-50720626353-1') '2026-12-21T01:00:00Z')
            (& $script:cache 3 1 $script:ref (& $script:key 'serard-lab-quietcli-ci-archive-v1' 'linux-musl-arm64' 3 '-renew-1-2') '2026-12-19T01:00:00Z')
        )
        (& $script:deleted) -join ','|Should -BeExactly '1'
        $report.Kept|Should -Be 2
    }

    It 'keeps the higher id of two caches saved in the same instant' {
        $at='2026-12-21T01:00:00.5Z'
        $null=& $script:remove @(
            (& $script:cache 20 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 1) $at)
            (& $script:cache 30 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 2) $at)
            (& $script:cache 10 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 3) $at)
        )
        (& $script:deleted) -join ','|Should -BeExactly '20,10'
    }

    It 'compares instants, not the text of their dates' {
        # In text order the date without a fraction comes last, since 'Z' sorts after '.': it is the older one.
        $null=& $script:remove @(
            (& $script:cache 1 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 1) '2026-12-21T10:00:00.5Z')
            (& $script:cache 2 1 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 2) '2026-12-21T10:00:00Z')
        )
        (& $script:deleted) -join ','|Should -BeExactly '2'
    }

    It 'groups a key once when two listed families start it' {
        $report=& $script:remove @(
            (& $script:cache 1 1 $script:ref (& $script:key 'f-a' 'x' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 1 $script:ref (& $script:key 'f' 'a-x' 2) '2026-12-21T01:00:00Z')
            (& $script:cache 3 1 $script:ref (& $script:key 'f' 'a-y' 3) '2026-12-19T01:00:00Z')
        ) @('f','f-a')
        (& $script:deleted) -join ','|Should -BeExactly '1'
        $report.Kept|Should -Be 2 -Because 'f-a-x and f-a-y keep one each'
    }

    It 'deletes nothing and keeps nothing when no cache belongs to a family' {
        $report=& $script:remove @(,(& $script:cache 1 5 $script:ref 'serard-lab-quietcli-nuget-Linux-X64-abc'))
        $report.Found|Should -Be 0
        $report.Kept|Should -Be 0
        $report.Bytes|Should -Be 0
        (& $script:deleted).Count|Should -Be 0
        $script:calls.Count|Should -Be 1
    }

    It 'only reports the superseded caches without Apply, and previews them with WhatIf' {
        $caches=@(
            (& $script:cache 1 7 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 9 $script:ref (& $script:key 'serard-lab-quietcli-buildkit-v2' 'linux-x64' 2) '2026-12-21T01:00:00Z')
        )
        $script:pages=@((& $script:page $caches))
        $report=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -SupersededFamily $script:families -GitHubCommand $script:command
        $report.Found|Should -Be 1
        $report.Bytes|Should -Be 7
        $report.Kept|Should -Be 1
        (& $script:deleted).Count|Should -Be 0
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -SupersededFamily $script:families -Apply -WhatIf -GitHubCommand $script:command}finally{$null=Stop-Transcript}
        ([IO.File]::ReadAllText($transcript) -replace '\s+',' ')|Should -BeLike '*What if: Performing the operation "Delete 1 GitHub Actions caches" on target "refs/pull/7/merge of owner/repository".*'
        (& $script:deleted).Count|Should -Be 0
    }

    It 'rejects the family <Label>' -ForEach @(
        @{Label='list that is empty';Family=@()}
        @{Label='that is empty';Family=@('')}
        @{Label='that ends with a hyphen';Family=@('serard-lab-quietcli-buildkit-v2-')}
        @{Label='that starts with a hyphen';Family=@('-buildkit')}
        @{Label='with a space';Family=@('build kit')}
        @{Label='with a regular expression';Family=@('buildkit.*')}
        @{Label='with a line break';Family=@("buildkit`n")}
    ) {
        {Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -SupersededFamily $Family -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Remove-QuietPullRequestCaches'
        $script:calls.Count|Should -Be 0
    }

    It 'accepts the family <Family>' -ForEach @(@{Family='a'},@{Family='serard-lab-quietcli-ci-archive-v1'},@{Family='A.b_c-9'}) {
        $script:pages=@((& $script:page @()))
        (Remove-QuietPullRequestCaches -Repository 'owner/repository' -Number 7 -SupersededFamily $Family -GitHubCommand $script:command).Found|Should -Be 0
    }

    It 'treats a family as text, never as a pattern' {
        $report=& $script:remove @(
            (& $script:cache 1 1 $script:ref (& $script:key 'aXb' 'x' 1) '2026-12-20T01:00:00Z')
            (& $script:cache 2 1 $script:ref (& $script:key 'aXb' 'x' 2) '2026-12-21T01:00:00Z')
        ) @('a.b')
        (& $script:deleted).Count|Should -Be 0
        $report.Kept|Should -Be 0
    }

    It 'keeps exactly the newest cache of every group, whatever the listing order' {
        $null=Invoke-QuietProperty -Name 'pull-request-caches-keep-newest' -Seed $script:seed -Count 40 -Generator {param($random)
            $scopes='linux-x64','linux-musl-x64','linux-arm64'
            $count=$random.Next(0,40)
            [pscustomobject]@{Caches=@(@(if($count){1..$count})|ForEach-Object {
                [pscustomobject]@{Id=[long]$_;Family=$script:families[$random.Next(0,2)];Scope=$scopes[$random.Next(0,3)];Minute=$random.Next(0,50)}
            }|Sort-Object {$random.Next()})}
        } -Property {param($case)
            $script:calls=[Collections.Generic.List[string]]::new()
            $listed=@($case.Caches|ForEach-Object {& $script:cache $_.Id 1 $script:ref (& $script:key $_.Family $_.Scope ([int]$_.Id)) ('2026-12-21T10:{0:00}:00Z' -f $_.Minute)})
            $report=& $script:remove $listed
            $newest=@($case.Caches|Group-Object Family,Scope|ForEach-Object {($_.Group|Sort-Object Minute,Id -Descending|Select-Object -First 1).Id})
            $expected=@($case.Caches|Where-Object {$_.Id -notin $newest}|ForEach-Object {$_.Id})
            if(((& $script:deleted) -join ',') -cne ($expected -join ',')){throw "deleted $((& $script:deleted) -join ','), expected $($expected -join ',')"}
            if($report.Kept -ne $newest.Count){throw "kept $($report.Kept), expected $($newest.Count)"}
        }
    }
}
