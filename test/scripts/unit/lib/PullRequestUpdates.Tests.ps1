#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'PullRequestUpdates'
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:head='a'*40
}

Describe 'Invoke-QuietPullRequestTool' {
    It 'returns trimmed standard output only' {
        Mock Invoke-CiProcess -ModuleName PullRequestUpdates {
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text='  first'}) $State
            & $OnOutput ([pscustomobject]@{Stream='stderr';Text='warning'}) $State
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text='second'}) $State
            [pscustomobject]@{Outcome='Success'}
        }
        Invoke-QuietPullRequestTool -WorkspaceRoot $TestDrive -FilePath git -ArgumentList @('status')|Should -BeExactly "first`nsecond"
        Should -Invoke Invoke-CiProcess -ModuleName PullRequestUpdates -Exactly 1 -ParameterFilter {$FilePath -ceq 'git' -and $WorkingDirectory -ceq $TestDrive -and $TimeoutSeconds -eq 60 -and ($ArgumentList -join ' ') -ceq 'status'}
    }

    It 'fails on <Label>' -ForEach @(
        @{Label='a failed process';Outcome='Failed';Size=10}
        @{Label='output beyond 256 KiB';Outcome='Success';Size=262145}
    ) {
        $script:size=$Size;$script:outcome=$Outcome
        Mock Invoke-CiProcess -ModuleName PullRequestUpdates {& $OnOutput ([pscustomobject]@{Stream='stdout';Text=('x'*$script:size)}) $State;[pscustomobject]@{Outcome=$script:outcome}}
        {Invoke-QuietPullRequestTool -WorkspaceRoot $TestDrive -FilePath gh -ArgumentList @('pr')}|Should -Throw -ExpectedMessage 'PullRequestMetadataUnavailable: gh'
    }

    It 'accepts exactly 256 KiB of output' {
        Mock Invoke-CiProcess -ModuleName PullRequestUpdates {& $OnOutput ([pscustomobject]@{Stream='stdout';Text=('x'*262144)}) $State;[pscustomobject]@{Outcome='Success'}}
        (Invoke-QuietPullRequestTool -WorkspaceRoot $TestDrive -FilePath gh -ArgumentList @('pr')).Length|Should -Be 262144
    }

    It 'accepts only git and gh' {
        {Invoke-QuietPullRequestTool -WorkspaceRoot $TestDrive -FilePath pwsh -ArgumentList @()}|Should -Throw
    }
}

Describe 'Send-QuietPullRequestUpdate' {
    BeforeEach {
        $script:url='git@github.com:Owner/Repo.git'
        $script:list='[{"number":7,"headRefName":"feature/box"}]'
        $script:view=('{"headRefOid":"'+$script:head+'","commits":[{"oid":"'+('a1234567'+('1'*32))+'","messageHeadline":"Add box"},{"oid":"'+('2'*40)+'","messageHeadline":"Fix box"}]}')
        $script:revision=$script:head
        $script:comments='{"comments":[{"body":"unrelated"}]}'
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:posted=$null;$script:postedFile=$null;$script:description=$null;$script:descriptionFile=$null;$script:postedBytes=$null;$script:descriptionBytes=$null
        $script:messages=[Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName PullRequestUpdates {$script:messages.Add([string]$Object)}
        Mock Invoke-QuietPullRequestTool -ModuleName PullRequestUpdates {
            param($WorkspaceRoot,$FilePath,$ArgumentList)
            $script:calls.Add($FilePath+' '+($ArgumentList -join ' '))
            switch -CaseSensitive ($FilePath+' '+$ArgumentList[0]+' '+$ArgumentList[1]){
                'git remote get-url'{return $script:url}
                'gh pr list'{return $script:list}
                'gh pr view'{if($ArgumentList -contains 'comments'){return $script:comments};return $script:view}
                'git rev-parse --verify'{return $script:revision}
                'gh pr comment'{$script:postedFile=$ArgumentList[-1];$script:postedBytes=[IO.File]::ReadAllBytes($ArgumentList[-1]);$script:posted=[IO.File]::ReadAllText($ArgumentList[-1]);return 'https://github.com/Owner/Repo/pull/7#issuecomment-1'}
                'gh pr edit'{$script:descriptionFile=$ArgumentList[-1];$script:descriptionBytes=[IO.File]::ReadAllBytes($ArgumentList[-1]);$script:description=[IO.File]::ReadAllText($ArgumentList[-1]);return 'https://github.com/Owner/Repo/pull/7'}
            }
            throw "unexpected call: $FilePath $($ArgumentList -join ' ')"
        }
        $marker="<!-- quietly:push-update:$($script:head) -->"
    }

    It 'comments the commit list of the one open PR at the pushed checkpoint' {
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false
        $script:posted|Should -BeExactly (@(
            $marker
            "Pushed checkpoint ``$($script:head)`` on ``feature/box``."
            ''
            'Current PR commits:'
            ''
            '- `a123456` Add box'
            '- `2222222` Fix box'
            ''
            'Validation: no local suite was launched by this push. GitHub checks determine qualification; this comment does not assert success.'
            '') -join "`n")
        [IO.File]::Exists($script:postedFile)|Should -BeFalse
        $script:postedFile|Should -Match ('\A'+[regex]::Escape([IO.Path]::GetTempPath())+'quietly-pr-update-[0-9a-f]{32}\.md\z')
        $script:postedBytes[0]|Should -Be ([byte][char]'<')
        @($script:calls)|Should -Be @(
            'git remote get-url origin'
            'gh pr list --repo Owner/Repo --head feature/box --state open --limit 2 --json number,headRefName'
            'gh pr view 7 --repo Owner/Repo --json headRefOid,commits'
            'git rev-parse --verify refs/heads/feature/box'
            'gh pr view 7 --repo Owner/Repo --json comments'
            "gh pr comment 7 --repo Owner/Repo --body-file $($script:postedFile)")
        @($script:messages)|Should -Be @('PR update: https://github.com/Owner/Repo/pull/7#issuecomment-1')
    }

    It 'comments on a checkpoint named by SHA-256' {
        $revision='b'*64
        $script:view=$script:view.Replace($script:head,$revision)
        $script:revision=$revision
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false
        $script:posted|Should -Match ([regex]::Escape("Pushed checkpoint ``$revision`` on"))
    }

    It 'comments once, with the pushed head and the Unicode commit headline, on every eligible branch prefix' {
        $script:view=('{"headRefOid":"'+$script:head+'","commits":[{"oid":"'+$script:head+'","messageHeadline":"Synthetic Unicode é漢 change"}]}')
        $null=Invoke-QuietProperty -Name 'pr-update-eligible-branches' -Seed (Get-QuietTestSeed) -Count 32 -Generator {
            param($random)
            @('fix/','feature/','chore/','release/','companion/')[$random.Next(5)]+'fixture-'+$random.Next()
        } -Property {
            param($branch)
            $script:list=ConvertTo-Json -Compress -InputObject @(@{number=7;headRefName=$branch})
            $script:posted=$null;$script:calls.Clear()
            Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch $branch -Confirm:$false
            @($script:calls|Where-Object {$_ -like 'gh pr comment *'}).Count -eq 1 -and
                $script:posted.Contains('Synthetic Unicode é漢 change') -and $script:posted.Contains($script:head) -and
                $script:posted.Contains("on ``$branch``") -and $script:posted.Contains('does not assert success')
        }
    }

    It 'still replaces the description when the checkpoint comment already exists' {
        $script:comments=ConvertTo-Json @{comments=@(@{body="$marker`nold"})}
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Description "Reviewed é漢 description`r`nValidated scope." -Confirm:$false
        $script:description|Should -BeExactly "Reviewed é漢 description`nValidated scope.`n"
        $script:posted|Should -BeNullOrEmpty
    }

    It 'recognizes the GitHub remote form <Url>' -ForEach @(
        @{Url='https://github.com/Owner/Repo'}
        @{Url='https://github.com/Owner/Repo.git'}
        @{Url='ssh://git@github.com/Owner/Repo.git/'}
    ) {
        $script:url=$Url
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false
        $script:calls|Should -Contain ('gh pr comment 7 --repo Owner/Repo --body-file '+$script:postedFile)
    }

    It 'posts a reviewed body with LF line endings for the matching branch' {
        $script:list='[{"number":7,"headRefName":"fix/box"}]'
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'fix/box' -Body "Changes`r`nValidated`rlocally" -Confirm:$false
        $script:posted|Should -BeExactly "$marker`nChanges`nValidated`nlocally`n"
    }

    It 'replaces the description from a deleted temporary file before commenting' {
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Body 'Done' -Description "Summary`r`nDetails" -Confirm:$false
        $script:description|Should -BeExactly "Summary`nDetails`n"
        $script:descriptionBytes[0]|Should -Be ([byte][char]'S')
        [IO.File]::Exists($script:descriptionFile)|Should -BeFalse
        $script:descriptionFile|Should -Match ('\A'+[regex]::Escape([IO.Path]::GetTempPath())+'quietly-pr-description-[0-9a-f]{32}\.md\z')
        $script:calls|Should -Contain "gh pr edit 7 --repo Owner/Repo --body-file $($script:descriptionFile)"
        $script:messages|Should -Contain 'PR description updated: https://github.com/Owner/Repo/pull/7'
        $script:calls.IndexOf(($script:calls|Where-Object {$_ -like 'gh pr edit *'}))|Should -BeLessThan $script:calls.IndexOf(($script:calls|Where-Object {$_ -like 'gh pr comment *'}))
    }

    It 'accepts a description of exactly 60000 characters' {
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Description ('x'*60000) -Confirm:$false
        $script:description.Length|Should -Be 60001
    }

    It 'rejects an empty or oversized description' -ForEach @(@{Text='   '},@{Text=('x'*60001)},@{Text=$null}) {
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Description $Text -Confirm:$false}|Should -Throw -ExpectedMessage 'PullRequestDescriptionInvalid'
        $script:posted|Should -BeNullOrEmpty
    }

    It 'does not repeat a checkpoint comment' {
        $script:comments=ConvertTo-Json @{comments=@(@{body="$marker`nold"})}
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false
        $script:posted|Should -BeNullOrEmpty
        @($script:messages)|Should -Be @("PR update already exists for $($script:head)")
    }

    It 'skips <Label>' -ForEach @(
        @{Label='an ineligible branch';Branch='doc/box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='a branch without a supported prefix';Branch='features/box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='the delivery branch';Branch='develop';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='a plural companion prefix';Branch='companions/box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='a dash instead of a slash';Branch='feature-box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='a capitalised prefix';Branch='Feature/box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=0;Message=$null}
        @{Label='a local file remote';Branch='feature/box';Url='file:///local/repository';List='[]';Calls=1;Message='PR update skipped: selected remote is not github.com.'}
        @{Label='a remote outside github.com';Branch='feature/box';Url='https://gitlab.com/Owner/Repo.git';List='[]';Calls=1;Message='PR update skipped: selected remote is not github.com.'}
        @{Label='a lookalike host';Branch='feature/box';Url='https://github.com.evil/Owner/Repo';List='[]';Calls=1;Message='PR update skipped: selected remote is not github.com.'}
        @{Label='a branch without an open PR';Branch='feature/box';Url='git@github.com:Owner/Repo.git';List='[]';Calls=2;Message='PR update skipped: no open PR exists for this branch.'}
    ) {
        $script:url=$Url;$script:list=$List
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch $Branch -Confirm:$false
        $script:calls.Count|Should -Be $Calls
        $script:posted|Should -BeNullOrEmpty
        @($script:messages)|Should -Be @($Message|Where-Object {$_})
    }

    It 'refuses <Label>' -ForEach @(
        @{Label='two open PRs';List='[{"number":7,"headRefName":"feature/box"},{"number":8,"headRefName":"feature/box"}]';Revision=('a'*40);Error='PullRequestUpdateAmbiguous'}
        @{Label='a PR for another head';List='[{"number":7,"headRefName":"Feature/box"}]';Revision=('a'*40);Error='PullRequestUpdateAmbiguous'}
        @{Label='a moved local branch';List='[{"number":7,"headRefName":"feature/box"}]';Revision=('b'*40);Error='PullRequestCheckpointChanged'}
    ) {
        $script:list=$List;$script:revision=$Revision
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false}|Should -Throw -ExpectedMessage $Error
        $script:posted|Should -BeNullOrEmpty
    }

    It 'refuses a PR head that is not a full commit id' {
        $script:view='{"headRefOid":"abc","commits":[]}';$script:revision='abc'
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false}|Should -Throw -ExpectedMessage 'PullRequestCheckpointChanged'
    }

    It 'requires a lowercase head and an exact local revision even for a case-only difference' {
        $script:revision=$script:head.ToUpperInvariant()
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false}|Should -Throw -ExpectedMessage 'PullRequestCheckpointChanged'
        $script:view=$script:view.Replace($script:head,$script:revision)
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Confirm:$false}|Should -Throw -ExpectedMessage 'PullRequestCheckpointChanged'
        $script:posted|Should -BeNullOrEmpty
    }

    It 'posts a comment of exactly 65000 characters' {
        # Marker + LF + body + LF.
        Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Body ('x'*(65000-$marker.Length-2)) -Confirm:$false
        $script:posted.Length|Should -Be 65000
    }

    It 'refuses an oversized comment' {
        {Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -Body ('x'*(65001-$marker.Length-2)) -Confirm:$false}|Should -Throw -ExpectedMessage 'PullRequestUpdateBodyTooLarge'
        $script:posted|Should -BeNullOrEmpty
    }

    It 'reads nothing under WhatIf and names the comment it would add' {
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{Send-QuietPullRequestUpdate -WorkspaceRoot $TestDrive -Remote origin -Branch 'feature/box' -WhatIf}finally{$null=Stop-Transcript}
        $script:calls.Count|Should -Be 0
        (([IO.File]::ReadAllText($transcript)) -replace '\s+',' ')|Should -BeLike '*"Comment on the existing GitHub pull request" on target "feature/box"*'
    }
}
