#requires -Version 7.7
# The package-name entry point: the name alone by default, the identity with -AsObject, a refusal when -RequireManifest
# finds no manifest, and never any module code executed or imported. ModulePackage.Tests.ps1 covers the manifest rules.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Get-ModulePackageName.ps1')
    $script:newCase={
        param([string]$Name,[string]$Manifest)
        $directory=[IO.Path]::Combine($TestDrive,'m-'+[guid]::NewGuid().ToString('N'))
        $sentinel=[IO.Path]::Combine($directory,'executed')
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psm1')) ("[IO.File]::WriteAllText('"+$sentinel.Replace("'","''")+"','executed')`n")
        if($Manifest){$null=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psd1')) $Manifest}
        [pscustomobject]@{Path=$path;Sentinel=$sentinel;Name=$Name}
    }
    $script:manifest={
        param([string]$Name)
        "@{RootModule='$Name.psm1';ModuleVersion='1.2.3';PrivateData=@{PSData=@{Prerelease='preview'};QuietCli=@{PackageName='$Name';Publishable=`$false}};RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})}`n"
    }
}

Describe 'Get-ModulePackageName.ps1' {
    It 'names <Name> after its script module, and requires a manifest only on request' -ForEach @(
        @{Name='Quietly'}
        @{Name='Other.Business.Module'}
    ) {
        $case=& $script:newCase $Name
        & $script:entry -Path $case.Path|Should -BeExactly $Name
        $identity=& $script:entry -Path $case.Path -AsObject
        $identity.Name|Should -BeExactly $Name
        $identity.HasManifest|Should -BeFalse
        $identity.Version|Should -BeNullOrEmpty
        {& $script:entry -Path $case.Path -RequireManifest}|Should -Throw -ExpectedMessage 'ModulePackageManifestRequired'
        Test-Path -LiteralPath $case.Sentinel|Should -BeFalse -Because 'the module code is parsed, never run'
    }

    It 'returns the complete version and dependencies of a literal manifest' {
        $case=& $script:newCase 'Quietly.Git' (& $script:manifest 'Quietly.Git')
        $identity=& $script:entry -Path $case.Path -RequireManifest -AsObject
        $identity.Name|Should -BeExactly 'Quietly.Git'
        $identity.Version|Should -BeExactly '1.2.3-preview'
        $identity.HasManifest|Should -BeTrue
        $identity.Dependencies[0].ModuleName|Should -BeExactly 'Quietly'
    }

    It 'refuses <Case> without running the module' -ForEach @(
        @{Case='another root module';From="RootModule='Sample.psm1'";To="RootModule='Wrong.psm1'"}
        @{Case='another declared package name';From="PackageName='Sample'";To="PackageName='QuietCli'"}
        @{Case='a computed version';From="ModuleVersion='1.2.3'";To='ModuleVersion=(Get-Date)'}
        @{Case='a trailing command';From="`n";To="Write-Output 'injected'`n"}
    ) {
        $case=& $script:newCase 'Sample' ((& $script:manifest 'Sample').Replace($From,$To))
        {& $script:entry -Path $case.Path -AsObject}|Should -Throw
        Test-Path -LiteralPath $case.Sentinel|Should -BeFalse
    }

    It 'refuses a module that does not parse or is not UTF-8' {
        $case=& $script:newCase 'Sample'
        [IO.File]::WriteAllText($case.Path,'function Invalid {')
        {& $script:entry -Path $case.Path}|Should -Throw -ExpectedMessage 'ModulePackageSourceParseFailed'
        [IO.File]::WriteAllBytes($case.Path,[byte[]]@(0xc3,0x28))
        {& $script:entry -Path $case.Path}|Should -Throw
    }

    It 'previews without reading, importing or changing the module' {
        $case=& $script:newCase 'Sample' (& $script:manifest 'Sample')
        $before=(Get-FileHash -LiteralPath $case.Path).Hash
        & $script:entry -Path $case.Path -WhatIf|Should -BeNullOrEmpty
        (Get-FileHash -LiteralPath $case.Path).Hash|Should -BeExactly $before
        @(Get-Module Sample|Where-Object Path -CEQ $case.Path)|Should -BeNullOrEmpty
        Test-Path -LiteralPath $case.Sentinel|Should -BeFalse
    }
}
