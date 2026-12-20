#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:configurationModule = Import-QuietTestLibrary -Name 'ContainerConfiguration'
    # The real checkout provides the pinned YamlDotNet; the configuration files are fixtures.
    $script:workspace = Get-QuietTestWorkspaceRoot
    # Untyped: a [string] parameter would turn a missing file ($null) into an empty one.
    function New-ConfigurationDirectory($Shared, $Local) {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        if ($null -ne $Shared) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, '.container.yaml')) -Text $Shared }
        if ($null -ne $Local) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, '.container.local.yaml')) -Text $Local }
        $directory
    }
    function Read-Fixture([string]$Text) {
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'yaml', [guid]::NewGuid().ToString('N') + '.yaml')) -Text $Text
        Read-QuietContainerConfigurationFile -WorkspaceRoot $script:workspace -Path $path
    }
}

Describe 'Read-QuietContainerConfigurationFile' {
    It 'sets nothing for a missing file' {
        $settings = Read-QuietContainerConfigurationFile -WorkspaceRoot $workspace -Path ([IO.Path]::Combine($TestDrive, 'absent.yaml'))
        $settings.Count | Should -Be 0
    }

    It 'returns only the keys the file sets' {
        $settings = Read-Fixture "schema: 1`nscriptsTests:`n  quietCli: off`n"
        @($settings.Keys) | Should -Be @('ScriptsTests')
        @($settings.ScriptsTests.Keys) | Should -Be @('QuietCli')
        $settings.ScriptsTests.QuietCli | Should -BeExactly 'off'
    }

    It 'reads every setting' {
        $settings = Read-Fixture ("schema: 1`nruntime: docker`nscriptsTests:`n  location: container`n  image: mcr.microsoft.com/powershell:7.6-alpine@sha256:" + ('a' * 64) + "`n  quietCli: on`n")
        $settings.Runtime | Should -BeExactly 'docker'
        $settings.ScriptsTests.Location | Should -BeExactly 'container'
        $settings.ScriptsTests.Image | Should -BeExactly ('mcr.microsoft.com/powershell:7.6-alpine@sha256:' + ('a' * 64))
        $settings.ScriptsTests.QuietCli | Should -BeExactly 'on'
    }

    It 'reads the throttle limit <Text> as <Expected>' -ForEach @(
        @{ Text = '0'; Expected = 0 }
        @{ Text = '6'; Expected = 6 }
        @{ Text = '64'; Expected = 64 }
        @{ Text = "'12'"; Expected = 12 }
    ) {
        $settings = Read-Fixture "schema: 1`nscriptsTests:`n  throttleLimit: $Text`n"
        @($settings.ScriptsTests.Keys) | Should -Be @('ThrottleLimit')
        $settings.ScriptsTests.ThrottleLimit | Should -BeOfType ([int])
        $settings.ScriptsTests.ThrottleLimit | Should -Be $Expected
    }

    It 'reads an empty or null image as the default image' -ForEach @(@{ Image = "''" }, @{ Image = '' }) {
        (Read-Fixture "schema: 1`nscriptsTests:`n  image: $Image`n").ScriptsTests.Image | Should -BeExactly ''
    }

    It 'reads the Podman machine <Machine>' -ForEach @(@{ Machine = 'serard-lab' }, @{ Machine = 'Dev_2.x' }) {
        $settings = Read-Fixture "schema: 1`nmachine: $Machine`n"
        @($settings.Keys) | Should -Be @('Machine')
        $settings.Machine | Should -BeExactly $Machine
    }

    It 'reads an empty or null machine as the default connection' -ForEach @(@{ Machine = "''" }, @{ Machine = '' }) {
        (Read-Fixture "schema: 1`nmachine: $Machine`n").Machine | Should -BeExactly ''
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a missing schema'; Text = "runtime: auto`n"; Message = 'ContainerConfigurationSchemaInvalid: *' }
        @{ Case = 'another schema'; Text = "schema: 2`n"; Message = 'ContainerConfigurationSchemaInvalid: *' }
        @{ Case = 'a list document'; Text = "- schema`n"; Message = 'ContainerConfigurationSchemaInvalid: *' }
        @{ Case = 'an unknown key'; Text = "schema: 1`nengine: podman`n"; Message = 'ContainerConfigurationKeyUnknown: *: engine' }
        @{ Case = 'an unknown test key'; Text = "schema: 1`nscriptsTests:`n  workers: 4`n"; Message = 'ContainerConfigurationKeyUnknown: *: scriptsTests.workers' }
        @{ Case = 'an unknown runtime'; Text = "schema: 1`nruntime: lxc`n"; Message = 'ContainerConfigurationValueInvalid: *: runtime must be auto, podman, docker, none' }
        @{ Case = 'a runtime in another case'; Text = "schema: 1`nruntime: Podman`n"; Message = 'ContainerConfigurationValueInvalid: *runtime*' }
        @{ Case = 'an unknown location'; Text = "schema: 1`nscriptsTests:`n  location: vm`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests.location*' }
        @{ Case = 'an unknown QuietCli setting'; Text = "schema: 1`nscriptsTests:`n  quietCli: yes`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests.quietCli*' }
        @{ Case = 'a mapping as value'; Text = "schema: 1`nruntime:`n  name: podman`n"; Message = 'ContainerConfigurationValueInvalid: *runtime*' }
        @{ Case = 'a scalar test section'; Text = "schema: 1`nscriptsTests: host`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests must be a mapping' }
        @{ Case = 'a throttle limit over 64'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: 65`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit must be an integer from 0 to 64' }
        @{ Case = 'a three-digit throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: 100`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a negative throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: -1`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a throttle limit with a leading zero'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: 06`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a decimal throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: 6.0`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a named throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: auto`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'an empty throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit:`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a throttle limit with a trailing newline'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: `"6\n`"`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'a list as throttle limit'; Text = "schema: 1`nscriptsTests:`n  throttleLimit: [6]`n"; Message = 'ContainerConfigurationValueInvalid: *: scriptsTests.throttleLimit*' }
        @{ Case = 'an image with a space'; Text = "schema: 1`nscriptsTests:`n  image: 'a b'`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests.image*' }
        @{ Case = 'an image in upper case'; Text = "schema: 1`nscriptsTests:`n  image: Alpine`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests.image*' }
        @{ Case = 'a document nested seven levels under its root'; Text = "schema: 1`nruntime: {a: {a: {a: {a: {a: {a: {a: 1}}}}}}}`n"; Message = 'ContainerConfigurationSyntaxInvalid: *' }
        @{ Case = 'a document nested six levels under its root, for its value only'; Text = "schema: 1`nruntime: {a: {a: {a: {a: {a: {a: 1}}}}}}`n"; Message = 'ContainerConfigurationValueInvalid: *runtime*' }
        @{ Case = 'an image with a short digest'; Text = "schema: 1`nscriptsTests:`n  image: a@sha256:abc`n"; Message = 'ContainerConfigurationValueInvalid: *scriptsTests.image*' }
        @{ Case = 'a machine with a space'; Text = "schema: 1`nmachine: 'a b'`n"; Message = 'ContainerConfigurationValueInvalid: *: machine must be a Podman machine name' }
        @{ Case = 'a machine starting with a dash'; Text = "schema: 1`nmachine: '-x'`n"; Message = 'ContainerConfigurationValueInvalid: *: machine must be a Podman machine name' }
        @{ Case = 'a machine with a trailing newline'; Text = "schema: 1`nmachine: `"dev\n`"`n"; Message = 'ContainerConfigurationValueInvalid: *: machine must be a Podman machine name' }
        @{ Case = 'a machine mapping'; Text = "schema: 1`nmachine:`n  name: dev`n"; Message = 'ContainerConfigurationValueInvalid: *: machine must be a Podman machine name' }
        @{ Case = 'a duplicate key'; Text = "schema: 1`nruntime: auto`nruntime: none`n"; Message = 'ContainerConfigurationSyntaxInvalid: *' }
        @{ Case = 'invalid YAML'; Text = "schema: [1`n"; Message = 'ContainerConfigurationSyntaxInvalid: *' }
    ) {
        { Read-Fixture $Text } | Should -Throw -ExpectedMessage $Message
    }

    It 'accepts a file of exactly 64 KiB' {
        $text = "schema: 1`n# " + ('x' * 65523) + "`n"
        $text.Length | Should -Be 65536
        (Read-Fixture $text).Count | Should -Be 0
    }

    It 'rejects a file over 64 KiB' {
        { Read-Fixture ("schema: 1`n# " + ('x' * 65536) + "`n") } | Should -Throw -ExpectedMessage 'ContainerConfigurationFileInvalid: *'
    }

    It 'rejects a file one byte over 64 KiB' {
        $text = "schema: 1`n# " + ('x' * 65524) + "`n"
        $text.Length | Should -Be 65537
        { Read-Fixture $text } | Should -Throw -ExpectedMessage 'ContainerConfigurationFileInvalid: *'
    }

    It 'rejects invalid UTF-8' {
        $path = [IO.Path]::Combine($TestDrive, 'invalid.yaml')
        [IO.File]::WriteAllBytes($path, [byte[]](0x73, 0x63, 0x68, 0x65, 0x6D, 0x61, 0x3A, 0x20, 0xFF, 0x0A))
        { Read-QuietContainerConfigurationFile -WorkspaceRoot $workspace -Path $path } | Should -Throw -ExpectedMessage 'ContainerConfigurationSyntaxInvalid: invalid.yaml'
    }
}

Describe 'Get-QuietContainerConfiguration' {
    It 'probes everything without a file' {
        $configuration = Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory)
        $configuration.Runtime, $configuration.Machine, $configuration.ScriptsTestsLocation, $configuration.ScriptsTestsImage, $configuration.ScriptsTestsQuietCli, $configuration.ScriptsTestsThrottleLimit | Should -Be @('auto', '', 'auto', '', 'auto', 0)
        $configuration.ScriptsTestsThrottleLimit | Should -BeOfType ([int])
        $configuration.Sources.Count | Should -Be 0
    }

    It 'lets the local machine replace the shared one, and keeps the shared one otherwise' {
        $shared = "schema: 1`nmachine: shared-vm`n"
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`nmachine: mine`n")).Machine | Should -BeExactly 'mine'
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`nmachine: ''`n")).Machine | Should -BeExactly '' -Because 'an empty local machine returns to the default connection'
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`n")).Machine | Should -BeExactly 'shared-vm'
    }

    It 'lets the local file override the shared one key by key' {
        $directory = New-ConfigurationDirectory -Shared "schema: 1`nruntime: podman`nscriptsTests:`n  location: host`n  quietCli: on`n" -Local "schema: 1`nscriptsTests:`n  location: container`n"
        $configuration = Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory $directory
        $configuration.Runtime | Should -BeExactly 'podman'
        $configuration.ScriptsTestsLocation | Should -BeExactly 'container' -Because 'the local file wins'
        $configuration.ScriptsTestsQuietCli | Should -BeExactly 'on' -Because 'a key the local file leaves out keeps the shared value'
        $configuration.Sources | Should -Be @('.container.yaml', '.container.local.yaml')
    }

    It 'takes the throttle limit of the local file, else of the shared one' {
        $shared = "schema: 1`nscriptsTests:`n  throttleLimit: 4`n"
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`nscriptsTests:`n  throttleLimit: 6`n")).ScriptsTestsThrottleLimit | Should -Be 6
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`nscriptsTests:`n  throttleLimit: 0`n")).ScriptsTestsThrottleLimit | Should -Be 0 -Because 'a local 0 returns to the automatic count'
        (Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared $shared -Local "schema: 1`nscriptsTests:`n  location: host`n")).ScriptsTestsThrottleLimit | Should -Be 4
    }

    It 'reads a local file alone' {
        $configuration = Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Local "schema: 1`nruntime: none`n")
        $configuration.Runtime | Should -BeExactly 'none'
        $configuration.Sources | Should -Be @('.container.local.yaml')
    }

    It 'reads the checkout files by default, wherever the process runs' {
        # A relative file name would resolve against the process directory: run from elsewhere.
        $saved = [Environment]::CurrentDirectory
        [Environment]::CurrentDirectory = New-ConfigurationDirectory
        try { $configuration = Get-QuietContainerConfiguration -WorkspaceRoot $workspace }
        finally { [Environment]::CurrentDirectory = $saved }
        $configuration.Sources | Should -Contain '.container.yaml'
    }

    It 'names the file that is invalid' {
        { Get-QuietContainerConfiguration -WorkspaceRoot $workspace -Directory (New-ConfigurationDirectory -Shared "schema: 1`n" -Local "schema: 1`nruntime: vm`n") } | Should -Throw -ExpectedMessage 'ContainerConfigurationValueInvalid: .container.local.yaml: *'
    }
}

Describe 'Resolve-QuietContainerRuntime' {
    It 'uses no engine for none, without probing' {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { throw 'not reached' }
        $runtime = Resolve-QuietContainerRuntime -Runtime none -WorkspaceRoot $workspace
        $runtime.Engine | Should -BeNullOrEmpty
        $runtime.Reason | Should -BeExactly 'runtime: none'
        Should -Invoke Resolve-QuietVirtEngine -ModuleName ContainerConfiguration -Times 0 -Exactly
    }

    It 'rejects the runtime <Runtime>, which the configuration file would refuse too' -ForEach @(@{ Runtime = 'NONE' }, @{ Runtime = 'Auto' }, @{ Runtime = 'Podman' }) {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { throw 'not reached' }
        { Resolve-QuietContainerRuntime -Runtime $Runtime -WorkspaceRoot $workspace } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Resolve-QuietContainerRuntime'
        Should -Invoke Resolve-QuietVirtEngine -ModuleName ContainerConfiguration -Times 0 -Exactly
    }

    It 'requires an explicit engine to be available' {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { $ContainerRuntime + '|' + [bool]$Available }
        (Resolve-QuietContainerRuntime -Runtime docker -WorkspaceRoot $workspace).Engine | Should -BeExactly 'docker|True'
    }

    It 'fails when an explicit engine is missing' {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { throw 'QuietVirtEngineUnavailable: podman' }
        { Resolve-QuietContainerRuntime -Runtime podman -WorkspaceRoot $workspace } | Should -Throw -ExpectedMessage 'QuietVirtEngineUnavailable: podman'
    }

    It 'probes an available engine for auto' {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { if ($ContainerRuntime -or !$Available) { throw 'unexpected' }; 'podman' }
        $runtime = Resolve-QuietContainerRuntime -Runtime auto -WorkspaceRoot $workspace
        $runtime.Engine | Should -BeExactly 'podman'
        $runtime.Reason | Should -BeNullOrEmpty
    }

    It 'finds none for auto without failing, and says why' {
        Mock Resolve-QuietVirtEngine -ModuleName ContainerConfiguration { throw 'QuietVirtEngineUnavailable: install Docker or Podman' }
        $runtime = Resolve-QuietContainerRuntime -Runtime auto -WorkspaceRoot $workspace
        $runtime.Engine | Should -BeNullOrEmpty
        $runtime.Reason | Should -BeExactly 'QuietVirtEngineUnavailable: install Docker or Podman'
    }
}

Describe 'Use-QuietContainerMachine' {
    BeforeAll {
        # The machine reader loads on first use: load it now so that it can be doubled.
        & $configurationModule { param($path) Import-Module $path -DisableNameChecking -ErrorAction Stop } ([IO.Path]::Combine([IO.Path]::GetDirectoryName($configurationModule.Path), 'Podman.psm1'))
    }
    BeforeEach {
        $script:savedConnection = $env:CONTAINER_CONNECTION
        $env:CONTAINER_CONNECTION = $null
        $script:machineName = 'dev'
        $script:found = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
        Mock Get-QuietContainerConfiguration -ModuleName ContainerConfiguration { [pscustomobject]@{ Machine = $script:machineName } }
        Mock Get-QuietPodmanMachine -ModuleName ContainerConfiguration { $script:found }
    }
    AfterEach { $env:CONTAINER_CONNECTION = $script:savedConnection }

    It 'points Podman at a running machine: <Case>' -ForEach @(
        @{ Case = 'rootless'; Rootful = $false; Expected = 'dev' }
        @{ Case = 'rootful, through its root connection'; Rootful = $true; Expected = 'dev-root' }
    ) {
        $script:found = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $Rootful }
        Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p' | Should -BeExactly $Expected
        $env:CONTAINER_CONNECTION | Should -BeExactly $Expected
        Should -Invoke Get-QuietContainerConfiguration -ModuleName ContainerConfiguration -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq 'w' }
        Should -Invoke Get-QuietPodmanMachine -ModuleName ContainerConfiguration -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Name -ceq 'dev' }
    }

    It 'keeps the default connection without a machine' {
        $script:machineName = ''
        $null -eq (Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p') | Should -BeTrue
        $env:CONTAINER_CONNECTION | Should -BeNullOrEmpty
        Should -Invoke Get-QuietPodmanMachine -ModuleName ContainerConfiguration -Times 0 -Exactly
    }

    It 'keeps a connection already chosen, without reading the configuration' {
        $env:CONTAINER_CONNECTION = 'chosen'
        Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p' | Should -BeExactly 'chosen'
        $env:CONTAINER_CONNECTION | Should -BeExactly 'chosen'
        Should -Invoke Get-QuietContainerConfiguration -ModuleName ContainerConfiguration -Times 0 -Exactly
    }

    It 'checks the machine once per process' {
        $null = Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p'
        Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p' | Should -BeExactly 'dev'
        Should -Invoke Get-QuietPodmanMachine -ModuleName ContainerConfiguration -Times 1 -Exactly
    }

    It 'fails for a missing machine' {
        $script:found = $null
        { Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p' } | Should -Throw -ExpectedMessage 'ContainerMachineMissing: dev: create it with scripts/New-PodmanMachine.ps1 -Name dev'
        $env:CONTAINER_CONNECTION | Should -BeNullOrEmpty
    }

    It 'fails for a stopped machine, and never starts it' {
        $script:found = [pscustomobject]@{ Name = 'dev'; Running = $false; Rootful = $false }
        { Use-QuietContainerMachine -WorkspaceRoot 'w' -Podman 'p' } | Should -Throw -ExpectedMessage 'ContainerMachineNotRunning: dev: start it with scripts/Start-PodmanMachine.ps1 -Name dev'
        $env:CONTAINER_CONNECTION | Should -BeNullOrEmpty
    }

    It 'uses podman on PATH by default' {
        Mock Get-Command -ModuleName ContainerConfiguration { [pscustomobject]@{ Source = 'C:/tools/podman.exe' }; [pscustomobject]@{ Source = 'D:/other/podman.exe' } }
        $null = Use-QuietContainerMachine -WorkspaceRoot 'w'
        Should -Invoke Get-Command -ModuleName ContainerConfiguration -Times 1 -Exactly -ParameterFilter { $Name -ceq 'podman' -and $CommandType -eq 'Application' }
        Should -Invoke Get-QuietPodmanMachine -ModuleName ContainerConfiguration -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'C:/tools/podman.exe' }
    }
}

Describe 'Format-QuietContainerMachineText' {
    It 'creates a local file for <Case>' -ForEach @(@{ Case = 'no file'; Text = $null }, @{ Case = 'an empty file'; Text = '' }) {
        $text = Format-QuietContainerMachineText -Text $Text -Machine serard-lab
        $text | Should -BeExactly "# This machine's overrides of .container.yaml, key by key. Ignored by Git.`nschema: 1`n`nmachine: serard-lab`n"
        (Read-Fixture $text).Machine | Should -BeExactly 'serard-lab'
    }

    It 'replaces the machine line and keeps every other byte: <Case>' -ForEach @(
        @{ Case = 'a name'; Line = 'machine: old' }
        @{ Case = 'an empty value'; Line = "machine: ''" }
        @{ Case = 'no value'; Line = 'machine:' }
    ) {
        $text = Format-QuietContainerMachineText -Text "# head`nschema: 1`n$Line`nruntime: podman`n" -Machine dev
        $text | Should -BeExactly "# head`nschema: 1`nmachine: dev`nruntime: podman`n"
    }

    It 'keeps CRLF line ends around a replaced line' {
        Format-QuietContainerMachineText -Text "schema: 1`r`nmachine: old`r`n" -Machine dev | Should -BeExactly "schema: 1`r`nmachine: dev`r`n"
    }

    It 'leaves a commented or indented machine alone and appends the key: <Case>' -ForEach @(
        @{ Case = 'ending with a newline'; Text = "schema: 1`n# machine: old`n"; Expected = "schema: 1`n# machine: old`nmachine: dev`n" }
        @{ Case = 'without a final newline'; Text = "schema: 1`nscriptsTests:`n  machine: x"; Expected = "schema: 1`nscriptsTests:`n  machine: x`nmachine: dev`n" }
    ) {
        Format-QuietContainerMachineText -Text $Text -Machine dev | Should -BeExactly $Expected
    }

    It 'rejects the name <Name>' -ForEach @(@{ Name = '-x' }, @{ Name = 'a b' }, @{ Name = '$0' }) {
        { Format-QuietContainerMachineText -Text '' -Machine $Name } | Should -Throw
    }
}
