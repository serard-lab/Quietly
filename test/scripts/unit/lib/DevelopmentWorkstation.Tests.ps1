#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:workstation=Import-QuietTestLibrary -Name 'DevelopmentWorkstation'
    $script:hash64='a'*64
    $script:hash128='b'*128
    $script:windows=Get-DevelopmentHost -OperatingSystem Windows -Architecture x64
    $script:debian=Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText "ID=debian`nVERSION_ID=`"12`"`n"
    $script:alpine=Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText "ID=alpine`nVERSION_ID=3.23.2`n"
    $script:wrkflw={
        param([string]$Version='0.7.0')
        $triples=[ordered]@{'win-x64'='x86_64-pc-windows-msvc.zip';'linux-x64'='x86_64-unknown-linux-gnu.tar.gz';'linux-arm64'='aarch64-unknown-linux-gnu.tar.gz';'linux-musl-x64'='x86_64-unknown-linux-musl.tar.gz'}
        [pscustomobject]@{
            Version=$Version
            Source="https://api.github.com/repos/bahdotsh/wrkflw/releases/tags/v$Version"
            Artifacts=@($triples.GetEnumerator()|ForEach-Object {[pscustomobject]@{Rid=$_.Key;Url="https://github.com/bahdotsh/wrkflw/releases/download/v$Version/wrkflw-$($_.Value)";SHA256=$script:hash64}})
        }
    }
}

Describe 'Get-DevelopmentHost' {
    It 'describes a Windows host with winget and a desktop editor' {
        $script:windows.Id|Should -BeExactly 'windows'
        $script:windows.Rid|Should -BeExactly 'win-x64'
        $script:windows.Manager|Should -BeExactly 'winget'
        $script:windows.EditorMode|Should -BeExactly 'Desktop'
        (Get-DevelopmentHost -OperatingSystem Windows -Architecture arm64).Rid|Should -BeExactly 'win-arm64'
    }

    It 'maps <Text> to <Rid>, <Manager> and <Editor>' -ForEach @(
        @{Text="ID=debian`nVERSION_ID=`"12`"";Arch='x64';Rid='linux-x64';Manager='apt-get';Editor='Desktop';Version='12'}
        @{Text="ID=debian`r`nVERSION_ID=13.1`r`n";Arch='arm64';Rid='linux-arm64';Manager='apt-get';Editor='Desktop';Version='13.1'}
        @{Text="NAME=`"Ubuntu`"`nID=ubuntu`nVERSION_ID='24.04'";Arch='x64';Rid='linux-x64';Manager='apt-get';Editor='Desktop';Version='24.04'}
        @{Text="ID=ubuntu`nVERSION_ID=26.04";Arch='arm64';Rid='linux-arm64';Manager='apt-get';Editor='Desktop';Version='26.04'}
        @{Text="ID=fedora`nVERSION_ID=43";Arch='x64';Rid='linux-x64';Manager='dnf';Editor='Desktop';Version='43'}
        @{Text="ID=fedora`nVERSION_ID=44";Arch='x64';Rid='linux-x64';Manager='dnf';Editor='Desktop';Version='44'}
        @{Text="ID=alpine`nVERSION_ID=3.24.0";Arch='arm64';Rid='linux-musl-arm64';Manager='apk';Editor='Remote';Version='3.24.0'}
    ) {
        $target=Get-DevelopmentHost -OperatingSystem Linux -Architecture $Arch -OsReleaseText $Text
        $target.Rid|Should -BeExactly $Rid
        $target.Manager|Should -BeExactly $Manager
        $target.EditorMode|Should -BeExactly $Editor
        $target.Version|Should -BeExactly $Version
    }

    It 'rejects <Error> for <Text>' -ForEach @(
        @{Text="ID=debian`nVERSION_ID=11";Error='WorkstationDistributionUnsupported: debian 11'}
        @{Text="ID=ubuntu`nVERSION_ID=22.04";Error='WorkstationDistributionUnsupported: ubuntu 22.04'}
        @{Text="ID=fedora`nVERSION_ID=42";Error='WorkstationDistributionUnsupported: fedora 42'}
        @{Text="ID=alpine`nVERSION_ID=3.22";Error='WorkstationDistributionUnsupported: alpine 3.22'}
        @{Text="ID=arch`nVERSION_ID=1";Error='WorkstationDistributionUnsupported: arch 1'}
        @{Text="ID=debian`nID=ubuntu`nVERSION_ID=12";Error='WorkstationOsReleaseDuplicateKey'}
        @{Text="ID=Debian`nVERSION_ID=12";Error='WorkstationOsReleaseInvalidValue'}
        @{Text="ID=`"debian;rm -rf /`"`nVERSION_ID=12";Error='WorkstationOsReleaseInvalidValue'}
        @{Text="ID=debian";Error='WorkstationOsReleaseMissingIdentity'}
        @{Text="";Error='WorkstationOsReleaseMissingIdentity'}
        @{Text="ID=debian`nVERSION_ID=12`0";Error='WorkstationOsReleaseInvalid'}
    ) {
        {Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText $Text}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts an os-release text of 16 KiB and rejects one more character' {
        $text="ID=debian`nVERSION_ID=12`n#".PadRight(16384,'x')
        (Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText $text).Id|Should -BeExactly 'debian'
        {Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText ($text+'x')}|Should -Throw -ExpectedMessage 'WorkstationOsReleaseInvalid'
    }

    It 'rejects an unsupported architecture or operating system' {
        {Get-DevelopmentHost -OperatingSystem Windows -Architecture x86}|Should -Throw -ExpectedMessage 'WorkstationArchitectureUnsupported: x86'
        {Get-DevelopmentHost -OperatingSystem MacOS -Architecture arm64}|Should -Throw -ExpectedMessage 'WorkstationOperatingSystemUnsupported: MacOS'
    }

    It 'rejects <Name>, which differs from a supported name by its case only' -ForEach @(
        @{Name='the architecture X64';Arguments=@{OperatingSystem='Windows';Architecture='X64'};Error='WorkstationArchitectureUnsupported: X64'}
        @{Name='the system windows';Arguments=@{OperatingSystem='windows';Architecture='x64'};Error='WorkstationOperatingSystemUnsupported: windows'}
        @{Name='the system linux';Arguments=@{OperatingSystem='linux';Architecture='x64';OsReleaseText="ID=debian`nVERSION_ID=12"};Error='WorkstationOperatingSystemUnsupported: linux'}
    ) {
        {Get-DevelopmentHost @Arguments}|Should -Throw -ExpectedMessage $Error
    }

    It 'detects a Windows host when no fixture is given' {
        # Faked off Windows, so that every platform runs the Windows branch of the detection.
        (Invoke-QuietTestAsPlatform -Module $workstation -Platform Windows -ScriptBlock {(Get-DevelopmentHost).Id})|Should -BeExactly 'windows'
    }

    It 'detects the actual Linux host as an explicit Linux request does' -Skip:(!$IsLinux) {
        # The distribution may be unsupported (an Alpine container): both calls then fail with the same message.
        $detect={param([hashtable]$Arguments) try{(Get-DevelopmentHost @Arguments).Id}catch{$_.Exception.Message}}
        & $detect @{}|Should -BeExactly (& $detect @{OperatingSystem='Linux';Architecture=(& (Get-Module DevelopmentWorkstation) {Get-DevelopmentNativeArchitecture})})
    }
}

Describe 'Test-DevelopmentWindowsTarget' {
    It 'returns <Expected> for the identifier <Id>' -ForEach @(@{Id='windows';Expected=$true},@{Id='Windows';Expected=$false},@{Id='debian';Expected=$false}) {
        & $script:workstation {param($Target) Test-DevelopmentWindowsTarget $Target} ([pscustomobject]@{Id=$Id})|Should -BeExactly $Expected
    }
}

Describe 'Get-DevelopmentPackages' {
    It 'needs no system package on Windows' {
        @(Get-DevelopmentPackages $script:windows System)|Should -HaveCount 0
        @(Get-DevelopmentPackages $script:windows Containers)|Should -HaveCount 0
    }

    It 'selects the ICU and OpenSSL packages of <Id> <Version>' -ForEach @(
        @{Id='debian';Version='12';Icu='libicu72';Ssl='libssl3'}
        @{Id='debian';Version='13';Icu='libicu76';Ssl='libssl3t64'}
        @{Id='ubuntu';Version='24.04';Icu='libicu74';Ssl='libssl3t64'}
        @{Id='ubuntu';Version='26.04';Icu='libicu78';Ssl='libssl3t64'}
    ) {
        $packages=@(Get-DevelopmentPackages ([pscustomobject]@{Id=$Id;Version=$Version}) System)
        $packages|Should -Contain $Icu
        $packages|Should -Contain $Ssl
        $packages|Should -Contain 'git'
        @($packages|Where-Object {$_ -like 'libicu*'})|Should -HaveCount 1
    }

    It 'selects distribution-specific native and container packages' {
        Get-DevelopmentPackages $script:alpine Native|Should -Contain 'build-base'
        Get-DevelopmentPackages $script:alpine Native|Should -Contain 'compiler-rt' -Because 'the native sanitizer builds need its runtime'
        Get-DevelopmentPackages $script:alpine Containers|Should -Contain 'shadow-uidmap'
        Get-DevelopmentPackages $script:alpine System|Should -Contain 'icu-libs'
        $fedora=[pscustomobject]@{Id='fedora';Version='43'}
        Get-DevelopmentPackages $fedora System|Should -Contain 'libicu'
        Get-DevelopmentPackages $fedora Native|Should -Contain 'gcc-c++'
        Get-DevelopmentPackages $fedora Containers|Should -Contain 'passt'
        Get-DevelopmentPackages $script:debian Native|Should -Contain 'build-essential'
        Get-DevelopmentPackages $script:debian Containers|Should -Contain 'uidmap'
        Get-DevelopmentPackages $script:debian|Should -Contain 'ca-certificates' -Because 'System is the default component'
    }

    It 'lists exactly the <Component> packages of <Id> <Version>' -ForEach @(
        @{Id='debian';Version='12';Component='System';Expected='ca-certificates curl git bash tar xz-utils gzip libc6 libgcc-s1 libgssapi-krb5-2 libicu72 libssl3 libstdc++6 libunwind8 libatomic1 zlib1g tzdata'}
        @{Id='debian';Version='12';Component='Native';Expected='build-essential clang libclang-rt-dev libssl-dev zlib1g-dev libcurl4-openssl-dev libexpat1-dev pkg-config'}
        @{Id='debian';Version='12';Component='Containers';Expected='podman uidmap passt slirp4netns fuse-overlayfs'}
        @{Id='fedora';Version='43';Component='System';Expected='ca-certificates curl git bash tar xz gzip glibc libgcc libstdc++ libicu openssl-libs krb5-libs zlib-ng-compat libunwind libatomic tzdata'}
        @{Id='fedora';Version='43';Component='Native';Expected='gcc gcc-c++ make clang compiler-rt glibc-devel openssl-devel zlib-ng-compat-devel libcurl-devel expat-devel pkgconf-pkg-config'}
        @{Id='fedora';Version='43';Component='Containers';Expected='podman shadow-utils passt fuse-overlayfs'}
        @{Id='alpine';Version='3.23';Component='System';Expected='ca-certificates curl git bash tar xz gzip icu-libs icu-data-full libstdc++ libgcc libssl3 libatomic krb5-libs zlib tzdata'}
        @{Id='alpine';Version='3.23';Component='Native';Expected='build-base clang compiler-rt linux-headers openssl-dev zlib-dev curl-dev expat-dev pkgconf'}
        @{Id='alpine';Version='3.23';Component='Containers';Expected='podman shadow-uidmap slirp4netns fuse-overlayfs'}
    ) {
        (Get-DevelopmentPackages ([pscustomobject]@{Id=$Id;Version=$Version}) $Component) -join ' '|Should -BeExactly $Expected
    }

    It 'reads the distribution identifier in its exact case: <_> gets the default list' -ForEach @('Alpine','Fedora','Debian') {
        $default=(Get-DevelopmentPackages ([pscustomobject]@{Id='ubuntu';Version='12'}) System) -join ' '
        (Get-DevelopmentPackages ([pscustomobject]@{Id=$_;Version='12'}) System) -join ' '|Should -BeExactly $default
    }
}

Describe 'Test-DevelopmentGitVersion' {
    It 'returns <Expected> for <Text>' -ForEach @(
        @{Text='git version 2.40.0';Expected=$true}
        @{Text='git version 2.56.9';Expected=$true}
        @{Text='git version 2.47.1.windows.2';Expected=$true}
        @{Text='git version 2.39.9';Expected=$false}
        @{Text='git version 2.57.0';Expected=$false}
        @{Text='git version 3.0.0';Expected=$false}
        @{Text='git version 2.45.0 (Apple Git-154)';Expected=$false}
        @{Text='Git version 2.45.0';Expected=$false}
        @{Text='';Expected=$false}
    ) {
        Test-DevelopmentGitVersion $Text|Should -Be $Expected
    }
}

Describe 'Test-DevelopmentWrkflwVersion' {
    It 'returns <Expected> for <Text>' -ForEach @(
        @{Text='wrkflw 0.8.0';Expected=$true}
        @{Text='wrkflw 0.8.1';Expected=$false}
        @{Text='wrkflw 0.8.0-dev';Expected=$false}
        @{Text='WRKFLW 0.8.0';Expected=$false}
        @{Text='wrkflw 0.8.0 extra';Expected=$false}
        @{Text='wrkflw 0.8.0;echo injected';Expected=$false}
        @{Text="wrkflw 0.8.0`nextra";Expected=$false}
        @{Text="wrkflw 0.8.0$([char]0)";Expected=$false}
        @{Text='';Expected=$false}
    ) {
        & $script:workstation {param($Text) Test-DevelopmentWrkflwVersion $Text '0.8.0'} $Text|Should -Be $Expected
    }
}

Describe 'Test-DevelopmentVagrantVersion' {
    It 'returns <Expected> for <Text>' -ForEach @(
        @{Text='Vagrant 2.3.0';Expected=$true}
        @{Text='Vagrant 2.4.9';Expected=$true}
        @{Text='Vagrant 2.2.19';Expected=$false}
        @{Text='Vagrant 2.5.0';Expected=$false}
        @{Text='Vagrant 2.4';Expected=$false}
        @{Text='vagrant 2.4.1';Expected=$false}
        @{Text='Vagrant 2.4.1 ';Expected=$false}
    ) {
        Test-DevelopmentVagrantVersion $Text|Should -Be $Expected
    }
}

Describe 'Get-DevelopmentSpecification' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'spec-'+[guid]::NewGuid().ToString('N'))
        $script:files=[ordered]@{
            'global.json'=@{sdk=@{version='10.0.100'}}
            'build/development-workstation.lock.json'=[ordered]@{
                SchemaVersion=1;SdkVersion='10.0.100';ZigVersion='0.14.0';GitVersion='2.50.1'
                WindowsSdks=@(@{Rid='win-x64';SHA512=$script:hash128},@{Rid='win-arm64';SHA512=$script:hash128})
                LinuxZig=@(@{Host='x86_64-linux';Url='https://ziglang.org/download/0.14.0/zig-linux-x86_64-0.14.0.tar.xz';SHA256=$script:hash64})
                WindowsGit=@(@{Architecture='x64';Url='https://github.com/git-for-windows/git/releases/download/v2.50.1/MinGit.zip';SHA256=$script:hash64})
                Wrkflw=& $script:wrkflw
            }
            'build/ci-images.lock.json'=@{SDK='10.0.100';Platforms=@(@{Rid='linux-x64';SDK_SHA512=$script:hash128})}
            'build/zig.lock.json'=@{Version='0.14.0';Hosts=@(@{Host='x86_64-windows';Url='https://ziglang.org/download/0.14.0/zig-windows-x86_64-0.14.0.zip';SHA256=$script:hash64})}
            'src/Git/src/Quietly.Git/metadata/locks/ci-image.lock.json'=@{GitVersion='2.50.1'}
            'src/Git/src/Quietly.Git/metadata/locks/UpstreamSources.json'=@{Sources=@(@{Version='2.50.1';URL='https://codeload.github.com/git/git/tar.gz/refs/tags/v2.50.1';SHA256=$script:hash64})}
        }
        $script:write={foreach($entry in $script:files.GetEnumerator()){$null=New-QuietTestFile ([IO.Path]::Combine($root,$entry.Key)) ($entry.Value|ConvertTo-Json -Depth 8)}}
    }

    It 'selects the Windows SDK, Zig host, Git source and wrkflw artifact' {
        & $script:write
        $spec=Get-DevelopmentSpecification $root $script:windows
        $spec.SdkVersion|Should -BeExactly '10.0.100'
        $spec.SdkUrl|Should -BeExactly 'https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.100/dotnet-sdk-10.0.100-win-x64.zip'
        $spec.SdkHash|Should -BeExactly $script:hash128
        $spec.Zig.Host|Should -BeExactly 'x86_64-windows'
        $spec.GitSource.Version|Should -BeExactly '2.50.1'
        $spec.WindowsGit.Architecture|Should -BeExactly 'x64'
        $spec.Wrkflw.Artifact.Rid|Should -BeExactly 'win-x64'
    }

    It 'selects the CI image SDK and the Linux Zig host on Linux' {
        & $script:write
        $spec=Get-DevelopmentSpecification $root $script:debian
        $spec.SdkUrl|Should -BeExactly 'https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.100/dotnet-sdk-10.0.100-linux-x64.tar.gz'
        $spec.Zig.Host|Should -BeExactly 'x86_64-linux'
        $spec.WindowsGit|Should -BeNullOrEmpty
        $spec.Wrkflw.Artifact.Rid|Should -BeExactly 'linux-x64'
    }

    It 'leaves the wrkflw artifact empty for a host without a reviewed archive' {
        $arm=Get-DevelopmentHost -OperatingSystem Windows -Architecture arm64
        & $script:write
        {Get-DevelopmentSpecification $root $arm}|Should -Throw -ExpectedMessage 'WorkstationToolArtifactNotUnique' -Because 'the arm64 Windows Zig host is absent from this fixture'
        $script:files['build/zig.lock.json'].Hosts+=@{Host='aarch64-windows';Url='https://ziglang.org/download/0.14.0/zig-windows-aarch64-0.14.0.zip';SHA256=$script:hash64}
        & $script:write
        $spec=Get-DevelopmentSpecification $root $arm
        $spec.Zig.Host|Should -BeExactly 'aarch64-windows'
        $spec.Wrkflw.Artifact|Should -BeNullOrEmpty
        $spec.WindowsGit|Should -BeNullOrEmpty -Because 'no arm64 MinGit is locked in this fixture'
    }

    It 'rejects <Error> when <Case>' -ForEach @(
        @{Case='the lock schema differs';Error='WorkstationSdkLockMismatch';Edit={$script:files['build/development-workstation.lock.json'].SchemaVersion=2}}
        @{Case='the workstation SDK differs from global.json';Error='WorkstationSdkLockMismatch';Edit={$script:files['build/development-workstation.lock.json'].SdkVersion='10.0.101'}}
        @{Case='the CI image SDK differs from global.json';Error='WorkstationSdkLockMismatch';Edit={$script:files['build/ci-images.lock.json'].SDK='10.0.101'}}
        @{Case='global.json is not a version';Error='WorkstationSdkLockMismatch';Edit={$script:files['global.json'].sdk.version='latest';$script:files['build/development-workstation.lock.json'].SdkVersion='latest';$script:files['build/ci-images.lock.json'].SDK='latest'}}
        @{Case='the Zig lock differs';Error='WorkstationToolLockMismatch';Edit={$script:files['build/zig.lock.json'].Version='0.15.0'}}
        @{Case='the Git lock differs';Error='WorkstationToolLockMismatch';Edit={$script:files['src/Git/src/Quietly.Git/metadata/locks/ci-image.lock.json'].GitVersion='2.51.0'}}
        @{Case='two SDK artifacts match the RID';Error='WorkstationSdkArtifactNotUnique';Edit={$script:files['build/development-workstation.lock.json'].WindowsSdks+=@{Rid='win-x64';SHA512=$script:hash128}}}
        @{Case='the SDK digest is not SHA-512';Error='WorkstationSdkDigestInvalid';Edit={$script:files['build/development-workstation.lock.json'].WindowsSdks[0].SHA512=$script:hash64}}
        @{Case='the Git source is missing';Error='WorkstationToolArtifactNotUnique';Edit={$script:files['src/Git/src/Quietly.Git/metadata/locks/UpstreamSources.json'].Sources[0].Version='2.49.0'}}
        @{Case='the wrkflw source is not its release tag';Error='WorkstationWrkflwLockInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw.Source='https://example.com/wrkflw'}}
        @{Case='the wrkflw version is not stable';Error='WorkstationWrkflwLockInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw=& $script:wrkflw '0.7.0-rc1'}}
        @{Case='a wrkflw artifact is duplicated';Error='WorkstationWrkflwArtifactNotUniqueOrUnsupported';Edit={$w=$script:files['build/development-workstation.lock.json'].Wrkflw;$w.Artifacts=@($w.Artifacts)+@($w.Artifacts[0])}}
        @{Case='a wrkflw artifact has an unsupported RID';Error='WorkstationWrkflwArtifactNotUniqueOrUnsupported';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw.Artifacts[0].Rid='osx-arm64'}}
        @{Case='a wrkflw artifact URL is not the release asset';Error='WorkstationWrkflwArtifactIdentityInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw.Artifacts[1].Url='https://example.com/wrkflw.tar.gz'}}
        @{Case='a wrkflw digest is uppercase';Error='WorkstationWrkflwArtifactIdentityInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw.Artifacts[1].SHA256='A'*64}}
        @{Case='the CI image SDK differs by its case';Error='WorkstationSdkLockMismatch';Edit={$script:files['global.json'].sdk.version='10.0.100-rc.1';$script:files['build/development-workstation.lock.json'].SdkVersion='10.0.100-rc.1';$script:files['build/ci-images.lock.json'].SDK='10.0.100-RC.1'}}
        @{Case='the workstation SDK differs by its case';Error='WorkstationSdkLockMismatch';Edit={$script:files['global.json'].sdk.version='10.0.100-rc.1';$script:files['build/development-workstation.lock.json'].SdkVersion='10.0.100-RC.1';$script:files['build/ci-images.lock.json'].SDK='10.0.100-rc.1'}}
        @{Case='global.json holds upper-case letters';Error='WorkstationSdkLockMismatch';Edit={$script:files['global.json'].sdk.version='10.0.100-RC.1';$script:files['build/development-workstation.lock.json'].SdkVersion='10.0.100-RC.1';$script:files['build/ci-images.lock.json'].SDK='10.0.100-RC.1'}}
        @{Case='the Zig lock differs by its case';Error='WorkstationToolLockMismatch';Edit={$script:files['build/development-workstation.lock.json'].ZigVersion='0.14.0-DEV';$script:files['build/zig.lock.json'].Version='0.14.0-dev'}}
        @{Case='the Git lock differs by its case';Error='WorkstationToolLockMismatch';Edit={$script:files['build/development-workstation.lock.json'].GitVersion='2.50.1-RC1';$script:files['src/Git/src/Quietly.Git/metadata/locks/ci-image.lock.json'].GitVersion='2.50.1-rc1'}}
        @{Case='the wrkflw lock is absent';Error='WorkstationWrkflwLockInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw=$null}}
        @{Case='the wrkflw version has two parts';Error='WorkstationWrkflwLockInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw=& $script:wrkflw '0.7'}}
        @{Case='the wrkflw source differs by its case';Error='WorkstationWrkflwLockInvalid';Edit={$w=$script:files['build/development-workstation.lock.json'].Wrkflw;$w.Source=$w.Source.ToUpperInvariant()}}
        @{Case='a wrkflw artifact URL differs by its case';Error='WorkstationWrkflwArtifactIdentityInvalid';Edit={$a=$script:files['build/development-workstation.lock.json'].Wrkflw.Artifacts[1];$a.Url=$a.Url.ToUpperInvariant()}}
        @{Case='the Windows wrkflw RID differs by its case';Error='WorkstationWrkflwArtifactIdentityInvalid';Edit={$script:files['build/development-workstation.lock.json'].Wrkflw.Artifacts[0].Rid='WIN-X64'}}
        @{Case='a wrkflw artifact is missing';Error='WorkstationWrkflwArtifactsMissing';Edit={$w=$script:files['build/development-workstation.lock.json'].Wrkflw;$w.Artifacts=@($w.Artifacts|Select-Object -First 3)}}
    ) {
        & $Edit
        & $script:write
        {Get-DevelopmentSpecification $root $script:windows}|Should -Throw -ExpectedMessage $Error
    }

    It 'selects the first MinGit of the architecture' {
        $script:files['build/development-workstation.lock.json'].WindowsGit+=@{Architecture='x64';Url='https://github.com/git-for-windows/git/releases/download/v2.50.1/Other.zip';SHA256=$script:hash64}
        & $script:write
        @((Get-DevelopmentSpecification $root $script:windows).WindowsGit.Url)|Should -BeExactly @('https://github.com/git-for-windows/git/releases/download/v2.50.1/MinGit.zip')
    }

    Context 'PowerShell runtime' {
        BeforeEach {
            $script:runtimeDoubles=@{
                'Test-Path'={param($LiteralPath) [bool]$script:runtimeConfiguration -and $LiteralPath -ceq [IO.Path]::Combine($PSHOME,'pwsh.runtimeconfig.json')}
                'Get-Content'={param($LiteralPath,[switch]$Raw,$Encoding)
                    if($LiteralPath -cne [IO.Path]::Combine($PSHOME,'pwsh.runtimeconfig.json')){return Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw -Encoding utf8}
                    if(!$script:runtimeConfiguration){throw 'AbsentRuntimeConfigurationRead'}
                    $script:runtimeConfiguration}
            }
        }

        It 'records the framework of a framework-dependent PowerShell' {
            & $script:write
            $script:runtimeConfiguration='{"runtimeOptions":{"framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}'
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:runtimeDoubles -Action {$script:frameworkSpec=Get-DevelopmentSpecification $root $script:windows}
            $script:frameworkSpec.PowerShellFramework.Name|Should -BeExactly 'Microsoft.NETCore.App'
            $script:frameworkSpec.PowerShellFramework.Version|Should -BeExactly ([Environment]::Version.ToString())
            $script:frameworkSpec.PowerShellFramework.Directory|Should -BeExactly ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory())
        }

        It 'records no framework for <Case>' -ForEach @(
            @{Case='a self-contained PowerShell';Configuration='{"runtimeOptions":{"includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.0"}]}}'}
            @{Case='a PowerShell without runtime configuration';Configuration=$null}
        ) {
            & $script:write
            $script:runtimeConfiguration=$Configuration
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:runtimeDoubles -Action {$script:frameworkSpec=Get-DevelopmentSpecification $root $script:windows}
            $script:frameworkSpec.PowerShellFramework|Should -BeNullOrEmpty
            $script:frameworkSpec.SdkVersion|Should -BeExactly '10.0.100'
        }
    }
}
Describe 'Invoke-DevelopmentCommand' {
    BeforeEach {
        $script:events=@()
        $script:result=[pscustomobject]@{Outcome='Success';ExitCode=0}
        Mock Invoke-CiProcess -ModuleName DevelopmentWorkstation {
            foreach($record in $script:events){& $OnOutput ([pscustomobject]$record) $State}
            $script:result
        }
    }

    It 'captures standard output only and keeps the last eight lines as diagnostics' {
        $script:events=@(1..10|ForEach-Object {@{Stream='stdout';Text="line $_"}})+@(@{Stream='stderr';Text='warning'})
        $query=Invoke-DevelopmentCommand tool @('--version') $TestDrive -Capture
        $query.Lines|Should -HaveCount 10
        $query.Lines[0]|Should -BeExactly 'line 1'
        $query.Diagnostics|Should -HaveCount 8
        $query.Diagnostics[-1]|Should -BeExactly 'warning'
        $query.Diagnostics[0]|Should -BeExactly 'line 4'
        Should -Invoke Invoke-CiProcess -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$FilePath -ceq 'tool' -and $ArgumentList -ceq '--version' -and $WorkingDirectory -ceq $TestDrive -and $TimeoutSeconds -eq 1800}
    }

    It 'retains no line without Capture' {
        $script:events=@(@{Stream='stdout';Text='installing'})
        (Invoke-DevelopmentCommand tool @()).Lines|Should -HaveCount 0
    }

    It 'throws with the diagnostic tail when the command fails' {
        $script:events=@(@{Stream='stdout';Text='copying'},@{Stream='stderr';Text='no space left'})
        $script:result=[pscustomobject]@{Outcome='Failed';ExitCode=28}
        {Invoke-DevelopmentCommand tool @('install') -Capture}|Should -Throw -ExpectedMessage 'WorkstationCommandFailed: tool (28, Failed): copying | no space left'
    }

    It 'returns an unsuccessful outcome with AllowFailure' {
        $script:result=[pscustomobject]@{Outcome='Timeout';ExitCode=$null}
        $query=Invoke-DevelopmentCommand tool @('--status') -Capture -AllowFailure -TimeoutSeconds 30
        $query.Outcome|Should -BeExactly 'Timeout'
        Should -Invoke Invoke-CiProcess -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$TimeoutSeconds -eq 30}
    }

    It 'stops a query whose output exceeds <Limit>' -ForEach @(
        @{Limit='2048 lines';Events=@(1..2049|ForEach-Object {@{Stream='stdout';Text='x'}})}
        @{Limit='1 MiB';Events=@(@{Stream='stdout';Text='x'*1048576},@{Stream='stdout';Text='y'})}
    ) {
        $script:events=$Events
        {Invoke-DevelopmentCommand tool @() -Capture -AllowFailure}|Should -Throw -ExpectedMessage '*WorkstationQueryTooLarge*'
    }

    It 'streams standard output and standard error to the console without Capture' {
        $script:events=@(@{Stream='stdout';Text='installing'},@{Stream='stderr';Text='warning: slow mirror'})
        $out=[IO.StringWriter]::new();$err=[IO.StringWriter]::new();$savedOut=[Console]::Out;$savedErr=[Console]::Error
        [Console]::SetOut($out);[Console]::SetError($err)
        try{$null=Invoke-DevelopmentCommand tool @()}finally{[Console]::SetOut($savedOut);[Console]::SetError($savedErr)}
        $out.ToString().Trim()|Should -BeExactly 'installing'
        $err.ToString().Trim()|Should -BeExactly 'warning: slow mirror'
    }

    It 'accepts exactly 1 MiB of captured output, and exactly 2048 lines' {
        $script:events=@(@{Stream='stdout';Text='x'*1048576})
        (Invoke-DevelopmentCommand tool @() -Capture).Lines[0].Length|Should -Be 1048576
        $script:events=@(1..2048|ForEach-Object {@{Stream='stdout';Text='x'}})
        (Invoke-DevelopmentCommand tool @() -Capture).Lines|Should -HaveCount 2048
    }
}

Describe 'Find-DevelopmentApplication' {
    It 'prefers the first existing owned path' {
        $owned=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'tools','dotnet','dotnet.exe')) ''
        Mock Get-Command -ModuleName DevelopmentWorkstation {[pscustomobject]@{Source='C:\system\dotnet.exe'}}
        Find-DevelopmentApplication dotnet @('',[IO.Path]::Combine($TestDrive,'missing.exe'),$owned)|Should -BeExactly ([IO.Path]::GetFullPath($owned))
        Should -Invoke Get-Command -ModuleName DevelopmentWorkstation -Exactly 0
    }

    It 'falls back to an application on PATH, then to null' {
        Mock Get-Command -ModuleName DevelopmentWorkstation {[pscustomobject]@{Source='C:\system\git.exe'},[pscustomobject]@{Source='C:\other\git.exe'}} -ParameterFilter {$Name -ceq 'git' -and $CommandType -eq 'Application'}
        Mock Get-Command -ModuleName DevelopmentWorkstation {} -ParameterFilter {$Name -ceq 'absent'}
        Find-DevelopmentApplication git @([IO.Path]::Combine($TestDrive,'missing.exe'))|Should -BeExactly 'C:\system\git.exe'
        Find-DevelopmentApplication absent|Should -BeNullOrEmpty
    }
}

Describe 'New-DevelopmentPlan' {
    It 'adds the required extensions once, sorted, with WSL only on Windows' {
        $plan=New-DevelopmentPlan -Target $script:windows -WorkspaceRoot $TestDrive -InstallRoot ([IO.Path]::Combine($TestDrive,'tools','..','tools')) -Specification $null -Extensions @('zz.extra','ms-vscode.PowerShell')
        $plan.Extensions|Should -Be @('ms-dotnettools.csharp','ms-vscode-remote.remote-containers','ms-vscode-remote.remote-wsl','ms-vscode.PowerShell','zz.extra')
        $plan.InstallRoot|Should -BeExactly ([IO.Path]::Combine($TestDrive,'tools'))
        $plan.Insiders|Should -BeFalse
        (New-DevelopmentPlan -Target $script:debian -WorkspaceRoot $TestDrive -InstallRoot $TestDrive -Specification $null).Extensions|Should -Not -Contain 'ms-vscode-remote.remote-wsl'
    }

    It 'rejects <Error>' -ForEach @(
        @{Error='WorkstationInstallRootMustBeAbsolute';Arguments=@{InstallRoot='tools'}}
        @{Error='WorkstationInstallRootMustBeAbsolute';Arguments=@{InstallRoot=''}}
        @{Error='WorkstationMachineNameInvalid';Arguments=@{PodmanMachineName='-machine'}}
        @{Error='WorkstationMachineNameInvalid';Arguments=@{PodmanMachineName='a'*64}}
        @{Error='WorkstationMachineNameInvalid';Arguments=@{PodmanMachineName="$([char]0x212A)elvin"}}
        @{Error='WorkstationSkipInvalid';Arguments=@{Skipped=@('Sdk')}}
        @{Error='WorkstationSkipInvalid';Arguments=@{Skipped=@('editor')}}
    ) {
        $parameters=@{Target=$script:windows;WorkspaceRoot=$TestDrive;InstallRoot=$TestDrive;Specification=$null}
        foreach($entry in $Arguments.GetEnumerator()){$parameters[$entry.Key]=$entry.Value}
        {New-DevelopmentPlan @parameters}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts a 63-character machine name and every optional skip' {
        $plan=New-DevelopmentPlan -Target $script:windows -WorkspaceRoot $TestDrive -InstallRoot $TestDrive -Specification $null -PodmanMachineName ('a'*63) -Skipped @('Editor','Containers','Native','Profilers','Workflows')
        $plan.Skipped|Should -HaveCount 5
    }
}

Describe 'Get-DevelopmentActions' {
    It 'selects missing components and missing extensions, never ready ones' {
        $inventory=[ordered]@{
            System=[pscustomobject]@{State='Ready';Detail=$null}
            Sdk=[pscustomobject]@{State='Missing';Detail=$null}
            Git=[pscustomobject]@{State='Unsupported';Detail=$null}
            Editor=[pscustomobject]@{State='Ready';Detail='Missing extensions: a.b'}
            Native=[pscustomobject]@{State='Excluded';Detail=$null}
            Containers=[pscustomobject]@{State='RemoteRequired';Detail=$null}
        }
        @(Get-DevelopmentActions $inventory)|Should -Be @('Sdk','Git','Extensions')
        $inventory.Editor.Detail='Up to date'
        @(Get-DevelopmentActions $inventory)|Should -Be @('Sdk','Git')
    }

    It 'reads missing extensions from the Editor component alone' {
        foreach($name in 'System','editor'){
            $inventory=[ordered]@{};$inventory[$name]=[pscustomobject]@{State='Ready';Detail='Missing extensions: a.b'}
            @(Get-DevelopmentActions $inventory)|Should -HaveCount 0 -Because $name
        }
    }
}

Describe 'Select-DevelopmentPodmanMachine' {
    It 'prefers the explicit name, then a default, then the only machine' {
        Select-DevelopmentPodmanMachine @([pscustomobject]@{Name='a';Default=$true}) 'mine'|Should -BeExactly 'mine'
        Select-DevelopmentPodmanMachine @()|Should -BeExactly 'quietly-development'
        Select-DevelopmentPodmanMachine @([pscustomobject]@{Name='a';Default=$false},[pscustomobject]@{Name='b';Default=$true})|Should -BeExactly 'b'
        Select-DevelopmentPodmanMachine @([pscustomobject]@{Name='only';Default=$false})|Should -BeExactly 'only'
    }

    It 'refuses to choose between several machines without a single default' {
        {Select-DevelopmentPodmanMachine @([pscustomobject]@{Name='a';Default=$false},[pscustomobject]@{Name='b';Default=$false})}|Should -Throw -ExpectedMessage 'WorkstationPodmanMachineAmbiguous*'
        {Select-DevelopmentPodmanMachine @([pscustomobject]@{Name='a';Default=$true},[pscustomobject]@{Name='b';Default=$true})}|Should -Throw -ExpectedMessage 'WorkstationPodmanMachineAmbiguous*'
    }
}

Describe 'Get-DevelopmentInventory' {
    BeforeEach {
        $install=[IO.Path]::Combine($TestDrive,'install-'+[guid]::NewGuid().ToString('N'))
        $script:spec=[pscustomobject]@{SdkVersion='10.0.100';ZigVersion='0.14.0';PowerShellFramework=$null;Wrkflw=[pscustomobject]@{Version='0.7.0';Artifact=[pscustomobject]@{Rid='win-x64'}}}
        $script:apps=@{dotnet='C:\t\dotnet.exe';git='C:\t\git.exe';zig='C:\t\zig.exe';wrkflw='C:\t\wrkflw.exe';podman='C:\t\podman.exe'}
        $script:answers=@{
            'dotnet --version'=@{Outcome='Success';Lines=@('10.0.100')}
            'git --version'=@{Outcome='Success';Lines=@('git version 2.50.1.windows.1')}
            'zig version'=@{Outcome='Success';Lines=@('0.14.0')}
            'wrkflw --version'=@{Outcome='Success';Lines=@('wrkflw 0.7.0','')}
            'podman info --format json'=@{Outcome='Success';Lines=@('{"version":{"Version":"5.6.0"}}')}
        }
        Mock Find-DevelopmentApplication -ModuleName DevelopmentWorkstation {param($Name) $script:apps[$Name]}
        Mock Invoke-DevelopmentCommand -ModuleName DevelopmentWorkstation {
            param($FilePath,$Arguments)
            $key=[IO.Path]::GetFileNameWithoutExtension($FilePath.Replace('\','/'))+' '+($Arguments -join ' ')
            $answer=if($script:answers.ContainsKey($key)){$script:answers[$key]}else{@{Outcome='Failed';Lines=@()}}
            [pscustomobject]@{Outcome=$answer.Outcome;ExitCode=0;Lines=@($answer.Lines);Diagnostics=@(if($answer.ContainsKey('Diagnostics')){$answer.Diagnostics}else{'diagnostic'})}
        }
        # Answers the package query of every listed package as an installed one does.
        $script:installPackages={param([string]$Query,[string[]]$Packages) foreach($package in $Packages){$script:answers["$Query $package"]=@{Outcome='Success';Lines=@('installed')}}}
        $script:plan={param($Target,[string[]]$Skipped=@('Editor','Profilers')) New-DevelopmentPlan -Target $Target -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -Skipped $Skipped}
    }

    It 'reports every selected component ready on a complete Windows host' {
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        @($inventory.Keys)|Should -Be @('System','Sdk','Git','Editor','Native','Profilers','Containers','Workflows')
        foreach($name in 'System','Sdk','Git','Native','Containers','Workflows'){$inventory[$name].State|Should -BeExactly 'Ready' -Because $name}
        $inventory.Editor.State|Should -BeExactly 'Excluded'
        $inventory.Profilers.State|Should -BeExactly 'Excluded'
        $inventory.Containers.Version|Should -BeExactly '5.6.0'
        $inventory.Workflows.Version|Should -BeExactly 'wrkflw 0.7.0'
        $inventory.Git.Path|Should -BeExactly 'C:\t\git.exe'
        $inventory.Git.Version|Should -BeExactly 'git version 2.50.1.windows.1'
        $inventory.Sdk.Version|Should -BeExactly '10.0.100'
        $inventory.Native.Version|Should -BeExactly '0.14.0'
        $inventory.System.Detail|Should -BeExactly 'PowerShell 7.7+; Windows package prerequisites are supplied by installers.'
    }

    It 'bounds the wrkflw and podman probes to 30 seconds' {
        $null=Get-DevelopmentInventory (& $script:plan $script:windows)
        foreach($tool in 'wrkflw','podman'){
            Should -Invoke Invoke-DevelopmentCommand -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$FilePath -ceq "C:\t\$tool.exe" -and $TimeoutSeconds -eq 30}
        }
    }

    It 'probes the owned installation paths first' {
        $null=Get-DevelopmentInventory (& $script:plan $script:windows)
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'dotnet' -and $Preferred[0] -ceq [IO.Path]::Combine($install,'dotnet/dotnet.exe')}
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'git' -and $Preferred[0] -ceq [IO.Path]::Combine($install,'git/cmd/git.exe')}
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'zig' -and $Preferred[0] -ceq [IO.Path]::Combine($install,'zig/zig.exe')}
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'wrkflw' -and $Preferred[0] -ceq [IO.Path]::Combine($install,'wrkflw/wrkflw.exe')}
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'podman' -and ($Preferred -join '|') -ceq ([IO.Path]::Combine($env:LOCALAPPDATA,'Programs/Podman/podman.exe')+'|'+[IO.Path]::Combine($env:ProgramFiles,'RedHat/Podman/podman.exe'))}
    }

    It 'probes the owned Linux paths first, and has none for podman' {
        $null=Get-DevelopmentInventory (& $script:plan $script:debian)
        foreach($entry in @{dotnet='dotnet/dotnet';git='git/bin/git';zig='zig/zig';wrkflw='wrkflw/wrkflw'}.GetEnumerator()){
            Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq $entry.Key -and $Preferred[0] -ceq [IO.Path]::Combine($install,$entry.Value)} -Because $entry.Key
        }
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Name -ceq 'podman' -and $Preferred.Count -eq 0}
    }

    It 'reports a tool that fails as missing, whatever version it prints' {
        foreach($key in 'dotnet --version','git --version','zig version','wrkflw --version'){$script:answers[$key].Outcome='Failed'}
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        foreach($name in 'Sdk','Git','Native','Workflows'){$inventory[$name].State|Should -BeExactly 'Missing' -Because $name}
    }

    It 'compares the SDK and Zig versions in their exact case' {
        $script:spec.SdkVersion='10.0.100-rc.1';$script:answers['dotnet --version'].Lines=@('10.0.100-RC.1')
        $script:spec.ZigVersion='0.14.0-dev';$script:answers['zig version'].Lines=@('0.14.0-DEV')
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        foreach($name in 'Sdk','Native'){$inventory[$name].State|Should -BeExactly 'Missing' -Because $name}
    }

    It 'reads a version followed by an empty line' {
        foreach($key in 'dotnet --version','git --version','zig version'){$script:answers[$key].Lines+=@('')}
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        $inventory.Sdk.Version|Should -BeExactly '10.0.100'
        $inventory.Git.Version|Should -BeExactly 'git version 2.50.1.windows.1'
        $inventory.Native.Version|Should -BeExactly '0.14.0'
        foreach($name in 'Sdk','Git','Native'){$inventory[$name].State|Should -BeExactly 'Ready' -Because $name}
    }

    It 'refuses a wrkflw banner of several lines and records them all' {
        $script:answers['wrkflw --version'].Lines=@('wrkflw 0.7.0','update available','')
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        $inventory.Workflows.State|Should -BeExactly 'Missing'
        $inventory.Workflows.Version|Should -BeExactly "wrkflw 0.7.0`nupdate available"
    }

    It 'reports incompatible versions as missing' {
        $script:answers['dotnet --version'].Lines=@('10.0.101')
        $script:answers['git --version'].Lines=@('git version 2.39.0')
        $script:answers['zig version'].Lines=@('0.13.0')
        $script:answers['wrkflw --version'].Lines=@('wrkflw 0.6.0')
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        foreach($name in 'Sdk','Git','Native','Workflows'){$inventory[$name].State|Should -BeExactly 'Missing' -Because $name}
        $inventory.Sdk.Version|Should -BeExactly '10.0.101'
    }

    It 'reports absent tools as missing and keeps the podman diagnostics' {
        $script:apps=@{podman='C:\t\podman.exe'}
        $script:answers['podman info --format json'].Outcome='Failed'
        $script:answers['podman info --format json'].Diagnostics=@('cannot connect','is the machine started?')
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        foreach($name in 'Sdk','Git','Native','Workflows','Containers'){$inventory[$name].State|Should -BeExactly 'Missing' -Because $name}
        $inventory.Containers.Detail|Should -BeExactly 'cannot connect | is the machine started?'
        $inventory.Sdk.Path|Should -BeNullOrEmpty
        Should -Invoke Invoke-DevelopmentCommand -ModuleName DevelopmentWorkstation -Exactly 1 -Because 'an absent tool is not run'
    }

    It 'runs nothing when no tool is present' {
        $script:apps=@{}
        (Get-DevelopmentInventory (& $script:plan $script:windows)).Containers.State|Should -BeExactly 'Missing'
        Should -Invoke Invoke-DevelopmentCommand -ModuleName DevelopmentWorkstation -Exactly 0
    }

    It 'queries podman through the selected connection' {
        $plan=& $script:plan $script:windows
        $plan|Add-Member -NotePropertyName PodmanConnection -NotePropertyValue 'dev'
        $script:answers['podman --connection dev info --format json']=@{Outcome='Success';Lines=@('{"version":{"Version":"5.7.0"}}')}
        (Get-DevelopmentInventory $plan).Containers.Version|Should -BeExactly '5.7.0'
    }

    It 'queries podman through the machine of the plan, and reads an answer of several lines' {
        $plan=New-DevelopmentPlan -Target $script:windows -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -Skipped @('Editor','Profilers') -PodmanMachineName 'work'
        $script:answers['podman --connection work info --format json']=@{Outcome='Success';Lines=@('{"version":','{"Version":"5.8.0"}}','')}
        (Get-DevelopmentInventory $plan).Containers.Version|Should -BeExactly '5.8.0'
    }

    It 'requires the PowerShell framework beside the SDK when PowerShell is framework-dependent' {
        $script:spec.PowerShellFramework=[pscustomobject]@{Name='Microsoft.NETCore.App';Version='10.0.1'}
        $script:answers['dotnet --list-runtimes']=@{Outcome='Success';Lines=@('Microsoft.NETCore.App 10.0.0 [C:\t\shared]')}
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        $inventory.Sdk.State|Should -BeExactly 'Missing'
        $inventory.Sdk.Detail|Should -Match 'framework-dependent PowerShell runtime'
        $script:answers['dotnet --list-runtimes'].Lines+=@('Microsoft.NETCore.App 10.0.1 [C:\t\shared]')
        (Get-DevelopmentInventory (& $script:plan $script:windows)).Sdk.State|Should -BeExactly 'Ready'
        $script:answers['dotnet --list-runtimes'].Outcome='Failed'
        (Get-DevelopmentInventory (& $script:plan $script:windows)).Sdk.State|Should -BeExactly 'Missing' -Because 'the list of a failed command proves nothing'
        $script:answers['dotnet --list-runtimes']=@{Outcome='Success';Lines=@('Microsoft.NETCore.App 10.0.10 [C:\t\shared]')}
        (Get-DevelopmentInventory (& $script:plan $script:windows)).Sdk.State|Should -BeExactly 'Missing' -Because '10.0.10 only starts like 10.0.1'
    }

    It 'reports wrkflw unsupported without a reviewed native artifact' {
        $script:spec.Wrkflw.Artifact=$null
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows)
        $inventory.Workflows.State|Should -BeExactly 'Unsupported'
        $inventory.Workflows.Detail|Should -Match '-SkipWorkflows'
    }

    It 'excludes skipped components without probing them' {
        $inventory=Get-DevelopmentInventory (& $script:plan $script:windows @('Editor','Profilers','Native','Containers','Workflows'))
        foreach($name in 'Native','Containers','Workflows'){$inventory[$name].State|Should -BeExactly 'Excluded' -Because $name}
        Should -Invoke Find-DevelopmentApplication -ModuleName DevelopmentWorkstation -Exactly 0 -ParameterFilter {$Name -cin @('zig','podman','wrkflw')}
    }

    It 'lists the missing distribution packages, including native and container ones unless skipped' {
        $script:spec.Wrkflw.Artifact=[pscustomobject]@{Rid='linux-x64'}
        $script:apps.gcc='/usr/bin/gcc';$script:apps.clang='/usr/bin/clang'
        & $script:installPackages 'dpkg-query -W -f=${db:Status-Status}' (@(Get-DevelopmentPackages $script:debian System)+@(Get-DevelopmentPackages $script:debian Native)+@(Get-DevelopmentPackages $script:debian Containers))
        $script:answers['dpkg-query -W -f=${db:Status-Status} podman'].Lines=@('not-installed')
        $script:answers.Remove('dpkg-query -W -f=${db:Status-Status} clang')
        $inventory=Get-DevelopmentInventory (& $script:plan $script:debian)
        $inventory.System.State|Should -BeExactly 'Missing'
        $inventory.System.Detail|Should -BeExactly 'clang, podman'
        $inventory.Native.State|Should -BeExactly 'Ready'
        $skipped=Get-DevelopmentInventory (& $script:plan $script:debian @('Editor','Profilers','Native','Containers'))
        $skipped.System.State|Should -BeExactly 'Ready'
        $skipped.System.Detail|Should -BeNullOrEmpty
    }

    It 'counts a dpkg package without the exact status installed as missing' {
        & $script:installPackages 'dpkg-query -W -f=${db:Status-Status}' (Get-DevelopmentPackages $script:debian System)
        $script:answers['dpkg-query -W -f=${db:Status-Status} curl'].Lines=@()
        $script:answers['dpkg-query -W -f=${db:Status-Status} git'].Lines=@('Installed')
        (Get-DevelopmentInventory (& $script:plan $script:debian @('Editor','Profilers','Native','Containers','Workflows'))).System.Detail|Should -BeExactly 'curl, git'
    }

    It 'queries <Manager> packages with <Query>, and with nothing else' -ForEach @(
        @{Manager='dnf';Query='rpm -q';Release="ID=fedora`nVERSION_ID=43"}
        @{Manager='apk';Query='apk info -e';Release="ID=alpine`nVERSION_ID=3.23"}
    ) {
        $target=Get-DevelopmentHost -OperatingSystem Linux -Architecture x64 -OsReleaseText $Release
        $plan=& $script:plan $target @('Editor','Profilers','Native','Containers','Workflows')
        & $script:installPackages $Query (Get-DevelopmentPackages $target System)
        (Get-DevelopmentInventory $plan).System.State|Should -BeExactly 'Ready'
        $script:answers.Remove("$Query git")
        $inventory=Get-DevelopmentInventory $plan
        $inventory.System.State|Should -BeExactly 'Missing'
        $inventory.System.Detail|Should -BeExactly 'git'
    }

    It 'requires GCC and Clang beside Zig on Linux' {
        $script:spec.Wrkflw.Artifact=[pscustomobject]@{Rid='linux-x64'}
        $inventory=Get-DevelopmentInventory (& $script:plan $script:debian @('Editor','Profilers','Containers','Workflows'))
        $inventory.Native.State|Should -BeExactly 'Missing'
        foreach($compiler in 'gcc','clang'){
            $script:apps[$compiler]="/usr/bin/$compiler"
            (Get-DevelopmentInventory (& $script:plan $script:debian @('Editor','Profilers','Containers','Workflows'))).Native.State|Should -BeExactly 'Missing' -Because "$compiler alone is not enough"
            $script:apps.Remove($compiler)
        }
        $script:apps.gcc='/usr/bin/gcc';$script:apps.clang='/usr/bin/clang'
        (Get-DevelopmentInventory (& $script:plan $script:debian @('Editor','Profilers','Containers','Workflows'))).Native.State|Should -BeExactly 'Ready'
    }

    It 'requires a remote editor on Alpine' {
        $inventory=Get-DevelopmentInventory (& $script:plan $script:alpine @('Profilers','Native','Containers','Workflows'))
        $inventory.Editor.State|Should -BeExactly 'RemoteRequired'
        $inventory.Editor.Detail|Should -BeExactly 'Use VS Code on a glibc/Windows desktop with WSL or Dev Containers; native extension support varies.'
    }

    It 'does not probe an excluded editor, even an installed one' {
        $script:apps['code']='/usr/bin/code'
        $script:answers['code --version --no-sandbox']=@{Outcome='Success';Lines=@('1.99.0','abc')}
        $skipped=@('Editor','Profilers','Native','Containers','Workflows')
        foreach($target in $script:debian,$script:alpine){
            $editor=(Get-DevelopmentInventory (& $script:plan $target $skipped)).Editor
            $editor.State|Should -BeExactly 'Excluded'
            $editor.Path|Should -BeNullOrEmpty
            $editor.Detail|Should -BeNullOrEmpty
        }
    }

    It 'finds the Linux editor CLI of the selected channel and checks that it runs' {
        $script:apps['code-insiders']='/usr/bin/code-insiders'
        $plan=New-DevelopmentPlan -Target $script:debian -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -Skipped @('Profilers','Native','Containers','Workflows') -Insiders $true
        (Get-DevelopmentInventory $plan).Editor.State|Should -BeExactly 'Missing'
        $script:answers['code-insiders --version --no-sandbox']=@{Outcome='Success';Lines=@('1.99.0-insider','abc')}
        $editor=(Get-DevelopmentInventory $plan).Editor
        $editor.State|Should -BeExactly 'Ready'
        $editor.Version|Should -BeExactly '1.99.0-insider'
    }

    It 'checks every pinned profiler archive digest' {
        & $script:workstation {Import-Module ([IO.Path]::Combine((Split-Path $ExecutionContext.SessionState.Module.Path -Parent),'RunToolCache.psm1')) -DisableNameChecking -ErrorAction Stop}
        $archive=New-QuietTestFile ([IO.Path]::Combine($install,'profilers','Tool','Tool.1.0.0.nupkg')) 'package'
        $null=New-QuietTestFile ([IO.Path]::Combine($install,'profilers','Tool','tools','tool.dll')) 'entry'
        $digest=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
        Mock Get-RunProfilerPackages -ModuleName DevelopmentWorkstation {@([pscustomobject]@{Name='Tool';Version='1.0.0';Entrypoint='tools/tool.dll';SHA256=$digest})}
        $plan=& $script:plan $script:windows @('Editor','Native','Containers','Workflows')
        $profilers=(Get-DevelopmentInventory $plan).Profilers
        $profilers.State|Should -BeExactly 'Ready'
        $profilers.Path|Should -BeExactly ([IO.Path]::Combine($install,'profilers'))
        $profilers.Version|Should -BeExactly 'Profiler 4.3.0; dotnet-trace 10.0.750501'
        (Get-DevelopmentInventory (& $script:plan $script:windows)).Profilers.State|Should -BeExactly 'Excluded' -Because 'a skipped component is not probed'
        Mock Get-RunProfilerPackages -ModuleName DevelopmentWorkstation {@([pscustomobject]@{Name='Tool';Version='1.0.0';Entrypoint='tools/tool.dll';SHA256=$digest.ToLowerInvariant()})}
        (Get-DevelopmentInventory $plan).Profilers.State|Should -BeExactly 'Missing' -Because 'the pinned digests are upper case'
        Mock Get-RunProfilerPackages -ModuleName DevelopmentWorkstation {@([pscustomobject]@{Name='Tool';Version='1.0.0';Entrypoint='tools/tool.dll';SHA256='0'*64})}
        (Get-DevelopmentInventory $plan).Profilers.State|Should -BeExactly 'Missing'
        Mock Get-RunProfilerPackages -ModuleName DevelopmentWorkstation {@([pscustomobject]@{Name='Tool';Version='1.0.0';Entrypoint='tools/missing.dll';SHA256=$digest})}
        (Get-DevelopmentInventory $plan).Profilers.State|Should -BeExactly 'Missing'
    }
}

Describe 'Invoke-DevelopmentProvisioning' {
    BeforeEach {
        $install=[IO.Path]::Combine($TestDrive,'provision-'+[guid]::NewGuid().ToString('N'))
        $script:spec=[pscustomobject]@{SdkVersion='10.0.100';Wrkflw=[pscustomobject]@{Version='0.7.0';Artifact=[pscustomobject]@{Rid='win-x64'}}}
        $script:state={param([hashtable]$States,[hashtable]$Paths=@{})
            $inventory=[ordered]@{}
            foreach($name in 'System','Sdk','Git','Editor','Native','Profilers','Containers','Workflows'){
                $state=if($States.ContainsKey($name)){$States[$name]}else{'Ready'}
                # A probe reports Ready only after resolving the tool, so a ready component always has a path.
                $path=if($Paths.ContainsKey($name)){$Paths[$name]}elseif($state -ceq 'Ready'){"C:\tools\$name\$name.exe"}
                $inventory[$name]=[pscustomobject]@{Name=$name;State=$state;Version=$null;Path=$path;Detail=$null}
            }
            $inventory
        }
        # A host path: Split-Path reads only the host separator.
        $script:gitDirectory=[IO.Path]::Combine($TestDrive,'git','cmd')
        $script:after=& $script:state @{} @{Sdk=[IO.Path]::Combine($install,'dotnet','dotnet.exe');Git=[IO.Path]::Combine($script:gitDirectory,'git.exe')}
        Mock Get-DevelopmentInventory -ModuleName DevelopmentWorkstation {$script:after}
        foreach($name in 'Install-DevelopmentPackages','Install-DevelopmentSdk','Install-DevelopmentGit','Install-DevelopmentNativeTools','Install-DevelopmentWrkflw','Install-DevelopmentEditor','Install-DevelopmentExtensions','Initialize-DevelopmentPodman'){
            Mock $name -ModuleName DevelopmentWorkstation {}
        }
        $script:plan={param($Target=$script:windows,[string[]]$Skipped=@()) New-DevelopmentPlan -Target $Target -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -Skipped $Skipped}
    }

    It 'returns the initial report without any effect under CheckOnly' {
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Sdk='Missing'}) {throw 'not asked'} -CheckOnly
        $report.State|Should -BeExactly 'NeedsInstallation'
        $report.RestartRequired|Should -BeExactly $false
        $report.Actions|Should -Be @('Sdk')
        Test-Path -LiteralPath $install|Should -BeFalse
        Should -Invoke Install-DevelopmentSdk -ModuleName DevelopmentWorkstation -Exactly 0
    }

    It 'reports Ready without effects when nothing is missing' {
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{}) {$true} -CheckOnly
        $report.State|Should -BeExactly 'Ready'
    }

    It 'changes nothing when the confirmation is declined' {
        $script:message=$null
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Sdk='Missing';Native='Missing'}) {param($Target,$Action) $script:message="$Target|$Action";$false}
        $report.State|Should -BeExactly 'NeedsInstallation'
        $script:message|Should -BeExactly "$install|Prepare development workstation: Sdk, Native"
        Test-Path -LiteralPath $install|Should -BeFalse
    }

    It 'installs only the missing components, then verifies and writes the activation script' {
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Sdk='Missing';Native='Missing';Workflows='Missing'}) {$true}
        $report.Error|Should -BeNullOrEmpty
        $report.State|Should -BeExactly 'Ready'
        $report.Actions|Should -HaveCount 0
        Should -Invoke Install-DevelopmentSdk -ModuleName DevelopmentWorkstation -Exactly 1
        Should -Invoke Install-DevelopmentNativeTools -ModuleName DevelopmentWorkstation -Exactly 1
        Should -Invoke Install-DevelopmentWrkflw -ModuleName DevelopmentWorkstation -Exactly 1
        Should -Invoke Install-DevelopmentGit -ModuleName DevelopmentWorkstation -Exactly 0
        Should -Invoke Install-DevelopmentEditor -ModuleName DevelopmentWorkstation -Exactly 0
        Should -Invoke Install-DevelopmentPackages -ModuleName DevelopmentWorkstation -Exactly 0
        Should -Invoke Initialize-DevelopmentPodman -ModuleName DevelopmentWorkstation -Exactly 0
        Should -Invoke Install-DevelopmentExtensions -ModuleName DevelopmentWorkstation -Exactly 1
        $script=[IO.File]::ReadAllText($report.ActivationScript)
        $report.ActivationScript|Should -BeExactly ([IO.Path]::Combine($install,'Activate-DevelopmentEnvironment.ps1'))
        $script|Should -Match ([regex]::Escape('$env:DOTNET_ROOT = '''+[IO.Path]::Combine($install,'dotnet')+''''))
        $script|Should -Match ([regex]::Escape('$env:DOTNET_ROOT_X64 = $env:DOTNET_ROOT'))
        $script|Should -Match ([regex]::Escape('$env:PATH = '''+$script:gitDirectory+''''))
        $script|Should -Not -Match 'CONTAINER_CONNECTION'
    }

    It 'installs a compatible Git when the system packages did not supply one' {
        $script:after.Git.State='Missing'
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Git='Missing'}) {$true}
        Should -Invoke Install-DevelopmentGit -ModuleName DevelopmentWorkstation -Exactly 1
        $report.State|Should -BeExactly 'Failed'
        $report.Error|Should -BeExactly 'WorkstationVerificationFailed: Git'
    }

    It 'names every component that is still missing after the installation' {
        $script:after.Git.State='Missing';$script:after.Native.State='Missing'
        (Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Git='Missing'}) {$true}).Error|Should -BeExactly 'WorkstationVerificationFailed: Git, Native'
    }

    It 'needs no wrkflw artifact when the workflow component is not to be installed' {
        $script:spec.Wrkflw.Artifact=$null
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Sdk='Missing'}) {$true}
        $report.Error|Should -BeNullOrEmpty
        Should -Invoke Install-DevelopmentSdk -ModuleName DevelopmentWorkstation -Exactly 1
    }

    It 'installs system packages only on Linux, and only when some are missing' {
        $null=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{System='Missing'}) {$true}
        $null=Invoke-DevelopmentProvisioning (& $script:plan $script:debian) (& $script:state @{Sdk='Missing'}) {$true}
        Should -Invoke Install-DevelopmentPackages -ModuleName DevelopmentWorkstation -Exactly 0
    }

    It 'installs the <Expected> packages when <Skipped> is skipped' -ForEach @(
        @{Skipped=@('Native');Expected=@('System','Containers')}
        @{Skipped=@('Containers');Expected=@('System','Native')}
        @{Skipped=@('Native','Containers');Expected=@('System')}
    ) {
        # Not named after the parameter: variable names ignore case, and the filter would compare it with itself.
        $wanted=@($Expected|ForEach-Object {Get-DevelopmentPackages $script:debian $_}) -join ' '
        $null=Invoke-DevelopmentProvisioning (& $script:plan $script:debian $Skipped) (& $script:state @{System='Missing'}) {$true}
        Should -Invoke Install-DevelopmentPackages -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {($Packages -join ' ') -ceq $wanted}
    }

    It 'leaves Podman alone when containers are skipped, even with a named machine' {
        $named=New-DevelopmentPlan -Target $script:windows -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -Skipped @('Containers') -PodmanMachineName 'dev'
        $null=Invoke-DevelopmentProvisioning $named (& $script:state @{Sdk='Missing';Containers='Excluded'}) {$true}
        Should -Invoke Initialize-DevelopmentPodman -ModuleName DevelopmentWorkstation -Exactly 0
    }

    It 'installs the Linux system recipe with native and container packages unless skipped' {
        $script:spec.Wrkflw.Artifact=[pscustomobject]@{Rid='linux-x64'}
        $null=Invoke-DevelopmentProvisioning (& $script:plan $script:debian @('Containers')) (& $script:state @{System='Missing'}) {$true}
        Should -Invoke Install-DevelopmentPackages -ModuleName DevelopmentWorkstation -Exactly 1 -ParameterFilter {$Packages -ccontains 'build-essential' -and $Packages -cnotcontains 'podman' -and $Packages -ccontains 'git'}
    }

    It 'prepares Podman when containers are missing or a machine is named, and reports a pending restart' {
        Mock Initialize-DevelopmentPodman -ModuleName DevelopmentWorkstation {$true}
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Containers='Missing'}) {$true}
        $report.RestartRequired|Should -BeTrue
        $report.State|Should -BeExactly 'RestartRequired'
        $named=New-DevelopmentPlan -Target $script:windows -WorkspaceRoot $TestDrive -InstallRoot $install -Specification $script:spec -PodmanMachineName 'dev'
        $null=Invoke-DevelopmentProvisioning $named (& $script:state @{Sdk='Missing'}) {$true}
        Should -Invoke Initialize-DevelopmentPodman -ModuleName DevelopmentWorkstation -Exactly 2
    }

    It 'fails before any download when wrkflw has no reviewed artifact' {
        $script:spec.Wrkflw.Artifact=$null
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Workflows='Missing'}) {$true}
        $report.State|Should -BeExactly 'Failed'
        $report.Error|Should -BeLike 'WorkstationWrkflwArtifactUnavailable: win-x64*'
        Test-Path -LiteralPath $install|Should -BeFalse
    }

    It 'reports an installer error as Failed instead of throwing' {
        Mock Install-DevelopmentSdk -ModuleName DevelopmentWorkstation {throw 'WorkstationDownloadDigestMismatch'}
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Sdk='Missing'}) {$true}
        $report.State|Should -BeExactly 'Failed'
        $report.Error|Should -BeExactly 'WorkstationDownloadDigestMismatch'
    }

    It 'skips extensions when the editor is still missing' {
        $script:after.Editor.State='Missing'
        $report=Invoke-DevelopmentProvisioning (& $script:plan) (& $script:state @{Editor='Missing'}) {$true}
        Should -Invoke Install-DevelopmentEditor -ModuleName DevelopmentWorkstation -Exactly 1
        Should -Invoke Install-DevelopmentExtensions -ModuleName DevelopmentWorkstation -Exactly 0
        foreach($name in 'Install-DevelopmentSdk','Install-DevelopmentNativeTools','Install-DevelopmentWrkflw'){
            Should -Invoke $name -ModuleName DevelopmentWorkstation -Exactly 0 -Because 'only the editor is missing'
        }
        $report.Error|Should -BeExactly 'WorkstationVerificationFailed: Editor'
    }
}

Describe 'Workstation installation in process' {
    BeforeAll {
        $script:recorded=[Collections.Generic.List[string]]::new()
        # Time limit of every recorded command and download, and the candidate paths of every application searched.
        $script:limits=@{}
        $script:candidates=[Collections.Generic.List[string]]::new()
        # A plan whose specification names every artifact; the doubles replace downloads, extraction and native commands.
        function New-InstallPlan($Target,[string]$Root=[IO.Path]::Combine($TestDrive,'install-'+[guid]::NewGuid().ToString('N')),[bool]$Insiders=$false) {
            $spec=[pscustomobject]@{
                SdkVersion='10.0.100';SdkUrl='https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.100/sdk.zip';SdkHash=$script:hash128;PowerShellFramework=$null
                Zig=[pscustomobject]@{Url='https://ziglang.org/download/0.14.0/zig-x86_64-0.14.0.zip';SHA256=$script:hash64}
                GitVersion='2.50.1';GitSource=[pscustomobject]@{URL='https://codeload.github.com/git/git/tar.gz/refs/tags/v2.50.1';SHA256=$script:hash64}
                WindowsGit=[pscustomobject]@{Url='https://github.com/git-for-windows/git/releases/download/v2.50.1/MinGit.zip';SHA256=$script:hash64}
                Wrkflw=[pscustomobject]@{Version='0.7.0';Artifact=[pscustomobject]@{Url='https://github.com/bahdotsh/wrkflw/releases/download/v0.7.0/wrkflw-x86_64-pc-windows-msvc.zip';SHA256=$script:hash64}}
            }
            New-DevelopmentPlan -Target $Target -WorkspaceRoot $TestDrive -InstallRoot $Root -Specification $spec -Insiders $Insiders
        }
        $script:installDoubles=@{
            'Get-DevelopmentArchive'={param($Url,$Digest,$Destination,$Algorithm) $script:recorded.Add("archive $Destination $Algorithm");$Destination}
            'Expand-DevelopmentArchive'={param($Archive,$Destination,$StripComponents) $script:recorded.Add("expand $Destination $StripComponents")}
            'Invoke-DevelopmentCommand'={param($FilePath,$Arguments,$WorkingDirectory,[switch]$Capture,[switch]$AllowFailure,$TimeoutSeconds) $line="$FilePath $($Arguments -join ' ')";$script:recorded.Add($line);$script:limits[$line]=$TimeoutSeconds;[pscustomobject]@{Outcome='Success';ExitCode=0;Lines=@();Diagnostics=@()}}
            'Install-DevelopmentPackages'={param($Target,$Packages) $script:recorded.Add('packages '+($Packages -join ' '))}
            'Invoke-WebRequest'={param($Uri,$OutFile,$TimeoutSec) $script:recorded.Add("download $Uri");$script:limits["download $Uri"]=$TimeoutSec;$script:recorded.Add("to $OutFile")}
        }
    }

    BeforeEach {$script:recorded.Clear();$script:limits.Clear();$script:candidates.Clear()}

    Context 'host' {
        It 'rejects an emulated PowerShell process and names the native architecture' {
            {& $script:workstation {Get-DevelopmentNativeArchitecture -Process X64 -System Arm64}}|Should -Throw 'WorkstationRequiresNativePowerShell'
            & $script:workstation {Get-DevelopmentNativeArchitecture -Process Arm64 -System Arm64}|Should -BeExactly 'arm64'
            & $script:workstation {Get-DevelopmentNativeArchitecture}|Should -BeIn @('x64','arm64','x86','arm')
        }

        It 'reads the os-release file of a Linux host and rejects another operating system' {
            $release=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'os-release')) "ID=ubuntu`nVERSION_ID=`"24.04`"`n"
            & $script:workstation {Get-DevelopmentOsReleasePath}|Should -BeExactly '/etc/os-release'
            $script:osRelease=$release
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles @{'Get-DevelopmentOsReleasePath'={$script:osRelease}} -Action {
                $linux=Invoke-QuietTestAsPlatform -Module $script:workstation -Platform Linux -ScriptBlock {Get-DevelopmentHost -Architecture arm64}
                $linux.Rid|Should -BeExactly 'linux-arm64'
                $linux.Manager|Should -BeExactly 'apt-get'
                {Invoke-QuietTestAsPlatform -Module $script:workstation -Platform MacOS -ScriptBlock {Get-DevelopmentHost -Architecture x64}}|Should -Throw 'WorkstationOperatingSystemUnsupported: Unsupported'
            }
        }

        It 'refuses a Vagrant version that does not fit a version number' {
            Test-DevelopmentVagrantVersion 'Vagrant 99999999999.0.0'|Should -BeExactly $false
        }

        It 'reads the current account' {& $script:workstation {Get-DevelopmentUserName}|Should -BeExactly ([Environment]::UserName)}

        It 'returns the Windows build and the elevation of the current user where Windows answers' {
            & $script:workstation {Get-DevelopmentWindowsBuild}|Should -BeOfType [int]
            if($IsWindows){& $script:workstation {Test-DevelopmentAdministrator}|Should -BeOfType [bool]}
            else{{& $script:workstation {Test-DevelopmentAdministrator}}|Should -Throw}
        }
    }

    Context 'editor inventory' {
        BeforeEach {
            $script:editorFile=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'editor-'+[guid]::NewGuid().ToString('N'),'Code.exe')) 'editor'
            $script:extensionsText='[{"identifier":{"id":"ms-vscode.powershell"}},{"identifier":{"id":"ms-dotnettools.csharp"}}]'
            $script:inventoryDoubles=@{
                'Find-DevelopmentApplication'={param($Name,$Candidates) $script:recorded.Add("find $Name");$script:candidates.Add("$Name|"+($Candidates -join '|'));if($Name -in @('Code.exe','code-insiders')){$script:editorFile}}
                'Invoke-DevelopmentCommand'={param($FilePath,$Arguments,$WorkingDirectory,[switch]$Capture,[switch]$AllowFailure) $script:recorded.Add("$FilePath $($Arguments -join ' ')");[pscustomobject]@{Outcome='Success';ExitCode=0;Lines=@('1.99.0','commit');Diagnostics=@()}}
                'Test-Path'={param($LiteralPath,$PathType) if($LiteralPath -like '*extensions.json'){$script:recorded.Add("probe $LiteralPath");return $null -ne $script:extensionsText};Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath}
                'Get-Content'={param($LiteralPath,[switch]$Raw,$Encoding) if($LiteralPath -like '*extensions.json'){$script:recorded.Add("read $LiteralPath");return $script:extensionsText};Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw}
                'Write-Verbose'={param($Message) $script:recorded.Add("verbose $Message")}
            }
            $script:editorOnly={param($Target,[bool]$Insiders) $plan=New-InstallPlan $Target -Insiders $Insiders;$plan.Skipped=@('Sdk','Git','Native','Profilers','Containers','Workflows','System');$plan}
        }

        It 'finds the Windows editor of the selected channel and lists its missing extensions' {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:inventoryDoubles -Action {
                $script:inventory=Get-DevelopmentInventory (& $script:editorOnly $script:windows $false)
            }
            $script:inventory.Editor.State|Should -BeExactly 'Ready'
            $script:inventory.Editor.Path|Should -BeExactly $script:editorFile
            $script:inventory.Editor.Detail|Should -BeExactly 'Missing extensions: ms-vscode-remote.remote-containers, ms-vscode-remote.remote-wsl'
            $script:candidates|Should -Contain ('Code.exe|'+[IO.Path]::Combine($env:LOCALAPPDATA,'Programs/Microsoft VS Code/Code.exe')+'|'+[IO.Path]::Combine($env:ProgramFiles,'Microsoft VS Code/Code.exe'))
            $script:recorded|Should -Contain ('probe '+[IO.Path]::Combine($HOME,'.vscode/extensions/extensions.json'))
        }

        It 'reports no detail when every extension is installed' {
            $script:extensionsText=ConvertTo-Json @(foreach($id in 'ms-vscode.powershell','ms-dotnettools.csharp','ms-vscode-remote.remote-containers','ms-vscode-remote.remote-wsl'){@{identifier=@{id=$id}}}) -Depth 4
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:inventoryDoubles -Action {
                $script:inventory=Get-DevelopmentInventory (& $script:editorOnly $script:windows $false)
            }
            $script:inventory.Editor.State|Should -BeExactly 'Ready'
            $script:inventory.Editor.Detail|Should -BeNullOrEmpty
        }

        It 'reads no extension inventory where the editor has not written one' {
            $script:extensionsText=$null
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:inventoryDoubles -Action {
                $script:inventory=Get-DevelopmentInventory (& $script:editorOnly $script:windows $false)
            }
            $script:inventory.Editor.Detail|Should -BeExactly 'Missing extensions: ms-dotnettools.csharp, ms-vscode-remote.remote-containers, ms-vscode-remote.remote-wsl, ms-vscode.PowerShell'
            @($script:recorded|Where-Object {$_ -clike 'read *'})|Should -HaveCount 0
        }

        It 'looks for the Windows Insiders editor and the Linux stable CLI of their channel' {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:inventoryDoubles -Action {
                $script:windowsInsiders=Get-DevelopmentInventory (& $script:editorOnly $script:windows $true)
                $script:linuxStable=Get-DevelopmentInventory (& $script:editorOnly $script:debian $false)
            }
            $script:candidates|Should -Contain ('Code - Insiders.exe|'+[IO.Path]::Combine($env:LOCALAPPDATA,'Programs/Microsoft VS Code Insiders/Code - Insiders.exe')+'|'+[IO.Path]::Combine($env:ProgramFiles,'Microsoft VS Code Insiders/Code - Insiders.exe'))
            $script:recorded|Should -Contain 'find code'
            foreach($editor in $script:windowsInsiders.Editor,$script:linuxStable.Editor){
                $editor.State|Should -BeExactly 'Missing'
                $editor.Detail|Should -BeNullOrEmpty -Because 'the extensions of an absent editor are not listed'
            }
            @($script:recorded|Where-Object {$_ -clike '*--no-sandbox'})|Should -HaveCount 0 -Because 'an absent editor is not run'
        }

        It 'checks that the Linux Insiders CLI runs and ignores an unreadable extension inventory' {
            $script:extensionsText='not json'
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:inventoryDoubles -Action {
                $script:inventory=Get-DevelopmentInventory (& $script:editorOnly $script:debian $true)
            }
            $script:inventory.Editor.Version|Should -BeExactly '1.99.0'
            $script:inventory.Editor.Detail|Should -BeLike 'Missing extensions: ms-dotnettools.csharp, *'
            $script:recorded|Should -Contain ('read '+[IO.Path]::Combine($HOME,'.vscode-insiders/extensions/extensions.json'))
            @($script:recorded|Where-Object {$_ -clike 'verbose Ignored cleanup or optional metadata error: ?*'})|Should -HaveCount 1
        }
    }

    Context 'archives' {
        BeforeEach {
            $script:payload=[Text.Encoding]::UTF8.GetBytes('archive payload')
            $script:digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:payload))
            $script:archiveDoubles=@{'Invoke-WebRequest'={param($Uri,$OutFile,$TimeoutSec) $script:downloads++;$script:recorded.Add($OutFile);$script:limits.download=$TimeoutSec;[IO.File]::WriteAllBytes($OutFile,$script:payload)}}
            $script:downloads=0
            $script:archive=[IO.Path]::Combine($TestDrive,'archives-'+[guid]::NewGuid().ToString('N'),'tool.zip')
        }

        It 'downloads a verified archive once, then reuses the cached file' {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:archiveDoubles -Action {
                & $script:workstation {param($Path,$Digest) Get-DevelopmentArchive 'https://ziglang.org/download/tool.zip' $Digest $Path} $script:archive $script:digest|Should -BeExactly $script:archive
                & $script:workstation {param($Path,$Digest) Get-DevelopmentArchive 'https://ziglang.org/download/tool.zip' $Digest.ToLowerInvariant() $Path} $script:archive $script:digest|Should -BeExactly $script:archive
            }
            $script:downloads|Should -Be 1
            $script:limits.download|Should -Be 600
            $script:recorded[0]|Should -MatchExactly ('\A'+[regex]::Escape($script:archive)+'\.partial-[0-9a-f]{32}\z')
            @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($script:archive))).Name|Should -BeExactly 'tool.zip' -Because 'the partial file is gone'
        }

        It 'downloads a <Algorithm> archive whose digest is written in lower case' -ForEach @(@{Algorithm='SHA256'},@{Algorithm='SHA512'},@{Algorithm='sha512'}) {
            $digest=[Convert]::ToHexStringLower([Security.Cryptography.CryptographicOperations]::HashData([Security.Cryptography.HashAlgorithmName]::new($Algorithm.ToUpperInvariant()),$script:payload))
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:archiveDoubles -Action {
                & $script:workstation {param($Digest,$Path,$Algorithm) Get-DevelopmentArchive 'https://ziglang.org/download/tool.zip' $Digest $Path $Algorithm} $digest $script:archive $Algorithm|Should -BeExactly $script:archive
            }
            [IO.File]::ReadAllBytes($script:archive)|Should -Be $script:payload
        }

        It 'refuses <Name>' -ForEach @(
            @{Name='a scheme in upper case';Url='HTTPS://ziglang.org/download/tool.zip';Digest=('a'*64);Algorithm='SHA256';Expected='WorkstationArtifactIdentityInvalid'}
            @{Name='an unreviewed host';Url='https://example.com/tool.zip';Digest=('a'*64);Algorithm='SHA256';Expected='WorkstationArtifactIdentityInvalid'}
            @{Name='a SHA-256 digest for SHA-512';Url='https://ziglang.org/download/tool.zip';Digest=('a'*64);Algorithm='SHA512';Expected='WorkstationArtifactIdentityInvalid'}
            @{Name='a download with another digest';Url='https://ziglang.org/download/tool.zip';Digest=('a'*64);Algorithm='SHA256';Expected='WorkstationDownloadDigestMismatch'}
        ) {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:archiveDoubles -Action {
                {& $script:workstation {param($Url,$Digest,$Path,$Algorithm) Get-DevelopmentArchive $Url $Digest $Path $Algorithm} $Url $Digest $script:archive $Algorithm}|Should -Throw $Expected
            }
            @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($script:archive)) -ErrorAction SilentlyContinue).Count|Should -Be 0
        }

        It 'refuses a cached archive whose digest changed' {
            $null=New-QuietTestFile $script:archive 'tampered'
            {& $script:workstation {param($Path,$Digest) Get-DevelopmentArchive 'https://ziglang.org/download/tool.zip' $Digest $Path} $script:archive $script:digest}|Should -Throw 'WorkstationCacheDigestMismatch'
        }

        It 'extracts a zip archive itself and a tarball through tar' {
            $source=[IO.Path]::Combine($TestDrive,'zip-source-'+[guid]::NewGuid().ToString('N'))
            $null=New-QuietTestFile ([IO.Path]::Combine($source,'bin','tool.txt')) 'tool'
            $zip=$source+'.zip'
            [IO.Compression.ZipFile]::CreateFromDirectory($source,$zip)
            $destination=[IO.Path]::Combine($TestDrive,'zip-target-'+[guid]::NewGuid().ToString('N'))
            & $script:workstation {param($Archive,$Destination) Expand-DevelopmentArchive $Archive $Destination} $zip $destination
            [IO.File]::ReadAllText([IO.Path]::Combine($destination,'bin','tool.txt'))|Should -BeExactly 'tool'
            $null=New-QuietTestFile ([IO.Path]::Combine($destination,'bin','tool.txt')) 'older'
            & $script:workstation {param($Archive,$Destination) Expand-DevelopmentArchive $Archive $Destination} $zip $destination
            [IO.File]::ReadAllText([IO.Path]::Combine($destination,'bin','tool.txt'))|Should -BeExactly 'tool' -Because 'a second extraction replaces the files'
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles @{'Invoke-DevelopmentCommand'=$script:installDoubles['Invoke-DevelopmentCommand']} -Action {
                & $script:workstation {param($Destination) Expand-DevelopmentArchive 'tool.tar.gz' $Destination 1; Expand-DevelopmentArchive 'tool.tar.gz' $Destination} $destination
            }
            $script:recorded|Should -Be @("tar -xf tool.tar.gz -C $destination --strip-components=1","tar -xf tool.tar.gz -C $destination")
        }
    }

    Context 'installers' {
        It 'installs packages through <Manager> as root, and with sudo for any other account' -ForEach @(
            @{Manager='apt-get';Expected=@('apt-get update','apt-get install -y --no-install-recommends git curl')}
            @{Manager='dnf';Expected=@('dnf install -y --setopt=install_weak_deps=False git curl')}
            @{Manager='apk';Expected=@('apk add --no-cache git curl')}
        ) {
            $doubles=@{'Get-DevelopmentUserName'={$script:account};'Find-DevelopmentApplication'={param($Name) $script:candidates.Add($Name);'/usr/bin/sudo'};'Invoke-DevelopmentCommand'=$script:installDoubles['Invoke-DevelopmentCommand']}
            foreach($account in 'root','alice','Root'){
                $script:account=$account;$script:recorded.Clear();$script:candidates.Clear()
                Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $doubles -Action {
                    & $script:workstation {param($Manager) Install-DevelopmentPackages ([pscustomobject]@{Manager=$Manager}) @('git','curl','git')} $Manager
                }
                if($account -ceq 'root'){$script:recorded|Should -BeExactly $Expected;$script:candidates|Should -HaveCount 0}
                else{$script:recorded|Should -BeExactly @($Expected|ForEach-Object {"sudo -n $_"}) -Because $account;$script:candidates|Should -BeExactly @('sudo')}
            }
        }

        It 'needs root or sudo for system packages' {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles @{'Get-DevelopmentUserName'={'alice'};'Find-DevelopmentApplication'={param($Name)}} -Action {
                {& $script:workstation {Install-DevelopmentPackages ([pscustomobject]@{Manager='apk'}) @('git')}}|Should -Throw 'WorkstationNeedsRootOrSudo*'
            }
        }

        It 'installs the SDK and copies the PowerShell framework beside it' {
            $plan=New-InstallPlan $script:alpine
            $framework=[IO.Path]::Combine($TestDrive,'framework-'+[guid]::NewGuid().ToString('N'))
            $null=New-QuietTestFile ([IO.Path]::Combine($framework,'System.Runtime.dll')) 'runtime'
            $plan.Specification.PowerShellFramework=[pscustomobject]@{Name='Microsoft.NETCore.App';Version='10.0.1';Directory=$framework}
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {& $script:workstation {param($Plan) Install-DevelopmentSdk $Plan} $plan}
            $script:recorded|Should -BeExactly @('archive '+[IO.Path]::Combine($plan.InstallRoot,'downloads/sdk-10.0.100-linux-musl-x64.tar.gz')+' SHA512';'expand '+[IO.Path]::Combine($plan.InstallRoot,'dotnet')+' ')
            [IO.File]::Exists([IO.Path]::Combine($plan.InstallRoot,'dotnet','shared','Microsoft.NETCore.App','10.0.1','System.Runtime.dll'))|Should -BeTrue
        }

        It 'installs the Windows SDK from its zip archive, without a framework to copy' {
            $plan=New-InstallPlan $script:windows
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {& $script:workstation {param($Plan) Install-DevelopmentSdk $Plan} $plan}
            $script:recorded|Should -BeExactly @('archive '+[IO.Path]::Combine($plan.InstallRoot,'downloads/sdk-10.0.100-win-x64.zip')+' SHA512';'expand '+[IO.Path]::Combine($plan.InstallRoot,'dotnet')+' ')
            Test-Path -LiteralPath ([IO.Path]::Combine($plan.InstallRoot,'dotnet','shared'))|Should -BeFalse
        }

        It 'unpacks Git for Windows and builds Git from source elsewhere' {
            $windowsPlan=New-InstallPlan $script:windows;$linuxPlan=New-InstallPlan $script:debian
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {
                & $script:workstation {param($Plan) Install-DevelopmentGit $Plan} $windowsPlan
                $script:windowsSteps=@($script:recorded);$script:recorded.Clear()
                & $script:workstation {param($Plan) Install-DevelopmentGit $Plan} $linuxPlan
            }
            $script:windowsSteps|Should -BeExactly @('archive '+[IO.Path]::Combine($windowsPlan.InstallRoot,'downloads/git-2.50.1-x64.zip')+' ';'expand '+[IO.Path]::Combine($windowsPlan.InstallRoot,'git')+' ')
            $source=[IO.Path]::Combine($linuxPlan.InstallRoot,'sources/git-2.50.1')
            $make="make -C $source -j2 prefix=$([IO.Path]::Combine($linuxPlan.InstallRoot,'git')) NO_RUST=YesPlease NO_TCLTK=YesPlease NO_GETTEXT=YesPlease NO_INSTALL_HARDLINKS=YesPlease NO_REGEX=NeedsStartEnd CFLAGS=-std=gnu11 -O2 all install"
            $script:recorded|Should -BeExactly @(
                'packages '+((Get-DevelopmentPackages $script:debian Native) -join ' ')
                'archive '+[IO.Path]::Combine($linuxPlan.InstallRoot,'downloads/git-2.50.1.tar.gz')+' '
                "expand $source 1"
                $make
            )
            $script:limits[$make]|Should -Be 3600
        }

        It 'installs Zig from its only top-level Windows directory, and refuses <Refused>' -ForEach @(
            @{Refused='an archive without one';Layout=@()}
            @{Refused='two of them';Layout=@('first/zig.exe','second/zig.exe')}
            @{Refused='one without zig.exe';Layout=@('zig-windows/readme.txt')}
        ) {
            $plan=New-InstallPlan $script:windows
            $script:zigLayout=@('zig-windows/zig.exe')
            $doubles=$script:installDoubles.Clone()
            $doubles['Expand-DevelopmentArchive']={param($Archive,$Destination,$StripComponents)
                $script:recorded.Add("expand $Destination")
                [void][IO.Directory]::CreateDirectory($Destination)
                foreach($file in $script:zigLayout){$null=New-QuietTestFile ([IO.Path]::Combine($Destination,$file)) 'zig'}}
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $doubles -Action {
                & $script:workstation {param($Plan) Install-DevelopmentNativeTools $Plan} $plan
                [IO.File]::Exists([IO.Path]::Combine($plan.InstallRoot,'zig','zig.exe'))|Should -BeTrue
                $script:zigLayout=$Layout
                {& $script:workstation {param($Plan) Install-DevelopmentNativeTools $Plan} $plan}|Should -Throw 'WorkstationZigArchiveLayoutInvalid'
            }
            $script:recorded[0]|Should -BeExactly ('archive '+[IO.Path]::Combine($plan.InstallRoot,'downloads/zig-x86_64-0.14.0.zip')+' ')
            $script:recorded[1]|Should -MatchExactly ('\A'+[regex]::Escape('expand '+[IO.Path]::Combine($plan.InstallRoot,'extract/zig-'))+'[0-9a-f]{32}\z') -Because 'every extraction gets its own directory'
        }

        It 'extracts the Linux Zig archive in place, without its top-level directory' {
            $plan=New-InstallPlan $script:debian
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {& $script:workstation {param($Plan) Install-DevelopmentNativeTools $Plan} $plan}
            $script:recorded[1]|Should -BeExactly ('expand '+[IO.Path]::Combine($plan.InstallRoot,'zig')+' 1')
        }

        It 'installs the reviewed wrkflw archive and refuses a host without one' {
            $plan=New-InstallPlan $script:windows
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {
                & $script:workstation {param($Plan) Install-DevelopmentWrkflw $Plan} $plan
                $script:recorded|Should -BeExactly @('archive '+[IO.Path]::Combine($plan.InstallRoot,'downloads','wrkflw-0.7.0-wrkflw-x86_64-pc-windows-msvc.zip')+' ';'expand '+[IO.Path]::Combine($plan.InstallRoot,'wrkflw')+' ')
                $plan.Specification.Wrkflw.Artifact=$null
                {& $script:workstation {param($Plan) Install-DevelopmentWrkflw $Plan} $plan}|Should -Throw 'WorkstationWrkflwArtifactUnavailable: win-x64'
            }
        }

        It 'installs the <Id> editor on Windows through winget' -ForEach @(@{Id='Microsoft.VisualStudioCode';Insiders=$false},@{Id='Microsoft.VisualStudioCode.Insiders';Insiders=$true}) {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {& $script:workstation {param($Plan) Install-DevelopmentEditor $Plan} (New-InstallPlan $script:windows -Insiders $Insiders)}
            $script:recorded|Should -BeExactly @("winget install --exact --id $Id --source winget --scope user --silent --accept-package-agreements --accept-source-agreements --disable-interactivity")
        }

        It 'downloads the editor package <Package> for Linux and installs it' -ForEach @(
            @{Distribution='debian';Architecture='x64';Insiders=$false;Url='https://update.code.visualstudio.com/latest/linux-deb-x64/stable';Package='vscode-stable-x64.deb'}
            @{Distribution='fedora';Architecture='arm64';Insiders=$true;Url='https://update.code.visualstudio.com/latest/linux-rpm-arm64/insider';Package='vscode-insider-arm64.rpm'}
        ) {
            $version=@{debian='12';fedora='43'}[$Distribution]
            $plan=New-InstallPlan (Get-DevelopmentHost -OperatingSystem Linux -Architecture $Architecture -OsReleaseText "ID=$Distribution`nVERSION_ID=$version`n") -Insiders $Insiders
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:installDoubles -Action {& $script:workstation {param($Plan) Install-DevelopmentEditor $Plan} $plan}
            $file=[IO.Path]::Combine($plan.InstallRoot,"downloads/$Package")
            $script:recorded|Should -BeExactly @("download $Url","to $file","packages $file")
            $script:limits["download $Url"]|Should -Be 300
        }
        It 'synchronizes the editor extensions through the workspace script' {
            $marker=[IO.Path]::Combine($TestDrive,'extensions-synced')
            $null=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'scripts','Sync-DevelopmentEditorExtensions.ps1')) ("param([switch]`$Insiders,`$EditorPath,`$Path,`$AdditionalExtension,[switch]`$Update)`n[IO.File]::WriteAllText('"+$marker.Replace("'","''")+"',(`$EditorPath+'|'+(`$AdditionalExtension -join ',')+'|'+`$Update))")
            & $script:workstation {param($Plan) Install-DevelopmentExtensions $Plan 'C:\editor\code.cmd'} (New-InstallPlan $script:windows)
            [IO.File]::ReadAllText($marker)|Should -BeLike 'C:\editor\code.cmd|ms-dotnettools.csharp,*|True'
        }

        It 'writes the selected Podman connection into the activation script' {
            $plan=New-InstallPlan $script:windows
            [void][IO.Directory]::CreateDirectory($plan.InstallRoot)
            $plan|Add-Member -NotePropertyName PodmanConnection -NotePropertyValue "dev's machine"
            $inventory=[ordered]@{};foreach($name in 'Sdk','Git','Native','Editor','Workflows'){$inventory[$name]=[pscustomobject]@{State='Missing';Path=$null}}
            $activation=& $script:workstation {param($Plan,$Inventory) Write-DevelopmentActivation $Plan $Inventory} $plan $inventory
            [IO.File]::ReadAllText($activation)|Should -Match ([regex]::Escape("`$env:CONTAINER_CONNECTION = 'dev''s machine'"))
        }

        It 'writes the exact <Name> activation script, without a byte order mark' -ForEach @(@{Name='Windows'},@{Name='Linux'}) {
            $target=if($Name -ceq 'Windows'){$script:windows}else{Get-DevelopmentHost -OperatingSystem Linux -Architecture arm64 -OsReleaseText "ID=debian`nVERSION_ID=13`n"}
            $plan=New-InstallPlan $target -Root ([IO.Path]::Combine($TestDrive,"it's-"+[guid]::NewGuid().ToString('N')))
            [void][IO.Directory]::CreateDirectory($plan.InstallRoot)
            # The SDK and Git share a directory, which is added to the path once.
            $inventory=[ordered]@{}
            foreach($entry in ([ordered]@{Sdk='shared/dotnet';Git='shared/git';Native='zig/zig';Editor='editor/code';Workflows='wrkflw/wrkflw'}).GetEnumerator()){
                $inventory[$entry.Key]=[pscustomobject]@{State='Ready';Path=[IO.Path]::Combine($plan.InstallRoot,[string]($entry.Value.Split('/')[0]),[string]($entry.Value.Split('/')[1]))}
            }
            $activation=& $script:workstation {param($Plan,$Inventory) Write-DevelopmentActivation $Plan $Inventory} $plan $inventory
            $activation|Should -BeExactly ([IO.Path]::Combine($plan.InstallRoot,'Activate-DevelopmentEnvironment.ps1'))
            $quoted={param([string[]]$Parts) "'"+[IO.Path]::Combine([string[]](@($plan.InstallRoot)+$Parts)).Replace("'","''")+"'"}
            $add={param([string]$Directory) "`$env:PATH = $Directory + [IO.Path]::PathSeparator + ((`$env:PATH -split [regex]::Escape([string][IO.Path]::PathSeparator) | Where-Object { `$_ -ne $Directory }) -join [IO.Path]::PathSeparator)"}
            $expected=@(
                '# Activate the verified Quietly development tools in this PowerShell session.'
                '$env:DOTNET_ROOT = '+(& $quoted 'shared')
                '$env:DOTNET_ROOT_'+$(if($Name -ceq 'Windows'){'X64'}else{'ARM64'})+' = $env:DOTNET_ROOT'
                & $add (& $quoted 'wrkflw')
                & $add $(if($Name -ceq 'Windows'){& $quoted 'editor','bin'}else{& $quoted 'editor'})
                & $add (& $quoted 'zig')
                & $add (& $quoted 'shared')
                '$env:QUIETLY_DEVELOPMENT_ZIG = '+(& $quoted 'zig','zig')
            ) -join "`n"
            [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($activation))|Should -BeExactly ([Text.Encoding]::Latin1.GetString([Text.Encoding]::UTF8.GetBytes($expected+"`n")))
        }

        It 'sets no variable for a tool that was found but is not ready' {
            $plan=New-InstallPlan $script:windows
            [void][IO.Directory]::CreateDirectory($plan.InstallRoot)
            $inventory=[ordered]@{};foreach($name in 'Sdk','Git','Native','Editor','Workflows'){$inventory[$name]=[pscustomobject]@{State='Missing';Path=$null}}
            foreach($name in 'Sdk','Native'){$inventory[$name].Path=[IO.Path]::Combine($plan.InstallRoot,$name,'tool')}
            $activation=& $script:workstation {param($Plan,$Inventory) Write-DevelopmentActivation $Plan $Inventory} $plan $inventory
            $lines=@([IO.File]::ReadAllLines($activation))
            $lines|Should -HaveCount 3 -Because 'only the two directories follow the comment'
            @($lines|Where-Object {$_ -clike '$env:PATH = *'})|Should -HaveCount 2
        }

        It 'initializes the profilers and installs the Linux container packages when they are missing' {
            $plan=New-InstallPlan $script:debian
            $marker=[IO.Path]::Combine($TestDrive,'profilers-initialized')
            $null=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'scripts','Initialize-Profilers.ps1')) ("param(`$OutputDirectory)`n[IO.File]::WriteAllText('"+$marker.Replace("'","''")+"',`$OutputDirectory)")
            $names='System','Sdk','Git','Editor','Native','Profilers','Containers','Workflows'
            $ready=[ordered]@{};foreach($name in $names){$ready[$name]=[pscustomobject]@{Name=$name;State='Ready';Version=$null;Path=$null;Detail=$null}}
            $initial=[ordered]@{};foreach($name in $names){$initial[$name]=[pscustomobject]@{Name=$name;State=$(if($name -in 'System','Profilers'){'Missing'}else{'Ready'});Version=$null;Path=$null;Detail=$null}}
            $script:readyInventory=$ready
            $doubles=@{
                'Install-DevelopmentPackages'=$script:installDoubles['Install-DevelopmentPackages']
                'Get-DevelopmentInventory'={param($Plan) $script:readyInventory}
                'Install-DevelopmentExtensions'={param($Plan,$EditorPath)}
                'Write-DevelopmentActivation'={param($Plan,$Inventory) 'activation.ps1'}
            }
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $doubles -Action {$script:report=Invoke-DevelopmentProvisioning $plan $initial {$true}}
            $script:report.State|Should -BeExactly 'Ready'
            $script:recorded[0]|Should -Match 'podman'
            [IO.File]::ReadAllText($marker)|Should -BeExactly ([IO.Path]::Combine($plan.InstallRoot,'profilers'))
        }
    }

    Context 'Podman on Windows' {
        BeforeEach {
            $script:build=26100;$script:administrator=$false
            $script:apps=@{podman='C:\podman\podman.exe';'wsl.exe'='C:\Windows\wsl.exe'}
            $script:answers=@{
                'podman machine list --format json'=@{Outcome='Success';Lines=@('[]')}
                'podman machine inspect quietly-development --format json'=@{Outcome='Success';Lines=@('[{"State":"stopped"}]')}
                'podman system connection list --format json'=@{Outcome='Success';Lines=@('[{"Name":"quietly-development"}]')}
                'wsl --install --no-distribution --no-launch'=@{Outcome='Success';Lines=@();ExitCode=3010}
            }
            $script:podmanDoubles=@{
                'Get-DevelopmentWindowsBuild'={$script:build}
                'Test-DevelopmentAdministrator'={$script:administrator}
                'Find-DevelopmentApplication'={param($Name,$Candidates) $script:candidates.Add("$Name|"+($Candidates -join '|'));$script:apps[$Name]}
                'Invoke-DevelopmentCommand'={param($FilePath,$Arguments,$WorkingDirectory,[switch]$Capture,[switch]$AllowFailure)
                    $key=[IO.Path]::GetFileNameWithoutExtension($FilePath.Replace('\','/'))+' '+($Arguments -join ' ')
                    $script:recorded.Add($key)
                    $answer=if($script:answers.ContainsKey($key)){$script:answers[$key]}else{@{Outcome='Success';Lines=@()}}
                    [pscustomobject]@{Outcome=$answer.Outcome;ExitCode=$(if($answer.ContainsKey('ExitCode')){$answer.ExitCode}else{0});Lines=@($answer.Lines);Diagnostics=@()}}
            }
            $script:podmanPlan=New-InstallPlan $script:windows
        }

        It 'creates, starts and selects the default machine without a restart' {
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:podmanDoubles -Action {$script:restart=& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan}
            $script:restart|Should -BeExactly $false
            $script:recorded|Should -BeExactly @(
                'wsl --status'
                'podman machine list --format json'
                'podman machine init --memory 6144 quietly-development'
                'podman machine inspect quietly-development --format json'
                'podman machine start quietly-development --update-connection=false'
                'podman system connection list --format json'
                'podman --connection quietly-development info --format json'
            )
            $script:candidates[0]|Should -BeExactly ('podman|'+[IO.Path]::Combine($env:LOCALAPPDATA,'Programs/Podman/podman.exe')+'|'+[IO.Path]::Combine($env:ProgramFiles,'RedHat/Podman/podman.exe'))
            $script:podmanPlan.PodmanConnection|Should -BeExactly 'quietly-development'
        }

        It 'accepts the first Windows 11 build, answers of several lines, and starts a machine whose state is not exactly running' {
            $script:build=22000
            $script:answers['podman machine list --format json']=@{Outcome='Success';Lines=@('[','{"Name":"work","Default":true}',']','')}
            $script:answers['podman machine inspect work --format json']=@{Outcome='Success';Lines=@('[','{"State":"Running"}',']','')}
            $script:answers['podman system connection list --format json']=@{Outcome='Success';Lines=@('[','{"Name":"work"}',']','')}
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:podmanDoubles -Action {$null=& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan}
            $script:recorded|Should -Contain 'podman machine start work --update-connection=false'
            $script:podmanPlan.PodmanConnection|Should -BeExactly 'work'
        }

        It 'asks for a restart when the WSL installation ends with exit code 0' {
            $script:administrator=$true;$script:answers['wsl --status']=@{Outcome='Failed';Lines=@()};$script:answers['wsl --install --no-distribution --no-launch'].ExitCode=0
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:podmanDoubles -Action {& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan|Should -BeExactly $true}
        }

        It 'reuses the existing default machine and starts nothing that already runs' {
            $script:answers['podman machine list --format json']=@{Outcome='Success';Lines=@('[{"Name":"other","Default":false},{"Name":"work","Default":true}]')}
            $script:answers['podman machine inspect work --format json']=@{Outcome='Success';Lines=@('[{"State":"running"}]')}
            $script:answers['podman system connection list --format json']=@{Outcome='Success';Lines=@('[{"Name":"work"}]')}
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:podmanDoubles -Action {$script:restart=& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan}
            $script:restart|Should -BeFalse
            @($script:recorded|Where-Object {$_ -like 'podman machine init*' -or $_ -like 'podman machine start*'}).Count|Should -Be 0
            $script:podmanPlan.PodmanConnection|Should -BeExactly 'work'
        }

        It 'installs Podman and WSL as an administrator and asks for a restart' {
            $script:administrator=$true
            $script:apps.Remove('wsl.exe')
            $script:installed=$false
            $doubles=$script:podmanDoubles.Clone()
            $doubles['Find-DevelopmentApplication']={param($Name,$Candidates) $script:candidates.Add("$Name|"+($Candidates -join '|'));if($Name -ceq 'podman' -and !$script:installed){$script:installed=$true;return};$script:apps[$Name]}
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $doubles -Action {$script:restart=& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan}
            $script:restart|Should -BeTrue
            $script:recorded|Should -BeExactly @(
                'winget install --exact --id RedHat.Podman --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity'
                'wsl --install --no-distribution --no-launch'
            )
            $script:candidates[1]|Should -BeExactly ('podman|'+[IO.Path]::Combine($env:ProgramFiles,'RedHat/Podman/podman.exe')+'|'+[IO.Path]::Combine($env:LOCALAPPDATA,'Programs/Podman/podman.exe')) -Because 'winget installs into Program Files'
        }

        It 'refuses <Name>' -ForEach @(
            @{Name='Windows 10';Case='build';Expected='WorkstationPodmanRequiresWindows11'}
            @{Name='a Podman that is still missing';Case='podman';Expected='WorkstationPodmanExecutableMissing*'}
            @{Name='a WSL setup without elevation';Case='elevation';Expected='WorkstationWslNeedsAdministrator*'}
            @{Name='a failed WSL installation';Case='wsl';Expected='WorkstationWslInstallationFailed'}
            @{Name='a machine without its connection';Case='connection';Expected='WorkstationPodmanConnectionMissing: quietly-development'}
        ) {
            switch($Case){
                'build'{$script:build=21999}
                'podman'{$script:apps.Remove('podman')}
                'elevation'{$script:answers['wsl --status']=@{Outcome='Failed';Lines=@()}}
                'wsl'{$script:administrator=$true;$script:answers['wsl --status']=@{Outcome='Failed';Lines=@()};$script:answers['wsl --install --no-distribution --no-launch']=@{Outcome='Failed';Lines=@();ExitCode=1}}
                'connection'{$script:answers['podman system connection list --format json']=@{Outcome='Success';Lines=@('[]')}}
            }
            Use-QuietTestFunctionDouble -Module $script:workstation -Doubles $script:podmanDoubles -Action {
                {& $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} $script:podmanPlan}|Should -Throw $Expected
            }
        }

        It 'leaves Podman alone on Linux' {
            & $script:workstation {param($Plan) Initialize-DevelopmentPodman $Plan} (New-InstallPlan $script:debian)|Should -BeExactly $false
        }
    }
}
