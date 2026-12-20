#requires -Version 7.7
# Runs the real entry point in a child pwsh against a fixture clone of a bare origin. The merged pull requests come
# from a saved gh pr list JSON file (-PullRequestsPath), so no test talks to GitHub.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name Remove-QuietMergedBranches
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Remove-QuietMergedBranches.ps1')
    $identity=@('-c','user.name=quiet-test','-c','user.email=quiet-test@invalid','-c','commit.gpgsign=false','-c','core.autocrlf=false')
    $git={param([string]$Repository,[string[]]$Arguments)
        $output=& git -C $Repository @identity @Arguments 2>&1
        if($LASTEXITCODE){throw ('git '+($Arguments -join ' ')+': '+($output -join "`n"))}
        ($output -join "`n").Trim()
    }
    $commit={param([string]$Repository,[string]$Path)
        $null=New-QuietTestFile ([IO.Path]::Combine($Repository,$Path)) ($Path+"`n")
        $null=& $git $Repository @('add','--',$Path)
        $null=& $git $Repository @('commit','-q','-m',('write '+$Path))
        & $git $Repository @('rev-parse','HEAD')
    }
    # A commit on top of the given one that no ref points to: the head GitHub merged, absent from every local branch.
    $orphan={param([string]$Repository,[string]$Parent,[string]$Message)
        & $git $Repository @('commit-tree','-p',$Parent,'-m',$Message,($Parent+'^{tree}'))
    }
    $pr={param([long]$Number,[string]$Head,[string]$Oid,[string]$Base='develop',[AllowNull()][string]$MergedAt='2026-11-18T10:00:00Z',[bool]$Fork=$false)
        [ordered]@{number=$Number;headRefName=$Head;headRefOid=$Oid;baseRefName=$Base;mergedAt=$MergedAt;isCrossRepository=$Fork}
    }
    # Every rule of the policy has a branch, and the work clone is on a merged branch. The repositories are built once;
    # each test gets its own copy.
    $layout={param([string]$Root)@{Root=$Root;Origin=[IO.Path]::Combine($Root,'origin.git');Work=[IO.Path]::Combine($Root,'work');Prs=[IO.Path]::Combine($Root,'prs.json')}}
    $buildTemplate={param([string]$Root)
        $fixture=& $layout $Root
        [void][IO.Directory]::CreateDirectory($Root)
        $null=& $git $Root @('init','-q','--bare','-b','develop',$fixture.Origin)
        $null=& $git $Root @('init','-q','-b','develop',$fixture.Work)
        foreach($setting in @(@('user.name','quiet-test'),@('user.email','quiet-test@invalid'),@('commit.gpgsign','false'),@('core.autocrlf','false'))){
            $null=& $git $fixture.Work (@('config')+$setting)
        }
        $base=& $commit $fixture.Work 'README.md'
        $null=& $git $fixture.Work @('remote','add','origin',$fixture.Origin)
        $null=& $git $fixture.Work @('push','-q','-u','origin','develop')
        $tips=@{}
        foreach($name in 'feature/merged','fix/behind','feature/ahead','fix/unknown-head','chore/no-pr','feature/fork','fix/unmerged','main','feature/current','feature/elsewhere'){
            $null=& $git $fixture.Work @('switch','-q','-c',$name,'develop')
            $tips[$name]=& $commit $fixture.Work (($name -replace '/','-')+'.txt')
        }
        $null=& $git $fixture.Work @('branch','chore/in-base','develop')
        $tips['chore/in-base']=$base
        $null=& $git $fixture.Work @('config','branch.feature/merged.remote','origin')
        $null=& $git $fixture.Work @('config','branch.feature/merged.merge','refs/heads/feature/merged')
        $null=& $git $fixture.Work @('switch','-q','feature/current')
        $aheadParent=& $git $fixture.Work @('rev-parse','feature/ahead~1')
        $prs=@(
            & $pr 1 'feature/merged' $tips['feature/merged']
            & $pr 2 'fix/behind' (& $orphan $fixture.Work $tips['fix/behind'] 'review fix pushed from GitHub')
            # The pull request was merged before the last local commit, which only exists here.
            & $pr 3 'feature/ahead' (& $orphan $fixture.Work $aheadParent 'merged head without the local commit')
            & $pr 4 'fix/unknown-head' ('e'*40)
            & $pr 5 'feature/fork' $tips['feature/fork'] -Fork $true
            & $pr 6 'fix/unmerged' $tips['fix/unmerged'] -MergedAt $null
            & $pr 7 'main' $tips['main']
            & $pr 8 'feature/current' $tips['feature/current']
            & $pr 9 'feature/elsewhere' $tips['feature/elsewhere']
            & $pr 10 'chore/no-pr' $tips['chore/no-pr'] -Base 'main'
        )
        $null=New-QuietTestFile $fixture.Prs (ConvertTo-Json -InputObject $prs -Depth 3)
        $tips
    }
    $template=[IO.Path]::Combine($TestDrive,'template')
    $templateTips=& $buildTemplate $template
    $newFixture={param([string]$Label)
        $fixture=& $layout (Copy-QuietTestDirectory -Source $template -Destination ([IO.Path]::Combine($TestDrive,$Label)))
        # The copied clone still names the template's origin; the worktree records absolute paths, so it is added here.
        $null=& $git $fixture.Work @('remote','set-url','origin',$fixture.Origin)
        $null=& $git $fixture.Work @('worktree','add','-q',[IO.Path]::Combine($fixture.Root,'elsewhere'),'feature/elsewhere')
        $fixture.Tips=$templateTips
        $fixture
    }
    $run={param($Fixture,[string[]]$Arguments)
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$Fixture.Work,'-PullRequestsPath',$Fixture.Prs)+$Arguments) -TimeoutSeconds 300
        $result.TimedOut|Should -BeFalse
        $text=($result.Output+"`n"+$result.Error) -replace '\x1B\[[0-?]*[ -/]*[@-~]','' -replace '\s+',' '
        $result|Add-Member -NotePropertyName Text -NotePropertyValue $text -PassThru
    }
    $branches={param($Fixture)@((& $git $Fixture.Work @('for-each-ref','--format=%(refname:short)','refs/heads/')).Split("`n")|Sort-Object)}
    $all=@('chore/in-base','chore/no-pr','develop','feature/ahead','feature/current','feature/elsewhere','feature/fork','feature/merged','fix/behind','fix/unknown-head','fix/unmerged','main')
}

AfterAll {
    # Git writes its objects read-only on Windows, in the template and in its copies; clear the flag so TestDrive can be removed.
    if([IO.Directory]::Exists($TestDrive)){
        foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
    }
}

Describe 'Remove-QuietMergedBranches.ps1' {
    It 'deletes exactly the branches a merged pull request contains, and their config' {
        $fixture=& $newFixture 'delete'
        $result=& $run $fixture @()
        $result.ExitCode|Should -Be 0 -Because $result.Text
        & $branches $fixture|Should -BeExactly @($all|Where-Object {$_ -notin 'feature/merged','fix/behind'}|Sort-Object)
        $result.Text|Should -Match ([regex]::Escape('Deleted feature/merged (was '+$fixture.Tips['feature/merged'].Substring(0,12)+', PR #1); restore with git branch feature/merged '+$fixture.Tips['feature/merged']))
        $result.Text|Should -Match 'Deleted fix/behind \(was [0-9a-f]{12}, PR #2\)'
        $null=& git -C $fixture.Work config --get-regexp '^branch\.feature/merged\.'
        $LASTEXITCODE|Should -Be 1 -Because 'the upstream settings of a deleted branch go with it'
        & $git $fixture.Work @('config','--get','branch.develop.remote')|Should -BeExactly 'origin' -Because 'other branch sections are kept'
        & $git $fixture.Work @('branch','--show-current')|Should -BeExactly 'feature/current'
        & $git $fixture.Work @('ls-remote','--heads','origin')|Should -Match 'refs/heads/develop' -Because 'the remote is never touched'
    }

    It 'also deletes a branch already in origin/develop with IncludeContainedInBase' {
        $fixture=& $newFixture 'contained'
        $result=& $run $fixture @('-IncludeContainedInBase')
        $result.ExitCode|Should -Be 0 -Because $result.Text
        & $branches $fixture|Should -BeExactly @($all|Where-Object {$_ -notin 'feature/merged','fix/behind','chore/in-base'}|Sort-Object)
        $result.Text|Should -Match 'Deleted chore/in-base \(was [0-9a-f]{12}, in refs/remotes/origin/develop\)'
    }

    It 'gives the reason of each decision and deletes nothing with PlanOnly' {
        $fixture=& $newFixture 'plan'
        $plan=Invoke-QuietScriptRemoveQuietMergedBranches -WorkspaceRoot $fixture.Work -PullRequestsPath $fixture.Prs -PlanOnly
        $reasons=@{}
        foreach($branch in $plan.Branches){$reasons[$branch.Branch]=$branch.Action+'/'+$branch.Reason+'/'+$branch.State}
        $reasons['feature/merged']|Should -BeExactly 'Delete/MergedPullRequest/Planned'
        $reasons['fix/behind']|Should -BeExactly 'Delete/MergedPullRequest/Planned'
        $reasons['feature/ahead']|Should -BeExactly 'Keep/AheadOfPullRequest/Kept'
        $reasons['fix/unknown-head']|Should -BeExactly 'Keep/PullRequestHeadUnknown/Kept'
        $reasons['feature/fork']|Should -BeExactly 'Keep/NoMergedPullRequest/Kept'
        $reasons['fix/unmerged']|Should -BeExactly 'Keep/NoMergedPullRequest/Kept'
        $reasons['chore/no-pr']|Should -BeExactly 'Keep/NoMergedPullRequest/Kept' -Because 'its pull request was merged into main, not develop'
        $reasons['chore/in-base']|Should -BeExactly 'Keep/ContainedInBaseOnly/Kept'
        $reasons['main']|Should -BeExactly 'Keep/Protected/Kept'
        $reasons['develop']|Should -BeExactly 'Keep/Protected/Kept'
        $reasons['feature/current']|Should -BeExactly 'Keep/CheckedOut/Kept'
        $reasons['feature/elsewhere']|Should -BeExactly 'Keep/CheckedOut/Kept' -Because 'a branch checked out in another worktree must survive'
        $plan.Planned|Should -BeExactly @('feature/merged','fix/behind')
        $plan.Deleted.Count|Should -Be 0
        $plan.MergedPullRequests|Should -Be 7
        & $branches $fixture|Should -BeExactly $all
    }

    It 'previews with WhatIf without reading the checkout or the pull requests' {
        $fixture=& $newFixture 'whatif'
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$fixture.Work,'-PullRequestsPath',[IO.Path]::Combine($fixture.Root,'missing.json'),'-WhatIf') -TimeoutSeconds 300
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        ($result.Output -replace '\s+',' ')|Should -Match ([regex]::Escape('Delete local branches merged into develop'))
        & $branches $fixture|Should -BeExactly $all
    }

    It 'refuses <Case> and deletes nothing' -ForEach @(
        @{Case='a work branch as base';Expected='WorkBranchBaseIsWorkBranch';Build={param($f)@('-WorkspaceRoot',$f.Work,'-PullRequestsPath',$f.Prs,'-BaseBranch','feature/x','-WhatIf')}}
        @{Case='a missing pull request file';Expected='MergedBranchPullRequestsMissing';Build={param($f)@('-WorkspaceRoot',$f.Work,'-PullRequestsPath',[IO.Path]::Combine($f.Root,'missing.json'))}}
        @{Case='a malformed pull request file';Expected='MergedBranchPullRequestsInvalid';Build={param($f)@('-WorkspaceRoot',$f.Work,'-PullRequestsPath',[IO.Path]::Combine($f.Root,'bad.json'))}}
        # Without a saved file the remote must name a github.com repository; this origin is a local bare repository.
        @{Case='a remote that is not on github.com';Expected='MergedBranchRemoteNotGitHub: origin';Build={param($f)@('-WorkspaceRoot',$f.Work)}}
        @{Case='a directory inside the checkout';Expected='MergedBranchCheckoutMismatch';Build={param($f)@('-WorkspaceRoot',[IO.Path]::Combine($f.Work,'sub'),'-PullRequestsPath',$f.Prs)}}
        @{Case='a missing origin/develop with IncludeContainedInBase';Expected='MergedBranchBaseMissing: refs/remotes/upstream/develop';Build={param($f)@('-WorkspaceRoot',$f.Work,'-PullRequestsPath',$f.Prs,'-Remote','upstream','-IncludeContainedInBase')}}
    ) {
        $fixture=& $newFixture ('refuse-'+[guid]::NewGuid().ToString('N').Substring(0,8))
        $null=New-QuietTestFile ([IO.Path]::Combine($fixture.Root,'bad.json')) '{"number":1}'
        $null=New-QuietTestFile ([IO.Path]::Combine($fixture.Work,'sub','keep.txt')) "keep`n"
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (& $Build $fixture) -TimeoutSeconds 300
        $text=($result.Output+"`n"+$result.Error) -replace '\x1B\[[0-?]*[ -/]*[@-~]','' -replace '\s+',' '
        $result.ExitCode|Should -Not -Be 0 -Because $text
        $text|Should -Match ([regex]::Escape($Expected))
        & $branches $fixture|Should -BeExactly $all
    }
}

Describe 'Invoke-QuietScriptRemoveQuietMergedBranches in process' {
    BeforeAll {
        # The child runs above are not measured by coverage; these runs take the same paths inside the test process. The
        # double of Invoke-CiProcess answers only what a test fakes (gh, the remote URL, a failing tool) and runs real git otherwise.
        $script:mergedLibrary=(Get-Command Invoke-QuietScriptRemoveQuietMergedBranches -CommandType Function).Module
        $script:realProcess=& $script:mergedLibrary {Get-Command Invoke-CiProcess -CommandType Function}
        $script:shared=& $newFixture 'in-process'
        $null=New-QuietTestFile ([IO.Path]::Combine($script:shared.Work,'sub','keep.txt')) "keep`n"
        $script:githubRemote={param($FilePath,$ArgumentList)
            if($FilePath -ceq 'gh'){return @{Text=[IO.File]::ReadAllText($script:shared.Prs)}}
            if($ArgumentList[0] -ceq 'remote'){return @{Text='https://github.com/quiet/repo.git'}}
        }
    }

    BeforeEach {
        $script:fake=$null
        Mock Invoke-CiProcess -ModuleName Remove-QuietMergedBranches {
            $answer=if($script:fake){& $script:fake $FilePath $ArgumentList}
            if($null -eq $answer){return & $script:realProcess @PesterBoundParameters}
            if($answer['Text']){$null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text=$answer['Text']}) $State}
            [pscustomobject]@{Outcome='Success';ExitCode=[int]$answer['ExitCode']}
        }
    }

    It 'deletes the merged and contained branches with their config' {
        $fixture=& $newFixture 'in-process-delete'
        $result=Invoke-QuietScriptRemoveQuietMergedBranches -WorkspaceRoot $fixture.Work -PullRequestsPath $fixture.Prs -IncludeContainedInBase -Confirm:$false 6>$null
        @($result.Deleted|Sort-Object)|Should -BeExactly @('chore/in-base','feature/merged','fix/behind')
        $result.Planned.Count|Should -Be 0
        @($result.Branches|Where-Object Action -eq 'Delete'|ForEach-Object {$_.State}|Sort-Object -Unique)|Should -BeExactly @('Deleted')
        & $branches $fixture|Should -BeExactly @($all|Where-Object {$_ -notin 'feature/merged','fix/behind','chore/in-base'}|Sort-Object)
        $null=& git -C $fixture.Work config --get-regexp '^branch\.feature/merged\.'
        $LASTEXITCODE|Should -Be 1
    }

    It 'reads the merged pull requests of the github.com remote with gh and warns at the limit' {
        $script:fake=$script:githubRemote
        $warnings=$null
        $result=Invoke-QuietScriptRemoveQuietMergedBranches -WorkspaceRoot $script:shared.Work -Limit 1 -PlanOnly -WarningVariable warnings -WarningAction SilentlyContinue
        $result.Repository|Should -BeExactly 'quiet/repo'
        $result.Source|Should -BeExactly 'gh pr list --repo quiet/repo'
        $result.Planned|Should -BeExactly @('feature/merged','fix/behind')
        "$($warnings[0])"|Should -BeLike 'MergedBranchLimitReached: 10 merged pull requests listed*'
        Should -Invoke Invoke-CiProcess -ModuleName Remove-QuietMergedBranches -Exactly 1 -ParameterFilter {$FilePath -ceq 'gh' -and ($ArgumentList -join ' ') -clike 'pr list --repo quiet/repo --state merged --base develop --limit 1 *'}
    }

    It 'refuses <Case>' -ForEach @(
        @{Case='an empty protected name';Expected='MergedBranchProtectedInvalid: empty name';Arguments=@{Protected=@('')};Fake=$null}
        @{Case='a directory inside the checkout';Expected='MergedBranchCheckoutMismatch: *';Arguments=@{Sub=$true};Fake=$null}
        @{Case='a missing pull request file';Expected='MergedBranchPullRequestsMissing: *';Arguments=@{PullRequestsPath='missing.json'};Fake=$null}
        @{Case='a remote that is not on github.com';Expected='MergedBranchRemoteNotGitHub: origin';Arguments=@{};Fake={param($FilePath,$ArgumentList) if($ArgumentList[0] -ceq 'remote'){@{Text='file:///srv/origin.git'}}}}
        @{Case='a remote of another repository';Expected='MergedBranchRemoteMismatch: origin is quiet/repo, not other/repo';Arguments=@{Repository='other/repo'};Fake='github'}
        @{Case='a missing base with IncludeContainedInBase';Expected='MergedBranchBaseMissing: refs/remotes/upstream/develop';Arguments=@{Remote='upstream';IncludeContainedInBase=$true;PullRequestsPath='prs'};Fake=$null}
        @{Case='a failing tool';Expected='MergedBranchToolFailed: git rev-parse --show-toplevel exited 1';Arguments=@{};Fake={param($FilePath,$ArgumentList) if($ArgumentList[0] -ceq 'rev-parse'){@{ExitCode=1}}}}
        @{Case='oversized tool output';Expected='MergedBranchMetadataTooLarge: git rev-parse';Arguments=@{};Fake={param($FilePath,$ArgumentList) if($ArgumentList[0] -ceq 'rev-parse'){@{Text=('x'*8388609)}}}}
    ) {
        $script:fake=if($Fake -ceq 'github'){$script:githubRemote}else{$Fake}
        $parameters=@{WorkspaceRoot=$script:shared.Work;PlanOnly=$true}
        foreach($name in $Arguments.Keys){$parameters[$name]=$Arguments[$name]}
        if($parameters.ContainsKey('Sub')){$parameters.Remove('Sub');$parameters.WorkspaceRoot=[IO.Path]::Combine($script:shared.Work,'sub');$parameters.PullRequestsPath=$script:shared.Prs}
        if($parameters['PullRequestsPath'] -ceq 'missing.json'){$parameters.PullRequestsPath=[IO.Path]::Combine($script:shared.Root,'missing.json')}
        if($parameters['PullRequestsPath'] -ceq 'prs'){$parameters.PullRequestsPath=$script:shared.Prs}
        {Invoke-QuietScriptRemoveQuietMergedBranches @parameters}|Should -Throw -ExpectedMessage $Expected
        & $branches $script:shared|Should -BeExactly $all
    }
}
