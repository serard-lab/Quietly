#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'MutationSeeds'
    $script:seed=Get-QuietTestSeed
    $script:name='serard-lab-quietcli-script-mutation-seed-Linux-batch-01'
    # One artifact as GitHub lists it. RunId $null leaves workflow_run out; a value of the Run hashtable replaces a field.
    $script:artifact={param([long]$Id,[string]$Name=$script:name,$RunId=500,$Branch='fix/x',$Head=1,[string]$Created='2026-12-20T10:00:00Z',[bool]$Expired=$false,[long]$Bytes=10)
        $entry=[ordered]@{id=$Id;node_id='x';name=$Name;size_in_bytes=$Bytes;url='u';archive_download_url='u';expired=$Expired;created_at=$Created;updated_at=$Created;expires_at=$Created}
        if($null -ne $RunId){$entry['workflow_run']=[ordered]@{id=$RunId;repository_id=1;head_repository_id=$Head;head_branch=$Branch;head_sha='abc'}}
        $entry
    }
    $script:page={param([object[]]$Artifacts=@())ConvertTo-Json -Depth 6 -Compress -InputObject ([ordered]@{total_count=$Artifacts.Count;artifacts=@($Artifacts)})}
    $script:runPage={param([object[]]$Runs=@())ConvertTo-Json -Depth 6 -Compress -InputObject ([ordered]@{workflow_runs=@($Runs)})}
    $script:run={param([long]$Id,[string]$Branch='fix/x',$Head=1,[string]$Trigger='pull_request')[ordered]@{id=$Id;head_branch=$Branch;event=$Trigger;head_repository_id=$Head}}
    # A GitHub CLI double: answers each listing from its own pages, a run without pages of its own with an empty one,
    # and fails the deletions named in $script:failing.
    $script:command={param($arguments)
        $script:calls.Add($arguments -join ' ')
        $endpoint=[string]$arguments[3]
        if($arguments[2] -ceq 'DELETE'){
            if(($endpoint -replace '\A.*/','') -in $script:failing){throw 'PullRequestMetadataUnavailable: gh'}
            return ''
        }
        $number=[int](@($arguments|Where-Object {$_ -clike 'page=*'})[0] -replace '\Apage=','')
        # @() keeps a single page whole: an if statement unrolls the array it outputs.
        $pages=@(if($endpoint -cmatch '/actions/runs/(?<run>[0-9]+)/artifacts\z'){$run=[long]$Matches['run'];$listed=@(foreach($key in @($script:runArtifacts.Keys)){if([long]$key -eq $run){$script:runArtifacts[$key]}});if($listed.Count){$listed}else{& $script:page}}elseif($endpoint.EndsWith('/actions/runs',[StringComparison]::Ordinal)){$script:runPages}else{$script:pages})
        if($number -le $pages.Count){$pages[$number-1]}
    }
    $script:find={param([string]$Branch='fix/x',[long]$Head=1,[string[]]$Trusted=@('develop'))
        Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId $Head -Branch $Branch -TrustedBranch $Trusted -GitHubCommand $script:command
    }
    $script:listing={param([int]$Page) "api --method GET repos/owner/repository/actions/artifacts -f name=$($script:name) -f per_page=100 -f page=$Page"}
    $script:projection='{workflow_runs: [.workflow_runs[] | {id, head_branch, event, head_repository_id: .head_repository.id}]}'
    $script:runListing={param([int]$Page) "api --method GET repos/owner/repository/actions/runs -f branch=fix/x -f event=pull_request -f per_page=100 -f page=$Page --jq $($script:projection)"}
    $script:range={param([long]$First,[long]$Last,$Branch='other') @($First..$Last|ForEach-Object {& $script:artifact $_ -Branch $Branch})}
}

Describe 'Find-QuietMutationSeed' {
    BeforeEach {
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:failing=@()
        $script:pages=@()
    }

    It 'finds nothing in an empty listing, with one exact request' {
        $script:pages=@((& $script:page))
        @(& $script:find).Count|Should -Be 0
        $script:calls -join ';'|Should -BeExactly (& $script:listing 1)
    }

    It 'returns the seed of the run''s own branch with its artifact, run, branch, date and origin' {
        $script:pages=@((& $script:page @(,(& $script:artifact 42 -RunId 7001 -Created '2026-12-20T10:00:00.25Z'))))
        $seed=& $script:find
        @($seed.PSObject.Properties.Name) -join ','|Should -BeExactly 'Id,RunId,Branch,Created,Own'
        $seed.Id|Should -Be 42
        $seed.Id|Should -BeOfType ([long])
        $seed.RunId|Should -Be 7001
        $seed.RunId|Should -BeOfType ([long])
        $seed.Branch|Should -BeExactly 'fix/x'
        $seed.Created|Should -Be ([datetimeoffset]::new(2026,12,20,10,0,0,250,[timespan]::Zero))
        $seed.Own|Should -BeTrue
    }

    It 'prefers a seed of its own branch to a newer one of a trusted branch' {
        $script:pages=@((& $script:page @((& $script:artifact 1 -Branch 'develop' -Created '2026-12-21T10:00:00Z'),(& $script:artifact 2 -Created '2026-12-01T10:00:00Z'))))
        $seed=& $script:find
        $seed.Id|Should -Be 2
        $seed.Own|Should -BeTrue
    }

    It 'falls back to the newest seed of a trusted branch of the repository' {
        $script:pages=@((& $script:page @(
            (& $script:artifact 1 -Branch 'develop' -Created '2026-12-19T10:00:00Z')
            (& $script:artifact 2 -Branch 'main' -Created '2026-12-21T10:00:00Z')
            (& $script:artifact 3 -Branch 'develop' -Created '2026-12-20T10:00:00Z')
            (& $script:artifact 4 -Branch 'feature/y' -Created '2026-12-22T10:00:00Z')
        )))
        $seed=& $script:find -Trusted @('develop','main')
        $seed.Id|Should -Be 2
        $seed.Branch|Should -BeExactly 'main'
        $seed.Own|Should -BeFalse
        (& $script:find -Trusted @('develop')).Id|Should -Be 3
        @(& $script:find -Trusted @()).Count|Should -Be 0 -Because 'a branch of another pull request is never trusted'
    }

    It 'never trusts a branch of a fork named like a trusted one' {
        $script:pages=@((& $script:page @(,(& $script:artifact 1 -Branch 'develop' -Head 99))))
        @(& $script:find).Count|Should -Be 0
    }

    It 'restores the seed of a fork''s own pull request branch for that pull request only' {
        $script:pages=@((& $script:page @((& $script:artifact 1 -Head 99 -Created '2026-12-19T10:00:00Z'),(& $script:artifact 2 -Head 1 -Created '2026-12-21T10:00:00Z'))))
        $seed=& $script:find -Head 99
        $seed.Id|Should -Be 1 -Because 'the newer seed of the same branch name comes from another repository'
        $seed.Own|Should -BeTrue
        (& $script:find -Head 1).Id|Should -Be 2
    }

    It 'compares branch names with exact case' {
        $script:pages=@((& $script:page @((& $script:artifact 1 -Branch 'Fix/x'),(& $script:artifact 2 -Branch 'Develop'))))
        @(& $script:find).Count|Should -Be 0
    }

    It 'keeps the newest seed, then the higher artifact id' {
        $script:pages=@((& $script:page @(
            (& $script:artifact 5 -Created '2026-12-20T10:00:00Z')
            (& $script:artifact 9 -Created '2026-12-20T10:00:00.5Z')
            (& $script:artifact 7 -Created '2026-12-20T10:00:00.5Z')
            (& $script:artifact 8 -Created '2026-12-20T10:00:00Z')
        )))
        (& $script:find).Id|Should -Be 9
    }

    It 'compares instants, not the text of their dates' {
        # In text order the date without a fraction comes last, since 'Z' sorts after '.': it is the older one.
        $script:pages=@((& $script:page @((& $script:artifact 1 -Created '2026-12-20T10:00:00Z'),(& $script:artifact 2 -Created '2026-12-20T10:00:00.5Z'))))
        (& $script:find).Id|Should -Be 2
    }

    It 'accepts an empty seed and a run numbered 1' {
        $script:pages=@((& $script:page @(,(& $script:artifact 1 -RunId 1 -Bytes 0))))
        $seed=& $script:find
        $seed.Id|Should -Be 1
        $seed.RunId|Should -Be 1
    }

    It 'stops after a page of 99 seeds, one short of full' {
        $script:pages=@((& $script:page (& $script:range 1 99)),(& $script:page @(,(& $script:artifact 100))))
        @(& $script:find).Count|Should -Be 0
        $script:calls.Count|Should -Be 1
    }

    It 'skips <Label>' -ForEach @(
        @{Label='an expired seed';Changes=@{Expired=$true}}
        @{Label='a seed that names no run';Changes=@{RunId=$null}}
        @{Label='a seed of a run without head branch';Changes=@{Branch=$null}}
        @{Label='a seed of a run with an empty head branch';Changes=@{Branch=''}}
        @{Label='a seed of a run without head repository';Changes=@{Head=$null}}
    ) {
        $script:pages=@((& $script:page @((& $script:artifact 1 -Created '2026-12-01T10:00:00Z'),(& $script:artifact 2 -Created '2026-12-21T10:00:00Z' @Changes))))
        (& $script:find).Id|Should -Be 1
    }

    It 'ignores empty trusted names' {
        $script:pages=@((& $script:page @(,(& $script:artifact 1 -Branch 'develop'))))
        @(Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId 1 -Branch 'fix/x' -TrustedBranch @('','develop') -GitHubCommand $script:command).Id|Should -Be 1
        @(Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId 1 -Branch 'fix/x' -TrustedBranch $null -GitHubCommand $script:command).Count|Should -Be 0
        @(Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId 1 -Branch 'fix/x' -GitHubCommand $script:command).Count|Should -Be 0
    }

    It 'asks for the next page after a full one, and stops at the first short one' {
        $script:pages=@((& $script:page (& $script:range 1 100)),(& $script:page (@(& $script:range 101 101)+@(,(& $script:artifact 102)))),(& $script:page @(,(& $script:artifact 103))))
        (& $script:find).Id|Should -Be 102
        $script:calls -join ';'|Should -BeExactly ((& $script:listing 1),(& $script:listing 2) -join ';')
    }

    It 'finds a seed on a later page' {
        $script:pages=@((& $script:page (& $script:range 1 100)),(& $script:page (& $script:range 101 200)),(& $script:page @(,(& $script:artifact 201))))
        (& $script:find).Id|Should -Be 201
        $script:calls.Count|Should -Be 3
    }

    It 'gives up after twenty full pages, and accepts a short twentieth one' {
        $full=& $script:page (& $script:range 1 100)
        $script:pages=@(1..21|ForEach-Object {$full})
        {& $script:find}|Should -Throw -ExpectedMessage 'MutationSeedListingTooLong'
        $script:calls.Count|Should -Be 20
        $script:calls[19]|Should -BeExactly (& $script:listing 20)
        $script:calls.Clear()
        $script:pages=@(1..19|ForEach-Object {$full})+@((& $script:page @(,(& $script:artifact 9999))))
        (& $script:find).Id|Should -Be 9999
        $script:calls.Count|Should -Be 20
    }

    It 'refuses a listing that holds an artifact named <Label>' -ForEach @(
        @{Label='otherwise';Name='serard-lab-quietcli-script-mutation-seed-Linux-batch-02'}
        @{Label='in another case';Name='serard-lab-quietcli-script-mutation-seed-linux-batch-01'}
    ) {
        $script:pages=@((& $script:page @((& $script:artifact 1),(& $script:artifact 2 -Name $Name -Expired $true))))
        {& $script:find}|Should -Throw -ExpectedMessage 'MutationSeedListingUnfiltered'
    }

    It 'refuses a listing that is <Label>' -ForEach @(
        @{Label='empty';Text=''}
        @{Label='not JSON';Text='gh: not found'}
        @{Label='truncated';Text='{"artifacts":['}
        @{Label='an array';Text='[]'}
        @{Label='a number';Text='5'}
        @{Label='an object without artifacts';Text='{"total_count":0}'}
        @{Label='an object with null artifacts';Text='{"artifacts":null}'}
        @{Label='an object with one artifact outside an array';Text='{"artifacts":{"id":1}}'}
        @{Label='nested deeper than a listing';Text='{"artifacts":[{"a":{"b":{"c":{"d":{"e":{"f":{"g":{"h":1}}}}}}}}]}'}
    ) {
        $script:pages=@($Text)
        {& $script:find}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
    }

    It 'refuses an artifact <Label>' -ForEach @(
        @{Label='that is a number';Entry=5}
        @{Label='that is null';Entry=$null}
        @{Label='without id';Remove='id'}
        @{Label='with an id of zero';Set=@{id=0}}
        @{Label='with a text id';Set=@{id='1'}}
        @{Label='with a fractional id';Set=@{id=1.5}}
        @{Label='without name';Remove='name'}
        @{Label='with a numeric name';Set=@{name=1}}
        @{Label='without size';Remove='size_in_bytes'}
        @{Label='with a negative size';Set=@{size_in_bytes=-1}}
        @{Label='with a text size';Set=@{size_in_bytes='1'}}
        @{Label='without expiry';Remove='expired'}
        @{Label='with a text expiry';Set=@{expired='false'}}
        @{Label='without creation date';Remove='created_at'}
        @{Label='with a numeric creation date';Set=@{created_at=20261201}}
        @{Label='with a creation date without zone';Set=@{created_at='2026-12-01T10:00:00'}}
        @{Label='with a creation date followed by a line break';Set=@{created_at="2026-12-01T10:00:00Z`n"}}
        @{Label='with a creation date preceded by a space';Set=@{created_at=' 2026-12-01T10:00:00Z'}}
        @{Label='with an impossible creation date';Set=@{created_at='2026-02-30T10:00:00Z'}}
        @{Label='with eight fraction digits';Set=@{created_at='2026-12-01T10:00:00.12345678Z'}}
        # The date parser reads this date: only the exact-case pattern refuses it.
        @{Label='with a lowercase separator and zone';Set=@{created_at='2026-12-01t10:00:00z'}}
        @{Label='with a run that is text';Set=@{workflow_run='500'}}
        @{Label='with a run that is a list';Set=@{workflow_run=@(1)}}
        @{Label='with a run without id';Run=@{id=$null}}
        @{Label='with a run id of zero';Run=@{id=0}}
        @{Label='with a text run id';Run=@{id='500'}}
        @{Label='with a numeric head branch';Run=@{head_branch=5}}
        @{Label='with a text head repository';Run=@{head_repository_id='1'}}
    ) {
        $entry=if($_.ContainsKey('Entry')){$Entry}else{
            $value=& $script:artifact 1
            if($_.ContainsKey('Remove')){$value.Remove($Remove)}
            if($_.ContainsKey('Set')){foreach($name in $Set.Keys){$value[$name]=$Set[$name]}}
            if($_.ContainsKey('Run')){foreach($name in $Run.Keys){if($null -eq $Run[$name]){$value['workflow_run'].Remove($name)}else{$value['workflow_run'][$name]=$Run[$name]}}}
            $value
        }
        $script:pages=@((ConvertTo-Json -Depth 6 -Compress -InputObject ([ordered]@{artifacts=@(,$entry)})))
        # Stop makes a strict-mode read of a member of null terminating, so only the shape check may fail.
        {& $script:find -ErrorAction Stop}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
    }

    It 'reads a listing nested eight levels deep and refuses one level more' {
        $nested={param([int]$Levels)$inner='1';foreach($level in 1..$Levels){$inner='{"x":'+$inner+'}'};$inner}
        $entry=(& $script:page @(,(& $script:artifact 1))) -replace '\A\{"total_count":1,"artifacts":\[\{',''
        $script:pages=@('{"artifacts":[{"extra":'+(& $nested 5)+','+$entry)
        (& $script:find).Id|Should -Be 1
        $script:pages=@('{"artifacts":[{"extra":'+(& $nested 6)+','+$entry)
        {& $script:find}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
    }

    It 'reads a run whose head branch and head repository are null' {
        $value=& $script:artifact 1
        $value['workflow_run']['head_branch']=$null
        $value['workflow_run']['head_repository_id']=$null
        $script:pages=@((ConvertTo-Json -Depth 6 -Compress -InputObject ([ordered]@{artifacts=@($value,(& $script:artifact 2 -Created '2026-12-01T10:00:00Z'))})))
        (& $script:find).Id|Should -Be 2
    }

    It 'checks the shape of an artifact before its name' {
        $value=& $script:artifact 0 -Name 'another'
        $script:pages=@((ConvertTo-Json -Depth 6 -Compress -InputObject ([ordered]@{artifacts=@(,$value)})))
        {& $script:find}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
    }

    It 'lets a failure of the GitHub CLI through' {
        {Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId 1 -Branch 'x' -GitHubCommand {param($arguments) throw 'PullRequestMetadataUnavailable: gh'}}|Should -Throw -ExpectedMessage 'PullRequestMetadataUnavailable: gh'
    }

    It 'rejects <Label> before calling GitHub' -ForEach @(
        @{Label='a repository without owner';Arguments=@{Repository='repository'}}
        @{Label='a repository with a query';Arguments=@{Repository='owner/repository?x=1'}}
        @{Label='a repository with a line break';Arguments=@{Repository="owner/repository`n"}}
        @{Label='a name with a space';Arguments=@{Name='seed batch'}}
        @{Label='a name with a slash';Arguments=@{Name='seed/batch'}}
        @{Label='a name with an ampersand';Arguments=@{Name='seed&page=2'}}
        @{Label='an empty name';Arguments=@{Name=''}}
        @{Label='a repository id of zero';Arguments=@{RepositoryId=0}}
        @{Label='a negative head repository id';Arguments=@{HeadRepositoryId=-1}}
        @{Label='an empty branch';Arguments=@{Branch=''}}
    ) {
        $parameters=@{Repository='owner/repository';Name=$script:name;RepositoryId=1;HeadRepositoryId=1;Branch='fix/x';GitHubCommand=$script:command}
        foreach($key in $Arguments.Keys){$parameters[$key]=$Arguments[$key]}
        {Find-QuietMutationSeed @parameters}|Should -Throw -ErrorId 'ParameterArgumentValidationError*,Find-QuietMutationSeed'
        $script:calls.Count|Should -Be 0
    }

    It 'runs the GitHub CLI through the bounded process helper by default' {
        Mock Invoke-QuietPullRequestTool -ModuleName $script:module.Name {
            $script:calls.Add($FilePath+' '+($ArgumentList -join ' '))
            $script:roots=@($script:roots)+@($WorkspaceRoot)
            & $script:page @(,(& $script:artifact 5))
        }
        $script:roots=@()
        (Find-QuietMutationSeed -Repository 'owner/repository' -Name $script:name -RepositoryId 1 -HeadRepositoryId 1 -Branch 'fix/x').Id|Should -Be 5
        $script:calls -join ';'|Should -BeExactly ('gh '+(& $script:listing 1))
        [IO.Directory]::Exists($script:roots[0])|Should -BeTrue
    }

    It 'returns the seed a reference ranking picks, whatever the listing' {
        $null=Invoke-QuietProperty -Name 'mutation-seeds-find' -Seed $script:seed -Count 40 -Generator {param($random)
            $branches='fix/x','develop','main','other','Fix/x'
            $count=$random.Next(0,30)
            [pscustomobject]@{Artifacts=@(@(if($count){1..$count})|ForEach-Object {
                [pscustomobject]@{Id=[long]$_;Branch=$branches[$random.Next(0,5)];Head=[long]$random.Next(1,3);Minute=$random.Next(0,10);Expired=($random.Next(0,5) -eq 0)}
            }|Sort-Object {$random.Next()})}
        } -Property {param($case)
            $script:calls=[Collections.Generic.List[string]]::new()
            $script:pages=@((& $script:page @($case.Artifacts|ForEach-Object {& $script:artifact $_.Id -Branch $_.Branch -Head $_.Head -Expired $_.Expired -Created ('2026-12-20T10:{0:00}:00Z' -f $_.Minute)})))
            $seed=& $script:find
            $eligible=@($case.Artifacts|Where-Object {!$_.Expired -and (($_.Head -eq 1 -and $_.Branch -ceq 'fix/x') -or ($_.Head -eq 1 -and $_.Branch -ceq 'develop'))})
            $expected=$eligible|Sort-Object @{Expression={$_.Branch -ceq 'fix/x'};Descending=$true},@{Expression='Minute';Descending=$true},@{Expression='Id';Descending=$true}|Select-Object -First 1
            if(!$expected){if($seed){throw "found $($seed.Id) among no eligible seed"};return}
            if(!$seed -or $seed.Id -ne $expected.Id){throw "found $($seed.Id), expected $($expected.Id)"}
        }
    }
}

Describe 'Remove-QuietMutationSeeds' {
    BeforeEach {
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:failing=@()
        $script:runPages=@((& $script:runPage @((& $script:run 501),(& $script:run 502))))
        $script:runArtifacts=@{
            501=@((& $script:page @((& $script:artifact 11 -Bytes 100),(& $script:artifact 12 -Name 'serard-lab-quietcli-script-mutation-abc-batch-01-attempt1' -Bytes 7))))
            502=@((& $script:page @((& $script:artifact 21 -Name 'serard-lab-quietcli-script-mutation-seed-Linux-batch-02' -Bytes 250),(& $script:artifact 22 -Expired $true -Bytes 9))))
        }
        $script:remove={param([switch]$Apply)Remove-QuietMutationSeeds -Repository 'owner/repository' -Branch 'fix/x' -RepositoryId 1 -Apply:$Apply -Confirm:$false -GitHubCommand $script:command}
        $script:deletions={@($script:calls|Where-Object {$_ -clike 'api --method DELETE *'})}
        $script:artifactsOf={param([long]$Run,[int]$Page=1)"api --method GET repos/owner/repository/actions/runs/$Run/artifacts -f per_page=100 -f page=$Page"}
    }

    It 'only reports the seeds of the branch''s pull request runs without Apply' {
        $report=& $script:remove
        @($report.PSObject.Properties.Name) -join ','|Should -BeExactly 'Repository,Branch,Runs,Found,Bytes,Deleted,Failed'
        $report.Repository|Should -BeExactly 'owner/repository'
        $report.Branch|Should -BeExactly 'fix/x'
        $report.Runs|Should -Be 2
        $report.Found|Should -Be 2
        $report.Bytes|Should -Be 350
        $report.Bytes|Should -BeOfType ([long])
        $report.Deleted|Should -Be 0
        $report.Failed|Should -Be 0
        $script:calls -join ';'|Should -BeExactly ((& $script:runListing 1),(& $script:artifactsOf 501),(& $script:artifactsOf 502) -join ';')
    }

    It 'deletes every unexpired seed with Apply, in listing order, and nothing else' {
        $report=& $script:remove -Apply
        (& $script:deletions) -join ';'|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/artifacts/11;api --method DELETE repos/owner/repository/actions/artifacts/21'
        $report.Deleted|Should -Be 2
        $report.Failed|Should -Be 0
    }

    It 'previews the deletion without deleting' {
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$report=Remove-QuietMutationSeeds -Repository 'owner/repository' -Branch 'fix/x' -RepositoryId 1 -Apply -WhatIf -GitHubCommand $script:command}finally{$null=Stop-Transcript}
        ([IO.File]::ReadAllText($transcript) -replace '\s+',' ')|Should -BeLike '*What if: Performing the operation "Delete 2 script mutation seed artifacts" on target "fix/x of owner/repository".*'
        (& $script:deletions).Count|Should -Be 0
        $report.Found|Should -Be 2
        $report.Deleted|Should -Be 0
    }

    It 'leaves out the runs of another repository and those without one' {
        $script:runPages=@((& $script:runPage @((& $script:run 501 -Head 99),(& $script:run 502 -Head $null),(& $script:run 503))))
        $script:runArtifacts[503]=@((& $script:page @(,(& $script:artifact 31))))
        $report=& $script:remove -Apply
        $report.Runs|Should -Be 1
        (& $script:deletions) -join ';'|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/artifacts/31'
        @($script:calls|Where-Object {$_ -clike '*/runs/50[12]/artifacts*'}).Count|Should -Be 0
    }

    It 'reports zeros for a branch without run, with one request' {
        $script:runPages=@((& $script:runPage))
        $report=& $script:remove -Apply
        $report.Runs|Should -Be 0
        $report.Found|Should -Be 0
        $report.Bytes|Should -Be 0
        $report.Bytes|Should -BeOfType ([long])
        $script:calls.Count|Should -Be 1
    }

    It 'reads a run once when a page repeats it' {
        $script:runPages=@((& $script:runPage @(1..100|ForEach-Object {& $script:run (1000+$_)})),(& $script:runPage @((& $script:run 1100),(& $script:run 1101))))
        $script:runArtifacts=@{}
        $report=& $script:remove
        $report.Runs|Should -Be 101
        @($script:calls|Where-Object {$_ -clike '*/runs/1100/artifacts*'}).Count|Should -Be 1
        $script:calls[1]|Should -BeExactly (& $script:runListing 2)
    }

    It 'gives up after twenty full pages of runs, before any deletion' {
        $full=& $script:runPage @(1..100|ForEach-Object {& $script:run $_})
        $script:runPages=@(1..21|ForEach-Object {$full})
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage 'MutationSeedListingTooLong'
        $script:calls.Count|Should -Be 20
        $script:calls[19]|Should -BeExactly (& $script:runListing 20)
    }

    It 'stops after a page of 99 runs, and after a page of 99 artifacts of a run' {
        $script:runPages=@((& $script:runPage @(1..99|ForEach-Object {& $script:run $_})),(& $script:runPage @(,(& $script:run 9999))))
        $script:runArtifacts=@{}
        (& $script:remove).Runs|Should -Be 99
        @($script:calls|Where-Object {$_ -clike '*/actions/runs -f *'}).Count|Should -Be 1
        $script:calls.Clear()
        $script:runPages=@((& $script:runPage @(,(& $script:run 501))))
        $script:runArtifacts=@{501=@((& $script:page @(1..99|ForEach-Object {& $script:artifact $_})),(& $script:page @(,(& $script:artifact 100))))}
        (& $script:remove).Found|Should -Be 99
        $script:calls[-1]|Should -BeExactly (& $script:artifactsOf 501)
    }

    It 'accepts a short twentieth page of runs' {
        $full=& $script:runPage @(1..100|ForEach-Object {& $script:run $_})
        $script:runPages=@(1..19|ForEach-Object {$full})+@((& $script:runPage @(,(& $script:run 9999))))
        $script:runArtifacts=@{}
        (& $script:remove).Runs|Should -Be 101
    }

    It 'reads the next page of a run''s artifacts after a full one, up to ten' {
        $script:runPages=@((& $script:runPage @(,(& $script:run 501))))
        $script:runArtifacts=@{501=@((& $script:page @(1..100|ForEach-Object {& $script:artifact $_})),(& $script:page @(,(& $script:artifact 101))))}
        (& $script:remove).Found|Should -Be 101
        $script:calls[-1]|Should -BeExactly (& $script:artifactsOf 501 2)
        $script:calls.Clear()
        $full=& $script:page @(1..100|ForEach-Object {& $script:artifact $_})
        $script:runArtifacts=@{501=@(1..11|ForEach-Object {$full})}
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage 'MutationSeedListingTooLong'
        $script:calls[-1]|Should -BeExactly (& $script:artifactsOf 501 10)
        (& $script:deletions).Count|Should -Be 0
        $script:runArtifacts=@{501=@(1..9|ForEach-Object {$full})+@((& $script:page @(,(& $script:artifact 9999))))}
        (& $script:remove).Found|Should -Be 901 -Because 'nine full pages and the short tenth one are all read'
    }

    It 'deletes only the names that start with the seed prefix, with exact case' {
        $script:runPages=@((& $script:runPage @(,(& $script:run 501))))
        $script:runArtifacts=@{501=@((& $script:page @(
            (& $script:artifact 1 -Name 'serard-lab-quietcli-script-mutation-seed-')
            (& $script:artifact 2 -Name 'serard-lab-quietcli-script-mutation-Seed-Linux-batch-01')
            (& $script:artifact 3 -Name 'Xserard-lab-quietcli-script-mutation-seed-Linux-batch-01')
            (& $script:artifact 4 -Name 'serard-lab-quietcli-script-mutation-seedLinux')
        )))}
        $null=& $script:remove -Apply
        (& $script:deletions) -join ';'|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/artifacts/1'
    }

    It 'keeps deleting after a failure, then fails with the count' {
        $script:failing=@('11')
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage 'MutationSeedDeleteFailed: 1 of 2'
        (& $script:deletions).Count|Should -Be 2
        $script:calls[-1]|Should -BeExactly 'api --method DELETE repos/owner/repository/actions/artifacts/21'
        $script:failing=@('11','21')
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage 'MutationSeedDeleteFailed: 2 of 2'
    }

    It 'refuses a run listing that holds <Label>, before any deletion' -ForEach @(
        @{Label='a run of another branch';Run=@{head_branch='other'};Code='MutationSeedListingUnfiltered'}
        @{Label='a run of the branch in another case';Run=@{head_branch='Fix/x'};Code='MutationSeedListingUnfiltered'}
        @{Label='a run without branch';Run=@{head_branch=$null};Code='MutationSeedListingUnfiltered'}
        @{Label='a push run';Run=@{event='push'};Code='MutationSeedListingUnfiltered'}
        @{Label='a pull_request_target run';Run=@{event='pull_request_target'};Code='MutationSeedListingUnfiltered'}
        @{Label='a run of the event in another case';Run=@{event='Pull_Request'};Code='MutationSeedListingUnfiltered'}
        @{Label='a run without id';Run=@{id=$null};Code='MutationSeedListingInvalid'}
        @{Label='a run id of zero';Run=@{id=0};Code='MutationSeedListingInvalid'}
        @{Label='a text run id';Run=@{id='501'};Code='MutationSeedListingInvalid'}
        @{Label='a text head repository';Run=@{head_repository_id='1'};Code='MutationSeedListingInvalid'}
    ) {
        $bad=& $script:run 503
        foreach($name in $Run.Keys){$bad[$name]=$Run[$name]}
        $script:runPages=@((& $script:runPage @((& $script:run 501),$bad)))
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage $Code
        $script:calls.Count|Should -Be 1
    }

    It 'refuses a run that is not an object, and a run page that is <Label>' -ForEach @(
        @{Label='not JSON';Text='gh: not found'}
        @{Label='an object without runs';Text='{"total_count":0}'}
        @{Label='a list of runs that is not an array';Text='{"workflow_runs":{"id":1}}'}
        @{Label='a list that holds a number';Text='{"workflow_runs":[5]}'}
        @{Label='a list that holds null';Text='{"workflow_runs":[null]}'}
    ) {
        $script:runPages=@($Text)
        {& $script:remove -Apply -ErrorAction Stop}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
    }

    It 'refuses a malformed artifact of a run before any deletion' {
        $script:runArtifacts[502]=@('{"artifacts":[{"id":0}]}')
        {& $script:remove -Apply}|Should -Throw -ExpectedMessage 'MutationSeedListingInvalid'
        (& $script:deletions).Count|Should -Be 0
    }

    It 'rejects <Label> before calling GitHub' -ForEach @(
        @{Label='a repository without owner';Arguments=@{Repository='repository'}}
        @{Label='an empty branch';Arguments=@{Branch=''}}
        @{Label='a repository id of zero';Arguments=@{RepositoryId=0}}
    ) {
        $parameters=@{Repository='owner/repository';Branch='fix/x';RepositoryId=1;GitHubCommand=$script:command}
        foreach($key in $Arguments.Keys){$parameters[$key]=$Arguments[$key]}
        {Remove-QuietMutationSeeds @parameters}|Should -Throw -ErrorId 'ParameterArgumentValidationError*,Remove-QuietMutationSeeds'
        $script:calls.Count|Should -Be 0
    }

    It 'runs the listings and the deletions through the bounded process helper by default' {
        Mock Invoke-QuietPullRequestTool -ModuleName $script:module.Name {
            $script:calls.Add($FilePath+' '+($ArgumentList -join ' '))
            if($ArgumentList[2] -ceq 'DELETE'){return}
            if(([string]$ArgumentList[3]).EndsWith('/actions/runs',[StringComparison]::Ordinal)){return (& $script:runPage @(,(& $script:run 501)))}
            & $script:page @(,(& $script:artifact 5))
        }
        $report=Remove-QuietMutationSeeds -Repository 'owner/repository' -Branch 'fix/x' -RepositoryId 1 -Apply -Confirm:$false
        $script:calls -join ';'|Should -BeExactly ('gh '+(& $script:runListing 1)+';gh '+(& $script:artifactsOf 501)+';gh api --method DELETE repos/owner/repository/actions/artifacts/5')
        $report.Deleted|Should -Be 1
    }

    It 'deletes exactly the unexpired seeds of this repository''s runs, whatever the failures' {
        $null=Invoke-QuietProperty -Name 'mutation-seeds-remove' -Seed $script:seed -Count 40 -Generator {param($random)
            $names=$script:name,'serard-lab-quietcli-script-mutation-abc-batch-01-attempt1','serard-lab-quietcli-script-tests-x'
            $id=0
            $runs=$random.Next(0,6)
            [pscustomobject]@{Apply=($random.Next(0,4) -gt 0);Runs=@(@(if($runs){1..$runs})|ForEach-Object {
                $count=$random.Next(0,5)
                [pscustomobject]@{Id=[long](600+$_);Head=[long]$random.Next(1,3);Artifacts=@(@(if($count){1..$count})|ForEach-Object {
                    $id++
                    [pscustomobject]@{Id=[long]$id;Name=$names[$random.Next(0,3)];Expired=($random.Next(0,4) -eq 0)}
                })}
            });Failing=[string[]]@(1..2|ForEach-Object {[string]$random.Next(1,30)})}
        } -Property {param($case)
            $script:calls=[Collections.Generic.List[string]]::new()
            $script:failing=@($case.Failing)
            $script:runPages=@((& $script:runPage @($case.Runs|ForEach-Object {& $script:run $_.Id -Head $_.Head})))
            $script:runArtifacts=@{}
            foreach($run in $case.Runs){$script:runArtifacts[$run.Id]=@((& $script:page @($run.Artifacts|ForEach-Object {& $script:artifact $_.Id -Name $_.Name -Expired $_.Expired})))}
            $expected=@($case.Runs|Where-Object {$_.Head -eq 1}|ForEach-Object {$_.Artifacts}|Where-Object {!$_.Expired -and $_.Name -ceq $script:name}|ForEach-Object {[string]$_.Id})
            $failures=@($expected|Where-Object {$_ -in $case.Failing}).Count
            $report=$null;$failure=$null
            try{$report=Remove-QuietMutationSeeds -Repository 'owner/repository' -Branch 'fix/x' -RepositoryId 1 -Apply:$case.Apply -Confirm:$false -GitHubCommand $script:command}catch{$failure=$_.Exception.Message}
            $deleted=@($script:calls|Where-Object {$_ -clike 'api --method DELETE *'}|ForEach-Object {$_ -replace '\A.*/',''})
            if(!$case.Apply){
                if($deleted.Count -or $failure -or $report.Found -ne $expected.Count){throw 'a report-only run deleted or misreported'}
                return
            }
            if(($deleted -join ',') -cne ($expected -join ',')){throw "deleted $($deleted -join ','), expected $($expected -join ',')"}
            if($failures){if($failure -cne "MutationSeedDeleteFailed: $failures of $($expected.Count)"){throw "unexpected failure: $failure"}}
            elseif($failure -or $report.Deleted -ne $expected.Count){throw "unexpected outcome: $failure"}
        }
    }
}
