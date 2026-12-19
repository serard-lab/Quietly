#requires -Version 7.6
# The Core image recipe, src/Core/src/Quietly/ci/Get-CiImageArguments.ps1, on a copy of the
# committed locks: the final stage of each RID, the Alpine PowerShell package taken from the locks, and every refusal.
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
    # Both locks name the Alpine PowerShell package: the source lock and the package row of each musl RID.
    $setAlpinePackage={
        param([string]$Case,[string]$Version)
        & $editLock $Case {param($lock) $lock.AlpinePowerShellPackage=$Version}
        foreach($rid in 'linux-musl-x64','linux-musl-arm64'){
            & $editPackages $Case $rid {param($lines) for($i=0;$i -lt $lines.Count;$i++){if($lines[$i] -cmatch "\Aalpine`tpowershell`t"){$lines[$i]="alpine`tpowershell`t$Version"}}}
        }
    }
    $run={param([string]$Case,[string]$Rid) & $recipe -WorkspaceRoot $Case -RuntimeIdentifier $Rid 6>$null}
    $final={param($Declaration) @($Declaration.Containerfile.Stages|Where-Object Name -CEQ 'ci')[0]}
}

Describe 'Core image recipe' {
    It 'keeps the pinned SDK first on the path and starts pwsh on <Rid>' -ForEach @(
        @{Rid='linux-x64'},@{Rid='linux-arm64'},@{Rid='linux-musl-x64'},@{Rid='linux-musl-arm64'}
    ) {
        $declaration=& $run (& $newCase) $Rid
        $stage=& $final $declaration
        ($stage.Env.PATH -split ':')[0]|Should -BeExactly '/usr/share/dotnet'
        ($stage.Entrypoint -join ' ')|Should -BeExactly 'pwsh'
        $declaration.Arguments.SDK_URL|Should -BeLike "*/dotnet-sdk-*-$Rid.tar.gz"
    }

    It 'runs Debian on the SDK root with the pinned PowerShell archive on <Rid>' -ForEach @(@{Rid='linux-x64'},@{Rid='linux-arm64'}) {
        $declaration=& $run (& $newCase) $Rid
        $stage=& $final $declaration
        $stage.Env.DOTNET_ROOT|Should -BeExactly '/usr/share/dotnet'
        $stage.Packages|Should -Not -Match 'powershell'
        $declaration.Arguments.POWERSHELL_URL|Should -Match '/powershell-7\.[6-9]\.\d+-linux-(x64|arm64)\.tar\.gz\z'
    }

    It 'installs the locked Alpine package and keeps its runtime apart from the SDK on <Rid>' -ForEach @(@{Rid='linux-musl-x64'},@{Rid='linux-musl-arm64'}) {
        $declaration=& $run (& $newCase) $Rid
        $stage=& $final $declaration
        $architecture=if($Rid.EndsWith('arm64')){'arm64'}else{'x64'}
        $declaration.Arguments.POWERSHELL_URL|Should -Match "/powershell-7\.[6-9]\.\d+-linux-$architecture\.tar\.gz\z" -Because 'the PSResourceGet donor is the pinned Microsoft archive'
        $declaration.Arguments.POWERSHELL_SHA256|Should -MatchExactly '\A[a-f0-9]{64}\z'
        @($stage.Copy|Where-Object Spec -CEQ '/opt/powershell/Modules/Microsoft.PowerShell.PSResourceGet /usr/local/share/powershell/Modules/Microsoft.PowerShell.PSResourceGet').Count|Should -Be 1
        ($stage.Run -join ' ')|Should -Match 'Get-Command Compress-PSResource -ErrorAction Stop'
        @($stage.Packages -split '\s+')|Should -Contain 'powershell=$POWERSHELL_PACKAGE'
        @($stage.Args)|Should -Be @('POWERSHELL_PACKAGE='+$committed.AlpinePowerShellPackage)
        $declaration.Arguments.POWERSHELL_PACKAGE|Should -BeExactly $committed.AlpinePowerShellPackage
        $stage.Env.DOTNET_ROOT|Should -BeExactly '/opt/pwsh-runtime'
        $declaration.Arguments.RUNTIME_URL|Should -Match "/Runtime/10\.0\.\d+/dotnet-runtime-10\.0\.\d+-$Rid\.tar\.gz\z"
        $declaration.Arguments.RUNTIME_SHA512|Should -MatchExactly '\A[a-f0-9]{128}\z'
        @($stage.Copy|Where-Object Spec -CEQ '/opt/pwsh-runtime /opt/pwsh-runtime').Count|Should -Be 1
        $rendered=& $script:images {param($c) Get-QuietModuleContainerfile -Platform $c.Platform -Objective $c.Objective -Stages $c.Stages} $declaration.Containerfile
        $rendered|Should -Match 'apk add[^\n]*powershell=\$POWERSHELL_PACKAGE'
        $rendered.IndexOf('ARG POWERSHELL_PACKAGE=')|Should -BeLessThan $rendered.LastIndexOf('apk add')
    }

    It 'passes the Alpine package <Version> of the locks to the image' -ForEach @(
        @{Version='7.6.0-r0'},@{Version='7.9.49-r9'},@{Version='7.7.12-r3'}
    ) {
        $case=& $newCase
        & $setAlpinePackage $case $Version
        foreach($rid in 'linux-musl-x64','linux-musl-arm64'){
            $declaration=& $run $case $rid
            $declaration.Arguments.POWERSHELL_PACKAGE|Should -BeExactly $Version
            @((& $final $declaration).Args)|Should -Be @('POWERSHELL_PACKAGE='+$Version)
        }
    }

    It 'refuses the Alpine package <Label>' -ForEach @(
        @{Label='empty';Version=''}
        @{Label='latest';Version='latest'}
        @{Label='below 7.6';Version='7.5.9-r0'}
        @{Label='7.10';Version='7.10.0-r0'}
        @{Label='without its revision';Version='7.6.9'}
        @{Label='with a command';Version='7.6.9-r0;echo injected'}
        @{Label='with a second line';Version="7.6.9-r0`nnext"}
        @{Label='with a final line break';Version="7.6.9-r0`n"}
        @{Label='with a letter in its revision';Version='7.6.9-r1x'}
    ) {
        $case=& $newCase
        & $editLock $case {param($lock) $lock.AlpinePowerShellPackage=$Version}
        {& $run $case 'linux-musl-x64'}|Should -Throw -ExpectedMessage 'CiImagePowerShellLockInvalid'
    }

    It 'refuses an Alpine package row that differs from the source lock' {
        $case=& $newCase
        & $editLock $case {param($lock) $lock.AlpinePowerShellPackage='7.9.0-r0'}
        {& $run $case 'linux-musl-x64'}|Should -Throw -ExpectedMessage 'CiImagePowerShellPackageMismatch'
    }

    It 'refuses a source lock with <Label>' -ForEach @(
        @{Label='another schema';Rid='linux-x64';Change={param($l) $l.SchemaVersion=1};Error='CiImageSdkLockMismatch'}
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
        @{Label='an Alpine runtime of another major';Rid='linux-musl-x64';Change={param($l) $l.AlpineRuntime='9.0.1'};Error='CiImageRuntimeLockInvalid'}
        @{Label='a short Alpine runtime digest';Rid='linux-musl-arm64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-musl-arm64').Runtime_SHA512=('a'*64)};Error='CiImageRuntimeLockInvalid'}
        @{Label='a PSResourceGet donor below 7.6';Rid='linux-musl-x64';Change={param($l) ($l.Platforms|Where-Object Rid -CEQ 'linux-x64').PowerShell='7.5.4'};Error='CiImagePSResourceGetDonorInvalid'}
        @{Label='a missing PSResourceGet donor';Rid='linux-musl-arm64';Change={param($l) $l.Platforms=@($l.Platforms|Where-Object Rid -CNE 'linux-arm64')};Error='CiImagePSResourceGetDonorInvalid'}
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
