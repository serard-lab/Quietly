#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # TestImport counts the product handlers; a stand-in lets the module-scoped double bind it without the product.
    function global:Get-QuietHandler { throw 'QuietHandlerStandInCalled' }
    $script:packageModule = Import-QuietTestLibrary -Name 'Test-WorkspacePackage'
    & $packageModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:checkout = & $packageModule { Split-Path (Split-Path (Split-Path $ExecutionContext.SessionState.Module.Path -Parent) -Parent) -Parent }
    $script:core = 'Fake.Core'
    $script:tests = 'Fake.Core.Tests'

    function Get-Sha([byte[]]$Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)) }
    function New-PackageFile([string]$Path, [string]$Text) { [pscustomobject]@{ Path = $Path; Content = [Text.Encoding]::UTF8.GetBytes($Text) } }
    function Get-DefaultFiles([string]$Name) {
        if ($Name -ceq $core) { @((New-PackageFile "$core.psd1" '@{}'), (New-PackageFile "$core.psm1" 'function Get-Fake {}'), (New-PackageFile 'lib/engine.dll' ('e' * 300))) }
        else { @((New-PackageFile "$tests.psd1" '@{}'), (New-PackageFile 'Fixture.Tests.ps1' 'Describe {}')) }
    }

    function New-PackageArchive {
        param([string]$Path, [object[]]$Entries, [string]$Comment)
        $stream = [IO.File]::Create($Path)
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
        try {
            if ($Comment) { $zip.Comment = $Comment }
            foreach ($item in $Entries) {
                $entry = $zip.CreateEntry($item.Name, [IO.Compression.CompressionLevel]::Optimal)
                if ($item.Contains('Mode')) { $entry.ExternalAttributes = [int]$item.Mode -shl 16 }
                $writer = $entry.Open()
                try { $writer.Write($item.Content, 0, $item.Content.Length) } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose(); $stream.Dispose() }
    }

    function Write-Package {
        param([string]$Name, [object[]]$Files = (Get-DefaultFiles $Name), [scriptblock]$EditManifest, [scriptblock]$EditEntries, [string]$Comment)
        $manifest = [ordered]@{ Module = $Name; Files = @($Files | ForEach-Object { [ordered]@{ Path = $_.Path; SHA256 = (Get-Sha $_.Content); Bytes = $_.Content.Length } }) }
        if ($EditManifest) { & $EditManifest $manifest }
        [IO.File]::WriteAllText([IO.Path]::Combine($packages, "$Name.manifest.json"), ($manifest | ConvertTo-Json -Depth 6))
        $entries = @($Files | ForEach-Object { @{ Name = "$Name/$($_.Path)"; Content = $_.Content } })
        if ($EditEntries) { $entries = @(& $EditEntries $entries) }
        New-PackageArchive ([IO.Path]::Combine($packages, "$Name.zip")) $entries $Comment
    }

    function Write-DefaultPackages { Write-Package $core; Write-Package $tests }

    function Set-EndOfDirectoryField {
        param([string]$Path, [int]$Offset, [long]$Value, [int]$Size = 2)
        $bytes = [IO.File]::ReadAllBytes($Path)
        for ($index = $bytes.Length - 22; $index -ge 0; $index--) { if ([BitConverter]::ToUInt32($bytes, $index) -eq 0x06054b50) { break } }
        $field = if ($Size -eq 2) { [BitConverter]::GetBytes([uint16]$Value) } else { [BitConverter]::GetBytes([uint32]$Value) }
        [Array]::Copy($field, 0, $bytes, $index + $Offset, $Size)
        [IO.File]::WriteAllBytes($Path, $bytes)
    }

    function Set-CentralDirectorySize {
        param([string]$Path, [string]$EntryName, [uint32]$Size)
        $bytes = [IO.File]::ReadAllBytes($Path)
        for ($index = 0; $index -le $bytes.Length - 46; $index++) {
            if ([BitConverter]::ToUInt32($bytes, $index) -ne 0x02014b50) { continue }
            $nameLength = [BitConverter]::ToUInt16($bytes, $index + 28)
            if ([Text.Encoding]::UTF8.GetString($bytes, $index + 46, $nameLength) -cne $EntryName) { continue }
            [Array]::Copy([BitConverter]::GetBytes($Size), 0, $bytes, $index + 24, 4)
            [IO.File]::WriteAllBytes($Path, $bytes)
            return
        }
        throw "CentralDirectoryEntryMissing: $EntryName"
    }

    function Invoke-PackageTest {
        param([hashtable]$Parameters = @{})
        Invoke-QuietScriptTestWorkspacePackage -PackageDirectory $packages -ExtractionDirectory $extract -Confirm:$false @Parameters
    }

    function Get-PackageHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\Get-QuietHandler' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietScriptTestWorkspacePackage' {
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:packages = [IO.Path]::Combine($root, 'packages')
        $script:extract = [IO.Path]::Combine($root, 'extract')
        $null = New-Item -ItemType Directory -Path $packages
        Mock Get-QuietWorkspaceProjects -ModuleName 'Test-WorkspacePackage' {
            $script:catalogueRoot = $WorkspaceRoot
            @([pscustomobject]@{ Name = $core; IsTest = $false }, [pscustomobject]@{ Name = $tests; IsTest = $true })
        }
        $script:swap = $null
        $script:manifestReads = 0
        Mock Get-Content -ModuleName 'Test-WorkspacePackage' {
            $script:manifestReads++
            if ($script:manifestReads -eq 2 -and $script:swap) { & $script:swap }
            [IO.File]::ReadAllText($LiteralPath)
        }
    }

    Context 'preview and success' {
        It 'previews the verification without reading packages or creating the destination' {
            $text = Get-PackageHostText { Invoke-QuietScriptTestWorkspacePackage -PackageDirectory $packages -ExtractionDirectory $extract -WhatIf }
            $text | Should -Match ([regex]::Escape('Execute automation: Test-WorkspacePackage'))
            $text | Should -Match ([regex]::Escape([IO.Path]::Combine($checkout, 'scripts', 'Test-WorkspacePackage.ps1')))
            [IO.Directory]::Exists($extract) | Should -BeFalse
            Should -Invoke Get-QuietWorkspaceProjects -ModuleName 'Test-WorkspacePackage' -Times 0 -Exactly
        }

        It 'verifies and extracts the complete package set without importing it' {
            Write-DefaultPackages
            $result = Invoke-PackageTest
            $result.Verified | Should -Be $true
            $result.Authenticated | Should -Be $false
            $result.ImportTested | Should -Be $false
            $result.ExtractionDirectory | Should -BeExactly $extract
            $result.Files | Should -Be 5
            $result.UncompressedBytes | Should -Be (3 + 20 + 300 + 3 + 11)
            $result.Handlers | Should -BeNullOrEmpty
            $result.Modules | Should -BeExactly @($core, $tests)
            , $result.ImportedModules | Should -BeOfType [object[]]
            $result.ImportedModules.Count | Should -Be 0
            [IO.File]::ReadAllText([IO.Path]::Combine($extract, $core, 'lib', 'engine.dll')) | Should -BeExactly ('e' * 300)
            [IO.File]::ReadAllText([IO.Path]::Combine($extract, $tests, 'Fixture.Tests.ps1')) | Should -BeExactly 'Describe {}'
            @([IO.Directory]::GetDirectories($root)) | Should -HaveCount 2
            $catalogueRoot | Should -BeExactly $checkout
        }

        It 'resolves relative directories against the current location' {
            Write-DefaultPackages
            Push-Location -LiteralPath $root
            try { $result = Invoke-QuietScriptTestWorkspacePackage -PackageDirectory 'packages' -ExtractionDirectory 'extract' -Confirm:$false }
            finally { Pop-Location }
            $result.ExtractionDirectory | Should -BeExactly $extract
            [IO.File]::Exists([IO.Path]::Combine($extract, $core, "$core.psd1")) | Should -BeTrue
        }

        It 'creates the owned destination with owner-only permissions' -Skip:$IsWindows {
            Write-DefaultPackages
            $null = Invoke-PackageTest
            [IO.File]::GetUnixFileMode($extract) | Should -Be ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute)
        }

        It 'creates the owned destination with a Unix mode on a Unix host' {
            Write-DefaultPackages
            $failure = Invoke-QuietTestAsPlatform -Module $packageModule -Platform Linux -ScriptBlock {
                try { $null = Invoke-PackageTest } catch { $_ }
            }
            if ($IsWindows) {
                # Windows has no Unix file mode: the call reaches the Unix branch and the platform refuses it.
                $failure.Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
                [IO.Directory]::Exists($extract) | Should -BeFalse
            }
            else {
                $failure | Should -BeNullOrEmpty
                [IO.File]::GetUnixFileMode($extract) | Should -Be ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute)
            }
        }

        It 'creates the owned destination as a plain directory on a Windows host' {
            Write-DefaultPackages
            $plain = [IO.Path]::Combine($root, 'plain')
            $null = [IO.Directory]::CreateDirectory($plain)
            $result = Invoke-QuietTestAsPlatform -Module $packageModule -Platform Windows -ScriptBlock { Invoke-PackageTest }
            $result.Verified | Should -Be $true
            # A Unix host shows which call created the directory: the plain one leaves the mode to the process defaults.
            if (!$IsWindows) { [IO.File]::GetUnixFileMode($extract) | Should -Be ([IO.File]::GetUnixFileMode($plain)) }
        }

        It 'stops at the first failed step' {
            Write-DefaultPackages
            { Use-QuietTestNonTerminatingError -Module $packageModule -Command 'Test-Path' -Action { Invoke-PackageTest } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            [IO.Directory]::Exists($extract) | Should -BeFalse
        }

        It 'refuses an existing destination before reading packages' {
            Write-DefaultPackages
            $null = New-Item -ItemType Directory -Path $extract
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ExtractionDirectoryAlreadyExists'
            Should -Invoke Get-QuietWorkspaceProjects -ModuleName 'Test-WorkspacePackage' -Times 0 -Exactly
        }

        It 'accepts exactly the file, size and count limits of the set' {
            Write-DefaultPackages
            $result = Invoke-PackageTest @{ MaxFiles = 5; MaxFileBytes = 300; MaxTotalBytes = 337 }
            $result.Files | Should -Be 5
        }

        It 'allows one manifest to declare exactly the file limit' {
            Write-DefaultPackages
            { Invoke-PackageTest @{ MaxFiles = 3 } } | Should -Throw -ExpectedMessage 'ArchiveSizeLimit'
        }

        It 'accepts an empty file' {
            Write-Package $core -Files @((Get-DefaultFiles $core) + @(New-PackageFile 'empty.txt' ''))
            Write-Package $tests
            $result = Invoke-PackageTest
            $result.Files | Should -Be 6
            [IO.FileInfo]::new([IO.Path]::Combine($extract, $core, 'empty.txt')).Length | Should -Be 0
        }

        It 'refuses a destination created while the packages were verified and removes its own staging directory' {
            Write-DefaultPackages
            $script:swap = { $null = New-Item -ItemType Directory -Path $script:extract }
            { Invoke-PackageTest } | Should -Throw
            @([IO.Directory]::GetDirectories($root) | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) | Should -BeExactly @('extract', 'packages')
            @([IO.Directory]::GetFileSystemEntries($extract)).Count | Should -Be 0
        }

        It 'refuses a set exceeding the <Limit> limit' -ForEach @(
            @{ Limit = 'file count'; Parameters = @{ MaxFiles = 4 } }
            @{ Limit = 'total size'; Parameters = @{ MaxTotalBytes = 336 } }
        ) {
            Write-DefaultPackages
            { Invoke-PackageTest $Parameters } | Should -Throw -ExpectedMessage 'ArchiveSizeLimit'
            [IO.Directory]::Exists($extract) | Should -BeFalse
        }

        It 'refuses a file larger than the per-file limit' {
            Write-DefaultPackages
            { Invoke-PackageTest @{ MaxFileBytes = 299 } } | Should -Throw -ExpectedMessage 'InvalidPackageFileMetadata'
        }
    }

    Context 'package set and manifests' {
        It 'requires exactly one manifest and one archive per catalogued module' -ForEach @(
            @{ Case = 'missing manifest'; Edit = { Remove-Item -LiteralPath ([IO.Path]::Combine($packages, "$tests.manifest.json")) } }
            @{ Case = 'missing archive'; Edit = { Remove-Item -LiteralPath ([IO.Path]::Combine($packages, "$tests.zip")) } }
            @{ Case = 'extra archive'; Edit = { Copy-Item -LiteralPath ([IO.Path]::Combine($packages, "$tests.zip")) ([IO.Path]::Combine($packages, 'extra.zip')) } }
            @{ Case = 'extra manifest'; Edit = { Copy-Item -LiteralPath ([IO.Path]::Combine($packages, "$tests.manifest.json")) ([IO.Path]::Combine($packages, 'extra.manifest.json')) } }
        ) {
            Write-DefaultPackages
            & $Edit
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'PackageSetIncompleteOrUnexpected'
        }

        It 'refuses a manifest larger than 8 MiB and accepts one of exactly 8 MiB' {
            Write-DefaultPackages
            $path = [IO.Path]::Combine($packages, "$tests.manifest.json")
            $json = [IO.File]::ReadAllText($path)
            [IO.File]::WriteAllText($path, $json + (' ' * (8388608 - [Text.Encoding]::UTF8.GetByteCount($json))))
            (Invoke-PackageTest).Verified | Should -Be $true
            Remove-Item -LiteralPath $extract -Recurse
            [IO.File]::AppendAllText($path, ' ')
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'PackageManifestTooLarge'
        }

        It 'refuses a manifest whose module <Case>' -ForEach @(
            @{ Case = 'is not catalogued'; Module = 'Other' }
            @{ Case = 'differs by case'; Module = 'fake.core' }
            @{ Case = 'does not match its file name'; Module = 'Fake.Core.Tests' }
        ) {
            Write-Package $core -EditManifest { param($m) $m.Module = $Module }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'UnexpectedPackageModule'
        }

        It 'refuses a package named in another case whose manifest declares <Case>' -ForEach @(
            @{ Case = 'the same lower-case module'; Module = 'fake.core' }
            @{ Case = 'the catalogued module'; Module = 'Fake.Core' }
        ) {
            Write-Package 'fake.core' -Files (Get-DefaultFiles $core) -EditManifest { param($m) $m.Module = $Module }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'UnexpectedPackageModule'
        }

        It 'refuses a manifest declaring more files than allowed' {
            Write-DefaultPackages
            { Invoke-PackageTest @{ MaxFiles = 2 } } | Should -Throw -ExpectedMessage 'PackageManifestFileLimit'
        }

        It 'refuses the unsafe declared path <Path>' -ForEach @(
            @{ Path = '' }, @{ Path = 'a\b' }, @{ Path = 'C:x' }, @{ Path = '/abs' }, @{ Path = "a$([char]0)b" }
            @{ Path = 'a/../b' }, @{ Path = './a' }, @{ Path = '..' }, @{ Path = 'a/' }, @{ Path = 'a//b' }, @{ Path = 'dir./x' }
            @{ Path = 'x ' }, @{ Path = 'a<b' }, @{ Path = 'a>b' }, @{ Path = 'a"b' }, @{ Path = 'a|b' }, @{ Path = 'a?b' }, @{ Path = 'a*b' }
            @{ Path = "tab`tx" }, @{ Path = 'con' }, @{ Path = 'CON.txt' }, @{ Path = 'sub/Nul' }, @{ Path = 'prn' }, @{ Path = 'aux.x' }
            @{ Path = 'com1' }, @{ Path = 'COM9.log' }, @{ Path = 'lpt1' }, @{ Path = 'lpt9.x' }, @{ Path = ('a' * 513) }, @{ Path = ('d/' + 'a' * 256) }
        ) {
            Write-Package $core -EditManifest { param($m) $m.Files += [ordered]@{ Path = $Path; SHA256 = 'A' * 64; Bytes = 1 } }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveUnsafePath'
        }

        It 'accepts portable names close to reserved ones' {
            # The longest entry name: 512 characters including the module folder, with a 255-character segment.
            $longest = ('a' * 255) + '/' + ('b' * (512 - $core.Length - 1 - 256))
            $files = @((Get-DefaultFiles $core) + @((New-PackageFile 'console.txt' 'c'), (New-PackageFile 'com10' 'c'), (New-PackageFile 'a.b/lpt' 'c'), (New-PackageFile $longest 'c')))
            Write-Package $core -Files $files
            Write-Package $tests
            (Invoke-PackageTest).Files | Should -Be 9
        }

        It 'bounds the archive entry name including its module folder' {
            $files = @((Get-DefaultFiles $core) + @(New-PackageFile (('a' * 255) + '/' + ('b' * (512 - $core.Length - 256))) 'c'))
            Write-Package $core -Files $files
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveUnsafePath'
        }

        It 'refuses paths duplicated <Case>' -ForEach @(
            @{ Case = 'exactly'; Duplicate = 'lib/engine.dll' }
            @{ Case = 'by case'; Duplicate = 'LIB/Engine.dll' }
        ) {
            Write-Package $core -EditManifest { param($m) $m.Files += [ordered]@{ Path = $Duplicate; SHA256 = 'A' * 64; Bytes = 1 } }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'DuplicatePackagePath'
        }

        It 'refuses file metadata with <Case>' -ForEach @(
            @{ Case = 'a lower-case hash'; Field = 'SHA256'; Value = ('a' * 64) }
            @{ Case = 'a short hash'; Field = 'SHA256'; Value = ('A' * 63) }
            @{ Case = 'a hash with a trailing line'; Field = 'SHA256'; Value = ('A' * 64 + "`n") }
            @{ Case = 'a string size'; Field = 'Bytes'; Value = '3' }
            @{ Case = 'a fractional size'; Field = 'Bytes'; Value = 3.5 }
            @{ Case = 'a negative size'; Field = 'Bytes'; Value = -1 }
            @{ Case = 'no size'; Field = 'Bytes'; Value = $null }
        ) {
            Write-Package $core -EditManifest { param($m) $m.Files[0][$Field] = $Value }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'InvalidPackageFileMetadata'
        }

        It 'refuses the test or capture file <File> in a business package' -ForEach @(
            @{ File = 'Core.Tests.ps1' }, @{ File = 'lib/SampleFixture.json' }, @{ File = 'data/run.sqlite' }
        ) {
            $files = @((Get-DefaultFiles $core) + @(New-PackageFile $File 'x'))
            Write-Package $core -Files $files
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'TestOrCaptureInBusinessPackage'
        }

        It 'allows test and capture files in a test companion package' {
            $files = @((Get-DefaultFiles $tests) + @((New-PackageFile 'lib/SampleFixture.json' 'x'), (New-PackageFile 'data/run.sqlite' 'x')))
            Write-Package $core
            Write-Package $tests -Files $files
            (Invoke-PackageTest).Files | Should -Be 7
        }

        It 'requires the module manifest in each package' {
            Write-Package $core -Files @((Get-DefaultFiles $core) | Select-Object -Skip 1)
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'PackageModuleManifestMissing'
        }
    }

    Context 'archive directory bounds' {
        It 'refuses an archive of <Bytes> bytes' -ForEach @(@{ Bytes = 21 }, @{ Bytes = 0 }) {
            Write-DefaultPackages
            [IO.File]::WriteAllBytes([IO.Path]::Combine($packages, "$core.zip"), [byte[]]::new($Bytes))
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveContainerSizeLimit'
        }

        It 'bounds the archive by the total size plus 16 MiB of metadata' {
            Write-DefaultPackages
            $path = [IO.Path]::Combine($packages, "$core.zip")
            $stream = [IO.File]::Open($path, [IO.FileMode]::Create)
            try { $stream.SetLength(16777216 + 1000) } finally { $stream.Dispose() }
            { Invoke-PackageTest @{ MaxTotalBytes = 1000 } } | Should -Throw -ExpectedMessage 'ArchiveDirectoryMissing'
            { Invoke-PackageTest @{ MaxTotalBytes = 999 } } | Should -Throw -ExpectedMessage 'ArchiveContainerSizeLimit'
        }

        It 'accepts the smallest archive and then finds its entries missing' {
            Write-DefaultPackages
            New-PackageArchive ([IO.Path]::Combine($packages, "$core.zip")) @()
            [IO.FileInfo]::new([IO.Path]::Combine($packages, "$core.zip")).Length | Should -Be 22
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'UnexpectedArchiveFiles'
        }

        It 'finds the record before the longest archive comment' {
            Write-Package $core -Comment ('c' * 65535)
            Write-Package $tests
            (Invoke-PackageTest).Verified | Should -Be $true
        }

        It 'ignores a record signature that starts too late to hold a record' {
            Write-DefaultPackages
            [IO.File]::WriteAllBytes([IO.Path]::Combine($packages, "$core.zip"), [byte[]](@(0x7a, 0x50, 0x4b, 0x05, 0x06) + @(0) * 17))
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveDirectoryMissing'
        }

        It 'refuses an archive without an end-of-directory record' {
            Write-DefaultPackages
            $path = [IO.Path]::Combine($packages, "$core.zip")
            [IO.File]::AppendAllText($path, 'x')
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveDirectoryMissing'
        }

        It 'skips a record signature that does not end the archive' {
            Write-DefaultPackages
            # A forged record declaring ZIP64 counts sits in the real record's comment, followed by two bytes, so its
            # own empty comment does not reach the end of the file.
            $path = [IO.Path]::Combine($packages, "$core.zip")
            $bytes = [IO.File]::ReadAllBytes($path)
            [Array]::Copy([BitConverter]::GetBytes([uint16]24), 0, $bytes, $bytes.Length - 2, 2)
            $forged = [byte[]](0x50, 0x4b, 0x05, 0x06, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x7a, 0x7a)
            [IO.File]::WriteAllBytes($path, [byte[]]($bytes + $forged))
            $failure = { Invoke-PackageTest } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Not -BeLike 'ArchiveDirectory*'
        }

        It 'refuses an end-of-directory record declaring <Case>' -ForEach @(
            @{ Case = 'ZIP64 entry counts'; Offset = 10; Value = 65535 }
            @{ Case = 'more entries than allowed'; Offset = 10; Value = 6 }
            @{ Case = 'another disk'; Offset = 4; Value = 1 }
            @{ Case = 'another directory disk'; Offset = 6; Value = 1 }
            @{ Case = 'a directory disk above 255'; Offset = 6; Value = 256 }
            @{ Case = 'a disk entry count unlike the total'; Offset = 8; Value = 2 }
            @{ Case = 'an oversized directory'; Offset = 12; Value = 5121; Size = 4 }
        ) {
            Write-DefaultPackages
            $size = if ($Size) { $Size } else { 2 }
            Set-EndOfDirectoryField ([IO.Path]::Combine($packages, "$core.zip")) $Offset $Value $size
            { Invoke-PackageTest @{ MaxFiles = 5 } } | Should -Throw -ExpectedMessage 'ArchiveDirectoryLimit'
        }

        It 'refuses ZIP64 entry counts even under a larger file limit' {
            Write-DefaultPackages
            $path = [IO.Path]::Combine($packages, "$core.zip")
            Set-EndOfDirectoryField $path 8 65535
            Set-EndOfDirectoryField $path 10 65535
            { Invoke-PackageTest @{ MaxFiles = 100000 } } | Should -Throw -ExpectedMessage 'ArchiveDirectoryLimit'
        }

        It 'lets a directory of exactly the allowed size reach the archive reader' {
            Write-DefaultPackages
            Set-EndOfDirectoryField ([IO.Path]::Combine($packages, "$core.zip")) 12 5120 4
            (Invoke-PackageTest @{ MaxFiles = 5 }).Verified | Should -Be $true
        }
    }

    Context 'archive entries' {
        It 'refuses an archive whose entry count differs from the manifest' {
            Write-Package $core -EditEntries { param($entries) $entries; @{ Name = "$core/extra.txt"; Content = [byte[]](1) } }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'UnexpectedArchiveFiles'
        }

        It 'refuses an unsafe archive entry name' {
            Write-Package $core -EditEntries { param($entries) $entries[0].Name = "$core/a/../$core.psd1"; $entries }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveUnsafePath'
        }

        # Discovery runs before BeforeAll names the modules: each case is a format, filled in when it runs.
        It 'refuses an entry outside its module folder <Case>' -ForEach @(
            @{ Case = 'in another module'; Format = '{1}/{0}.psd1' }
            @{ Case = 'differing by case'; Format = 'fake.core/{0}.psd1' }
            @{ Case = 'without separator'; Format = '{0}{0}.psd1' }
        ) {
            # Write-Package has its own $Name, which the edit block would read: the entry name has a name of its own.
            $entryName = $Format -f $core, $tests
            Write-Package $core -EditEntries { param($entries) $entries[0].Name = $entryName; $entries }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveModuleBoundaryViolation'
        }

        It 'refuses <Case> archive entries' -ForEach @(
            @{ Case = 'undeclared'; Edit = { param($entries) $entries[2].Name = "$core/lib/other.dll"; $entries } }
            @{ Case = 'duplicated'; Edit = { param($entries) $entries[2].Name = $entries[1].Name; $entries } }
        ) {
            Write-Package $core -EditEntries $Edit
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'UndeclaredOrDuplicateArchiveFile'
        }

        It 'refuses an entry with the special file mode <Mode>' -ForEach @(@{ Mode = 0xA1FF }, @{ Mode = 0x41ED }, @{ Mode = 0x11B6 }) {
            Write-Package $core -EditEntries { param($entries) $entries[1].Mode = $Mode; $entries }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveSpecialFileRejected'
        }

        It 'accepts the file mode <Case>' -ForEach @(
            @{ Case = 'of a regular file'; Mode = 0x81A4 }
            @{ Case = 'of an executable regular file'; Mode = 0x81ED }
            @{ Case = 'that the archiver left out'; Mode = 0 }
        ) {
            Write-Package $core -EditEntries { param($entries) $entries[1].Mode = $Mode; $entries }
            Write-Package $tests
            (Invoke-PackageTest).Verified | Should -Be $true
        }

        It 'releases every archive once the verification ends' {
            # An exclusive open fails while a validation or extraction handle is still open: a sharing
            # violation on Windows, the shared lock .NET takes for read-only opens elsewhere.
            Write-Package $core
            Write-Package $tests
            (Invoke-PackageTest).Verified | Should -Be $true
            foreach ($name in @($core, $tests)) {
                $stream = [IO.File]::Open([IO.Path]::Combine($packages, "$name.zip"), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $stream.Dispose()
            }
        }

        It 'refuses an entry whose size differs from its declaration' {
            Write-Package $core -EditManifest { param($m) $m.Files[2].Bytes = 301 }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveSizeLimit'
        }

        It 'refuses an entry whose decompressed data falls short of its directory size' {
            Write-Package $core -EditManifest { param($m) $m.Files[2].Bytes = 301 }
            Write-Package $tests
            Set-CentralDirectorySize ([IO.Path]::Combine($packages, "$core.zip")) "$core/lib/engine.dll" 301
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveTruncatedFile'
        }

        It 'refuses an entry whose decompressed data exceeds its directory size' {
            # The .NET reader stops at the directory size. Depending on the runtime patch it fails its own CRC check
            # first, or it returns the cut data and the library's hash check refuses it; either way nothing is extracted.
            Write-Package $core -EditManifest { param($m) $m.Files[2].Bytes = 299 }
            Write-Package $tests
            Set-CentralDirectorySize ([IO.Path]::Combine($packages, "$core.zip")) "$core/lib/engine.dll" 299
            $failure = { Invoke-PackageTest } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Match 'CRC32|\AArchiveHashMismatch\z'
            [IO.Directory]::Exists($extract) | Should -BeFalse
        }

        It 'refuses an entry whose content differs from its declared hash' {
            Write-Package $core -EditEntries { param($entries) $entries[2].Content = [Text.Encoding]::UTF8.GetBytes('f' * 300); $entries }
            Write-Package $tests
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveHashMismatch'
            [IO.Directory]::Exists($extract) | Should -BeFalse
        }
    }

    Context 'archives replaced after validation' {
        BeforeEach {
            Write-DefaultPackages
            $script:corePath = [IO.Path]::Combine($packages, "$core.zip")
            $script:coreFiles = @(Get-DefaultFiles $core)
        }

        It 'detects a replaced archive whose <Case>' -ForEach @(
            @{ Case = 'entry left the module folder'; Edit = { param($entries) $entries[0].Name = "$tests/$core.psd1"; $entries } }
            @{ Case = 'entry is undeclared'; Edit = { param($entries) $entries[2].Name = "$core/lib/other.dll"; $entries } }
            @{ Case = 'entry changed size'; Edit = { param($entries) $entries[2].Content = [byte[]]::new(301); $entries } }
            @{ Case = 'entry changed content'; Edit = { param($entries) $entries[2].Content = [Text.Encoding]::UTF8.GetBytes('f' * 300); $entries } }
            @{ Case = 'entry disappeared'; Edit = { param($entries) $entries[0..1] } }
        ) {
            $script:swapEdit = $Edit
            $script:swap = { New-PackageArchive $script:corePath @(& $script:swapEdit @($script:coreFiles | ForEach-Object { @{ Name = "$core/$($_.Path)"; Content = $_.Content } })) }
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveChangedAfterValidation'
        }

        It 'writes no file of a replaced entry that is <Case>' -ForEach @(
            @{ Case = 'outside the module folder'; Index = 0; Name = 'Fake.Core_Fake.Core.psd1'; Content = $null; Unwritten = 'Fake.Core_Fake.Core.psd1' }
            @{ Case = 'undeclared'; Index = 2; Name = 'Fake.Core/lib/other.dll'; Content = $null; Unwritten = 'Fake.Core/lib/other.dll' }
            @{ Case = 'resized'; Index = 2; Name = $null; Content = 301; Unwritten = 'Fake.Core/lib/engine.dll' }
        ) {
            $script:swapCase = @{ Index = $Index; Name = $Name; Content = $Content }
            $script:swap = {
                $entries = @($script:coreFiles | ForEach-Object { @{ Name = "$core/$($_.Path)"; Content = $_.Content } })
                if ($script:swapCase.Name) { $entries[$script:swapCase.Index].Name = $script:swapCase.Name }
                if ($script:swapCase.Content) { $entries[$script:swapCase.Index].Content = [byte[]]::new($script:swapCase.Content) }
                New-PackageArchive $script:corePath $entries
            }
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveChangedAfterValidation'
            [IO.File]::Exists([IO.Path]::Combine($extract, $Unwritten)) | Should -BeFalse
        }

        It 'detects a replaced archive with an unsafe entry name' {
            $script:swap = { New-PackageArchive $script:corePath @(@{ Name = "$core/../x"; Content = [byte[]](1) }) }
            { Invoke-PackageTest } | Should -Throw -ExpectedMessage 'ArchiveUnsafePath'
        }
    }

    Context 'import smoke test' {
        BeforeEach {
            Write-DefaultPackages
            $script:imports = [Collections.Generic.List[object]]::new()
            $script:modulePath = $env:PSModulePath
            # The catalogue import is already satisfied by the preloaded module.
            Mock Import-Module -ModuleName 'Test-WorkspacePackage' {}
            Mock Import-Module -ModuleName 'Test-WorkspacePackage' -ParameterFilter { "$Name" -like '*.psd1' } {
                $script:imports.Add([pscustomobject]@{ Name = "$Name"; ModulePath = $env:PSModulePath; Force = [bool]$Force })
                if ($script:importFails) { throw 'ImportBroken' }
            }
            Mock Get-QuietHandler -ModuleName 'Test-WorkspacePackage' { 1..3 | ForEach-Object { [pscustomobject]@{ Id = $_ } } }
            $script:importFails = $false
        }

        It 'imports only the business modules from the extraction and counts their handlers' {
            $result = Invoke-PackageTest @{ TestImport = $true }
            $result.ImportTested | Should -Be $true
            $result.Handlers | Should -Be 3
            $result.ImportedModules | Should -BeExactly @($core)
            $imports.Count | Should -Be 1
            $imports[0].Name | Should -BeExactly ([IO.Path]::Combine($extract, "$core/$core.psd1"))
            $imports[0].Force | Should -BeTrue
            $imports[0].ModulePath | Should -BeExactly ($extract + [IO.Path]::PathSeparator + $modulePath)
            $env:PSModulePath | Should -BeExactly $modulePath
        }

        It 'restores the module path when an import fails' {
            $script:importFails = $true
            { Invoke-PackageTest @{ TestImport = $true } } | Should -Throw -ExpectedMessage 'ImportBroken'
            $env:PSModulePath | Should -BeExactly $modulePath
        }
    }
}

Describe 'Copy-PackageEntryBounded' {
    It 'stops reading an entry that grows past its declared size' {
        $stream = [IO.MemoryStream]::new([byte[]]::new(10))
        try { { & $packageModule { param($Stream) Copy-PackageEntryBounded $Stream 5 } $stream } | Should -Throw -ExpectedMessage 'ArchiveActualSizeLimit' }
        finally { $stream.Dispose() }
    }

    It 'writes whole 32 KiB buffers until the entry exceeds its declared size' {
        $source = [IO.MemoryStream]::new([byte[]]::new(32769))
        $written = [IO.MemoryStream]::new()
        try {
            { & $packageModule { param($Source, $Written) Copy-PackageEntryBounded $Source 32768 $Written } $source $written } | Should -Throw -ExpectedMessage 'ArchiveActualSizeLimit'
            $written.Length | Should -Be 32768
        }
        finally { $source.Dispose(); $written.Dispose() }
    }
}
