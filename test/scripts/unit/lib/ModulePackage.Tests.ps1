#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'ModulePackage'
    $script:newModule={
        param([string]$Name='Sample.Module',[string]$Source='function Get-Sample { 1 }',$Manifest)
        $directory=[IO.Path]::Combine($TestDrive,'m-'+[guid]::NewGuid().ToString('N'))
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psm1')) $Source
        if($null -ne $Manifest){$null=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psd1')) $Manifest}
        $path
    }
    $script:manifest={
        param([string]$Body)
        "@{`n    RootModule = 'Sample.Module.psm1'`n    ModuleVersion = '1.2.3'`n    GUID = '11111111-2222-3333-4444-555555555555'`n$Body`n}`n"
    }
}

Describe 'Get-QuietModulePackageIdentity' {
    It 'names the package after the script module when it has no manifest' {
        $path=& $script:newModule
        $identity=Get-QuietModulePackageIdentity -Path $path
        $identity.Name|Should -BeExactly 'Sample.Module'
        $identity.HasManifest|Should -BeFalse
        $identity.ManifestPath|Should -BeNullOrEmpty
        $identity.Version|Should -BeNullOrEmpty
        $identity.ModulePath|Should -BeExactly $path
        {Get-QuietModulePackageIdentity -Path $path -RequireManifest}|Should -Throw -ExpectedMessage 'ModulePackageManifestRequired'
    }

    It 'reads the version, prerelease label, GUID, publication policy and dependencies from the literal manifest' {
        $path=& $script:newModule -Manifest (& $script:manifest "    RequiredModules = @(@{ModuleName='Core';ModuleVersion='1.0.0'},'Other')`n    PrivateData = @{ PSData = @{ Prerelease = 'preview2' }; Quietly = @{ PackageName = 'Sample.Module'; Publishable = `$true } }")
        $identity=Get-QuietModulePackageIdentity -Path $path -RequireManifest
        $identity.Version|Should -BeExactly '1.2.3-preview2'
        $identity.GUID|Should -BeExactly '11111111-2222-3333-4444-555555555555'
        $identity.Publishable|Should -BeTrue
        $identity.Dependencies|Should -HaveCount 2
        $identity.Dependencies[0].ModuleName|Should -BeExactly 'Core'
        $identity.ManifestPath|Should -BeExactly ([IO.Path]::ChangeExtension($path,'.psd1'))
    }

    It 'leaves the publication policy undeclared without a Quietly section' {
        $identity=Get-QuietModulePackageIdentity -Path (& $script:newModule -Manifest (& $script:manifest ''))
        $identity.Publishable|Should -BeNullOrEmpty
        $identity.Version|Should -BeExactly '1.2.3'
        $identity.Dependencies|Should -HaveCount 0
    }

    It 'reads <Case>' -ForEach @(
        @{Case='package data without a prerelease label';Body='    PrivateData = @{ PSData = @{ Tags = @(''x'') }; Quietly = @{ Publishable = $false } }';Publishable=$false}
        @{Case='private data without a Quietly section';Body='    PrivateData = @{ PSData = @{ Prerelease = '''' } }';Publishable=$null}
        @{Case='a Quietly section without a package name';Body='    PrivateData = @{ Quietly = @{ Publishable = $true } }';Publishable=$true}
    ) {
        $identity=Get-QuietModulePackageIdentity -Path (& $script:newModule -Manifest (& $script:manifest $Body))
        $identity.Version|Should -BeExactly '1.2.3'
        $identity.Publishable|Should -BeExactly $Publishable
    }

    It 'resolves a relative path against the current location' {
        $path=& $script:newModule
        Push-Location (Split-Path $path -Parent)
        try{(Get-QuietModulePackageIdentity -Path 'Sample.Module.psm1').ModulePath|Should -BeExactly $path}finally{Pop-Location}
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a root module of another name';Body=$null;Manifest="@{ RootModule = 'Other.psm1'; ModuleVersion = '1.0.0' }";Error='ModulePackageRootModuleMismatch'}
        @{Case='a missing version';Manifest="@{ RootModule = 'Sample.Module.psm1' }";Error='ModulePackageVersionRequired'}
        @{Case='an invalid version';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = 'one' }";Error='ModulePackageVersionInvalid'}
        @{Case='a computed value';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = `$env:VERSION }";Error='ModulePackageManifestMustBeLiteral'}
        @{Case='a script instead of data';Manifest="Remove-Item x`n@{ RootModule = 'Sample.Module.psm1' }";Error='ModulePackageManifestInvalid'}
        @{Case='a pipeline';Manifest="@{ RootModule = 'Sample.Module.psm1' } | Out-Null";Error='ModulePackageManifestInvalid'}
        @{Case='an array';Manifest="@('Sample.Module.psm1')";Error='ModulePackageManifestInvalid'}
        @{Case='a syntax error';Manifest="@{ RootModule = ";Error='ModulePackageManifestInvalid'}
        @{Case='a syntax error inside a complete table';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0'";Error='ModulePackageManifestInvalid'}
        @{Case='a statement that is not an expression';Manifest="if(`$true){}";Error='ModulePackageManifestInvalid'}
        @{Case='a second statement after the table';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0' }`nif(`$true){}";Error='ModulePackageManifestInvalid'}
        @{Case='a named block without data';Manifest='begin {}';Error='ModulePackageManifestInvalid'}
        @{Case='an empty manifest';Manifest='';Error='ModulePackageManifestInvalid'}
        @{Case='a root module in another case';Manifest="@{ RootModule = 'sample.module.psm1'; ModuleVersion = '1.0.0' }";Error='ModulePackageRootModuleMismatch'}
        @{Case='a declared package name in another case';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0'; PrivateData = @{ Quietly = @{ PackageName = 'sample.module' } } }";Error='ModulePackageDeclaredNameMismatch'}
        @{Case='a declared package name of another module';Manifest="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0'; PrivateData = @{ Quietly = @{ PackageName = 'Other' } } }";Error='ModulePackageDeclaredNameMismatch'}
    ) {
        {Get-QuietModulePackageIdentity -Path (& $script:newModule -Manifest $Manifest)}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a path that is not an existing script module' {
        {Get-QuietModulePackageIdentity -Path ([IO.Path]::Combine($TestDrive,'absent.psm1'))}|Should -Throw -ExpectedMessage 'ModulePackageScriptModuleRequired'
        $script=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'script.ps1')) ''
        {Get-QuietModulePackageIdentity -Path $script}|Should -Throw -ExpectedMessage 'ModulePackageScriptModuleRequired'
        $upper=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Upper.PSM1')) ''
        {Get-QuietModulePackageIdentity -Path $upper}|Should -Throw -ExpectedMessage 'ModulePackageScriptModuleRequired'
    }

    It 'rejects a module named <Name>' -ForEach @(@{Name='-Leading'},@{Name='With Space'},@{Name='Accent.Modulé'},@{Name="Kelvin.$([char]0x212A)"}) {
        {Get-QuietModulePackageIdentity -Path (& $script:newModule -Name $Name)}|Should -Throw -ExpectedMessage 'ModulePackageNameInvalid'
    }

    It 'rejects a module source that does not parse or is not UTF-8' {
        {Get-QuietModulePackageIdentity -Path (& $script:newModule -Source 'function {')}|Should -Throw -ExpectedMessage 'ModulePackageSourceParseFailed'
        $path=& $script:newModule
        [IO.File]::WriteAllBytes($path,[byte[]](0x23,0xFF,0xFE))
        {Get-QuietModulePackageIdentity -Path $path}|Should -Throw
        [IO.File]::WriteAllBytes($path,[byte[]](0xEF,0xBB,0xBF,0x23,0xFF,0xFE))
        {Get-QuietModulePackageIdentity -Path $path}|Should -Throw
        [IO.File]::WriteAllBytes($path,[byte[]](0xEF,0xBB,0xBF,0x23,0x61))
        (Get-QuietModulePackageIdentity -Path $path).Name|Should -BeExactly 'Sample.Module'
    }

    It 'accepts a source of exactly 8 MiB and a manifest of exactly 1 MiB' {
        $path=& $script:newModule -Manifest ''
        [IO.File]::WriteAllText($path,'#'+('x'*(8MB-1)))
        $table="@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0' }`n#"
        $manifestPath=[IO.Path]::ChangeExtension($path,'.psd1')
        [IO.File]::WriteAllText($manifestPath,$table+('x'*(1MB-$table.Length)))
        (Get-QuietModulePackageIdentity -Path $path).Version|Should -BeExactly '1.0.0'
        [IO.File]::AppendAllText($manifestPath,'x')
        {Get-QuietModulePackageIdentity -Path $path}|Should -Throw -ExpectedMessage 'ModulePackageManifestTooLarge'
    }

    It 'rejects a source over 8 MiB and a manifest over 1 MiB' {
        $large=& $script:newModule
        [IO.File]::WriteAllText($large,'#'+('x'*8MB))
        {Get-QuietModulePackageIdentity -Path $large}|Should -Throw -ExpectedMessage 'ModulePackageSourceTooLarge'
        $path=& $script:newModule -Manifest ("@{ RootModule = 'Sample.Module.psm1'; ModuleVersion = '1.0.0' }`n#"+('x'*1MB))
        {Get-QuietModulePackageIdentity -Path $path}|Should -Throw -ExpectedMessage 'ModulePackageManifestTooLarge'
    }
}
