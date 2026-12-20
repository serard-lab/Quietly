#requires -Version 7.7
#ScriptsImpact: RequiresBuild
# The release entry points load the built Core and Git modules of this checkout by themselves. In a fresh pwsh, under
# -WhatIf, Git's handler must be registered afterwards, silently, and the repository must stay unchanged. The fixture
# holds no release metadata, so a refused plan is expected: only the bootstrap is asserted here. ReleaseTags.Tests.ps1
# covers the release decisions against real repositories.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:repository=[IO.Path]::Combine($TestDrive,'repository')
    [void][IO.Directory]::CreateDirectory($script:repository)
    $null=New-QuietTestFile ([IO.Path]::Combine($script:repository,'README.md')) "Release bootstrap fixture.`n"
    foreach($arguments in @(
        @('init','--quiet','--initial-branch=main'),
        @('config','user.name','QuietCli fixture'),
        @('config','user.email','fixture@example.invalid'),
        @('config','commit.gpgsign','false'),
        @('add','-A'),
        @('commit','--quiet','--no-verify','-m','fixture baseline')
    )){$null=Get-QuietFixtureGit $script:repository $arguments}
    $script:head=Get-QuietFixtureGit $script:repository @('rev-parse','HEAD')|Select-Object -First 1
    $script:driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'release-driver.ps1')) @'
param([string]$Entry,[string]$Repository)
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
try{$null=& $Entry -WorkspaceRoot $Repository -Module Core -Version 0.3.0 -NextPreview -WhatIf}catch{'BootstrapPlanRefused: '+$_.Exception.Message}
if(@(Get-QuietHandler|Where-Object Id -ceq 'Quietly.Git').Count){'FreshGitHandlerRegistered'}

'@
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Release entry points in a fresh process' {
    It '<Entry> registers the Git handler silently under WhatIf and changes nothing' -ForEach @(
        @{Entry='New-QuietPreviewTag.ps1'}
        @{Entry='Invoke-QuietRelease.ps1'}
    ) {
        $run=Invoke-QuietTestScript -ScriptPath $script:driver -ArgumentList @('-Entry',[IO.Path]::Combine((Get-QuietTestScriptsRoot),$Entry),'-Repository',$script:repository) -TimeoutSeconds 300
        $run.TimedOut|Should -BeFalse
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $run.Output|Should -Match '(?m)^FreshGitHandlerRegistered\r?$' -Because ($run.Output+$run.Error)
        ($run.Output+$run.Error)|Should -Not -Match 'Register-QuietHandler'
        Get-QuietFixtureGit $script:repository @('rev-parse','HEAD')|Should -BeExactly $script:head
        Get-QuietFixtureGit $script:repository @('status','--porcelain')|Should -BeNullOrEmpty
    }
}
