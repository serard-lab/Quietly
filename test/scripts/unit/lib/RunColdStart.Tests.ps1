#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'RunColdStart'
    $script:newModule={
        param([hashtable]$Files)
        $root=[IO.Path]::Combine($TestDrive,'module-'+[guid]::NewGuid().ToString('N'))
        $manifest=New-QuietTestFile ([IO.Path]::Combine($root,'Mod.psd1')) '@{}'
        foreach($entry in $Files.GetEnumerator()){$null=New-QuietTestFile ([IO.Path]::Combine($root,$entry.Key)) $entry.Value}
        $manifest
    }
}

Describe 'ConvertFrom-RunColdSample' {
    It 'parses invariant-culture durations' {
        $sample=ConvertFrom-RunColdSample @('12.5','0','1e3')
        $sample.Import|Should -Be 12.5
        $sample.First|Should -Be 0
        $sample.Second|Should -Be 1000
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='null';Fields=$null}
        @{Label='no field';Fields=@()}
        @{Label='two fields';Fields=@('1','2')}
        @{Label='four fields';Fields=@('1','2','3','4')}
        @{Label='a negative value';Fields=@('1','-2','3')}
        @{Label='a negative value above minus one';Fields=@('1','2','-0.5')}
        @{Label='a comma decimal';Fields=@('1,5','2','3')}
        @{Label='infinity';Fields=@('1','Infinity','3')}
        @{Label='NaN';Fields=@('NaN','2','3')}
        @{Label='text';Fields=@('1','2','fast')}
        @{Label='an empty field';Fields=@('1','','3')}
    ) {
        {ConvertFrom-RunColdSample $Fields}|Should -Throw -ExpectedMessage 'ColdSampleInvalid'
    }

    It 'round-trips generated nonnegative durations' {
        $null=Invoke-QuietProperty -Name 'cold sample round trip' -Seed (Get-QuietTestSeed) -Count 200 -Generator {
            param($r) [double[]]@(1..3|ForEach-Object {[Math]::Round($r.NextDouble()*100000,$r.Next(0,6))})
        } -Property {
            param($values)
            $sample=ConvertFrom-RunColdSample @($values|ForEach-Object {$_.ToString('R',[Globalization.CultureInfo]::InvariantCulture)})
            $sample.Import -eq $values[0] -and $sample.First -eq $values[1] -and $sample.Second -eq $values[2]
        }
    }
}

Describe 'Run module sizes' {
    It 'sums every file under the manifest directory' {
        $manifest=& $script:newModule @{'a.dll'='12345';'lib/engine/b.dll'='xy';'lib/engine/win-x64/c.dll'='abc'}
        Get-RunModuleFootprintBytes -ManifestPath $manifest|Should -Be (3+5+2+3)
    }

    It 'measures the CLR-selected engine directory without RID slots when no protocol exists' {
        $manifest=& $script:newModule @{'lib/engine/e.dll'='1234';'lib/engine/runtimes/x.so'='12';'lib/engine/linux-x64/r.dll'='123456';'lib/inprocess/i.dll'='123';'lib/inprocess/win-arm64/r.dll'='1234567'}
        $expected=if([Environment]::Version.Major -ge 11){6}else{3}
        Get-RunModuleHostedPathBytes -ManifestPath $manifest|Should -Be $expected
    }

    It 'measures lib/<Directory> for CLR <Clr> when no protocol exists' -ForEach @(
        @{Clr=10;Directory='inprocess';Expected=3}
        @{Clr=11;Directory='engine';Expected=6}
    ) {
        $manifest=& $script:newModule @{'lib/engine/e.dll'='1234';'lib/engine/runtimes/x.so'='12';'lib/inprocess/i.dll'='123';'lib/inprocess/win-arm64/r.dll'='1234567'}
        Get-RunModuleHostedPathBytes -ManifestPath $manifest -ClrMajor $Clr|Should -Be $Expected
    }

    It 'counts a directory whose name is a RID slot in another case only' {
        $manifest=& $script:newModule @{'lib/engine/e.dll'='1234';'lib/engine/Linux-X64/u.dll'='12345';'lib/engine/linux-musl-arm64/r.dll'='123456'}
        Get-RunModuleHostedPathBytes -ManifestPath $manifest -ClrMajor 11|Should -Be 9
    }

    It 'measures the directory selected by the module protocol for the requested RID' {
        $manifest=& $script:newModule @{
            'src/Protocol.ps1'='function Resolve-QuietManagedTarget { param($ModuleRoot,$RuntimeIdentifier) [pscustomobject]@{Directory=''lib/rid/''+$RuntimeIdentifier} }'
            'lib/rid/linux-x64/a.dll'='12345'
            'lib/rid/win-x64/b.dll'='1'
        }
        Get-RunModuleHostedPathBytes -ManifestPath $manifest -RuntimeIdentifier 'linux-x64'|Should -Be 5
    }

    It 'reports a missing hosted directory' {
        $manifest=& $script:newModule @{'src/Protocol.ps1'='function Resolve-QuietManagedTarget { [pscustomobject]@{Directory=''lib/none''} }'}
        {Get-RunModuleHostedPathBytes -ManifestPath $manifest}|Should -Throw -ExpectedMessage 'RunModuleHostedPathMissing:*'
    }
}

Describe 'Get-RunModulePackageBytes' {
    BeforeAll {
        # The doubles below need a command to replace. A host without a loadable PSResourceGet gets a module-scoped
        # stand-in with the same parameters, removed after this block, so no real packaging ever runs here.
        $script:packagingStub=-not (Get-Command Compress-PSResource -ErrorAction SilentlyContinue)
        if($script:packagingStub){
            & (Get-Module RunColdStart) {function script:Compress-PSResource {param([string]$Path,[string]$DestinationPath,[switch]$PassThru) throw 'Compress-PSResource stand-in must be mocked'}}
        }
    }
    AfterAll {
        if($script:packagingStub){& (Get-Module RunColdStart) {Remove-Item -LiteralPath Function:\Compress-PSResource}}
    }
    BeforeEach {
        $script:destinations=[Collections.Generic.List[string]]::new()
    }

    It 'returns the package size and removes its scratch directory' {
        Mock Compress-PSResource -ModuleName RunColdStart {
            $script:destinations.Add($DestinationPath)
            $path=[IO.Path]::Combine($DestinationPath,'Mod.1.0.0.nupkg')
            [IO.File]::WriteAllBytes($path,[byte[]]::new(321))
            [IO.FileInfo]::new($path)
        }
        $manifest=& $script:newModule @{}
        Get-RunModulePackageBytes -ManifestPath $manifest|Should -Be 321
        Should -Invoke Compress-PSResource -ModuleName RunColdStart -Exactly 1 -ParameterFilter {$Path -ceq [IO.Path]::GetDirectoryName($manifest) -and $PassThru}
        Test-Path -LiteralPath $script:destinations[0]|Should -BeFalse
        $script:destinations[0]|Should -Not -BeLike ([IO.Path]::GetDirectoryName($manifest)+'*')
        [IO.Path]::GetDirectoryName($script:destinations[0])|Should -BeExactly ([IO.Path]::GetTempPath().TrimEnd([IO.Path]::DirectorySeparatorChar))
        [IO.Path]::GetFileName($script:destinations[0])|Should -MatchExactly '^quietcli-coldstart-pkg-[0-9a-f]{32}$'
    }

    It 'locates a file result by its full name, not by the text it was created from' {
        Mock Compress-PSResource -ModuleName RunColdStart {
            # A relative FileInfo resolves against the process directory, which the PowerShell location does not follow.
            $previous=[Environment]::CurrentDirectory
            try{[Environment]::CurrentDirectory=$DestinationPath;$file=[IO.FileInfo]::new('Mod.nupkg')}
            finally{[Environment]::CurrentDirectory=$previous}
            [IO.File]::WriteAllBytes($file.FullName,[byte[]]::new(9))
            $file
        }
        Get-RunModulePackageBytes -ManifestPath (& $script:newModule @{})|Should -Be 9
    }

    It 'accepts a string path result' {
        Mock Compress-PSResource -ModuleName RunColdStart {
            $path=[IO.Path]::Combine($DestinationPath,'Mod.nupkg');[IO.File]::WriteAllBytes($path,[byte[]]::new(7));$path
        }
        Get-RunModulePackageBytes -ManifestPath (& $script:newModule @{})|Should -Be 7
    }

    It 'reports a missing package and still removes the scratch directory' {
        Mock Compress-PSResource -ModuleName RunColdStart {$script:destinations.Add($DestinationPath);[IO.Path]::Combine($DestinationPath,'none.nupkg')}
        {Get-RunModulePackageBytes -ManifestPath (& $script:newModule @{})}|Should -Throw -ExpectedMessage 'RunModulePackageMissing:*'
        Test-Path -LiteralPath $script:destinations[0]|Should -BeFalse
    }

    It 'propagates a packaging failure and removes the scratch directory' {
        Mock Compress-PSResource -ModuleName RunColdStart {$script:destinations.Add($DestinationPath);throw 'pack failed'}
        {Get-RunModulePackageBytes -ManifestPath (& $script:newModule @{})}|Should -Throw -ExpectedMessage 'pack failed'
        Test-Path -LiteralPath $script:destinations[0]|Should -BeFalse
    }
}
