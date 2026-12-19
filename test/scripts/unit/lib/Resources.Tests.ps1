#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name Resources
    function New-ResourceFixture {
        param([string]$RelativePath='resources/fixture.bin',[string]$Package='fixture-package',[byte[]]$Bytes=@(1,2,3))
        $root=[IO.Path]::Combine($TestDrive,('resource-'+[guid]::NewGuid().ToString('N')))
        $module=[IO.Path]::Combine($root,'FrenchExDev2.QuietCli.Core.PoSh')
        $resource=[IO.Path]::Combine($module,$RelativePath)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($resource))
        [IO.File]::WriteAllBytes($resource,$Bytes)
        $hash=(Get-FileHash -LiteralPath $resource -Algorithm SHA256).Hash
        $lock=[ordered]@{SchemaVersion=1;Files=@(@{Path=$RelativePath;SHA256=$hash;Bytes=$Bytes.Count;Package=$Package});Packages=@()}
        [IO.File]::WriteAllText([IO.Path]::Combine($module,'resources','dependencies.lock.json'),($lock|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{Root=$root;Path=$resource;Bytes=$Bytes;RelativePath=$RelativePath;Hash=$hash;Package=$Package}
    }
    function Set-ResourceRestoreScript {
        param($Fixture,[byte[]]$RestoredBytes=$Fixture.Bytes)
        $scriptPath=[IO.Path]::Combine($Fixture.Root,'scripts','Restore-CoreResources.ps1')
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($scriptPath))
        $encoded=[Convert]::ToBase64String($RestoredBytes)
        $body=@'
param([string]$WorkspaceRoot,[string]$IncludePackage,[switch]$Confirm)
if($Confirm){throw 'Restore unexpectedly requested confirmation.'}
$module=[IO.Path]::Combine($WorkspaceRoot,'FrenchExDev2.QuietCli.Core.PoSh')
$bytes=[Convert]::FromBase64String('__RESOURCE_BYTES__')
[IO.File]::WriteAllBytes([IO.Path]::Combine($module,'__RESOURCE_RELATIVE__'),$bytes)
'restored'
'@.Replace('__RESOURCE_BYTES__',$encoded).Replace('__RESOURCE_RELATIVE__',$Fixture.RelativePath.Replace('/',[IO.Path]::DirectorySeparatorChar))
        [IO.File]::WriteAllText($scriptPath,$body,[Text.UTF8Encoding]::new($false))
    }
    function Set-ResourcePackageCache {
        param($Fixture)
        $module=[IO.Path]::Combine($Fixture.Root,'FrenchExDev2.QuietCli.Core.PoSh')
        $lockPath=[IO.Path]::Combine($module,'resources','dependencies.lock.json')
        $lock=[IO.File]::ReadAllText($lockPath)|ConvertFrom-Json
        $lock.Packages=@(@{Id=$Fixture.Package;Version='1.0.0';Source='https://example.invalid/not-called'})
        [IO.File]::WriteAllText($lockPath,($lock|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $cache=[IO.Path]::Combine($Fixture.Root,'.cache','nuget-resources')
        [void][IO.Directory]::CreateDirectory($cache)
        $nupkg=[IO.Path]::Combine($cache,($Fixture.Package+'.1.0.0.nupkg'))
        $zip=[IO.Compression.ZipFile]::Open($nupkg,[IO.Compression.ZipArchiveMode]::Create)
        try{$entry=$zip.CreateEntry('lib/fixture.bin');$stream=$entry.Open();try{$stream.Write($Fixture.Bytes,0,$Fixture.Bytes.Count)}finally{$stream.Dispose()}}finally{$zip.Dispose()}
    }
}

Describe 'Assert-QuietResource' {
    It 'resolves a loaded managed type name and rejects an unknown one' {
        $resourcesModule=Get-Module Resources
        & $resourcesModule { Test-QuietResourceAssemblyType -AssemblyType 'System.Xml.XmlDocument' }|Should -BeTrue
        & $resourcesModule { Test-QuietResourceAssemblyType -AssemblyType 'QuietCli.Missing.ResourceType' }|Should -BeFalse
    }

    It 'loads an assembly from the verified resource path' {
        $assemblyPath=[Xml.XmlDocument].Assembly.Location
        $resourcesModule=Get-Module Resources
        $assembly=& $resourcesModule { param($Path) Import-QuietResourceAssembly -Path $Path } $assemblyPath
        $assembly.Location|Should -BeExactly $assemblyPath
    }

    It 'returns Ready only for an exactly declared file with matching bytes' {
        $fixture=New-ResourceFixture
        $result=Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath
        $result.State|Should -BeExactly 'Ready'
        $result.SHA256|Should -BeExactly $fixture.Hash
        $result.Restored|Should -BeFalse
        $result.Loaded|Should -BeFalse
    }

    It 'rejects undeclared paths, traversal and duplicate declarations' {
        $fixture=New-ResourceFixture
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath 'resources/other.bin'}|Should -Throw -ExpectedMessage 'ResourceNotDeclared: resources/other.bin'
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath 'resources/../escape.bin'}|Should -Throw -ExpectedMessage 'ResourceNotDeclared: resources/../escape.bin'
        $module=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($fixture.Path))
        $lock=[IO.File]::ReadAllText([IO.Path]::Combine($module,'resources','dependencies.lock.json'))|ConvertFrom-Json
        $lock.Files=@($lock.Files)+@($lock.Files[0])
        [IO.File]::WriteAllText([IO.Path]::Combine($module,'resources','dependencies.lock.json'),($lock|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath}|Should -Throw -ExpectedMessage ('ResourceNotDeclared: '+$fixture.RelativePath)
    }

    It 'rejects a declared path outside the resource path grammar' {
        $fixture=New-ResourceFixture -RelativePath 'resources/space name.bin'
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath}|Should -Throw -ExpectedMessage ('ResourceNotDeclared: '+$fixture.RelativePath)
    }

    It 'previews restoration for missing and checksum-mismatched package resources without writing' {
        $missing=New-ResourceFixture
        [IO.File]::Delete($missing.Path)
        $previewOutput=@(Assert-QuietResource -WorkspaceRoot $missing.Root -RelativePath $missing.RelativePath -WhatIf 6>&1)
        $preview=$previewOutput|Where-Object {$_ -isnot [Management.Automation.InformationRecord]}|Select-Object -Last 1
        $preview.State|Should -BeExactly 'Planned'
        $preview.Loaded|Should -BeFalse
        $preview.Restored|Should -BeFalse
        (Test-Path -LiteralPath $missing.Path)|Should -BeFalse

        $mismatch=New-ResourceFixture
        [IO.File]::WriteAllBytes($mismatch.Path,[byte[]]@(9,8,7))
        $before=[IO.File]::ReadAllBytes($mismatch.Path)
        $previewOutput=@(Assert-QuietResource -WorkspaceRoot $mismatch.Root -RelativePath $mismatch.RelativePath -WhatIf 6>&1)
        $preview=$previewOutput|Where-Object {$_ -isnot [Management.Automation.InformationRecord]}|Select-Object -Last 1
        $preview.State|Should -BeExactly 'Planned'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($mismatch.Path))|Should -BeExactly ([Convert]::ToBase64String($before))
    }

    It 'restores missing and mismatched package resources from the selected workspace script' {
        $missing=New-ResourceFixture
        [IO.File]::Delete($missing.Path)
        Set-ResourceRestoreScript -Fixture $missing
        $missingOutput=@(Assert-QuietResource -WorkspaceRoot $missing.Root -RelativePath $missing.RelativePath 6>&1)
        $result=$missingOutput|Where-Object {$_ -isnot [Management.Automation.InformationRecord]}|Select-Object -Last 1
        ($missingOutput|Where-Object {$_ -is [Management.Automation.InformationRecord]}|ForEach-Object {[string]$_.MessageData}) -join "`n"|Should -Match ('Progress: Extract pinned resource for this checkout '+$missing.RelativePath)
        $result.State|Should -BeExactly 'Ready'
        $result.Restored|Should -BeTrue
        [IO.File]::ReadAllBytes($missing.Path)|Should -Be $missing.Bytes

        $mismatch=New-ResourceFixture
        [IO.File]::WriteAllBytes($mismatch.Path,[byte[]]@(9,8,7))
        Set-ResourceRestoreScript -Fixture $mismatch
        $mismatchOutput=@(Assert-QuietResource -WorkspaceRoot $mismatch.Root -RelativePath $mismatch.RelativePath 6>&1)
        $result=$mismatchOutput|Where-Object {$_ -isnot [Management.Automation.InformationRecord]}|Select-Object -Last 1
        ($mismatchOutput|Where-Object {$_ -is [Management.Automation.InformationRecord]}|ForEach-Object {[string]$_.MessageData}) -join "`n"|Should -Match ('Progress: Replace pinned resource with mismatched checksum '+$mismatch.RelativePath)
        $result.State|Should -BeExactly 'Ready'
        $result.Restored|Should -BeTrue
        [IO.File]::ReadAllBytes($mismatch.Path)|Should -Be $mismatch.Bytes
    }

    It 'falls back to the library restore script when the workspace has none' {
        $fixture=New-ResourceFixture
        [IO.File]::Delete($fixture.Path)
        Set-ResourcePackageCache -Fixture $fixture
        (Test-Path -LiteralPath ([IO.Path]::Combine($fixture.Root,'scripts','Restore-CoreResources.ps1')))|Should -BeFalse
        $result=Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath
        $result.State|Should -BeExactly 'Ready'
        $result.Restored|Should -BeTrue
        [IO.File]::ReadAllBytes($fixture.Path)|Should -Be $fixture.Bytes
    }

    It 'rejects a restore script that leaves the package resource invalid' {
        $fixture=New-ResourceFixture
        [IO.File]::Delete($fixture.Path)
        Set-ResourceRestoreScript -Fixture $fixture -RestoredBytes ([byte[]]@(8,8,8))
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath}|Should -Throw -ExpectedMessage ('ResourceIntegrityFailed: '+$fixture.RelativePath)
    }

    It 'never restores a missing source-built PTY resource' {
        $fixture=New-ResourceFixture -RelativePath 'resources/pty/bridge.dll' -Package 'quietcli-pty'
        [IO.File]::Delete($fixture.Path)
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath}|Should -Throw -ExpectedMessage ('SourceBuiltResourceMissing: '+$fixture.RelativePath+'; run Build-PtyBridge.ps1 explicitly.')
    }

    It 'restores a package whose name differs from the source-built one by case only' {
        $fixture=New-ResourceFixture -RelativePath 'resources/pty/bridge.dll' -Package 'QUIETCLI-PTY'
        [IO.File]::Delete($fixture.Path)
        (Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath -WhatIf).State|Should -BeExactly 'Planned'
    }

    It 'refuses a pinned digest that matches the file in another case only, even after a restore' {
        $fixture=New-ResourceFixture
        $lockPath=[IO.Path]::Combine($fixture.Root,'FrenchExDev2.QuietCli.Core.PoSh','resources','dependencies.lock.json')
        $lock=[IO.File]::ReadAllText($lockPath)|ConvertFrom-Json
        $lock.Files[0].SHA256=$fixture.Hash.ToLowerInvariant()
        $lock.Files[0].SHA256|Should -Not -BeExactly $fixture.Hash
        [IO.File]::WriteAllText($lockPath,($lock|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        Set-ResourceRestoreScript -Fixture $fixture
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath 6>$null}|Should -Throw -ExpectedMessage ('ResourceIntegrityFailed: '+$fixture.RelativePath)
    }

    It 'names the package in the restore operation' {
        $fixture=New-ResourceFixture
        [IO.File]::Delete($fixture.Path)
        Set-ResourceRestoreScript -Fixture $fixture
        $records=@(Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath -Verbose 4>&1 6>$null|Where-Object {$_ -is [Management.Automation.VerboseRecord]})
        (@($records.Message) -join "`n")|Should -BeLike '*Performing the operation "Restore checksum-pinned package fixture-package" on target "*fixture.bin".*'
    }

    It 'keeps the Ensure-QuietResource alias for existing consumers' {
        $exported=(Get-Module Resources).ExportedAliases
        @($exported.Keys)|Should -Be @('Ensure-QuietResource')
        $exported['Ensure-QuietResource'].Definition|Should -BeExactly 'Assert-QuietResource'
    }

    It 'rejects a preloaded type whose assembly does not match the pinned resource' {
        $fixture=New-ResourceFixture
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath -AssemblyType System.Xml.XmlDocument}|Should -Throw -ExpectedMessage 'ResourceAssemblyConflict:*'
    }

    It 'loads a valid pinned assembly type and reports that it was loaded' {
        $assemblyPath=[Xml.XmlDocument].Assembly.Location
        $bytes=[IO.File]::ReadAllBytes($assemblyPath)
        $fixture=New-ResourceFixture -RelativePath 'resources/runtime.dll' -Package 'runtime-fixture' -Bytes $bytes
        Mock Import-QuietResourceAssembly -ModuleName Resources {}
        $result=Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath -AssemblyType 'System.Xml.XmlDocument'
        $result.State|Should -BeExactly 'Ready'
        $result.Loaded|Should -BeTrue
        Should -Invoke Import-QuietResourceAssembly -ModuleName Resources -Exactly -Times 1 -ParameterFilter {$Path -ceq $fixture.Path}
    }

    It 'reports a missing type from a valid assembly' {
        $bytes=[IO.File]::ReadAllBytes([Xml.XmlDocument].Assembly.Location)
        $fixture=New-ResourceFixture -RelativePath 'resources/runtime.dll' -Package 'runtime-fixture' -Bytes $bytes
        {Assert-QuietResource -WorkspaceRoot $fixture.Root -RelativePath $fixture.RelativePath -AssemblyType 'QuietCli.Missing.ResourceType'}|Should -Throw -ExpectedMessage 'ResourceAssemblyTypeMissing: QuietCli.Missing.ResourceType'
    }
}
