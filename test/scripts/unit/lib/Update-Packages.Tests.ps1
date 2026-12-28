#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:packagesModule = Import-QuietTestLibrary -Name 'Update-Packages'
    $script:seed = Get-QuietTestSeed
    $script:checkout = & $packagesModule { Split-Path ([IO.Path]::GetDirectoryName((Split-Path $ExecutionContext.SessionState.Module.Path -Parent))) -Parent }
    $script:flat = 'https://api.nuget.org/v3-flatcontainer/'
    $script:registration = 'https://api.nuget.org/v3/registration5-gz-semver2/'

    function Invoke-Private {
        param([Parameter(Mandatory)][string]$Name, [hashtable]$Parameters = @{})
        & $packagesModule { param($command, $arguments) & $command @arguments } $Name $Parameters
    }

    # A fake executable: a script answering the first response whose Match regex accepts its joined
    # arguments, logging every call. It never reaches a real tool.
    function New-FakeTool {
        param([Parameter(Mandatory)][string]$Name, [object[]]$Responses = @())
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $world = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'world.json')) -Text (ConvertTo-Json -InputObject @($Responses) -Depth 6)
        $log = [IO.Path]::Combine($directory, 'calls.log')
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($directory, $Name + '.ps1')) -Text (@(
            '$responses = @(Get-Content -LiteralPath ''' + $world + ''' -Raw | ConvertFrom-Json)'
            '$line = $args -join '' '''
            '[IO.File]::AppendAllText(''' + $log + ''', $line + "`n")'
            'foreach ($response in $responses) { if ($line -match $response.Match) { if ($response.Text) { $response.Text -split "`n" }; exit $response.Exit } }'
            'exit 97'
        ) -join "`n")
        [pscustomobject]@{ Path = $path; Log = $log }
    }

    function Get-FakeCalls([object]$Tool) {
        if (Test-Path -LiteralPath $Tool.Log) { @([IO.File]::ReadAllLines($Tool.Log)) } else { @() }
    }

    function Add-NuGetVersions([string]$Id, [string[]]$Versions) {
        $script:nuget.Responses[$flat + $Id.ToLowerInvariant() + '/index.json'] = [pscustomobject]@{ versions = $Versions }
    }

    function Add-NuGetCatalog {
        param([string]$Id, [string]$Version, [string[]]$Entries = @(), [object[]]$Groups, [switch]$NoEntries)
        $leafUri = 'https://catalog.test/' + $Id + '/' + $Version + '.json'
        $script:nuget.Responses[$registration + $Id.ToLowerInvariant() + '/' + $Version.ToLowerInvariant() + '.json'] = [pscustomobject]@{ catalogEntry = $leafUri }
        $leaf = [ordered]@{ id = $Id }
        if (-not $NoEntries) { $leaf['packageEntries'] = @($Entries | ForEach-Object { [pscustomobject]@{ fullName = $_ } }) }
        if ($null -ne $Groups) { $leaf['dependencyGroups'] = $Groups }
        $script:nuget.Responses[$leafUri] = [pscustomobject]$leaf
        $leafUri
    }

    function Reset-NuGetWorld {
        $script:nuget = @{ Responses = @{}; FailLeft = @{} }
        $script:requests = [Collections.Generic.List[object]]::new()
        $script:sleeps = [Collections.Generic.List[int]]::new()
        $script:parallel = [Collections.Generic.List[object]]::new()
    }

    function Register-NuGetDoubles {
        Mock Invoke-RestMethod -ModuleName 'Update-Packages' {
            $address = [string]$Uri
            $script:requests.Add([pscustomobject]@{ Uri = $address; Timeout = $PesterBoundParameters['ConnectionTimeoutSeconds'] })
            if ($script:nuget.FailLeft.ContainsKey($address) -and $script:nuget.FailLeft[$address] -gt 0) {
                $script:nuget.FailLeft[$address]--
                throw ('Unreachable ' + $address)
            }
            if ($script:nuget.Responses.ContainsKey($address)) { return $script:nuget.Responses[$address] }
            throw ('UnknownUri ' + $address)
        }
        Mock Start-Sleep -ModuleName 'Update-Packages' { $script:sleeps.Add($Milliseconds) }
        # Parallel work runs sequentially in the module, so the module-scoped doubles answer it.
        Mock Invoke-QuietPackageParallel -ModuleName 'Update-Packages' {
            $script:parallel.Add([pscustomobject]@{ Command = $Command; ThrottleLimit = $ThrottleLimit; Inputs = @($InputObject) })
            & $script:packagesModule { param($command, $calls) foreach ($call in $calls) { & $command @call } } $Command @($InputObject)
        }
    }
}

Describe 'Update-Packages framework rules' {
    It 'parses <Moniker> as <Family> <Version> <Platform>' -ForEach @(
        @{ Moniker = 'net11.0'; Family = 'netcore'; Version = '11.0'; Platform = '' }
        @{ Moniker = ' NET8.0 '; Family = 'netcore'; Version = '8.0'; Platform = '' }
        @{ Moniker = 'net5.0'; Family = 'netcore'; Version = '5.0'; Platform = '' }
        @{ Moniker = 'net5.0-windows10.0.19041'; Family = 'netcore'; Version = '5.0'; Platform = 'windows' }
        @{ Moniker = 'NET11.0-Android'; Family = 'netcore'; Version = '11.0'; Platform = 'android' }
        @{ Moniker = 'netcoreapp3.1'; Family = 'netcore'; Version = '3.1'; Platform = '' }
        @{ Moniker = '.NETCoreApp2.2'; Family = 'netcore'; Version = '2.2'; Platform = '' }
        @{ Moniker = 'netstandard2.0'; Family = 'netstandard'; Version = '2.0'; Platform = '' }
        @{ Moniker = '.NETStandard2.1'; Family = 'netstandard'; Version = '2.1'; Platform = '' }
        @{ Moniker = 'net45'; Family = 'netfx'; Version = $null; Platform = '' }
        @{ Moniker = 'net481'; Family = 'netfx'; Version = $null; Platform = '' }
        @{ Moniker = '.NETFramework4.7.2'; Family = 'netfx'; Version = $null; Platform = '' }
        @{ Moniker = 'net4.8'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'net9'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'net4721'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'xnet11.0'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'net11.0x'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'net11.0-'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'netcoreapp3.1x'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = '..netstandard2.0'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'netstandard2.0x'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = 'native'; Family = 'unknown'; Version = $null; Platform = '' }
        @{ Moniker = ''; Family = 'unknown'; Version = $null; Platform = '' }
    ) {
        $tfm = Invoke-Private 'ConvertTo-QuietTfm' @{ Moniker = $Moniker }
        $tfm.Family | Should -BeExactly $Family
        if ($null -eq $Version) { $tfm.Version | Should -BeNullOrEmpty } else { $tfm.Version | Should -Be ([version]$Version) }
        $tfm.Platform | Should -BeExactly $Platform
    }

    It 'judges <Package> assets for a <Target> project as <Expected>' -ForEach @(
        @{ Package = 'net11.0'; Target = 'net11.0'; Expected = $true }
        @{ Package = 'net8.0'; Target = 'net11.0'; Expected = $true }
        @{ Package = 'net12.0'; Target = 'net11.0'; Expected = $false }
        @{ Package = 'netcoreapp3.1'; Target = 'net11.0'; Expected = $true }
        @{ Package = 'net11.0-windows'; Target = 'net11.0'; Expected = $false }
        @{ Package = 'net11.0-windows'; Target = 'net11.0-windows'; Expected = $true }
        @{ Package = 'net11.0'; Target = 'net11.0-windows'; Expected = $true }
        @{ Package = 'net11.0-android'; Target = 'net11.0-windows'; Expected = $false }
        @{ Package = 'netstandard2.0'; Target = 'netcoreapp2.2'; Expected = $true }
        @{ Package = 'netstandard2.1'; Target = 'netcoreapp2.2'; Expected = $false }
        @{ Package = 'netstandard2.1'; Target = 'netcoreapp3.0'; Expected = $true }
        @{ Package = 'netstandard2.1'; Target = 'net11.0'; Expected = $true }
        @{ Package = 'netstandard2.2'; Target = 'net11.0'; Expected = $false }
        @{ Package = 'net472'; Target = 'net11.0'; Expected = $false }
        @{ Package = 'native'; Target = 'net11.0'; Expected = $false }
        @{ Package = 'net8.0'; Target = 'net472'; Expected = $false }
        @{ Package = 'netstandard2.0'; Target = 'netstandard2.0'; Expected = $false }
    ) {
        Invoke-Private 'Test-QuietTfmCompatible' @{ Package = $Package; Target = $Target } | Should -BeExactly $Expected
    }

    It 'accepts a package for <Target> from <Tfms> as <Expected>' -ForEach @(
        @{ Tfms = @(); Target = 'net11.0'; Expected = $true }
        @{ Tfms = @('native', 'any'); Target = 'net11.0'; Expected = $true }
        @{ Tfms = @('net472'); Target = 'net11.0'; Expected = $false }
        @{ Tfms = @('net472', 'netstandard2.0'); Target = 'net11.0'; Expected = $true }
        @{ Tfms = @('native', 'net12.0'); Target = 'net11.0'; Expected = $false }
        @{ Tfms = @('net12.0', 'net11.0'); Target = 'net11.0'; Expected = $true }
    ) {
        Invoke-Private 'Test-QuietPackageCompatible' @{ Tfms = $Tfms; Target = $Target } | Should -BeExactly $Expected
    }

    It 'accepts a package without any framework list' {
        Invoke-Private 'Test-QuietPackageCompatible' @{ Target = 'net11.0' } | Should -BeExactly $true
    }
}

Describe 'Update-Packages version rules' {
    It 'compares <Left> with <Right> as <Expected>' -ForEach @(
        @{ Left = '1.0.0'; Right = '1.0.0'; Expected = 0 }
        @{ Left = '1.0'; Right = '1.0.0.0'; Expected = 0 }
        @{ Left = '1'; Right = '1.0.0.0'; Expected = 0 }
        @{ Left = '2'; Right = '1.9.9.9'; Expected = 1 }
        @{ Left = '1.0.0.2'; Right = '2.0.0.1'; Expected = -1 }
        @{ Left = '1.0.1'; Right = '1.0.0'; Expected = 1 }
        @{ Left = '1.0.0'; Right = '1.0.0.1'; Expected = -1 }
        @{ Left = '10.0.0'; Right = '9.0.0'; Expected = 1 }
        @{ Left = '2.0.0'; Right = '1.9.9'; Expected = 1 }
        @{ Left = '1.0.0'; Right = '1.0.0-rc.1'; Expected = 1 }
        @{ Left = '1.0.0-rc.1'; Right = '1.0.0'; Expected = -1 }
        @{ Left = '1.0.0-alpha'; Right = '1.0.0-beta'; Expected = -1 }
        @{ Left = '1.0.0-beta'; Right = '1.0.0-alpha'; Expected = 1 }
        @{ Left = '1.0.0-preview.10'; Right = '1.0.0-preview.9'; Expected = 1 }
        @{ Left = '1.0.0-preview.9'; Right = '1.0.0-preview.10'; Expected = -1 }
        @{ Left = '1.0.0-preview.9'; Right = '1.0.0-preview'; Expected = 1 }
        @{ Left = '1.0.0-preview'; Right = '1.0.0-preview.9'; Expected = -1 }
        @{ Left = '1.0.0-alpha.1'; Right = '1.0.0-alpha.beta'; Expected = -1 }
        @{ Left = '1.0.0-alpha.beta'; Right = '1.0.0-alpha.1'; Expected = 1 }
        @{ Left = '1.0.0-RC.1'; Right = '1.0.0-rc.1'; Expected = 0 }
        @{ Left = '1.0.0+build.1'; Right = '1.0.0+build.2'; Expected = 0 }
        @{ Left = '1.0.0-rc.1+x'; Right = '1.0.0-rc.1'; Expected = 0 }
        @{ Left = '1.0.0-rc-1'; Right = '1.0.0-rc.1'; Expected = 1 }
        @{ Left = '1.0.0-1-a'; Right = '1.0.0-2'; Expected = 1 }
        @{ Left = '1.0.0-alpha.1'; Right = '1.0.0-alpha.-x'; Expected = -1 }
        @{ Left = '1.0.0-alpha.-x'; Right = '1.0.0-alpha.1'; Expected = 1 }
        @{ Left = '1.0.0.0.9'; Right = '1.0.0.0.1'; Expected = 0 }
    ) {
        Invoke-Private 'Compare-QuietSemVer' @{ Left = $Left; Right = $Right } | Should -BeExactly $Expected
    }

    It 'orders generated versions as a total order' {
        $compare = (& $packagesModule { Get-Command Compare-QuietSemVer -CommandType Function }).ScriptBlock
        $null = Invoke-QuietProperty -Name 'semver-order' -Seed $seed -Count 150 -Generator {
            param($random)
            $make = {
                $core = @(1..(1 + $random.Next(4)) | ForEach-Object { $random.Next(4) }) -join '.'
                $labels = @('alpha', 'beta', 'rc', 'preview', '0', '1', '2', '10', 'x-y')
                if ($random.Next(2)) { $core += '-' + (@(1..(1 + $random.Next(3)) | ForEach-Object { $labels[$random.Next($labels.Count)] }) -join '.') }
                if (-not $random.Next(4)) { $core += '+meta' + $random.Next(9) }
                $core
            }
            @{ A = & $make; B = & $make; C = & $make }
        } -Property {
            param($case)
            $ab = & $compare $case.A $case.B
            $ba = & $compare $case.B $case.A
            if ($ab -notin -1, 0, 1) { throw "range $ab" }
            if ($ab -ne -$ba) { throw "antisymmetry $ab $ba" }
            if ((& $compare $case.A $case.A) -ne 0) { throw 'reflexivity' }
            $bc = & $compare $case.B $case.C
            if ($ab -le 0 -and $bc -le 0 -and (& $compare $case.A $case.C) -gt 0) { throw 'transitivity' }
            $true
        }
    }

    It 'reads <Version> as literal <Expected>' -ForEach @(
        @{ Version = '1'; Expected = $true }
        @{ Version = '1.0'; Expected = $true }
        @{ Version = '1.0.0'; Expected = $true }
        @{ Version = '1.2.3.4'; Expected = $true }
        @{ Version = '1.0.0-rc.1'; Expected = $true }
        @{ Version = '1.0.0-rc-1.x'; Expected = $true }
        @{ Version = '1.0.0-rc.1+abc.def'; Expected = $true }
        @{ Version = '1.0.0+abc'; Expected = $true }
        @{ Version = '1.2.3.4.5'; Expected = $false }
        @{ Version = '$(PackageVersion)'; Expected = $false }
        @{ Version = '[1.0,2.0)'; Expected = $false }
        @{ Version = '[1.0.0]'; Expected = $false }
        @{ Version = ''; Expected = $false }
        @{ Version = '1.0.0-'; Expected = $false }
        @{ Version = '1.0.0-rc..1'; Expected = $false }
        @{ Version = '1.0.0-rc_1'; Expected = $false }
        @{ Version = '1.0.0+'; Expected = $false }
        @{ Version = ' 1.0.0'; Expected = $false }
        @{ Version = '1.0.0 '; Expected = $false }
        @{ Version = "1.0.0`n"; Expected = $false }
        @{ Version = 'v1.0.0'; Expected = $false }
    ) {
        Invoke-Private 'Test-QuietPackageVersionLiteral' @{ Version = $Version } | Should -BeExactly $Expected
    }
}

Describe 'Update-Packages props elements' {
    BeforeAll {
        $script:props = @'
<Project>
  <!-- <PackageVersion Include="Hidden" Version="0.1.0" /> -->
  <!--
    <PackageVersion Include="HiddenToo" Version="0.2.0" />
  --><PackageVersion Include="AfterComment" Version="0.3.0" />
  <ItemGroup>
    <PackageVersion Include="Alpha" Version="1.0.0" />
    <PackageVersion Version="2.0.0" Include="Beta" Condition="'$(TargetFramework)' == 'net11.0'" />
    <packageversion include="Gamma" VERSION = "3.0.0"></packageversion>
    <PackageVersion Include="NoVersion" />
    <PackageVersion Version="4.0.0" />
    <PackageVersion Include='Single' Version='5.0.0' />
    <PackageVersion Include="Empty" Version="6.0.0" Condition="" />
    <PackageVersionOverride Include="Override" Version="7.0.0" />
  </ItemGroup>
</Project>
'@.Replace("`r`n", "`n")
    }

    It 'lists active elements with their position and condition' {
        $elements = @(Invoke-Private 'Get-QuietPackageVersionElements' @{ Content = $props })
        @($elements | ForEach-Object { $_.Id + '|' + $_.Version + '|' + $_.Condition }) | Should -BeExactly @(
            'AfterComment|0.3.0|'
            'Alpha|1.0.0|'
            "Beta|2.0.0|'`$(TargetFramework)' == 'net11.0'"
            'Gamma|3.0.0|'
            'Empty|6.0.0|'
        )
        @($elements.Index) | Should -BeExactly @(
            $props.IndexOf('<PackageVersion Include="AfterComment"')
            $props.IndexOf('<PackageVersion Include="Alpha"')
            $props.IndexOf('<PackageVersion Version="2.0.0"')
            $props.IndexOf('<packageversion include="Gamma"')
            $props.IndexOf('<PackageVersion Include="Empty"')
        )
    }

    It 'treats an element starting inside a comment span as commented out' {
        $text = 'abcde<PackageVersion Include="A" Version="1.0" />'
        $match = [regex]::Match($text, '<PackageVersion\b[^>]*?/?>')
        Invoke-Private 'Read-QuietPackageVersionElement' @{ Match = $match; Comments = @([pscustomobject]@{ Index = 5; Length = 1 }) } | Should -BeNullOrEmpty
        Invoke-Private 'Read-QuietPackageVersionElement' @{ Match = $match; Comments = @([pscustomobject]@{ Index = 0; Length = 5 }) } | Should -Not -BeNullOrEmpty
        (Invoke-Private 'Read-QuietPackageVersionElement' @{ Match = $match }).Id | Should -BeExactly 'A'
    }

    It 'rewrites only the elements matching id, version and condition' {
        $updates = @(
            [pscustomobject]@{ Id = 'alpha'; Current = '1.0.0'; Condition = ''; Latest = '1.5.0' }
            [pscustomobject]@{ Id = 'Beta'; Current = '2.0.0'; Condition = "'`$(TargetFramework)' == 'net11.0'"; Latest = '2.1.0' }
            [pscustomobject]@{ Id = 'Gamma'; Current = '3.0.0'; Condition = 'other'; Latest = '9.9.9' }
            [pscustomobject]@{ Id = 'Hidden'; Current = '0.1.0'; Condition = ''; Latest = '9.9.9' }
            [pscustomobject]@{ Id = 'Empty'; Current = '6.0.0-RC'; Condition = ''; Latest = '9.9.9' }
        )
        $result = Invoke-Private 'Set-QuietPackageVersion' @{ Content = $props; Updates = $updates }
        $result.Count | Should -Be 2
        $result.Content | Should -BeExactly $props.Replace('Include="Alpha" Version="1.0.0"', 'Include="Alpha" Version="1.5.0"').Replace('<PackageVersion Version="2.0.0" Include="Beta"', '<PackageVersion Version="2.1.0" Include="Beta"')
    }

    It 'rewrites a spaced Version attribute in place' {
        $result = Invoke-Private 'Set-QuietPackageVersion' @{ Content = $props; Updates = @([pscustomobject]@{ Id = 'Gamma'; Current = '3.0.0'; Condition = ''; Latest = '3.1.0-rc.1' }) }
        $result.Count | Should -Be 1
        $result.Content | Should -BeExactly $props.Replace('VERSION = "3.0.0"', 'VERSION = "3.1.0-rc.1"')
    }

    It 'reports zero rewrites when nothing matches' {
        $result = Invoke-Private 'Set-QuietPackageVersion' @{ Content = $props; Updates = @([pscustomobject]@{ Id = 'Nope'; Current = '1.0.0'; Condition = ''; Latest = '2.0.0' }) }
        $result.Count | Should -Be 0
        $result.Content | Should -BeExactly $props
    }
}

Describe 'Update-Packages nuget.org reads' {
    BeforeEach {
        Reset-NuGetWorld
        Register-NuGetDoubles
    }

    It 'reads asset frameworks from the catalog leaf' {
        $null = Add-NuGetCatalog -Id 'Some.Package' -Version '2.0.0-RC.1' -Entries @(
            'lib/net8.0/a.dll', 'lib/NET8.0/b.dll', 'ref/netstandard2.0/a.dll', 'runtimes/win-x64/lib/net11.0/a.dll'
            'LIB/net9.0/x.dll', 'lib/net6.0/', 'lib/a.dll', 'content/lib/net7.0/x.dll', 'build/net5.0/x.targets', 'runtimes/linux-x64/native/x.so'
        ) -Groups @([pscustomobject]@{ targetFramework = 'net472' })
        $info = Invoke-Private 'Read-QuietPackageTfms' @{ Id = 'Some.Package'; Version = '2.0.0-RC.1' }
        $info.Id | Should -BeExactly 'Some.Package'
        $info.Version | Should -BeExactly '2.0.0-RC.1'
        $info.Tfms | Should -BeExactly @('net11.0', 'net8.0', 'net9.0', 'netstandard2.0')
        $info.Tfms.GetType() | Should -Be ([string[]])
        $info.Source | Should -BeExactly 'assets'
        $info.Error | Should -BeNullOrEmpty
        @($requests.Uri) | Should -BeExactly @(($registration + 'some.package/2.0.0-rc.1.json'), 'https://catalog.test/Some.Package/2.0.0-RC.1.json')
        @($requests.Timeout) | Should -BeExactly @(20, 20)
    }

    It 'falls back to dependency groups' {
        $null = Add-NuGetCatalog -Id 'Deps' -Version '1.0.0' -Entries @('build/x.targets') -Groups @(
            [pscustomobject]@{ targetFramework = '.NETStandard2.0' }, [pscustomobject]@{ targetFramework = '' }, [pscustomobject]@{ id = 'nothing' }, [pscustomobject]@{ targetFramework = 'net8.0' }
        )
        $info = Invoke-Private 'Read-QuietPackageTfms' @{ Id = 'Deps'; Version = '1.0.0' }
        $info.Tfms | Should -BeExactly @('.NETStandard2.0', 'net8.0')
        $info.Source | Should -BeExactly 'dependencies'
    }

    It 'reports none for a leaf without entries or groups' {
        $null = Add-NuGetCatalog -Id 'Bare' -Version '1.0.0' -NoEntries
        $info = Invoke-Private 'Read-QuietPackageTfms' @{ Id = 'Bare'; Version = '1.0.0' }
        $info.Tfms.Count | Should -Be 0
        $info.Tfms.GetType() | Should -Be ([string[]])
        $info.Source | Should -BeExactly 'none'
    }

    It 'retries a failing lookup twice before giving up' {
        $leaf = Add-NuGetCatalog -Id 'Flaky' -Version '1.0.0' -Entries @('lib/net8.0/a.dll')
        $nuget.FailLeft[$leaf] = 2
        (Invoke-Private 'Read-QuietPackageTfms' @{ Id = 'Flaky'; Version = '1.0.0' }).Source | Should -BeExactly 'assets'
        @($sleeps) | Should -BeExactly @(300, 600)
        $requests.Count | Should -Be 6

        Reset-NuGetWorld
        $leaf = Add-NuGetCatalog -Id 'Down' -Version '1.0.0' -Entries @('lib/net8.0/a.dll')
        $nuget.FailLeft[$leaf] = 3
        $info = Invoke-Private 'Read-QuietPackageTfms' @{ Id = 'Down'; Version = '1.0.0' }
        $info.Source | Should -BeExactly 'error'
        $info.Error | Should -BeExactly ('Unreachable ' + $leaf)
        $info.Tfms.Count | Should -Be 0
        $info.Tfms.GetType() | Should -Be ([string[]])
        $info.Id | Should -BeExactly 'Down'
        $info.Version | Should -BeExactly '1.0.0'
        @($sleeps) | Should -BeExactly @(300, 600)
    }

    It 'caches framework lookups by lowercase id and version' {
        $null = Add-NuGetCatalog -Id 'Cached' -Version '1.0.0-Beta' -Entries @('lib/net8.0/a.dll')
        $cache = @{}
        $first = Invoke-Private 'Get-QuietPackageTfms' @{ Id = 'Cached'; Version = '1.0.0-Beta'; Cache = $cache }
        $second = Invoke-Private 'Get-QuietPackageTfms' @{ Id = 'CACHED'; Version = '1.0.0-beta'; Cache = $cache }
        [object]::ReferenceEquals($first, $second) | Should -BeTrue
        @($cache.Keys) | Should -BeExactly @('cached/1.0.0-beta')
        $requests.Count | Should -Be 2
    }

    It 'prefetches each missing id and version once' {
        $null = Add-NuGetCatalog -Id 'One' -Version '1.0.0-RC' -Entries @('lib/net8.0/a.dll')
        $null = Add-NuGetCatalog -Id 'Two' -Version '2.0.0-Beta' -Entries @('lib/net9.0/a.dll')
        $known = [pscustomobject]@{ Id = 'Known'; Tfms = @('x') }
        $cache = @{ 'known/1.0.0-rc' = $known }
        $pairs = @(
            [pscustomobject]@{ Id = 'One'; Version = '1.0.0-RC' }, [pscustomobject]@{ Id = 'one'; Version = '1.0.0-rc' }
            [pscustomobject]@{ Id = 'Known'; Version = '1.0.0-Rc' }, [pscustomobject]@{ Id = 'Two'; Version = '2.0.0-Beta' }
        )
        Invoke-Private 'Add-QuietPackageTfmsParallel' @{ Pairs = $pairs; Cache = $cache; ParallelMax = 3 } | Should -BeNullOrEmpty
        $parallel.Count | Should -Be 1
        $parallel[0].Command | Should -BeExactly 'Read-QuietPackageTfms'
        $parallel[0].ThrottleLimit | Should -Be 3
        @($parallel[0].Inputs | ForEach-Object { $_.Id + '/' + $_.Version }) | Should -BeExactly @('One/1.0.0-RC', 'Two/2.0.0-Beta')
        @($cache.Keys | Sort-Object) | Should -BeExactly @('known/1.0.0-rc', 'one/1.0.0-rc', 'two/2.0.0-beta')
        $cache['known/1.0.0-rc'] | Should -Be $known
        $cache['two/2.0.0-beta'].Tfms | Should -BeExactly @('net9.0')
    }

    It 'reports an id whose parallel result was lost as a lookup without versions' {
        Add-NuGetVersions 'Alpha' @('1.0.0')
        Mock Invoke-QuietPackageParallel -ModuleName 'Update-Packages' { [pscustomobject]@{ Id = 'Alpha'; Versions = [string[]]@('1.0.0'); Error = $null } }
        $byId = Invoke-Private 'Get-QuietNuGetVersions' @{ Ids = @('Alpha', 'Beta') }
        $byId['Alpha'].Versions | Should -BeExactly @('1.0.0')
        $byId['Beta'].Id | Should -BeExactly 'Beta'
        $null -eq $byId['Beta'].Versions | Should -BeTrue
        $byId['Beta'].Error | Should -BeExactly 'NoResult: the version lookup returned nothing'
    }

    It 'skips the parallel run when nothing is missing' {
        Invoke-Private 'Add-QuietPackageTfmsParallel' @{ Pairs = @([pscustomobject]@{ Id = 'A'; Version = '1' }); Cache = @{ 'a/1' = 'x' } }
        Invoke-Private 'Add-QuietPackageTfmsParallel' @{ Cache = @{} }
        $parallel.Count | Should -Be 0
    }

    It 'reads published versions with three attempts' {
        Add-NuGetVersions 'Some.Package' @('1.0.0', '1.1.0')
        $result = Invoke-Private 'Read-QuietNuGetVersions' @{ Id = 'Some.Package' }
        $result.Id | Should -BeExactly 'Some.Package'
        $result.Versions | Should -BeExactly @('1.0.0', '1.1.0')
        $result.Versions.GetType() | Should -Be ([string[]])
        $result.Error | Should -BeNullOrEmpty
        @($requests.Uri) | Should -BeExactly @($flat + 'some.package/index.json')
        @($requests.Timeout) | Should -BeExactly @(15)

        Reset-NuGetWorld
        Add-NuGetVersions 'Late' @('3.0.0')
        $nuget.FailLeft[$flat + 'late/index.json'] = 2
        (Invoke-Private 'Read-QuietNuGetVersions' @{ Id = 'Late' }).Versions | Should -BeExactly @('3.0.0')
        @($sleeps) | Should -BeExactly @(300, 600)

        Reset-NuGetWorld
        $nuget.FailLeft[$flat + 'gone/index.json'] = 3
        $result = Invoke-Private 'Read-QuietNuGetVersions' @{ Id = 'Gone' }
        $result.Versions | Should -BeNullOrEmpty
        $result.Error | Should -BeExactly ('Unreachable ' + $flat + 'gone/index.json')
        $result.Id | Should -BeExactly 'Gone'
        $requests.Count | Should -Be 3
        @($sleeps) | Should -BeExactly @(300, 600)
    }

    It 'indexes published versions by id, ignoring case' {
        Add-NuGetVersions 'Alpha' @('1.0.0')
        Add-NuGetVersions 'Beta' @('2.0.0')
        $byId = Invoke-Private 'Get-QuietNuGetVersions' @{ Ids = @('Alpha', 'Beta'); ParallelMax = 2 }
        $byId['ALPHA'].Versions | Should -BeExactly @('1.0.0')
        $byId['beta'].Versions | Should -BeExactly @('2.0.0')
        $byId.Count | Should -Be 2
        $parallel[0].Command | Should -BeExactly 'Read-QuietNuGetVersions'
        $parallel[0].ThrottleLimit | Should -Be 2
        @($parallel[0].Inputs | ForEach-Object { $_.Id }) | Should -BeExactly @('Alpha', 'Beta')
    }
}

Describe 'Update-Packages parallel runner' {
    It 'calls the module function once per parameter set in parallel runspaces' {
        $results = @(Invoke-Private 'Invoke-QuietPackageParallel' @{ InputObject = @(@{ Moniker = 'net11.0' }, @{ Moniker = 'netstandard2.0' }, @{ Moniker = 'net472' }); Command = 'ConvertTo-QuietTfm'; ThrottleLimit = 2 })
        @($results | ForEach-Object { $_.Family } | Sort-Object) | Should -BeExactly @('netcore', 'netfx', 'netstandard')
    }

    It 'defines the copied function locally and calls it with one parameter set' {
        $definition = (& (Get-Module Update-Packages) { Get-Command ConvertTo-QuietTfm -CommandType Function }).ScriptBlock.ToString()
        $result = Invoke-Private 'Invoke-QuietPackageParallelItem' @{ Command = 'ConvertTo-QuietTfm'; Definition = $definition; Parameters = @{ Moniker = 'net472' } }
        $result.Family | Should -BeExactly 'netfx'
    }

    It 'does nothing for no input, even for an unknown command' {
        Invoke-Private 'Invoke-QuietPackageParallel' @{ Command = 'No-SuchFunction' } | Should -BeNullOrEmpty
        { Invoke-Private 'Invoke-QuietPackageParallel' @{ InputObject = @(@{ Id = 'x' }); Command = 'No-SuchFunction' } } | Should -Throw
    }

    It 'bounds the runspaces with the throttle limit' {
        Mock ForEach-Object -ModuleName 'Update-Packages' -ParameterFilter { $null -ne $Parallel } { $script:throttle = $ThrottleLimit; 'parallel' }
        Invoke-Private 'Invoke-QuietPackageParallel' @{ InputObject = @(@{ Moniker = 'net11.0' }); Command = 'ConvertTo-QuietTfm'; ThrottleLimit = 7 } | Should -BeExactly 'parallel'
        $throttle | Should -Be 7
        Invoke-Private 'Invoke-QuietPackageParallel' @{ InputObject = @(@{ Moniker = 'net11.0' }); Command = 'ConvertTo-QuietTfm' } | Should -BeExactly 'parallel'
        $throttle | Should -Be 4
    }
}

Describe 'Update-Packages MSBuild inventory' {
    BeforeEach {
        Reset-NuGetWorld
        Register-NuGetDoubles
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:propsPath = [IO.Path]::Combine($root, 'Directory.Packages.props')
        $script:project = [IO.Path]::Combine($root, 'src', 'One', 'One.csproj')
        $script:items = {
            param([string]$Tfm, [object[]]$Versions, [object[]]$References)
            $document = @{ Properties = @{ TargetFramework = $Tfm }; Items = @{} }
            if ($null -ne $Versions) { $document.Items['PackageVersion'] = $Versions }
            if ($null -ne $References) { $document.Items['PackageReference'] = $References }
            "MSBuild version 18`n" + (ConvertTo-Json -InputObject $document -Depth 6) + "`ndone"
        }
    }

    It 'evaluates each framework and keeps only the pins of the props file' {
        $other = [IO.Path]::Combine($root, 'other.props')
        $tool = New-FakeTool -Name 'dotnet' -Responses @(
            @{ Match = 'TargetFrameworks\z'; Exit = 0; Text = '{"Properties":{"TargetFramework":"","TargetFrameworks":" net11.0; ;net12.0;"}}' }
            @{ Match = 'TargetFramework=net11\.0\z'; Exit = 0; Text = (& $items 'net11.0' @(
                @{ Identity = 'Alpha'; Version = '1.0.0'; DefiningProjectFullPath = [IO.Path]::Combine($root, 'src', '..', 'Directory.Packages.props') }
                @{ Identity = 'Beta'; Version = '2.0.0'; DefiningProjectFullPath = $propsPath }
                @{ Identity = 'Elsewhere'; Version = '9.0.0'; DefiningProjectFullPath = $other }
            ) @(@{ Identity = 'ALPHA' }, @{ Identity = 'Unpinned' })) }
            @{ Match = 'TargetFramework=net12\.0\z'; Exit = 0; Text = (& $items 'net12.0' @(@{ Identity = 'Alpha'; Version = '1.1.0'; DefiningProjectFullPath = $propsPath }) $null) }
        )
        $pins = @(Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath })
        @($pins | ForEach-Object { $_.Kind + '|' + $_.Project + '|' + $_.Tfm + '|' + $_.Id + '|' + $_.Version + '|' + $_.Referenced }) | Should -BeExactly @(
            "Pin|$project|net11.0|Alpha|1.0.0|True"
            "Pin|$project|net11.0|Beta|2.0.0|False"
            "Pin|$project|net12.0|Alpha|1.1.0|False"
        )
        Get-FakeCalls $tool | Should -BeExactly @(
            "msbuild $project -nologo -getProperty:TargetFramework -getProperty:TargetFrameworks"
            "msbuild $project -nologo -getItem:PackageVersion -getItem:PackageReference -getProperty:TargetFramework -p:TargetFramework=net11.0"
            "msbuild $project -nologo -getItem:PackageVersion -getItem:PackageReference -getProperty:TargetFramework -p:TargetFramework=net12.0"
        )
    }

    It 'falls back to TargetFramework and tolerates missing item lists' {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(
            @{ Match = 'TargetFrameworks\z'; Exit = 0; Text = '{"Properties":{"TargetFramework":"net11.0","TargetFrameworks":""}}' }
            @{ Match = 'TargetFramework=net11\.0\z'; Exit = 0; Text = (& $items 'net11.0' $null $null) }
        )
        Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath } | Should -BeNullOrEmpty
        (Get-FakeCalls $tool).Count | Should -Be 2
    }

    It 'compares the defining props path ordinally on a Unix host' {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(
            @{ Match = 'TargetFrameworks\z'; Exit = 0; Text = '{"Properties":{"TargetFramework":"net11.0"}}' }
            @{ Match = 'TargetFramework=net11\.0\z'; Exit = 0; Text = (& $items 'net11.0' @(@{ Identity = 'Alpha'; Version = '1.0.0'; DefiningProjectFullPath = $propsPath.ToUpperInvariant() }) @()) }
        )
        $pins = Invoke-QuietTestAsPlatform -Module $packagesModule -Platform Linux -ScriptBlock {
            @(Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath })
        }
        @($pins).Count | Should -Be 0
    }

    It 'compares the defining props path with the platform file-system case rule' {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(
            @{ Match = 'TargetFrameworks\z'; Exit = 0; Text = '{"Properties":{"TargetFramework":"net11.0"}}' }
            @{ Match = 'TargetFramework=net11\.0\z'; Exit = 0; Text = (& $items 'net11.0' @(@{ Identity = 'Alpha'; Version = '1.0.0'; DefiningProjectFullPath = $propsPath.ToUpperInvariant() }) @()) }
        )
        $pins = @(Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath })
        $pins.Count | Should -Be $(if ($IsWindows) { 1 } else { 0 })
    }

    It 'ignores the case of the defining props path on a Windows host' {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(
            @{ Match = 'TargetFrameworks\z'; Exit = 0; Text = '{"Properties":{"TargetFramework":"net11.0"}}' }
            @{ Match = 'TargetFramework=net11\.0\z'; Exit = 0; Text = (& $items 'net11.0' @(@{ Identity = 'Alpha'; Version = '1.0.0'; DefiningProjectFullPath = $propsPath.ToUpperInvariant() }) @()) }
        )
        $pins = Invoke-QuietTestAsPlatform -Module $packagesModule -Platform Windows -ScriptBlock {
            @(Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath })
        }
        @($pins.Id) | Should -BeExactly @('Alpha')
    }

    It 'reports <Name> as one error record' -ForEach @(
        @{ Name = 'a failing evaluation'; Exit = 1; Text = "Build started`nsrc/One.csproj : error MSB4025: bad project  `nmore"; Message = 'MSBuild exit 1: src/One.csproj : error MSB4025: bad project' }
        @{ Name = 'the first of several error lines'; Exit = 1; Text = "a.csproj : error X1: one`nb.csproj : error X2: two"; Message = 'MSBuild exit 1: a.csproj : error X1: one' }
        @{ Name = 'a failure without error line'; Exit = 2; Text = "  something went wrong  `n"; Message = 'MSBuild exit 2: something went wrong' }
        @{ Name = 'a success without JSON'; Exit = 0; Text = 'no json here'; Message = 'MSBuild exit 0: no json here' }
        @{ Name = 'reversed braces'; Exit = 0; Text = '} broken {'; Message = 'MSBuild exit 0: } broken {' }
        @{ Name = 'a project without framework'; Exit = 0; Text = '{"Properties":{"TargetFramework":"","TargetFrameworks":" ; "}}'; Message = 'NoTargetFramework' }
    ) {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(@{ Match = 'TargetFrameworks\z'; Exit = $Exit; Text = $Text })
        $pins = @(Invoke-Private 'Read-QuietProjectPins' @{ DotNet = $tool.Path; Project = $project; PropsPath = $propsPath })
        $pins.Count | Should -Be 1
        $pins[0].Kind | Should -BeExactly 'Error'
        $pins[0].Project | Should -BeExactly $project
        $pins[0].Message | Should -BeExactly $Message
    }

    It 'evaluates every project through the parallel runner' {
        $tool = New-FakeTool -Name 'dotnet' -Responses @(@{ Match = 'TargetFrameworks\z'; Exit = 1; Text = 'error x' })
        $second = [IO.Path]::Combine($root, 'Two.csproj')
        $records = @(Invoke-Private 'Get-QuietPackageInventory' @{ DotNet = $tool.Path; Projects = @($project, $second); PropsPath = $propsPath; ParallelMax = 5 })
        @($records.Project) | Should -BeExactly @($project, $second)
        $parallel[0].Command | Should -BeExactly 'Read-QuietProjectPins'
        $parallel[0].ThrottleLimit | Should -Be 5
        @($parallel[0].Inputs | ForEach-Object { $_.DotNet + '|' + $_.Project + '|' + $_.PropsPath }) | Should -BeExactly @("$($tool.Path)|$project|$propsPath", "$($tool.Path)|$second|$propsPath")
        Invoke-Private 'Get-QuietPackageInventory' @{ DotNet = $tool.Path; Projects = @($project); PropsPath = $propsPath } | Out-Null
        $parallel[1].ThrottleLimit | Should -Be 4
    }
}

Describe 'Update-Packages tool discovery' {
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        $script:executable = if ($IsWindows) { 'dotnet.exe' } else { 'dotnet' }
        $script:otherExecutable = if ($IsWindows) { 'dotnet' } else { 'dotnet.exe' }
        $script:pathDotNet = @()
        Mock Get-Command -ModuleName 'Update-Packages' -ParameterFilter { $Name -eq 'dotnet' } { $script:dotnetLookup = $CommandType; $script:pathDotNet }
    }

    It 'prefers the first existing repository SDK of global.json' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text '{"sdk":{"version":"11.0.100","paths":["$host","",".missing",".wrong",".dotnet"]}}'
        foreach ($directory in '$host', '', '.dotnet') { $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $directory, $executable)) -Text 'x' }
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.wrong', $otherExecutable)) -Text 'x'
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($root, '.missing', $executable))
        $script:pathDotNet = @([pscustomobject]@{ Source = 'from-path' })
        Invoke-Private 'Resolve-QuietDotNet' @{ WorkspaceRoot = $root } | Should -BeExactly ([IO.Path]::Combine($root, '.dotnet', $executable))
    }

    It 'falls back to the first dotnet on PATH when global.json has <Case>' -ForEach @(
        @{ Case = 'no file'; Json = $null }
        @{ Case = 'no sdk'; Json = '{"tools":{}}' }
        @{ Case = 'no paths'; Json = '{"sdk":{"version":"11.0.100"}}' }
        @{ Case = 'no existing path'; Json = '{"sdk":{"paths":[".none"]}}' }
    ) {
        if ($Json) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text $Json }
        $script:pathDotNet = @([pscustomobject]@{ Source = 'first' }, [pscustomobject]@{ Source = 'second' })
        Invoke-Private 'Resolve-QuietDotNet' @{ WorkspaceRoot = $root } | Should -BeExactly 'first'
        $dotnetLookup | Should -Be 'Application'
    }

    It 'looks for the Unix SDK executable on a Unix host' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text '{"sdk":{"paths":[".dotnet"]}}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.dotnet', 'dotnet')) -Text 'x'
        $resolved = Invoke-QuietTestAsPlatform -Module $packagesModule -Platform Linux -ScriptBlock { Invoke-Private 'Resolve-QuietDotNet' @{ WorkspaceRoot = $root } }
        $resolved | Should -BeExactly ([IO.Path]::Combine($root, '.dotnet', 'dotnet'))
    }

    It 'looks for the Windows SDK executable on a Windows host' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text '{"sdk":{"paths":[".dotnet"]}}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.dotnet', 'dotnet.exe')) -Text 'x'
        $resolved = Invoke-QuietTestAsPlatform -Module $packagesModule -Platform Windows -ScriptBlock { Invoke-Private 'Resolve-QuietDotNet' @{ WorkspaceRoot = $root } }
        $resolved | Should -BeExactly ([IO.Path]::Combine($root, '.dotnet', 'dotnet.exe'))
    }

    It 'fails without any dotnet' {
        { Invoke-Private 'Resolve-QuietDotNet' @{ WorkspaceRoot = $root } } | Should -Throw -ExpectedMessage 'DotNetNotFound: no repository-local SDK from global.json sdk.paths and no dotnet on PATH.'
    }

    Context 'project files' {
        BeforeEach {
            foreach ($relative in 'src/B/B.csproj', 'src/A/A.csproj', 'tools/binary/K.csproj', 'bin/X.csproj', 'src/obj/Y.csproj', 'artifacts/Z.csproj', '.dotnet/D.csproj', '.git/G.csproj', '.claude_tmp/C.csproj', '.tmp/T.csproj', 'src/A/readme.md') {
                $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $relative)) -Text 'x'
            }
            $script:scanned = @('src/A/A.csproj', 'src/B/B.csproj', 'tools/binary/K.csproj' | ForEach-Object { [IO.Path]::GetFullPath([IO.Path]::Combine($root, $_)) })
            $script:git = $null
            Mock Get-Command -ModuleName 'Update-Packages' -ParameterFilter { $Name -eq 'git' } { $script:gitLookup = $CommandType; if ($script:git) { @([pscustomobject]@{ Source = $script:git.Path }, [pscustomobject]@{ Source = 'second-git' }) } }
        }

        It 'lists the tracked projects that exist' {
            $script:git = New-FakeTool -Name 'git' -Responses @(@{ Match = 'ls-files'; Exit = 0; Text = "src/B/B.csproj`nsrc/A/A.csproj`ngone/G.csproj" })
            Invoke-Private 'Get-QuietCsprojFiles' @{ WorkspaceRoot = $root } | Should -BeExactly @(
                [IO.Path]::GetFullPath([IO.Path]::Combine($root, 'src/A/A.csproj')), [IO.Path]::GetFullPath([IO.Path]::Combine($root, 'src/B/B.csproj'))
            )
            Get-FakeCalls $git | Should -BeExactly @("-C $root ls-files *.csproj")
            $gitLookup | Should -Be 'Application'
        }

        It 'scans the tree when git <Case>' -ForEach @(
            @{ Case = 'is missing'; Exit = $null; Text = '' }
            @{ Case = 'fails'; Exit = 128; Text = 'src/A/A.csproj' }
            @{ Case = 'tracks nothing'; Exit = 0; Text = '' }
        ) {
            if ($null -ne $Exit) { $script:git = New-FakeTool -Name 'git' -Responses @(@{ Match = 'ls-files'; Exit = $Exit; Text = $Text }) }
            Invoke-Private 'Get-QuietCsprojFiles' @{ WorkspaceRoot = $root } | Should -BeExactly $scanned
        }

        It 'never lists the content of an ignored directory, whatever the case of its name' {
            # A scratch tree such as .claude_tmp can hold thousands of files: the walk must not enter it at all.
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'src', 'OBJ', 'O.csproj')) -Text 'x'
            $script:entered = [Collections.Generic.List[string]]::new()
            # Records each listing of an ignored directory, then lists for real. Force lists the dot directories, which
            # Linux hides, so the walk meets every ignored name on every host, as on Windows.
            Mock Get-ChildItem -ModuleName 'Update-Packages' {
                foreach ($path in @($LiteralPath)) { if ([IO.Path]::GetFileName($path) -in @('.claude_tmp', '.tmp', '.dotnet', '.git', 'artifacts', 'bin', 'obj')) { $script:entered.Add($path) } }
                Microsoft.PowerShell.Management\Get-ChildItem @PesterBoundParameters -Force
            }
            Invoke-Private 'Get-QuietCsprojFiles' @{ WorkspaceRoot = $root } | Should -BeExactly $scanned
            $entered | Should -BeNullOrEmpty
        }

        It 'scans a checkout that itself lies under directories named like the ignored ones' {
            # A CI run keeps its temporary checkouts under <workspace>/artifacts.
            $nested = [IO.Path]::Combine($root, 'artifacts', 'obj', '.git', 'checkout')
            foreach ($relative in 'src/A/A.csproj', 'bin/X.csproj', 'src/obj/Y.csproj', 'artifacts/Z.csproj', '.dotnet/D.csproj', '.git/G.csproj', '.claude_tmp/C.csproj') {
                $null = New-QuietTestFile -Path ([IO.Path]::Combine($nested, $relative)) -Text 'x'
            }
            Invoke-Private 'Get-QuietCsprojFiles' @{ WorkspaceRoot = $nested } | Should -BeExactly @([IO.Path]::GetFullPath([IO.Path]::Combine($nested, 'src/A/A.csproj')))
        }
    }
}

Describe 'Update-Packages console row' {
    BeforeEach {
        $script:writes = [Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName 'Update-Packages' {
            $text = [string]$Object
            if ($PesterBoundParameters.ContainsKey('ForegroundColor')) { $text = '[' + $ForegroundColor + ']' + $text + '[/]' }
            $script:writes.Add($text + $(if ($NoNewline) { '' } else { '<EOL>' }))
        }
    }

    It 'aligns version, status, note and name with default widths' {
        Invoke-Private 'Write-QuietPackageRow' @{ Version = '1.0'; Status = 'ok'; Name = 'N' }
        @($writes) | Should -BeExactly @(('  1.0' + (' ' * 11) + '  '), '[Gray]ok[/]', ('[DarkGray]' + (' ' * 22) + '[/]'), 'N<EOL>')
    }

    It 'never pads a status wider than its column' {
        Invoke-Private 'Write-QuietPackageRow' @{ Version = '2.0.0'; Status = 'abcdefghij'; StatusColor = 'Red'; Note = 'n'; Name = 'P'; VersionWidth = 3; StatusWidth = 4 }
        @($writes) | Should -BeExactly @('  2.0.0  ', '[Red]abcdefghij[/]', '[DarkGray] n  [/]', 'P<EOL>')
    }
}

Describe 'Invoke-QuietScriptUpdatePackages' {
    BeforeAll {
        $script:defaultProps = @'
<Project>
  <ItemGroup>
    <PackageVersion Include="Alpha" Version="1.0.0" />
    <PackageVersion Include="Beta" Version="2.0.0" Condition="'$(TargetFramework)' == 'net11.0'" />
    <PackageVersion Include="Beta" Version="3.0.0" Condition="'$(TargetFramework)' == 'net12.0'" />
  </ItemGroup>
</Project>
'@.Replace("`r`n", "`n")
        $script:updatedProps = $defaultProps.Replace('"Alpha" Version="1.0.0"', '"Alpha" Version="1.1.0"').Replace('"Beta" Version="3.0.0"', '"Beta" Version="3.1.0"')

        function New-Pin([string]$Project, [string]$Tfm, [string]$Id, [string]$Version, [bool]$Referenced = $true) {
            [pscustomobject]@{ Kind = 'Pin'; Project = $Project; Tfm = $Tfm; Id = $Id; Version = $Version; Referenced = $Referenced }
        }

        function New-UpdateWorld {
            param([string]$Props = $defaultProps, [switch]$Bom, [string]$PropsRelative = 'Directory.Packages.props', [object[]]$Restore = @(@{ Match = '\Arestore '; Exit = 0; Text = 'Restored.' }))
            $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
            $propsPath = [IO.Path]::Combine($root, $PropsRelative)
            $null = New-QuietTestFile -Path $propsPath -Text $Props
            if ($Bom) { [IO.File]::WriteAllText($propsPath, $Props, [Text.UTF8Encoding]::new($true)) }
            $one = [IO.Path]::Combine($root, 'src', 'One', 'One.csproj')
            $two = [IO.Path]::Combine($root, 'src', 'Two', 'Two.csproj')
            $script:world = [pscustomobject]@{
                Root = $root; Props = $propsPath; One = $one; Two = $two
                DotNet = New-FakeTool -Name 'dotnet' -Responses $Restore
                Projects = @($one, $two)
                Pins = @(
                    New-Pin $one 'net11.0' 'Alpha' '1.0.0'; New-Pin $one 'net11.0' 'Beta' '2.0.0'
                    New-Pin $one 'net12.0' 'Alpha' '1.0.0'; New-Pin $one 'net12.0' 'Beta' '3.0.0'
                    New-Pin $two 'net12.0' 'Alpha' '1.0.0' $false; New-Pin $two 'net12.0' 'Beta' '3.0.0'
                )
                Answer = ''
            }
            Add-NuGetVersions 'Alpha' @('1.0.0', '1.1.0', '2.0.0-preview.1')
            $null = Add-NuGetCatalog -Id 'Alpha' -Version '1.1.0' -Entries @('lib/netstandard2.0/Alpha.dll')
            $null = Add-NuGetCatalog -Id 'Alpha' -Version '2.0.0-preview.1' -Entries @('lib/netstandard2.0/Alpha.dll')
            Add-NuGetVersions 'Beta' @('2.0.0', '3.0.0', '3.1.0')
            $null = Add-NuGetCatalog -Id 'Beta' -Version '3.1.0' -Entries @('lib/net12.0/Beta.dll')
            $null = Add-NuGetCatalog -Id 'Beta' -Version '3.0.0' -Entries @('lib/net12.0/Beta.dll')
        }

        function Invoke-Update {
            param([hashtable]$Parameters = @{})
            $arguments = @{ WorkspaceRoot = $world.Root; PropsPath = $world.Props; Confirm = $false }
            foreach ($key in $Parameters.Keys) { if ($null -eq $Parameters[$key]) { $arguments.Remove($key) } else { $arguments[$key] = $Parameters[$key] } }
            Invoke-QuietScriptUpdatePackages @arguments
        }

        function Get-HostLines { @($script:console.Lines) }

        $script:defaultTable = @(
            ''
            '[Cyan]  Version  Status' + (' ' * 14) + 'Package [tfm][/]'
            '[DarkGray]  ' + ('─' * 7) + '  ' + ('─' * 18) + '  ' + ('─' * 15) + '[/]'
            '  1.0.0    [Yellow]↑ 1.1.0[/][DarkGray]' + (' ' * 13) + '[/]Alpha [net11.0]'
            '  1.0.0    [Yellow]↑ 1.1.0[/][DarkGray]' + (' ' * 13) + '[/]Alpha [net12.0]'
            '  2.0.0    [Green]✓[/][DarkGray] (3.1.0: net12.0)  [/]Beta [net11.0]'
            '  3.0.0    [Yellow]↑ 3.1.0[/][DarkGray]' + (' ' * 13) + '[/]Beta [net12.0]'
            ''
        )
    }

    BeforeEach {
        Reset-NuGetWorld
        Register-NuGetDoubles
        $script:savedSummary = $env:GITHUB_STEP_SUMMARY
        $env:GITHUB_STEP_SUMMARY = $null
        $script:console = @{ Lines = [Collections.Generic.List[string]]::new(); Pending = '' }
        $script:warnings = [Collections.Generic.List[string]]::new()
        $script:prompts = [Collections.Generic.List[string]]::new()
        $script:inventoryCalls = [Collections.Generic.List[object]]::new()
        $script:projectRoots = [Collections.Generic.List[string]]::new()
        New-UpdateWorld
        Mock Write-Host -ModuleName 'Update-Packages' {
            $text = [string]$Object
            if ($PesterBoundParameters.ContainsKey('ForegroundColor')) { $text = '[' + $ForegroundColor + ']' + $text + '[/]' }
            $script:console.Pending += $text
            if (-not $NoNewline) { $script:console.Lines.Add($script:console.Pending); $script:console.Pending = '' }
        }
        Mock Write-Warning -ModuleName 'Update-Packages' { $script:warnings.Add($Message) }
        Mock Read-Host -ModuleName 'Update-Packages' { $script:prompts.Add([string]$Prompt); $script:world.Answer }
        Mock Resolve-QuietDotNet -ModuleName 'Update-Packages' { $script:dotnetRoot = $WorkspaceRoot; $script:world.DotNet.Path }
        Mock Get-QuietCsprojFiles -ModuleName 'Update-Packages' { $script:projectRoots.Add($WorkspaceRoot); $script:preference = & $script:packagesModule { $ErrorActionPreference }; $script:world.Projects }
        Mock Get-QuietPackageInventory -ModuleName 'Update-Packages' {
            $script:inventoryCalls.Add([pscustomobject]@{ DotNet = $DotNet; Projects = @($Projects); PropsPath = $PropsPath; ParallelMax = $ParallelMax })
            $script:world.Pins
        }
    }

    AfterEach {
        if ($null -eq $savedSummary) { Remove-Item Env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue } else { $env:GITHUB_STEP_SUMMARY = $savedSummary }
    }

    Context 'preconditions' {
        It 'resolves a relative props path against the current location' {
            Push-Location $world.Root
            try { { Invoke-Update @{ PropsPath = 'missing.props' } } | Should -Throw -ExpectedMessage ('PackagePropsNotFound: ' + [IO.Path]::Combine($world.Root, 'missing.props')) }
            finally { Pop-Location }
        }

        It 'resolves a relative workspace root and its default props file' {
            Push-Location ([IO.Path]::GetDirectoryName($world.Root))
            try { Invoke-Update @{ WorkspaceRoot = [IO.Path]::GetFileName($world.Root); PropsPath = $null; WhatIf = $true } }
            finally { Pop-Location }
            @($projectRoots) | Should -BeExactly @($world.Root)
            $dotnetRoot | Should -BeExactly $world.Root
            $inventoryCalls[0].PropsPath | Should -BeExactly $world.Props
        }

        It 'defaults the workspace root to the library checkout' {
            $world.Projects = @()
            { Invoke-Update @{ WorkspaceRoot = $null } } | Should -Throw -ExpectedMessage ('NoProjectFound: ' + $checkout)
        }

        It 'stops before any evaluation without PackageVersion elements' {
            [IO.File]::WriteAllText($world.Props, "<Project>`n  <!-- <PackageVersion Include=`"A`" Version=`"1.0`" /> -->`n</Project>`n")
            Invoke-Update | Should -BeNullOrEmpty
            Get-HostLines | Should -BeExactly @('No PackageVersion element in ' + $world.Props + '.')
            Should -Invoke Resolve-QuietDotNet -ModuleName 'Update-Packages' -Times 0 -Exactly
        }

        It 'requires at least one project' {
            $world.Projects = @()
            { Invoke-Update } | Should -Throw -ExpectedMessage ('NoProjectFound: ' + $world.Root)
            Should -Invoke Get-QuietPackageInventory -ModuleName 'Update-Packages' -Times 0 -Exactly
        }
    }

    Context 'analysis' {
        It 'previews every compatible update without prompting or writing' {
            $before = [IO.File]::ReadAllBytes($world.Props)
            Invoke-Update @{ WhatIf = $true; ParallelMax = 3 } | Should -BeNullOrEmpty
            Get-HostLines | Should -BeExactly (@(
                '[DarkGray]Evaluating 2 project(s) per target framework with ' + $world.DotNet.Path + '...[/]'
                '[DarkGray]Checking 2 package id(s) on nuget.org...[/]'
            ) + $defaultTable + @(
                '[Cyan]  What if: Alpha [net11.0, net12.0]  1.0.0 -> 1.1.0[/]'
                '[Cyan]  What if: Beta [net12.0]            3.0.0 -> 3.1.0[/]'
            ))
            [IO.File]::ReadAllBytes($world.Props) | Should -BeExactly $before
            $prompts.Count | Should -Be 0
            Get-FakeCalls $world.DotNet | Should -BeNullOrEmpty
            $inventoryCalls.Count | Should -Be 1
            $inventoryCalls[0].DotNet | Should -BeExactly $world.DotNet.Path
            $inventoryCalls[0].Projects | Should -BeExactly $world.Projects
            $inventoryCalls[0].PropsPath | Should -BeExactly $world.Props
            $inventoryCalls[0].ParallelMax | Should -Be 3
            @($parallel.ThrottleLimit) | Should -BeExactly @(3, 3)
            @($parallel[0].Inputs.Id) | Should -BeExactly @('Alpha', 'Beta')
            @($parallel[1].Inputs | ForEach-Object { $_.Id + '/' + $_.Version }) | Should -BeExactly @('Alpha/1.1.0', 'Beta/3.1.0')
            @($requests.Uri | Where-Object { $_ -like ($registration + '*') }) | Should -BeExactly @(
                ($registration + 'alpha/1.1.0.json'), ($registration + 'beta/3.1.0.json'), ($registration + 'beta/3.0.0.json')
            )
        }

        It 'considers pre-releases on request' {
            Invoke-Update @{ WhatIf = $true; IncludePrerelease = $true }
            Get-HostLines | Should -Contain '[Cyan]  What if: Alpha [net11.0, net12.0]  1.0.0 -> 2.0.0-preview.1[/]'
            Get-HostLines | Should -Contain '  1.0.0    [Yellow]↑ 2.0.0-preview.1[/][DarkGray]   [/]Alpha [net11.0]'
        }

        It 'considers pre-releases for a pin that already is one' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Gamma" Version="1.0.0-rc.1" /><PackageVersion Include="Delta" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0' 'Gamma' '1.0.0-rc.1'; New-Pin $world.One 'net11.0' 'Delta' '1.0.0')
            Add-NuGetVersions 'Gamma' @('0.9.0', '1.0.0-rc.1', '1.0.0-rc.2')
            $null = Add-NuGetCatalog -Id 'Gamma' -Version '1.0.0-rc.2' -Entries @('lib/net11.0/G.dll')
            Add-NuGetVersions 'Delta' @('1.0.0', '1.1.0-beta')
            Invoke-Update @{ WhatIf = $true }
            Get-HostLines | Should -Contain '[Cyan]  What if: Gamma [net11.0]  1.0.0-rc.1 -> 1.0.0-rc.2[/]'
            Get-HostLines | Should -Contain ('  1.0.0       [Green]✓[/][DarkGray]' + (' ' * 13) + '[/]Delta [net11.0]')
        }

        It 'walks candidates from the highest version and proposes the lowest compatible across frameworks' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Shared" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0' 'Shared' '1.0.0'; New-Pin $world.One 'net12.0' 'Shared' '1.0.0')
            Add-NuGetVersions 'Shared' @('1.2.0', '1.10.0', '1.0.0', '1.3.0')
            $null = Add-NuGetCatalog -Id 'Shared' -Version '1.10.0' -Entries @('lib/net12.0/S.dll')
            $null = Add-NuGetCatalog -Id 'Shared' -Version '1.3.0' -Entries @('lib/net11.0/S.dll')
            Invoke-Update @{ WhatIf = $true }
            Get-HostLines | Should -Contain '  1.0.0    [Yellow]↑ 1.3.0[/][DarkGray] (1.10.0: net12.0)  [/]Shared [net11.0]'
            Get-HostLines | Should -Contain ('  1.0.0    [Yellow]↑ 1.10.0[/][DarkGray]' + (' ' * 19) + '[/]Shared [net12.0]')
            Get-HostLines | Should -Contain '[Cyan]  What if: Shared [net11.0, net12.0]  1.0.0 -> 1.3.0[/]'
        }

        It 'proposes the lowest compatible version when the first framework accepts the highest' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Shared" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0-windows' 'Shared' '1.0.0'; New-Pin $world.One 'net12.0' 'Shared' '1.0.0')
            Add-NuGetVersions 'Shared' @('1.0.0', '1.3.0', '1.10.0')
            $null = Add-NuGetCatalog -Id 'Shared' -Version '1.10.0' -Entries @('lib/net11.0-windows/S.dll')
            $null = Add-NuGetCatalog -Id 'Shared' -Version '1.3.0' -Entries @('lib/net11.0/S.dll')
            Invoke-Update @{ WhatIf = $true }
            Get-HostLines | Should -Contain '[Cyan]  What if: Shared [net11.0-windows, net12.0]  1.0.0 -> 1.3.0[/]'
        }

        It 'reports rows it cannot check and proposes nothing for them' {
            $props = @'
<Project>
  <PackageVersion Include="Twin" Version="1.0.0" Condition="'$(A)' == '1'" />
  <PackageVersion Include="Twin" Version="1.0.0" Condition="'$(A)' == '2'" />
  <PackageVersion Include="Lonely" Version="1.0.0" />
  <PackageVersion Include="Prop" Version="$(PropVersion)" />
  <PackageVersion Include="Orphan" Version="1.0.0" />
  <PackageVersion Include="Down" Version="1.0.0" />
  <PackageVersion Include="Broken" Version="1.0.0" />
</Project>
'@
            New-UpdateWorld -Props $props
            $three = [IO.Path]::Combine($world.Root, 'src', 'Three', 'Three.csproj')
            $world.Pins = @(
                New-Pin $world.One 'net11.0' 'Twin' '1.0.0'
                New-Pin $world.One 'net11.0' 'Prop' '2.0.0'
                New-Pin $world.One 'net11.0' 'Orphan' '1.0.0' $false; New-Pin $world.Two 'net12.0' 'Orphan' '1.0.0' $false
                New-Pin $world.One 'net11.0' 'Down' '1.0.0'; New-Pin $world.One 'net12.0' 'Down' '1.0.0'
                New-Pin $world.One 'net11.0' 'Broken' '1.0.0'
                [pscustomobject]@{ Kind = 'Error'; Project = $three; Message = 'boom' }
            )
            Add-NuGetVersions 'Twin' @('1.0.0', '2.0.0')
            Add-NuGetVersions 'Lonely' @('1.0.0', '2.0.0')
            Add-NuGetVersions 'Prop' @('2.0.0', '3.0.0')
            Add-NuGetVersions 'Orphan' @('1.0.0')
            $nuget.FailLeft[$flat + 'down/index.json'] = 3
            Add-NuGetVersions 'Broken' @('1.0.0', '1.1.0')
            $leaf = Add-NuGetCatalog -Id 'Broken' -Version '1.1.0' -Entries @('lib/net11.0/B.dll')
            $nuget.FailLeft[$leaf] = 3
            $before = [IO.File]::ReadAllBytes($world.Props)
            { Invoke-Update @{ WhatIf = $true } } | Should -Throw -ExpectedMessage 'PackageCheckIncomplete: Incomplete check: 7 row(s) could not be checked and 1 project evaluation(s) failed; see the errors above. Nothing was written.'
            [IO.File]::ReadAllBytes($world.Props) | Should -BeExactly $before
            Get-HostLines | Select-Object -Skip 2 | Should -BeExactly @(
                ''
                '[Cyan]  Version' + (' ' * 9) + 'Status' + (' ' * 8) + 'Package [tfm][/]'
                '[DarkGray]  ' + ('─' * 14) + '  ' + ('─' * 12) + '  ' + ('─' * 31) + '[/]'
                '  1.0.0' + (' ' * 11) + '[Red]lookup error[/][DarkGray]  [/]Broken [net11.0]'
                '  1.0.0' + (' ' * 11) + '[Red]fetch error[/][DarkGray]   [/]Down [net11.0]'
                '  1.0.0' + (' ' * 11) + '[Red]fetch error[/][DarkGray]   [/]Down [net12.0]'
                '  1.0.0' + (' ' * 11) + '[Red]no tfm[/][DarkGray]        [/]Lonely [-]'
                '  1.0.0' + (' ' * 11) + '[Green]✓[/][DarkGray]' + (' ' * 13) + '[/]Orphan [net11.0] (unreferenced)'
                '  1.0.0' + (' ' * 11) + '[Green]✓[/][DarkGray]' + (' ' * 13) + '[/]Orphan [net12.0] (unreferenced)'
                '  $(PropVersion)  [Red]not literal[/][DarkGray]   [/]Prop [-]'
                '  1.0.0' + (' ' * 11) + '[Red]ambiguous[/][DarkGray]     [/]Twin [net11.0]'
                '  1.0.0' + (' ' * 11) + '[Red]ambiguous[/][DarkGray]     [/]Twin [net11.0]'
                ''
                '[Red]eval error ' + [IO.Path]::Combine('src', 'Three', 'Three.csproj') + ': boom[/]'
                '[Red]fetch error Down: Unreachable ' + $flat + 'down/index.json[/]'
            )
            @($parallel[1].Inputs | ForEach-Object { $_.Id + '/' + $_.Version }) | Should -BeExactly @('Twin/2.0.0', 'Lonely/2.0.0', 'Broken/1.1.0')
        }

        It 'fails as incomplete even when only an evaluation failed' {
            $world.Pins = @($world.Pins) + @([pscustomobject]@{ Kind = 'Error'; Project = $world.Two; Message = 'bad' })
            Add-NuGetVersions 'Alpha' @('1.0.0')
            Add-NuGetVersions 'Beta' @('3.0.0')
            { Invoke-Update @{ WhatIf = $true } } | Should -Throw -ExpectedMessage 'PackageCheckIncomplete: Incomplete check: 0 row(s) could not be checked and 1 project evaluation(s) failed; see the errors above. Nothing was written.'
            Get-HostLines | Should -Not -Contain '[Green]All packages are up to date for their target frameworks.[/]'
        }

        It 'checks only the frameworks whose projects reference the package' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Solo" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0' 'Solo' '1.0.0'; New-Pin $world.Two 'net12.0' 'Solo' '1.0.0' $false)
            Add-NuGetVersions 'Solo' @('1.0.0')
            Invoke-Update @{ WhatIf = $true }
            @(Get-HostLines | Where-Object { $_ -like '*Solo*' }) | Should -BeExactly @(('  1.0.0    [Green]✓[/][DarkGray]' + (' ' * 7) + '[/]Solo [net11.0]'))
        }

        It 'lets a row that could not be checked veto the update of its element' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Mixed" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0' 'Mixed' '1.0.0'; New-Pin $world.One 'net12.0' 'Mixed' '1.0.0')
            Add-NuGetVersions 'Mixed' @('1.0.0', '1.5.0', '2.0.0')
            $null = Add-NuGetCatalog -Id 'Mixed' -Version '2.0.0' -Entries @('lib/net12.0/M.dll')
            $leaf = Add-NuGetCatalog -Id 'Mixed' -Version '1.5.0' -Entries @('lib/net11.0/M.dll')
            $nuget.FailLeft[$leaf] = 3
            $before = [IO.File]::ReadAllBytes($world.Props)
            { Invoke-Update @{ Apply = $true } } | Should -Throw -ExpectedMessage 'PackageCheckIncomplete: Incomplete check: 1 row(s) could not be checked and 0 project evaluation(s) failed; see the errors above. Nothing was written.'
            $lines = Get-HostLines
            $lines | Should -Contain ('  1.0.0    [Red]lookup error[/][DarkGray]' + (' ' * 2) + '[/]Mixed [net11.0]')
            $lines | Should -Contain ('  1.0.0    [Yellow]↑ 2.0.0[/][DarkGray]' + (' ' * 7) + '[/]Mixed [net12.0]')
            $lines[-1] | Should -BeExactly ''
            [IO.File]::ReadAllBytes($world.Props) | Should -BeExactly $before
        }

        It 'proposes nothing when another framework of the element stays current' {
            New-UpdateWorld -Props '<Project><PackageVersion Include="Shared" Version="1.0.0" /></Project>'
            $world.Pins = @(New-Pin $world.One 'net11.0' 'Shared' '1.0.0'; New-Pin $world.One 'net12.0' 'Shared' '1.0.0')
            Add-NuGetVersions 'Shared' @('1.0.0', '2.0.0')
            $null = Add-NuGetCatalog -Id 'Shared' -Version '2.0.0' -Entries @('lib/net12.0/S.dll')
            Invoke-Update @{ WhatIf = $true }
            $lines = Get-HostLines
            $lines | Should -Contain ('  1.0.0    [Yellow]↑ 2.0.0[/][DarkGray]' + (' ' * 13) + '[/]Shared [net12.0]')
            $lines[-2..-1] | Should -BeExactly @('', '[Green]All packages are up to date for their target frameworks.[/]')
        }

        It 'names the write in its ShouldProcess preview and stops on errors' {
            $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
            $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
            try { Invoke-Update @{ WhatIf = $true } } finally { $null = Stop-Transcript }
            ([IO.File]::ReadAllText($path) -replace '\r?\n', '') | Should -Match ([regex]::Escape('"Update 2 package version(s)" on target "' + $world.Props + '"'))
            $preference | Should -BeExactly 'Stop'
        }

        It 'stays quiet about errors when every row was checked' {
            Add-NuGetVersions 'Alpha' @('1.0.0')
            Add-NuGetVersions 'Beta' @('3.0.0')
            Invoke-Update @{ WhatIf = $true }
            (Get-HostLines)[-1] | Should -BeExactly '[Green]All packages are up to date for their target frameworks.[/]'
            (Get-HostLines)[-2] | Should -BeExactly ''
        }
    }

    Context 'job summary' {
        It 'appends the Markdown table and proposals' {
            New-UpdateWorld -PropsRelative 'build/Directory.Packages.props'
            $null = Add-NuGetCatalog -Id 'Beta' -Version '3.1.0' -Entries @('lib/net12.0/Beta.dll', 'lib/we|rd/Beta.dll')
            $summary = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.md')) -Text "previous`n"
            $env:GITHUB_STEP_SUMMARY = $summary
            Invoke-Update @{ WhatIf = $true }
            [IO.File]::ReadAllText($summary) | Should -BeExactly ((@(
                'previous'
                '## NuGet package updates'
                ''
                '`build/Directory.Packages.props`, one row per package x target framework.'
                ''
                '| Package | TFM | Current | Status |'
                '| --- | --- | --- | --- |'
                '| Alpha | net11.0 | 1.0.0 | ↑ 1.1.0 |'
                '| Alpha | net12.0 | 1.0.0 | ↑ 1.1.0 |'
                '| Beta | net11.0 | 2.0.0 | ✓ (3.1.0: net12.0, we\|rd) |'
                '| Beta | net12.0 | 3.0.0 | ↑ 3.1.0 |'
                ''
                '**2 update(s) available:** `Alpha [net11.0, net12.0] 1.0.0 -> 1.1.0`, `Beta [net12.0] 3.0.0 -> 3.1.0`'
            ) -join "`n") + "`n")
            [IO.File]::ReadAllBytes($summary)[0] | Should -Be ([byte][char]'p')
        }

        It 'states that everything is current' {
            Add-NuGetVersions 'Alpha' @('1.0.0')
            Add-NuGetVersions 'Beta' @('3.0.0')
            $summary = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.md')
            $env:GITHUB_STEP_SUMMARY = $summary
            Invoke-Update @{ WhatIf = $true }
            ([IO.File]::ReadAllText($summary) -split "`n")[-3..-1] | Should -BeExactly @('', 'All packages are up to date.', '')
            [IO.File]::ReadAllBytes($summary)[0] | Should -Be ([byte][char]'#')
        }

        It 'states an incomplete check instead of up to date' {
            $world.Pins = @($world.Pins) + @([pscustomobject]@{ Kind = 'Error'; Project = $world.Two; Message = 'bad' })
            Add-NuGetVersions 'Alpha' @('1.0.0')
            Add-NuGetVersions 'Beta' @('3.0.0')
            $summary = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.md')
            $env:GITHUB_STEP_SUMMARY = $summary
            { Invoke-Update @{ WhatIf = $true } } | Should -Throw -ExpectedMessage 'PackageCheckIncomplete:*'
            $lines = [IO.File]::ReadAllText($summary) -split "`n"
            $lines[-3..-1] | Should -BeExactly @('', '**Incomplete check: 0 row(s) could not be checked and 1 project evaluation(s) failed.** Nothing was written.', '')
            $lines[-4] | Should -BeExactly '| Beta | net12.0 | 3.0.0 | ✓ |' -Because 'without proposals, one blank line separates the table from the incomplete check'
        }

        It 'keeps the proposals in their own paragraph before an incomplete check' {
            $world.Pins = @($world.Pins) + @([pscustomobject]@{ Kind = 'Error'; Project = $world.Two; Message = 'bad' })
            $summary = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.md')
            $env:GITHUB_STEP_SUMMARY = $summary
            { Invoke-Update @{ WhatIf = $true } } | Should -Throw -ExpectedMessage 'PackageCheckIncomplete:*'
            $lines = [IO.File]::ReadAllText($summary) -split "`n"
            $lines[-5] | Should -BeExactly ''
            $lines[-4].StartsWith('**2 update(s) available:** `') | Should -BeTrue
            $lines[-3..-1] | Should -BeExactly @('', '**Incomplete check: 0 row(s) could not be checked and 1 project evaluation(s) failed.** Nothing was written.', '')
        }
    }

    Context 'selection' {
        It 'lists the proposals and writes the answer <Answer>' -ForEach @(
            @{ Answer = ''; Alpha = $true; Beta = $true; First = 'Alpha'; ExpectedWarnings = @() }
            @{ Answer = ' ALL '; Alpha = $true; Beta = $true; First = 'Alpha'; ExpectedWarnings = @() }
            @{ Answer = '2'; Alpha = $false; Beta = $true; First = 'Beta'; ExpectedWarnings = @() }
            @{ Answer = ' 2, 2 x 9 0 1'; Alpha = $true; Beta = $true; First = 'Beta'; ExpectedWarnings = @("Ignored invalid selection: 'x'", "Ignored invalid selection: '9'", "Ignored invalid selection: '0'") }
        ) {
            $world.Answer = $Answer
            Invoke-Update @{ NoRestore = $true }
            $expected = $defaultProps
            if ($Alpha) { $expected = $expected.Replace('"Alpha" Version="1.0.0"', '"Alpha" Version="1.1.0"') }
            if ($Beta) { $expected = $expected.Replace('"Beta" Version="3.0.0"', '"Beta" Version="3.1.0"') }
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $expected
            $script:warnings.Count | Should -Be $ExpectedWarnings.Count
            if ($ExpectedWarnings.Count) { @($script:warnings) | Should -BeExactly $ExpectedWarnings }
            @($prompts) | Should -BeExactly @('  Selection')
            $lines = Get-HostLines
            $lines[10..16] | Should -BeExactly @(
                '[Cyan]Available updates:[/]'
                ''
                '  [ 1]  Alpha [net11.0, net12.0]  1.0.0 -> 1.1.0'
                '  [ 2]  Beta [net12.0]            3.0.0 -> 3.1.0'
                ''
                "  Enter package numbers (e.g.  1,3), 'all', or 'none' (default: all)"
                $(if ($First -eq 'Alpha') { '[Green]  Alpha [net11.0, net12.0]  1.0.0 -> 1.1.0[/]' } else { '[Green]  Beta [net12.0]            3.0.0 -> 3.1.0[/]' })
            )
            $lines[-3..-1] | Should -BeExactly @('', ('[Green]Updated ' + $world.Props + '.[/]'), '[Yellow]Restore check skipped (-NoRestore).[/]')
        }

        It 'writes nothing for the answer <Answer>' -ForEach @(@{ Answer = 'None'; ExpectedWarnings = @() }, @{ Answer = 'x'; ExpectedWarnings = @("Ignored invalid selection: 'x'") }) {
            $world.Answer = $Answer
            Invoke-Update | Should -BeNullOrEmpty
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $defaultProps
            (Get-HostLines)[-1] | Should -BeExactly 'No updates selected.'
            $script:warnings.Count | Should -Be $ExpectedWarnings.Count
            if ($ExpectedWarnings.Count) { @($script:warnings) | Should -BeExactly $ExpectedWarnings }
            Get-FakeCalls $world.DotNet | Should -BeNullOrEmpty
        }
    }

    Context 'write and restore' {
        It 'applies every proposal, keeps a byte order mark and checks restore per project' {
            New-UpdateWorld -Bom
            Invoke-Update @{ Apply = $true } | Should -BeNullOrEmpty
            $prompts.Count | Should -Be 0
            $bytes = [IO.File]::ReadAllBytes($world.Props)
            $bytes[0..2] | Should -BeExactly @([byte]0xEF, [byte]0xBB, [byte]0xBF)
            [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) | Should -BeExactly $updatedProps
            Get-FakeCalls $world.DotNet | Should -BeExactly @("restore $($world.One) -nologo", "restore $($world.Two) -nologo")
            (Get-HostLines)[-7..-1] | Should -BeExactly @(
                '[Green]  Alpha [net11.0, net12.0]  1.0.0 -> 1.1.0[/]'
                '[Green]  Beta [net12.0]            3.0.0 -> 3.1.0[/]'
                ''
                '[Green]Updated ' + $world.Props + '.[/]'
                '[DarkGray]Restoring ' + [IO.Path]::Combine('src', 'One', 'One.csproj') + '...[/]'
                '[DarkGray]Restoring ' + [IO.Path]::Combine('src', 'Two', 'Two.csproj') + '...[/]'
                '[Green]Restore check passed.[/]'
            )
        }

        It 'writes without a byte order mark when the file had none' {
            Invoke-Update @{ Apply = $true; NoRestore = $true }
            [IO.File]::ReadAllBytes($world.Props) | Should -BeExactly ([Text.UTF8Encoding]::new($false).GetBytes($updatedProps))
        }

        It 'restores the original file and names the NuGet codes when restore fails' {
            New-UpdateWorld -Bom -Restore @(
                @{ Match = 'Two\.csproj'; Exit = 1; Text = "Determining projects`nerror NU1202: Package Beta 3.1.0 is not compatible with net11.0`n  error NU1202: Package Beta 3.1.0 is not compatible with net11.0`nwarning NU1603: approx" }
                @{ Match = '\Arestore '; Exit = 0; Text = 'ok' }
            )
            $before = [IO.File]::ReadAllBytes($world.Props)
            { Invoke-Update @{ Apply = $true } } | Should -Throw -ExpectedMessage ('PackageRestoreFailed: ' + $world.Props + ' was restored to its previous content.')
            [IO.File]::ReadAllBytes($world.Props) | Should -BeExactly $before
            (Get-HostLines)[-1] | Should -BeExactly ('[Red]' + [IO.Path]::Combine('src', 'Two', 'Two.csproj') + ': NU1202: Package Beta 3.1.0 is not compatible with net11.0 | NU1603: approx[/]')
            (Get-FakeCalls $world.DotNet).Count | Should -Be 2
        }

        It 'reports the exit code of a restore failure without NuGet code' {
            New-UpdateWorld -Restore @(@{ Match = '\Arestore '; Exit = 3; Text = 'broken' })
            { Invoke-Update @{ Apply = $true } } | Should -Throw -ExpectedMessage 'PackageRestoreFailed:*'
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $defaultProps
            (Get-HostLines)[-2..-1] | Should -BeExactly @(
                '[Red]' + [IO.Path]::Combine('src', 'One', 'One.csproj') + ': dotnet restore exit 3[/]'
                '[Red]' + [IO.Path]::Combine('src', 'Two', 'Two.csproj') + ': dotnet restore exit 3[/]'
            )
        }

        It 'restores the original file when restore cannot run' {
            Mock Resolve-QuietDotNet -ModuleName 'Update-Packages' { [IO.Path]::Combine($TestDrive, 'absent', 'dotnet.ps1') }
            { Invoke-Update @{ Apply = $true } } | Should -Throw -ExpectedMessage ('PackageRestoreFailed: *' + ' | ' + $world.Props + ' was restored to its previous content.')
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $defaultProps
        }

        It 'skips restore when no project references an updated pin' {
            $world.Pins = @($world.Pins | ForEach-Object { New-Pin $_.Project $_.Tfm $_.Id $_.Version $false })
            Invoke-Update @{ Apply = $true }
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $updatedProps
            (Get-HostLines)[-1] | Should -BeExactly '[Yellow]No project references the updated packages; restore check skipped.[/]'
            Get-FakeCalls $world.DotNet | Should -BeNullOrEmpty
        }

        It 'refuses a rewrite that does not match the selection' {
            Mock Set-QuietPackageVersion -ModuleName 'Update-Packages' { [pscustomobject]@{ Content = 'changed'; Count = 1 } }
            { Invoke-Update @{ Apply = $true } } | Should -Throw -ExpectedMessage 'PackageVersionRewriteMismatch: expected 2 element(s), matched 1'
            [IO.File]::ReadAllText($world.Props) | Should -BeExactly $defaultProps
        }
    }
}
