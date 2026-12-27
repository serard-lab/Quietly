#requires -Version 7.7
Set-StrictMode -Version Latest
# The entry point against a real clone is tested by integration/entrypoints/Remove-QuietMergedBranches.Tests.ps1. Here a
# double answers every Git and GitHub CLI command by its exact argument vector: a command no test announced fails the run.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library=Import-QuietTestLibrary -Name 'Remove-QuietMergedBranches'
    $script:fields='number,headRefName,headRefOid,baseRefName,mergedAt,isCrossRepository'
    $script:tips=@{}
    $digit=0
    foreach($name in 'merged','behind','ahead','unknown','contained','loose','main','current','develop'){
        # Every tip differs in its first twelve digits, which a deletion message shows, and holds letters.
        $script:tips[$name]=([string]$digit)+'123456789abcdef0123456789abcdef01234567'
        $digit++
    }
    $script:pullRequest={param([long]$Number,[string]$Head,[string]$Oid)
        [ordered]@{number=$Number;headRefName=$Head;headRefOid=$Oid;baseRefName='develop';mergedAt='2026-11-18T10:00:00Z';isCrossRepository=$false}
    }
    $script:remove={param([hashtable]$Parameters=@{})
        $arguments=@{WorkspaceRoot=$script:checkout;Confirm=$false}
        foreach($key in $Parameters.Keys){$arguments[$key]=$Parameters[$key]}
        Invoke-QuietScriptRemoveQuietMergedBranches @arguments
    }
    $script:answer={param([string]$Command,[string[]]$Lines=@(),[int]$ExitCode=0,[string]$Outcome='Success')
        $script:answers[$Command]=[pscustomobject]@{Lines=$Lines;ExitCode=$ExitCode;Outcome=$Outcome}
    }
    $script:whatIfText={param([scriptblock]$Action)
        # ShouldProcess writes its preview to the host only: a transcript keeps the text.
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript) -replace '\r?\n',''
    }
}

Describe 'Invoke-QuietScriptRemoveQuietMergedBranches' {
    BeforeEach {
        $script:checkout=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $script:answers=@{}
        $script:calls=[Collections.Generic.List[object]]::new()
        Mock Invoke-CiProcess -ModuleName Remove-QuietMergedBranches {
            $command=$FilePath+' '+($ArgumentList -join ' ')
            $script:calls.Add([pscustomobject]@{Command=$command;Directory=$WorkingDirectory;Timeout=$TimeoutSeconds})
            if(!$script:answers.ContainsKey($command)){throw ('UnannouncedCommand: '+$command)}
            $reply=$script:answers[$command]
            $null=& $OnOutput ([pscustomobject]@{Stream='stderr';Text='progress noise'}) $State
            foreach($line in $reply.Lines){$null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text=$line}) $State}
            [pscustomobject]@{Outcome=$reply.Outcome;ExitCode=$reply.ExitCode}
        }
        # Every rule of the policy has a branch. The last line ends with a tab, as for a branch without a worktree.
        $script:refs=@(
            "refs/heads/feature/merged`t$($tips.merged)`t","refs/heads/fix/behind`t$($tips.behind)`t","refs/heads/feature/ahead`t$($tips.ahead)`t"
            "refs/heads/fix/unknown`t$($tips.unknown)`t","refs/heads/feature/current`t$($tips.current)`t$checkout","refs/heads/main`t$($tips.main)`t"
            "refs/heads/develop`t$($tips.develop)`t","refs/heads/chore/contained`t$($tips.contained)`t","refs/heads/chore/loose`t$($tips.loose)`t"
        )
        $script:heads=@{behind='b'*40;ahead='a'*40;unknown='e'*40;guarded='d'*40}
        $script:pullRequests=@(
            & $pullRequest 1 'feature/merged' $tips.merged
            & $pullRequest 2 'fix/behind' $heads.behind
            & $pullRequest 3 'feature/ahead' $heads.ahead
            & $pullRequest 4 'fix/unknown' $heads.unknown
            & $pullRequest 5 'feature/current' $heads.guarded
            & $pullRequest 6 'main' $heads.guarded
        )
        $script:list='gh pr list --repo quiet/repo --state merged --base develop --limit 1000 --json '+$fields
        & $answer 'git rev-parse --show-toplevel' @($checkout)
        & $answer 'git remote get-url origin' @('https://github.com/quiet/repo.git')
        & $answer $list @(ConvertTo-Json -InputObject $pullRequests -Compress)
        & $answer 'git rev-parse --verify --quiet refs/remotes/origin/develop^{commit}' @($tips.develop)
        & $answer 'git for-each-ref --format=%(refname)%09%(objectname)%09%(worktreepath) refs/heads/' $refs
        & $answer "git merge-base --is-ancestor $($tips.behind) $($heads.behind)"
        & $answer "git merge-base --is-ancestor $($tips.ahead) $($heads.ahead)" -ExitCode 1
        & $answer "git merge-base --is-ancestor $($tips.unknown) $($heads.unknown)" -ExitCode 128
        & $answer "git merge-base --is-ancestor $($tips.contained) refs/remotes/origin/develop"
        & $answer "git merge-base --is-ancestor $($tips.loose) refs/remotes/origin/develop" -ExitCode 1
        $script:allowDeletion={
            & $answer 'git config --local --name-only --get-regexp ^branch\.' @('branch.feature/merged.remote','branch.feature/merged.merge','branch.FIX/BEHIND.remote','branch.develop.remote')
            & $answer "git update-ref -m Remove-QuietMergedBranches -d refs/heads/feature/merged $($tips.merged)"
            & $answer "git update-ref -m Remove-QuietMergedBranches -d refs/heads/fix/behind $($tips.behind)"
            & $answer 'git config --local --remove-section branch.feature/merged'
        }
        $script:commands={@($script:calls.Command)}
    }

    Context 'plan' {
        It 'gives the decision, the reason and the state of every branch, and deletes nothing' {
            $plan=& $remove @{PlanOnly=$true}
            @($plan.Branches|ForEach-Object {$_.Branch+' '+$_.Action+' '+$_.Reason+' '+$_.State})|Should -BeExactly @(
                'feature/merged Delete MergedPullRequest Planned'
                'fix/behind Delete MergedPullRequest Planned'
                'feature/ahead Keep AheadOfPullRequest Kept'
                'fix/unknown Keep PullRequestHeadUnknown Kept'
                'feature/current Keep CheckedOut Kept'
                'main Keep Protected Kept'
                'develop Keep Protected Kept'
                'chore/contained Keep ContainedInBaseOnly Kept'
                'chore/loose Keep NoMergedPullRequest Kept'
            )
            $plan.Planned|Should -BeExactly @('feature/merged','fix/behind')
            $plan.Deleted.Count|Should -Be 0
            $plan.Kept|Should -BeExactly @('feature/ahead','fix/unknown','feature/current','main','develop','chore/contained','chore/loose')
            $plan.PlanOnly|Should -BeExactly $true
            $plan.BaseBranch|Should -BeExactly 'develop'
            $plan.Repository|Should -BeExactly 'quiet/repo'
            $plan.Source|Should -BeExactly 'gh pr list --repo quiet/repo'
            $plan.MergedPullRequests|Should -Be 6
        }

        It 'runs every command in the checkout, for 120 seconds at most, and asks nothing about guarded branches or equal commits' {
            $null=& $remove @{PlanOnly=$true}
            & $commands|Should -BeExactly @(
                'git rev-parse --show-toplevel'
                'git remote get-url origin'
                $list
                'git rev-parse --verify --quiet refs/remotes/origin/develop^{commit}'
                'git for-each-ref --format=%(refname)%09%(objectname)%09%(worktreepath) refs/heads/'
                "git merge-base --is-ancestor $($tips.behind) $($heads.behind)"
                "git merge-base --is-ancestor $($tips.ahead) $($heads.ahead)"
                "git merge-base --is-ancestor $($tips.unknown) $($heads.unknown)"
                "git merge-base --is-ancestor $($tips.contained) refs/remotes/origin/develop"
                "git merge-base --is-ancestor $($tips.loose) refs/remotes/origin/develop"
            )
            @($calls.Directory|Select-Object -Unique)|Should -BeExactly @($checkout)
            @($calls.Timeout|Select-Object -Unique)|Should -Be @(120)
        }

        It 'protects the base and every protected name' {
            $script:answers.Clear()
            & $answer 'git rev-parse --show-toplevel' @($checkout)
            & $answer 'git remote get-url origin' @('https://github.com/quiet/repo')
            & $answer ('gh pr list --repo quiet/repo --state merged --base trunk --limit 1000 --json '+$fields) @('[]')
            & $answer 'git rev-parse --verify --quiet refs/remotes/origin/trunk^{commit}' @($tips.develop)
            & $answer 'git for-each-ref --format=%(refname)%09%(objectname)%09%(worktreepath) refs/heads/' @('trunk','develop','main','master'|ForEach-Object {"refs/heads/$_`t$($tips.main)`t"})
            $plan=& $remove @{PlanOnly=$true;BaseBranch='trunk'}
            @($plan.Branches.Reason)|Should -BeExactly @('Protected','Protected','Protected','Protected')
        }

        It 'plans without the base, which only explains a kept branch' {
            & $answer 'git rev-parse --verify --quiet refs/remotes/origin/develop^{commit}' -ExitCode 1
            $plan=& $remove @{PlanOnly=$true}
            ($plan.Branches|Where-Object Branch -CEQ 'chore/contained').Reason|Should -BeExactly 'NoMergedPullRequest'
            @(& $commands|Where-Object {$_ -like '*refs/remotes/origin/develop'})|Should -HaveCount 0
        }

        It 'also plans a branch that is in the base with IncludeContainedInBase' {
            $plan=& $remove @{PlanOnly=$true;IncludeContainedInBase=$true}
            $plan.Planned|Should -BeExactly @('feature/merged','fix/behind','chore/contained')
        }

        It 'reads a saved list, named by a path relative to the current location, instead of asking GitHub' {
            $null=New-QuietTestFile ([IO.Path]::Combine($checkout,'saved','prs.json')) (ConvertTo-Json -InputObject $pullRequests)
            Push-Location -LiteralPath $checkout
            try{$plan=& $remove @{PlanOnly=$true;PullRequestsPath='saved/prs.json';Limit=6;WarningVariable='warnings';WarningAction='SilentlyContinue'}}finally{Pop-Location}
            $plan.Source|Should -BeExactly ([IO.Path]::GetFullPath([IO.Path]::Combine($checkout,'saved/prs.json')))
            $plan.Planned|Should -BeExactly @('feature/merged','fix/behind')
            @(& $commands|Where-Object {$_ -like 'gh *' -or $_ -like 'git remote *'})|Should -HaveCount 0
        }

        It 'warns when GitHub lists as many pull requests as the limit, and only then' -ForEach @(
            @{Limit=6;Warned=$true;Saved=$false},@{Limit=7;Warned=$false;Saved=$false},@{Limit=6;Warned=$false;Saved=$true}
        ) {
            & $answer ('gh pr list --repo quiet/repo --state merged --base develop --limit '+$Limit+' --json '+$fields) @(ConvertTo-Json -InputObject $pullRequests -Compress)
            $arguments=@{WorkspaceRoot=$checkout;PlanOnly=$true;Limit=$Limit}
            if($Saved){$arguments.PullRequestsPath=New-QuietTestFile ([IO.Path]::Combine($checkout,'prs.json')) (ConvertTo-Json -InputObject $pullRequests)}
            $null=Invoke-QuietScriptRemoveQuietMergedBranches @arguments -WarningVariable warnings -WarningAction SilentlyContinue
            if($Warned){[string]$warnings[0]|Should -BeLike 'MergedBranchLimitReached: 6 merged pull requests listed;*'}else{@($warnings)|Should -HaveCount 0}
        }

        It 'accepts the expected repository in another case' {
            (& $remove @{PlanOnly=$true;Repository='Quiet/Repo'}).Repository|Should -BeExactly 'quiet/repo'
        }

        It 'accepts 8 MiB of command output and refuses more' {
            & $answer $list @('['+(' '*8388605)+']')
            { & $remove @{PlanOnly=$true} }|Should -Throw -ExpectedMessage 'UnannouncedCommand: git merge-base --is-ancestor*' -Because 'without pull requests every branch is compared with the base'
            & $answer $list @('['+(' '*8388606)+']')
            { & $remove @{PlanOnly=$true} }|Should -Throw -ExpectedMessage 'UnannouncedCommand: git merge-base --is-ancestor*'
            & $answer $list @('['+(' '*8388607)+']')
            { & $remove @{PlanOnly=$true} }|Should -Throw -ExpectedMessage 'MergedBranchMetadataTooLarge: gh pr'
        }
    }

    Context 'deletion' {
        It 'deletes the observed tips, then the config section of the exact name, and tells how to restore each branch' {
            & $allowDeletion
            $output=@(& $remove 6>&1)
            $result=$output[-1]
            $result.Deleted|Should -BeExactly @('feature/merged','fix/behind')
            $result.Planned.Count|Should -Be 0
            $result.PlanOnly|Should -BeExactly $false
            @($result.Branches|ForEach-Object {$_.State})|Should -BeExactly @('Deleted','Deleted','Kept','Kept','Kept','Kept','Kept','Kept','Kept')
            @($output|Select-Object -SkipLast 1|ForEach-Object {[string]$_})|Should -BeExactly @(
                "Deleted feature/merged (was $($tips.merged.Substring(0,12)), PR #1); restore with git branch feature/merged $($tips.merged)"
                "Deleted fix/behind (was $($tips.behind.Substring(0,12)), PR #2); restore with git branch fix/behind $($tips.behind)"
            )
            @(& $commands|Select-Object -Last 4)|Should -BeExactly @(
                'git config --local --name-only --get-regexp ^branch\.'
                "git update-ref -m Remove-QuietMergedBranches -d refs/heads/feature/merged $($tips.merged)"
                'git config --local --remove-section branch.feature/merged'
                "git update-ref -m Remove-QuietMergedBranches -d refs/heads/fix/behind $($tips.behind)"
            )
        }

        It 'names the base of a contained branch, in a checkout without any branch configuration' {
            & $allowDeletion
            & $answer 'git config --local --name-only --get-regexp ^branch\.' -ExitCode 1
            & $answer "git update-ref -m Remove-QuietMergedBranches -d refs/heads/chore/contained $($tips.contained)"
            $output=@(& $remove @{IncludeContainedInBase=$true} 6>&1)
            $output[-1].Deleted|Should -BeExactly @('feature/merged','fix/behind','chore/contained')
            [string]$output[2]|Should -BeExactly "Deleted chore/contained (was $($tips.contained.Substring(0,12)), in refs/remotes/origin/develop); restore with git branch chore/contained $($tips.contained)"
            @(& $commands|Where-Object {$_ -like '*--remove-section*'})|Should -HaveCount 0
        }

        It 'reads no configuration when no branch is deleted' {
            & $answer 'git for-each-ref --format=%(refname)%09%(objectname)%09%(worktreepath) refs/heads/' @("refs/heads/develop`t$($tips.develop)`t")
            $result=& $remove
            $result.Deleted.Count|Should -Be 0
            @(& $commands|Where-Object {$_ -like 'git config*'})|Should -HaveCount 0
        }
    }

    Context 'refusals' {
        It 'refuses <Case>' -ForEach @(
            @{Case='an empty protected name';Arguments=@{Protected=@('main',' ')};Expected='MergedBranchProtectedInvalid: empty name'}
            @{Case='an unexpected repository';Arguments=@{Repository='other/repo'};Expected='MergedBranchRemoteMismatch: origin is quiet/repo, not other/repo'}
        ) {
            $arguments=$Arguments
            { & $remove $arguments }|Should -Throw -ExpectedMessage $Expected
        }

        It 'refuses a directory inside the checkout, a missing saved list, a foreign remote and a missing base' {
            & $answer 'git rev-parse --show-toplevel' @([IO.Path]::GetDirectoryName($checkout))
            { & $remove }|Should -Throw -ExpectedMessage "MergedBranchCheckoutMismatch: $checkout is inside $([IO.Path]::GetDirectoryName($checkout))"
            & $answer 'git rev-parse --show-toplevel' @($checkout)
            $missing=[IO.Path]::Combine($checkout,'missing.json')
            { & $remove @{PullRequestsPath=$missing} }|Should -Throw -ExpectedMessage "MergedBranchPullRequestsMissing: $missing"
            & $answer 'git remote get-url origin' @('https://example.org/quiet/repo.git')
            { & $remove }|Should -Throw -ExpectedMessage 'MergedBranchRemoteNotGitHub: origin'
            & $answer 'git remote get-url origin' @('https://github.com/quiet/repo.git')
            & $answer 'git rev-parse --verify --quiet refs/remotes/origin/develop^{commit}' -ExitCode 1
            { & $remove @{IncludeContainedInBase=$true} }|Should -Throw -ExpectedMessage 'MergedBranchBaseMissing: refs/remotes/origin/develop'
        }

        It 'names the first two words of a command that <Case>' -ForEach @(
            @{Case='fails';ExitCode=2;Outcome='Failed'},@{Case='exceeds its time, whatever its exit code';ExitCode=0;Outcome='Timeout'}
        ) {
            & $answer 'git remote get-url origin' @() -ExitCode $ExitCode -Outcome $Outcome
            { & $remove }|Should -Throw -ExpectedMessage "MergedBranchToolFailed: git remote get-url exited $ExitCode"
        }

        It 'stops at the first failed step' {
            { Use-QuietTestNonTerminatingError -Module $library -Command Assert-QuietWorkBranchBase -Action { & $remove @{PlanOnly=$true} } }|Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            $calls.Count|Should -Be 0
        }
    }

    Context 'preview' {
        It 'previews the deletion or the plan of this checkout by default, without running a command' {
            $root=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($library.Path),'..','..'))
            & $whatIfText {Invoke-QuietScriptRemoveQuietMergedBranches -WhatIf}|Should -Match ([regex]::Escape("`"Delete local branches merged into develop`" on target `"$root`""))
            & $whatIfText {Invoke-QuietScriptRemoveQuietMergedBranches -PlanOnly -WhatIf}|Should -Match ([regex]::Escape("`"Plan the deletion of local branches merged into develop`" on target `"$root`""))
            $calls.Count|Should -Be 0
        }
    }
}
