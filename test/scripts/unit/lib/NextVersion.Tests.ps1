#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $library = Import-QuietTestLibrary -Name NextVersion
    $root = [IO.Path]::Combine($TestDrive,'workspace')
    $git = [IO.Path]::Combine($root,'src/Git/src/Quietly.Git/Quietly.Git.psd1')
    $vagrant = [IO.Path]::Combine($root,'src/Vagrant/src/Quietly.Vagrant/Quietly.Vagrant.psd1')
}

Describe 'Get-QuietNextVersionPlan' {
    BeforeEach {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root,'src/Core/src/Quietly/Quietly.psd1')) -Text "@{ModuleVersion='0.2.0'}"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root,'src/Core/test/Quietly.Tests/Quietly.Tests.psd1')) -Text "@{ModuleVersion='0.1.0';RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.1.0'})}"
        $null = New-QuietTestFile -Path $git -Text "@{ModuleVersion='0.2.0';RequiredModules=@('Other',@{ModuleName='Another';ModuleVersion='9.0.0'},@{ModuleName='Quietly';ModuleVersion='0.2.0'})}"
        $null = New-QuietTestFile -Path $vagrant -Text "@{ModuleVersion='0.2.0';RequiredModules=@(@{ModuleName='quietly';ModuleVersion='0.0.1'})}"
    }

    It 'lowers only a minimum above <Version> and leaves test companions out' -ForEach @(
        @{Version='0.0.5-preview2';Base='0.0.5';Label='preview2';Lowered='0.0.5'}
        @{Version='0.2.0';Base='0.2.0';Label='';Lowered='0.2.0'}
        @{Version='0.10.0';Base='0.10.0';Label='';Lowered='0.2.0'}
    ) {
        $plan = Get-QuietNextVersionPlan -Module core -Version $Version -WorkspaceRoot $root
        $plan.Module | Should -BeExactly 'Quietly'
        $plan.Version | Should -BeExactly $Version
        $plan.BaseVersion | Should -BeExactly $Base
        $plan.Prerelease | Should -BeExactly $Label
        $plan.Dependents.Name | Should -BeExactly @('Quietly.Git','Quietly.Vagrant')
        $plan.Dependents.Declared | Should -BeExactly @('0.2.0','0.0.1')
        $plan.Dependents.Minimum | Should -BeExactly @($Lowered,'0.0.1')
        $plan.Description | Should -BeExactly "Test Quietly $Version with stand-ins for Quietly.Git (requires $Lowered), Quietly.Vagrant (requires 0.0.1)"
    }

    It 'gives the requested minimum to every dependent of a module named in full' {
        $plan = Get-QuietNextVersionPlan -Module quietly -Version 0.0.1 -Minimum 0.0.9 -WorkspaceRoot $root
        $plan.Dependents.Minimum | Should -BeExactly @('0.0.9','0.0.9')
    }

    It 'chooses a new directory under .tmp, or resolves the requested one from the current location' {
        $first = Get-QuietNextVersionPlan -Module Core -Version 0.0.1 -WorkspaceRoot $root
        $second = Get-QuietNextVersionPlan -Module Core -Version 0.0.1 -WorkspaceRoot $root
        [IO.Path]::GetDirectoryName($first.OutputDirectory) | Should -BeExactly ([IO.Path]::Combine($root,'.tmp'))
        [IO.Path]::GetFileName($first.OutputDirectory) | Should -MatchExactly '\Anext-version-[0-9a-f]{32}\z'
        $second.OutputDirectory | Should -Not -BeExactly $first.OutputDirectory
        Push-Location -LiteralPath $root
        try {
            (Get-QuietNextVersionPlan -Module Core -Version 0.0.1 -OutputDirectory 'out' -WorkspaceRoot $root).OutputDirectory | Should -BeExactly ([IO.Path]::Combine($PWD.ProviderPath,'out'))
            $local = (Get-QuietNextVersionPlan -Module Core -Version 0.0.1 -WorkspaceRoot $root).OutputDirectory
            [IO.Path]::GetDirectoryName($local) | Should -BeExactly ([IO.Path]::Combine($root,'.tmp'))
        } finally { Pop-Location }
        [IO.Directory]::Exists([IO.Path]::Combine($root,'.tmp')) | Should -BeFalse
    }

    It 'rejects <Code>' -ForEach @(
        @{Code='GalleryReleaseVersionMismatch';Options=@{Module='Core';Version='0.1'}}
        @{Code='GalleryReleaseVersionMismatch';Options=@{Module='Core';Version='0.0.1';Minimum='1'}}
        @{Code='NextVersionMinimumInvalid: 0.0.1-preview';Options=@{Module='Core';Version='0.0.1';Minimum='0.0.1-preview'}}
        @{Code='NextVersionUnknownModule: Quietly.Tests';Options=@{Module='Quietly.Tests';Version='0.0.1'}}
        @{Code='NextVersionWithoutDependent: Quietly.Git';Options=@{Module='Git';Version='0.0.1'}}
    ) {
        { Get-QuietNextVersionPlan @Options -WorkspaceRoot $root } | Should -Throw -ExpectedMessage $Code
    }

    It 'rejects a requirement without a minimum: <Entry>' -ForEach @(@{Entry="'Quietly'"},@{Entry="@{ModuleName='Quietly';RequiredVersion='0.2.0'}"}) {
        $null = New-QuietTestFile -Path $git -Text "@{ModuleVersion='0.2.0';RequiredModules=@($Entry)}"
        { Get-QuietNextVersionPlan -Module Core -Version 0.0.1 -WorkspaceRoot $root } | Should -Throw -ExpectedMessage 'NextVersionMinimumMissing: Quietly.Git'
    }
}

Describe 'Test-QuietNextVersion' {
    BeforeEach {
        # The client double copies the published stand-ins, so the load that follows is a real one.
        $state = @{Published=[ordered]@{};Options=@{};Registered=@();Removed=@();Saved=@();Skip=@()}
        Mock Register-PSResourceRepository -ModuleName NextVersion { $state.Registered += @{Name=$Name;Uri=$Uri;Trusted=[bool]$Trusted;FeedExists=[IO.Directory]::Exists([string]$Uri)} }
        Mock Unregister-PSResourceRepository -ModuleName NextVersion { $state.Removed += $Name }
        Mock Publish-PSResource -ModuleName NextVersion {
            $module = [IO.Path]::GetFileName($Path)
            $state.Published[$module] = $Path
            $state.Options[$module] = @([bool]$SkipDependenciesCheck,[bool]$SkipModuleManifestValidate,[string]$Repository)
        }
        Mock Save-PSResource -ModuleName NextVersion {
            if (!$Prerelease) { throw 'PrereleaseMissing' }
            $directory = [string]$Path
            $state.Saved += $directory
            foreach ($module in @('NextVersion.Quietly',[string]$Name)) {
                if ($module -cin $state.Skip) { continue }
                $null = Copy-QuietTestDirectory -Source $state.Published[$module] -Destination ([IO.Path]::Combine($directory,$module))
            }
        }
        $plan = [pscustomobject]@{Module='Quietly';Version='0.0.1-preview';BaseVersion='0.0.1';Prerelease='preview';OutputDirectory=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
            Dependents=@([pscustomobject]@{Name='Quietly.Git';Declared='0.2.0';Minimum='0.0.1'},[pscustomobject]@{Name='Quietly.Vagrant';Declared='0.3.0';Minimum='0.0.2'})}
        $modulePath = $env:PSModulePath
    }
    AfterEach {
        $env:PSModulePath = $modulePath
        Get-Module -All -Name 'NextVersion.Quietly*' | Remove-Module -Force
    }

    It 'loads a prerelease of the minimum and refuses a higher minimum that the client installed' {
        $result = @(Test-QuietNextVersion -Plan $plan)
        $result.Module | Should -BeExactly @('Quietly','Quietly')
        $result.Version | Should -BeExactly @('0.0.1-preview','0.0.1-preview')
        $result.Dependent | Should -BeExactly @('Quietly.Git','Quietly.Vagrant')
        $result.Declared | Should -BeExactly @('0.2.0','0.3.0')
        $result.Minimum | Should -BeExactly @('0.0.1','0.0.2')
        $result.Installs | Should -Be @($true,$true)
        $result.Loads | Should -Be @($true,$false)
        $result[0].Reason | Should -BeExactly ''
        $result[1].Reason | Should -Match 'NextVersion\.Quietly'
    }

    It 'restores the host: module path, loaded modules and repositories' {
        $null = Test-QuietNextVersion -Plan $plan
        $env:PSModulePath | Should -BeExactly $modulePath
        Get-Module -All -Name 'NextVersion.Quietly*' | Should -BeNullOrEmpty
        $state.Registered.Count | Should -Be 1
        $state.Registered[0].Name | Should -MatchExactly '\AQuietlyNextVersion[0-9a-f]{32}\z'
        $state.Registered[0].Trusted | Should -BeTrue
        $state.Registered[0].FeedExists | Should -BeTrue
        [string]$state.Registered[0].Uri | Should -BeExactly ([IO.Path]::Combine($plan.OutputDirectory,'feed'))
        $state.Removed | Should -BeExactly @($state.Registered[0].Name)
    }

    It 'keeps the sources and the installed set of each dependent apart' {
        $null = Test-QuietNextVersion -Plan $plan
        @($state.Published.Values) | Should -BeExactly @('NextVersion.Quietly','NextVersion.Quietly.Git','NextVersion.Quietly.Vagrant' | ForEach-Object { [IO.Path]::Combine($plan.OutputDirectory,'modules',$_) })
        $state.Saved | Should -BeExactly @('Quietly.Git','Quietly.Vagrant' | ForEach-Object { [IO.Path]::Combine($plan.OutputDirectory,'installed',$_) })
    }

    It 'publishes complete manifests, validated for the module and not for its dependents' {
        $null = Test-QuietNextVersion -Plan $plan
        $name = $state.Registered[0].Name
        $state.Options['NextVersion.Quietly'] | Should -Be @($false,$false,$name)
        $state.Options['NextVersion.Quietly.Git'] | Should -Be @($true,$true,$name)
        $core = Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($state.Published['NextVersion.Quietly'],'NextVersion.Quietly.psd1'))
        $core.ModuleVersion | Should -BeExactly '0.0.1'
        $core.PrivateData.PSData.Prerelease | Should -BeExactly 'preview'
        $core.ContainsKey('RequiredModules') | Should -BeFalse
        $dependent = Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($state.Published['NextVersion.Quietly.Git'],'NextVersion.Quietly.Git.psd1'))
        $dependent.ModuleVersion | Should -BeExactly '1.0.0'
        $dependent.ContainsKey('PrivateData') | Should -BeFalse
        $dependent.RequiredModules.Count | Should -Be 1
        $dependent.RequiredModules[0].ModuleName | Should -BeExactly 'NextVersion.Quietly'
        $dependent.RequiredModules[0].ModuleVersion | Should -BeExactly '0.0.1'
        $dependent.Author | Should -BeExactly 'Quietly'
        $dependent.Description | Should -BeExactly 'Stand-in of Test-NextVersion.ps1'
        $dependent.GUID | Should -Not -BeExactly $core.GUID
        foreach ($file in Get-ChildItem -LiteralPath $state.Published['NextVersion.Quietly']) {
            $bytes = [IO.File]::ReadAllBytes($file.FullName)
            $bytes[0] | Should -BeIn @([byte][char]'#',[byte][char]'@')
            $bytes | Should -Not -Contain 13
        }
    }

    It 'reports a module that the client did not bring' {
        $state.Skip = @('NextVersion.Quietly')
        $result = @(Test-QuietNextVersion -Plan $plan)
        $result.Installs | Should -Be @($false,$false)
        $result.Loads | Should -Be @($false,$false)
        $result.Reason | Should -BeExactly @('NextVersionNotInstalled: Quietly','NextVersionNotInstalled: Quietly')
    }

    It 'reports the error of the client' {
        Mock Save-PSResource -ModuleName NextVersion { throw 'ClientRefused' }
        $result = @(Test-QuietNextVersion -Plan $plan)
        $result.Installs | Should -Be @($false,$false)
        $result.Reason | Should -BeExactly @('ClientRefused','ClientRefused')
    }

    It 'removes the repository when a stand-in cannot be written, without an error action from the caller' {
        { Use-QuietTestNonTerminatingError -Module $library -Command New-QuietNextVersionStandIn -Action { Test-QuietNextVersion -Plan $plan } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        $state.Removed.Count | Should -Be 1
    }

    It 'refuses an existing directory before it registers anything' {
        $null = [IO.Directory]::CreateDirectory($plan.OutputDirectory)
        { Test-QuietNextVersion -Plan $plan } | Should -Throw -ExpectedMessage "NextVersionOutputExists: $($plan.OutputDirectory)"
        $state.Registered.Count | Should -Be 0
    }
}

Describe 'Assert-QuietNextVersion' {
    It 'accepts dependents that all load' {
        { Assert-QuietNextVersion -Result @([pscustomobject]@{Loads=$true},[pscustomobject]@{Loads=$true}) } | Should -Not -Throw
    }

    It 'names each refused dependent and no other' {
        $result = foreach ($item in @('A',$false),@('B',$true),@('C',$false)) { [pscustomobject]@{Module='Quietly';Version='0.0.1-preview';Dependent=$item[0];Minimum='0.0.2';Loads=$item[1]} }
        { Assert-QuietNextVersion -Result $result } | Should -Throw -ExpectedMessage 'NextVersionRefused: A requires Quietly 0.0.2 and refuses 0.0.1-preview, C requires Quietly 0.0.2 and refuses 0.0.1-preview'
    }
}
