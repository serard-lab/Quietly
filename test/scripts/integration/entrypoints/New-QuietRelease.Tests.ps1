#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# The governing release command in a child pwsh, started with -File as an operator does. Only previews and refusals run:
# the real flow needs GitHub, and lib/ReleaseFlow.Tests.ps1 runs it against an owned repository.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entryPoint=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'New-QuietRelease.ps1')
    $script:repository=[IO.Path]::Combine($TestDrive,'repository')
    $manifest="@{{RootModule='{0}.psm1';ModuleVersion='0.2.0';GUID='fb86bdbe-f964-461c-b144-a655e42df279';{1}PrivateData=@{{PSData=@{{Prerelease='preview1'}};Quietly=@{{Publishable=`$true}}}}}}`n"
    foreach($entry in @(@('Core','Quietly',''),@('Git','Quietly.Git',"RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'});"))){
        $directory=[IO.Path]::Combine($script:repository,'src',$entry[0],'src',$entry[1])
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,$entry[1]+'.psm1')) "throw 'ReleaseExecutedBusinessModule'`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,$entry[1]+'.psd1')) ($manifest -f $entry[1],$entry[2])
    }
    foreach($arguments in @(
        @('init','--quiet','--initial-branch=main'),
        @('config','user.name','Quietly fixture'),
        @('config','user.email','fixture@example.invalid'),
        @('config','commit.gpgsign','false'),
        @('config','core.autocrlf','false'),
        @('remote','add','origin','https://github.com/fixture/repo.git'),
        @('add','-A'),
        @('commit','--quiet','--no-verify','-m','fixture baseline')
    )){$null=Get-QuietFixtureGit $script:repository $arguments}
    $script:head=Get-QuietFixtureGit $script:repository @('rev-parse','HEAD')|Select-Object -First 1
    $script:run={param([string[]]$Arguments) Invoke-QuietTestScript -ScriptPath $script:entryPoint -ArgumentList (@('-WorkspaceRoot',$script:repository)+$Arguments) -TimeoutSeconds 300}
    $script:unchanged={
        Get-QuietFixtureGit $script:repository @('rev-parse','HEAD')|Should -BeExactly $script:head
        Get-QuietFixtureGit $script:repository @('status','--porcelain','--ignored')|Should -BeNullOrEmpty
        @(Get-QuietFixtureGit $script:repository @('for-each-ref','--format=%(refname)'))|Should -BeExactly @('refs/heads/main')
    }
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'New-QuietRelease.ps1' {
    It 'previews a bare preview below a declared minimum, with the minimum that it lowers' {
        $result=& $script:run @('-Tag','0.0.1','-Preview','','-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $text=$result.Output -replace '\r?\n',''
        $text|Should -Match ([regex]::Escape('Release Quietly 0.0.1-preview; Quietly.Git requires Quietly 0.0.1 (was 0.2.0) (provisional) through release/core-0.0.1-preview-'))
        $text|Should -Match ([regex]::Escape('into origin/develop on fixture/repo; merge=False; tags follow the merge'))
        & $script:unchanged
    }

    It 'previews the next number of a version that needs no lower minimum' {
        $result=& $script:run @('-Version','0.2.0','-Preview','next','-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        ($result.Output -replace '\r?\n','')|Should -Match ([regex]::Escape('Release Quietly 0.2.0-preview1 (provisional)'))
        $result.Output|Should -Not -Match 'was 0\.2\.0'
        & $script:unchanged
    }

    It 'fails with its code for an unusable preview' {
        $result=& $script:run @('-Version','0.2.0','-Preview','beta','-WhatIf')
        $result.ExitCode|Should -Not -Be 0
        $result.Error|Should -Match 'ReleasePreviewNumberInvalid'
        & $script:unchanged
    }
}
