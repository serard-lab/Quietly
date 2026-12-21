#requires -Version 7.7
Set-StrictMode -Version Latest
# Initialize-Workspace.ps1 in a fresh pwsh on copies of a repository whose projects are complete: it verifies the
# monorepo, restores Core's pinned resources on request (none are pinned here, so nothing is downloaded), refuses a
# checkout without Git metadata or with a nested repository, and does nothing under -WhatIf.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:template=New-QuietCommitWorkspaceTemplate -Root $TestDrive
    $script:newCase={Copy-QuietTestDirectory $script:template ([IO.Path]::Combine($TestDrive,'case-'+[guid]::NewGuid().ToString('N').Substring(0,8)))}
    $script:driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'initialize-driver.ps1')) @'
param([string]$Entry,[string]$Arguments,[string]$OutputPath)
$splat=$Arguments|ConvertFrom-Json -AsHashtable
try{$out=@{Results=@(& $Entry @splat)}}catch{$out=@{Error=$_.Exception.Message}}
[IO.File]::WriteAllText($OutputPath,(ConvertTo-Json -InputObject $out -Depth 4),[Text.UTF8Encoding]::new($false))

'@
    $script:initialize={param([hashtable]$Arguments)
        $output=[IO.Path]::Combine($TestDrive,'initialize-'+[guid]::NewGuid().ToString('N')+'.json')
        $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Initialize-Workspace.ps1')
        $run=Invoke-QuietTestScript -ScriptPath $script:driver -ArgumentList @('-Entry',$entry,'-Arguments',(ConvertTo-Json -InputObject $Arguments -Compress),'-OutputPath',$output) -TimeoutSeconds 300
        $run.TimedOut|Should -BeFalse
        if(![IO.File]::Exists($output)){throw ('InitializeDriverWroteNothing: '+$run.Error)}
        [IO.File]::ReadAllText($output)|ConvertFrom-Json
    }
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Initialize-Workspace.ps1' {
    It 'verifies the monorepo and counts its projects without restoring' {
        $result=& $script:initialize @{WorkspaceRoot=(& $script:newCase)}
        $result.Error|Should -BeNullOrEmpty
        @($result.Results).Count|Should -Be 1
        $result.Results[0].Layout|Should -BeExactly 'Monorepo'
        $result.Results[0].Repositories|Should -Be 1
        $result.Results[0].Projects|Should -Be 2
        $result.Results[0].Verified|Should -BeTrue
        $result.Results[0].Restored|Should -BeFalse
    }

    It 'restores and verifies Core resources with -Restore, without touching the sources' {
        $fixture=& $script:newCase
        $result=& $script:initialize @{WorkspaceRoot=$fixture;Restore=$true}
        $result.Error|Should -BeNullOrEmpty
        $result.Results[-1].Verified|Should -BeTrue
        $result.Results[-1].Restored|Should -BeTrue
        Get-QuietFixtureGit $fixture @('status','--porcelain')|Should -BeNullOrEmpty
    }

    It 'refuses a checkout without Git metadata' {
        $fixture=& $script:newCase
        [IO.Directory]::Move([IO.Path]::Combine($fixture,'.git'),[IO.Path]::Combine($fixture,'.git-moved'))
        (& $script:initialize @{WorkspaceRoot=$fixture}).Error|Should -BeExactly 'MonorepoGitMetadataMissing'
    }

    It 'refuses a project that is a nested repository' {
        $fixture=& $script:newCase
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($fixture,'Quietly','.git'))
        (& $script:initialize @{WorkspaceRoot=$fixture}).Error|Should -BeExactly 'NestedRepositoryUnsupported: Quietly'
    }

    It 'returns nothing and checks nothing under WhatIf' {
        $fixture=& $script:newCase
        [IO.Directory]::Move([IO.Path]::Combine($fixture,'.git'),[IO.Path]::Combine($fixture,'.git-moved'))
        $result=& $script:initialize @{WorkspaceRoot=$fixture;WhatIf=$true}
        $result.Error|Should -BeNullOrEmpty
        @($result.Results)|Should -BeNullOrEmpty
    }
}
