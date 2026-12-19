#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name GitHubCi
}

Describe 'Assert-GitHubCiImagePreparationContext' {
    It 'accepts the documented Event parameter for upstream develop dispatches' {
        {
            Assert-GitHubCiImagePreparationContext -ImagesOnly $true -Event 'workflow_dispatch' `
                -Ref 'refs/heads/develop' -Repository 'FrenchExDev2/QuietCli.PoSh'
        } | Should -Not -Throw
    }

    It 'rejects image-only preparation for <Label>' -ForEach @(
        @{ Label = 'another event'; Trigger = 'push'; Ref = 'refs/heads/develop'; Repository = 'FrenchExDev2/QuietCli.PoSh' }
        @{ Label = 'another branch'; Trigger = 'workflow_dispatch'; Ref = 'refs/heads/feature/example'; Repository = 'FrenchExDev2/QuietCli.PoSh' }
        @{ Label = 'another repository'; Trigger = 'workflow_dispatch'; Ref = 'refs/heads/develop'; Repository = 'serard-lab/QuietCli.PoSh' }
        @{ Label = 'an event in another case'; Trigger = 'Workflow_Dispatch'; Ref = 'refs/heads/develop'; Repository = 'FrenchExDev2/QuietCli.PoSh' }
        @{ Label = 'a branch in another case'; Trigger = 'workflow_dispatch'; Ref = 'refs/heads/Develop'; Repository = 'FrenchExDev2/QuietCli.PoSh' }
        @{ Label = 'a repository in another case'; Trigger = 'workflow_dispatch'; Ref = 'refs/heads/develop'; Repository = 'frenchexdev2/quietcli.posh' }
    ) {
        { Assert-GitHubCiImagePreparationContext -ImagesOnly $true -Event $Trigger -Ref $Ref -Repository $Repository } |
            Should -Throw -ExpectedMessage 'CiImagesOnlyRequiresUpstreamDevelopDispatch'
    }

    It 'accepts any context when the preparation is not image-only' {
        { Assert-GitHubCiImagePreparationContext -ImagesOnly $false -Event 'push' -Ref 'refs/heads/x' -Repository 'other/repository' } | Should -Not -Throw
    }
}

Describe 'Get-GitHubCiExecutionMatrix' {
    BeforeAll {
        $newImages={
            param([bool]$WithReferences=$true)
            foreach($rid in 'linux-musl-arm64','linux-x64','linux-musl-x64','linux-arm64'){
                [pscustomobject]@{
                    Rid=$rid
                    Platform=$(if($rid.Contains('-musl-')){'alpine'}else{'debian'})
                    Runner=$(if($rid.EndsWith('arm64')){'ubuntu-24.04-arm'}else{'ubuntu-26.04'})
                    Reference=$(if($WithReferences){'ghcr.io/frenchexdev2/quietcli2-ci-'+$rid+'@sha256:'+('a'*64)})
                }
            }
        }
    }

    It 'runs verified images natively except Alpine ARM64, in a fixed target order' {
        $matrix=Get-GitHubCiExecutionMatrix -Images @(& $newImages)
        @($matrix.Container.include|ForEach-Object {$_.rid})|Should -Be @('linux-x64','linux-arm64','linux-musl-x64')
        @($matrix.Container.include|ForEach-Object {$_.dotnet_root})|Should -Be @('/usr/share/dotnet','/usr/share/dotnet','/opt/pwsh-runtime')
        $matrix.Container.include[1].runner|Should -BeExactly 'ubuntu-24.04-arm'
        $matrix.Container.include[0].image|Should -BeExactly ('ghcr.io/frenchexdev2/quietcli2-ci-linux-x64@sha256:'+('a'*64))
        $matrix.Fallback.include|Should -HaveCount 1
        $matrix.Fallback.include[0].rid|Should -BeExactly 'linux-musl-arm64'
        $matrix.Fallback.include[0].reason|Should -BeExactly 'GitHub JavaScript actions do not support Alpine ARM64'
        $matrix.HasContainer|Should -BeTrue
        $matrix.HasFallback|Should -BeTrue
    }

    It 'falls back to local builds when no verified image exists' {
        $matrix=Get-GitHubCiExecutionMatrix -Images @(& $newImages $false)
        $matrix.HasContainer|Should -BeFalse
        @($matrix.Fallback.include|ForEach-Object {$_.reason}|Sort-Object -Unique)|Should -Be @('Verified image unavailable; build locally without publication')
        @($matrix.Fallback.include|ForEach-Object {$_.rid})|Should -Be @('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a missing target';Change={param($i) @($i|Select-Object -Skip 1)};Error='GitHubCiMatrixTargetsInvalid'}
        @{Label='a repeated target';Change={param($i) $i[1].Rid=$i[3].Rid;$i};Error='GitHubCiMatrixTargetsInvalid'}
        @{Label='an unsupported target';Change={param($i) $i[1].Rid='linux-x86';$i};Error='GitHubCiMatrixTargetMissing'}
        @{Label='a target in another case';Change={param($i) $i[1].Rid='Linux-x64';$i};Error='GitHubCiMatrixTargetMissing'}
        @{Label='a wrong platform';Change={param($i) $i[1].Platform='alpine';$i};Error='GitHubCiNativeRunnerMismatch'}
        @{Label='an emulated runner';Change={param($i) $i[3].Runner='ubuntu-26.04';$i};Error='GitHubCiNativeRunnerMismatch'}
        @{Label='a platform in another case';Change={param($i) $i[1].Platform='Debian';$i};Error='GitHubCiNativeRunnerMismatch'}
        @{Label='a runner in another case';Change={param($i) $i[1].Runner='Ubuntu-26.04';$i};Error='GitHubCiNativeRunnerMismatch'}
        @{Label='a mutable image tag';Change={param($i) $i[1].Reference='ghcr.io/frenchexdev2/quietcli2-ci-linux-x64:latest';$i};Error='GitHubCiMutableImageRejected'}
        @{Label='a foreign registry';Change={param($i) $i[1].Reference='docker.io/frenchexdev2/quietcli2-ci-x@sha256:'+('a'*64);$i};Error='GitHubCiMutableImageRejected'}
        @{Label='an uppercase digest';Change={param($i) $i[1].Reference='ghcr.io/frenchexdev2/quietcli2-ci-x@sha256:'+('A'*64);$i};Error='GitHubCiMutableImageRejected'}
        @{Label='a reference with a line break';Change={param($i) $i[1].Reference="ghcr.io/frenchexdev2/quietcli2-ci-x@sha256:$('a'*64)`nx";$i};Error='GitHubCiMutableImageRejected'}
    ) {
        $images=& $Change @(& $newImages)
        {Get-GitHubCiExecutionMatrix -Images $images}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Assert-GitHubCiLinuxResults' {
    It 'accepts <Selection>/<Container>/<Fallback> for container=<HasContainer> fallback=<HasFallback>' -ForEach @(
        @{Selection='success';Container='success';Fallback='success';HasContainer=$true;HasFallback=$true}
        @{Selection='success';Container='success';Fallback='skipped';HasContainer=$true;HasFallback=$false}
        @{Selection='success';Container='skipped';Fallback='success';HasContainer=$false;HasFallback=$true}
    ) {
        {Assert-GitHubCiLinuxResults -SelectionResult $Selection -ContainerResult $Container -FallbackResult $Fallback -HasContainer $HasContainer -HasFallback $HasFallback}|Should -Not -Throw
    }

    It 'rejects <Selection>/<Container>/<Fallback> for container=<HasContainer> fallback=<HasFallback>' -ForEach @(
        @{Selection='failure';Container='success';Fallback='success';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxSelectionFailed'}
        @{Selection='Success';Container='success';Fallback='success';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxSelectionFailed'}
        @{Selection='success';Container='skipped';Fallback='skipped';HasContainer=$false;HasFallback=$false;Error='GitHubCiLinuxSelectionFailed'}
        @{Selection='success';Container='skipped';Fallback='success';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxMatrixFailed'}
        @{Selection='success';Container='success';Fallback='cancelled';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxMatrixFailed'}
        @{Selection='success';Container='success';Fallback='success';HasContainer=$true;HasFallback=$false;Error='GitHubCiLinuxMatrixFailed'}
        @{Selection='success';Container='failure';Fallback='success';HasContainer=$false;HasFallback=$true;Error='GitHubCiLinuxMatrixFailed'}
        @{Selection='success';Container='Success';Fallback='success';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxMatrixFailed'}
        @{Selection='success';Container='success';Fallback='Success';HasContainer=$true;HasFallback=$true;Error='GitHubCiLinuxMatrixFailed'}
    ) {
        {Assert-GitHubCiLinuxResults -SelectionResult $Selection -ContainerResult $Container -FallbackResult $Fallback -HasContainer $HasContainer -HasFallback $HasFallback}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Get-GitHubCiWindowsMatrix' {
    BeforeEach {
        $lock=[pscustomobject]@{
            SchemaVersion=1;StableVersion='7.6.9'
            Preview=[pscustomobject]@{Available=$true;Version='7.7.0-preview.2'}
            Hosts=@(
                [pscustomobject]@{Channel='stable';Rid='win-x64';Version='7.6.9';SHA256=('A'*64);RuntimeMajor=10}
                [pscustomobject]@{Channel='stable';Rid='win-arm64';Version='7.6.9';SHA256=('B'*64);RuntimeMajor=10}
                [pscustomobject]@{Channel='preview';Rid='win-x64';Version='7.7.0-preview.2';SHA256=('C'*64);RuntimeMajor=11}
                [pscustomobject]@{Channel='preview';Rid='win-arm64';Version='7.7.0-preview.2';SHA256=('D'*64);RuntimeMajor=11}
            )
        }
    }

    It 'selects both stable hosting modes on native x64 and ARM64' {
        $matrix=Get-GitHubCiWindowsMatrix -HostLock $lock
        @($matrix.Matrix.include|ForEach-Object {$_.rid+'/'+$_.mode+'/'+$_.image})|Should -Be @('win-x64/Process/windows-2025','win-x64/InProcess/windows-2025','win-arm64/Process/windows-11-arm','win-arm64/InProcess/windows-11-arm')
        $matrix.WindowsTargets|Should -Be 4
        $matrix.ExpectedReports|Should -Be 8
        $matrix.PreviewRequested|Should -BeFalse
        @($matrix.Matrix.include|ForEach-Object {$_.host_version}|Sort-Object -Unique)|Should -Be @('7.6.9')
    }

    It 'gives each row the runtime of the host of its own target' {
        $lock.Hosts[1].RuntimeMajor=12
        $matrix=Get-GitHubCiWindowsMatrix -HostLock $lock
        (@($matrix.Matrix.include|ForEach-Object {$_.rid+'/'+$_.runtime_major}) -join ',')|Should -BeExactly 'win-x64/10,win-x64/10,win-arm64/12,win-arm64/12'
    }

    It 'adds only in-process preview rows when explicitly requested' {
        $matrix=Get-GitHubCiWindowsMatrix -HostLock $lock -IncludePreview $true
        $matrix.WindowsTargets|Should -Be 6
        $matrix.ExpectedReports|Should -Be 10
        $preview=@($matrix.Matrix.include|Where-Object {$_.channel -ceq 'preview'})
        @($preview|ForEach-Object {$_.rid+'/'+$_.mode+'/'+$_.runtime_major})|Should -Be @('win-x64/InProcess/11','win-arm64/InProcess/11')
    }

    It 'selects the same rows whatever the lock order, adding preview only on request' {
        $null=Invoke-QuietProperty -Name 'windows-matrix-order' -Seed (Get-QuietTestSeed) -Count 64 -Generator {param($random)
            [pscustomobject]@{Hosts=@($lock.Hosts|Sort-Object {$random.Next()});Include=($random.Next(2) -eq 1)}
        } -Property {param($case)
            $shuffled=$lock|ConvertTo-Json -Depth 5|ConvertFrom-Json
            $shuffled.Hosts=@($case.Hosts)
            $matrix=Get-GitHubCiWindowsMatrix -HostLock $shuffled -IncludePreview $case.Include
            $expected=@('win-x64:stable:Process','win-x64:stable:InProcess','win-arm64:stable:Process','win-arm64:stable:InProcess')
            if($case.Include){$expected+=@('win-x64:preview:InProcess','win-arm64:preview:InProcess')}
            $observed=@($matrix.Matrix.include|ForEach-Object {$_.rid+':'+$_.channel+':'+$_.mode})
            (($observed|Sort-Object) -join '|') -ceq (($expected|Sort-Object) -join '|') -and $matrix.WindowsTargets -eq $expected.Count -and $matrix.ExpectedReports -eq ($expected.Count+4)
        }
    }

    It 'ignores an unpublished preview that is not requested' {
        $lock.Preview.Available=$false
        (Get-GitHubCiWindowsMatrix -HostLock $lock).WindowsTargets|Should -Be 4
        {Get-GitHubCiWindowsMatrix -HostLock $lock -IncludePreview $true}|Should -Throw -ExpectedMessage 'PowerShellPreviewNotPublished: 7.7.0-preview.2'
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='another schema';Preview=$false;Change={param($l) $l.SchemaVersion=2};Error='PowerShellCiHostLockInvalid'}
        @{Label='a partial stable version';Preview=$false;Change={param($l) $l.StableVersion='7.6'};Error='PowerShellCiHostLockInvalid'}
        @{Label='a stable prerelease';Preview=$false;Change={param($l) $l.StableVersion='7.6.9-rc.1'};Error='PowerShellCiHostLockInvalid'}
        @{Label='a lowercase archive hash';Preview=$false;Change={param($l) $l.Hosts[0].SHA256='a'*64};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='a missing ARM64 host';Preview=$false;Change={param($l) $l.Hosts=@($l.Hosts|Where-Object {$_.Rid -cne 'win-arm64' -or $_.Channel -cne 'stable'})};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='a duplicate host';Preview=$false;Change={param($l) $l.Hosts=@($l.Hosts)+@($l.Hosts[0])};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='an old runtime';Preview=$false;Change={param($l) $l.Hosts[1].RuntimeMajor=9};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='a stable host of another version';Preview=$false;Change={param($l) $l.Hosts[1].Version='7.6.8'};Error='PowerShellCiStableVersionMismatch'}
        @{Label='a preview host of another version';Preview=$true;Change={param($l) $l.Hosts[2].Version='7.7.0-preview.1'};Error='PowerShellCiPreviewVersionInvalid'}
        @{Label='a beta preview';Preview=$true;Change={param($l) foreach($h in $l.Hosts[2..3]){$h.Version='7.7.0-beta.1'};$l.Preview.Version='7.7.0-beta.1'};Error='PowerShellCiPreviewVersionInvalid'}
        @{Label='a host channel in another case';Preview=$false;Change={param($l) $l.Hosts[0].Channel='Stable'};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='a host target in another case';Preview=$false;Change={param($l) $l.Hosts[0].Rid='Win-x64'};Error='PowerShellCiHostIdentityInvalid'}
        @{Label='a preview announced in another case';Preview=$true;Change={param($l) $l.Preview.Version='7.7.0-Preview.2'};Error='PowerShellCiPreviewVersionInvalid'}
        @{Label='a release candidate in upper case';Preview=$true;Change={param($l) foreach($h in $l.Hosts[2..3]){$h.Version='7.7.0-RC.1'};$l.Preview.Version='7.7.0-RC.1'};Error='PowerShellCiPreviewVersionInvalid'}
        @{Label='a preview older than stable';Preview=$true;Change={param($l) foreach($h in $l.Hosts[2..3]){$h.Version='7.6.9-rc.1'};$l.Preview.Version='7.6.9-rc.1'};Error='PowerShellCiPreviewVersionInvalid'}
    ) {
        & $Change $lock
        {Get-GitHubCiWindowsMatrix -HostLock $lock -IncludePreview $Preview}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Get-GitHubCiLinuxMatrix' {
    BeforeAll {
        $expected='{"include":[{"platform":"debian","rid":"linux-x64","runner":"ubuntu-26.04"},{"platform":"alpine","rid":"linux-musl-x64","runner":"ubuntu-26.04"},{"platform":"debian","rid":"linux-arm64","runner":"ubuntu-24.04-arm"},{"platform":"alpine","rid":"linux-musl-arm64","runner":"ubuntu-24.04-arm"}]}'
    }

    It 'names the four native targets with their platform and reviewed runner, in a fixed order' {
        Get-GitHubCiLinuxMatrix|ConvertTo-Json -Depth 4 -Compress|Should -BeExactly $expected
    }

    It 'returns a matrix of its own on every call' {
        $first=Get-GitHubCiLinuxMatrix
        $first.include[0].runner='changed'
        $first.include=@()
        Get-GitHubCiLinuxMatrix|ConvertTo-Json -Depth 4 -Compress|Should -BeExactly $expected
    }

    It 'gives the execution matrix the platform and the runner of each target' {
        $images=@((Get-GitHubCiLinuxMatrix).include|ForEach-Object {[pscustomobject]@{Rid=$_.rid;Platform=$_.platform;Runner=$_.runner;Reference=$null}})
        $matrix=Get-GitHubCiExecutionMatrix -Images $images
        (@($matrix.Fallback.include|ForEach-Object {$_.platform+'/'+$_.rid+'@'+$_.runner}|Sort-Object -CaseSensitive) -join ',')|Should -BeExactly 'alpine/linux-musl-arm64@ubuntu-24.04-arm,alpine/linux-musl-x64@ubuntu-26.04,debian/linux-arm64@ubuntu-24.04-arm,debian/linux-x64@ubuntu-26.04'
        foreach($index in 0..3){
            $changed=@($images|ForEach-Object {[pscustomobject]@{Rid=$_.Rid;Platform=$_.Platform;Runner=$_.Runner;Reference=$null}})
            $changed[$index].Runner='ubuntu-26.04-other'
            {Get-GitHubCiExecutionMatrix -Images $changed}|Should -Throw -ExpectedMessage 'GitHubCiNativeRunnerMismatch'
        }
    }
}
