#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $runtimeModule = Import-QuietTestLibrary -Name 'RuntimeTargets'

    function New-TestPeImage {
        param([Parameter(Mandatory)][string]$Path,[uint16]$Machine=0x8664)
        $bytes=[byte[]]::new(0x80)
        $bytes[0]=0x4d;$bytes[1]=0x5a
        [Array]::Copy([BitConverter]::GetBytes([uint32]0x40),0,$bytes,0x3c,4)
        [Array]::Copy([byte[]]@(0x50,0x45,0x00,0x00),0,$bytes,0x40,4)
        [Array]::Copy([BitConverter]::GetBytes($Machine),0,$bytes,0x44,2)
        [IO.File]::WriteAllBytes($Path,$bytes)
        $Path
    }

    function New-TestElfImage {
        param([Parameter(Mandatory)][string]$Path,[uint16]$Machine=62,[uint32[]]$SegmentTypes=@(1),[byte[]]$Magic=@(0x7f,0x45,0x4c,0x46,2,1),[uint16]$EntrySize=56)
        $bytes=[byte[]]::new(64+56*$SegmentTypes.Count)
        [Array]::Copy($Magic,0,$bytes,0,$Magic.Length)
        [Array]::Copy([BitConverter]::GetBytes([uint16]$Machine),0,$bytes,18,2)
        [Array]::Copy([BitConverter]::GetBytes([uint64]64),0,$bytes,32,8)
        [Array]::Copy([BitConverter]::GetBytes($EntrySize),0,$bytes,54,2)
        [Array]::Copy([BitConverter]::GetBytes([uint16]$SegmentTypes.Count),0,$bytes,56,2)
        for($index=0;$index -lt $SegmentTypes.Count;$index++){
            [Array]::Copy([BitConverter]::GetBytes([uint32]$SegmentTypes[$index]),0,$bytes,64+56*$index,4)
        }
        [IO.File]::WriteAllBytes($Path,$bytes)
        $Path
    }

    $script:managedAssembly = (Get-ChildItem -LiteralPath (Split-Path (Get-Module Pester).Path) -Recurse -Filter 'Pester.dll' -File |
        Where-Object { $_.FullName -match 'net8\.0' } | Select-Object -First 1).FullName
    # The shared framework's core library is published ReadyToRun on every supported platform.
    $script:readyToRunAssembly = [object].Assembly.Location

    function Copy-TestReadyToRunImage {
        param([Parameter(Mandatory)][string]$Path,[Nullable[uint32]]$NativeHeaderSize)
        Copy-Item -LiteralPath $script:readyToRunAssembly -Destination $Path
        if($null -ne $NativeHeaderSize){
            $stream=[IO.File]::OpenRead($Path)
            try{$offset=[Reflection.PortableExecutable.PEReader]::new($stream).PEHeaders.CorHeaderStartOffset}finally{$stream.Dispose()}
            $bytes=[IO.File]::ReadAllBytes($Path)
            # IMAGE_COR20_HEADER.ManagedNativeHeader is the data directory at offset 64; its Size field follows the RVA.
            [Array]::Copy([BitConverter]::GetBytes([uint32]$NativeHeaderSize),0,$bytes,$offset+68,4)
            [IO.File]::WriteAllBytes($Path,$bytes)
        }
        $Path
    }
}

Describe 'RuntimeTargets exports' {
    It 'exports its own checks and the ELF reader kept for existing consumers' {
        @($runtimeModule.ExportedFunctions.Keys|Sort-Object)|Should -Be @('Assert-QuietPtyPublications','Assert-QuietRuntimePublication','Get-QuietElfHeader','Get-QuietReadyToRunTargets','Get-QuietRuntimeTargets','Test-QuietReadyToRunImage')
    }
}

Describe 'Get-QuietRuntimeTargets' {
    It 'returns the Targets of the Core runtime catalogue' {
        $root = [IO.Path]::Combine($TestDrive,'catalogue-'+[guid]::NewGuid().ToString('N'))
        $dir = [IO.Path]::Combine($root,'src','Core','src','Quietly')
        [void][IO.Directory]::CreateDirectory($dir)
        Set-Content -LiteralPath ([IO.Path]::Combine($dir,'runtime-targets.json')) -Encoding utf8 -Value '{"SchemaVersion":1,"Targets":[{"Rid":"win-x64","NativeFormat":"PE"},{"Rid":"linux-x64","NativeFormat":"ELF"}]}'

        $targets = & $runtimeModule { param($r) Get-QuietRuntimeTargets $r } $root
        @($targets.Rid) | Should -Be @('win-x64','linux-x64')
        $targets[1].NativeFormat | Should -BeExactly 'ELF'
    }

    It 'fails when the catalogue is absent' {
        { & $runtimeModule { param($r) Get-QuietRuntimeTargets $r } ([IO.Path]::Combine($TestDrive,'no-catalogue')) } | Should -Throw
    }
}

Describe 'Get-QuietReadyToRunTargets' {
    BeforeAll {
        $script:catalogueRoot = [IO.Path]::Combine($TestDrive,'r2r-hosts')
        $dir = [IO.Path]::Combine($script:catalogueRoot,'src','Core','src','Quietly')
        [void][IO.Directory]::CreateDirectory($dir)
        Set-Content -LiteralPath ([IO.Path]::Combine($dir,'runtime-targets.json')) -Encoding utf8 -Value '{"SchemaVersion":1,"Targets":[{"Rid":"win-x64"},{"Rid":"win-arm64"},{"Rid":"linux-x64"},{"Rid":"linux-arm64"},{"Rid":"linux-musl-x64"},{"Rid":"linux-musl-arm64"}]}'
    }

    It 'lets a <HostRid> host precompile <Label>' -ForEach @(
        @{HostRid='win-x64';Label='every catalogued RID';Expected=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{HostRid='linux-x64';Label='the Linux RIDs only';Expected=@('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{HostRid='linux-arm64';Label='the Linux RIDs only';Expected=@('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{HostRid='linux-musl-x64';Label='the Linux RIDs only';Expected=@('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{HostRid='linux-musl-arm64';Label='the Linux RIDs only';Expected=@('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{HostRid='win-arm64';Label='its own RID, as the documented table has no such host';Expected=@('win-arm64')}
        @{HostRid='osx-arm64';Label='nothing of the catalogue';Expected=@()}
        @{HostRid='WIN-X64';Label='nothing, as RIDs compare case-sensitively';Expected=@()}
        @{HostRid='LINUX-X64';Label='nothing, as RIDs compare case-sensitively';Expected=@()}
    ) {
        @(& $runtimeModule { param($r,$h) Get-QuietReadyToRunTargets -WorkspaceRoot $r -HostRuntimeIdentifier $h } $script:catalogueRoot $HostRid) | Should -Be $Expected
    }

    It 'leaves out a catalogued RID that differs from a Linux one in case only' {
        $root = [IO.Path]::Combine($TestDrive,'r2r-case')
        $dir = [IO.Path]::Combine($root,'src','Core','src','Quietly')
        [void][IO.Directory]::CreateDirectory($dir)
        Set-Content -LiteralPath ([IO.Path]::Combine($dir,'runtime-targets.json')) -Encoding utf8 -Value '{"SchemaVersion":1,"Targets":[{"Rid":"linux-x64"},{"Rid":"LINUX-arm64"}]}'
        @(& $runtimeModule { param($r) Get-QuietReadyToRunTargets -WorkspaceRoot $r -HostRuntimeIdentifier 'linux-x64' } $root) | Should -Be @('linux-x64')
    }

    It 'defaults to the RID of the running host' {
        $own = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        @(& $runtimeModule { param($r) Get-QuietReadyToRunTargets -WorkspaceRoot $r } $script:catalogueRoot) |
            Should -Be @(& $runtimeModule { param($r,$h) Get-QuietReadyToRunTargets -WorkspaceRoot $r -HostRuntimeIdentifier $h } $script:catalogueRoot $own)
    }
}

Describe 'Test-QuietReadyToRunImage' {
    It 'reports false for an IL-only managed assembly' {
        $script:managedAssembly | Should -Not -BeNullOrEmpty
        (& $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $script:managedAssembly) | Should -BeFalse
    }

    It 'reports false, rather than a ReadyToRun image, for bytes that are not a portable executable' {
        $path = [IO.Path]::Combine($TestDrive,'not-pe.bin')
        [IO.File]::WriteAllBytes($path,[Text.Encoding]::ASCII.GetBytes('not a PE image'))
        (& $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $path) | Should -BeFalse
    }

    It 'returns a boolean for an IL-only assembly rather than nothing' {
        $result = & $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $script:managedAssembly
        $result -is [bool] | Should -BeTrue
        $result | Should -BeExactly $false
    }

    It 'recognises the ReadyToRun signature of a crossgen-compiled assembly' {
        $path = Copy-TestReadyToRunImage ([IO.Path]::Combine($TestDrive,'r2r.dll'))
        $result = & $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $path
        $result -is [bool] | Should -BeTrue
        $result | Should -BeExactly $true
    }

    It 'treats a 16-byte native header as large enough and a 15-byte one as absent' {
        $exact = Copy-TestReadyToRunImage ([IO.Path]::Combine($TestDrive,'r2r-16.dll')) -NativeHeaderSize 16
        (& $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $exact) | Should -BeExactly $true

        $short = Copy-TestReadyToRunImage ([IO.Path]::Combine($TestDrive,'r2r-15.dll')) -NativeHeaderSize 15
        (& $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $short) | Should -BeExactly $false
    }

    It 'releases the inspected file before returning' {
        $path = Copy-TestReadyToRunImage ([IO.Path]::Combine($TestDrive,'r2r-release.dll'))
        $null = & $runtimeModule { param($p) Test-QuietReadyToRunImage $p } $path
        $exclusive = [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        $exclusive.Dispose()
    }
}

Describe 'Assert-QuietRuntimePublication' {
    BeforeEach {
        $script:publication = [IO.Path]::Combine($TestDrive,'publication-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:publication)
    }

    It 'accepts a Windows publication whose engine and apphost match the catalogue' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll')) -Machine 0x8664 | Out-Null
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.exe')) -Machine 0x8664 | Out-Null
        $target = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=34404;NativeMachine=34404;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $target } | Should -Not -Throw
    }

    It 'rejects a managed assembly built for another machine' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll')) -Machine 0xAA64 | Out-Null
        $target = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=34404;NativeMachine=34404;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $target } |
            Should -Throw '*ManagedArchitectureMismatch: win-x64*'
    }

    It 'rejects an apphost built for another machine' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll')) -Machine 0x8664 | Out-Null
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.exe')) -Machine 0xAA64 | Out-Null
        $target = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=34404;NativeMachine=34404;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $target } |
            Should -Throw '*ApphostArchitectureMismatch: win-x64*'
    }

    It 'checks a Linux ELF apphost against its native machine' {
        Copy-Item -LiteralPath $script:managedAssembly -Destination ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll'))
        $managed = & $runtimeModule { param($p) Get-QuietPeMachine $p } ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll'))
        New-TestElfImage ([IO.Path]::Combine($script:publication,'Quietly.Engine')) -Machine 62 | Out-Null
        $target = [pscustomobject]@{Rid='linux-x64';NativeFormat='ELF';ManagedMachine=$managed;NativeMachine=62;Apphost='Quietly.Engine'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $target } | Should -Not -Throw

        New-TestElfImage ([IO.Path]::Combine($script:publication,'Quietly.Engine')) -Machine 183 | Out-Null
        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $target } |
            Should -Throw '*ApphostArchitectureMismatch: linux-x64*'
    }

    It 'expects a Linux ReadyToRun engine to carry the native OS override in its PE machine' {
        $engine = Copy-TestReadyToRunImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll'))
        $machine = & $runtimeModule { param($p) Get-QuietPeMachine $p } $engine
        New-TestElfImage ([IO.Path]::Combine($script:publication,'Quietly.Engine')) -Machine 62 | Out-Null
        $linux = [pscustomobject]@{Rid='linux-x64';NativeFormat='ELF';ManagedMachine=($machine -bxor 0x7B79);NativeMachine=62;Apphost='Quietly.Engine'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $linux } | Should -Not -Throw

        $plain = [pscustomobject]@{Rid='linux-x64';NativeFormat='ELF';ManagedMachine=$machine;NativeMachine=62;Apphost='Quietly.Engine'}
        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $plain } |
            Should -Throw '*ManagedArchitectureMismatch: linux-x64*'
    }

    It 'applies no OS override to a Windows ReadyToRun engine' {
        $engine = Copy-TestReadyToRunImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.dll'))
        $machine = & $runtimeModule { param($p) Get-QuietPeMachine $p } $engine
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Engine.exe')) -Machine 0x8664 | Out-Null
        $windows = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=$machine;NativeMachine=0x8664;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t } $script:publication $windows } | Should -Not -Throw
    }

    It 'accepts a library publication of the named assembly without any apphost' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Git.Parser.dll')) -Machine 0xAA64 | Out-Null
        $arm = [pscustomobject]@{Rid='win-arm64';NativeFormat='PE';ManagedMachine=0xAA64;NativeMachine=0xAA64;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t -Assembly 'Quietly.Git.Parser.dll' -Library } $script:publication $arm } | Should -Not -Throw
    }

    It 'still checks the machine of a library publication' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Git.Parser.dll')) -Machine 0x8664 | Out-Null
        $arm = [pscustomobject]@{Rid='win-arm64';NativeFormat='PE';ManagedMachine=0xAA64;NativeMachine=0xAA64;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t -Assembly 'Quietly.Git.Parser.dll' -Library } $script:publication $arm } | Should -Throw '*ManagedArchitectureMismatch: win-arm64*'
    }

    It 'requires the apphost of a named assembly that is not declared a library' {
        New-TestPeImage ([IO.Path]::Combine($script:publication,'Quietly.Git.Parser.dll')) -Machine 0x8664 | Out-Null
        $windows = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=0x8664;NativeMachine=0x8664;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t -Assembly 'Quietly.Git.Parser.dll' } $script:publication $windows } | Should -Throw
    }

    It 'refuses an assembly name that is a path' {
        $windows = [pscustomobject]@{Rid='win-x64';NativeFormat='PE';ManagedMachine=0x8664;NativeMachine=0x8664;Apphost='Quietly.Engine.exe'}

        { & $runtimeModule { param($d,$t) Assert-QuietRuntimePublication -Directory $d -Target $t -Assembly '../Quietly.Engine.dll' -Library } $script:publication $windows } | Should -Throw '*Assembly*'
    }
}

Describe 'Assert-QuietPtyPublications' {
    BeforeEach {
        $script:workspace = [IO.Path]::Combine($TestDrive,'pty-'+[guid]::NewGuid().ToString('N'))
        $script:core = [IO.Path]::Combine($script:workspace,'src','Core','src','Quietly')
        $script:transport = [IO.Path]::Combine($script:core,'resources','transport','linux-x64')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:core,'native'))
        [void][IO.Directory]::CreateDirectory($script:transport)
        Set-Content -LiteralPath ([IO.Path]::Combine($script:core,'runtime-targets.json')) -Encoding utf8 -Value '{"SchemaVersion":1,"Targets":[{"Rid":"linux-x64","NativeFormat":"ELF","NativeMachine":62,"Pty":true},{"Rid":"win-x64","NativeFormat":"PE","NativeMachine":34404,"Pty":false}]}'
        Set-Content -LiteralPath ([IO.Path]::Combine($script:core,'native','quietly-pty.c')) -Encoding utf8 -Value 'int main(void){return 0;}'
        $script:executable = New-TestElfImage ([IO.Path]::Combine($script:transport,'quietly-pty')) -Machine 62
        $script:sourceHash = (Get-FileHash -LiteralPath ([IO.Path]::Combine($script:core,'native','quietly-pty.c')) -Algorithm SHA256).Hash
        $script:executableHash = (Get-FileHash -LiteralPath $script:executable -Algorithm SHA256).Hash
        $script:writeReceipt = {
            param($source,$executableDigest)
            [IO.File]::WriteAllText([IO.Path]::Combine($script:transport,'build.json'),(@{SourceSHA256=$source;ExecutableSHA256=$executableDigest}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
        }
        & $script:writeReceipt $script:sourceHash $script:executableHash
    }

    It 'accepts a static, matching Linux bridge with a matching receipt' {
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Not -Throw
    }

    It 'rejects a receipt whose source digest is stale' {
        & $script:writeReceipt ('0' * 64) $script:executableHash
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Throw '*PtyPublicationInvalid: linux-x64*'
    }

    It 'rejects a receipt whose <Digest> digest matches in another case only' -ForEach @(
        @{Digest='source'}
        @{Digest='executable'}
    ) {
        $script:sourceHash.ToLowerInvariant()|Should -Not -BeExactly $script:sourceHash
        $script:executableHash.ToLowerInvariant()|Should -Not -BeExactly $script:executableHash
        if($Digest -ceq 'source'){& $script:writeReceipt $script:sourceHash.ToLowerInvariant() $script:executableHash}else{& $script:writeReceipt $script:sourceHash $script:executableHash.ToLowerInvariant()}
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Throw '*PtyPublicationInvalid: linux-x64*'
    }

    It 'rejects a receipt whose executable digest is stale' {
        & $script:writeReceipt $script:sourceHash ('0' * 64)
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Throw '*PtyPublicationInvalid: linux-x64*'
    }

    It 'rejects a bridge that requests an interpreter' {
        New-TestElfImage $script:executable -Machine 62 -SegmentTypes @(3) | Out-Null
        $executableDigest = (Get-FileHash -LiteralPath $script:executable -Algorithm SHA256).Hash
        & $script:writeReceipt $script:sourceHash $executableDigest
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Throw '*PtyPublicationInvalid: linux-x64*'
    }

    It 'rejects a bridge built for another machine' {
        New-TestElfImage $script:executable -Machine 183 | Out-Null
        $executableDigest = (Get-FileHash -LiteralPath $script:executable -Algorithm SHA256).Hash
        & $script:writeReceipt $script:sourceHash $executableDigest
        { & $runtimeModule { param($w) Assert-QuietPtyPublications -WorkspaceRoot $w } $script:workspace } | Should -Throw '*PtyPublicationInvalid: linux-x64*'
    }
}
