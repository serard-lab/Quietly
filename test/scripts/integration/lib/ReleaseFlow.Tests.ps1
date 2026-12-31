#requires -Version 7.7
Set-StrictMode -Version Latest
# The release facade end to end against an owned repository, a private bare remote and a scripted GitHub double:
# real release commits, a real merge commit with two parents, annotated tags peeled on it, and real runspace stops.
# The unit tests cover every decision with doubles; this file proves the same flow against Git itself. Each case runs
# on its own repository.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library=(Import-QuietTestLibrary -Name 'ReleaseFlow').Path
    # Helpers shared by this session and the stopped runspaces, which load them from the same text.
    $script:helpers={
        function Invoke-ReleaseFlowFixtureGit {
            <#
            .SYNOPSIS
            Runs exact Git arguments in an owned fixture repository and returns Value, HasOutput and Lines.
            .PARAMETER World
            Synchronized fixture state.
            .PARAMETER Arguments
            Native Git arguments.
            .PARAMETER Directory
            Owned repository; the working fixture by default.
            #>
            param([hashtable]$World,[string[]]$Arguments,[string]$Directory)
            if(!$Directory){$Directory=$World.Fixture}
            $output=@(& git -C $Directory @Arguments 2>$null)
            if($LASTEXITCODE){throw ('ReleaseFlowFixtureGitFailed: '+($Arguments -join ' '))}
            $lines=[string[]]@($output|ForEach-Object {([string]$_).TrimEnd([char[]]"`r`n")}|Where-Object {$_.Trim()})
            [pscustomobject]@{Value=$(if($lines.Count){$lines[0]}else{''});HasOutput=[bool]$lines.Count;Lines=$lines}
        }

        function Complete-ReleaseFlowFakeMerge {
            <#
            .SYNOPSIS
            Merges one fake pull request with a real merge commit created in the bare remote, as GitHub would.
            .PARAMETER World
            Synchronized fixture state.
            .PARAMETER Number
            Fake pull request number.
            #>
            param([hashtable]$World,[int]$Number)
            $pr=$World.PullRequests[[string]$Number]
            $base=(Invoke-ReleaseFlowFixtureGit -World $World -Directory $World.Remote -Arguments @('rev-parse','--verify','refs/heads/develop')).Value
            if((Invoke-ReleaseFlowFixtureGit -World $World -Directory $World.Remote -Arguments @('rev-parse','--verify',($pr.HeadOid+'^1'))).Value -cne $base){throw 'FakeGitHubMergeRequiresUnmovedBase'}
            $merge=(Invoke-ReleaseFlowFixtureGit -World $World -Directory $World.Remote -Arguments @('commit-tree','-p',$base,'-p',$pr.HeadOid,'-m',('Merge pull request #'+$Number),($pr.HeadOid+'^{tree}'))).Value
            $null=Invoke-ReleaseFlowFixtureGit -World $World -Directory $World.Remote -Arguments @('update-ref','refs/heads/develop',$merge,$base)
            $pr.State='MERGED';$pr.MergeCommit=$merge
            $merge
        }

        function Invoke-ReleaseFlowFakeGitHub {
            <#
            .SYNOPSIS
            Scripted GitHub CLI double for pr list, create, view and merge, enforcing the required check like branch protection.
            .PARAMETER World
            Synchronized fixture state, shared with stopped runspaces.
            .PARAMETER Arguments
            Exact gh arguments produced by the release flow.
            #>
            param([hashtable]$World,[string[]]$Arguments)
            [void]$World.Calls.Add(($Arguments -join ' '))
            if($Arguments -ccontains '--admin' -or $Arguments -ccontains '--auto' -or $Arguments -ccontains '--squash' -or $Arguments -ccontains '--rebase'){throw 'FakeGitHubUnsafeMergeRequested'}
            $value={param($name) $position=[array]::IndexOf($Arguments,$name);if($position -lt 0){throw ('FakeGitHubMissingArgument: '+$name)};$Arguments[$position+1]}
            if($Arguments[0] -ceq 'api'){
                if($Arguments[1] -cmatch '\Arepos/fixture/repo/pulls/([1-9][0-9]*)\z'){
                    $item=$World.PullRequests[$Matches[1]]
                    return ConvertTo-Json -Depth 5 -Compress -InputObject @{
                        number=$item.Number;state=$item.State.ToLowerInvariant();draft=$false;body=$item.Body
                        head=@{sha=$item.HeadOid;ref=$item.Head};base=@{sha='e'*40;ref='develop'};merge_commit_sha='f'*40
                    }
                }
                if($Arguments -ccontains 'repos/fixture/repo/actions/workflows/companions-ci.yml/runs'){
                    $releaseHead=($Arguments|Where-Object {$_ -clike 'head_sha=*'}).Substring(9)
                    $item=$World.PullRequests.Values|Where-Object HeadOid -CEQ $releaseHead|Select-Object -First 1
                    return ConvertTo-Json -AsArray -Compress -InputObject @{
                        id=$item.Number;head_sha=$item.HeadOid;head_branch=$item.Head;event='pull_request';status='completed';conclusion='success'
                        run_attempt=1;pulls=@($item.Number)
                    }
                }
                throw 'FakeGitHubUnexpectedApi'
            }
            if($Arguments[0] -ceq 'run' -and $Arguments[1] -ceq 'download'){
                $item=$World.PullRequests[$Arguments[2]]
                $proof=@{
                    Revision='f'*40;RunId=$item.Number;RunAttempt=1;Result=@{Ready=$true}
                    PullRequest=@{Number=$item.Number;Head=$item.HeadOid;Base='e'*40;Revision='f'*40;Options=@()}
                }
                [IO.File]::WriteAllText([IO.Path]::Combine((& $value '--dir'),'receipt.json'),(ConvertTo-Json $proof -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
                return
            }
            $index=[array]::IndexOf($Arguments,'--repo')
            if($Arguments[0] -cne 'pr' -or $index -lt 0 -or $Arguments[$index+1] -cne $World.Repository){throw 'FakeGitHubWrongRepository'}
            switch -CaseSensitive ($Arguments[1]){
                'list'{
                    $head=& $value '--head'
                    # A flat array like gh's: -AsArray would nest the array, which strict mode refuses to read as a pull request.
                    ConvertTo-Json -Compress -InputObject @($World.PullRequests.Values|Where-Object {$_.Head -ceq $head}|ForEach-Object {[ordered]@{number=$_.Number;state=$_.State;headRefName=$_.Head;url=$_.Url}})
                }
                'create'{
                    $head=& $value '--head'
                    if((& $value '--base') -cne 'develop'){throw 'FakeGitHubWrongBase'}
                    $bodyPath=& $value '--body-file'
                    $oid=(Invoke-ReleaseFlowFixtureGit -World $World -Directory $World.Remote -Arguments @('rev-parse','--verify',('refs/heads/'+$head))).Value
                    $number=[int]$World.Next;$World.Next=$number+1
                    $World.LastReceipt=[IO.Path]::Combine([IO.Path]::GetDirectoryName($bodyPath),'release-flow.json')
                    $World.PullRequests[[string]$number]=@{Number=$number;Head=$head;HeadOid=$oid;State='OPEN';MergeCommit=$null;Views=0;Title=(& $value '--title');Body=[IO.File]::ReadAllText($bodyPath,[Text.UTF8Encoding]::new($false,$true));Url=('https://github.com/fixture/repo/pull/'+$number)}
                    $World.PullRequests[[string]$number].Url
                }
                'view'{
                    $pr=$World.PullRequests[$Arguments[2]]
                    $pr.Views++;$World.Views=[int]$World.Views+1
                    $status='COMPLETED';$conclusion=[string]$World.Check
                    if($World.Check -ceq 'PENDING' -or $pr.Views -le $World.PendingViews){$status='IN_PROGRESS';$conclusion=''}
                    $rollup=@([ordered]@{__typename='CheckRun';name='Optional fixture check';status='COMPLETED';conclusion='FAILURE'},[ordered]@{__typename='CheckRun';name='Quietly required CI';status=$status;conclusion=$conclusion})
                    [ordered]@{state=$pr.State;headRefOid=$pr.HeadOid;mergeCommit=$(if($pr.MergeCommit){[ordered]@{oid=$pr.MergeCommit}}else{$null});statusCheckRollup=$rollup;url=$pr.Url}|ConvertTo-Json -Depth 5 -Compress
                }
                'merge'{
                    $pr=$World.PullRequests[$Arguments[2]]
                    if($Arguments -cnotcontains '--merge'){throw 'FakeGitHubMergeCommitNotRequested'}
                    if((& $value '--match-head-commit') -cne $pr.HeadOid){throw 'FakeGitHubHeadMismatch'}
                    if($pr.State -cne 'OPEN' -or $World.Check -cne 'SUCCESS' -or $pr.Views -le $World.PendingViews){throw 'FakeGitHubProtectionRefusedMerge'}
                    $World.Merges=[int]$World.Merges+1
                    $null=Complete-ReleaseFlowFakeMerge -World $World -Number $pr.Number
                    if($World.HangMerge){
                        # GitHub accepted the merge but the answer never arrives: only a stop ends this call.
                        $World.MergeSent=$true
                        for($slice=0;$slice -lt 240;$slice++){[Threading.Tasks.Task]::Delay(250).GetAwaiter().GetResult()}
                        throw 'FakeGitHubMergeHangExpired'
                    }
                    ''
                }
                default{throw 'FakeGitHubUnexpectedCommand'}
            }
        }
    }
    $script:helperModule=New-Module -Name ReleaseFlowFixture -ScriptBlock $script:helpers|Import-Module -PassThru -DisableNameChecking -ErrorAction Stop

    # Each test builds its own repository, remote and GitHub double: the runner may run the tests of one file apart.
    $script:newWorld={
        $root=[IO.Path]::Combine($TestDrive,'release-flow-'+[guid]::NewGuid().ToString('N'))
        $script:world=[hashtable]::Synchronized(@{Fixture=[IO.Path]::Combine($root,'work');Remote=[IO.Path]::Combine($root,'remote.git');Template=[IO.Path]::Combine($root,'empty-template')
            Repository='fixture/repo';Next=1;PullRequests=[hashtable]::Synchronized(@{});Calls=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new());Pushes=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
            Check='SUCCESS';PendingViews=0;HangMerge=$false;MergeSent=$false;Merges=0;Views=0;Commits=0;LastReceipt=$null;ChildError=$null})
        $world=$script:world
        foreach($directory in @($world.Fixture,$world.Remote,$world.Template)){[void][IO.Directory]::CreateDirectory($directory)}
        $script:fixtureGit={param([string[]]$Arguments,[string]$Directory) Invoke-ReleaseFlowFixtureGit -World $script:world -Arguments $Arguments -Directory $Directory}
        $null=& $script:fixtureGit @('init','--bare','--quiet',('--template='+$world.Template)) $world.Remote
        $null=& $script:fixtureGit @('init','--quiet','--initial-branch=fix/original',('--template='+$world.Template))
        foreach($directory in @($world.Fixture,$world.Remote)){
            foreach($setting in @(@('core.hooksPath',$world.Template),@('core.longpaths','true'),@('user.name','Release flow fixture'),@('user.email','release-flow@example.invalid'),@('commit.gpgSign','false'),@('tag.gpgSign','false'),@('core.autocrlf','false'))){$null=& $script:fixtureGit (@('config')+$setting) $directory}
        }
        $null=& $script:fixtureGit @('remote','add','origin',$world.Remote)
        [IO.File]::WriteAllText([IO.Path]::Combine($world.Fixture,'.gitignore'),"artifacts/`n",[Text.UTF8Encoding]::new($false))
        # The flow reads the pull request template of the checkout it releases, committed so the checkout stays clean.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($world.Fixture,'.github'))
        Copy-Item -LiteralPath ([IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'.github','pull_request_template.md')) -Destination ([IO.Path]::Combine($world.Fixture,'.github'))
        foreach($component in @('Core','Git')){
            $name=if($component -ceq 'Core'){'Quietly'}else{"Quietly.$component"};$directory=[IO.Path]::Combine($world.Fixture,$name)
            [void][IO.Directory]::CreateDirectory($directory)
            [IO.File]::WriteAllText([IO.Path]::Combine($directory,"$name.psm1"),"throw 'ReleaseFlowExecutedBusinessModule'`n",[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText([IO.Path]::Combine($directory,"$name.psd1"),"@{RootModule='$name.psm1';ModuleVersion='2.3.4';GUID='fb86bdbe-f964-461c-b144-a655e42df279';PrivateData=@{PSData=@{Prerelease='preview1'};Quietly=@{Publishable=`$true}}}`n",[Text.UTF8Encoding]::new($false))
        }
        $null=& $script:fixtureGit @('add','--','.')
        $null=& $script:fixtureGit @('commit','--quiet','--no-verify','-m','Owned release flow fixture')
        $script:original=(& $script:fixtureGit @('rev-parse','HEAD')).Value
        $null=& $script:fixtureGit @('push','--quiet','origin',($script:original+':refs/heads/develop'))
        foreach($tag in @('Quietly/v2.3.4-preview1','Quietly/v2.3.4-preview2','Quietly.Git/v2.3.4-preview1','Quietly.Git/v2.3.4-preview5')){$null=& $script:fixtureGit @('tag',$tag,$script:original) $world.Remote}
    
    }
    $script:callbacks=@{
        GitCommand={param($arguments) Invoke-ReleaseFlowFixtureGit -World $world -Arguments $arguments}
        CommitCommand={param($root,$message,$paths) $world.Commits=[int]$world.Commits+1;$null=Invoke-ReleaseFlowFixtureGit -World $world -Arguments (@('add','--')+$paths);$null=Invoke-ReleaseFlowFixtureGit -World $world -Arguments @('commit','--quiet','--no-verify','-m',$message)}
        PushBranchCommand={param($root,$remote,$branch) if($branch -cnotmatch '\Arelease/'){throw 'FixturePushOutsideReleaseFamily'};[void]$world.Pushes.Add($branch);$null=Invoke-ReleaseFlowFixtureGit -World $world -Arguments @('push','--quiet',$remote,('refs/heads/'+$branch+':refs/heads/'+$branch))}
        GitHubCommand={param($arguments) Invoke-ReleaseFlowFakeGitHub -World $world -Arguments $arguments}
    }
    $script:start=@{Module=@('Core','Git');Version='2.3.4';NextPreview=$true;Repository='fixture/repo';PollSeconds=0;TimeoutMinutes=1}
    $script:flow={param([hashtable]$Options) $world=$script:world;$bound=@{};foreach($name in $script:callbacks.Keys){$bound[$name]=$script:callbacks[$name]};Invoke-QuietReleaseFlow -WorkspaceRoot $script:world.Fixture @bound -Confirm:$false @Options 6>$null}
    $script:with={param([hashtable]$Extra) $options=$script:start.Clone();foreach($key in $Extra.Keys){$options[$key]=$Extra[$key]};$options}
    # Runs the flow to its expected failure and returns the receipt the failure names.
    $script:expectFailure={
        param([hashtable]$Options,[string]$Pattern)
        $failure=$null
        try{$null=& $script:flow $Options}catch{$failure=$_}
        $failure|Should -Not -BeNullOrEmpty
        $failure.Exception.Message|Should -BeLike $Pattern
        [string]$failure.Exception.Data['ReleaseFlowReceipt']
    }
    $script:assertRestored={
        (& $script:fixtureGit @('rev-parse','--abbrev-ref','HEAD')).Value|Should -BeExactly 'fix/original'
        (& $script:fixtureGit @('rev-parse','HEAD')).Value|Should -BeExactly $script:original
        (& $script:fixtureGit @('status','--porcelain')).HasOutput|Should -BeFalse
    }
    $script:remoteDevelop={(& $script:fixtureGit @('rev-parse','--verify','refs/heads/develop') $script:world.Remote).Value}
    $script:peeled={param([string]$Tag) ((& $script:fixtureGit @('ls-remote','origin',('refs/tags/'+$Tag+'^{}'))).Value -split "`t")[0]}
    $script:assertTagged={
        param([object]$Result,[string[]]$Expected)
        $Result.Completed|Should -BeTrue
        @($Result.Tags)|Should -BeExactly $Expected
        $Result.MergeCommit|Should -BeExactly (& $script:remoteDevelop)
        foreach($tag in $Expected){
            & $script:peeled $tag|Should -BeExactly $Result.MergeCommit
            (& $script:fixtureGit @('cat-file','-t',('refs/tags/'+$tag))).Value|Should -BeExactly 'tag'
        }
        & $script:assertRestored
    }
    $script:tags={param([int]$Core,[int]$GitPreview) @(('Quietly/v2.3.4-preview'+$Core),('Quietly.Git/v2.3.4-preview'+$GitPreview))}

    # A stop (the Ctrl+C path) in a dedicated runspace: PipelineStoppedException skips catch, finally records the receipt.
    $script:stopChild={
        param([hashtable]$Options,[scriptblock]$Ready)
        $w=$script:world;$w.ChildError=$null;$w.Views=0;$w.MergeSent=$false;$w.LastReceipt=$null
        $callbacks=@{};foreach($name in $script:callbacks.Keys){$callbacks[$name]=$script:callbacks[$name].ToString()}
        $child='param($World,$Helpers,$Library,$Callbacks,$Options)
            $ErrorActionPreference=''Stop''
            Import-Module $Library -DisableNameChecking -ErrorAction Stop
            $null=New-Module -Name ReleaseFlowFixture -ScriptBlock ([scriptblock]::Create($Helpers))|Import-Module -DisableNameChecking
            $bound=@{};foreach($name in $Callbacks.Keys){$bound[$name]=[scriptblock]::Create($Callbacks[$name])}
            $world=$World
            try{$null=Invoke-QuietReleaseFlow @Options @bound -Confirm:$false 6>$null}catch{$World.ChildError=$_.Exception.Message}'
        $shell=[powershell]::Create()
        try{
            $null=$shell.AddScript($child).AddArgument($w).AddArgument($script:helpers.ToString()).AddArgument($script:library).AddArgument($callbacks).AddArgument(([hashtable]$Options.Clone()+@{WorkspaceRoot=$w.Fixture}))
            $async=$shell.BeginInvoke()
            $clock=[Diagnostics.Stopwatch]::StartNew()
            while(!(& $Ready) -and !$async.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 120){[Threading.Tasks.Task]::Delay(50).GetAwaiter().GetResult()}
            if(!(& $Ready)){throw ('ReleaseFlowStopPointNotReached: '+$w.ChildError+' '+(@($shell.Streams.Error|ForEach-Object {$_.ToString()}) -join '; '))}
            [Threading.Tasks.Task]::Delay(300).GetAwaiter().GetResult()
            $latency=[Diagnostics.Stopwatch]::StartNew()
            $shell.Stop()
            $latency.Stop()
            $shell.InvocationStateInfo.State|Should -Be ([Management.Automation.PSInvocationState]::Stopped)
            $w.ChildError|Should -BeNullOrEmpty
            [pscustomobject]@{Milliseconds=$latency.ElapsedMilliseconds;Receipt=[string]$w.LastReceipt}
        }finally{$shell.Dispose()}
    }
}


AfterAll {
    if($script:helperModule){Remove-Module $script:helperModule -Force -ErrorAction SilentlyContinue}
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Invoke-QuietReleaseFlow against a real repository' {
    BeforeEach {
        & $script:newWorld
    }

    It 'releases Core below a declared minimum and lowers that minimum in the same commit' {
        $path=[IO.Path]::Combine($script:world.Fixture,'Quietly.Git','Quietly.Git.psd1')
        $text=[IO.File]::ReadAllText($path).Replace("GUID=","RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='2.3.4'});GUID=")
        [IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))
        $null=& $script:fixtureGit @('commit','--quiet','--no-verify','-am','Declare a minimum')
        $script:original=(& $script:fixtureGit @('rev-parse','HEAD')).Value
        $null=& $script:fixtureGit @('push','--quiet','origin',($script:original+':refs/heads/develop'))
        $options=& $script:with @{Module=@('Core');Version='0.0.1-preview';NextPreview=$false;Merge=$true}
        {& $script:flow $options}|Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly 0.0.1-preview; Quietly.Git requires 2.3.4'
        $options.LowerMinimum=$true
        $result=& $script:flow $options
        & $script:assertTagged $result @('Quietly/v0.0.1-preview')
        $script:world.Commits|Should -Be 1
        @((& $script:fixtureGit @('diff','--name-only',($result.MergeCommit+'^1'),$result.MergeCommit)).Lines)|Should -BeExactly @('Quietly.Git/Quietly.Git.psd1','Quietly/Quietly.psd1')
        (& $script:fixtureGit @('show',($result.MergeCommit+':Quietly.Git/Quietly.Git.psd1'))).Value|Should -BeExactly $text.TrimEnd().Replace("ModuleVersion='2.3.4'})","ModuleVersion='0.0.1'})")
        $script:world.PullRequests['1'].Body|Should -Match ([regex]::Escape('- Quietly.Git requires Quietly 0.0.1 (was 2.3.4)'))
    }

    It 'previews a provisional plan under WhatIf without any effect' {
        $world=$script:world;$bound=@{};foreach($name in $script:callbacks.Keys){$bound[$name]=$script:callbacks[$name]}
        $preview=Invoke-QuietReleaseFlow -WorkspaceRoot $world.Fixture @script:start -Merge @bound -WhatIf 6>$null
        $preview.Receipt|Should -BeNullOrEmpty
        $preview.Provisional|Should -BeTrue
        $preview.Branch|Should -MatchExactly '\Arelease/core-git-2\.3\.4-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}\z'
        $world.Calls.Count|Should -Be 0
        $world.Pushes.Count|Should -Be 0
        $world.Commits|Should -Be 0
        @((& $script:fixtureGit @('for-each-ref','--format=%(refname)','refs/heads')).Lines).Count|Should -Be 1
        [IO.Directory]::Exists([IO.Path]::Combine($world.Fixture,'artifacts'))|Should -BeFalse
        & $script:assertRestored
    }

    It 'merges with a real merge commit once the check is green, tags it and restores the branch' {
        $world=$script:world;$world.PendingViews=1
        $base=& $script:remoteDevelop
        $nominal=& $script:flow (& $script:with @{Merge=$true})
        & $script:assertTagged $nominal (& $script:tags 3 6)
        foreach($name in Get-QuietReleaseFlowPhaseNames){$nominal.Phases[$name]|Should -BeExactly 'Confirmed' -Because $name}
        $parents=@(((& $script:fixtureGit @('rev-list','--parents','--max-count=1',$nominal.MergeCommit) $world.Remote).Value -split ' '))
        $parents|Should -BeExactly @($nominal.MergeCommit,$base,$nominal.CommitRevision)
        $world.Merges|Should -Be 1
        $world.Commits|Should -Be 1
        @($world.Pushes)|Should -BeExactly @($nominal.Branch)
        @((& $script:fixtureGit @('ls-remote','--heads','origin')).Lines).Count|Should -Be 2
        @($world.Calls|Where-Object {$_ -clike 'pr merge *'})|Should -BeExactly @('pr merge 1 --repo fixture/repo --merge --match-head-commit '+$nominal.CommitRevision)
        $body=$world.PullRequests['1'].Body
        $body|Should -BeLike '*## Additional CI validation*'
        $body|Should -Match '\[ \].*ci:preview'
        foreach($tag in & $script:tags 3 6){$body.Contains($tag)|Should -BeTrue -Because $tag}
        $receipt=Read-QuietReleaseFlowState -Path $world.LastReceipt
        $receipt.Completed|Should -BeTrue
        $receipt.Interrupted|Should -BeFalse
        $receipt.Failure|Should -BeNullOrEmpty
        $null=& $script:expectFailure @{Resume=$world.LastReceipt} 'ReleaseResumeAlreadyCompleted:*'
    }

    It 'neither merges nor moves the delivery branch on a red required check' {
        $world=$script:world;$world.Check='FAILURE';$develop=& $script:remoteDevelop
        $failed=Read-QuietReleaseFlowState -Path (& $script:expectFailure (& $script:with @{Merge=$true}) 'ReleasePullRequestChecksFailed:*')
        $world.Merges|Should -Be 0
        & $script:remoteDevelop|Should -BeExactly $develop
        $failed.Interrupted|Should -BeFalse
        $failed.Phase|Should -BeExactly 'Merge'
        $failed.Phases.Merge|Should -BeExactly 'NotStarted'
        $failed.Failure|Should -BeLike 'ReleasePullRequestChecksFailed*'
        & $script:assertRestored
    }

    It 'waits for a manual merge without merging, then tags the manual merge commit on resume' {
        $world=$script:world
        $receipt=& $script:expectFailure (& $script:with @{TimeoutMinutes=0}) 'ReleasePullRequestTimeout: AwaitingManualMerge*'
        $manual=Read-QuietReleaseFlowState -Path $receipt
        $manual.Phases.Merge|Should -BeExactly 'NotStarted'
        $manual.MergeRequested|Should -BeFalse
        $world.Merges|Should -Be 0
        & $script:assertRestored
        $null=Complete-ReleaseFlowFakeMerge -World $world -Number $manual.PullRequest.Number
        $resumed=& $script:flow @{Resume=$receipt;PollSeconds=0;TimeoutMinutes=1}
        & $script:assertTagged $resumed (& $script:tags 3 6)
        $world.Merges|Should -Be 0
    }

    It 'refuses to tag when someone else tagged a planned version after the release commit' {
        $world=$script:world
        $receipt=& $script:expectFailure (& $script:with @{TimeoutMinutes=0}) 'ReleasePullRequestTimeout:*'
        $diverged=Read-QuietReleaseFlowState -Path $receipt
        $planned=& $script:tags 3 6
        $null=& $script:fixtureGit @('tag',$planned[0],(& $script:remoteDevelop)) $world.Remote
        $null=Complete-ReleaseFlowFakeMerge -World $world -Number $diverged.PullRequest.Number
        $null=& $script:expectFailure @{Resume=$receipt;PollSeconds=0;TimeoutMinutes=1} 'ReleaseVersionsDivergedSinceCommit:*'
        (Read-QuietReleaseFlowState -Path $receipt).Phases.Tag|Should -BeExactly 'NotStarted'
        & $script:peeled $planned[1]|Should -BeNullOrEmpty
        (& $script:fixtureGit @('tag','--list',$planned[1])).HasOutput|Should -BeFalse
        & $script:assertRestored
    }

    It 'tags the delivery tip without a pull request when it already carries the versions' {
        $world=$script:world
        # A release merged by hand and never tagged leaves Git 2.3.4-preview6 on develop.
        $receipt=& $script:expectFailure (& $script:with @{TimeoutMinutes=0}) 'ReleasePullRequestTimeout:*'
        $null=Complete-ReleaseFlowFakeMerge -World $world -Number (Read-QuietReleaseFlowState -Path $receipt).PullRequest.Number
        $calls=$world.Calls.Count;$pushes=$world.Pushes.Count
        $direct=& $script:flow @{Module=@('Git');Version='2.3.4';Preview=6;PreviewSpecified=$true;Repository='fixture/repo';PollSeconds=0;TimeoutMinutes=1}
        & $script:assertTagged $direct @((& $script:tags 0 6)[1])
        $world.Calls.Count|Should -Be $calls
        $world.Pushes.Count|Should -Be $pushes
        $direct.Phases.PullRequest|Should -BeExactly 'Skipped'
        $direct.Phases.Merge|Should -BeExactly 'Skipped'
    }

    It 'records an interrupted receipt within five seconds when stopped while polling, then merges on resume' {
        $world=$script:world;$world.Check='PENDING'
        $stopped=& $script:stopChild (& $script:with @{Merge=$true;PollSeconds=10;TimeoutMinutes=5}) {$script:world.Views -ge 1}
        $stopped.Milliseconds|Should -BeLessThan 5000
        $interrupted=Read-QuietReleaseFlowState -Path $stopped.Receipt
        $interrupted.Interrupted|Should -BeTrue
        $interrupted.Failure|Should -BeNullOrEmpty
        $interrupted.Phase|Should -BeExactly 'Merge'
        $interrupted.Phases.Merge|Should -BeExactly 'NotStarted'
        $interrupted.MergeRequested|Should -BeFalse
        $world.Merges|Should -Be 0
        & $script:assertRestored
        $world.Check='SUCCESS'
        $afterStop=& $script:flow @{Resume=$stopped.Receipt;PollSeconds=0;TimeoutMinutes=1}
        & $script:assertTagged $afterStop (& $script:tags 3 6)
        $world.Merges|Should -Be 1
    }

    It 'marks a merge stopped before GitHub answered as unknown and never repeats it on resume' {
        $world=$script:world;$world.HangMerge=$true
        try{$hung=& $script:stopChild (& $script:with @{Merge=$true}) {$script:world.MergeSent}}finally{$world.HangMerge=$false}
        $uncertain=Read-QuietReleaseFlowState -Path $hung.Receipt
        $uncertain.Interrupted|Should -BeTrue
        $uncertain.Phases.Merge|Should -BeExactly 'Unknown'
        $uncertain.MergeRequested|Should -BeTrue
        $world.Merges|Should -Be 1
        & $script:assertRestored
        # A hard kill leaves the phase pending and the checkout on the release branch.
        $uncertain.Phases.Merge='Pending';$uncertain.Interrupted=$false
        [IO.File]::WriteAllText($hung.Receipt,($uncertain|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        $null=& $script:fixtureGit @('switch','--quiet',$uncertain.Branch)
        $afterKill=& $script:flow @{Resume=$hung.Receipt;PollSeconds=0;TimeoutMinutes=1}
        & $script:assertTagged $afterKill (& $script:tags 3 6)
        $world.Merges|Should -Be 1
    }
}
