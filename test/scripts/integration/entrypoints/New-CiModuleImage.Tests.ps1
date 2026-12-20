#requires -Version 7.7
# New-CiModuleImage on a copied script whose image library, Core image entry point and native adapter are stubs. The
# Core entry point consumes the ephemeral registry credential; the module overlay built after it must still receive it.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $source=Get-QuietTestScriptsRoot
    $root=Get-QuietTestWorkspaceRoot
    # Every stub appends one line to FIXTURE_LOG: who ran, with which runtime, and whether it saw the credential.
    $common=@'
function Resolve-QuietVirtEngine { param($ContainerRuntime,$WorkspaceRoot) $ContainerRuntime }
function Write-QuietFixtureLog { param([string]$Line) [IO.File]::AppendAllText($env:FIXTURE_LOG,$Line+"`n") }
function Invoke-WorkspaceNative {
    param($FilePath,$Arguments,$WorkingDirectory,$TimeoutSeconds,$LogPath)
    if($Arguments[0] -cne 'tag'){throw 'UnexpectedFixtureNativeOperation'}
    Write-QuietFixtureLog ('native|'+$FilePath+'|'+($Arguments -join ' '))
}
'@
    $images=@'
function Get-QuietCiImagePlan { param($WorkspaceRoot,$RuntimeIdentifier) @{Rid=$RuntimeIdentifier;Platform='debian';Architecture='x64';Fingerprint=('a'*64)} }
function Get-QuietCiModuleImagePlan {
    param($WorkspaceRoot,$RuntimeIdentifier,$Module,$ContainerfileFragment,$ModuleArguments,$ModuleInputPaths,$ParentPlan)
    @{Arguments=@{};ParentReference=('localhost/quietcli2-ci-core-debian-x64:'+('a'*64))}
}
function Invoke-QuietCiImageBuild {
    param($Plan,$ContextDirectory,$WorkspaceRoot,$ArtifactPrefix,[switch]$RegistryCache,[switch]$PublishCache,[switch]$CacheOnly,$ContainerRuntime)
    Write-QuietFixtureLog ('build|'+$(if($CacheOnly){'cache-only'}else{'overlay'})+'|'+$ContainerRuntime+'|'+($env:QUIETCLI_REGISTRY_TOKEN -ceq 'synthetic-ephemeral-credential')+'|'+$Plan.Arguments.CORE_IMAGE)
    if($CacheOnly){return}
    [pscustomobject]@{Image=('sha256:'+('2'*64))}
}
'@
    $coreImage=@'
param($RuntimeIdentifier,$WorkspaceRoot,[switch]$RegistryCache,$ContainerRuntime)
Write-QuietFixtureLog ('core|'+$ContainerRuntime+'|'+($env:QUIETCLI_REGISTRY_TOKEN -ceq 'synthetic-ephemeral-credential'))
$env:QUIETCLI_REGISTRY_TOKEN=$null
[pscustomobject]@{Image=('sha256:'+('1'*64))}
'@
    $newCase={
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $lib=[IO.Path]::Combine($case,'lib')
        $null=[IO.Directory]::CreateDirectory($lib)
        Copy-Item -LiteralPath ([IO.Path]::Combine($source,'New-CiModuleImage.ps1')) -Destination $case
        foreach($name in 'WorkspaceLayout.psm1','TextLines.psm1'){Copy-Item -LiteralPath ([IO.Path]::Combine($source,'lib',$name)) -Destination $lib}
        foreach($entry in @{'lib/Common.psm1'=$common;'lib/CiImages.psm1'=$images;'New-CiImage.ps1'=$coreImage}.GetEnumerator()){
            [IO.File]::WriteAllText([IO.Path]::Combine($case,$entry.Key),$entry.Value,[Text.UTF8Encoding]::new($false))
        }
        [pscustomobject]@{Entry=[IO.Path]::Combine($case,'New-CiModuleImage.ps1');Log=[IO.Path]::Combine($case,'calls.log')}
    }
    $invoke={
        param($Case,[string[]]$Extra)
        $arguments=@('-WorkspaceRoot',$root,'-RuntimeIdentifier','linux-x64','-Module','Git','-ContainerRuntime','docker')+$Extra
        $result=Invoke-QuietTestScript -ScriptPath $Case.Entry -ArgumentList $arguments -Environment @{NO_COLOR='1';FIXTURE_LOG=$Case.Log;QUIETCLI_REGISTRY_TOKEN='synthetic-ephemeral-credential'} -TimeoutSeconds 120
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        @([IO.File]::ReadAllLines($Case.Log))
    }
}

Describe 'New-CiModuleImage.ps1' {
    It 'looks up the cache, builds Core, then hands the overlay the credential Core consumed' {
        $case=& $newCase
        $tag='localhost/quietcli2-ci-core-debian-x64:'+('a'*64)
        $calls=& $invoke $case @('-RegistryCache')
        $calls|Should -Be @(
            'build|cache-only|docker|True|'
            'core|docker|True'
            ('native|docker|tag sha256:'+('1'*64)+' '+$tag)
            ('build|overlay|docker|True|'+$tag))
    }

    It 'restores the credential after a local Core build without the registry cache' {
        $case=& $newCase
        $calls=& $invoke $case @()
        $calls[0]|Should -BeExactly 'core|docker|True'
        $calls[-1]|Should -BeLike 'build|overlay|docker|True|*'
        $calls.Count|Should -Be 3
    }

    It 'previews the build with WhatIf without running anything' {
        $case=& $newCase
        $result=Invoke-QuietTestScript -ScriptPath $case.Entry -ArgumentList @('-WorkspaceRoot',$root,'-RuntimeIdentifier','linux-x64','-Module','Git','-ContainerRuntime','docker','-WhatIf') -Environment @{NO_COLOR='1';FIXTURE_LOG=$case.Log} -TimeoutSeconds 120
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::Exists($case.Log)|Should -BeFalse
    }
}
