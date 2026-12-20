#requires -Version 7.7
# The reviewed recipes and locks of this checkout plan one native CI image per Linux RID, and the plan's cache
# identity follows every recipe change. Mutations apply to a copy of the inputs under TestDrive.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CiImages
    $script:root=Get-QuietTestWorkspaceRoot
    function Copy-ImageInputs{
        $copy=[IO.Path]::Combine($TestDrive,'ci-image-'+[guid]::NewGuid().ToString('N'))
        $files=@('global.json','build/ci-images.lock.json','build/core-ci-packages.linux-x64.lock','build/core-ci-packages.linux-arm64.lock','build/core-ci-packages.linux-musl-x64.lock','build/core-ci-packages.linux-musl-arm64.lock','scripts/lib/CiImages.psm1','scripts/New-CiImage.ps1','src/Core/src/Quietly/ci/Get-CiImageArguments.ps1')
        $files+=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:root,'.github','containers')) -File -Force|ForEach-Object {'.github/containers/'+$_.Name})
        foreach($file in $files){
            $destination=[IO.Path]::Combine($copy,$file)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            Copy-Item -LiteralPath ([IO.Path]::Combine($script:root,$file)) -Destination $destination
        }
        $copy
    }
}

Describe 'Get-QuietCiImagePlan on the reviewed recipes' {
    It 'plans <Rid> as a native <Platform> <Architecture> image with its own SDK archive' -ForEach @(
        @{Rid='linux-x64';Platform='debian';Architecture='x64'}
        @{Rid='linux-arm64';Platform='debian';Architecture='arm64'}
        @{Rid='linux-musl-x64';Platform='alpine';Architecture='x64'}
        @{Rid='linux-musl-arm64';Platform='alpine';Architecture='arm64'}
    ) {
        $plan=Get-QuietCiImagePlan $script:root $Rid
        $plan.Platform|Should -BeExactly $Platform
        $plan.Architecture|Should -BeExactly $Architecture
        $plan.Arguments.SDK_URL.EndsWith('-'+$Rid+'.tar.gz')|Should -BeTrue
        $plan.Fingerprint|Should -Match '\A[a-f0-9]{64}\z'
    }

    It 'changes the cache identity when a recipe changes' {
        $copy=Copy-ImageInputs
        $before=Get-QuietCiImagePlan $copy linux-arm64
        [IO.File]::AppendAllText([IO.Path]::Combine($copy,'.github','containers','fetch-ci-tools.sh'),"`n# synthetic recipe change`n",[Text.UTF8Encoding]::new($false))
        (Get-QuietCiImagePlan $copy linux-arm64).Fingerprint|Should -Not -BeExactly $before.Fingerprint
    }

    It 'refuses an SDK archive whose locked digest is not a SHA-512' {
        $copy=Copy-ImageInputs
        $lockPath=[IO.Path]::Combine($copy,'build','ci-images.lock.json')
        $lock=Get-Content -LiteralPath $lockPath -Encoding utf8 -Raw|ConvertFrom-Json
        ($lock.Platforms|Where-Object Rid -CEQ linux-arm64).SDK_SHA512='invalid'
        [IO.File]::WriteAllText($lockPath,($lock|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        {Get-QuietCiImagePlan $copy linux-arm64}|Should -Throw -ExpectedMessage 'CiImageDigestInvalid'
    }
}

# The real Core declaration and suite planner run in a child pwsh: they import the checkout's own libraries, which
# must not replace the copies this test process doubles.
Describe 'Suite image plans of this checkout' {
    BeforeAll {
        $probe=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'suite-plans.ps1')) @'
param([string]$WorkspaceRoot,[string]$ScriptsRoot,[string]$OutputPath)
$ErrorActionPreference='Stop'
$result=foreach($rid in 'linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64'){
    $declaration=& ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/ci/Get-CiImageArguments.ps1')) -WorkspaceRoot $WorkspaceRoot -RuntimeIdentifier $rid
    $packages=@(@($declaration.Containerfile.Stages|Where-Object Name -CEQ ci)[0].Packages.Split(' '))
    foreach($suite in 'Core','Git','All'){
        $plan=& ([IO.Path]::Combine($ScriptsRoot,'New-CiSuiteImage.ps1')) -WorkspaceRoot $WorkspaceRoot -Suite $suite -RuntimeIdentifier $rid -PlanOnly
        $default=[regex]::Match([string]$plan.ContainerfileText,'(?m)^ARG CORE_IMAGE=(\S+)$')
        [pscustomobject]@{Rid=$rid;Suite=$suite;Tar=@($packages|Where-Object {$_ -match '^tar='}).Count;Zstd=@($packages|Where-Object {$_ -match '^zstd='}).Count
            UsesCoreImage=([string]$plan.ContainerfileText).Contains('${CORE_IMAGE}');Fingerprint=[string]$plan.Fingerprint;Default=$(if($default.Success){$default.Groups[1].Value}else{''})
            Parent=[string]$plan.ParentReference;CoreFingerprint=[string]$plan.Core.Fingerprint;CoreArchitecture=[string]$plan.Core.Architecture}
    }
}
[IO.File]::WriteAllText($OutputPath,($result|ConvertTo-Json -Depth 3 -Compress),[Text.UTF8Encoding]::new($false))
'@
        $output=[IO.Path]::Combine($TestDrive,'suite-plans.json')
        $run=Invoke-QuietTestScript -ScriptPath $probe -ArgumentList @('-WorkspaceRoot',$script:root,'-ScriptsRoot',(Get-QuietTestScriptsRoot),'-OutputPath',$output)
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $plans=@([IO.File]::ReadAllText($output)|ConvertFrom-Json)
    }

    It 'installs the cache archive tools tar and zstd exactly once in the Core image of every RID' {
        $plans.Count|Should -Be 12
        foreach($plan in $plans){
            $plan.Tar|Should -Be 1 -Because $plan.Rid
            $plan.Zstd|Should -Be 1 -Because $plan.Rid
        }
    }

    It 'builds the Core image of every RID without a parent image' {
        foreach($plan in @($plans|Where-Object Suite -CEQ Core)){
            $plan.UsesCoreImage|Should -BeFalse -Because $plan.Rid
            $plan.Fingerprint|Should -Match '\A[a-f0-9]{64}\z'
        }
    }

    It 'defaults the parent of every overlay to the exact Core image of its RID' {
        foreach($plan in @($plans|Where-Object Suite -CNE Core)){
            $plan.Default|Should -BeExactly $plan.Parent -Because "$($plan.Suite) on $($plan.Rid)"
            $plan.Parent|Should -Match '\Alocalhost/quietcli2-ci-core-(?:debian|alpine)-(?:x64|arm64):[a-f0-9]{64}\z'
            $plan.Parent.EndsWith(':'+$plan.CoreFingerprint)|Should -BeTrue
            $plan.Parent.Contains('-'+$plan.CoreArchitecture+':')|Should -BeTrue
        }
    }
}

Describe 'Layered module image plans of this checkout' {
    BeforeAll {
        $script:fragment=[pscustomobject]@{Platform='debian';Objective='Synthetic independent layer';Stages=@([pscustomobject]@{Name='ci';Run=@('true')})}
        $script:base=Get-QuietCiImagePlan $script:root linux-x64
        $script:first=Get-QuietCiModuleImagePlan $script:root linux-x64 First $script:fragment @{} @('build/companions.yaml') -ParentPlan $script:base
    }

    It 'gives an overlay a new identity when its parent layer changes' {
        $second=Get-QuietCiModuleImagePlan $script:root linux-x64 Second $script:fragment @{} @('build/companions.yaml') -ParentPlan $script:first
        $changed=$script:first.PSObject.Copy();$changed.Fingerprint='f'*64
        $next=Get-QuietCiModuleImagePlan $script:root linux-x64 Second $script:fragment @{} @('build/companions.yaml') -ParentPlan $changed
        $next.Fingerprint|Should -Not -BeExactly $second.Fingerprint
    }
}
