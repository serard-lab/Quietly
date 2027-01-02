#requires -Version 7.7
Set-StrictMode -Version Latest
# Commit-Workspace.ps1 in a fresh pwsh against copies of one real Git repository that passes every commit check:
# it stages and commits once, previews without effects, commits only the prepared index with -NoAll, checks what is
# staged, and warns about script and doc drift without blocking. The unit tests cover the same decisions with
# doubles. The file sniffer needs the built product: CommitFileSniffer.Tests.ps1 covers it, so it is off here.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'SourceIdentity'
    $null=Import-QuietTestLibrary -Name 'WorkspaceLayout'
    $script:template=New-QuietCommitWorkspaceTemplate -Root $TestDrive
    $script:utf8=[Text.UTF8Encoding]::new($false)
    $script:newCase={
        $path=Copy-QuietTestDirectory $script:template ([IO.Path]::Combine($TestDrive,'case-'+[guid]::NewGuid().ToString('N').Substring(0,8)))
        $path
    }
    $script:commit={param([string]$Fixture,[hashtable]$Arguments=@{})
        Invoke-QuietCommitWorkspaceChild -Fixture $Fixture -Arguments (@{NoCommitFileSnifferWarning=$true}+$Arguments) -Directory $TestDrive
    }
    $script:head={param([string]$Fixture) Get-QuietFixtureGit $Fixture @('rev-parse','HEAD')|Select-Object -First 1}
    $script:write={param([string]$Fixture,[string]$Relative,[string]$Text)
        [IO.File]::WriteAllText([IO.Path]::Combine($Fixture,$Relative),$Text,$script:utf8)
    }
    $script:indexHash={param([string]$Fixture) (Get-FileHash -LiteralPath ([IO.Path]::Combine($Fixture,'.git','index'))).Hash}
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Commit-Workspace.ps1 on a real repository' {
    It 'stages the whole working tree and commits it once, without a remote or an internal source lock' {
        $fixture=& $script:newCase
        $before=& $script:head $fixture
        $initial=Get-QuietWorkspaceIdentity $fixture
        $initial.Repository.Dirty|Should -BeFalse
        $initial.Repository.Revision|Should -BeExactly $before
        $initial.Repository.Tree|Should -BeExactly (Get-QuietFixtureGit $fixture @('rev-parse','HEAD^{tree}')|Select-Object -First 1)
        & $script:write $fixture 'tracked.txt' 'v1'
        $pending=Get-QuietWorkspaceIdentity $fixture
        $pending.Repository.Dirty|Should -BeTrue
        $pending.Repository.Revision|Should -BeExactly $initial.Repository.Revision
        $pending.Repository.Tree|Should -BeExactly $initial.Repository.Tree
        $pending.Repository.SourceSHA256|Should -Not -Be $initial.Repository.SourceSHA256 -Because 'uncommitted content changes the source identity'

        $run=& $script:commit $fixture @{Message='Add tracked file'}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text

        $after=& $script:head $fixture
        $after|Should -Not -Be $before
        Get-QuietFixtureGit $fixture @('rev-list','--count','HEAD')|Should -Be '2'
        Get-QuietFixtureGit $fixture @('status','--porcelain')|Should -BeNullOrEmpty
        Get-QuietFixtureGit $fixture @('remote')|Should -BeNullOrEmpty
        [IO.File]::Exists([IO.Path]::Combine($fixture,'repositories.lock.json'))|Should -BeFalse
        $committed=Get-QuietWorkspaceIdentity $fixture
        $committed.Repository.Dirty|Should -BeFalse
        $committed.Repository.Revision|Should -BeExactly $after
        $committed.Repository.Tree|Should -Not -Be $initial.Repository.Tree
        $committed.Repository.SourceSHA256|Should -BeExactly $pending.Repository.SourceSHA256 -Because 'committing changes the revision, not the content'
    }

    It 'previews under WhatIf without staging, committing or writing a lock' {
        $fixture=& $script:newCase
        $before=& $script:head $fixture
        & $script:write $fixture 'tracked.txt' 'v1'
        $run=& $script:commit $fixture @{Message='Preview';WhatIf=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        & $script:head $fixture|Should -BeExactly $before
        [IO.File]::Exists([IO.Path]::Combine($fixture,'repositories.lock.json'))|Should -BeFalse
        Get-QuietFixtureGit $fixture @('status','--porcelain')|Should -Contain '?? tracked.txt'
    }

    It 'reports the checks that a preview holds back as Preview, and as Success only those that ran' {
        $fixture=& $script:newCase
        & $script:write $fixture 'tracked.txt' 'v1'
        $run=& $script:commit $fixture @{Message='Preview';WhatIf=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $states=@($run.Results|Where-Object {$_.PSObject.Properties['Check'] -and $_.PSObject.Properties['State']}|ForEach-Object {$_.Check+'='+$_.State})
        # ScriptAnalyzer, ScriptsInventory and AgentInstructions return before any read under -WhatIf: they checked nothing.
        ($states -join ' ')|Should -BeExactly 'WorkspaceSolutions=Success CompanionWorkflows=Success ScriptLayout=Success PowerShellSources=Success PowerShellStrictness=Success TestCaseMetadata=Success ScriptsReadme=Success GitHubWorkflowDocs=Success ScriptShouldProcess=Success ScriptAnalyzer=Preview ScriptsInventory=Preview Resources=Success ScriptContracts=Success AgentInstructions=Preview DevWorkflowDocs=Success DocsCredits=Success Credits=Success'
    }

    It 'previews a commit that pwsh -File starts, with exit 0, the held back checks as Preview and no effect' {
        # The launch of an operator: the entry point then runs in the global scope, which every library reads.
        $fixture=& $script:newCase
        $before=& $script:head $fixture
        & $script:write $fixture 'tracked.txt' 'v1'
        $run=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine((Get-QuietTestScriptsRoot),'Commit-Workspace.ps1')) -ArgumentList @('-WorkspaceRoot',$fixture,'-Message','Preview','-NoCommitFileSnifferWarning','-WhatIf')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        foreach($check in 'ScriptAnalyzer','ScriptsInventory','AgentInstructions'){
            $run.Output|Should -Match ('Summary: '+$check+' = Preview in \d+(\.\d)? s')
            $run.Output|Should -Not -Match ($check+' = Success')
        }
        & $script:head $fixture|Should -BeExactly $before
        Get-QuietFixtureGit $fixture @('diff','--cached','--name-only')|Should -BeNullOrEmpty
        Get-QuietFixtureGit $fixture @('status','--porcelain')|Should -Contain '?? tracked.txt'
    }

    It 'commits only the prepared index of <Name> with -NoAll, and previews it without effects' -ForEach @(
        @{Name='selected.txt'}
        @{Name='selected file.txt'}
        @{Name='selected-é.txt'}
    ) {
        $fixture=& $script:newCase
        & $script:write $fixture $Name "selected content`n"
        $null=Get-QuietFixtureGit $fixture @('add','--',$Name)
        $before=& $script:head $fixture
        $lock=[IO.Path]::Combine($fixture,'Quietly','resources','dependencies.lock.json')
        $lockHash=(Get-FileHash -LiteralPath $lock).Hash
        & $script:write $fixture $Name "unstaged content`n"
        & $script:write $fixture 'scripts/Unselected.ps1' "# Unfinished, not selected or documented.`n"
        $indexHash=& $script:indexHash $fixture

        $preview=& $script:commit $fixture @{Message='Preview selected index';NoAll=$true;WhatIf=$true}
        $preview.Error|Should -BeNullOrEmpty -Because $preview.Text
        & $script:head $fixture|Should -BeExactly $before
        & $script:indexHash $fixture|Should -BeExactly $indexHash

        $run=& $script:commit $fixture @{Message='Commit selected index';NoAll=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        (Get-FileHash -LiteralPath $lock).Hash|Should -BeExactly $lockHash
        [IO.File]::Exists([IO.Path]::Combine($fixture,'repositories.lock.json'))|Should -BeFalse
        Get-QuietFixtureGit $fixture @('show',('HEAD:'+$Name))|Should -BeExactly 'selected content'
        Get-QuietFixtureGit $fixture @('ls-tree','--name-only','HEAD','scripts/Unselected.ps1')|Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($fixture,$Name))|Should -BeExactly "unstaged content`n"
        Get-QuietFixtureGit $fixture @('diff','--cached','--name-only')|Should -BeNullOrEmpty
        Get-QuietFixtureGit $fixture @('rev-list','--count','HEAD')|Should -Be '2'
    }

    It 'refuses an empty index with -NoAll' {
        $fixture=& $script:newCase
        $run=& $script:commit $fixture @{Message='Empty index';NoAll=$true}
        $run.Error|Should -BeExactly 'CommitWorkspaceNothingStaged'
    }

    It 'refuses a staged <Damage> that the working tree has already repaired, and keeps the index' -ForEach @(
        @{Damage='missing manifest';Expected='ProjectManifestMissing:*'}
        @{Damage='dependency cycle';Expected='WorkspaceProjectDependencyCycle'}
    ) {
        $fixture=& $script:newCase
        $relative='Quietly/Quietly.psd1'
        $manifest=[IO.Path]::Combine($fixture,$relative)
        $good=[IO.File]::ReadAllText($manifest)
        if($Damage -ceq 'missing manifest'){[IO.File]::Delete($manifest)}
        else{& $script:write $fixture $relative "@{ ModuleVersion='1.0.0';RequiredModules=@('Quietly') }`n"}
        $null=Get-QuietFixtureGit $fixture @('add','--',$relative)
        [IO.File]::WriteAllText($manifest,$good,$script:utf8)
        $before=& $script:head $fixture
        $indexHash=& $script:indexHash $fixture
        $run=& $script:commit $fixture @{Message='Reject staged project defect';NoAll=$true}
        $run.Error|Should -BeLike $Expected
        & $script:head $fixture|Should -BeExactly $before
        & $script:indexHash $fixture|Should -BeExactly $indexHash
    }

    It 'checks the staged documentation even when the working copy has fixed it' {
        $fixture=& $script:newCase
        $relative='docs/scripts/Get-Tracked.md'
        $good=[IO.File]::ReadAllText([IO.Path]::Combine($fixture,$relative))
        & $script:write $fixture $relative ([regex]::Replace($good,'(?s)<!-- credits:begin -->.*?<!-- credits:end -->',''))
        $null=Get-QuietFixtureGit $fixture @('add','--',$relative)
        & $script:write $fixture $relative $good
        $before=& $script:head $fixture
        $run=& $script:commit $fixture @{Message='Reject staged documentation gap';NoAll=$true}
        $run.Error|Should -Match 'Credits'
        & $script:head $fixture|Should -BeExactly $before
    }

    It 'refuses a staged function without help under WhatIf even when the working tree documented it, and keeps the index' {
        $fixture=& $script:newCase
        $relative='Quietly/Undocumented.ps1'
        $documented="function Get-Fixture {`n    <#`n    .SYNOPSIS`n    Reads an inert fixture.`n    #>`n    param()`n}`n"
        & $script:write $fixture $relative "function Get-Fixture {`n    param()`n}`n"
        $null=Get-QuietFixtureGit $fixture @('add','--all','--')
        $indexHash=& $script:indexHash $fixture
        & $script:write $fixture $relative $documented
        $run=& $script:commit $fixture @{Message='Reject undocumented staged function';NoAll=$true;WhatIf=$true;SkipCheck=@('ScriptLayout','TestCaseMetadata','ScriptsReadme','GitHubWorkflowDocs','ScriptShouldProcess','Resources','ScriptContracts','DocsCredits','Credits')}
        $run.Error|Should -BeLike 'Unreadable function help:*Get-Fixture*'
        & $script:indexHash $fixture|Should -BeExactly $indexHash
    }

    It 'refuses the staged <Kind> defect that the working tree repaired, and reports its explicit omission as skipped' -ForEach @(
        @{Kind='GitHubWorkflowDocs';Expected='WorkflowDocumentationStale*';Skip=@{NoGitHubWorkflowDocsCheck=$true}}
        @{Kind='ScriptShouldProcess';Expected='ScriptShouldProcessRequired*';Skip=@{NoScriptShouldProcessCheck=$true;NoScriptContractsCheck=$true}}
        @{Kind='Resources';Expected='ResourcesReadmeStale*';Skip=@{NoResourcesCheck=$true}}
        @{Kind='ScriptContracts';Expected='ScriptContractStale*';Skip=@{NoScriptContractsCheck=$true}}
    ) {
        $fixture=& $script:newCase
        $scripts=Get-QuietTestScriptsRoot
        switch($Kind){
            'GitHubWorkflowDocs'{
                $relative='.github/workflows/owned.yml'
                $good="on:`n  workflow_dispatch:`njobs:`n  owned:`n    runs-on: ubuntu-latest`n"
                $bad=$good+"# Unreviewed staged change`n"
                [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($fixture,'.github','workflows'))
                [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($fixture,'docs','ci','github'))
                & $script:write $fixture $relative $good
                $hash=(Get-FileHash -LiteralPath ([IO.Path]::Combine($fixture,$relative))).Hash
                & $script:write $fixture 'docs/ci/github/script-owned.md' (@('# Owned','',('<!-- workflow-source-sha256: '+$hash+' -->'),'','## Purpose','','Owned test.','','## Triggers','','Manual.','','<!-- workflow-generated:begin -->','<!-- workflow-generated:end -->','','## Scripts and effects','','None.','','## Validation and limits','','Fixture.','') -join "`n")
                $null=& ([IO.Path]::Combine($scripts,'Sync-GitHubWorkflowsReadme.ps1')) -WorkspaceRoot $fixture -Apply
            }
            'ScriptShouldProcess'{
                $relative='scripts/Test-Unsafe.ps1'
                $bad="[IO.File]::WriteAllText('forbidden','bad')"
                $good="[CmdletBinding(SupportsShouldProcess)]param(); if(`$PSCmdlet.ShouldProcess('owned','write')){[IO.File]::WriteAllText('owned','safe')}"
                & $script:write $fixture 'docs/scripts/Test-Unsafe.md' "# Owned unsafe fixture`n"
            }
            'Resources'{
                $relative='docs/resources/README.md'
                $good=[IO.File]::ReadAllText([IO.Path]::Combine($fixture,$relative))
                $marker=$good.LastIndexOf('<!-- credits:begin -->',[StringComparison]::Ordinal)
                $marker|Should -BeGreaterOrEqual 0
                $bad=$good.Insert($marker,"Stale owned fixture.`n`n")
            }
            'ScriptContracts'{
                $relative='scripts/Get-Tracked.ps1'
                $good=[IO.File]::ReadAllText([IO.Path]::Combine($fixture,$relative))
                $bad="#Objective: Unwanted script header.`n"+$good
            }
        }
        & $script:write $fixture $relative $bad
        if($Kind -ceq 'ScriptShouldProcess'){$null=& ([IO.Path]::Combine($scripts,'Sync-ScriptsReadme.ps1')) -ScriptsPath ([IO.Path]::Combine($fixture,'scripts')) -DocsPath ([IO.Path]::Combine($fixture,'docs','scripts')) -Apply}
        $null=& ([IO.Path]::Combine($scripts,'Sync-DocsCredits.ps1')) -DocsPath ([IO.Path]::Combine($fixture,'docs')) -RootPath $fixture -CreditsPath ([IO.Path]::Combine($fixture,'CREDITS.md')) -Apply
        $null=Get-QuietFixtureGit $fixture @('add','--all','--')
        & $script:write $fixture $relative $good
        $before=& $script:head $fixture
        $indexHash=& $script:indexHash $fixture

        $refused=& $script:commit $fixture @{Message='Reject staged contract';NoAll=$true;WhatIf=$true}
        $refused.Error|Should -BeLike $Expected
        $skipped=& $script:commit $fixture (@{Message='Explicitly skip the staged contract';NoAll=$true;WhatIf=$true}+$Skip)
        $skipped.Error|Should -BeNullOrEmpty -Because $skipped.Text
        @($skipped.Results|Where-Object {$_.PSObject.Properties['Check'] -and $_.Check -ceq $Kind -and $_.State -ceq 'Skipped'}).Count|Should -Be 1
        & $script:head $fixture|Should -BeExactly $before
        & $script:indexHash $fixture|Should -BeExactly $indexHash
    }

    It 'blocks a script without its doc, and commits it once both script documentation checks are skipped' {
        $fixture=& $script:newCase
        & $script:write $fixture 'scripts/Get-Undocumented.ps1' '# no matching doc'
        $before=& $script:head $fixture
        $blocked=& $script:commit $fixture @{Message='Should be rejected'}
        $blocked.Error|Should -Match '^ScriptsDocsMissing'
        & $script:head $fixture|Should -BeExactly $before
        $run=& $script:commit $fixture @{Message='Skip both script documentation checks';NoScriptsReadmeCheck=$true;NoScriptContractsCheck=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        & $script:head $fixture|Should -Not -Be $before
    }

    It 'commits a script without its doc under -NoSyncChecks' {
        $fixture=& $script:newCase
        & $script:write $fixture 'scripts/Get-Undocumented.ps1' '# no matching doc'
        $before=& $script:head $fixture
        $run=& $script:commit $fixture @{Message='Skip every sync check';NoSyncChecks=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        & $script:head $fixture|Should -Not -Be $before
    }

    It 'warns once about a script changed without its doc, and still commits' {
        $fixture=& $script:newCase
        [IO.File]::AppendAllText([IO.Path]::Combine($fixture,'scripts','Get-Tracked.ps1'),"# Fixture script, changed`n",$script:utf8)
        $before=& $script:head $fixture
        $run=& $script:commit $fixture @{Message='Drift check'}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Warnings|Where-Object {$_ -match '^ScriptDocDrift: scripts/Get-Tracked\.ps1'}).Count|Should -Be 1
        & $script:head $fixture|Should -Not -Be $before
    }

    It 'stays silent about drift under -NoScriptDocDriftWarning' {
        $fixture=& $script:newCase
        [IO.File]::AppendAllText([IO.Path]::Combine($fixture,'scripts','Get-Tracked.ps1'),"# Fixture script, changed`n",$script:utf8)
        $run=& $script:commit $fixture @{Message='Drift check silenced';NoScriptDocDriftWarning=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Warnings|Where-Object {$_ -match '^ScriptDocDrift:'})|Should -BeNullOrEmpty
    }

    It 'warns about the new undocumented script only, never about the untouched documented one' {
        $fixture=& $script:newCase
        & $script:write $fixture 'scripts/Get-Drift4711.ps1' '# undocumented and about to be committed'
        $run=& $script:commit $fixture @{Message='New undocumented script';NoScriptsReadmeCheck=$true;NoScriptContractsCheck=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Warnings|Where-Object {$_ -match 'scripts/Get-Drift4711\.ps1'}).Count|Should -Be 1
        @($run.Warnings|Where-Object {$_ -match 'scripts/Get-Tracked\.ps1'})|Should -BeNullOrEmpty
    }
}
