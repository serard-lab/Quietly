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
    $script:cache={param($Id,$Bytes=10,$Ref='refs/pull/7/merge',$Key='key')
        $entry=[ordered]@{}
        if($null -ne $Id){$entry['id']=$Id}
        if($null -ne $Ref){$entry['ref']=$Ref}
        if($null -ne $Key){$entry['key']=$Key}
        if($null -ne $Bytes){$entry['size_in_bytes']=$Bytes}
        $entry['created_at']='2026-12-01T10:00:00Z'
        $entry
    }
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
        @($caches[0].PSObject.Properties.Name) -join ','|Should -BeExactly 'Id,Key,Bytes'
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
        $script:pages=@('{"actions_caches":[{"id":1,"ref":"refs/pull/7/merge","key":"k","size_in_bytes":1,"extra":'+$nested+'}]}')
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
        @{Label='without id';Entry=@{ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='with a text id';Entry=@{id='12';ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='with an id of zero';Entry=@{id=0;ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='with a negative id';Entry=@{id=-4;ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='with a fractional id';Entry=@{id=1.5;ref='refs/pull/7/merge';key='k';size_in_bytes=1}}
        @{Label='without size';Entry=@{id=1;ref='refs/pull/7/merge';key='k'}}
        @{Label='with a negative size';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=-1}}
        @{Label='with a text size';Entry=@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes='1'}}
        @{Label='without key';Entry=@{id=1;ref='refs/pull/7/merge';size_in_bytes=1}}
        @{Label='with a numeric key';Entry=@{id=1;ref='refs/pull/7/merge';key=7;size_in_bytes=1}}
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
        $script:pages=@((ConvertTo-Json -Depth 5 -Compress -InputObject @{actions_caches=@(,@{id=0;ref='refs/heads/develop';key='k';size_in_bytes=1})}))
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
        @($report.PSObject.Properties.Name) -join ','|Should -BeExactly 'Repository,Ref,Found,Bytes,Deleted,Failed'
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
        @{Label='holds a cache of another ref';Caches=@(@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1},@{id=2;ref='refs/heads/develop';key='k';size_in_bytes=1});Code='PullRequestCacheListingUnfiltered'}
        @{Label='holds a malformed cache';Caches=@(@{id=1;ref='refs/pull/7/merge';key='k';size_in_bytes=1},@{id=0;ref='refs/pull/7/merge';key='k';size_in_bytes=1});Code='PullRequestCacheListingInvalid'}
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
