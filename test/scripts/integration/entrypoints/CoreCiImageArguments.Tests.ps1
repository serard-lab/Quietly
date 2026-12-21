#requires -Version 7.7
# The Core image recipe, src/Core/src/Quietly/ci/Get-CiImageArguments.ps1, on a copy of the
# committed locks: the final stage of each RID, where its PowerShell comes from, and every refusal.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:images=Import-QuietTestLibrary -Name 'CiImages'
    $root=Get-QuietTestWorkspaceRoot
    $recipe=[IO.Path]::Combine($root,'src/Core/src/Quietly/ci/Get-CiImageArguments.ps1')
    $rids=@('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')
    $committed=[IO.File]::ReadAllText([IO.Path]::Combine($root,'build/ci-images.lock.json'))|ConvertFrom-Json
    $newCase={
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($case,'build'))
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($case,'.github/containers'))
        foreach($relative in @('global.json','build/ci-images.lock.json')+@($rids|ForEach-Object {"build/core-ci-packages.$_.lock"})){
            Copy-Item -LiteralPath ([IO.Path]::Combine($root,$relative)) -Destination ([IO.Path]::Combine($case,$relative))
        }
        $case
    }
    $editLock={
        param([string]$Case,[scriptblock]$Change)
        $path=[IO.Path]::Combine($Case,'build/ci-images.lock.json')
        $lock=[IO.File]::ReadAllText($path)|ConvertFrom-Json
        & $Change $lock
        [IO.File]::WriteAllText($path,($lock|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
    }
    $editPackages={
        param([string]$Case,[string]$Rid,[scriptblock]$Change)
        $path=[IO.Path]::Combine($Case,"build/core-ci-packages.$Rid.lock")
        $lines=[Collections.Generic.List[string]]::new([string[]][IO.File]::ReadAllLines($path))
        & $Change $lines
        [IO.File]::WriteAllText($path,(($lines -join "`n")+"`n"),[Text.UTF8Encoding]::new($false))
    }
    $run={param([string]$Case,[string]$Rid) & $recipe -WorkspaceRoot $Case -RuntimeIdentifier $Rid 6>$null}
    $final={param($Declaration) @($Declaration.Containerfile.Stages|Where-Object Name -CEQ 'ci')[0]}
}

Describe 'Core image recipe' {
    It 'keeps the pinned SDK first on the path and starts the locked pwsh on <Rid>' -ForEach @(
        @{Rid='linux-x64'},@{Rid='linux-arm64'},@{Rid='linux-musl-x64'},@{Rid='linux-musl-arm64'}
    ) {
        $declaration=& $run (& $newCase) $Rid
        $stage=& $final $declaration
        ($stage.Env.PATH -split ':')[0]|Should -BeExactly '/usr/share/dotnet'
        $stage.Env.DOTNET_ROOT|Should -BeExactly '/usr/share/dotnet' -Because 'the PowerShell of every image is self-contained'
        ($stage.Entrypoint -join ' ')|Should -BeExactly 'pwsh'
        @($stage.Run)[0]|Should -BeExactly 'ln -s /opt/powershell/pwsh /usr/local/bin/pwsh'
        $stage.Packages|Should -Not -Match 'powershell'
        $declaration.Arguments.SDK_URL|Should -BeLike "*/dotnet-sdk-*-$Rid.tar.gz"
    }

    It 'takes the pinned PowerShell archive of <Rid> from the tools stage' -ForEach @(@{Rid='linux-x64'},@{Rid='linux-arm64'},@{Rid='linux-musl-x64'}) {
        $declaration=& $run (& $newCase) $Rid
        $target=$committed.Platforms|Where-Object Rid -CEQ $Rid
        $declaration.Arguments.POWERSHELL_URL|Should -BeExactly "https://github.com/PowerShell/PowerShell/releases/download/v$($target.PowerShell)/powershell-$($target.PowerShell)-$Rid.tar.gz"
        $declaration.Arguments.POWERSHELL_SHA256|Should -BeExactly $target.PowerShell_SHA256
        $declaration.Arguments.Contains('POWERSHELL_SOURCE_SHA512')|Should -BeFalse
        @($declaration.Containerfile.Stages|ForEach-Object {$_.Name})|Should -Be @('tools','ci')
        @($declaration.Containerfile.Stages[0].Args)|Should -Be @('SDK_URL','SDK_SHA512','POWERSHELL_URL','POWERSHELL_SHA256')
        @((& $final $declaration).Copy|Where-Object Spec -CEQ '/opt/powershell /opt/powershell').Stage|Should -BeExactly 'tools'
    }

    It 'builds PowerShell from its pinned sources on linux-musl-arm64, where Microsoft publishes no archive' {
        $declaration=& $run (& $newCase) 'linux-musl-arm64'
        $target=$committed.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64'
        $declaration.Arguments.Contains('POWERSHELL_URL')|Should -BeFalse
        $declaration.Arguments.POWERSHELL_VERSION|Should -BeExactly $target.PowerShell
        $declaration.Arguments.POWERSHELL_SOURCE_SHA512|Should -BeExactly $target.PowerShellSource_SHA512
        $declaration.Arguments.POWERSHELL_NATIVE_VERSION|Should -BeExactly $target.PowerShellNative
        $declaration.Arguments.POWERSHELL_NATIVE_SHA512|Should -BeExactly $target.PowerShellNative_SHA512
        $stages=@($declaration.Containerfile.Stages)
        @($stages|ForEach-Object {$_.Name})|Should -Be @('tools','powershell-source','ci')
        @($stages[0].Args)|Should -Be @('SDK_URL','SDK_SHA512')
        $stages[1].From|Should -BeExactly 'tools'
        $stages[1].FetchScript|Should -BeExactly 'build-powershell.sh'
        @($stages[1].Args)|Should -Be @('POWERSHELL_VERSION','POWERSHELL_SOURCE_SHA512','POWERSHELL_NATIVE_VERSION','POWERSHELL_NATIVE_SHA512')
        @($stages[1].Packages -split ' ')|Should -Contain 'cmake'
        @((& $final $declaration).Copy|Where-Object Spec -CEQ '/opt/powershell /opt/powershell').Stage|Should -BeExactly 'powershell-source'
        $rendered=& $script:images {param($c) Get-QuietModuleContainerfile -Platform $c.Platform -Objective $c.Objective -Stages $c.Stages} $declaration.Containerfile
        $rendered|Should -Match '(?m)^FROM tools AS powershell-source$'
        $rendered.IndexOf('COPY --from=powershell-source /opt/powershell /opt/powershell')|Should -BeGreaterThan $rendered.IndexOf('sh /tmp/build-powershell.sh')
    }

    It 'puts the source-built libpsl-native alone on the loader path of linux-musl-arm64 only' {
        # The System.Management.Automation package ships no libpsl-native for linux-musl-arm64: plain dotnet processes
        # need the one that build-powershell.sh compiles, and nothing else from /opt/powershell.
        $stage=& $final (& $run (& $newCase) 'linux-musl-arm64')
        $stage.Env['LD_LIBRARY_PATH']|Should -BeExactly '/opt/psl-native'
        @($stage.Run)[-1]|Should -BeExactly 'mkdir -p /opt/psl-native && cp /opt/powershell/libpsl-native.so /opt/psl-native/libpsl-native.so'
        foreach($rid in 'linux-x64','linux-arm64','linux-musl-x64'){
            $other=& $final (& $run (& $newCase) $rid)
            $other.Env.Contains('LD_LIBRARY_PATH')|Should -BeFalse -Because "the package ships libpsl-native for $rid"
            @($other.Run)|Should -Not -Match 'psl-native'
        }
    }

    It 'checks on <Rid> that PSResourceGet ships with PowerShell' -ForEach @(@{Rid='linux-musl-x64'},@{Rid='linux-musl-arm64'}) {
        $stage=& $final (& $run (& $newCase) $Rid)
        @($stage.Run)[1]|Should -BeExactly 'pwsh -NoProfile -Command "Get-Command Compress-PSResource -ErrorAction Stop | Out-Null"'
    }

    It 'refuses a source lock with <Label>' -ForEach @(
        @{Label='another schema';Rid='linux-x64';Change={param($l) $l.SchemaVersion=2};Error='CiImageSdkLockMismatch'}
        @{Label='another SDK';Rid='linux-x64';Change={param($l) $l.SDK='10.0.100'};Error='CiImageSdkLockMismatch'}
        @{Label='a repeated target';Rid='linux-x64';Change={param($l) $l.Platforms=@($l.Platforms)+@($l.Platforms[0])};Error='CiImageTargetNotUnique'}
        @{Label='a missing target';Rid='linux-x64';Change={param($l) $l.Platforms=@($l.Platforms|Where-Object Rid -CNE 'linux-x64')};Error='CiImageTargetNotUnique'}
        @{Label='a wrong architecture';Rid='linux-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').Architecture='arm64'};Error='CiImageTargetMismatch'}
        @{Label='a wrong platform';Rid='linux-musl-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-x64').Platform='debian'};Error='CiImageTargetMismatch'}
        @{Label='a base image by tag';Rid='linux-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').Base='docker.io/library/debian:bookworm-slim'};Error='CiImageDigestInvalid'}
        @{Label='a foreign base image';Rid='linux-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').Base=('docker.io/other/debian:1@sha256:'+('a'*64))};Error='CiImageDigestInvalid'}
        @{Label='a short SDK digest';Rid='linux-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').SDK_SHA512=('a'*64)};Error='CiImageDigestInvalid'}
        @{Label='a Debian PowerShell below 7.6';Rid='linux-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').PowerShell='7.5.4'};Error='CiImagePowerShellLockInvalid'}
        @{Label='a short Debian PowerShell digest';Rid='linux-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-arm64').PowerShell_SHA256='abc'};Error='CiImagePowerShellLockInvalid'}
        @{Label='a musl PowerShell below 7.6';Rid='linux-musl-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-x64').PowerShell='7.5.4'};Error='CiImagePowerShellLockInvalid'}
        @{Label='a PowerShell version with a command';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PowerShell='7.7.1;echo'};Error='CiImagePowerShellLockInvalid'}
        @{Label='no PowerShell version';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PSObject.Properties.Remove('PowerShell')};Error='CiImagePowerShellLockInvalid'}
        @{Label='a short musl PowerShell digest';Rid='linux-musl-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-x64').PowerShell_SHA256='abc'};Error='CiImagePowerShellLockInvalid'}
        @{Label='neither an archive digest nor a source digest';Rid='linux-musl-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-x64').PSObject.Properties.Remove('PowerShell_SHA256')};Error='CiImagePowerShellLockInvalid'}
        @{Label='a source build on Debian';Rid='linux-x64';Change={param($l) $t=$l.Platforms|Where-Object Rid -CEQ 'linux-x64';$s=$l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64';$t.PSObject.Properties.Remove('PowerShell_SHA256');foreach($n in 'PowerShellSource_SHA512','PowerShellNative','PowerShellNative_SHA512'){$t|Add-Member -NotePropertyName $n -NotePropertyValue $s.$n}};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='a source build that also pins an archive';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64')|Add-Member -NotePropertyName PowerShell_SHA256 -NotePropertyValue ('a'*64)};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='a short source digest';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PowerShellSource_SHA512=('a'*64)};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='an uppercase source digest';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PowerShellSource_SHA512=('A'*128)};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='a native tag with its prefix';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PowerShellNative='v700.0.1'};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='no native version';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PSObject.Properties.Remove('PowerShellNative')};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='a short native digest';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PowerShellNative_SHA512=('a'*64)};Error='CiImagePowerShellSourceLockInvalid'}
        @{Label='no native digest';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').PSObject.Properties.Remove('PowerShellNative_SHA512')};Error='CiImagePowerShellSourceLockInvalid'}
    ) {
        $case=& $newCase
        & $editLock $case $Change
        {& $run $case $Rid}|Should -Throw -ExpectedMessage "$Error*"
    }

    It 'refuses a package lock <Label>' -ForEach @(
        @{Label='that is missing';Change=$null;Error='CiImagePackageLockMissing: *'}
        @{Label='row with two fields';Change={param($x) $x.Add("debian`tgit")};Error='CiImagePackageLockMalformed: core-ci-packages.linux-x64.lock line *'}
        @{Label='row of another distribution';Change={param($x) $x.Add("alpine`tgit`t1")};Error='CiImagePackageLockDistributionMismatch: *'}
        @{Label='row with an uppercase package';Change={param($x) $x.Add("debian`tGit`t1")};Error='CiImagePackageLockEntryInvalid: *'}
        @{Label='row with a space in its version';Change={param($x) $x.Add("debian`tgit`t1 2")};Error='CiImagePackageLockEntryInvalid: *'}
        @{Label='row with a dollar in its version';Change={param($x) $x.Add("debian`tgit`t`$x")};Error='CiImagePackageLockEntryInvalid: *'}
        @{Label='repeated row';Change={param($x) $x.Add(@($x|Where-Object {$_ -cmatch "\Adebian`tgit`t"})[0])};Error='CiImagePackageLockDuplicate: git'}
        @{Label='without zstd';Change={param($x) $null=$x.RemoveAll({param($l) $l -cmatch "\Adebian`tzstd`t"})};Error='CiImagePackageLockEntryMissing: zstd (linux-x64)'}
        @{Label='with an unexpected package';Change={param($x) $x.Add("debian`tcurl`t1")};Error='CiImagePackageLockUnexpectedEntry: curl (linux-x64)'}
    ) {
        $case=& $newCase
        $path=[IO.Path]::Combine($case,'build/core-ci-packages.linux-x64.lock')
        if($Change){& $editPackages $case 'linux-x64' $Change}else{[IO.File]::Delete($path)}
        {& $run $case 'linux-x64'}|Should -Throw -ExpectedMessage $Error
    }

    It 'ignores comments and blank lines of a package lock' {
        $case=& $newCase
        & $editPackages $case 'linux-x64' {param($x) $x.Insert(0,'');$x.Add('# trailing comment');$x.Add('   ')}
        (& $run $case 'linux-x64').Platform|Should -BeExactly 'debian'
    }

    It 'requires the native compilers of the mutation image when MUTATION_TESTING is set' {
        $case=& $newCase
        $previous=$env:MUTATION_TESTING
        try{
            $env:MUTATION_TESTING='1'
            {& $run $case 'linux-x64'}|Should -Throw -ExpectedMessage 'CiImagePackageLockEntryMissing: gcc (linux-x64)'
        }finally{$env:MUTATION_TESTING=$previous}
    }

    It 'declares the locks, the image library and every shared container file as cache inputs' {
        $case=& $newCase
        foreach($name in 'fetch-ci-tools.sh','Containerfile.extra'){[IO.File]::WriteAllText([IO.Path]::Combine($case,'.github/containers',$name),'x')}
        $declaration=& $run $case 'linux-musl-arm64'
        @($declaration.InputPaths)|Should -Be @('build/ci-images.lock.json','build/core-ci-packages.linux-musl-arm64.lock','global.json','scripts/lib/CiImages.psm1','scripts/New-CiImage.ps1','.github/containers/Containerfile.extra','.github/containers/fetch-ci-tools.sh')
        $declaration.Base|Should -BeExactly ($committed.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').Base
    }
}
