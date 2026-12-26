#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:probe = Import-QuietTestLibrary -Name 'Probe-ContainerRuntime'
    $script:rid = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
    # Private functions run in their owning module.
    $script:call = { param([string]$Name, [hashtable]$Arguments = @{}) & $script:probe { param($n, $a) & $n @a } $Name $Arguments }
    $script:transcribe = {
        param([scriptblock]$Action)
        $transcript = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { $null = & $Action } finally { $null = Stop-Transcript }
        ([IO.File]::ReadAllText($transcript)) -replace '\s+', ' '
    }
    function New-ProbeElf([string]$Path, [uint16]$Machine) {
        # A minimal ELF64 little-endian header with an empty program header table.
        $bytes = [byte[]]::new(64)
        [byte[]](0x7f, 0x45, 0x4c, 0x46, 2, 1) | ForEach-Object -Begin { $index = 0 } -Process { $bytes[$index++] = $_ }
        [BitConverter]::GetBytes($Machine).CopyTo($bytes, 18)
        [BitConverter]::GetBytes([uint64]64).CopyTo($bytes, 32)
        [BitConverter]::GetBytes([uint16]56).CopyTo($bytes, 54)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
        [IO.File]::WriteAllBytes($Path, $bytes)
        $Path
    }
    function New-ProbeAssets([hashtable]$Machines, [object[]]$Inventory) {
        # Machines maps a RID to the ELF machine of its libe_sqlite3.so; Inventory defaults to the true hashes.
        $root = [IO.Path]::Combine($TestDrive, 'assets-' + [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        $entries = foreach ($name in $Machines.Keys) {
            $file = New-ProbeElf ([IO.Path]::Combine($root, $name, 'libe_sqlite3.so')) $Machines[$name]
            @{ Rid = $name; SHA256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }
        }
        if ($PSBoundParameters.ContainsKey('Inventory')) { $entries = $Inventory }
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'assets.json')) -Text (ConvertTo-Json -InputObject @($entries) -Depth 4)
        $root
    }
    function Get-ProbeAsset([string]$Root, [string]$Rid) { [IO.Path]::Combine($Root, $Rid + '/libe_sqlite3.so') }
    function Get-ProbeInventory([string]$Root) { @(Get-Content -LiteralPath ([IO.Path]::Combine($Root, 'assets.json')) -Raw | ConvertFrom-Json) }
    $script:glibcMaps = @(
        '55d0c0a00000-55d0c0a21000 r--p 00000000 08:01 1835200                    /usr/bin/pwsh'
        '7f1c2a000000-7f1c2a028000 r--p 00000000 08:01 1835014                    /usr/lib/x86_64-linux-gnu/libc.so.6'
        '7f1c2a028000-7f1c2a1bd000 r-xp 00028000 08:01 1835014                    /usr/lib/x86_64-linux-gnu/libc.so.6'
        '7f1c2a228000-7f1c2a22a000 rw-p 00000000 00:00 0 '
    )
    # A library without sqlite3_libversion that every host can load: the C library itself.
    $script:hostLibrary = if ($IsWindows) { [IO.Path]::Combine([Environment]::SystemDirectory, 'kernel32.dll') } elseif ($IsMacOS) { '/usr/lib/libSystem.B.dylib' } else { [IO.Path]::Combine([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory(), 'libSystem.Native.so') }
}

Describe 'Read-QuietRuntimeHostLines' {
    It 'reads UTF-8 lines' {
        $path = [IO.Path]::Combine($TestDrive, 'os-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllBytes($path, [Text.UTF8Encoding]::new($false).GetBytes("ID=débian`nVERSION_ID=1`n"))
        @(& $script:call 'Read-QuietRuntimeHostLines' @{ Path = $path }) | Should -Be @('ID=débian', 'VERSION_ID=1')
    }

    It 'fails for a missing host file' {
        { & $script:call 'Read-QuietRuntimeHostLines' @{ Path = [IO.Path]::Combine($TestDrive, 'absent-maps') } } | Should -Throw
    }
}

Describe 'Get-QuietRuntimeLibc' {
    It 'classifies <Case> as <Libc>' -ForEach @(
        @{ Case = 'glibc mapped twice'; Libc = 'Gnu'; Paths = @('/usr/lib/x86_64-linux-gnu/libc.so.6'); Lines = $null }
        @{ Case = 'the musl loader'; Libc = 'Musl'; Paths = @('/lib/ld-musl-x86_64.so.1'); Lines = @('7f00-7f01 r-xp 00000000 08:01 12 /lib/ld-musl-x86_64.so.1') }
        @{ Case = 'the musl library'; Libc = 'Musl'; Paths = @('/usr/lib/libc.musl-aarch64.so.1'); Lines = @('7f00-7f01 r-xp 00000000 08:01 12 /usr/lib/libc.musl-aarch64.so.1') }
        @{ Case = 'glibc and musl together'; Libc = 'Musl'; Paths = @('/usr/lib/libc.so.6', '/lib/ld-musl-x86_64.so.1'); Lines = @('a-b r-xp 0 08:01 1 /usr/lib/libc.so.6', 'a-b r-xp 0 08:01 2 /lib/ld-musl-x86_64.so.1') }
        @{ Case = 'a replaced glibc file'; Libc = 'Gnu'; Paths = @('/usr/lib/libc.so.6'); Lines = @('a-b r-xp 0 08:01 1 /usr/lib/libc.so.6 (deleted)') }
        @{ Case = 'a pathname with spaces'; Libc = 'Gnu'; Paths = @('/opt/my libs/libc.so.6'); Lines = @('a-b r-xp 0 08:01 1 /opt/my libs/libc.so.6') }
        @{ Case = 'a pathname with consecutive spaces'; Libc = 'Gnu'; Paths = @('/opt/my  libs/libc.so.6'); Lines = @('a-b r-xp 0 08:01 1      /opt/my  libs/libc.so.6') }
        @{ Case = 'glibc under a musl directory'; Libc = 'Gnu'; Paths = @('/opt/musl/libc.so.6'); Lines = @('a-b r-xp 0 08:01 1 /opt/musl/libc.so.6') }
        @{ Case = 'look-alike libraries'; Libc = 'Unknown'; Paths = @(); Lines = @('a-b r-xp 0 08:01 1 /usr/lib/libc.so.6.1', 'a-b r-xp 0 08:01 1 /usr/lib/xlibc.so.6', 'a-b r-xp 0 08:01 1 /usr/lib/LIBC.SO.6', 'a-b r-xp 0 08:01 1 libc.so.6', 'a-b r-xp 0 08:01 /usr/lib/libc.so.6', 'a-b r-xp 0 08:01 1 /usr/lib/libc.so.6 (gone)', 'a-b r-xp 0 08:01 1 /lib/ld-musl-x86_64.so.1/x') }
        @{ Case = 'a deletion mark in another case'; Libc = 'Unknown'; Paths = @(); Lines = @('a-b r-xp 0 08:01 1 /usr/lib/libc.so.6 (DELETED)') }
        @{ Case = 'no mapping'; Libc = 'Unknown'; Paths = @(); Lines = @() }
    ) {
        $maps = if ($null -eq $Lines) { $script:glibcMaps } else { $Lines }
        $result = & $script:call 'Get-QuietRuntimeLibc' @{ MapsLines = [string[]]$maps }
        $result.Libc | Should -BeExactly $Libc
        @($result.LoadedLibcPaths) | Should -Be $Paths
    }
}

Describe 'ConvertFrom-QuietOsRelease' {
    It 'keeps only ID and VERSION_ID, unquoted' {
        $os = & $script:call 'ConvertFrom-QuietOsRelease' @{ Lines = [string[]]@('NAME="Alpine Linux"', 'ID=alpine', "VERSION_ID='3.20.3'", 'ID_LIKE=debian', 'id=lower', 'Id=mixed', ' ID=indented', 'VERSION="3.20"', 'PRETTY_NAME=x') }
        @($os.Keys | Sort-Object) | Should -Be @('ID', 'VERSION_ID')
        $os.ID | Should -BeExactly 'alpine'
        $os.VERSION_ID | Should -BeExactly '3.20.3'
    }

    It 'keeps the last assignment and trims only the enclosing quotes' {
        $os = & $script:call 'ConvertFrom-QuietOsRelease' @{ Lines = [string[]]@('ID=first', 'ID="a"b"', 'VERSION_ID=') }
        $os.ID | Should -BeExactly 'a"b'
        $os.VERSION_ID | Should -BeExactly ''
    }

    It 'returns an empty table without lines' {
        (& $script:call 'ConvertFrom-QuietOsRelease' @{ Lines = [string[]]@() }).Count | Should -Be 0
    }
}

Describe 'New-QuietRuntimeProbeReport' {
    BeforeEach {
        $script:roots = @{ DOTNET_ROOT = $env:DOTNET_ROOT; DOTNET_ROOT_X64 = $env:DOTNET_ROOT_X64; DOTNET_ROOT_ARM64 = $env:DOTNET_ROOT_ARM64 }
        $env:DOTNET_ROOT = '/opt/dotnet'; $env:DOTNET_ROOT_X64 = '/opt/x64'; $env:DOTNET_ROOT_ARM64 = '/opt/arm64'
    }
    AfterEach {
        foreach ($name in $script:roots.Keys) { [Environment]::SetEnvironmentVariable($name, $script:roots[$name]) }
    }

    It 'describes the running host, its C library and its operating system' {
        $hostElf = New-ProbeElf ([IO.Path]::Combine($TestDrive, 'host-' + [guid]::NewGuid().ToString('N'))) 183
        $report = & $script:call 'New-QuietRuntimeProbeReport' @{ HostExecutable = $hostElf; MapsLines = [string[]]$script:glibcMaps; OsReleaseLines = [string[]]@('ID=ubuntu', 'VERSION_ID="24.04"') }
        @($report.Keys) | Should -Be @('SchemaVersion', 'Phase', 'Linux', 'PowerShellVersion', 'RuntimeIdentifier', 'FrameworkMajor', 'FrameworkDescription', 'RuntimeDirectory', 'ProcessArchitecture', 'OSArchitecture', 'HostExecutable', 'ElfMachine', 'Libc', 'LoadedLibcPaths', 'OSRelease', 'RuntimeRoots', 'RawNative', 'ExpectedNative')
        $report.SchemaVersion | Should -Be 1
        $report.Phase | Should -BeExactly 'Identity'
        $report.Linux | Should -Be $IsLinux
        $report.PowerShellVersion | Should -BeExactly $PSVersionTable.PSVersion.ToString()
        $report.RuntimeIdentifier | Should -BeExactly $script:rid
        $report.FrameworkMajor | Should -Be ([Environment]::Version.Major)
        $report.FrameworkDescription | Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::FrameworkDescription)
        $report.RuntimeDirectory | Should -BeExactly ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory())
        $report.ProcessArchitecture | Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant())
        $report.ProcessArchitecture | Should -MatchExactly '^[a-z0-9]+$'
        $report.OSArchitecture | Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant())
        $report.OSArchitecture | Should -MatchExactly '^[a-z0-9]+$'
        $report.HostExecutable | Should -BeExactly $hostElf
        $report.ElfMachine | Should -Be 183
        $report.Libc | Should -BeExactly 'Gnu'
        @($report.LoadedLibcPaths) | Should -Be @('/usr/lib/x86_64-linux-gnu/libc.so.6')
        $report.OSRelease.ID | Should -BeExactly 'ubuntu'
        $report.OSRelease.VERSION_ID | Should -BeExactly '24.04'
        $report.RuntimeRoots.DOTNET_ROOT | Should -BeExactly '/opt/dotnet'
        $report.RuntimeRoots.DOTNET_ROOT_X64 | Should -BeExactly '/opt/x64'
        $report.RuntimeRoots.DOTNET_ROOT_ARM64 | Should -BeExactly '/opt/arm64'
        $report.Contains('RawNative') -and $null -eq $report.RawNative -and $null -eq $report.ExpectedNative | Should -BeTrue
    }

    It 'refuses a host executable that is not ELF64' {
        $notElf = [IO.Path]::Combine($TestDrive, 'pe-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllBytes($notElf, [byte[]]::new(64))
        { & $script:call 'New-QuietRuntimeProbeReport' @{ HostExecutable = $notElf } } | Should -Throw '*InvalidElf64Header*'
    }
}

Describe 'Save-QuietRuntimeProbe' {
    It 'replaces the report with BOM-free LF JSON ending in one newline, keeping deep values' {
        $path = [IO.Path]::Combine($TestDrive, 'report-' + [guid]::NewGuid().ToString('N') + '.json')
        [IO.File]::WriteAllText($path, 'x' * 10000)
        $deep = 'leaf'
        foreach ($level in 1..10) { $deep = @{ Level = $deep } }
        $null = & $script:call 'Save-QuietRuntimeProbe' @{ Path = $path; Report = [ordered]@{ Phase = 'Identity'; Deep = $deep; Lines = @('a', 'b') } }
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be 0x7B
        $bytes -contains 13 | Should -BeFalse
        $bytes[-2] | Should -Be 0x7D
        $bytes[-1] | Should -Be 0x0A
        $report = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        $report.Phase | Should -BeExactly 'Identity'
        $report.Deep.Level.Level.Level.Level.Level.Level.Level.Level.Level.Level | Should -BeExactly 'leaf'
    }

    It 'keeps <Levels> levels under the report: <Innermost>' -ForEach @(
        @{ Levels = 12; Innermost = 'leaf' }
        @{ Levels = 13; Innermost = 'System.Collections.Hashtable' }
    ) {
        $path = [IO.Path]::Combine($TestDrive, 'depth-' + [guid]::NewGuid().ToString('N') + '.json')
        $deep = 'leaf'
        foreach ($level in 1..$Levels) { $deep = @{ Level = $deep } }
        $null = & $script:call 'Save-QuietRuntimeProbe' @{ Path = $path; Report = [ordered]@{ Deep = $deep }; WarningAction = 'SilentlyContinue' }
        $value = ([IO.File]::ReadAllText($path) | ConvertFrom-Json -Depth 32).Deep
        while ($value -isnot [string]) { $value = $value.Level }
        $value | Should -BeExactly $Innermost
    }
}

Describe 'Get-QuietNativeExportString' {
    It 'calls a string export of a host library' -Skip:($IsMacOS) {
        if ($IsWindows) {
            & $script:call 'Get-QuietNativeExportString' @{ Path = $script:hostLibrary; Export = 'GetCommandLineA' } | Should -Not -BeNullOrEmpty
        }
        else {
            $libc = & $script:call 'Get-QuietRuntimeLibc' @{ MapsLines = [string[]](Get-Content -LiteralPath '/proc/self/maps') }
            if ($libc.Libc -cne 'Gnu') { Set-ItResult -Skipped -Because 'only glibc exports gnu_get_libc_version'; return }
            & $script:call 'Get-QuietNativeExportString' @{ Path = $libc.LoadedLibcPaths[0]; Export = 'gnu_get_libc_version' } | Should -Match '^\d+\.\d+'
        }
    }

    It 'fails for a library without the export' {
        { & $script:call 'Get-QuietNativeExportString' @{ Path = $script:hostLibrary; Export = 'sqlite3_libversion' } } | Should -Throw '*sqlite3_libversion*'
    }

    It 'fails for a missing library' {
        { & $script:call 'Get-QuietNativeExportString' @{ Path = [IO.Path]::Combine($TestDrive, 'absent.so'); Export = 'sqlite3_libversion' } } | Should -Throw
    }

    It 'reads the SQLite version of the restored asset and releases the library' {
        $name = if ($IsWindows) { 'e_sqlite3.dll' } elseif ($IsMacOS) { 'libe_sqlite3.dylib' } else { 'libe_sqlite3.so' }
        $asset = [IO.Path]::Combine((Get-QuietTestWorkspaceRoot), 'src', 'Core', 'src', 'Quietly', 'resources', 'runtime', 'runtimes', $script:rid, 'native', $name)
        if (![IO.File]::Exists($asset)) { Set-ItResult -Skipped -Because 'the Core runtime resources are not restored in this checkout'; return }
        $copy = [IO.Path]::Combine($TestDrive, 'sqlite-' + [guid]::NewGuid().ToString('N'), $name)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
        [IO.File]::Copy($asset, $copy)
        & $script:call 'Get-QuietNativeExportString' @{ Path = $copy; Export = 'sqlite3_libversion' } | Should -MatchExactly '^3\.\d+\.\d+$'
        # Windows refuses to delete a library that is still loaded.
        { [IO.File]::Delete($copy) } | Should -Not -Throw
        [IO.File]::Exists($copy) | Should -BeFalse
    }
}

Describe 'Invoke-QuietRuntimeNativeProbe' {
    BeforeEach {
        Mock Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' { '3.46.1' }
        $script:probeArgs = { param([string]$Rid, [string]$Root, [int]$Machine = 62, [string]$Libc = 'Gnu') @{ Rid = $Rid; AssetsRoot = $Root; Inventory = (Get-ProbeInventory $Root); ElfMachine = $Machine; Libc = $Libc } }
    }

    It 'refuses the identifier <Rid> before touching the assets' -ForEach @(@{ Rid = 'Linux-x64' }, @{ Rid = 'x' }, @{ Rid = '' }, @{ Rid = 'linux..x64' }, @{ Rid = '../linux-x64' }, @{ Rid = 'linux/x64' }) {
        $root = New-ProbeAssets @{ 'linux-x64' = 62 }
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs $Rid $root)
        $result.Outcome | Should -BeExactly 'InvalidRid'
        $result.HashMatches | Should -BeFalse
        @($result.Keys | Sort-Object) | Should -Be @('HashMatches', 'Outcome')
    }

    It 'accepts digits, dots and underscores in an identifier' {
        $root = New-ProbeAssets @{ 'linux_9.x-64' = 62 }
        (& $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux_9.x-64' $root)).Outcome | Should -BeExactly 'Success'
    }

    It 'reports a missing asset, including a directory in its place' {
        $root = New-ProbeAssets @{ 'linux-x64' = 62 }
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux-arm64' $root)
        $result.Outcome | Should -BeExactly 'Missing'
        $result.HashMatches | Should -BeFalse
        $result.Path | Should -BeExactly (Get-ProbeAsset $root 'linux-arm64')
        $null = [IO.Directory]::CreateDirectory((Get-ProbeAsset $root 'linux-arm64'))
        (& $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux-arm64' $root)).Outcome | Should -BeExactly 'Missing'
    }

    It 'refuses an asset that is <Case>' -ForEach @(
        @{ Case = 'altered'; Inventory = { param($hash) @(@{ Rid = 'linux-x64'; SHA256 = ('0' * 64) }) } }
        @{ Case = 'declared twice'; Inventory = { param($hash) @(@{ Rid = 'linux-x64'; SHA256 = $hash }, @{ Rid = 'linux-x64'; SHA256 = $hash }) } }
        @{ Case = 'not declared'; Inventory = { param($hash) @(@{ Rid = 'linux-arm64'; SHA256 = $hash }) } }
        @{ Case = 'declared under another case'; Inventory = { param($hash) @(@{ Rid = 'LINUX-X64'; SHA256 = $hash }) } }
        @{ Case = 'declared with a lower-case hash'; Inventory = { param($hash) @(@{ Rid = 'linux-x64'; SHA256 = $hash.ToLowerInvariant() }) } }
    ) {
        $root = New-ProbeAssets @{ 'linux-x64' = 62 }
        $hash = (Get-FileHash -LiteralPath (Get-ProbeAsset $root 'linux-x64') -Algorithm SHA256).Hash
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'assets.json')) -Text (ConvertTo-Json -InputObject @(& $Inventory $hash) -Depth 4)
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux-x64' $root)
        $result.Outcome | Should -BeExactly 'IntegrityFailure'
        $result.HashMatches | Should -BeFalse
        $result.Path | Should -BeExactly (Get-ProbeAsset $root 'linux-x64')
        Should -Invoke Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' -Times 0 -Exactly
    }

    It 'skips <Case> without loading it' -ForEach @(
        @{ Case = 'an asset for another machine'; Rid = 'linux-x64'; Asset = 183; Machine = 62; Libc = 'Gnu' }
        @{ Case = 'a musl asset on a glibc host'; Rid = 'linux-musl-x64'; Asset = 62; Machine = 62; Libc = 'Gnu' }
        @{ Case = 'a glibc asset on a musl host'; Rid = 'linux-x64'; Asset = 62; Machine = 62; Libc = 'Musl' }
        @{ Case = 'an asset on an unknown C library'; Rid = 'linux-x64'; Asset = 62; Machine = 62; Libc = 'Unknown' }
        @{ Case = 'a glibc asset on a family named in another case'; Rid = 'linux-x64'; Asset = 62; Machine = 62; Libc = 'gnu' }
    ) {
        $root = New-ProbeAssets @{ $Rid = $Asset }
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs $Rid $root $Machine $Libc)
        $result.Outcome | Should -BeExactly 'SkippedIncompatibleHost'
        $result.HashMatches | Should -BeTrue
        $result.SHA256 | Should -BeExactly (Get-FileHash -LiteralPath (Get-ProbeAsset $root $Rid) -Algorithm SHA256).Hash
        $result.Path | Should -BeExactly (Get-ProbeAsset $root $Rid)
        Should -Invoke Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' -Times 0 -Exactly
    }

    It 'loads a matching <Libc> asset and reports its SQLite version' -ForEach @(@{ Rid = 'linux-x64'; Machine = 62; Libc = 'Gnu' }, @{ Rid = 'linux-musl-arm64'; Machine = 183; Libc = 'Musl' }) {
        $root = New-ProbeAssets @{ $Rid = $Machine }
        $asset = Get-ProbeAsset $root $Rid
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs $Rid $root $Machine $Libc)
        $result.Outcome | Should -BeExactly 'Success'
        $result.HashMatches | Should -BeTrue
        $result.SQLiteVersion | Should -BeExactly '3.46.1'
        $result.SHA256 | Should -BeExactly (Get-FileHash -LiteralPath $asset -Algorithm SHA256).Hash
        $result.Path | Should -BeExactly $asset
        Should -Invoke Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' -Times 1 -Exactly -ParameterFilter { $Path -ceq $asset -and $Export -ceq 'sqlite3_libversion' }
    }

    It 'reports a failed load with its error' {
        Mock Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' { throw 'no such export' }
        $root = New-ProbeAssets @{ 'linux-x64' = 62 }
        $result = & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux-x64' $root)
        $result.Outcome | Should -BeExactly 'Failed'
        $result.HashMatches | Should -BeTrue
        $result.Error | Should -BeExactly 'no such export'
        $result.SHA256 | Should -BeExactly (Get-FileHash -LiteralPath (Get-ProbeAsset $root 'linux-x64') -Algorithm SHA256).Hash
        $result.Path | Should -BeExactly (Get-ProbeAsset $root 'linux-x64')
    }

    It 'stops on a declared asset that is not ELF64' {
        $root = New-ProbeAssets @{ 'linux-x64' = 62 }
        [IO.File]::WriteAllBytes((Get-ProbeAsset $root 'linux-x64'), [byte[]]::new(64))
        $hash = (Get-FileHash -LiteralPath (Get-ProbeAsset $root 'linux-x64') -Algorithm SHA256).Hash
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'assets.json')) -Text (ConvertTo-Json -InputObject @(@{ Rid = 'linux-x64'; SHA256 = $hash }) -Depth 4)
        { & $script:call 'Invoke-QuietRuntimeNativeProbe' (& $script:probeArgs 'linux-x64' $root) } | Should -Throw '*InvalidElf64Header*'
    }
}

Describe 'Invoke-QuietScriptProbeContainerRuntime' {
    It 'rejects a non-Linux expected runtime identifier' {
        { Invoke-QuietScriptProbeContainerRuntime -OutputPath ([IO.Path]::Combine($TestDrive, 'r.json')) -AssetsRoot $TestDrive -ExpectedRuntimeIdentifier 'win-x64' -WhatIf } | Should -Throw
    }

    It 'previews without reading assets or writing a report' {
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.json')
        $entry = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:probe.Path), '..', 'Probe-ContainerRuntime.ps1'))
        & $script:transcribe { Invoke-QuietScriptProbeContainerRuntime -OutputPath $output -AssetsRoot ([IO.Path]::Combine($TestDrive, 'absent')) -ExpectedRuntimeIdentifier 'linux-x64' -WhatIf } |
            Should -BeLike ('*What if: Performing the operation "Execute automation: Probe-ContainerRuntime" on target "' + $entry + '"*')
        [IO.File]::Exists($output) | Should -Be $false
    }

    Context 'With host identity doubles' {
        BeforeEach {
            Mock Read-QuietRuntimeHostLines -ModuleName 'Probe-ContainerRuntime' { $script:glibcMaps } -ParameterFilter { $Path -ceq '/proc/self/maps' }
            Mock Read-QuietRuntimeHostLines -ModuleName 'Probe-ContainerRuntime' { @('ID=ubuntu', 'VERSION_ID="24.04"') } -ParameterFilter { $Path -ceq '/etc/os-release' }
            # Pester 6 does not fall back to the real command: assets keep the real reader, only the host is doubled.
            $script:realElf = & $script:probe { Get-Command Get-QuietElfHeader -CommandType Function }
            Mock Get-QuietElfHeader -ModuleName 'Probe-ContainerRuntime' { & $script:realElf $Path }
            Mock Get-QuietElfHeader -ModuleName 'Probe-ContainerRuntime' { [pscustomobject]@{ Machine = 62; HasInterpreter = $true } } -ParameterFilter { $Path -ceq [Environment]::ProcessPath }
            $script:output = [IO.Path]::Combine($TestDrive, 'report-' + [guid]::NewGuid().ToString('N') + '.json')
            $script:phases = [Collections.Generic.List[string]]::new()
            # Each load records the phase already saved on disk when it starts.
            Mock Get-QuietNativeExportString -ModuleName 'Probe-ContainerRuntime' { $script:phases.Add((Get-Content -LiteralPath $script:output -Raw | ConvertFrom-Json).Phase); '3.46.1' }
            # The host identifier may be one of the two fixed ones (on Linux hosts), which a literal would duplicate.
            $assetMachines = @{ 'linux-x64' = 62; 'linux-musl-x64' = 62 }
            $assetMachines[$script:rid] = 62
            $script:assets = New-ProbeAssets $assetMachines
        }

        It 'saves each phase before its load and completes the report' {
            Invoke-QuietScriptProbeContainerRuntime -OutputPath $script:output -AssetsRoot $script:assets -ExpectedRuntimeIdentifier 'linux-x64' -Confirm:$false
            # The raw identifier is the real host's: on a musl host its library does not match the doubled glibc host and is not loaded.
            $rawLoads = $script:rid -notlike '*-musl-*'
            @($script:phases) | Should -Be @(@(if ($rawLoads) { 'RawNativeLoad' }) + 'ExpectedNativeLoad')
            $text = [IO.File]::ReadAllText($script:output)
            $text | Should -Not -Match "`r"
            $report = $text | ConvertFrom-Json
            $report.Phase | Should -BeExactly 'Complete'
            $report.HostExecutable | Should -BeExactly ([Environment]::ProcessPath)
            $report.ElfMachine | Should -Be 62
            $report.Libc | Should -BeExactly 'Gnu'
            $report.OSRelease.ID | Should -BeExactly 'ubuntu'
            $report.RawNative.Outcome | Should -BeExactly $(if ($rawLoads) { 'Success' } else { 'SkippedIncompatibleHost' })
            $report.RawNative.Path | Should -BeExactly (Get-ProbeAsset $script:assets $script:rid)
            $report.ExpectedNative.Outcome | Should -BeExactly 'Success'
            $report.ExpectedNative.Path | Should -BeExactly (Get-ProbeAsset $script:assets 'linux-x64')
        }

        It 'checks the expected identifier against the host C library' {
            Invoke-QuietScriptProbeContainerRuntime -OutputPath $script:output -AssetsRoot $script:assets -ExpectedRuntimeIdentifier 'linux-musl-x64' -Confirm:$false
            $report = Get-Content -LiteralPath $script:output -Raw | ConvertFrom-Json
            $report.ExpectedNative.Outcome | Should -BeExactly 'SkippedIncompatibleHost'
            $report.ExpectedNative.Path | Should -BeExactly (Get-ProbeAsset $script:assets 'linux-musl-x64')
        }

        It 'leaves the last saved phase when a load crashes' {
            Mock Invoke-QuietRuntimeNativeProbe -ModuleName 'Probe-ContainerRuntime' { throw 'native crash' }
            { Invoke-QuietScriptProbeContainerRuntime -OutputPath $script:output -AssetsRoot $script:assets -ExpectedRuntimeIdentifier 'linux-x64' -Confirm:$false } | Should -Throw '*native crash*'
            $report = Get-Content -LiteralPath $script:output -Raw | ConvertFrom-Json
            $report.Phase | Should -BeExactly 'RawNativeLoad'
            $report.RawNative | Should -BeNullOrEmpty
        }

        It 'fails without an asset inventory' {
            [IO.File]::Delete([IO.Path]::Combine($script:assets, 'assets.json'))
            { Invoke-QuietScriptProbeContainerRuntime -OutputPath $script:output -AssetsRoot $script:assets -ExpectedRuntimeIdentifier 'linux-x64' -Confirm:$false } | Should -Throw
            [IO.File]::Exists($script:output) | Should -BeFalse
        }
    }

    Context 'On a Linux host' -Skip:(!$IsLinux) {
        It 'reports the real host identity and refuses a loadable library without the SQLite export' {
            $machine = if ([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -eq 'Arm64') { 183 } else { 62 }
            $root = [IO.Path]::Combine($TestDrive, 'real-' + [guid]::NewGuid().ToString('N'))
            $asset = Get-ProbeAsset $root $script:rid
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($asset))
            [IO.File]::Copy($script:hostLibrary, $asset)
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'assets.json')) -Text (ConvertTo-Json -InputObject @(@{ Rid = $script:rid; SHA256 = (Get-FileHash -LiteralPath $asset -Algorithm SHA256).Hash }) -Depth 4)
            $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.json')
            $expected = if ($script:rid -like 'linux-musl-*') { 'linux-x64' } else { 'linux-musl-x64' }
            Invoke-QuietScriptProbeContainerRuntime -OutputPath $output -AssetsRoot $root -ExpectedRuntimeIdentifier $expected -Confirm:$false
            $report = Get-Content -LiteralPath $output -Raw | ConvertFrom-Json
            $report.Phase | Should -BeExactly 'Complete'
            $report.Linux | Should -BeTrue
            $report.ElfMachine | Should -Be $machine
            $report.Libc | Should -BeIn @('Gnu', 'Musl')
            $report.OSRelease.ID | Should -Not -BeNullOrEmpty
            $report.RawNative.Outcome | Should -BeExactly 'Failed'
            $report.RawNative.Error | Should -Match 'sqlite3_libversion'
            $report.ExpectedNative.Outcome | Should -BeExactly 'Missing'
        }
    }
}
