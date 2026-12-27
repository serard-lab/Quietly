#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'CompanionBuildCache'
    $null=Import-QuietTestLibrary -Name 'SourceIdentity'
    $script:projects=@(
        [pscustomobject]@{Package='Core';Project='src/Core/engine/Engine.csproj';Output='src/Core/lib/engine'}
        [pscustomobject]@{Package='Core';Project='src/Core/engine/Engine.csproj';Output='src/Core/lib/other'}
        [pscustomobject]@{Package='Git';Project='src/Git/engine/Git.csproj';Output='src/Git/lib'}
        [pscustomobject]@{Package='Vagrant';Project='src/Vagrant/Vagrant.csproj';Output='src/Vagrant/lib'}
    )
    # Test-QuietReusableBuild tells the engine from a shipped library, and a shipped module from a test runner.
    $script:reusableProjects=@(
        [pscustomobject]@{Package='Core';Project='src/Core/src/Quietly/engine/Quietly.Engine.csproj';Output='src/Core/lib/engine'}
        [pscustomobject]@{Package='Core';Project='src/Core/src/Quietly/engine/Quietly.Engine.csproj';Output='src/Core/lib/other'}
        [pscustomobject]@{Package='Git';Project='src/Git/engine/Git.csproj';Output='src/Git/lib'}
        [pscustomobject]@{Package='Git.Tests';Project='src/Git/tests/GitTests.csproj';Output='src/Git/tests/lib'}
        [pscustomobject]@{Package='Vagrant';Project='src/Vagrant/Vagrant.csproj';Output='src/Vagrant/lib'}
    )
}

Describe 'Get-QuietCompanionBuildKey' {
    BeforeEach {
        $script:inputs=@{
            'src/Core/engine/Engine.csproj'=@([pscustomobject]@{Path='src/Core/engine/Engine.cs';SHA256='AA'})
            'src/Git/engine/Git.csproj'=@([pscustomobject]@{Path='src/Git/engine/Git.cs';SHA256='BB'})
            'src/Vagrant/Vagrant.csproj'=@([pscustomobject]@{Path='src/Vagrant/Vagrant.cs';SHA256='CC'})
        }
        Mock Get-QuietWorkspaceBuildSelection -ModuleName CompanionBuildCache { @('Core','Git') }
        Mock Get-QuietWorkspaceBuildProjects -ModuleName CompanionBuildCache { $script:projects }
        Mock Get-QuietBinaryInputs -ModuleName CompanionBuildCache { param($WorkspaceRoot,$Project) $script:inputs[$Project] }
    }

    It 'names the version, RID, suite and ReadyToRun flag before the source digest' {
        $key=Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'linux-x64'
        $key|Should -Match '\Aquietly-build-v3-linux-x64-Git-false-[0-9A-F]{64}\z'
        (Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'linux-x64' -ReadyToRun)|Should -Match '\Aquietly-build-v3-linux-x64-Git-true-[0-9A-F]{64}\z'
    }

    It 'hashes each selected project once, ignoring projects outside the selection' {
        $null=Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'win-x64'
        Should -Invoke Get-QuietWorkspaceBuildSelection -ModuleName CompanionBuildCache -Exactly 1 -ParameterFilter {$Suite -ceq 'Git'}
        Should -Invoke Get-QuietBinaryInputs -ModuleName CompanionBuildCache -Exactly 1 -ParameterFilter {$Project -ceq 'src/Core/engine/Engine.csproj'}
        Should -Invoke Get-QuietBinaryInputs -ModuleName CompanionBuildCache -Exactly 1 -ParameterFilter {$Project -ceq 'src/Git/engine/Git.csproj'}
        Should -Invoke Get-QuietBinaryInputs -ModuleName CompanionBuildCache -Exactly 0 -ParameterFilter {$Project -ceq 'src/Vagrant/Vagrant.csproj'}
    }

    It 'ends with the digest of exactly the selected inputs' {
        $expected=Get-QuietManifestDigest -Files (@($script:inputs['src/Core/engine/Engine.csproj'])+@($script:inputs['src/Git/engine/Git.csproj']))
        $key=Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'win-x64'
        $key|Should -BeExactly ('quietly-build-v3-win-x64-Git-false-'+$expected)
    }

    It 'changes the key when a selected source changes, and keeps it for an unselected one' {
        $before=Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'win-x64'
        $script:inputs['src/Vagrant/Vagrant.csproj']=@([pscustomobject]@{Path='src/Vagrant/Vagrant.cs';SHA256='DD'})
        (Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'win-x64')|Should -BeExactly $before
        $script:inputs['src/Git/engine/Git.csproj']=@([pscustomobject]@{Path='src/Git/engine/Git.cs';SHA256='EE'})
        (Get-QuietCompanionBuildKey -WorkspaceRoot 'C:\ws' -Suite 'Git' -RuntimeIdentifier 'win-x64')|Should -Not -Be $before
    }
}

Describe 'Test-QuietReusableBuild' {
    BeforeEach {
        Mock Get-QuietWorkspaceBuildProjects -ModuleName CompanionBuildCache { $script:reusableProjects }
        Mock Get-QuietWorkspaceProjects -ModuleName CompanionBuildCache { foreach($name in 'Core','Git','Vagrant'){[pscustomobject]@{Name=$name;IsTest=$false}};[pscustomobject]@{Name='Git.Tests';IsTest=$true} }
        $script:manifests=@{}
        Mock Test-QuietBuildManifest -ModuleName CompanionBuildCache {
            param($WorkspaceRoot,$Output)
            if(!$script:manifests.ContainsKey($Output)){return [pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@('win-x64','linux-x64')}}
            $value=$script:manifests[$Output]
            if($value -is [string]){throw $value}
            $value
        }
        $script:engine='src/Core/src/Quietly/lib/engine/'

        $script:arguments=@{WorkspaceRoot='C:\ws';Modules=@('Core','Git','Git.Tests');Configuration='Release';RuntimeIdentifier=@('win-x64');ReadyToRunRuntimeIdentifier=@()}
    }

    It 'accepts outputs whose manifests all match' {
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 1 -ParameterFilter {$Output -ceq 'src/Git/lib'}
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 0 -ParameterFilter {$Output -ceq 'src/Vagrant/lib'}
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 1 -ParameterFilter {$Output -ceq ($script:engine+'win-x64')}
    }

    It 'rejects a distribution built with another configuration' {
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='Debug';ReadyToRun=$false}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }

    It 'compares the configuration case-sensitively' {
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='release';ReadyToRun=$false}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }

    It 'rejects a requested engine RID built with another configuration' {
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Debug';ReadyToRun=$false}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }

    It 'requires a ReadyToRun engine publication for the ReadyToRun RIDs, and no net10.0 one' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false -Because 'the engine publication is not precompiled'
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 0 -ParameterFilter {$Output -clike '*/inprocess*'}
    }

    It 'rejects a ReadyToRun engine publication built with another configuration' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Debug';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }

    It 'does not require ReadyToRun for an engine RID outside the ReadyToRun list' {
        $script:arguments.RuntimeIdentifier=@('win-x64','linux-x64')
        $script:arguments.ReadyToRunRuntimeIdentifier=@('linux-x64')
        $script:manifests[$script:engine+'linux-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:manifests['src/Git/lib/linux-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
    }

    It 'requires a precompiled Release slot of each shipped library for each ReadyToRun RID' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false -Because 'the library slot is IL'
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Debug';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false -Because 'the library slot has another configuration'
        $script:manifests['src/Git/lib/win-x64']='BuildManifestMissing: src/Git/lib/win-x64'
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false -Because 'the library slot is missing'
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 0 -ParameterFilter {$Output -clike 'src/Core/lib/*/win-x64'} -Because 'the engine slots are checked once, as engine publications'
        Should -Invoke Test-QuietBuildManifest -ModuleName CompanionBuildCache -Exactly 0 -ParameterFilter {$Output -clike 'src/Git/tests/lib/*'} -Because 'a test runner is never precompiled'
    }

    It 'rejects a shipped portable build whose manifest does not name a requested slot' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@('linux-x64')}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@('linux-x64','win-x64')}
        $script:manifests['src/Git/tests/lib']=[pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@()}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true -Because 'a test runner names no slot'
    }

    It 'compares the names of the requested slots case-sensitively' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@('WIN-X64')}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }

    It 'compares the configuration of a slot and of an engine publication case-sensitively' {
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
    }

    It 'recognizes the engine project by its exact path only' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('win-x64')
        $script:manifests[$script:engine+'win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        $script:manifests['src/Git/lib/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Mock Get-QuietWorkspaceBuildProjects -ModuleName CompanionBuildCache {
            [pscustomobject]@{Package='Core';Project='src/Core/src/Quietly/engine/quietly.engine.csproj';Output='src/Core/lib/engine'}
        }
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false -Because 'another project needs its own slot'
        $script:manifests['src/Core/lib/engine/win-x64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
    }

    It 'requires ReadyToRun only of the engine publication named exactly in the ReadyToRun list' {
        $script:arguments.ReadyToRunRuntimeIdentifier=@('WIN-X64')
        $script:manifests['src/Git/lib']=[pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=@('WIN-X64')}
        $script:manifests['src/Core/lib/engine']=$script:manifests['src/Git/lib']
        $script:manifests['src/Core/lib/other']=$script:manifests['src/Git/lib']
        $script:manifests['src/Git/lib/WIN-X64']=[pscustomobject]@{Configuration='Release';ReadyToRun=$true}
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $true
    }

    It 'returns false instead of throwing when a manifest is missing or stale' {
        $script:manifests['src/Core/lib/other']='BuildManifestMissing: src/Core/lib/other'
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
        $script:manifests.Clear()
        $script:manifests[$script:engine+'win-x64']='StaleBuild: engine'
        Test-QuietReusableBuild @script:arguments|Should -BeExactly $false
    }
}
