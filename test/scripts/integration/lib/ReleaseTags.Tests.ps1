#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# Release commits and annotated tags against an owned repository and a private bare remote: the library in process,
# the New-QuietPreviewTag and Get-QuietReleasePlan entry points in a child pwsh. The unit tests cover the decisions
# with doubles; this file proves them against Git itself. Each case builds its own repository and replays the steps
# it starts from, as the runner may run the tests of one file apart.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'ReleaseTags'
    $null=Import-QuietTestLibrary -Name 'GalleryRelease'
    $scriptsRoot=Get-QuietTestScriptsRoot
    $script:operator=[IO.Path]::Combine($scriptsRoot,'New-QuietPreviewTag.ps1')
    $script:planScript=[IO.Path]::Combine($scriptsRoot,'Get-QuietReleasePlan.ps1')
    $script:run={
        param([string[]]$Arguments,[string]$Directory=$script:fixture)
        $output=@(& git -C $Directory @Arguments 2>$null)
        if($LASTEXITCODE){throw ('ReleaseFixtureGitFailed: '+($Arguments -join ' '))}
        $lines=[string[]]@($output|ForEach-Object {([string]$_).TrimEnd([char[]]"`r`n")}|Where-Object {$_.Trim()})
        [pscustomobject]@{Value=$(if($lines.Count){$lines[0]}else{''});HasOutput=[bool]$lines.Count;Lines=$lines}
    }
    # Four modules at 2.3.4-preview1, Vagrant not publishable, on the work branch fixture-release.
    $script:newFixture={
        $root=[IO.Path]::Combine($TestDrive,'release-tags-'+[guid]::NewGuid().ToString('N'))
        $script:fixture=[IO.Path]::Combine($root,'work')
        $script:remote=[IO.Path]::Combine($root,'remote.git')
        $template=[IO.Path]::Combine($root,'empty-template')
        foreach($directory in @($script:fixture,$script:remote,$template)){[void][IO.Directory]::CreateDirectory($directory)}
        $script:observed=@{Commits=0}
        $null=& $script:run @('init','--bare','--quiet',('--template='+$template)) $script:remote
        $null=& $script:run @('init','--quiet','--initial-branch=fixture-release',('--template='+$template))
        foreach($directory in @($script:fixture,$script:remote)){
            $null=& $script:run @('config','core.hooksPath',$template) $directory
            # The remote is deep under the temporary directory: the object names of a SHA-256 repository pass 260 characters.
            $null=& $script:run @('config','core.longpaths','true') $directory
        }
        foreach($setting in @(@('user.name','Release fixture'),@('user.email','release@example.invalid'),@('commit.gpgSign','false'),@('tag.gpgSign','false'),@('core.autocrlf','false'))){$null=& $script:run (@('config')+$setting)}
        $null=& $script:run @('remote','add','origin',$script:remote)
        [IO.File]::WriteAllText([IO.Path]::Combine($script:fixture,'.gitignore'),"artifacts/`n",[Text.UTF8Encoding]::new($false))
        foreach($component in @('Core','Git','Vagrant','DataOnly')){
            $name=if($component -ceq 'Core'){'Quietly'}else{"Quietly.$component"};$directory=[IO.Path]::Combine($script:fixture,$name)
            [void][IO.Directory]::CreateDirectory($directory)
            [IO.File]::WriteAllText([IO.Path]::Combine($directory,"$name.psm1"),"throw 'ReleaseExecutedBusinessModule'`n",[Text.UTF8Encoding]::new($false))
            $flag=if($component -ceq 'Vagrant'){'false'}else{'true'}
            [IO.File]::WriteAllText([IO.Path]::Combine($directory,"$name.psd1"),"@{RootModule='$name.psm1';ModuleVersion='2.3.4';GUID='fb86bdbe-f964-461c-b144-a655e42df279';PrivateData=@{PSData=@{Prerelease='preview1'};Quietly=@{Publishable=`$$flag}}}`n",[Text.UTF8Encoding]::new($false))
        }
        $null=& $script:run @('add','--','.')
        $null=& $script:run @('commit','--quiet','--no-verify','-m','Owned release fixture')
        $script:before=(& $script:run @('rev-parse','HEAD')).Value
    }
    $script:git={param($arguments) & $script:run $arguments}
    $script:commit={
        param($root,$message,$paths)
        $script:observed.Commits++
        $null=& $script:run (@('add','--')+$paths)
        $null=& $script:run @('commit','--quiet','--no-verify','-m',$message)
    }
    # Steps a case replays before its own: earlier previews on the remote only, the delivery branch at the fixture
    # commit, the next previews committed, their batch tagged locally, then the work branch merged into develop.
    $script:seedRemoteTags={
        foreach($tag in @('Quietly/v2.3.4-preview2','Quietly.Git/v2.3.4-preview5')){
            $null=& $script:run @('tag',$tag)
            $null=& $script:run @('push','--quiet','origin',('refs/tags/'+$tag))
            $null=& $script:run @('tag','--delete',$tag)
        }
    }
    $script:deliver={$null=& $script:run @('push','--quiet','origin',($script:before+':refs/heads/develop'))}
    $script:bumpNext={
        & $script:seedRemoteTags
        & $script:deliver
        $script:bump=Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core,Git -Version 2.3.4 -NextPreview -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false
    }
    $script:tagBatch={
        & $script:bumpNext
        $script:next=Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core,Git -Version 2.3.4 -NextPreview -NoCommit -NoPush -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false
    }
    $script:merge={$null=& $script:run @('push','--quiet','origin','HEAD:refs/heads/develop')}
    $script:pushTags={$null=& $script:run (@('push','--quiet','origin')+@($script:next.Created|ForEach-Object {'refs/tags/'+$_}))}
    # The checkout a tag workflow starts from: the tagged commit alone, fetched at depth 1 from the remote.
    $script:checkoutTag={
        param([string]$Tag)
        $root=[IO.Path]::GetDirectoryName($script:fixture)
        $directory=[IO.Path]::Combine($root,'checkout-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $null=& $script:run @('init','--quiet',('--template='+[IO.Path]::Combine($root,'empty-template'))) $directory
        # A fetch honours the depth for a remote named by its path too: only a clone copies such a remote whole.
        $null=& $script:run @('remote','add','origin',$script:remote) $directory
        $null=& $script:run @('fetch','--quiet','--no-tags','--depth=1','origin',('+refs/tags/'+$Tag+':refs/tags/'+$Tag)) $directory
        $null=& $script:run @('checkout','--quiet','--detach',('refs/tags/'+$Tag+'^{commit}')) $directory
        (& $script:run @('rev-parse','--is-shallow-repository') $directory).Value|Should -BeExactly 'true'
        $directory
    }
    # Runs one entry point in a child pwsh with named arguments and returns its result or its error message.
    $probe=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'probe.ps1')) @'
param([string]$Script,[string]$Arguments,[string]$OutputPath)
$ErrorActionPreference='Stop'
$bound=$Arguments|ConvertFrom-Json -AsHashtable
try{$out=@{Result=(& $Script @bound)}}catch{$out=@{Error=$_.Exception.Message}}
[IO.File]::WriteAllText($OutputPath,(ConvertTo-Json -InputObject $out -Depth 6),[Text.UTF8Encoding]::new($false))
'@
    $script:invoke={
        param([string]$Script,[hashtable]$Arguments)
        $output=[IO.Path]::Combine($TestDrive,'probe-'+[guid]::NewGuid().ToString('N')+'.json')
        $child=Invoke-QuietTestScript -ScriptPath $probe -ArgumentList @('-Script',$Script,'-Arguments',(ConvertTo-Json -InputObject $Arguments -Compress -Depth 4),'-OutputPath',$output) -TimeoutSeconds 300
        $child.TimedOut|Should -BeFalse
        if(![IO.File]::Exists($output)){throw ('ReleaseProbeWroteNothing: '+$child.Error)}
        [IO.File]::ReadAllText($output)|ConvertFrom-Json
    }
    $script:operate={param([hashtable]$Arguments) & $script:invoke $script:operator (@{WorkspaceRoot=$script:fixture}+$Arguments)}
    $script:assertUnchanged={
        (& $script:run @('rev-parse','HEAD')).Value|Should -BeExactly $script:before
        (& $script:run @('status','--porcelain')).HasOutput|Should -BeFalse
    }
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Module releases against a real repository' {
    BeforeEach {
        & $script:newFixture
    }

    It 'selects the publishable modules from the manifests' {
        @(Select-QuietGalleryReleaseTargets $script:fixture -Module All).Count|Should -Be 3
    }

    It 'refuses several modules through the operator, NoCommit <NoCommit>' -ForEach @(
        @{NoCommit=$false};@{NoCommit=$true}
    ) {
        foreach($selection in @(@('Core','Git'),@('All'),@('all'))){
            (& $script:operate @{Module=$selection;Version='2.3.4';NextPreview=$true;NoCommit=$NoCommit;NoPush=$true;Confirm=$false}).Error|Should -BeLike 'PreviewTagRequiresOneModule:*'
            (& $script:run @('tag','--list')).HasOutput|Should -BeFalse
            & $script:assertUnchanged
        }
    }

    It 'previews the next release under WhatIf without effects' {
        $preview=(& $script:operate @{Module='Git';Version='2.3.4';NextPreview=$true;WhatIf=$true}).Result
        @($preview.Created).Count|Should -Be 0
        $preview.Pushed|Should -BeFalse
        $preview.RemoteChecked|Should -BeFalse
        $preview.Receipt|Should -BeNullOrEmpty
        @($preview.Releases).Count|Should -Be 1
        & $script:assertUnchanged
    }

    It 'creates one local tag without commit or push, then refuses it again' {
        $local=(& $script:operate @{Module='Core';Version='2.3.4';Preview=1;NoCommit=$true;NoPush=$true;Confirm=$false}).Result
        @($local.Created).Count|Should -Be 1
        $local.Committed|Should -BeFalse
        $local.Pushed|Should -BeFalse
        $local.RemoteChecked|Should -BeTrue
        (& $script:operate @{Module='Core';Version='2.3.4-preview1';NoCommit=$true;NoPush=$true;Confirm=$false}).Error|Should -BeLike 'ReleaseTagAlreadyExists:*'
    }

    It 'refuses a version that the remote already tagged' {
        & $script:seedRemoteTags
        (& $script:operate @{Module='Core';Version='2.3.4-preview2';NoPush=$true;Confirm=$false}).Error|Should -BeLike 'ReleaseTagAlreadyExists:*'
        & $script:assertUnchanged
    }

    It 'never commits a release on the delivery branch' {
        & $script:deliver
        {Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core -Version 2.3.4 -Preview 7 -PreviewSpecified -DeliveryBranch fixture-release -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false}|Should -Throw -ExpectedMessage 'ReleaseCommitRequiresWorkBranch:*'
        $script:observed.Commits|Should -Be 0
        & $script:assertUnchanged
    }

    It 'commits the next preview of each module independently, without tag or branch push' {
        & $script:bumpNext
        $script:bump.Mode|Should -BeExactly 'Commit'
        $script:bump.Committed|Should -BeTrue
        @($script:bump.Created).Count|Should -Be 0
        $script:bump.Pushed|Should -BeFalse
        $script:bump.DeliveryChecked|Should -BeFalse
        $script:observed.Commits|Should -Be 1
        @($script:bump.Releases.Version)|Should -BeExactly @('2.3.4-preview3','2.3.4-preview6')
        (& $script:run @('tag','--list','*-preview3')).HasOutput|Should -BeFalse
        (& $script:run @('ls-remote','--heads','origin','refs/heads/fixture-release')).HasOutput|Should -BeFalse
    }

    It 'refuses to tag a revision the delivery branch does not carry' {
        & $script:bumpNext
        {Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core,Git -Version 2.3.4 -NextPreview -NoCommit -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false}|Should -Throw -ExpectedMessage 'ReleaseRevisionNotOnDeliveryBranch:*'
        (& $script:run @('tag','--list','*-preview3')).HasOutput|Should -BeFalse
        (& $script:run @('ls-remote','--tags','origin','*-preview3')).HasOutput|Should -BeFalse
    }

    It 'creates annotated batch tags whose annotation names one leader' {
        & $script:tagBatch
        $script:next.Mode|Should -BeExactly 'Tag'
        $script:next.Committed|Should -BeFalse
        @($script:next.Created).Count|Should -Be 2
        $script:next.Pushed|Should -BeFalse
        $script:next.Revision|Should -BeExactly $script:bump.Revision
        $script:observed.Commits|Should -Be 1
        foreach($tag in $script:next.Created){(& $script:run @('cat-file','-t',('refs/tags/'+$tag))).Value|Should -BeExactly 'tag'}
        $annotation=(& $script:run @('for-each-ref','--format=%(contents)',('refs/tags/'+$script:next.Created[0]))).Lines -join "`n"
        $leader=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $script:fixture -Tag $script:next.Created[0] -Revision $script:next.Revision -Annotation $annotation
        $follower=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $script:fixture -Tag $script:next.Created[1] -Revision $script:next.Revision -Annotation $annotation
        $leader.IsLeader|Should -BeTrue
        $follower.IsLeader|Should -BeFalse
        @($leader.Releases).Count|Should -Be 2
    }

    It 'refuses to push <Label>' -ForEach @(
        @{Label='part of a batch';Index=0;Expected='ReleaseTagBatchMismatch:*'}
        @{Label='a tag missing locally';Index=-1;Expected='ReleaseTagMissingLocally:*'}
    ) {
        & $script:tagBatch
        $tags=if($Index -ge 0){$script:next.Created[$Index]}else{'Quietly.Vagrant/v9.9.9'}
        (& $script:operate @{PushTag=$tags;WhatIf=$true}).Error|Should -BeLike $Expected
    }

    It 'previews the batch push under WhatIf and refuses it before the merge' {
        & $script:tagBatch
        $preview=(& $script:operate @{PushTag=@($script:next.Created);WhatIf=$true}).Result
        $preview.Pushed|Should -BeFalse
        $preview.DeliveryChecked|Should -BeFalse
        $preview.Revision|Should -BeExactly $script:next.Revision
        (& $script:operate @{PushTag=@($script:next.Created);Confirm=$false}).Error|Should -BeLike 'ReleaseRevisionNotOnDeliveryBranch:*'
        (& $script:run @('ls-remote','--tags','origin','*-preview3')).HasOutput|Should -BeFalse
    }

    It 'pushes the merged batch on its revision once, then refuses a second push' {
        & $script:tagBatch
        & $script:merge
        $pushed=(& $script:operate @{PushTag=@($script:next.Created);Confirm=$false}).Result
        $pushed.Pushed|Should -BeTrue
        $pushed.DeliveryChecked|Should -BeTrue
        $pushed.TagPushState|Should -BeExactly 'Confirmed'
        foreach($tag in $script:next.Created){((& $script:run @('ls-remote','origin',('refs/tags/'+$tag+'^{}'))).Value -split "`t")[0]|Should -BeExactly $script:next.Revision}
        (& $script:operate @{PushTag=@($script:next.Created);Confirm=$false}).Error|Should -BeLike 'ReleaseTagAlreadyExists:*'
    }

    It 'writes the leader outputs of the remote batch for the workflow' {
        & $script:tagBatch
        & $script:merge
        $null=& $script:run (@('push','--quiet','origin')+@($script:next.Created|ForEach-Object {'refs/tags/'+$_}))
        $outputs=[IO.Path]::Combine($TestDrive,'release-batch-outputs-'+[guid]::NewGuid().ToString('N')+'.txt')
        $leader=(& $script:invoke $script:planScript @{WorkspaceRoot=$script:fixture;Tag=$script:next.Created[0];Revision=$script:next.Revision;ReadBatch=$true;OutputPath=$outputs}).Result
        $other=(& $script:invoke $script:planScript @{WorkspaceRoot=$script:fixture;Tag=$script:next.Created[1];Revision=$script:next.Revision;ReadBatch=$true}).Result
        $leader.Batch.IsLeader|Should -BeTrue
        $other.Batch.IsLeader|Should -BeFalse
        $wire=[IO.File]::ReadAllText($outputs,[Text.Encoding]::UTF8)
        $wire|Should -Match '(?m)^is_leader=true\r?$'
        @([regex]::Match($wire,'(?m)^release_tags=(.+)$').Groups[1].Value|ConvertFrom-Json)|Should -BeExactly @($script:next.Created)
    }

    It 'refuses a batch whose member the remote tags on another revision' {
        & $script:tagBatch
        & $script:merge
        $null=& $script:run (@('push','--quiet','origin')+@($script:next.Created|ForEach-Object {'refs/tags/'+$_}))
        $null=& $script:run @('tag','--force',$script:next.Created[1],$script:before)
        $null=& $script:run @('push','--quiet','--force','origin',('refs/tags/'+$script:next.Created[1]))
        (& $script:invoke $script:planScript @{WorkspaceRoot=$script:fixture;Tag=$script:next.Created[0];Revision=$script:next.Revision;ReadBatch=$true}).Error|Should -BeLike 'ReleaseBatchRemoteTagMismatch:*'
    }

    It 'accepts the tag of a revision that develop contains, from a checkout of that commit alone' {
        & $script:tagBatch
        & $script:merge
        & $script:pushTags
        # develop moves on after the release commit: the tag names a commit of the branch, not its head.
        $null=& $script:run @('commit','--quiet','--no-verify','--allow-empty','-m','Later work')
        & $script:merge
        $checkout=& $script:checkoutTag $script:next.Created[0]
        $plan=(& $script:invoke $script:planScript @{WorkspaceRoot=$checkout;Tag=$script:next.Created[0];Revision=$script:next.Revision;ReadBatch=$true;DeliveryBranch='develop'}).Result
        $plan.Batch.IsLeader|Should -BeTrue
        @($plan.Batch.Tags)|Should -BeExactly @($script:next.Created)
    }

    It 'refuses the tag of a revision that <Label>, from a checkout of that commit alone' -ForEach @(
        @{Label='no pull request merged into develop';Diverge=$false}
        @{Label='develop left behind on another line';Diverge=$true}
    ) {
        & $script:tagBatch
        & $script:pushTags
        if($Diverge){
            # develop takes another commit from the fixture commit: the release commit is beside it, not before it.
            $null=& $script:run @('checkout','--quiet','--detach',$script:before)
            $null=& $script:run @('commit','--quiet','--no-verify','--allow-empty','-m','Other work')
            & $script:merge
        }
        $checkout=& $script:checkoutTag $script:next.Created[0]
        $outputs=[IO.Path]::Combine($TestDrive,'release-refused-outputs-'+[guid]::NewGuid().ToString('N')+'.txt')
        $refused=& $script:invoke $script:planScript @{WorkspaceRoot=$checkout;Tag=$script:next.Created[0];Revision=$script:next.Revision;ReadBatch=$true;DeliveryBranch='develop';OutputPath=$outputs}
        $refused.Error|Should -BeExactly ('ReleaseRevisionNotOnDeliveryBranch: '+$script:next.Revision+' is not contained in origin/develop; tag a commit that a pull request merged into develop.')
        [IO.File]::Exists($outputs)|Should -BeFalse
    }

    It 'refuses a tag when the remote has no such delivery branch' {
        & $script:tagBatch
        & $script:merge
        & $script:pushTags
        $checkout=& $script:checkoutTag $script:next.Created[0]
        (& $script:invoke $script:planScript @{WorkspaceRoot=$checkout;Tag=$script:next.Created[0];Revision=$script:next.Revision;ReadBatch=$true;DeliveryBranch='main'}).Error|Should -BeExactly 'ReleaseMetadataUnavailable'
    }

    It 'commits a chosen preview, then tags and pushes it without pushing the work branch' {
        & $script:deliver
        $bumped=Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core -Version 2.3.4 -Preview 4 -PreviewSpecified -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false
        $bumped.Mode|Should -BeExactly 'Commit'
        @($bumped.Created).Count|Should -Be 0
        $script:observed.Commits|Should -Be 1
        & $script:merge
        $published=Invoke-QuietModuleRelease -WorkspaceRoot $script:fixture -Module Core -Version 2.3.4-preview4 -NoCommit -GitCommand $script:git -CommitCommand $script:commit -Confirm:$false
        $published.Mode|Should -BeExactly 'Tag'
        $published.Pushed|Should -BeTrue
        $published.DeliveryChecked|Should -BeTrue
        $published.Revision|Should -BeExactly $bumped.Revision
        $script:observed.Commits|Should -Be 1
        (& $script:run @('ls-remote','--heads','origin','refs/heads/fixture-release')).HasOutput|Should -BeFalse
        ((& $script:run @('ls-remote','origin',('refs/tags/'+$published.Created[0]+'^{}'))).Value -split "`t")[0]|Should -BeExactly $published.Revision
    }

    It 'refuses <Label>' -ForEach @(
        @{Label='to tag a version that no commit carries';Arguments=@{Module='Git';Version='2.3.4-preview99';NoCommit=$true;NoPush=$true;Confirm=$false};Expected='ReleaseNoCommitRequiresCommittedVersions'}
        @{Label='a module that is not publishable';Arguments=@{Module='Vagrant';Version='2.3.4';NextPreview=$true;NoPush=$true;Confirm=$false};Expected='GalleryReleaseModuleNotPublishable:*'}
    ) {
        (& $script:operate $Arguments).Error|Should -BeLike $Expected
    }
}
