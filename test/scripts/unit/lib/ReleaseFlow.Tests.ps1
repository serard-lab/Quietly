#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:releaseFlowModule=Import-QuietTestLibrary -Name 'ReleaseFlow'
    $script:check='Quietly required CI'
    $script:tag='Quietly/v1.2.3'
    $script:sha={param([string]$Digit) $Digit*40}
    $script:result={param([string]$Value,[string[]]$Lines=@()) [pscustomobject]@{Value=$Value;HasOutput=[bool]($Value -or $Lines.Count);Lines=$Lines}}
    $script:run={param([string]$Name,[string]$Status='COMPLETED',[string]$Conclusion='SUCCESS') [pscustomobject]@{__typename='CheckRun';name=$Name;status=$Status;conclusion=$Conclusion}}
}

Describe 'Get-QuietReleaseCheckState' {
    It 'is pending while the required check is absent' {
        Get-QuietReleaseCheckState -Rollup @() -RequiredCheck $script:check|Should -BeExactly 'Pending'
        Get-QuietReleaseCheckState -Rollup $null -RequiredCheck $script:check|Should -BeExactly 'Pending'
        Get-QuietReleaseCheckState -Rollup @((& $script:run 'Other'),(& $script:run 'quietly required ci')) -RequiredCheck $script:check|Should -BeExactly 'Pending'
    }

    It 'reduces <Label> to <Expected>' -ForEach @(
        @{Label='a successful run';Rollup={@(& $script:run $script:check)};Expected='Success'}
        @{Label='a running run';Rollup={@(& $script:run $script:check 'IN_PROGRESS' '')};Expected='Pending'}
        @{Label='a failed run';Rollup={@(& $script:run $script:check 'COMPLETED' 'FAILURE')};Expected='Failure'}
        @{Label='a skipped run';Rollup={@(& $script:run $script:check 'COMPLETED' 'SKIPPED')};Expected='Failure'}
        @{Label='a successful and a running run';Rollup={@((& $script:run $script:check),(& $script:run $script:check 'QUEUED' ''))};Expected='Pending'}
        @{Label='a running and a failed run';Rollup={@((& $script:run $script:check 'QUEUED' ''),(& $script:run $script:check 'COMPLETED' 'CANCELLED'))};Expected='Failure'}
        @{Label='a successful status';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='SUCCESS'})};Expected='Success'}
        @{Label='a run read as a dictionary';Rollup={@(@{__typename='CheckRun';name=$script:check;status='COMPLETED';conclusion='FAILURE'})};Expected='Failure'}
        @{Label='a status read as a dictionary';Rollup={@(@{__typename='StatusContext';context=$script:check;state='SUCCESS'})};Expected='Success'}
        @{Label='an expected status';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='EXPECTED'})};Expected='Pending'}
        @{Label='a pending status';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='PENDING'})};Expected='Pending'}
        @{Label='an errored status';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='ERROR'})};Expected='Failure'}
        @{Label='a status under the name in another case';Rollup={@([pscustomobject]@{__typename='StatusContext';context='quietly required ci';state='SUCCESS'})};Expected='Pending'}
        @{Label='a status whose type is spelled in another case';Rollup={@([pscustomobject]@{__typename='statuscontext';context=$script:check;state='SUCCESS'})};Expected='Pending'}
        @{Label='a status pending in another case';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='pending'})};Expected='Failure'}
        @{Label='a status successful in another case';Rollup={@([pscustomobject]@{__typename='StatusContext';context=$script:check;state='success'})};Expected='Failure'}
        @{Label='a run completed in another case';Rollup={@(& $script:run $script:check 'completed' 'SUCCESS')};Expected='Pending'}
        @{Label='a run successful in another case';Rollup={@(& $script:run $script:check 'COMPLETED' 'success')};Expected='Failure'}
    ) {
        Get-QuietReleaseCheckState -Rollup (& $Rollup) -RequiredCheck $script:check|Should -BeExactly $Expected
    }
}

Describe 'Get-QuietReleasePullRequestDecision' {
    BeforeEach {
        $commit=& $script:sha 'a'
        $view={param([string]$State='OPEN',[string]$Head=$commit,$Merge=$null,[object[]]$Rollup=@(& $script:run $script:check)) [pscustomobject]@{state=$State;headRefOid=$Head;mergeCommit=$Merge;statusCheckRollup=$Rollup}}
    }

    It 'decides <Expected> for <Label>' -ForEach @(
        @{Label='a closed PR';Arguments=@{State='CLOSED'};Merge=$true;Expected='Fail/ReleasePullRequestClosed'}
        @{Label='a moved head';Arguments=@{Head=('b'*40)};Merge=$true;Expected='Fail/ReleasePullRequestHeadChanged'}
        @{Label='a head in another case';Arguments=@{Head=('A'*40)};Merge=$true;Expected='Fail/ReleasePullRequestHeadChanged'}
        @{Label='a merge commit in upper case';Arguments=@{State='MERGED';Merge=[pscustomobject]@{oid=('C'*40)}};Merge=$false;Expected='Wait/MergeCommitPending'}
        @{Label='a merge without commit yet';Arguments=@{State='MERGED'};Merge=$false;Expected='Wait/MergeCommitPending'}
        @{Label='a merge with an abbreviated commit';Arguments=@{State='MERGED';Merge=[pscustomobject]@{oid='abc'}};Merge=$false;Expected='Wait/MergeCommitPending'}
        @{Label='a merged PR';Arguments=@{State='MERGED';Merge=[pscustomobject]@{oid=('c'*40)}};Merge=$false;Expected='Tag/Merged'}
        @{Label='a SHA-256 merge commit';Arguments=@{State='MERGED';Merge=[pscustomobject]@{oid=('c'*64)}};Merge=$false;Expected='Tag/Merged'}
        @{Label='a failed check';Arguments=@{Rollup=@([pscustomobject]@{__typename='CheckRun';name='Quietly required CI';status='COMPLETED';conclusion='FAILURE'})};Merge=$true;Expected='Fail/ReleasePullRequestChecksFailed'}
        @{Label='a green check with merge authorization';Arguments=@{};Merge=$true;Expected='Merge/RequiredCheckSucceeded'}
        @{Label='a green check without merge authorization';Arguments=@{};Merge=$false;Expected='Wait/AwaitingManualMerge'}
        @{Label='a pending check';Arguments=@{Rollup=@()};Merge=$true;Expected='Wait/RequiredCheckPending'}
    ) {
        $decision=Get-QuietReleasePullRequestDecision -View (& $view @Arguments) -CommitRevision $commit -RequiredCheck $script:check -Merge:$Merge
        ($decision.Action+'/'+$decision.Reason)|Should -BeExactly $Expected
    }

    It 'reports the check as <Check> for <Label>' -ForEach @(
        @{Label='a merged PR';Arguments=@{State='MERGED';Merge=[pscustomobject]@{oid=('c'*40)}};Check='Merged'}
        @{Label='a merge without commit yet';Arguments=@{State='MERGED'};Check='Merged'}
        @{Label='a green check';Arguments=@{};Check='Success'}
        @{Label='a failed check';Arguments=@{Rollup=@([pscustomobject]@{__typename='CheckRun';name='Quietly required CI';status='COMPLETED';conclusion='FAILURE'})};Check='Failure'}
        @{Label='a pending check';Arguments=@{Rollup=@()};Check='Pending'}
    ) {
        $decision=Get-QuietReleasePullRequestDecision -View (& $view @Arguments) -CommitRevision $commit -RequiredCheck $script:check -Merge
        $decision.Check|Should -BeExactly $Check
        if($decision.Action -cne 'Tag'){$decision.MergeCommit|Should -BeNullOrEmpty}
    }

    It 'has no check for a <Label>' -ForEach @(
        @{Label='closed PR';Arguments=@{State='CLOSED'}}
        @{Label='moved head';Arguments=@{Head=('b'*40)}}
    ) {
        $decision=Get-QuietReleasePullRequestDecision -View (& $view @Arguments) -CommitRevision $commit -RequiredCheck $script:check -Merge
        $decision.Check|Should -BeNullOrEmpty
        $decision.MergeCommit|Should -BeNullOrEmpty
    }

    It 'returns the observed merge commit' {
        (Get-QuietReleasePullRequestDecision -View (& $view 'MERGED' $commit ([pscustomobject]@{oid=('c'*40)})) -CommitRevision $commit -RequiredCheck $script:check).MergeCommit|Should -BeExactly ('c'*40)
    }

    It 'rejects an unknown state' {
        {Get-QuietReleasePullRequestDecision -View (& $view 'open') -CommitRevision $commit -RequiredCheck $script:check}|Should -Throw -ExpectedMessage 'ReleasePullRequestStateInvalid: open'
    }
}

Describe 'Release flow receipts' {
    BeforeEach {
        $receipt=[IO.Path]::Combine($TestDrive,'r-'+[guid]::NewGuid().ToString('N'),'release-flow.json')
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($receipt))
        $state=[ordered]@{SchemaVersion=1;Receipt=$receipt;Branch='release/core-1.2.3';Phases=[ordered]@{};UpdatedUtc=$null}
        foreach($name in Get-QuietReleaseFlowPhaseNames){$state.Phases[$name]='NotStarted'}
    }

    It 'lists the ordered phases' {
        Get-QuietReleaseFlowPhaseNames|Should -Be @('Prepare','Commit','Push','PullRequest','Merge','Tag','Restore')
    }

    It 'writes atomically and reads back the validated receipt' {
        Write-QuietReleaseFlowState $state
        $state.UpdatedUtc|Should -Not -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($receipt)))|Should -HaveCount 1
        [IO.File]::ReadAllText($receipt)|Should -Not -Match "`r"
        [IO.File]::ReadAllBytes($receipt)[0]|Should -Be 0x7B -Because 'the receipt starts with its opening brace, not with a byte order mark'
        $read=Read-QuietReleaseFlowState -Path $receipt
        $read.Branch|Should -BeExactly 'release/core-1.2.3'
        $read.Phases.Tag|Should -BeExactly 'NotStarted'
        $read.Receipt|Should -BeExactly ([IO.Path]::GetFullPath($receipt))
        $state.Phases.Prepare='Confirmed'
        Write-QuietReleaseFlowState $state
        (Read-QuietReleaseFlowState -Path $receipt).Phases.Prepare|Should -BeExactly 'Confirmed'
    }

    It 'replaces the receipt through one sibling temporary file named after it' {
        $directory=[IO.Path]::GetDirectoryName($receipt)
        $watcher=[IO.FileSystemWatcher]::new($directory)
        $source='release-flow-'+[guid]::NewGuid().ToString('N')
        $null=Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier $source
        $watcher.EnableRaisingEvents=$true
        $created=[Collections.Generic.List[string]]::new()
        try{
            Write-QuietReleaseFlowState $state
            while($raised=Wait-Event -SourceIdentifier $source -Timeout 2){$created.Add($raised.SourceEventArgs.Name);Remove-Event -EventIdentifier $raised.EventIdentifier}
        }finally{Unregister-Event -SourceIdentifier $source;$watcher.Dispose()}
        @($created)|Should -HaveCount 1
        $created[0]|Should -Match '\Arelease-flow\.json\.[0-9a-f]{32}\.tmp\z'
        @(Get-ChildItem -LiteralPath $directory -Name)|Should -Be @('release-flow.json')
    }

    It 'removes its temporary file when the receipt cannot be replaced' {
        [void][IO.Directory]::CreateDirectory($receipt)
        {Write-QuietReleaseFlowState $state}|Should -Throw
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($receipt)) -Name)|Should -Be @('release-flow.json')
        Test-Path -LiteralPath $receipt -PathType Container|Should -BeTrue
    }

    It 'rejects a missing receipt' {
        {Read-QuietReleaseFlowState -Path ([IO.Path]::Combine($TestDrive,'none.json'))}|Should -Throw -ExpectedMessage 'ReleaseResumeReceiptMissing:*'
    }

    It 'rejects a receipt with <Label>' -ForEach @(
        @{Label='another schema';Change={param($s) $s.SchemaVersion=2};Error='ReleaseResumeReceiptInvalid'}
        @{Label='a non-release branch';Change={param($s) $s.Branch='feature/x'};Error='ReleaseResumeReceiptInvalid'}
        @{Label='a branch with a space';Change={param($s) $s.Branch='release/a b'};Error='ReleaseResumeReceiptInvalid'}
        @{Label='a release prefix in another case';Change={param($s) $s.Branch='Release/core-1.2.3'};Error='ReleaseResumeReceiptInvalid'}
        @{Label='a phase state in another case';Change={param($s) $s.Phases.Merge='confirmed'};Error='ReleaseResumeReceiptInvalid: Merge'}
        @{Label='scalar phases';Change={param($s) $s.Phases='done'};Error='ReleaseResumeReceiptInvalid'}
        @{Label='an unknown phase state';Change={param($s) $s.Phases.Merge='Done'};Error='ReleaseResumeReceiptInvalid: Merge'}
        @{Label='a missing phase';Change={param($s) $s.Phases.Remove('Restore')};Error='ReleaseResumeReceiptInvalid: Restore'}
    ) {
        & $Change $state
        [IO.File]::WriteAllText($receipt,($state|ConvertTo-Json -Depth 5))
        {Read-QuietReleaseFlowState -Path $receipt}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a receipt that is not UTF-8' {
        [IO.File]::WriteAllBytes($receipt,[byte[]](0x7B,0xFF,0x7D))
        {Read-QuietReleaseFlowState -Path $receipt}|Should -Throw
    }

    It 'waits one second at a time' {
        $script:slices=[Collections.Generic.List[int]]::new()
        Mock Wait-QuietReleaseSlice -ModuleName ReleaseFlow {$script:slices.Add($Milliseconds)}
        Wait-QuietReleaseInterval -Seconds 3
        @($script:slices)|Should -Be @(1000,1000,1000)
    }

    It 'pauses for the duration it is given' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        & $script:releaseFlowModule {Wait-QuietReleaseSlice -Milliseconds 60}
        $clock.ElapsedMilliseconds|Should -BeGreaterOrEqual 45
    }

    It 'rejects a receipt with an invalid UTF-8 sequence inside a value' {
        Write-QuietReleaseFlowState $state
        $bytes=[IO.File]::ReadAllBytes($receipt)
        $text=[Text.Encoding]::UTF8.GetString($bytes)
        $index=$text.IndexOf('release/core-1.2.3')+8
        $bytes[$index]=0xFF
        [IO.File]::WriteAllBytes($receipt,$bytes)
        $failure=$null;try{$null=Read-QuietReleaseFlowState -Path $receipt}catch{$failure=$_}
        $failure.Exception.InnerException|Should -BeOfType ([Text.DecoderFallbackException])
    }

    It 'stamps each write with a round-trip UTC time' {
        Write-QuietReleaseFlowState $state
        $state.UpdatedUtc|Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        [IO.File]::ReadAllText($receipt)|Should -BeLike '*"UpdatedUtc": "*'
        [IO.File]::ReadAllText($receipt).EndsWith("}`n")|Should -BeTrue
    }

    It 'returns at once for a zero interval' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        Wait-QuietReleaseInterval -Seconds 0
        $clock.ElapsedMilliseconds|Should -BeLessThan 900
        {Wait-QuietReleaseInterval -Seconds 3601}|Should -Throw
    }
}

Describe 'Invoke-QuietReleaseFlow' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.github'))
        # The released checkout's own template, not the one beside the running scripts.
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'.github','pull_request_template.md'),"## Fixture template`n",[Text.UTF8Encoding]::new($false))
        $base=& $script:sha '2';$commit=& $script:sha '3';$merge=& $script:sha '4';$original=& $script:sha '1'
        $script:url='https://github.com/fixture/repo/pull/12';$url=$script:url
        $script:world=@{
            Current='feature/work';Head=$original;Dirty=$false;Url='https://github.com/fixture/repo.git'
            Branches=@{'feature/work'=$original};RemoteBranches=@{};Base=$base;Commit=$commit;Merge=$merge
            LocalTags=@();RemoteTags=@{};NotOnDelivery=$false;TagCommit=$null;ViewHead=$null
            Pulls=@();PullState='OPEN';Check='SUCCESS';PendingViews=0;Merged=$false;MergeLag=$false;MergeAfterViews=0;Waits=0;MergeArguments=$null;Created=$null;Views=0;CreateUrl="$($script:url)`n"
            Fail=@{};Calls=[Collections.Generic.List[string]]::new();Switches=[Collections.Generic.List[string]]::new()
            Snapshots=[Collections.Generic.List[string]]::new();Messages=[Collections.Generic.List[string]]::new()
        }
        $script:selection=@([pscustomobject]@{Module='Quietly';Component='Core';Version='1.2.3';Tag=$script:tag;VersionChanged=$true})
        $script:targets=@([pscustomobject]@{Module='Quietly';Version='1.2.3'})
        # One-shot fault: Before skips the effect, After applies it; both then throw the named error.
        $script:fault={
            param([string]$Key,[string]$When)
            $w=$script:world
            if($w.Fail.ContainsKey($Key) -and $w.Fail[$Key].When -ceq $When){
                $message=$w.Fail[$Key].Error;$w.Fail.Remove($Key)
                throw $message
            }
        }
        $git={
            param([string[]]$Arguments)
            $w=$script:world;$text=$Arguments -join ' ';$w.Calls.Add('git '+$text)
            $key=$Arguments[0]
            & $script:fault $key 'Before'
            $current=if($w.Current -ceq 'HEAD'){$w.Head}else{$w.Branches[$w.Current]}
            $value=switch -Regex -CaseSensitive ($text){
                '\Arev-parse --abbrev-ref HEAD\z'{& $script:result $w.Current;break}
                '\Arev-parse --verify HEAD\^\{commit\}\z'{& $script:result $current;break}
                '\Arev-parse --verify FETCH_HEAD\^\{commit\}\z'{& $script:result $(if($w.Merged){$w.Merge}else{$w.Base});break}
                '\Arev-parse --verify (\w+)\^1\z'{& $script:result $(if($Matches[1] -ceq $w.Commit){$w.Base}else{''});break}
                '\Atag --list\z'{& $script:result '' $w.LocalTags;break}
                '\Aremote get-url (\S+)\z'{& $script:result $(if($Matches[1] -ceq 'origin' -or $Matches[1] -ceq 'upstream'){$w.Url}else{''});break}
                '\Acheck-ref-format --branch (.+)\z'{& $script:result $Matches[1];break}
                '\Astatus --porcelain=v1 --untracked-files=normal\z'{& $script:result $(if($w.Dirty){' M file'}else{''});break}
                '\Afor-each-ref --format=%\(objectname\) refs/heads/(.+)\z'{& $script:result ([string]$w.Branches[$Matches[1]]);break}
                '\Als-remote --heads origin refs/heads/(.+)\z'{$tip=$w.RemoteBranches[$Matches[1]];& $script:result $(if($tip){"$tip`trefs/heads/$($Matches[1])"}else{''});break}
                '\Als-remote --tags --refs origin\z'{& $script:result '' @($w.RemoteTags.Keys|ForEach-Object {"$($w.RemoteTags[$_])`trefs/tags/$_"});break}
                '\Als-remote origin refs/tags/(.+)\^\{\}\z'{$tip=$w.RemoteTags[$Matches[1]];& $script:result $(if($tip){"$tip`trefs/tags/$($Matches[1])^{}"}else{''});break}
                '\Afetch --no-tags --quiet origin refs/heads/develop\z'{& $script:result '';break}
                '\Arev-list --max-count=1 (\w+) \^(\w+) --\z'{& $script:result $(if($w.NotOnDelivery){$Matches[1]}else{''});break}
                '\Aswitch --no-track -c (\S+) (\S+)\z'{$w.Branches[$Matches[1]]=$Matches[2];$w.Current=$Matches[1];$w.Switches.Add($text);& $script:result '';break}
                '\Aswitch --detach (\S+)\z'{$w.Current='HEAD';$w.Head=$Matches[1];$w.Switches.Add($text);& $script:result '';break}
                '\Aswitch (\S+)\z'{$w.Current=$Matches[1];$w.Switches.Add($text);& $script:result '';break}
                default{throw "unexpected git $text"}
            }
            & $script:fault $key 'After'
            $value
        }
        $commitCommand={throw 'CommitCommand is delegated to the release helper double'}
        $push={
            param($Root,$Remote,$Branch)
            $script:world.Calls.Add("push $Remote $Branch")
            & $script:fault 'push' 'Before'
            $script:world.RemoteBranches[$Branch]=$script:world.Branches[$Branch]
            & $script:fault 'push' 'After'
        }
        $github={
            param([string[]]$Arguments)
            $w=$script:world;$text=$Arguments -join ' ';$w.Calls.Add('gh '+$text)
            $key='gh '+$Arguments[1]
            & $script:fault $key 'Before'
            $value=switch -Regex -CaseSensitive ($text){
                '\Apr list '{ConvertTo-Json -InputObject @($w.Pulls) -Depth 4;break}
                '\Apr create '{$w.Created=$text;$w.Pulls=@(@{number=12;state='OPEN';headRefName=$Arguments[[Array]::IndexOf($Arguments,'--head')+1];url=$script:url});$w.CreateUrl;break}
                '\Apr view 12 '{
                    # A bounded budget turns a poll that never ends into a failure instead of a hang.
                    if(++$w.Views -gt 40){throw 'ReleaseFlowTestPollBudgetExhausted'}
                    if($w.MergeAfterViews -and $w.Views -ge $w.MergeAfterViews){$w.Merged=$true}
                    $check=if($w.PendingViews -gt 0){$w.PendingViews--;'IN_PROGRESS'}else{'COMPLETED'}
                    $view=@{state=$(if($w.Merged){'MERGED'}else{$w.PullState});headRefOid=$(if($w.ViewHead){$w.ViewHead}else{$w.Commit});mergeCommit=$(if($w.Merged){@{oid=$w.Merge}}else{$null});url=$script:url
                        statusCheckRollup=@(@{__typename='CheckRun';name=$script:check;status=$check;conclusion=$(if($check -ceq 'COMPLETED'){$w.Check}else{''})})}
                    ConvertTo-Json -InputObject $view -Depth 5;break
                }
                # MergeLag: GitHub still shows the open pull request for two views after accepting the merge.
                '\Apr merge 12 '{$w.MergeArguments=$text;if($w.MergeLag){$w.MergeAfterViews=$w.Views+2}else{$w.Merged=$true};'';break}
                default{throw "unexpected gh $text"}
            }
            & $script:fault $key 'After'
            $value
        }
        $callbacks=@{GitCommand=$git;CommitCommand=$commitCommand;PushBranchCommand=$push;GitHubCommand=$github}
        Mock Write-Host -ModuleName ReleaseFlow {$script:world.Messages.Add([string]$Object)}
        Mock Wait-QuietReleaseInterval -ModuleName ReleaseFlow {if(++$script:world.Waits -gt 40){throw 'ReleaseFlowTestWaitBudgetExhausted'}}
        # Each receipt write is recorded as "<phase>:<initials of the seven phase states>".
        Mock Write-QuietReleaseFlowState -ModuleName ReleaseFlow {
            $script:world.Snapshots.Add([string]$State.Phase+':'+(@(foreach($name in 'Prepare','Commit','Push','PullRequest','Merge','Tag','Restore'){([string]$State.Phases[$name]).Substring(0,1)}) -join ''))
            [IO.File]::WriteAllText($State.Receipt,(ConvertTo-Json -InputObject $State -Depth 8),[Text.UTF8Encoding]::new($false))
        }
        Mock Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow {$script:selection}
        Mock Select-QuietGalleryReleaseTargets -ModuleName ReleaseFlow {$script:targets}
        Mock New-QuietPullRequestBody -ModuleName ReleaseFlow {$Body+"`n"}
        Mock Assert-QuietPullRequestCiEvidence -ModuleName ReleaseFlow {}
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow {
            $w=$script:world
            if($NoCommit){
                & $script:fault 'tags' 'Before'
                $w.LocalTags=@($script:tag);$w.RemoteTags[$script:tag]=$(if($w.TagCommit){$w.TagCommit}else{$w.Head})
                & $script:fault 'tags' 'After'
                return [pscustomobject]@{Revision=$(if($w.TagCommit){$w.TagCommit}else{$w.Head});Pushed=$true;Created=@($script:tag);Receipt='tag-receipt.json'}
            }
            & $script:fault 'commit' 'Before'
            $w.Branches[$w.Current]=$w.Commit
            & $script:fault 'commit' 'After'
            [pscustomobject]@{Mode='Commit';Committed=$true;Releases=@([pscustomobject]@{Tag=$script:tag});Revision=$w.Commit}
        }
        Mock Push-QuietReleaseTags -ModuleName ReleaseFlow {$script:world.RemoteTags[$script:tag]=$script:world.Head;[pscustomobject]@{Revision=$script:world.Head;Pushed=$true}}
        $start=@{WorkspaceRoot=$root;Module=@('Core');Version='1.2.3';PollSeconds=0;Confirm=$false}
        # Runs the flow to its first failure and returns the error record.
        $fail={param([hashtable]$Extra=@{}) $failure=$null;try{$null=Invoke-QuietReleaseFlow @start @callbacks @Extra}catch{$failure=$_};$failure|Should -Not -BeNullOrEmpty;$failure}
        $resume={param([string]$Receipt,[hashtable]$Extra=@{}) Invoke-QuietReleaseFlow -WorkspaceRoot $root -Resume $Receipt @callbacks -PollSeconds 0 -Confirm:$false @Extra}
        $edit={
            param([string]$Receipt,[scriptblock]$Change)
            $saved=[IO.File]::ReadAllText($Receipt)|ConvertFrom-Json -AsHashtable
            & $Change $saved
            [IO.File]::WriteAllText($Receipt,(ConvertTo-Json -InputObject $saved -Depth 8))
        }
        $count={param([string]$Pattern) @($script:world.Calls|Where-Object {$_ -like $Pattern}).Count}
    }

    It 'commits, pushes, opens and merges the release PR, then tags the merge commit and restores the branch' {
        $other=& $script:sha '5'
        $script:world.LocalTags=@('other/v0');$script:world.RemoteTags['remote/v0']=$other
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.Completed|Should -BeTrue
        foreach($name in Get-QuietReleaseFlowPhaseNames){$result.Phases[$name]|Should -BeExactly 'Confirmed'}
        $result.SchemaVersion|Should -Be 1
        $result.Phase|Should -BeNullOrEmpty
        $result.Provisional|Should -BeFalse
        $result.MergeRequested|Should -BeTrue
        $result.LastCheck|Should -BeExactly 'Merged'
        $result.Interrupted|Should -BeFalse
        $result.Failure|Should -BeNullOrEmpty
        $result.WorkspaceRoot|Should -BeExactly $root
        $result.Remote|Should -BeExactly 'origin'
        $result.DeliveryBranch|Should -BeExactly 'develop'
        $result.RequiredCheck|Should -BeExactly $script:check
        $result.Repository|Should -BeExactly 'fixture/repo'
        $result.OriginalBranch|Should -BeExactly 'feature/work'
        $result.OriginalRevision|Should -BeExactly $original
        $result.Id|Should -Match '\A[0-9a-f]{32}\z'
        $result.Branch|Should -BeExactly ('release/core-1.2.3-'+$result.Branch.Substring(19,15)+'-'+$result.Id.Substring(0,6))
        $result.Branch|Should -Match '\Arelease/core-1\.2\.3-\d{8}-\d{6}-[0-9a-f]{6}\z'
        $result.Receipt|Should -BeExactly ([IO.Path]::Combine($root,'artifacts','releases',$result.Id,'release-flow.json'))
        $result.BaseRevision|Should -BeExactly $base
        $result.CommitRevision|Should -BeExactly $commit
        $result.MergeCommit|Should -BeExactly $merge
        $result.Tags|Should -Be @($script:tag)
        $result.TagReceipt|Should -BeExactly 'tag-receipt.json'
        $result.PullRequest.Number|Should -Be 12
        $result.PullRequest.Url|Should -BeExactly $url
        $result.Request.Module|Should -Be @('Core')
        $result.Request.Version|Should -BeExactly '1.2.3'
        $result.Request.Merge|Should -BeTrue
        $result.Request.PreviewSpecified|Should -BeFalse
        $result.Request.NextPreview|Should -BeFalse
        $result.Releases[0].Module|Should -BeExactly 'Quietly'
        $result.Releases[0].Component|Should -BeExactly 'Core'
        $result.Releases[0].Version|Should -BeExactly '1.2.3'
        $result.Releases[0].Tag|Should -BeExactly $script:tag
        $branch=$result.Branch
        $body=[IO.Path]::Combine([IO.Path]::GetDirectoryName($result.Receipt),'pull-request.md')
        $view="gh pr view 12 --repo fixture/repo --json state,headRefOid,mergeCommit,statusCheckRollup,url"
        @($script:world.Calls)|Should -Be @(
            'git rev-parse --abbrev-ref HEAD','git rev-parse --verify HEAD^{commit}','git tag --list','git remote get-url origin',"git check-ref-format --branch $branch",
            'git status --porcelain=v1 --untracked-files=normal',
            "git for-each-ref --format=%(objectname) refs/heads/$branch","git ls-remote --heads origin refs/heads/$branch",'git fetch --no-tags --quiet origin refs/heads/develop','git rev-parse --verify FETCH_HEAD^{commit}',"git switch --no-track -c $branch $base",
            'git rev-parse --abbrev-ref HEAD','git rev-parse --verify HEAD^{commit}','git tag --list','git ls-remote --tags --refs origin',
            "push origin $branch","git ls-remote --heads origin refs/heads/$branch",
            "gh pr list --repo fixture/repo --head $branch --state all --limit 5 --json number,state,headRefName,url",
            "gh pr create --repo fixture/repo --base develop --head $branch --title Release Core 1.2.3 --body-file $body",
            $view,"gh pr merge 12 --repo fixture/repo --merge --match-head-commit $commit",$view,
            'git fetch --no-tags --quiet origin refs/heads/develop','git rev-parse --verify FETCH_HEAD^{commit}',"git rev-list --max-count=1 $merge ^$merge --","git switch --detach $merge",'git tag --list','git ls-remote --tags --refs origin',
            'git switch feature/work'
        )
        @($script:world.Snapshots)|Should -Be @(':NNNNNNN','Prepare:PNNNNNN','Prepare:CNNNNNN','Commit:CPNNNNN','Commit:CCNNNNN','Push:CCPNNNN','Push:CCCNNNN','PullRequest:CCCPNNN','PullRequest:CCCCNNN','Merge:CCCCPNN','Merge:CCCCCNN','Tag:CCCCCPN','Tag:CCCCCCN',':CCCCCCC')
        @($script:world.Messages)|Should -Be @("Release pull request: $url","Summary: released $($script:tag) on $merge")
        $expectedBody=@('Release pull request opened by `scripts/Invoke-QuietRelease.ps1`.','','| Package | Version | Tag after merge |','|---|---|---|',"| Quietly | 1.2.3 | ``$($script:tag)`` |",'',
            "- Base: ``develop`` at ``$base``; release commit ``$commit``.",
            "- Merge requested from the facade: yes, with a merge commit once ``$($script:check)`` succeeds.",
            '- Tags are created on the merge commit only, then pushed atomically; no branch other than this one is pushed.') -join "`n"
        [IO.File]::ReadAllText($body)|Should -BeExactly ($expectedBody+"`n")
        Should -Invoke New-QuietPullRequestBody -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$Template -ceq "## Fixture template`n" -and $Body -ceq $expectedBody}
        Should -Invoke Assert-QuietPullRequestCiEvidence -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $root -and $Repository -ceq 'fixture/repo' -and $Number -eq 12 -and $ExpectedHead -ceq $commit -and @($CheckRollup).Count -eq 1 -and $CheckRollup[0].name -ceq $script:check -and $null -ne $GitHubCommand}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $root -and "$Module" -ceq 'Core' -and $Version -ceq '1.2.3' -and !$PreviewSpecified -and !$NextPreview -and "$KnownTags" -ceq 'other/v0' -and !$NoCommit}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $root -and "$Module" -ceq 'Core' -and $Version -ceq '1.2.3' -and !$PreviewSpecified -and !$NextPreview -and "$KnownTags" -ceq "other/v0 $other`trefs/tags/remote/v0" -and !$NoCommit}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$NoCommit -and $WorkspaceRoot -ceq $root -and "$Module" -ceq 'Core' -and $Version -ceq '1.2.3' -and "$KnownTags" -ceq 'other/v0 remote/v0'}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 3
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {!$NoCommit -and $WorkspaceRoot -ceq $root -and "$Module" -ceq 'Core' -and $Version -ceq '1.2.3' -and $Remote -ceq 'origin' -and $DeliveryBranch -ceq 'develop' -and $null -ne $GitCommand -and "$CommitCommand" -ceq "$commitCommand" -and !$PesterBoundParameters.ContainsKey('Message')}
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$NoCommit -and $Remote -ceq 'origin' -and $DeliveryBranch -ceq 'develop' -and "$CommitCommand" -ceq "$commitCommand"}
        # Both effects run for real: neither preview nor a second confirmation is forwarded.
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 2 -ParameterFilter {$PesterBoundParameters.ContainsKey('WhatIf') -and !$PesterBoundParameters['WhatIf'] -and $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']}
        # The pull request description is written without a byte order mark.
        [IO.File]::ReadAllBytes($body)[0]|Should -Be ([byte][char]'R')
        Should -Invoke Push-QuietReleaseTags -ModuleName ReleaseFlow -Exactly 0
        $script:world.Current|Should -BeExactly 'feature/work'
        $saved=Read-QuietReleaseFlowState -Path $result.Receipt
        $saved.Completed|Should -BeTrue
    }

    It 'forwards the selection, message and remote of the request' {
        $script:world.Url='git@github.com:fixture/other.git'
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge -Message 'Release now' -Preview 3 -PreviewSpecified -NextPreview -Module 'Core','Git'
        $result.Repository|Should -BeExactly 'fixture/other'
        $result.Request.Message|Should -BeExactly 'Release now'
        $result.Request.Preview|Should -Be 3
        $result.Request.PreviewSpecified|Should -BeTrue
        $result.Request.NextPreview|Should -BeTrue
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {!$NoCommit -and $Message -ceq 'Release now' -and $Preview -eq 3 -and $PreviewSpecified -and $NextPreview -and "$Module" -ceq 'Core Git'}
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$NoCommit -and $Preview -eq 3 -and $PreviewSpecified -and $NextPreview -and "$Module" -ceq 'Core Git'}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 3 -ParameterFilter {$Preview -eq 3 -and $PreviewSpecified -and $NextPreview -and "$Module" -ceq 'Core Git'}
    }

    It 'keeps the declared minimums out of a release that does not ask to lower them' {
        Mock Get-QuietReleaseMinimumConflict -ModuleName ReleaseFlow {throw 'not requested'}
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.Request.LowerMinimum|Should -BeFalse
        @($result.LoweredMinimums).Count|Should -Be 0
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {$LowerMinimum}
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {$LowerMinimum}
    }

    Context 'lowered minimums' {
        BeforeEach {
            $script:conflicts=@([pscustomobject]@{Change='Quietly.Git requires Quietly 1.2.3 (was 2.0.0)'},[pscustomobject]@{Change='Other requires Quietly 1.2.3 (was 3.0.0)'})
            Mock Get-QuietReleaseMinimumConflict -ModuleName ReleaseFlow {$script:conflicts}
        }

        It 'commits them with the version and lists them in the pull request and the receipt' {
            $result=Invoke-QuietReleaseFlow @start @callbacks -Merge -LowerMinimum
            $result.Completed|Should -BeTrue
            $result.Request.LowerMinimum|Should -BeTrue
            $result.LoweredMinimums|Should -BeExactly $script:conflicts.Change
            $body=[IO.File]::ReadAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($result.Receipt),'pull-request.md'))
            $body|Should -Match ([regex]::Escape("| ``$($script:tag)`` |`n`nLowered minimums:`n`n- Quietly.Git requires Quietly 1.2.3 (was 2.0.0)`n- Other requires Quietly 1.2.3 (was 3.0.0)`n`n- Base:"))
            Should -Invoke Get-QuietReleaseMinimumConflict -ModuleName ReleaseFlow -Exactly 2 -ParameterFilter {$WorkspaceRoot -ceq $root -and $Release[0].Version -ceq '1.2.3'}
            Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 2 -ParameterFilter {$LowerMinimum -and !$NoCommit}
            # The merged manifests must satisfy the minimums by themselves.
            Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$NoCommit -and !$LowerMinimum}
            Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {!$NoCommit -and $LowerMinimum}
        }

        It 'opens a pull request for the minimums alone when the version is already delivered' {
            $script:selection[0].VersionChanged=$false
            $result=Invoke-QuietReleaseFlow @start @callbacks -Merge -LowerMinimum
            $result.Phases.Commit|Should -BeExactly 'Confirmed'
            $result.CommitRevision|Should -BeExactly $commit
        }

        It 'tags the delivery tip when neither a version nor a minimum changes' {
            $script:selection[0].VersionChanged=$false;$script:conflicts=@()
            $result=Invoke-QuietReleaseFlow @start @callbacks -Merge -LowerMinimum
            $result.Phases.Commit|Should -BeExactly 'Skipped'
        }

        It 'names them in the plan' {
            $path=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
            $null=Start-Transcript -LiteralPath $path -UseMinimalHeader
            try{$result=Invoke-QuietReleaseFlow @start @callbacks -LowerMinimum -WhatIf}finally{$null=Stop-Transcript}
            ([IO.File]::ReadAllText($path) -replace '\r?\n','')|Should -Match ([regex]::Escape('Release Quietly 1.2.3; Quietly.Git requires Quietly 1.2.3 (was 2.0.0), Other requires Quietly 1.2.3 (was 3.0.0) (provisional) through release/core-1.2.3-'))
            $result.LoweredMinimums|Should -BeExactly $script:conflicts.Change
        }

        It 'resumes the commit with the recorded request' {
            $script:world.Fail['commit']=@{When='Before';Error='commit stopped'}
            $failure=& $fail @{Merge=$true;LowerMinimum=$true}
            $result=& $resume ([string]$failure.Exception.Data['ReleaseFlowReceipt'])
            $result.Completed|Should -BeTrue
            Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 2 -ParameterFilter {!$NoCommit -and $LowerMinimum}
        }

        It 'resumes a receipt written before the request had LowerMinimum' {
            $script:world.Fail['commit']=@{When='Before';Error='commit stopped'}
            $failure=& $fail @{Merge=$true}
            $receipt=[string]$failure.Exception.Data['ReleaseFlowReceipt']
            & $edit $receipt {param($saved) $saved.Request.Remove('LowerMinimum');$saved.Remove('LoweredMinimums')}
            (& $resume $receipt).Completed|Should -BeTrue
            Should -Invoke Get-QuietReleaseMinimumConflict -ModuleName ReleaseFlow -Exactly 0
        }
    }

    It 'resolves the repository of <Remote>' -ForEach @(
        @{Remote='https://github.com/owner/name';Expected='owner/name'}
        @{Remote='https://github.com/owner/name.git/';Expected='owner/name'}
        @{Remote='ssh://git@github.com/owner/name.git';Expected='owner/name'}
        @{Remote='git@github.com:owner/my.repo';Expected='owner/my.repo'}
    ) {
        $script:world.Url=$Remote
        (Invoke-QuietReleaseFlow @start @callbacks -WhatIf).Repository|Should -BeExactly $Expected
    }

    It 'rejects the remote URL <Remote>' -ForEach @(
        @{Remote='https://gitlab.com/owner/name.git'}
        @{Remote='https://github.com/owner'}
        @{Remote='https://github.com/owner/name/extra'}
        @{Remote='xhttps://github.com/owner/name'}
    ) {
        $script:world.Url=$Remote
        {Invoke-QuietReleaseFlow @start @callbacks -WhatIf}|Should -Throw -ExpectedMessage 'ReleaseFlowRemoteNotGitHub: pass -Repository owner/name.'
    }

    It 'previews the planned release without effects or receipt under WhatIf' {
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$result=Invoke-QuietReleaseFlow @start @callbacks -WhatIf -Merge}finally{$null=Stop-Transcript}
        $result.Receipt|Should -BeNullOrEmpty
        $result.Provisional|Should -BeTrue
        $result.Phases.Prepare|Should -BeExactly 'NotStarted'
        $result.Tags|Should -HaveCount 0
        Test-Path -LiteralPath ([IO.Path]::Combine($root,'artifacts'))|Should -BeFalse
        @($script:world.Calls|Where-Object {$_ -match '\A(git (switch|fetch|status)|push|gh )'})|Should -HaveCount 0
        $script:world.Snapshots|Should -HaveCount 0
        $text=([IO.File]::ReadAllText($transcript)) -replace '\s+',' '
        $text|Should -BeLike ('*Release Quietly 1.2.3 (provisional) through '+$result.Branch+' and a pull request into origin/develop on fixture/repo; merge=True; tags follow the merge*')
        $text|Should -BeLike ('*'+$root+' @ '+$original+'*')
    }

    It 'names a multi-module release after every component in the WhatIf preview' {
        $script:selection=@(
            [pscustomobject]@{Module='Quietly';Component='Core';Version='1.2.3';Tag='Quietly/v1.2.3';VersionChanged=$true}
            [pscustomobject]@{Module='Quietly.Git';Component='Git';Version='1.2.3';Tag='Quietly.Git/v1.2.3';VersionChanged=$true}
        )
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$preview=Invoke-QuietReleaseFlow @start @callbacks -Module 'Core','Git' -WhatIf}finally{$null=Stop-Transcript}
        $preview.Branch|Should -Match '\Arelease/core-git-1\.2\.3-\d{8}-\d{6}-[0-9a-f]{6}\z'
        @($preview.Releases|ForEach-Object {$_.Module+'|'+$_.Component+'|'+$_.Version+'|'+$_.Tag})|Should -Be @('Quietly|Core|1.2.3|Quietly/v1.2.3','Quietly.Git|Git|1.2.3|Quietly.Git/v1.2.3')
        (([IO.File]::ReadAllText($transcript)) -replace '\s+',' ')|Should -BeLike '*Release Quietly 1.2.3, Quietly.Git 1.2.3 (provisional) through *'
    }

    It 'resumes the tagging of versions the delivery branch already carries without the pull request template' {
        $script:selection[0].VersionChanged=$false
        $script:world.Fail['tags']=@{When='Before';Error='TagsUnavailable'}
        $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
        (Read-QuietReleaseFlowState -Path $receipt).Phases.PullRequest|Should -BeExactly 'Skipped'
        [IO.File]::Delete([IO.Path]::Combine($root,'.github','pull_request_template.md'))
        (& $resume $receipt).Completed|Should -BeTrue
    }

    It 'resumes on Linux, where the workspace root comparison is ordinal' {
        $script:selection[0].VersionChanged=$false
        $script:world.Fail['tags']=@{When='Before';Error='TagsUnavailable'}
        $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
        Invoke-QuietTestAsPlatform -Module $script:releaseFlowModule -Platform Linux -ScriptBlock {(& $resume $receipt).Completed|Should -BeTrue}
    }

    It 'requires a clean checkout before writing a receipt' {
        $script:world.Dirty=$true
        {Invoke-QuietReleaseFlow @start @callbacks}|Should -Throw -ExpectedMessage 'ReleaseFlowRequiresCleanCheckout'
        Test-Path -LiteralPath ([IO.Path]::Combine($root,'artifacts'))|Should -BeFalse
    }

    It 'uses an explicit repository and remote' {
        $script:world.Url='https://gitlab.com/fixture/repo.git'
        $result=Invoke-QuietReleaseFlow @start @callbacks -Repository 'other/repo' -Merge
        $result.Repository|Should -BeExactly 'other/repo'
        (& $count 'git remote get-url *')|Should -Be 0
        $script:world.MergeArguments|Should -BeExactly "pr merge 12 --repo other/repo --merge --match-head-commit $commit"
    }

    It 'tags the delivery tip without a PR when it already carries the versions' {
        $script:selection[0].VersionChanged=$false
        $script:world.Merged=$false
        $result=Invoke-QuietReleaseFlow @start @callbacks
        foreach($name in 'Commit','Push','PullRequest','Merge'){$result.Phases[$name]|Should -BeExactly 'Skipped'}
        $result.Phases.Tag|Should -BeExactly 'Confirmed'
        $result.CommitRevision|Should -BeExactly $base
        $result.MergeCommit|Should -BeExactly $base
        $result.Provisional|Should -BeFalse
        @($script:world.Calls|Where-Object {$_ -like 'gh *' -or $_ -like 'push *'})|Should -HaveCount 0
        @($script:world.Snapshots)|Should -Be @(':NNNNNNN','Prepare:PNNNNNN','Prepare:CNNNNNN','Commit:CSSSSNN','Tag:CSSSSPN','Tag:CSSSSCN',':CSSSSCC')
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {!$NoCommit}
    }

    It 'releases Core when no module is named' {
        $result=Invoke-QuietReleaseFlow -WorkspaceRoot $root -Version '1.2.3' -PollSeconds 0 -Confirm:$false -Merge @callbacks
        $result.Completed|Should -BeTrue
        @($result.Request.Module)|Should -Be @('Core')
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -ParameterFilter {"$Module" -ceq 'Core'}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {"$Module" -cne 'Core'}
    }

    It 'stops at once on a workspace path that cannot be resolved, even when no caller catches errors' {
        {Invoke-QuietReleaseFlow @start @callbacks -WorkspaceRoot ($root+"`0x") -Merge}|Should -Throw
        $script:world.Calls|Should -HaveCount 0
        # A pipeline without any enclosing try continues after a statement-terminating error unless the flow stops it.
        $calls=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
        $ps=[powershell]::Create()
        try{
            $null=$ps.AddScript({
                param($ModulePath,$Root,$Calls)
                Import-Module $ModulePath -DisableNameChecking -ErrorAction Stop
                $git={param([string[]]$Arguments) [void]$Calls.Add('git '+($Arguments -join ' '));[pscustomobject]@{Value='';HasOutput=$false;Lines=@()}}.GetNewClosure()
                Invoke-QuietReleaseFlow -WorkspaceRoot ($Root+"`0x") -Version '1.2.3' -Repository 'o/r' -GitCommand $git -CommitCommand {} -PushBranchCommand {} -GitHubCommand {} -Confirm:$false
            }).AddArgument($script:releaseFlowModule.Path).AddArgument($root).AddArgument($calls)
            $failure=$null;try{$null=$ps.Invoke()}catch{$failure=$_}
            ($failure -or $ps.HadErrors)|Should -BeTrue
        }finally{$ps.Dispose()}
        @($calls)|Should -HaveCount 0
    }

    It 'stops before any branch effect when the pull request template cannot be read' {
        [IO.File]::Delete([IO.Path]::Combine($root,'.github','pull_request_template.md'))
        $failure=& $fail @{Merge=$true}
        $failure.Exception.GetBaseException()|Should -BeOfType ([IO.FileNotFoundException])
        $saved=Read-QuietReleaseFlowState -Path $failure.Exception.Data['ReleaseFlowReceipt']
        $saved.Failure|Should -Not -BeNullOrEmpty
        $saved.Phases.Prepare|Should -BeExactly 'NotStarted'
        $script:world.Switches|Should -HaveCount 0
        (& $count 'push *')|Should -Be 0
        (& $count 'gh *')|Should -Be 0
    }

    It 'refuses a local release branch that already exists' {
        $callbacks.GitCommand={param([string[]]$Arguments) if(($Arguments -join ' ') -match '\Afor-each-ref --format=%\(objectname\) refs/heads/(release/.+)\z'){return & $script:result $base};& $git $Arguments}
        {Invoke-QuietReleaseFlow @start @callbacks}|Should -Throw -ExpectedMessage 'ReleaseBranchAlreadyExists: release/core-1.2.3-*'
        $script:world.Current|Should -BeExactly 'feature/work'
    }

    It 'refuses a remote release branch that already exists' {
        $callbacks.GitCommand={param([string[]]$Arguments) if(($Arguments -join ' ') -match '\Als-remote --heads origin refs/heads/(release/.+)\z'){return & $script:result ("x`trefs/heads/"+$Matches[1])};& $git $Arguments}
        $failure=& $fail
        $failure.Exception.Message|Should -BeLike 'ReleaseBranchAlreadyExists: origin/release/core-1.2.3-*'
        (Read-QuietReleaseFlowState -Path $failure.Exception.Data['ReleaseFlowReceipt']).Phases.Prepare|Should -BeExactly 'NotStarted'
        $script:world.Current|Should -BeExactly 'feature/work'
        @($script:world.Messages)[-1]|Should -BeExactly ('Release flow stopped: '+$failure.Exception.Message+' during phase Prepare; original branch restored=True. Resume with: ./scripts/Invoke-QuietRelease.ps1 -Resume '''+$failure.Exception.Data['ReleaseFlowReceipt']+'''')
    }

    It 'stops on a failed required check, records the failure and restores the branch' {
        $script:world.Check='FAILURE'
        $failure=& $fail @{Merge=$true}
        $failure.Exception.Message|Should -BeExactly "ReleasePullRequestChecksFailed: $url"
        $receipt=$failure.Exception.Data['ReleaseFlowReceipt']
        $saved=Read-QuietReleaseFlowState -Path $receipt
        $saved.Failure|Should -BeExactly "ReleasePullRequestChecksFailed: $url"
        $saved.LastCheck|Should -BeExactly 'ReleasePullRequestChecksFailed'
        $saved.Interrupted|Should -BeFalse
        $saved.Completed|Should -BeFalse
        $saved.Phase|Should -BeExactly 'Merge'
        $saved.Phases.PullRequest|Should -BeExactly 'Confirmed'
        $saved.Phases.Merge|Should -BeExactly 'NotStarted'
        $script:world.Current|Should -BeExactly 'feature/work'
        $script:world.Switches[-1]|Should -BeExactly 'switch feature/work'
        $script:world.Merged|Should -BeFalse
        @($script:world.Snapshots)[-1]|Should -BeExactly 'Merge:CCCCNNN'
        @($script:world.Messages)[-1]|Should -BeExactly ("Release flow stopped: ReleasePullRequestChecksFailed: $url during phase Merge; original branch restored=True. Resume with: ./scripts/Invoke-QuietRelease.ps1 -Resume '$receipt'")
    }

    It 'fails on a <Label> pull request' -ForEach @(
        @{Label='closed';Change={$script:world.PullState='CLOSED'};Error='ReleasePullRequestClosed'}
        @{Label='replaced head';Change={$script:world.ViewHead=& $script:sha '9'};Error='ReleasePullRequestHeadChanged'}
    ) {
        & $Change
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly "$($Error): $url"
    }

    It 'reports a pending check once while polling at the requested interval' {
        $script:world.PendingViews=2
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge -PollSeconds 7
        $result.Completed|Should -BeTrue
        $progress=@($script:world.Messages|Where-Object {$_ -like 'Progress: *'})
        $progress|Should -HaveCount 1
        $progress[0]|Should -Match ('\AProgress: '+[regex]::Escape($url)+' RequiredCheckPending; polling every 7 s until \d{4}-\d\d-\d\d \d\d:\d\d:\d\dZ\z')
        Should -Invoke Wait-QuietReleaseInterval -ModuleName ReleaseFlow -Exactly 2 -ParameterFilter {$Seconds -eq 7}
        @($script:world.Snapshots|Where-Object {$_ -ceq 'Merge:CCCCNNN'})|Should -HaveCount 2
    }

    It 'sends one merge while GitHub still shows the pull request open' {
        $script:world.MergeLag=$true
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.Completed|Should -BeTrue
        (& $count 'gh pr merge *')|Should -Be 1
        (& $count 'gh pr view *')|Should -Be 3
    }

    It 'titles and summarizes a two-module release in the planned order' {
        $second='Quietly.Git/v1.2.3'
        $script:selection=@($script:selection)+@([pscustomobject]@{Module='Quietly.Git';Component='Git';Version='1.2.3';Tag=$second;VersionChanged=$true})
        $tags=@($script:tag,$second)
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow {
            $w=$script:world
            if($NoCommit){foreach($name in $tags){$w.RemoteTags[$name]=$w.Head};return [pscustomobject]@{Revision=$w.Head;Pushed=$true;Created=$tags;Receipt='r'}}
            $w.Branches[$w.Current]=$w.Commit
            [pscustomobject]@{Mode='Commit';Committed=$true;Releases=@($tags|ForEach-Object {[pscustomobject]@{Tag=$_}});Revision=$w.Commit}
        }
        $two=$start.Clone();$two.Module=@('Core','Git')
        $result=Invoke-QuietReleaseFlow @two @callbacks -Merge
        $result.Completed|Should -BeTrue
        $script:world.Created|Should -BeLike '* --title Release Core 1.2.3, Git 1.2.3 --body-file *'
        @($script:world.Messages)[-1]|Should -BeExactly ("Summary: released $($script:tag), $second on $merge")
    }

    It 'waits for a manual merge without merging itself' {
        $script:world.MergeAfterViews=3
        $result=Invoke-QuietReleaseFlow @start @callbacks
        $result.Completed|Should -BeTrue
        $result.MergeRequested|Should -BeFalse
        $script:world.MergeArguments|Should -BeNullOrEmpty
        @($script:world.Messages|Where-Object {$_ -like "Progress: $url AwaitingManualMerge; polling every 0 s until *"})|Should -HaveCount 1
        [IO.File]::ReadAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($result.Receipt),'pull-request.md'))|Should -BeLike '*- Merge requested from the facade: no; merge manually, the facade then tags the merge commit.*'
        Should -Invoke Assert-QuietPullRequestCiEvidence -ModuleName ReleaseFlow -Exactly 0
    }

    It 'times out while waiting, then resumes and completes without repeating effects' {
        $script:world.PendingViews=100
        $failure=& $fail @{Merge=$true;TimeoutMinutes=0}
        $failure.Exception.Message|Should -BeExactly 'ReleasePullRequestTimeout: RequiredCheckPending after 0 min'
        $receipt=$failure.Exception.Data['ReleaseFlowReceipt']
        $script:world.PendingViews=0
        $resumed=& $resume $receipt
        $resumed.Completed|Should -BeTrue
        $resumed.Failure|Should -BeNullOrEmpty
        $resumed.Tags|Should -Be @($script:tag)
        (& $count 'push *')|Should -Be 1
        (& $count 'gh pr create *')|Should -Be 1
        (& $count 'gh pr merge *')|Should -Be 1
        {Invoke-QuietReleaseFlow -WorkspaceRoot $root -Resume $receipt @callbacks -Confirm:$false}|Should -Throw -ExpectedMessage "ReleaseResumeAlreadyCompleted: $receipt"
    }

    It 'records an operator stop during <Label>' -ForEach @(
        @{Label='the branch push, without restoring the branch';BlockOn='push';Phase='Push';State='Unknown';Restored='False';Current='release'}
        @{Label='the pull request polling, then restores the branch';BlockOn='view';Phase='Merge';State='NotStarted';Restored='True';Current='feature/work'}
        @{Label='the delivery fetch, before any switch, then restores the branch';BlockOn='git fetch';Phase='Prepare';State='NotStarted';Restored='True';Current='feature/work'}
        @{Label='the release branch switch, without a second switch';BlockOn='git switch';Phase='Prepare';State='Unknown';Restored='False';Current='feature/work'}
        @{Label='the remote tag listing after the switch, then restores the branch';BlockOn='git ls-remote --tags';Phase='Commit';State='NotStarted';Restored='True';Current='feature/work'}
    ) {
        # PowerShell.Stop() is the Ctrl+C path: catch blocks are skipped and only finally runs.
        $shared=[hashtable]::Synchronized(@{Calls=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new());Messages=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
            Current='feature/work';Branches=[hashtable]::Synchronized(@{'feature/work'=('1'*40)});Remote=[hashtable]::Synchronized(@{});BlockOn=$BlockOn;Blocked=$false})
        $module=$script:releaseFlowModule.Path
        $ps=[powershell]::Create()
        try{
            $null=$ps.AddScript({
                param($ModulePath,$Root,$Shared)
                Import-Module $ModulePath -DisableNameChecking -ErrorAction Stop
                # The doubles inside the module read the shared world from module scope; the callbacks below read $Shared from this script.
                & (Get-Module ReleaseFlow) {
                    param($World)
                    $script:releaseShared=$World
                    function script:Write-Host {param($Object) [void]$script:releaseShared.Messages.Add([string]$Object)}
                    function script:Get-QuietModuleReleaseSelection {[CmdletBinding()]param([Parameter(ValueFromRemainingArguments)]$Rest) [pscustomobject]@{Module='M';Component='Core';Version='1.2.3';Tag='M/v1.2.3';VersionChanged=$true}}
                    function script:Invoke-QuietModuleRelease {[CmdletBinding(SupportsShouldProcess)]param([Parameter(ValueFromRemainingArguments)]$Rest)
                        $null=$PSCmdlet.ShouldProcess('release commit')
                        $script:releaseShared.Branches[$script:releaseShared.Current]=('3'*40)
                        [pscustomobject]@{Mode='Commit';Committed=$true;Releases=@([pscustomobject]@{Tag='M/v1.2.3'});Revision=('3'*40)}}
                    function script:New-QuietPullRequestBody {param($Body,$Template) $Body}
                } $Shared
                $block={if(!$Shared.Blocked){$Shared.Blocked=$true;Start-Sleep -Seconds 20}}
                $git={
                    param([string[]]$Arguments)
                    $w=$Shared;$text=$Arguments -join ' ';[void]$w.Calls.Add('git '+$text)
                    if(('git '+$text).StartsWith($w.BlockOn,[StringComparison]::Ordinal)){& $block}
                    $value=switch -Regex -CaseSensitive ($text){
                        '\Arev-parse --abbrev-ref HEAD\z'{$w.Current;break}
                        '\Arev-parse --verify HEAD\^\{commit\}\z'{$w.Branches[$w.Current];break}
                        '\Arev-parse --verify FETCH_HEAD'{'2'*40;break}
                        '\Acheck-ref-format --branch (.+)\z'{$Matches[1];break}
                        '\Afor-each-ref \S+ refs/heads/(.+)\z'{[string]$w.Branches[$Matches[1]];break}
                        '\Als-remote --heads origin refs/heads/(.+)\z'{$tip=$w.Remote[$Matches[1]];if($tip){"$tip`trefs/heads/$($Matches[1])"}else{''};break}
                        '\Aswitch --no-track -c (\S+) (\S+)\z'{$w.Branches[$Matches[1]]=$Matches[2];$w.Current=$Matches[1];'';break}
                        '\Aswitch (\S+)\z'{$w.Current=$Matches[1];'';break}
                        default{''}
                    }
                    [pscustomobject]@{Value=[string]$value;HasOutput=[bool]$value;Lines=@()}
                }
                $push={param($Root,$Remote,$Branch) [void]$Shared.Calls.Add("push $Remote $Branch");if($Shared.BlockOn -ceq 'push'){& $block};$Shared.Remote[$Branch]=$Shared.Branches[$Branch]}
                $github={param([string[]]$Arguments) [void]$Shared.Calls.Add('gh '+($Arguments -join ' '));switch($Arguments[1]){'list'{'[]'} 'create'{'https://github.com/o/r/pull/7'} 'view'{& $block}}}
                Invoke-QuietReleaseFlow -WorkspaceRoot $Root -Version '1.2.3' -Repository 'o/r' -Merge -PollSeconds 0 -GitCommand $git -CommitCommand {} -PushBranchCommand $push -GitHubCommand $github -Confirm:$false
            }).AddArgument($module).AddArgument($root).AddArgument($shared)
            $async=$ps.BeginInvoke()
            $clock=[Diagnostics.Stopwatch]::StartNew()
            while(!$shared.Blocked -and !$async.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 60){[Threading.Thread]::Sleep(50)}
            $shared.Blocked|Should -BeTrue
            $ps.Stop()
            $stopped=$null;try{$null=$ps.EndInvoke($async)}catch{$stopped=$_.Exception.InnerException}
            $stopped|Should -BeOfType ([Management.Automation.PipelineStoppedException])
        }finally{$ps.Dispose()}
        $receipt=[IO.Directory]::GetFiles([IO.Path]::Combine($root,'artifacts','releases'),'release-flow.json',[IO.SearchOption]::AllDirectories)[0]
        $saved=Read-QuietReleaseFlowState -Path $receipt
        $saved.Failure|Should -BeNullOrEmpty
        $saved.Interrupted|Should -BeTrue
        $saved.Phase|Should -BeExactly $Phase
        $saved.Phases[$Phase]|Should -BeExactly $State
        $expectedCurrent=if($Current -ceq 'release'){$saved.Branch}else{$Current}
        $shared.Current|Should -BeExactly $expectedCurrent
        @($shared.Messages)[-1]|Should -BeExactly ("Release flow interrupted during phase $Phase; original branch restored=$Restored. Resume with: ./scripts/Invoke-QuietRelease.ps1 -Resume '$receipt'")
    }

    It 'reports an unrestored branch when the restore fails' {
        $script:world.Check='FAILURE'
        $callbacks.GitCommand={param([string[]]$Arguments) if($Arguments[0] -ceq 'switch' -and $Arguments[1] -ceq 'feature/work'){throw 'switch refused'};& $git $Arguments}
        $null=& $fail @{Merge=$true}
        @($script:world.Messages)[-1]|Should -BeLike '* during phase Merge; original branch restored=False (switch refused). Resume with: *'
    }

    It 'leaves a dirty checkout where it stopped' {
        $script:world.Check='FAILURE'
        $callbacks.GitCommand={param([string[]]$Arguments) if(($Arguments -join ' ') -ceq 'status --porcelain=v1 --untracked-files=normal' -and $script:world.Current -cne 'feature/work' -and $script:world.Views){return & $script:result ' M file'};& $git $Arguments}
        $null=& $fail @{Merge=$true}
        $script:world.Current|Should -Not -BeExactly 'feature/work'
        @($script:world.Messages)[-1]|Should -BeLike '*original branch restored=False.*'
    }

    It 'restores a detached original checkout' {
        $script:world.Current='HEAD'
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.OriginalBranch|Should -BeExactly 'HEAD'
        $script:world.Switches[-1]|Should -BeExactly "switch --detach $original"
        $script:world.Head|Should -BeExactly $original
    }

    It 'restores a detached original checkout after a failure' {
        $script:world.Current='HEAD'
        $script:world.Check='FAILURE'
        $null=& $fail @{Merge=$true}
        $script:world.Switches[-1]|Should -BeExactly "switch --detach $original"
    }

    It 'refuses a release commit that differs from the plan' {
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {!$NoCommit} {[pscustomobject]@{Mode='Commit';Committed=$true;Releases=@([pscustomobject]@{Tag='other/v1'});Revision=$script:world.Commit}}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the committed selection differs from the planned one.'
    }

    It 'refuses a release helper result with <Label>' -ForEach @(
        @{Label='another mode';Result=@{Mode='Tag';Committed=$true}}
        @{Label='no commit';Result=@{Mode='Commit';Committed=$false}}
        @{Label='its mode in another case';Result=@{Mode='commit';Committed=$true}}
    ) {
        $shape=$Result
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {!$NoCommit} {[pscustomobject]@{Mode=$shape.Mode;Committed=$shape.Committed;Releases=@([pscustomobject]@{Tag=$script:tag});Revision=$script:world.Commit}}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the committed selection differs from the planned one.'
    }

    It 'compares committed tags one by one, not as one concatenated text, when <Label>' -ForEach @(
        @{Label='the commit merges two planned tags';Planned=@('A/v1','B/v1');Committed=@('A/v1B/v1')}
        @{Label='the commit splits one planned tag';Planned=@('A/v1B/v1');Committed=@('A/v1','B/v1')}
    ) {
        $script:selection=@($Planned|ForEach-Object {[pscustomobject]@{Module=$_;Component='Core';Version='1.2.3';Tag=$_;VersionChanged=$true}})
        $tags=$Committed
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {!$NoCommit} {[pscustomobject]@{Mode='Commit';Committed=$true;Releases=@($tags|ForEach-Object {[pscustomobject]@{Tag=$_}});Revision=$script:world.Commit}}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the committed selection differs from the planned one.'
    }

    It 'refuses a release commit whose tag differs from the plan by case only' {
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {!$NoCommit} {[pscustomobject]@{Mode='Commit';Committed=$true;Releases=@([pscustomobject]@{Tag=$script:tag.ToUpperInvariant()});Revision=$script:world.Commit}}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the committed selection differs from the planned one.'
    }

    It 'refuses the start option <Parameter> together with a resume' -ForEach @(
        @{Parameter='Module';Value='Core'}
        @{Parameter='Preview';Value=4}
        @{Parameter='PreviewSpecified';Value=$true}
        @{Parameter='NextPreview';Value=$true}
        @{Parameter='Message';Value='Release'}
        @{Parameter='LowerMinimum';Value=$true}
        @{Parameter='Remote';Value='upstream'}
        @{Parameter='DeliveryBranch';Value='main'}
        @{Parameter='Repository';Value='owner/name'}
    ) {
        $arguments=@{WorkspaceRoot=$root;Resume='none.json';Confirm=$false;$Parameter=$Value}
        {Invoke-QuietReleaseFlow @arguments @callbacks}|Should -Throw -ErrorId 'AmbiguousParameterSet,Invoke-QuietReleaseFlow'
    }

    It 'asks for the version when neither a version nor a receipt to resume is given' {
        {Invoke-QuietReleaseFlow -WorkspaceRoot $root @callbacks -Confirm:$false}|Should -Throw -ErrorId 'MissingMandatoryParameter,Invoke-QuietReleaseFlow'
    }

    It 'refuses a push that the remote does not show' {
        $callbacks.PushBranchCommand={param($Root,$Remote,$Branch) $script:world.Calls.Add("push $Remote $Branch")}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseBranchPushNotObserved'
    }

    It 'refuses a push that the remote shows at the commit in another case' {
        $script:world.Commit='c'*40
        $callbacks.PushBranchCommand={param($Root,$Remote,$Branch) $script:world.RemoteBranches[$Branch]=([string]$script:world.Branches[$Branch]).ToUpperInvariant()}
        (& $fail).Exception.Message|Should -BeExactly 'ReleaseBranchPushNotObserved'
    }

    It 'refuses <Label>' -ForEach @(
        @{Label='several pull requests for the branch';Change={param($w) $w.Pulls=@(@{number=1;headRefName='__BRANCH__';url='u1'},@{number=2;headRefName='__BRANCH__';url='u2'})};Error='ReleasePullRequestAmbiguous'}
        @{Label='an unrecognized creation output';Change={param($w) $w.CreateUrl='created'};Error='ReleasePullRequestCreationNotObserved'}
        @{Label='a creation output with a zero number';Change={param($w) $w.CreateUrl='https://github.com/fixture/repo/pull/0'};Error='ReleasePullRequestCreationNotObserved'}
    ) {
        $change=$Change
        $callbacks.GitHubCommand={param([string[]]$Arguments) if($Arguments[1] -ceq 'list'){$branch=$Arguments[[Array]::IndexOf($Arguments,'--head')+1];foreach($pull in $script:world.Pulls){if($pull.headRefName -ceq '__BRANCH__'){$pull.headRefName=$branch}}};& $github $Arguments}
        & $change $script:world
        (& $fail).Exception.Message|Should -BeExactly $Error
    }

    It 'adopts an existing pull request for the branch and ignores other heads' {
        $callbacks.GitHubCommand={param([string[]]$Arguments) if($Arguments[1] -ceq 'list'){$branch=$Arguments[[Array]::IndexOf($Arguments,'--head')+1];return ConvertTo-Json -InputObject @(@{number=12;headRefName=$branch;url=$url},@{number=13;headRefName='release/other';url='u13'},@{number=14;headRefName=$branch.ToUpperInvariant();url='u14'})};& $github $Arguments}
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.PullRequest.Number|Should -Be 12
        $result.PullRequest.Url|Should -BeExactly $url
        (& $count 'gh pr create *')|Should -Be 0
    }

    It 'refuses to tag a merge commit outside the delivery branch' {
        $script:world.NotOnDelivery=$true
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly "ReleaseRevisionNotOnDeliveryBranch: $merge"
        @($script:world.RemoteTags.Keys)|Should -HaveCount 0
    }

    It 'refuses a tag that <Label>' -ForEach @(
        @{Label='already exists remotely';Change={$script:world.RemoteTags[$script:tag]=& $script:sha '7'}}
        @{Label='exists locally and remotely';Change={$script:world.LocalTags=@($script:tag);$script:world.RemoteTags[$script:tag]=& $script:sha '7'}}
    ) {
        & $Change
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly "ReleaseVersionsDivergedSinceCommit: $($script:tag) was created after the release commit."
    }

    It 'refuses merged manifests that select other tags' {
        Mock Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -ParameterFilter {$NoCommit} {@([pscustomobject]@{Tag='other/v9'})}
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the merged manifests select other tags.'
    }

    It 'refuses created tags on <Label>' -ForEach @(
        @{Label='another commit';Change={$script:world.TagCommit=& $script:sha '8'}}
        @{Label='the merge commit in another case';Change={$script:world.Merge='d'*40;$script:world.TagCommit='D'*40}}
    ) {
        & $Change
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the created tags differ from the planned ones.'
    }

    It 'refuses created tags that <Label>' -ForEach @(
        @{Label='were not pushed';Result=@{Pushed=$false;Created=@('Quietly/v1.2.3')}}
        @{Label='differ';Result=@{Pushed=$true;Created=@('other/v1')}}
    ) {
        $shape=$Result
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {$NoCommit} {[pscustomobject]@{Revision=$script:world.Head;Pushed=$shape.Pushed;Created=$shape.Created;Receipt='r'}}
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: the created tags differ from the planned ones.'
    }

    It 'delivers tags left locally by an interrupted attempt' {
        Mock Invoke-QuietModuleRelease -ModuleName ReleaseFlow -ParameterFilter {$NoCommit} {throw 'must not recreate tags'}
        $script:world.LocalTags=@($script:tag)
        $result=Invoke-QuietReleaseFlow @start @callbacks -Merge
        $result.Phases.Tag|Should -BeExactly 'Confirmed'
        $result.TagReceipt|Should -BeNullOrEmpty
        Should -Invoke Push-QuietReleaseTags -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {"$Tag" -ceq $script:tag -and $Remote -ceq 'origin' -and $DeliveryBranch -ceq 'develop' -and $null -ne $GitCommand -and $PesterBoundParameters.ContainsKey('WhatIf') -and !$PesterBoundParameters['WhatIf'] -and $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']}
        Should -Invoke Get-QuietModuleReleaseSelection -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {$NoCommit}
    }

    It 'refuses reused local tags that <Label>' -ForEach @(
        @{Label='designate another commit';Result=@{Revision='other';Pushed=$true}}
        @{Label='were not pushed';Result=@{Revision='merge';Pushed=$false}}
    ) {
        $shape=$Result
        Mock Push-QuietReleaseTags -ModuleName ReleaseFlow {[pscustomobject]@{Revision=$(if($shape.Revision -ceq 'merge'){$script:world.Head}else{$shape.Revision});Pushed=$shape.Pushed}}
        $script:world.LocalTags=@($script:tag)
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: existing local tags designate another commit.'
    }

    It 'refuses reused local tags on the merge commit in another case' {
        $script:world.Merge='d'*40
        Mock Push-QuietReleaseTags -ModuleName ReleaseFlow {[pscustomobject]@{Revision=([string]$script:world.Head).ToUpperInvariant();Pushed=$true}}
        $script:world.LocalTags=@($script:tag)
        (& $fail @{Merge=$true}).Exception.Message|Should -BeExactly 'ReleaseVersionsDivergedSinceCommit: existing local tags designate another commit.'
    }

    It 'creates the tags when only <Label> holds the planned tag in another case' -ForEach @(
        @{Label='the local repository';Change={$script:world.LocalTags=@($script:tag.ToUpperInvariant())}}
        @{Label='the remote';Change={$script:world.RemoteTags[$script:tag.ToUpperInvariant()]=& $script:sha '7'}}
    ) {
        & $Change
        (Invoke-QuietReleaseFlow @start @callbacks -Merge).Completed|Should -BeTrue
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$NoCommit}
        Should -Invoke Push-QuietReleaseTags -ModuleName ReleaseFlow -Exactly 0
    }

    It 'delivers local tags while the remote holds the planned tag in another case only' {
        $script:world.LocalTags=@($script:tag);$script:world.RemoteTags[$script:tag.ToUpperInvariant()]=& $script:sha '7'
        (Invoke-QuietReleaseFlow @start @callbacks -Merge).Completed|Should -BeTrue
        Should -Invoke Push-QuietReleaseTags -ModuleName ReleaseFlow -Exactly 1
        Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly 0 -ParameterFilter {$NoCommit}
    }

    It 'restores an original branch named head by its name' {
        $script:world.Current='head';$script:world.Branches['head']=$original
        (Invoke-QuietReleaseFlow @start @callbacks -Merge).Completed|Should -BeTrue
        $script:world.Switches[-1]|Should -BeExactly 'switch head'
    }

    Context 'resume' {
        It 'refuses another checkout' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            {Invoke-QuietReleaseFlow -WorkspaceRoot ([IO.Path]::Combine($TestDrive,'elsewhere')) -Resume $receipt @callbacks -Confirm:$false}|Should -Throw -ExpectedMessage 'ReleaseResumeWorkspaceMismatch'
        }

        It 'accepts the same checkout through another spelling' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Check='SUCCESS'
            (Invoke-QuietReleaseFlow -WorkspaceRoot ($root+[IO.Path]::DirectorySeparatorChar) -Resume $receipt @callbacks -PollSeconds 0 -Confirm:$false).Completed|Should -BeTrue
        }

        It 'requires a clean checkout' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Dirty=$true
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseFlowRequiresCleanCheckout: inspect and discard or commit the interrupted edits first.'
        }

        It 'accepts the checkout spelled in another case only where paths ignore case' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Check='SUCCESS'
            $other=$root.ToUpperInvariant()
            if($IsWindows){
                (Invoke-QuietReleaseFlow -WorkspaceRoot $other -Resume $receipt @callbacks -PollSeconds 0 -Confirm:$false).Completed|Should -BeTrue
            }else{
                {Invoke-QuietReleaseFlow -WorkspaceRoot $other -Resume $receipt @callbacks -PollSeconds 0 -Confirm:$false}|Should -Throw -ExpectedMessage 'ReleaseResumeWorkspaceMismatch'
            }
        }

        It 'compares the checkout by the path rule of the platform it sees (<Platform>)' -ForEach @(
            @{Platform='Windows';Accepted=$true}
            @{Platform='Linux';Accepted=$false}
        ) {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $other=$root.ToUpperInvariant()
            $preview={Invoke-QuietReleaseFlow -WorkspaceRoot $other -Resume $receipt @callbacks -WhatIf}
            Invoke-QuietTestAsPlatform -Module (Get-Module ReleaseFlow) -Platform $Platform -ScriptBlock {
                if($Accepted){(& $preview).Branch|Should -BeLike 'release/core-1.2.3-*'}else{$preview|Should -Throw -ExpectedMessage 'ReleaseResumeWorkspaceMismatch'}
            }
        }

        It 'leaves a confirmed restore alone while it reconciles an earlier phase' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Check='SUCCESS'
            & $edit $receipt {param($s) $s.Phases.Merge='Unknown';$s.Phases.Restore='Confirmed'}
            $script:world.Switches.Clear()
            (& $resume $receipt @{Merge=$true}).Completed|Should -BeTrue
            @($script:world.Switches)|Should -Be @("switch --detach $merge")
        }

        It 'refuses a Prepare branch at its base in another case' {
            $script:world.Base='a'*40
            $script:world.Fail['switch']=@{When='After';Error='switch reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Branches[(Read-QuietReleaseFlowState -Path $receipt).Branch]='A'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Prepare'
        }

        It 'refuses a Commit branch at its base in another case' {
            $script:world.Base='a'*40
            $script:world.Fail['commit']=@{When='Before';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Branches[(Read-QuietReleaseFlowState -Path $receipt).Branch]='A'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Commit'
        }

        It 'refuses a made Commit whose parent is the base in another case' {
            $script:world.Base='a'*40
            $script:world.Fail['commit']=@{When='After';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Base='A'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Commit'
        }

        It 'refuses a release branch at its base in another case before its commit' {
            $script:world.Base='a'*40
            $script:world.Fail['commit']=@{When='Before';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            & $edit $receipt {param($s) $s.Phases.Commit='NotStarted'}
            $script:world.Branches[(Read-QuietReleaseFlowState -Path $receipt).Branch]='A'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: release branch moved before its commit'
        }

        It 'switches to the release branch from its name in another case' {
            $script:world.Fail['commit']=@{When='Before';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $branch=(Read-QuietReleaseFlowState -Path $receipt).Branch
            $script:world.Current=$branch.ToUpperInvariant()
            $script:world.Switches.Clear()
            (& $resume $receipt @{Merge=$true}).Completed|Should -BeTrue
            $script:world.Switches[0]|Should -BeExactly "switch $branch"
        }

        It 'refuses a remote branch at the commit in another case' {
            $script:world.Commit='c'*40
            $script:world.Fail['push']=@{When='After';Error='connection reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.RemoteBranches[(Read-QuietReleaseFlowState -Path $receipt).Branch]='C'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Push'
        }

        It 'refuses remote tags on the merge commit in another case' {
            $script:world.Merge='d'*40
            $script:world.Fail['tags']=@{When='After';Error='tag push reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.RemoteTags[$script:tag]='D'*40
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Tag'
        }

        It 'resumes after an opened pull request without reading the template again' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.PullRequest|Should -BeExactly 'Confirmed'
            [IO.File]::Delete([IO.Path]::Combine($root,'.github','pull_request_template.md'))
            $script:world.Check='SUCCESS'
            (& $resume $receipt @{Merge=$true}).Completed|Should -BeTrue
        }

        It 'keeps a manual merge when the resume does not request one' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
            $script:world.Check='SUCCESS'
            $script:world.MergeAfterViews=$script:world.Views+2
            $resumed=& $resume $receipt
            $resumed.Completed|Should -BeTrue
            $resumed.Request.Merge|Should -BeFalse
            $resumed.MergeRequested|Should -BeFalse
            (& $count 'gh pr merge *')|Should -Be 0
        }

        It 'previews the first phase that is neither confirmed nor skipped' {
            $script:selection[0].VersionChanged=$false
            $script:world.Fail['tags']=@{When='Before';Error='TagsUnavailable'}
            $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
            $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
            $null=Start-Transcript -LiteralPath $transcript
            try{$null=Invoke-QuietReleaseFlow -WorkspaceRoot $root -Resume $receipt @callbacks -WhatIf}finally{$null=Stop-Transcript}
            (([IO.File]::ReadAllText($transcript)) -replace '\s+',' ')|Should -BeLike '*Resume release from phase Tag; merge=False*'
        }

        It 'previews the next phase under WhatIf and adds a requested merge' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
            $calls=$script:world.Calls.Count
            $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
            $null=Start-Transcript -LiteralPath $transcript
            try{$preview=Invoke-QuietReleaseFlow -WorkspaceRoot $root -Resume $receipt @callbacks -Merge -WhatIf}finally{$null=Stop-Transcript}
            $preview.Request.Merge|Should -BeTrue
            $script:world.Calls.Count|Should -Be $calls
            (([IO.File]::ReadAllText($transcript)) -replace '\s+',' ')|Should -BeLike ('*Resume release from phase Merge; merge=True*'+$root+' @ '+$preview.Branch+'*')
            (Read-QuietReleaseFlowState -Path $receipt).Request.Merge|Should -BeFalse
        }

        It 'resumes with a merge requested only at resume' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail).Exception.Data['ReleaseFlowReceipt']
            $script:world.Check='SUCCESS'
            & $edit $receipt {param($r) $r.Interrupted=$true}
            $resumed=& $resume $receipt @{Merge=$true}
            $resumed.Completed|Should -BeTrue
            $resumed.Interrupted|Should -BeFalse
            $resumed.Failure|Should -BeNullOrEmpty
            $resumed.MergeRequested|Should -BeTrue
            (& $count 'gh pr merge *')|Should -Be 1
        }

        It 'reconciles a Prepare <Label>' -ForEach @(
            @{Label='branch at its base';When='After';Expected='Confirmed';Switches=0}
            @{Label='branch never created';When='Before';Expected='NotStarted';Switches=1}
        ) {
            $script:world.Fail['switch']=@{When=$When;Error='switch reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.Prepare|Should -BeExactly 'Unknown'
            $script:world.Switches.Clear()
            $resumed=& $resume $receipt @{Merge=$true}
            $resumed.Completed|Should -BeTrue
            @($script:world.Switches|Where-Object {$_ -like 'switch --no-track *'})|Should -HaveCount $Switches
            $script:world.Snapshots[$script:world.Snapshots.IndexOf('Prepare:UNNNNNN')+1]|Should -BeExactly $(if($Expected -ceq 'Confirmed'){'Prepare:CNNNNNN'}else{'Prepare:NNNNNNN'})
        }

        It 'refuses a Prepare branch that moved' {
            $script:world.Fail['switch']=@{When='After';Error='switch reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $branch=(Read-QuietReleaseFlowState -Path $receipt).Branch
            $script:world.Branches[$branch]=& $script:sha '6'
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Prepare'
        }

        It 'reconciles a Commit that <Label>' -ForEach @(
            @{Label='was made';When='After';Commits=1;Snapshot='Commit:CCNNNNN'}
            @{Label='was never made';When='Before';Commits=2;Snapshot='Commit:CNNNNNN'}
        ) {
            $script:world.Fail['commit']=@{When=$When;Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.Commit|Should -BeExactly 'Unknown'
            $script:world.Snapshots.Clear()
            $resumed=& $resume $receipt @{Merge=$true}
            $script:world.Snapshots[0]|Should -BeExactly $Snapshot
            $resumed.Completed|Should -BeTrue
            $resumed.CommitRevision|Should -BeExactly $commit
            Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly $Commits -ParameterFilter {!$NoCommit}
        }

        It 'confirms a made Commit only on the release branch with its versions' {
            $script:world.Fail['commit']=@{When='After';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $branch=(Read-QuietReleaseFlowState -Path $receipt).Branch
            $script:world.Switches.Clear()
            $resumed=& $resume $receipt @{Merge=$true}
            $script:world.Switches[0]|Should -BeExactly "switch $branch"
            $resumed.Provisional|Should -BeFalse
            Should -Invoke Select-QuietGalleryReleaseTargets -ModuleName ReleaseFlow -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $root -and "$Module" -ceq 'Core'}
        }

        It 'refuses a made Commit whose versions <Label>' -ForEach @(
            @{Label='differ';Targets=@(@{Module='Quietly';Version='9.9.9'})}
            @{Label='are absent';Targets=@()}
            @{Label='are duplicated';Targets=@(@{Module='Quietly';Version='1.2.3'},@{Module='Quietly';Version='1.2.3'})}
            @{Label='belong to the module named in another case';Targets=@(@{Module='QUIETLY';Version='1.2.3'})}
            @{Label='differ by case only';Selected='1.2.3-preview.1';Targets=@(@{Module='Quietly';Version='1.2.3-PREVIEW.1'})}
        ) {
            if($Selected){$script:selection[0].Version=$Selected}
            $script:world.Fail['commit']=@{When='After';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:targets=@($Targets|ForEach-Object {[pscustomobject]$_})
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Commit Quietly'
        }

        It 'refuses a Commit branch that moved elsewhere' {
            $script:world.Fail['commit']=@{When='After';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Branches[(Read-QuietReleaseFlowState -Path $receipt).Branch]=& $script:sha '6'
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Commit'
        }

        It 'refuses a release branch that moved before its commit' {
            $script:world.Fail['commit']=@{When='Before';Error='commit interrupted'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            & $edit $receipt {param($s) $s.Phases.Commit='NotStarted'}
            $script:world.Branches[(Read-QuietReleaseFlowState -Path $receipt).Branch]=& $script:sha '6'
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: release branch moved before its commit'
        }

        It 'reconciles a Push that <Label>' -ForEach @(
            @{Label='reached the remote';When='After';Pushes=1;Snapshot='Push:CCCNNNN';State='Unknown'}
            @{Label='never left';When='Before';Pushes=2;Snapshot='Push:CCNNNNN';State='Unknown'}
            @{Label='reached the remote while a hard stop left it Pending';When='After';Pushes=1;Snapshot='Push:CCCNNNN';State='Pending'}
        ) {
            $script:world.Fail['push']=@{When=$When;Error='connection reset'}
            $failure=& $fail @{Merge=$true}
            $failure.Exception.Message|Should -BeExactly 'connection reset'
            $receipt=$failure.Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.Push|Should -BeExactly 'Unknown'
            $phase=$State
            & $edit $receipt {param($r) $r.Phases.Push=$phase}
            $script:world.Snapshots.Clear()
            (& $resume $receipt @{Merge=$true}).Completed|Should -BeTrue
            $script:world.Snapshots[0]|Should -BeExactly $Snapshot
            (& $count 'push *')|Should -Be $Pushes
        }

        It 'refuses a remote branch at another commit' {
            $script:world.Fail['push']=@{When='After';Error='connection reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.RemoteBranches[(Read-QuietReleaseFlowState -Path $receipt).Branch]=& $script:sha '6'
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Push'
        }

        It 'reconciles a pull request that <Label>' -ForEach @(
            @{Label='was opened';When='After';Creates=1;Snapshot='PullRequest:CCCCNNN'}
            @{Label='was never opened';When='Before';Creates=2;Snapshot='PullRequest:CCCNNNN'}
        ) {
            $script:world.Fail['gh create']=@{When=$When;Error='gh timeout'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.PullRequest|Should -BeExactly 'Unknown'
            $script:world.Snapshots.Clear()
            $resumed=& $resume $receipt @{Merge=$true}
            $script:world.Snapshots[0]|Should -BeExactly $Snapshot
            $resumed.Completed|Should -BeTrue
            $resumed.PullRequest.Number|Should -Be 12
            $resumed.PullRequest.Url|Should -BeExactly $url
            (& $count 'gh pr create *')|Should -Be $Creates
        }

        It 'refuses several pull requests for the branch' {
            $script:world.Fail['gh create']=@{When='After';Error='gh timeout'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.Pulls=@($script:world.Pulls)+@($script:world.Pulls)
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: PullRequest'
        }

        It 'observes GitHub again after a merge whose answer was lost' {
            $script:world.Fail['gh merge']=@{When='After';Error='gh timeout'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.Merge|Should -BeExactly 'Unknown'
            $resumed=& $resume $receipt @{Merge=$true}
            $resumed.Completed|Should -BeTrue
            (& $count 'gh pr merge *')|Should -Be 1
            $script:world.Snapshots|Should -Contain 'Merge:CCCCNNN'
        }

        It 'reconciles tags that <Label>' -ForEach @(
            @{Label='reached the remote';When='After';Creations=1;Snapshot='Tag:CCCCCCN'}
            @{Label='were never created';When='Before';Creations=2;Snapshot='Tag:CCCCCNN'}
        ) {
            $script:world.Fail['tags']=@{When=$When;Error='tag push reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            (Read-QuietReleaseFlowState -Path $receipt).Phases.Tag|Should -BeExactly 'Unknown'
            if($When -ceq 'After'){$script:world.LocalTags=@()}
            $script:world.Snapshots.Clear()
            $resumed=& $resume $receipt
            $script:world.Snapshots[0]|Should -BeExactly $Snapshot
            $resumed.Completed|Should -BeTrue
            $resumed.Tags|Should -Be @($script:tag)
            Should -Invoke Invoke-QuietModuleRelease -ModuleName ReleaseFlow -Exactly $Creations -ParameterFilter {$NoCommit}
        }

        It 'refuses remote tags on another commit' {
            $script:world.Fail['tags']=@{When='After';Error='tag push reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            $script:world.RemoteTags[$script:tag]=& $script:sha '6'
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Tag'
        }

        It 'refuses only some of the planned remote tags' {
            $script:world.Fail['tags']=@{When='After';Error='tag push reset'}
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            & $edit $receipt {param($s) $s.Releases=@($s.Releases)+@(@{Module='Quietly.Git';Component='Git';Version='1.2.3';Tag='Quietly.Git/v1.2.3'})}
            {& $resume $receipt}|Should -Throw -ExpectedMessage 'ReleaseResumeStateConflict: Tag'
        }

        It 'restores the branch when only the restore is pending' {
            $script:world.Check='FAILURE'
            $receipt=(& $fail @{Merge=$true}).Exception.Data['ReleaseFlowReceipt']
            & $edit $receipt {param($s) foreach($name in 'Merge','Tag'){$s.Phases[$name]='Confirmed'};$s.Phases.Restore='Unknown';$s.Tags=@($script:tag);$s.MergeCommit=$merge}
            $script:world.Current=(Read-QuietReleaseFlowState -Path $receipt).Branch
            $script:world.Snapshots.Clear()
            $resumed=& $resume $receipt
            $resumed.Completed|Should -BeTrue
            $script:world.Current|Should -BeExactly 'feature/work'
            $script:world.Snapshots[0]|Should -BeExactly 'Merge:CCCCCCN'
        }
    }
}

Describe 'Stop-QuietReleaseFlowRun' {
    BeforeEach {
        $receipt=[IO.Path]::Combine($TestDrive,'s-'+[guid]::NewGuid().ToString('N'),'release-flow.json')
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($receipt))
        $script:stopState=[ordered]@{SchemaVersion=1;Receipt=$receipt;Branch='release/core-1.2.3';Phase='Push';Phases=[ordered]@{};UpdatedUtc=$null
            Failure=$null;Interrupted=$false;OriginalBranch='feature/work';OriginalRevision=('1'*40)}
        $names=@(Get-QuietReleaseFlowPhaseNames)
        foreach($name in $names){$stopState.Phases[$name]='Confirmed'}
        $stopState.Phases[$names[-1]]='Pending'
        $script:stopNames=$names
        $script:stopGit=@{Current='release/core-1.2.3';Dirty=$false;SwitchError=$null;Calls=[Collections.Generic.List[string]]::new()}
        $script:stopMessages=[Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName ReleaseFlow {$script:stopMessages.Add([string]$Object)}
        $script:stopCommand={
            param([string[]]$Arguments)
            $text=$Arguments -join ' ';$script:stopGit.Calls.Add($text)
            switch -CaseSensitive ($Arguments[0]){
                'status'{[pscustomobject]@{HasOutput=$script:stopGit.Dirty;Value=$(if($script:stopGit.Dirty){' M file'}else{''})}}
                'rev-parse'{[pscustomobject]@{HasOutput=$true;Value=$script:stopGit.Current}}
                'switch'{if($script:stopGit.SwitchError){throw $script:stopGit.SwitchError};$script:stopGit.Current=$Arguments[-1];[pscustomobject]@{HasOutput=$false;Value=''}}
            }
        }
        $script:invokeStop={param([bool]$Active=$false) & $script:releaseFlowModule {param($State,$Names,$Active,$Git) Stop-QuietReleaseFlowRun -State $State -PhaseNames $Names -GitEffectActive $Active -GitCommand $Git} $stopState $stopNames $Active $stopCommand}
    }

    It 'marks an operator stop as interrupted, pending phases as unknown, and restores a clean checkout' {
        & $invokeStop
        $saved=Read-QuietReleaseFlowState -Path $stopState.Receipt
        $saved.Interrupted|Should -BeTrue
        $saved.Phases[$stopNames[-1]]|Should -BeExactly 'Unknown'
        $saved.Phases[$stopNames[0]]|Should -BeExactly 'Confirmed'
        $stopGit.Calls[-1]|Should -BeExactly 'switch feature/work'
        $stopMessages[-1]|Should -BeExactly ("Release flow interrupted during phase Push; original branch restored=True. Resume with: ./scripts/Invoke-QuietRelease.ps1 -Resume '"+$stopState.Receipt+"'")
    }

    It 'reports a recorded failure without marking the run interrupted' {
        $stopState.Failure='CheckFailed'
        & $invokeStop $true
        (Read-QuietReleaseFlowState -Path $stopState.Receipt).Interrupted|Should -BeFalse
        $stopGit.Calls[-1]|Should -BeExactly 'switch feature/work'
        $stopMessages[-1]|Should -BeLike 'Release flow stopped: CheckFailed during phase Push; original branch restored=True.*'
    }

    It 'leaves the checkout alone during an operator stop while a Git effect runs' {
        & $invokeStop $true
        $stopGit.Calls.Count|Should -Be 0
        $stopMessages[-1]|Should -BeLike '*original branch restored=False.*'
    }

    It 'leaves a dirty checkout where it stopped' {
        $stopGit.Dirty=$true
        & $invokeStop
        $stopGit.Calls|Should -Not -Contain 'switch feature/work'
        $stopMessages[-1]|Should -BeLike '*original branch restored=False.*'
    }

    It 'does not switch when the original branch is already current' {
        $stopGit.Current='feature/work'
        & $invokeStop
        @($stopGit.Calls|Where-Object {$_ -like 'switch*'}).Count|Should -Be 0
        $stopMessages[-1]|Should -BeLike '*original branch restored=True.*'
    }

    It 'switches back from the original branch name in another case' {
        $stopGit.Current='FEATURE/WORK'
        & $invokeStop
        $stopGit.Calls[-1]|Should -BeExactly 'switch feature/work'
    }

    It 'restores an original branch named head by its name' {
        $stopState.OriginalBranch='head'
        & $invokeStop
        $stopGit.Calls[-1]|Should -BeExactly 'switch head'
    }

    It 'restores a detached original checkout by revision' {
        $stopState.OriginalBranch='HEAD'
        & $invokeStop
        $stopGit.Calls[-1]|Should -BeExactly ('switch --detach '+('1'*40))
    }

    It 'reports the restore error' {
        $stopGit.SwitchError='switch refused'
        & $invokeStop
        $stopMessages[-1]|Should -BeLike '*original branch restored=False (switch refused). Resume with: *'
    }

    It 'skips the restore without an original branch' {
        $stopState.OriginalBranch=$null
        & $invokeStop
        $stopGit.Calls.Count|Should -Be 0
    }
}
