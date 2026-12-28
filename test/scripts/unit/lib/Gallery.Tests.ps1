#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:gallery=Import-QuietTestLibrary -Name 'Gallery'
    $script:newZip={
        param([Collections.IDictionary]$Entries)
        $path=[IO.Path]::Combine($TestDrive,'z-'+[guid]::NewGuid().ToString('N')+'.zip')
        $zip=[IO.Compression.ZipFile]::Open($path,[IO.Compression.ZipArchiveMode]::Create)
        try{
            foreach($entry in $Entries.GetEnumerator()){
                $stream=$zip.CreateEntry($entry.Key).Open()
                try{if($entry.Value -is [byte[]]){$bytes=$entry.Value}else{$bytes=[Text.Encoding]::UTF8.GetBytes([string]$entry.Value)};$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
            }
        }finally{$zip.Dispose()}
        $path
    }
    $script:withEntry={
        param([string]$Zip,[string]$Name,[scriptblock]$Action)
        $archive=[IO.Compression.ZipFile]::OpenRead($Zip)
        try{& $Action $archive.GetEntry($Name)}finally{$archive.Dispose()}
    }
    $script:withArchive={
        param([string]$Zip,[scriptblock]$Action)
        $archive=[IO.Compression.ZipFile]::OpenRead($Zip)
        try{& $Action $archive}finally{$archive.Dispose()}
    }
    # The workspace two levels above the loaded library: the checkout, or a mutation slot copy.
    $script:repoRoot=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:gallery.Path),'..','..'))
    # A ReadyToRun image: the runtime's own CoreLib is compiled ReadyToRun on every supported platform.
    $script:r2r=[IO.File]::ReadAllBytes([object].Assembly.Location)
    $reader=[Reflection.PortableExecutable.PEReader]::new([IO.MemoryStream]::new($script:r2r))
    try{
        $cor=$reader.PEHeaders.CorHeader
        $offset=0
        if(!$cor -or !$reader.PEHeaders.TryGetDirectoryOffset($cor.ManagedNativeHeaderDirectory,[ref]$offset) -or [BitConverter]::ToUInt32($script:r2r,$offset) -ne 0x00525452){throw 'The runtime CoreLib is not a ReadyToRun image.'}
        $script:r2rSignatureOffset=$offset
        # IMAGE_COR20_HEADER.ManagedNativeHeader.Size is at byte 68 of the CLR header.
        $script:r2rSizeOffset=$reader.PEHeaders.CorHeaderStartOffset+68
    }finally{$reader.Dispose()}
    $script:patchR2r={
        param([int]$Offset,[int]$Value,[int]$Length=0)
        $bytes=[byte[]]::new([Math]::Max($Length,$script:r2r.Length))
        [Array]::Copy($script:r2r,$bytes,$script:r2r.Length)
        if($Offset){[BitConverter]::GetBytes($Value).CopyTo($bytes,$Offset)}
        ,$bytes
    }
}

Describe 'Get-QuietGalleryVersion' {
    It 'splits <Version> into <Base> and <Label>' -ForEach @(
        @{Version='1.2.3';Base='1.2.3';Label=''}
        @{Version='10.0.0-preview00000042a0001';Base='10.0.0';Label='preview00000042a0001'}
        @{Version='1.2.3-rc-1';Base='1.2.3';Label='rc-1'}
    ) {
        $info=Get-QuietGalleryVersion $Version
        $info.Version|Should -BeExactly $Version
        $info.BaseVersion|Should -BeExactly $Base
        $info.Prerelease|Should -BeExactly $Label
    }

    It 'rejects <Version>' -ForEach @(@{Version='1.2.3-K'},@{Version='1.2'},@{Version='1.2.3.4'},@{Version='1.2.3-rc.1'},@{Version='1.2.3-1rc'},@{Version='1.2.3+build'},@{Version='v1.2.3'},@{Version=''},@{Version='2.3.4-'},@{Version='2.3.4-preview/other'},@{Version='99999999999.0.0'}) {
        {Get-QuietGalleryVersion $Version}|Should -Throw -ExpectedMessage 'GalleryReleaseVersionMismatch'
    }
}

Describe 'New-QuietGalleryPreviewVersion' {
    It 'pads the run number and attempt so previews sort lexically' {
        New-QuietGalleryPreviewVersion '1.2.3' '42' '2'|Should -BeExactly '1.2.3-preview00000042a0002'
        New-QuietGalleryPreviewVersion '1.2.3' '99999999' '9999'|Should -BeExactly '1.2.3-preview99999999a9999'
        New-QuietGalleryPreviewVersion '1.2.3' '1'|Should -BeExactly '1.2.3-preview00000001a0001'
        (New-QuietGalleryPreviewVersion '1.2.3' '9' '1') -lt (New-QuietGalleryPreviewVersion '1.2.3' '10' '1')|Should -BeTrue
    }

    It 'rejects a prerelease base version' {
        {New-QuietGalleryPreviewVersion '1.2.3-rc' '1'}|Should -Throw -ExpectedMessage 'GalleryPreviewBaseVersionInvalid'
    }

    It 'rejects the run number <Number>' -ForEach @(@{Number='0'},@{Number='100000000'},@{Number='-1'},@{Number='+1'},@{Number=' 1'},@{Number='1e3'},@{Number=''},@{Number='١'},@{Number="1`0"}) {
        {New-QuietGalleryPreviewVersion '1.2.3' $Number}|Should -Throw -ExpectedMessage 'GalleryPreviewCounterInvalid'
    }

    It 'rejects the attempt <Attempt>' -ForEach @(@{Attempt='0'},@{Attempt='10000'},@{Attempt='x'},@{Attempt="1`0"}) {
        {New-QuietGalleryPreviewVersion '1.2.3' '1' $Attempt}|Should -Throw -ExpectedMessage 'GalleryPreviewAttemptInvalid'
    }
}

Describe 'Get-QuietGalleryModuleVersion' {
    It 'appends the prerelease label when one is declared' {
        Get-QuietGalleryModuleVersion @{ModuleVersion='1.2.3'}|Should -BeExactly '1.2.3'
        Get-QuietGalleryModuleVersion @{ModuleVersion='1.2.3';PrivateData=@{PSData=@{Prerelease='preview1'}}}|Should -BeExactly '1.2.3-preview1'
        Get-QuietGalleryModuleVersion @{ModuleVersion='2.3.4';PrivateData=@{PSData=@{Prerelease='preview'}}}|Should -BeExactly '2.3.4-preview'
        Get-QuietGalleryModuleVersion @{ModuleVersion='2.3.4';PrivateData=@{PSData=@{Prerelease='beta2'}}}|Should -BeExactly '2.3.4-beta2'
        Get-QuietGalleryModuleVersion @{ModuleVersion='1.2.3';PrivateData=@{PSData=@{Prerelease=''}}}|Should -BeExactly '1.2.3'
        Get-QuietGalleryModuleVersion @{ModuleVersion='1.2.3';PrivateData=@{Quietly=@{}}}|Should -BeExactly '1.2.3'
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a four-part version';Manifest=@{ModuleVersion='1.2.3.4'}}
        @{Case='a missing version';Manifest=@{}}
        @{Case='a prerelease label inside ModuleVersion';Manifest=@{ModuleVersion='1.2.3-rc'}}
        @{Case='a dotted label';Manifest=@{ModuleVersion='1.2.3';PrivateData=@{PSData=@{Prerelease='rc.1'}}}}
    ) {
        {Get-QuietGalleryModuleVersion $Manifest}|Should -Throw -ExpectedMessage 'GalleryReleaseVersionMismatch'
    }
}

Describe 'Read-QuietGalleryManifest' {
    It 'reads a literal manifest from an archive entry' {
        $zip=& $script:newZip ([ordered]@{'M.psd1'="@{ RootModule = 'M.psm1'; ModuleVersion = '1.0.0'; RequiredModules = @('Core') }"})
        $manifest=& $script:withEntry $zip 'M.psd1' {param($e) Read-QuietGalleryManifest $e}
        $manifest.RootModule|Should -BeExactly 'M.psm1'
        $manifest.RequiredModules|Should -Be @('Core')
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='executable code';Text="Remove-Item x; @{ RootModule = 'M.psm1' }"}
        @{Case='a computed value';Text="@{ RootModule = (Get-Date) }"}
        @{Case='an array';Text="@(1)"}
        @{Case='invalid syntax';Text="@{ RootModule = "}
        @{Case='a manifest of 64 KiB plus one byte';Text="@{ RootModule = 'M.psm1' }".PadRight(64KB+1)}
        @{Case='a trailing syntax error after a literal table';Text="@{ RootModule = 'M.psm1' }}"}
        @{Case='a statement that is not a pipeline';Text="if(1){ @{ RootModule = 'M.psm1' } }"}
        @{Case='an assignment';Text='$x = @{ RootModule = ''M.psm1'' }'}
        @{Case='a redirected table';Text="@{ RootModule = 'M.psm1' } > out.txt"}
    ) {
        $zip=& $script:newZip ([ordered]@{'M.psd1'=$Text})
        {& $script:withEntry $zip 'M.psd1' {param($e) Read-QuietGalleryManifest $e}}|Should -Throw -ExpectedMessage 'GalleryModuleManifestInvalid'
    }

    It 'rejects a missing entry' {
        {Read-QuietGalleryManifest $null}|Should -Throw -ExpectedMessage 'GalleryModuleManifestInvalid'
    }

    It 'accepts a manifest of exactly 64 KiB' {
        $text="@{ RootModule = 'M.psm1' }`n#"
        $zip=& $script:newZip ([ordered]@{'M.psd1'=($text+('x'*(65536-$text.Length)))})
        (& $script:withEntry $zip 'M.psd1' {param($e) Read-QuietGalleryManifest $e}).RootModule|Should -BeExactly 'M.psm1'
    }

    It 'rejects bytes that are not UTF-8' {
        $zip=& $script:newZip ([ordered]@{'M.psd1'=[byte[]](0x40,0x7B,0x20,0xFF,0x20,0x7D)})
        {& $script:withEntry $zip 'M.psd1' {param($e) Read-QuietGalleryManifest $e}}|Should -Throw
    }
}

Describe 'Bounded archive entry reading' {
    BeforeAll {
        $script:entryZip=& $script:newZip ([ordered]@{'four'='abcd';'bom'=[byte[]](0xEF,0xBB,0xBF,0x61)})
        $script:readText={param([string]$Name,[long]$Limit) & $script:withEntry $script:entryZip $Name {param($e) & $script:gallery {param($x,$l) Read-QuietGalleryEntryText $x $l 'EntryRefused'} $e $Limit}}
    }

    It 'reads an entry of exactly the limit and refuses one byte more' {
        & $script:readText 'four' 4|Should -BeExactly 'abcd'
        {& $script:readText 'four' 3}|Should -Throw -ExpectedMessage 'EntryRefused'
    }

    It 'refuses a missing entry with the caller error' {
        {& $script:readText 'absent' 100}|Should -Throw -ExpectedMessage 'EntryRefused'
    }

    It 'refuses bytes that are not UTF-8 instead of replacing them' {
        $zip=& $script:newZip ([ordered]@{'bad'=[byte[]](0x61,0xFF)})
        {& $script:withEntry $zip 'bad' {param($e) & $script:gallery {param($x) Read-QuietGalleryEntryText $x 100 'EntryRefused'} $e}}|Should -Throw -ExceptionType ([Management.Automation.MethodInvocationException])
    }

    It 'drops a UTF-8 byte order mark' {
        & $script:readText 'bom' 4|Should -BeExactly 'a'
    }

    It 'returns the exact bytes of an entry' {
        $bytes=& $script:withEntry $script:entryZip 'four' {param($e) & $script:gallery {param($x) Read-QuietGalleryEntryBytes $x 4 'EntryRefused'} $e}
        $bytes|Should -BeOfType [byte]
        [Text.Encoding]::ASCII.GetString($bytes)|Should -BeExactly 'abcd'
    }
}

Describe 'Read-QuietGalleryXml' {
    It 'reads a bounded package document' {
        $zip=& $script:newZip ([ordered]@{'M.nuspec'='<package><metadata><id>M</id></metadata></package>'})
        $xml=& $script:withEntry $zip 'M.nuspec' {param($e) Read-QuietGalleryXml $e}
        $xml|Should -BeOfType [Xml.XmlDocument]
        $xml.package.metadata.id|Should -BeExactly 'M'
    }

    It 'refuses a DTD and malformed XML' -ForEach @(@{Text='<!DOCTYPE p [<!ENTITY x SYSTEM "file:///etc/passwd">]><p>&x;</p>'},@{Text='<p>'}) {
        $zip=& $script:newZip ([ordered]@{'M.nuspec'=$Text})
        {& $script:withEntry $zip 'M.nuspec' {param($e) Read-QuietGalleryXml $e}}|Should -Throw -ExpectedMessage 'GalleryNuspecUnsafeXml'
    }

    It 'refuses a document over 64 KiB' {
        $zip=& $script:newZip ([ordered]@{'M.nuspec'='<p/>'.PadRight(64KB+1)})
        {& $script:withEntry $zip 'M.nuspec' {param($e) Read-QuietGalleryXml $e}}|Should -Throw -ExpectedMessage 'GalleryNuspecTooLarge'
    }

    It 'reads a document of exactly 64 KiB' {
        $zip=& $script:newZip ([ordered]@{'M.nuspec'=('<p>'+('x'*(65536-7))+'</p>')})
        (& $script:withEntry $zip 'M.nuspec' {param($e) Read-QuietGalleryXml $e}).p.Length|Should -Be (65536-7)
    }

    It 'refuses a missing entry' {
        {Read-QuietGalleryXml $null}|Should -Throw -ExpectedMessage 'GalleryNuspecMissing'
    }
}

Describe 'Get-QuietGalleryModuleIdentity and Copy-QuietGalleryCoreModule' {
    BeforeEach {
        $source=[IO.Path]::Combine($TestDrive,'src-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'Sample.Core.psm1')) 'function Get-Sample { 1 }'
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'Sample.Core.psd1')) "@{ RootModule = 'Sample.Core.psm1'; ModuleVersion = '1.2.3'; GUID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee' }"
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'lib','engine','Quietly.Engine.dll')) 'binary'
        $staging=[IO.Path]::Combine($TestDrive,'stage-'+[guid]::NewGuid().ToString('N'))
    }

    It 'requires the sibling manifest of the module' {
        (Get-QuietGalleryModuleIdentity ([IO.Path]::Combine($source,'Sample.Core.psm1'))).GUID|Should -BeExactly 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        Remove-Item -LiteralPath ([IO.Path]::Combine($source,'Sample.Core.psd1'))
        {Get-QuietGalleryModuleIdentity ([IO.Path]::Combine($source,'Sample.Core.psm1'))}|Should -Throw -ExpectedMessage 'ModulePackageManifestRequired'
    }

    It 'copies the module tree into a staging directory named after the package' {
        $target=[IO.Path]::Combine($staging,'Sample.Core')
        Copy-QuietGalleryCoreModule -SourceDirectory $source -ModuleDirectory $target
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'lib','engine','Quietly.Engine.dll'))|Should -BeExactly 'binary'
        [IO.File]::ReadAllBytes([IO.Path]::Combine($target,'Sample.Core.psd1'))|Should -Be ([IO.File]::ReadAllBytes([IO.Path]::Combine($source,'Sample.Core.psd1')))
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a staging directory of another name';Error='GalleryStagingNameInvalid';Setup={$script:target=[IO.Path]::Combine($staging,'Quietly')}}
        @{Case='a staging directory with different casing';Error='GalleryStagingNameInvalid';Setup={$script:target=[IO.Path]::Combine($staging,'sample.core')}}
        @{Case='an existing staging directory';Error='GalleryStagingAlreadyExists';Setup={$script:target=[IO.Path]::Combine($staging,'Sample.Core');[void][IO.Directory]::CreateDirectory($script:target)}}
        @{Case='two root modules';Error='GallerySourceRootModuleInvalid';Setup={$null=New-QuietTestFile ([IO.Path]::Combine($source,'Other.psm1')) '';$script:target=[IO.Path]::Combine($staging,'Sample.Core')}}
    ) {
        & $Setup
        {Copy-QuietGalleryCoreModule -SourceDirectory $source -ModuleDirectory $script:target}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a staged copy whose <Field> differs from the source' -ForEach @(@{Field='Name'},@{Field='GUID'},@{Field='Version'}) {
        $script:identityCalls=0;$script:changedField=$Field
        Mock Get-QuietGalleryModuleIdentity -ModuleName Gallery {
            $script:identityCalls++
            $identity=[ordered]@{Name='Sample.Core';GUID='aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';Version='1.2.3-rc'}
            if($script:identityCalls -gt 1){$identity[$script:changedField]=$identity[$script:changedField].ToUpperInvariant()}
            [pscustomobject]$identity
        }
        {Copy-QuietGalleryCoreModule -SourceDirectory $source -ModuleDirectory ([IO.Path]::Combine($staging,'Sample.Core'))}|Should -Throw -ExpectedMessage 'GalleryStagedIdentityChanged'
        $script:identityCalls|Should -Be 2
    }
}

Describe 'Set-QuietGalleryStagedPrerelease' {
    BeforeEach {
        $directory=[IO.Path]::Combine($TestDrive,'staged-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'Sample.psm1')) ''
        $manifest=[IO.Path]::Combine($directory,'Sample.psd1')
        New-ModuleManifest -Path $manifest -RootModule 'Sample.psm1' -ModuleVersion '1.2.3' -Guid 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    }

    It 'sets only the prerelease label, in UTF-8 with LF line endings' {
        Set-QuietGalleryStagedPrerelease -Path $manifest -Prerelease 'preview00000001a0001'
        $data=Import-PowerShellDataFile -LiteralPath $manifest
        Get-QuietGalleryModuleVersion $data|Should -BeExactly '1.2.3-preview00000001a0001'
        $data.GUID|Should -BeExactly 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        [IO.File]::ReadAllText($manifest)|Should -Not -Match "`r"
        [IO.File]::ReadAllBytes($manifest)[0]|Should -Not -Be 0xEF -Because 'the staged manifest is written without a byte order mark'
    }

    It 'detects a change in raw version text before parsing a malformed replacement' {
        [IO.File]::WriteAllText($manifest,"@{ModuleVersion='1.2.3-rc';GUID='aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'}")
        Mock Update-ModuleManifest -ModuleName Gallery {
            [IO.File]::WriteAllText($Path,"@{ModuleVersion='1.2.3-RC';GUID='aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'}")
        }
        {Set-QuietGalleryStagedPrerelease -Path $manifest -Prerelease 'rc'}|Should -Throw -ExpectedMessage 'GalleryStagedIdentityChanged'
    }

    It 'rejects an update that changes the <Case>' -ForEach @(
        @{Case='numeric version';Text="@{ RootModule = 'Sample.psm1'; ModuleVersion = '1.2.4'; GUID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'; PrivateData = @{ PSData = @{ Prerelease = 'rc' } } }"}
        @{Case='GUID';Text="@{ RootModule = 'Sample.psm1'; ModuleVersion = '1.2.3'; GUID = 'bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee'; PrivateData = @{ PSData = @{ Prerelease = 'rc' } } }"}
        @{Case='requested label';Text="@{ RootModule = 'Sample.psm1'; ModuleVersion = '1.2.3'; GUID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'; PrivateData = @{ PSData = @{ Prerelease = 'other' } } }"}
        @{Case='requested label casing';Text="@{ RootModule = 'Sample.psm1'; ModuleVersion = '1.2.3'; GUID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'; PrivateData = @{ PSData = @{ Prerelease = 'RC' } } }"}
        @{Case='GUID casing';Text="@{ RootModule = 'Sample.psm1'; ModuleVersion = '1.2.3'; GUID = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE'; PrivateData = @{ PSData = @{ Prerelease = 'rc' } } }"}
    ) {
        $script:updatedText=$Text
        Mock Update-ModuleManifest -ModuleName Gallery {[IO.File]::WriteAllText($Path,$script:updatedText)}
        {Set-QuietGalleryStagedPrerelease -Path $manifest -Prerelease 'rc'}|Should -Throw -ExpectedMessage 'GalleryStagedIdentityChanged'
    }

    It 'rejects the label <Label> before touching the manifest' -ForEach @(@{Label='K'},@{Label='rc.1'},@{Label='1rc'},@{Label='rc-1'},@{Label=''},@{Label='rc+b'}) {
        $before=[IO.File]::ReadAllText($manifest)
        {Set-QuietGalleryStagedPrerelease -Path $manifest -Prerelease $Label}|Should -Throw -ExpectedMessage 'GalleryPreviewLabelInvalid'
        [IO.File]::ReadAllText($manifest)|Should -BeExactly $before
    }
}

Describe 'Get-QuietGalleryRemoteIdentity' {
    BeforeEach {
        Mock Get-QuietGalleryReleaseTargets -ModuleName Gallery {@([pscustomobject]@{Module='Quietly'})}
    }

    It 'refuses a module that is not a publication target before any request' {
        Mock Invoke-QuietGalleryHttpStatus -ModuleName Gallery {throw 'UnexpectedRequest'}
        {Get-QuietGalleryRemoteIdentity -Module 'Quietly.core' -Version '1.0.0'}|Should -Throw -ExpectedMessage 'InvalidGalleryRemoteIdentity'
        {Get-QuietGalleryRemoteIdentity -Module 'Quietly.Vagrant' -Version '1.0.0'}|Should -Throw -ExpectedMessage 'InvalidGalleryRemoteIdentity'
        {Get-QuietGalleryRemoteIdentity -Module "Quietly',Version='1" -Version '1.0.0'}|Should -Throw -ExpectedMessage 'InvalidGalleryRemoteIdentity'
        {Get-QuietGalleryRemoteIdentity -Module 'quietly' -Version '1.0.0'}|Should -Throw -ExpectedMessage 'InvalidGalleryRemoteIdentity'
    }

    It 'refuses an invalid version before any request' {
        {Get-QuietGalleryRemoteIdentity -Module 'Quietly' -Version "1.0.0')"}|Should -Throw -ExpectedMessage 'GalleryReleaseVersionMismatch'
    }

    It 'reports the HTTP status <Status> as <Expected>' -ForEach @(@{Status=404;Expected=$false},@{Status=200;Expected=$true},@{Status=299;Expected=$true}) {
        $script:httpStatus=$Status
        Mock Invoke-QuietGalleryHttpStatus -ModuleName Gallery {$script:httpStatus}
        $result=Get-QuietGalleryRemoteIdentity -Module 'Quietly' -Version '1.0.0-rc'
        $result -is [bool]|Should -BeTrue
        $result|Should -Be $Expected
        Should -Invoke Invoke-QuietGalleryHttpStatus -ModuleName Gallery -Exactly 1 -ParameterFilter {$Uri -ceq "https://www.powershellgallery.com/api/v2/Packages(Id='Quietly',Version='1.0.0-rc')"}
        Should -Invoke Get-QuietGalleryReleaseTargets -ModuleName Gallery -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $script:repoRoot}
    }

    It 'reports the service failure <Status>' -ForEach @(@{Status=199},@{Status=300},@{Status=500}) {
        $script:httpStatus=$Status
        Mock Invoke-QuietGalleryHttpStatus -ModuleName Gallery {$script:httpStatus}
        $failure=try{Get-QuietGalleryRemoteIdentity -Module 'Quietly' -Version '1.0.0';$null}catch{$_.Exception.Message}
        $failure|Should -BeExactly "GalleryPreflightHttpFailure: $Status"
    }
}

Describe 'Package dependency rules' {
    It 'requires exact case in the <Field> of a prerelease dependency' -ForEach @(
        @{Field='manifest minimum';Minimum='1.0.0-RC';Range='[1.0.0-rc,)'}
        @{Field='nuspec range';Minimum='1.0.0-rc';Range='[1.0.0-RC,)'}
    ) {
        $declared=@{ModuleName='Lib';ModuleVersion='1.0.0-rc'}
        $embedded=@{ModuleName='Lib';ModuleVersion=$Minimum}
        $xml=[xml]('<dependency id="Lib" version="'+$Range+'"/>')
        {& $script:gallery {param($d,$e,$n) Assert-QuietGalleryDependencies @($d) @($e) @($n)} $declared $embedded $xml.DocumentElement}|Should -Throw -ExpectedMessage 'GalleryDependencyMismatch'
    }

    It 'requires the exact case of a dependency id in the nuspec' {
        $declared=@{ModuleName='Lib';ModuleVersion='1.0.0'}
        $xml=[xml]'<dependency id="lib" version="1.0.0"/>'
        {& $script:gallery {param($d,$n) Assert-QuietGalleryDependencies @($d) @($d) @($n)} $declared $xml.DocumentElement}|Should -Throw -ExpectedMessage 'GalleryDependencyMismatch'
    }

    It 'normalizes <Case>' -ForEach @(
        @{Case='a module name';Dependency='Core';Name='Core';Minimum=''}
        @{Case='a minimum version';Dependency=@{ModuleName='Core';ModuleVersion='1.4.0'};Name='Core';Minimum='1.4.0'}
        @{Case='a table without version';Dependency=@{ModuleName='Core'};Name='Core';Minimum=''}
    ) {
        $result=& $script:gallery {param($d) ConvertTo-QuietGalleryDependency $d} $Dependency
        $result.Name|Should -BeExactly $Name
        $result.Minimum|Should -BeExactly $Minimum
    }

    It 'refuses <Case>' -ForEach @(
        @{Case='a pinned version';Dependency=@{ModuleName='Core';RequiredVersion='1.4.0'}}
        @{Case='a maximum version';Dependency=@{ModuleName='Core';MaximumVersion='2.0.0'}}
        @{Case='a value that is neither a name nor a table';Dependency=5}
    ) {
        {& $script:gallery {param($d) ConvertTo-QuietGalleryDependency $d} $Dependency}|Should -Throw -ExpectedMessage 'GalleryDependencyFormatUnsupported'
    }

    It 'ignores a missing declaration list' {
        {& $script:gallery {Assert-QuietGalleryDependencies $null @() @()}}|Should -Not -Throw
    }
}

Describe 'Package archive entries' {
    It 'accepts <Case> at its limit and refuses one more' -ForEach @(
        @{Case='the entry count';Within=[ordered]@{a='1';b='2'};Beyond=[ordered]@{a='1';b='2';c='3'};Limits=@{MaximumEntries=2};Error='GalleryPackageEntryLimit'}
        @{Case='the size of one entry';Within=[ordered]@{a='1234'};Beyond=[ordered]@{a='12345'};Limits=@{MaximumEntryBytes=4};Error='GalleryPackageUnsafeEntry'}
        @{Case='the total size';Within=[ordered]@{a='123';b='456'};Beyond=[ordered]@{a='123';b='4567'};Limits=@{MaximumTotalBytes=6};Error='GalleryPackageUnsafeEntry'}
    ) {
        $script:limits=$Limits
        $names=& $script:withArchive (& $script:newZip $Within) {param($a) & $script:gallery {param($x,$l) $set=Get-QuietGalleryArchiveNames $x @l;[pscustomobject]@{Type=$set.GetType();Count=$set.Count;Upper=$set.Contains('A')}} $a $script:limits}
        $names.Type|Should -Be ([Collections.Generic.HashSet[string]])
        $names.Count|Should -Be $Within.Count
        $names.Upper|Should -BeTrue -Because 'entry names compare without case'
        {& $script:withArchive (& $script:newZip $Beyond) {param($a) & $script:gallery {param($x,$l) Get-QuietGalleryArchiveNames $x @l} $a $script:limits}}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Package plan reading' {
    It 'reads a plan of exactly 1 MiB from a directory with wildcard characters' {
        $directory=[IO.Path]::Combine($TestDrive,'plan[1]')
        [void][IO.Directory]::CreateDirectory($directory)
        $json='{"SchemaVersion":1,"Version":"1.2.3","BaseVersion":"1.2.3"}'
        [IO.File]::WriteAllText([IO.Path]::Combine($directory,'package-set.json'),$json+(' '*(1MB-$json.Length)))
        (& $script:gallery {param($d) Read-QuietGalleryPackagePlan $d ''} $directory).Version|Should -BeExactly '1.2.3'
    }
}

Describe 'ReadyToRun images' {
    BeforeAll {
        $script:checkImage={
            param([byte[]]$Bytes)
            $zip=& $script:newZip ([ordered]@{'Quietly.Engine.dll'=$Bytes})
            & $script:withEntry $zip 'Quietly.Engine.dll' {param($e) & $script:gallery {param($x) Assert-QuietGalleryReadyToRunImage $x} $e}
        }
    }

    It 'accepts a ReadyToRun image, including one of exactly 32 MiB' {
        {& $script:checkImage $script:r2r}|Should -Not -Throw
        {& $script:checkImage (& $script:patchR2r 0 0 32MB)}|Should -Not -Throw
    }

    It 'accepts a native header of exactly 16 bytes' {
        {& $script:checkImage (& $script:patchR2r $script:r2rSizeOffset 16)}|Should -Not -Throw
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='an image over 32 MiB';Error='GalleryReadyToRunImageMissing';Image={& $script:patchR2r 0 0 (32MB+1)}}
        @{Case='a native header under 16 bytes';Error='GalleryReadyToRunHeaderMissing';Image={& $script:patchR2r $script:r2rSizeOffset 15}}
        @{Case='a native header without the RTR signature';Error='GalleryReadyToRunSignatureInvalid';Image={& $script:patchR2r $script:r2rSignatureOffset 0x00525453}}
    ) {
        {& $script:checkImage (& $Image)}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a missing image' {
        {& $script:gallery {Assert-QuietGalleryReadyToRunImage $null}}|Should -Throw -ExpectedMessage 'GalleryReadyToRunImageMissing'
    }
}

Describe 'Test-QuietGalleryPackageSet' {
    BeforeAll {
        $script:managed=(Get-ChildItem -LiteralPath (Split-Path (Get-Module Pester).Path) -Recurse -Filter 'Pester.dll' -File|Select-Object -First 1).FullName
        $script:coreGuid='aaaaaaaa-0000-0000-0000-000000000001'
        $script:gitGuid='aaaaaaaa-0000-0000-0000-000000000002'
        $script:newPackage={
            param([string]$Module,[string]$Version,[Collections.IDictionary]$Entries,$Plan,[string]$Directory)
            if(!$Directory){$Directory=[IO.Path]::Combine($TestDrive,'pkg-'+[guid]::NewGuid().ToString('N'))}
            [void][IO.Directory]::CreateDirectory($Directory)
            $zip=& $script:newZip $Entries
            $file="$Module.$Version.nupkg"
            [IO.File]::Move($zip,[IO.Path]::Combine($Directory,$file))
            $document=[ordered]@{SchemaVersion=1;Version=$Version;BaseVersion=$Version.Split('-')[0];Module=$Module;Targets=@();Packages=@([ordered]@{Module=$Module;File=$file;SHA256=(Get-FileHash -LiteralPath ([IO.Path]::Combine($Directory,$file)) -Algorithm SHA256).Hash})}
            if($Plan){& $Plan $document}
            [IO.File]::WriteAllText([IO.Path]::Combine($Directory,'package-set.json'),($document|ConvertTo-Json -Depth 8))
            $Directory
        }
        $script:nuspec={
            param([string]$Id,[string]$Version,[string]$Dependencies='')
            "<?xml version=`"1.0`"?><package xmlns=`"http://schemas.microsoft.com/packaging/2011/08/nuspec.xsd`"><metadata><id>$Id</id><version>$Version</version><dependencies>$Dependencies</dependencies></metadata></package>"
        }
    }

    Context 'a business module package' {
        BeforeEach {
            $script:module='Quietly.Git'
            $script:binary=[Text.Encoding]::UTF8.GetBytes('git engine')
            $script:receipt=[ordered]@{Project='src/Git/src/Quietly.Git/engine/Git.Engine.csproj';Binaries=@([ordered]@{Path='Git.Engine.dll';Bytes=$script:binary.Length;SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:binary))})}
            $script:entries=[ordered]@{
                "$($script:module).nuspec"=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Quietly" version="[1.4.0, )" />'
                "$($script:module).psd1"="@{ RootModule = '$($script:module).psm1'; ModuleVersion = '2.0.0'; GUID = '$($script:gitGuid)'; RequiredModules = @(@{ModuleName='Quietly';ModuleVersion='1.4.0'}); PrivateData = @{ PSData = @{ Prerelease = 'preview3' } } }"
                "$($script:module).psm1"='function Get-Git {}'
                'lib/Git.Engine.dll'=$script:binary
            }
            $script:target=[pscustomobject]@{Component='Git';Module=$script:module;Project=$script:module;Dependencies=@(@{ModuleName='Quietly';ModuleVersion='1.4.0'});Manifest=@{GUID=$script:gitGuid;PrivateData=@{Quietly=@{BuildProjects=@()}}}}
            Mock Select-QuietGalleryReleaseTargets -ModuleName Gallery {@($script:target)}
            Mock Get-QuietRuntimeTargets -ModuleName Gallery {throw 'not a Core package'}
        }

        It 'accepts a package whose identity, manifest and dependencies match the plan' {
            $directory=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            $plan=Test-QuietGalleryPackageSet -PackageDirectory $directory -Version '2.0.0-preview3'
            $plan.Packages[0].Module|Should -BeExactly $script:module
            Should -Invoke Select-QuietGalleryReleaseTargets -ModuleName Gallery -Exactly 1 -ParameterFilter {$Module -ceq 'Quietly.Git' -and $WorkspaceRoot -ceq $script:repoRoot}
            Should -Invoke Get-QuietRuntimeTargets -ModuleName Gallery -Exactly 0
        }

        It 'applies Core payload rules only to the exact component name' {
            $script:target.Component='core'
            $directory=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            (Test-QuietGalleryPackageSet -PackageDirectory $directory).Module|Should -BeExactly $script:module
            Should -Invoke Get-QuietRuntimeTargets -ModuleName Gallery -Exactly 0
        }

        It 'checks every declared build output against its receipt' {
            $script:target.Manifest.PrivateData.Quietly.BuildProjects=@(@{Project='engine/Git.Engine.csproj';Outputs=@{'net11.0'='lib'}})
            $script:entries['lib/build-manifest.json']=($script:receipt|ConvertTo-Json -Depth 5).PadRight(1MB)
            Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)|Should -Not -BeNullOrEmpty
            $script:receipt.Binaries[0].SHA256='0'*64
            $script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)}|Should -Throw -ExpectedMessage 'GalleryBusinessBinaryIntegrityFailed'
        }

        It 'rejects a build output <Case>' -ForEach @(
            @{Case='without receipt';Error='GalleryBusinessBuildManifestMissing';Edit={}}
            @{Case='with a receipt one byte over 1 MiB';Error='GalleryBusinessBuildManifestMissing';Edit={$script:entries['lib/build-manifest.json']=($script:receipt|ConvertTo-Json -Depth 5).PadRight(1MB+1)}}
            @{Case='with a differently cased project';Error='GalleryBusinessBuildManifestInvalid';Edit={$script:receipt.Project=$script:receipt.Project.ToUpperInvariant();$script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5}}
            @{Case='with a lowercase hash';Error='GalleryBusinessBinaryIntegrityFailed';Edit={$script:receipt.Binaries[0].SHA256=$script:receipt.Binaries[0].SHA256.ToLowerInvariant();$script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5}}
            @{Case='built from another project';Error='GalleryBusinessBuildManifestInvalid';Edit={$script:receipt.Project='src/Other/x.csproj';$script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5}}
            @{Case='with an escaping binary path';Error='GalleryBusinessBinaryPathInvalid';Edit={$script:receipt.Binaries[0].Path='../x.dll';$script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5}}
            @{Case='whose binary size differs';Error='GalleryBusinessBinaryMissing';Edit={$script:receipt.Binaries[0].Bytes=1;$script:entries['lib/build-manifest.json']=$script:receipt|ConvertTo-Json -Depth 5}}
        ) {
            $script:target.Manifest.PrivateData.Quietly.BuildProjects=@(@{Project='engine/Git.Engine.csproj';Outputs=@{'net11.0'='lib'}})
            & $Edit
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)}|Should -Throw -ExpectedMessage $Error
        }

        It 'rejects <Case>' -ForEach @(
            @{Case='another requested version';Error='GalleryReleaseVersionMismatch';Version='2.0.0';Edit={}}
            @{Case='a requested label in different case';Error='GalleryReleaseVersionMismatch';Version='2.0.0-PREVIEW3';Edit={}}
            @{Case='a lowercase package hash';Error='GalleryPackageIntegrityFailed';Plan={param($d) $d.Packages[0].SHA256=$d.Packages[0].SHA256.ToLowerInvariant()};Edit={}}
            @{Case='a differently cased package file';Error='GalleryPackageIdentityInvalid';Plan={param($d) $d.Packages[0].File=$d.Packages[0].File.ToLowerInvariant()};Edit={}}
            @{Case='a lowercase module with matching file';Error='GalleryPackageIdentityInvalid';Plan={param($d) $d.Packages[0].Module=$d.Packages[0].Module.ToLowerInvariant();$d.Packages[0].File=$d.Packages[0].File.ToLowerInvariant()};Edit={}}
            @{Case='an inconsistent base version';Error='GalleryReleaseVersionMismatch';Plan={param($d) $d.BaseVersion='2.0.1'};Edit={}}
            @{Case='another plan schema';Error='GalleryReleaseVersionMismatch';Plan={param($d) $d.SchemaVersion=2};Edit={}}
            @{Case='a runtime target on a business package';Error='GalleryTargetSetIncomplete';Plan={param($d) $d.Targets=@(@{Rid='win-x64'})};Edit={}}
            @{Case='a tampered package';Error='GalleryPackageIntegrityFailed';Plan={param($d) $d.Packages[0].SHA256='0'*64};Edit={}}
            @{Case='a file name of another version';Error='GalleryPackageIdentityInvalid';Plan={param($d) $d.Packages[0].File='x.nupkg'};Edit={}}
            @{Case='another module';Error='GalleryPackageIdentityInvalid';Plan={param($d) $d.Packages[0].Module='Other'};Edit={}}
            @{Case='another module with a matching file name';Error='GalleryPackageIdentityInvalid';Plan={param($d) $d.Packages[0].Module='Other';$d.Packages[0].File='Other.2.0.0-preview3.nupkg'};Edit={}}
            @{Case='a short QuietCli alias module';Error='GalleryModuleIdentityMismatch';Edit={$script:entries['QuietCli.psm1']=''}}
            @{Case='a missing embedded dependency';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("RequiredModules = @(@{ModuleName='Quietly';ModuleVersion='1.4.0'}); ",'')}}
            @{Case='an extra nuspec dependency';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Quietly" version="[1.4.0, )" /><dependency id="Other" version="1.0.0" />'}}
            @{Case='an extra embedded dependency';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("ModuleVersion='1.4.0'})","ModuleVersion='1.4.0'},'Other')")}}
            @{Case='a nuspec dependency on another module';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Other" version="[1.4.0, )" />'}}
            @{Case='an embedded dependency on another module';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("ModuleName='Quietly'","ModuleName='Other'")}}
            @{Case='two packages';Error='GalleryPackageSetInvalid';Plan={param($d) $d.Packages=@($d.Packages[0],$d.Packages[0])};Edit={}}
            @{Case='a missing nuspec';Error='GalleryNuspecMissing';Edit={$script:entries.Remove("$($script:module).nuspec")}}
            @{Case='a nuspec of another version';Error='GalleryNuspecIdentityMismatch';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0' ''}}
            @{Case='a nuspec with a DTD';Error='GalleryNuspecUnsafeXml';Edit={$script:entries["$($script:module).nuspec"]='<!DOCTYPE p [<!ENTITY x "y">]><p>&x;</p>'}}
            @{Case='a manifest of another GUID';Error='GalleryModuleIdentityMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace($script:gitGuid,$script:coreGuid)}}
            @{Case='a manifest without the prerelease label';Error='GalleryModuleIdentityMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("Prerelease = 'preview3'","Prerelease = ''")}}
            @{Case='a missing root module';Error='GalleryModuleIdentityMismatch';Edit={$script:entries.Remove("$($script:module).psm1")}}
            @{Case='a short QuietCli alias manifest';Error='GalleryModuleIdentityMismatch';Edit={$script:entries['QuietCli.psd1']='@{}'}}
            @{Case='a missing dependency';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' ''}}
            @{Case='a dependency of another minimum';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Quietly" version="[1.3.0, )" />'}}
            @{Case='an embedded dependency of another minimum';Error='GalleryDependencyMismatch';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("ModuleVersion='1.4.0'","ModuleVersion='1.3.0'")}}
            @{Case='a development directory';Error='GalleryPackageContainsDevelopmentFiles';Edit={$script:entries['src/engine/Program.cs']=''}}
            @{Case='a parent path entry';Error='GalleryPackageUnsafeEntry';Edit={$script:entries['../escape.txt']=''}}
            @{Case='a duplicate entry in another case';Error='GalleryPackageUnsafeEntry';Edit={$copy=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal);foreach($e in $script:entries.GetEnumerator()){$copy[$e.Key]=$e.Value};$copy['LIB/git.engine.dll']='';$script:entries=$copy}}
        ) {
            # A case names a version or a plan edit only when it needs one. Both are read from the case itself: under
            # strict mode, which the key measurement of PSMutant runs these tests in, a variable that no key defines
            # cannot be read.
            $requested=$_['Version'] ?? '2.0.0-preview3'
            $planEdit=$_['Plan']
            & $Edit
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries $planEdit) -Version $requested}|Should -Throw -ExpectedMessage $Error
        }

        It 'rejects a case change in <Field>' -ForEach @(
            @{Field='nuspec ID';Extension='nuspec';Value='Quietly.Git';Error='GalleryNuspecIdentityMismatch'}
            @{Field='nuspec version';Extension='nuspec';Value='preview3';Error='GalleryNuspecIdentityMismatch'}
            @{Field='nuspec dependency ID';Extension='nuspec';Value='id="Quietly"';Error='GalleryDependencyMismatch'}
            @{Field='manifest root module';Extension='psd1';Value='Quietly.Git';Error='GalleryModuleIdentityMismatch'}
            @{Field='manifest prerelease';Extension='psd1';Value='preview3';Error='GalleryModuleIdentityMismatch'}
            @{Field='manifest GUID';Extension='psd1';Value='aaaaaaaa';Error='GalleryModuleIdentityMismatch'}
        ) {
            $key="$($script:module).$Extension"
            $script:entries[$key]=$script:entries[$key].Replace($Value,$Value.ToUpperInvariant())
            $directory=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            {Test-QuietGalleryPackageSet -PackageDirectory $directory}|Should -Throw -ExpectedMessage $Error
        }

        It 'releases the package file once validated, accepted or rejected' {
            $exclusive={param([string]$Directory)
                $file=[IO.Path]::Combine($Directory,"$($script:module).2.0.0-preview3.nupkg")
                [IO.FileStream]::new($file,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None).Dispose()
            }
            $accepted=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            $null=Test-QuietGalleryPackageSet -PackageDirectory $accepted
            {& $exclusive $accepted}|Should -Not -Throw
            $script:entries.Remove("$($script:module).nuspec")
            $rejected=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            {Test-QuietGalleryPackageSet -PackageDirectory $rejected}|Should -Throw -ExpectedMessage 'GalleryNuspecMissing'
            {& $exclusive $rejected}|Should -Not -Throw
        }

        It 'accepts the exact minimum as a dependency range' {
            $script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Quietly" version="1.4.0" />'
            Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)|Should -Not -BeNullOrEmpty
        }

        It 'accepts a dependency declared by name only, whatever its nuspec range' {
            $script:target.Dependencies=@('Quietly')
            $script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace("@(@{ModuleName='Quietly';ModuleVersion='1.4.0'})","@('Quietly')")
            $script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '2.0.0-preview3' '<dependency id="Quietly" version="1.0.0" />'
            Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)|Should -Not -BeNullOrEmpty
        }

        It 'reads a package directory whose path contains wildcard characters' {
            $directory=& $script:newPackage $script:module '2.0.0-preview3' $script:entries $null ([IO.Path]::Combine($TestDrive,'pkg[1]-'+[guid]::NewGuid().ToString('N')))
            (Test-QuietGalleryPackageSet -PackageDirectory $directory).Version|Should -BeExactly '2.0.0-preview3'
        }

        It 'rejects a pinned or bounded declared dependency' {
            $script:target.Dependencies=@(@{ModuleName='Quietly';ModuleVersion='1.4.0';MaximumVersion='2.0.0'})
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)}|Should -Throw -ExpectedMessage 'GalleryDependencyFormatUnsupported'
        }

        It 'requires exactly one selected publication target and one nupkg' {
            Mock Select-QuietGalleryReleaseTargets -ModuleName Gallery {@()}
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '2.0.0-preview3' $script:entries)}|Should -Throw -ExpectedMessage 'GallerySinglePackageRequired'
            Mock Select-QuietGalleryReleaseTargets -ModuleName Gallery {@($script:target)}
            $directory=& $script:newPackage $script:module '2.0.0-preview3' $script:entries
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,'extra.nupkg')) ''
            {Test-QuietGalleryPackageSet -PackageDirectory $directory}|Should -Throw -ExpectedMessage 'GalleryPackageSetInvalid'
        }
    }

    Context 'the Core package' {
        BeforeEach {
            $script:module='Quietly'
            $script:targets=@([pscustomobject]@{Rid='win-x64';Apphost='quietly-engine.exe';Pty=$false},[pscustomobject]@{Rid='linux-x64';Apphost='quietly-engine';Pty=$true})
            $script:entries=[ordered]@{
                "$($script:module).nuspec"=& $script:nuspec $script:module '1.4.0'
                "$($script:module).psd1"="@{ RootModule = '$($script:module).psm1'; ModuleVersion = '1.4.0'; GUID = '$($script:coreGuid)' }"
                "$($script:module).psm1"=''
                'resources/transport/linux-x64/quietly-pty'='pty'
                'resources/runtime/runtimes/win-x64/native/e_sqlite3.dll'='sqlite'
                'resources/runtime/runtimes/linux-x64/native/libe_sqlite3.so'='sqlite'
            }
            foreach($file in 'Quietly.Engine.dll','Quietly.Engine.runtimeconfig.json','protocol.json','build-manifest.json'){$script:entries['lib/engine/'+$file]='x'}
            foreach($target in $script:targets){foreach($file in 'Quietly.Engine.dll',$target.Apphost,'build-manifest.json'){$script:entries["lib/engine/$($target.Rid)/$file"]='x'}}
            $script:target=[pscustomobject]@{Component='Core';Module=$script:module;Project=$script:module;Dependencies=@();Manifest=@{GUID=$script:coreGuid;PrivateData=@{Quietly=@{}}}}
            Mock Select-QuietGalleryReleaseTargets -ModuleName Gallery {@($script:target)}
            Mock Get-QuietRuntimeTargets -ModuleName Gallery {$script:targets}
            $script:plan={param($d) $d.Targets=@($script:targets|ForEach-Object {[ordered]@{Rid=$_.Rid;Apphost=$_.Apphost;Pty=$_.Pty}})}
        }

        It 'accepts every engine, runtime, SQLite and PTY payload of the required targets' {
            $plan=Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $script:plan) -Version '1.4.0'
            $plan.Targets|Should -HaveCount 2
        }

        It 'selects Core when the plan names no module' {
            $directory=& $script:newPackage $script:module '1.4.0' $script:entries {param($d) & $script:plan $d;$d.Remove('Module')}
            $null=Test-QuietGalleryPackageSet -PackageDirectory $directory
            Should -Invoke Select-QuietGalleryReleaseTargets -ModuleName Gallery -Exactly 1 -ParameterFilter {$Module -ceq 'Core'}
        }

        It 'rejects <Case>' -ForEach @(
            @{Case='a missing integrated engine file';Error='GalleryIntegratedEngineMissing: lib/engine/protocol.json';Edit={$script:entries.Remove('lib/engine/protocol.json')}}
            @{Case='a file of the removed net10.0 engine';Error='GalleryRemovedEngineSlotPresent: lib/inprocess/Quietly.Engine.dll';Edit={$script:entries['lib/inprocess/Quietly.Engine.dll']='x'}}
            @{Case='a missing apphost';Error='GalleryRuntimeMissing: linux-x64/quietly-engine';Edit={$script:entries.Remove('lib/engine/linux-x64/quietly-engine')}}
            @{Case='a missing native SQLite library';Error='GallerySqliteMissing';Edit={$script:entries.Remove('resources/runtime/runtimes/win-x64/native/e_sqlite3.dll')}}
            @{Case='a missing PTY bridge';Error='GalleryPtyMissing';Edit={$script:entries.Remove('resources/transport/linux-x64/quietly-pty')}}
            @{Case='a Core nuspec dependency';Error='GalleryCoreDependencyUnexpected';Edit={$script:entries["$($script:module).nuspec"]=& $script:nuspec $script:module '1.4.0' '<dependency id="Other" version="1.0.0" />'}}
            @{Case='a Core manifest dependency';Error='GalleryCoreDependencyUnexpected';Edit={$script:entries["$($script:module).psd1"]=$script:entries["$($script:module).psd1"].Replace(' }',"; RequiredModules = @('Other') }")}}
            @{Case='a target missing from the plan';Error='GalleryTargetSetIncomplete';Plan={param($d) $d.Targets=@(@{Rid='win-x64';Apphost='quietly-engine.exe';Pty=$false})}}
            @{Case='a target with another apphost';Error='GalleryTargetSetInvalid';Plan={param($d) & $script:plan $d;$d.Targets[0].Apphost='other.exe'}}
            @{Case='a target with a differently cased apphost';Error='GalleryTargetSetInvalid';Plan={param($d) & $script:plan $d;$d.Targets[0].Apphost='QUIETLY-ENGINE.EXE'}}
            @{Case='a target with another PTY policy';Error='GalleryTargetSetInvalid';Plan={param($d) & $script:plan $d;$d.Targets[1].Pty=$false}}
        ) {
            # A case edits the entries, the plan, or both: an absent key is read from the case itself, as above.
            $entriesEdit=$_['Edit']
            if($entriesEdit){& $entriesEdit}
            $planEdit=$_['Plan'] ?? $script:plan
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $planEdit)}|Should -Throw -ExpectedMessage $Error
        }

        It 'accepts a directory whose name only starts like the removed engine slot' {
            $script:entries['lib/inprocessing/readme.txt']='x'
            $plan=Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $script:plan) -Version '1.4.0'
            $plan.Targets|Should -HaveCount 2
        }

        It 'accepts ReadyToRun receipts and images of every target' {
            $readyPlan={param($d) & $script:plan $d;$d.ReadyToRun=$true}
            foreach($target in $script:targets){
                $script:entries["lib/engine/$($target.Rid)/build-manifest.json"]=(@{ReadyToRun=$true;RuntimeIdentifier=$target.Rid;Configuration='Release'}|ConvertTo-Json).PadRight(1MB)
                $script:entries["lib/engine/$($target.Rid)/Quietly.Engine.dll"]=$script:r2r
            }
            (Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $readyPlan)).ReadyToRun|Should -BeTrue
        }

        It 'rejects a ReadyToRun slot <Case>' -ForEach @(
            @{Case='whose receipt is not ReadyToRun';Error='GalleryReadyToRunTargetMismatch';Edit={$script:entries['lib/engine/linux-x64/build-manifest.json']=@{ReadyToRun=$false;RuntimeIdentifier='linux-x64';Configuration='Release'}|ConvertTo-Json}}
            @{Case='built for another runtime';Error='GalleryReadyToRunTargetMismatch';Edit={$script:entries['lib/engine/linux-x64/build-manifest.json']=@{ReadyToRun=$true;RuntimeIdentifier='linux-arm64';Configuration='Release'}|ConvertTo-Json}}
            @{Case='with a differently cased runtime';Error='GalleryReadyToRunTargetMismatch';Edit={$script:entries['lib/engine/linux-x64/build-manifest.json']=@{ReadyToRun=$true;RuntimeIdentifier='LINUX-X64';Configuration='Release'}|ConvertTo-Json}}
            @{Case='with a differently cased configuration';Error='GalleryReadyToRunTargetMismatch';Edit={$script:entries['lib/engine/linux-x64/build-manifest.json']=@{ReadyToRun=$true;RuntimeIdentifier='linux-x64';Configuration='release'}|ConvertTo-Json}}
            @{Case='with a receipt one byte over 1 MiB';Error='GalleryReadyToRunManifestMissing';Edit={$key='lib/engine/linux-x64/build-manifest.json';$script:entries[$key]=$script:entries[$key].PadRight(1MB+1)}}
            @{Case='without image, which the runtime payload check already refuses';Error='GalleryRuntimeMissing: linux-x64/Quietly.Engine.dll';Edit={$script:entries.Remove('lib/engine/linux-x64/Quietly.Engine.dll')}}
        ) {
            $readyPlan={param($d) & $script:plan $d;$d.ReadyToRun=$true}
            foreach($target in $script:targets){
                $script:entries["lib/engine/$($target.Rid)/build-manifest.json"]=@{ReadyToRun=$true;RuntimeIdentifier=$target.Rid;Configuration='Release'}|ConvertTo-Json
                $script:entries["lib/engine/$($target.Rid)/Quietly.Engine.dll"]=$script:r2r
            }
            & $Edit
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $readyPlan)}|Should -Throw -ExpectedMessage $Error
        }

        It 'requires ReadyToRun receipts and images when the plan declares ReadyToRun' {
            $readyPlan={param($d) & $script:plan $d;$d.ReadyToRun=$true}
            foreach($target in $script:targets){
                $script:entries["lib/engine/$($target.Rid)/build-manifest.json"]=@{ReadyToRun=$true;RuntimeIdentifier=$target.Rid;Configuration='Release'}|ConvertTo-Json
                $script:entries["lib/engine/$($target.Rid)/Quietly.Engine.dll"]=[IO.File]::ReadAllBytes($script:managed)
            }
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $readyPlan)}|Should -Throw -ExpectedMessage 'GalleryReadyToRunHeaderMissing' -Because 'an IL-only assembly has no ReadyToRun header'
            $script:entries['lib/engine/win-x64/build-manifest.json']=@{ReadyToRun=$true;RuntimeIdentifier='win-x64';Configuration='Debug'}|ConvertTo-Json
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $readyPlan)}|Should -Throw -ExpectedMessage 'GalleryReadyToRunTargetMismatch'
            $script:entries.Remove('lib/engine/win-x64/build-manifest.json')
            {Test-QuietGalleryPackageSet -PackageDirectory (& $script:newPackage $script:module '1.4.0' $script:entries $readyPlan)}|Should -Throw -ExpectedMessage 'GalleryRuntimeMissing: win-x64/build-manifest.json' -Because 'the runtime payload check requires the receipt before the ReadyToRun check reads it'
        }
    }

    It 'rejects a plan over 1 MiB before parsing it' {
        $directory=[IO.Path]::Combine($TestDrive,'large-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'package-set.json')) ('{}'.PadRight(1MB+1))
        {Test-QuietGalleryPackageSet -PackageDirectory $directory}|Should -Throw -ExpectedMessage 'GalleryPlanTooLarge'
    }
}

Describe 'Invoke-QuietGalleryHttpStatus' {
    It 'bounds a status lookup to thirty seconds' {
        $client=& $script:gallery {New-QuietGalleryClient}
        try{$client.Timeout|Should -Be ([TimeSpan]::FromSeconds(30))}finally{$client.Dispose()}
    }

    It 'returns the status code of one GET without reading the body' -ForEach @(@{ Status = 200 }, @{ Status = 404 }) {
        $responder = Start-QuietTestHttpResponder -StatusCode $Status -Body ([Text.Encoding]::ASCII.GetBytes('ignored'))
        try { & (Get-Module Gallery) { param($Uri) Invoke-QuietGalleryHttpStatus $Uri } ($responder.Uri + 'api') | Should -Be $Status }
        finally { Stop-QuietTestHttpResponder $responder }
    }
}
