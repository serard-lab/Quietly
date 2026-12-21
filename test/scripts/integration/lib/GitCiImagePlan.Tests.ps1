#requires -Version 7.7
Set-StrictMode -Version Latest
# The Git module's CI image plan composes its own recipe with Core's verified fingerprint, and Core never reads
# anything the module owns. Mutations apply to a copy of the inputs under TestDrive.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CiImages
    $script:root=Get-QuietTestWorkspaceRoot
    $script:contract='src/Git/src/Quietly.Git/ci/Get-CiImageArguments.ps1'
    $script:recipe='src/Git/src/Quietly.Git/.github/containers/fetch-git-tools.sh'
    $script:newCopy={
        $copy=[IO.Path]::Combine($TestDrive,'git-ci-image-'+[guid]::NewGuid().ToString('N'))
        $files=@('global.json','build/ci-images.lock.json','build/core-ci-packages.linux-x64.lock','build-deps-powershell/tools-versions.debian.lock',
            'scripts/lib/CiImages.psm1','scripts/New-CiImage.ps1','src/Core/src/Quietly/ci/Get-CiImageArguments.ps1',
            'src/Git/src/Quietly.Git/metadata/locks/ci-image.lock.json','src/Git/src/Quietly.Git/metadata/locks/UpstreamSources.json',
            $script:contract,$script:recipe)
        $files+=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:root,'.github','containers')) -File -Force|ForEach-Object {'.github/containers/'+$_.Name})
        # The contract script imports its libraries from its own checkout.
        $files+=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:root,'scripts','lib')) -File -Filter *.psm1|ForEach-Object {'scripts/lib/'+$_.Name})
        foreach($file in $files|Select-Object -Unique){
            $destination=[IO.Path]::Combine($copy,$file)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            Copy-Item -LiteralPath ([IO.Path]::Combine($script:root,$file)) -Destination $destination
        }
        $copy
    }
    # Returns {Core, Inputs, Plan} for the Git module of a workspace, optionally with a replaced fragment.
    $script:planGit={param([string]$Root,$Fragment)
        $core=Get-QuietCiImagePlan $Root linux-x64
        $inputs=& ([IO.Path]::Combine($Root,$script:contract)) -WorkspaceRoot $Root -Platform $core.Platform
        $containerfile=if($Fragment){$Fragment}else{$inputs.Containerfile}
        $plan=Get-QuietCiModuleImagePlan $Root linux-x64 Git $containerfile $inputs.Arguments (@($inputs.InputPaths)+@($script:contract))
        [pscustomobject]@{Core=$core;Inputs=$inputs;Plan=$plan}
    }
    $script:append={param([string]$Root,[string]$Path)[IO.File]::AppendAllText([IO.Path]::Combine($Root,$Path),"`n# synthetic change`n",[Text.UTF8Encoding]::new($false))}
}

Describe 'Git module CI image plan' {
    It 'derives from its own files and from Core, never the reverse' {
        $git=& $script:planGit $script:root
        $git.Inputs.Arguments.GIT_URL|Should -BeLike 'https://codeload.github.com/git/git/*'
        @($git.Inputs.InputPaths)|Should -Not -Contain 'build/ci-images.lock.json' -Because 'a Core-owned path never enters the module inputs'
        $git.Plan.RegistryPath|Should -BeExactly 'frenchexdev2/quietcli2-ci-debian-x64-git'
        $git.Plan.Fingerprint|Should -Match '\A[a-f0-9]{64}\z'
        $git.Plan.ContainerfileText|Should -BeLike '*ARG CORE_IMAGE*'
        $git.Plan.ContainerfileText|Should -BeLike '*FROM ${CORE_IMAGE} AS tools*'
        $git.Plan.ContainerfileText|Should -Not -BeLike '*FROM docker.io*' -Because 'a module never names a floating base image'
    }

    It 'renews the module cache, and only it, when the module <Name> changes' -ForEach @(
        @{Name='recipe';Path='src/Git/src/Quietly.Git/.github/containers/fetch-git-tools.sh'}
        @{Name='contract script';Path='src/Git/src/Quietly.Git/ci/Get-CiImageArguments.ps1'}
    ) {
        $copy=& $script:newCopy
        $before=& $script:planGit $copy
        & $script:append $copy $Path
        $after=& $script:planGit $copy
        $after.Plan.Fingerprint|Should -Not -BeExactly $before.Plan.Fingerprint
        $after.Core.Fingerprint|Should -BeExactly $before.Core.Fingerprint -Because 'a module-owned change never reaches the Core fingerprint'
    }

    It 'renews the module cache when only the declared fragment changes' {
        $copy=& $script:newCopy
        $before=& $script:planGit $copy
        $fragment=$before.Inputs.Containerfile.PSObject.Copy()
        $fragment.Stages=@($fragment.Stages|ForEach-Object {$_.PSObject.Copy()})
        $fragment.Stages[0].Packages=$fragment.Stages[0].Packages+' jq'
        $after=& $script:planGit $copy $fragment
        $after.Plan.Fingerprint|Should -Not -BeExactly $before.Plan.Fingerprint
        $after.Plan.ContainerfileText|Should -BeLike '* jq*'
    }

    It 'renews the module cache when the Core recipe changes' {
        $copy=& $script:newCopy
        $before=& $script:planGit $copy
        & $script:append $copy '.github/containers/fetch-ci-tools.sh'
        $after=& $script:planGit $copy
        $after.Core.Fingerprint|Should -Not -BeExactly $before.Core.Fingerprint
        $after.Plan.Fingerprint|Should -Not -BeExactly $before.Plan.Fingerprint
    }
}
