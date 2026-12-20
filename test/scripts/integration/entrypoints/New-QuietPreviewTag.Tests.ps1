#requires -Version 7.7
#ScriptsImpact: RequiresBuild
# The local tag modes of New-QuietPreviewTag.ps1 against a real repository, in a fresh pwsh that loads the built Core and
# Git modules: a timestamp tag and a -Release tag are annotated, point at HEAD, are never created twice, and leave the
# manifest unchanged. A dirty checkout or a nested root is refused. Unit tests cover the decisions with a Git double.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'New-QuietPreviewTag.ps1')
    $script:stamp='2026-11-08T14:30:00.1234567+01:00'
    $script:manifestText="@{RootModule='Quietly.psm1';ModuleVersion='3.4.5';PrivateData=@{PSData=@{Prerelease='preview'};QuietCli=@{Publishable=`$true}}}`n"
    $template=[IO.Path]::Combine($TestDrive,'template')
    $null=New-QuietTestFile ([IO.Path]::Combine($template,'Quietly','Quietly.psd1')) $script:manifestText
    $null=New-QuietTestFile ([IO.Path]::Combine($template,'Quietly','Quietly.psm1')) "throw 'TagExecutedModule'`n"
    foreach($arguments in @(
        @('init','--quiet','--initial-branch=main'),
        @('config','user.name','Preview tag fixture'),
        @('config','user.email','preview-tag@example.invalid'),
        @('config','commit.gpgsign','false'),
        @('config','tag.gpgsign','false'),
        @('add','-A'),
        @('commit','--quiet','--no-verify','-m','Owned fixture')
    )){$null=Get-QuietFixtureGit $template $arguments}
    $script:newCase={
        $directory=[IO.Path]::Combine($TestDrive,'r-'+[guid]::NewGuid().ToString('N'))
        $null=Copy-QuietTestDirectory -Source $template -Destination $directory
        [pscustomobject]@{Root=$directory;Head=(Get-QuietFixtureGit $directory @('rev-parse','HEAD')|Select-Object -First 1)}
    }
    $script:tag={
        param([string]$Root,[hashtable]$Arguments)
        Invoke-QuietTestEntryPoint -ScriptPath $script:entry -Arguments (@{WorkspaceRoot=$Root}+$Arguments) -Directory $TestDrive -TimeoutSeconds 300
    }
}

AfterAll {
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'New-QuietPreviewTag.ps1 timestamp tags' {
    It 'plans the UTC timestamp tag under WhatIf without creating it' {
        $case=& $script:newCase
        $run=& $script:tag $case.Root @{Timestamp=$script:stamp;WhatIf=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $run.Results[0].Tag|Should -BeExactly 'v3.4.5-preview20261108T1330001234567Z'
        $run.Results[0].Clean|Should -BeTrue
        $run.Results[0].Created|Should -BeFalse
        Get-QuietFixtureGit $case.Root @('tag','--list')|Should -BeNullOrEmpty
    }

    It 'creates an annotated tag on HEAD once, and refuses it the second time' {
        $case=& $script:newCase
        $run=& $script:tag $case.Root @{Timestamp=$script:stamp;Confirm=$false}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $run.Results[0].Created|Should -BeTrue
        $run.Results[0].Revision|Should -BeExactly $case.Head
        $run.Results[0].Version|Should -BeExactly '3.4.5'
        $tag=$run.Results[0].Tag
        Get-QuietFixtureGit $case.Root @('cat-file','-t',"refs/tags/$tag")|Should -BeExactly 'tag'
        Get-QuietFixtureGit $case.Root @('rev-parse',"$tag^{commit}")|Should -BeExactly $case.Head
        (& $script:tag $case.Root @{Timestamp=$script:stamp;Confirm=$false}).Error|Should -BeLike 'PreviewTagAlreadyExists:*'
        Get-QuietFixtureGit $case.Root @('tag','--list')|Should -BeExactly $tag
    }

    It 'refuses to tag a dirty checkout, and previews it as not clean' {
        $case=& $script:newCase
        $null=New-QuietTestFile ([IO.Path]::Combine($case.Root,'dirty.txt')) "uncommitted`n"
        (& $script:tag $case.Root @{Timestamp=$script:stamp;Confirm=$false}).Error|Should -BeLike 'PreviewTagDirtyCheckout:*'
        $preview=& $script:tag $case.Root @{Timestamp=$script:stamp;WhatIf=$true}
        $preview.Results[0].Clean|Should -BeFalse
        $preview.Results[0].Created|Should -BeFalse
        Get-QuietFixtureGit $case.Root @('tag','--list')|Should -BeNullOrEmpty
    }

    It 'refuses a checkout that is not the repository root' {
        $case=& $script:newCase
        (& $script:tag ([IO.Path]::Combine($case.Root,'Quietly')) @{WhatIf=$true}).Error|Should -BeExactly 'PreviewTagWorkspaceMustBeRepositoryRoot'
    }
}

Describe 'New-QuietPreviewTag.ps1 -Release' {
    It 'tags the complete manifest version under the module namespace, once, without editing the manifest' {
        $case=& $script:newCase
        $manifest=[IO.Path]::Combine($case.Root,'Quietly','Quietly.psd1')
        $preview=& $script:tag $case.Root @{Release=$true;WhatIf=$true}
        $preview.Error|Should -BeNullOrEmpty -Because $preview.Text
        $preview.Results[0].Tag|Should -BeExactly 'Quietly/v3.4.5-preview'
        $preview.Results[0].Version|Should -BeExactly '3.4.5-preview'
        $preview.Results[0].Created|Should -BeFalse
        $created=& $script:tag $case.Root @{Release=$true;Confirm=$false}
        $created.Error|Should -BeNullOrEmpty -Because $created.Text
        $created.Results[0].Created|Should -BeTrue
        Get-QuietFixtureGit $case.Root @('cat-file','-t','refs/tags/Quietly/v3.4.5-preview')|Should -BeExactly 'tag'
        Get-QuietFixtureGit $case.Root @('rev-parse','Quietly/v3.4.5-preview^{commit}')|Should -BeExactly $case.Head
        (& $script:tag $case.Root @{Release=$true;Confirm=$false}).Error|Should -BeLike 'PreviewTagAlreadyExists:*'
        [IO.File]::ReadAllText($manifest)|Should -BeExactly $script:manifestText
    }

    It 'refuses to tag a dirty checkout' {
        $case=& $script:newCase
        $null=New-QuietTestFile ([IO.Path]::Combine($case.Root,'dirty.txt')) "uncommitted`n"
        (& $script:tag $case.Root @{Release=$true;Confirm=$false}).Error|Should -BeLike 'PreviewTagDirtyCheckout:*'
        Get-QuietFixtureGit $case.Root @('tag','--list')|Should -BeNullOrEmpty
    }
}
