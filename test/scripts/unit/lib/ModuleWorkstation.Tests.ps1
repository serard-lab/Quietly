#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # One DevelopmentWorkstation instance serves both the import below and the module-scoped doubles.
    $null = Import-QuietTestLibrary -Name DevelopmentWorkstation
    $script:moduleWorkstation = Import-QuietTestLibrary -Name ModuleWorkstation
    $script:windows = [pscustomobject]@{ Id = 'windows'; Architecture = 'x64'; Manager = 'winget' }
    $script:debian = [pscustomobject]@{ Id = 'debian'; Architecture = 'x64'; Manager = 'apt-get' }
    $script:fedora = [pscustomobject]@{ Id = 'fedora'; Architecture = 'x64'; Manager = 'dnf' }
    $script:specification = [pscustomobject]@{
        GitVersion = '2.50.1'
        WindowsGit = [pscustomobject]@{ Url = 'https://github.com/git-for-windows/git/releases/download/v2.50.1/git.zip'; SHA256 = 'a' * 64 }
        GitSource = [pscustomobject]@{ Url = 'https://codeload.github.com/git/git/tar.gz/refs/tags/v2.50.1'; SHA256 = 'b' * 64 }
    }
    function Use-ModuleWorkstationRoot([string]$Root) {
        & $script:moduleWorkstation { param($value) $script:ModuleWorkspaceRoot = $value } $Root
    }
    $script:realRoot = & $moduleWorkstation { $script:ModuleWorkspaceRoot }
    # A synthetic Vagrant lock keeps these tests independent of the reviewed repository lock.
    $script:fixtureRoot = [IO.Path]::Combine($TestDrive, 'module-workstation-root')
    $lock = [ordered]@{ SchemaVersion = 1; Version = '2.4.7'; Artifacts = @(
        [ordered]@{ Platform = 'windows'; Architecture = 'x64'; File = 'vagrant_2.4.7_windows_amd64.msi'; SHA256 = 'c' * 64 }
        [ordered]@{ Platform = 'deb'; Architecture = 'x64'; File = 'vagrant_2.4.7-1_amd64.deb'; SHA256 = 'd' * 64 }
        [ordered]@{ Platform = 'rpm'; Architecture = 'x64'; File = 'vagrant-2.4.7-1.x86_64.rpm'; SHA256 = 'e' * 64 }
    ) }
    $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixtureRoot, 'build', 'vagrant-installers.lock.json')) -Text ($lock | ConvertTo-Json -Depth 4)
    Use-ModuleWorkstationRoot $fixtureRoot
}

AfterAll { Use-ModuleWorkstationRoot $realRoot }

Describe 'Get-ModuleWorkstationCacheRoot' {
    It 'returns the per-user module cache without creating it' {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = [IO.Path]::Combine($TestDrive, 'local')
            $expected = if ($IsWindows) { [IO.Path]::Combine($env:LOCALAPPDATA, 'QuietCli2/modules') } else { [IO.Path]::Combine($HOME, '.local/share/QuietCli2/modules') }
            Get-ModuleWorkstationCacheRoot | Should -BeExactly $expected
            if ($IsWindows) { Test-Path -LiteralPath $env:LOCALAPPDATA | Should -BeFalse }
        } finally { $env:LOCALAPPDATA = $saved }
    }
}

Describe 'Get-ModuleWorkstationCacheRoot on each platform' {
    It 'uses the per-user cache of <Platform>' -ForEach @(@{Platform='Windows'},@{Platform='Linux'}) {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = [IO.Path]::Combine($TestDrive, 'local')
            $expected = if ($Platform -ceq 'Windows') { [IO.Path]::Combine($env:LOCALAPPDATA, 'QuietCli2/modules') } else { [IO.Path]::Combine($HOME, '.local/share/QuietCli2/modules') }
            Invoke-QuietTestAsPlatform -Module $script:moduleWorkstation -Platform $Platform -ScriptBlock { Get-ModuleWorkstationCacheRoot } | Should -BeExactly $expected
        } finally { $env:LOCALAPPDATA = $saved }
    }
}

Describe 'Get-ModuleWorkstationStatus' {
    BeforeEach {
        $script:commands = [Collections.Generic.List[string]]::new()
        $script:applications = @{ git = 'C:/tools/git.exe'; vagrant = 'C:/tools/vagrant.exe'; docker = 'C:/tools/docker.exe' }
        $script:outcomes = @{}
        $script:preferred = @{}
        $script:timeouts = [Collections.Generic.List[int]]::new()
        Mock Find-DevelopmentApplication -ModuleName ModuleWorkstation {
            $script:preferred[$Name] = @($Preferred)
            $script:applications[$Name]
        }
        Mock Invoke-DevelopmentCommand -ModuleName ModuleWorkstation {
            $script:commands.Add("$FilePath $($Arguments -join ' ')")
            $script:timeouts.Add($TimeoutSeconds)
            $outcome = $script:outcomes[$FilePath]
            if ($null -eq $outcome) { $outcome = 'Success' }
            [pscustomobject]@{ Outcome = $outcome; ExitCode = $(if ($outcome -eq 'Success') { 0 } else { 1 }); Lines = @("  $([IO.Path]::GetFileNameWithoutExtension($FilePath)) version 9.9.9", '') }
        }
        Mock Test-DevelopmentGitVersion -ModuleName ModuleWorkstation { $Text -ceq 'git version 9.9.9' }
        Mock Test-DevelopmentVagrantVersion -ModuleName ModuleWorkstation { $Text -ceq 'vagrant version 9.9.9' }
        $script:savedDockerHost = $env:DOCKER_HOST
        $env:DOCKER_HOST = $null
    }
    AfterEach { $env:DOCKER_HOST = $savedDockerHost }

    It 'reports a usable Git tool with its cache-preferred path on <Target>' -ForEach @(
        @{ Target = 'windows'; Expected = 'git/cmd/git.exe' }
        @{ Target = 'debian'; Expected = 'git/bin/git' }
    ) {
        $host_ = if ($Target -eq 'windows') { $windows } else { $debian }
        $status = Get-ModuleWorkstationStatus -Name Git -Target $host_
        $status.State | Should -BeExactly 'Ready'
        $status.Version | Should -BeExactly 'git version 9.9.9'
        $status.Path | Should -BeExactly 'C:/tools/git.exe'
        $status.ProviderReady | Should -BeTrue
        $status.Provider | Should -BeNullOrEmpty
        $status.Action | Should -BeExactly 'None'
        $status.CachePath | Should -BeNullOrEmpty
        $status.RestartRequired | Should -BeExactly $false
        # The application is looked up under its lower-case command name.
        Should -Invoke Find-DevelopmentApplication -ModuleName ModuleWorkstation -Exactly 1 -ParameterFilter { $Name -ceq 'git' }
        $preferred['git'] | Should -Be @([IO.Path]::Combine((Get-ModuleWorkstationCacheRoot), 'Git', $Expected))
        $commands | Should -Be @('C:/tools/git.exe --version')
        # The version probe is bounded to 30 seconds.
        $timeouts | Should -Be @(30)
    }

    It 'keeps every line of a multi-line version answer, separated by LF' {
        Mock Invoke-DevelopmentCommand -ModuleName ModuleWorkstation { [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0; Lines = @('git version 9.9.9', 'built from source', '') } }
        $status = Get-ModuleWorkstationStatus -Name Git -Target $windows
        $status.Version | Should -BeExactly "git version 9.9.9`nbuilt from source"
        $status.ToolReady | Should -BeFalse
    }

    It 'needs installation when Git is <Case>' -ForEach @(
        @{ Case = 'missing' }
        @{ Case = 'failing' }
        @{ Case = 'too old' }
    ) {
        switch ($Case) {
            'missing' { $applications.Remove('git') }
            'failing' { $outcomes['C:/tools/git.exe'] = 'Failure' }
            'too old' { Mock Test-DevelopmentGitVersion -ModuleName ModuleWorkstation { $false } }
        }
        $status = Get-ModuleWorkstationStatus -Name Git -Target $windows
        $status.State | Should -BeExactly 'NeedsInstallation'
        $status.ToolReady | Should -BeFalse
        if ($Case -eq 'missing') {
            $status.Version | Should -BeNullOrEmpty
            $commands.Count | Should -Be 0
        }
    }

    It 'checks Vagrant and its docker provider on <Target>' -ForEach @(
        @{ Target = 'windows'; ExpectedPreferred = @('C:/HashiCorp/Vagrant/bin/vagrant.exe') }
        @{ Target = 'debian'; ExpectedPreferred = @() }
    ) {
        $host_ = if ($Target -eq 'windows') { $windows } else { $debian }
        $status = Get-ModuleWorkstationStatus -Name Vagrant -Target $host_
        $status.State | Should -BeExactly 'Ready'
        $status.Provider | Should -BeExactly 'docker'
        $status.ProviderReady | Should -BeTrue
        @($preferred['vagrant'] | Where-Object { $_ }) | Should -Be $ExpectedPreferred
        $commands | Should -Be @('C:/tools/vagrant.exe --version', 'C:/tools/docker.exe info')
        # Both probes, the version and the docker client, are bounded to 30 seconds each.
        $timeouts | Should -Be @(30, 30)
    }

    It 'names a Podman-backed docker provider' {
        $env:DOCKER_HOST = 'unix:///run/user/1000/podman/podman.sock'
        (Get-ModuleWorkstationStatus -Name Vagrant -Target $debian).Provider | Should -BeExactly 'docker via podman'
    }

    It 'needs installation when the docker provider is <Case>' -ForEach @(
        @{ Case = 'missing' }
        @{ Case = 'unreachable' }
    ) {
        if ($Case -eq 'missing') { $applications.Remove('docker') } else { $outcomes['C:/tools/docker.exe'] = 'Failure' }
        $status = Get-ModuleWorkstationStatus -Name Vagrant -Target $windows
        $status.ToolReady | Should -BeTrue
        $status.ProviderReady | Should -BeFalse
        $status.State | Should -BeExactly 'NeedsInstallation'
    }

    It 'rejects an unknown module' {
        { Get-ModuleWorkstationStatus -Name Docker -Target $windows } | Should -Throw
    }
}

Describe 'Get-ModuleWorkstationArtifact' {
    AfterEach { Use-ModuleWorkstationRoot $fixtureRoot }

    It 'selects the pinned Git <Kind> artifact' -ForEach @(
        @{ Kind = 'Windows archive'; Target = 'windows'; File = 'git-2.50.1-x64.zip'; Digest = 'a' }
        @{ Kind = 'source archive'; Target = 'debian'; File = 'git-2.50.1.tar.gz'; Digest = 'b' }
    ) {
        Mock Get-DevelopmentSpecification -ModuleName ModuleWorkstation { $script:specification }
        $host_ = if ($Target -eq 'windows') { $windows } else { $debian }
        $artifact = Get-ModuleWorkstationArtifact -Name Git -Target $host_
        $artifact.File | Should -BeExactly $File
        $artifact.SHA256 | Should -BeExactly ($Digest * 64)
        $artifact.Specification | Should -Be $specification
        Should -Invoke Get-DevelopmentSpecification -ModuleName ModuleWorkstation -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $script:fixtureRoot }
    }

    It 'selects the locked Vagrant <Platform> installer for <Target>' -ForEach @(
        @{ Target = 'windows'; Platform = 'windows' }
        @{ Target = 'debian'; Platform = 'deb' }
        @{ Target = 'ubuntu'; Platform = 'deb' }
        @{ Target = 'fedora'; Platform = 'rpm' }
    ) {
        $lock = Get-Content -LiteralPath ([IO.Path]::Combine($fixtureRoot, 'build', 'vagrant-installers.lock.json')) -Raw | ConvertFrom-Json
        $entry = @($lock.Artifacts | Where-Object { $_.Platform -ceq $Platform -and $_.Architecture -ceq 'x64' })[0]
        $artifact = Get-ModuleWorkstationArtifact -Name Vagrant -Target ([pscustomobject]@{ Id = $Target; Architecture = 'x64' })
        $artifact.Url | Should -BeExactly "https://releases.hashicorp.com/vagrant/$($lock.Version)/$($entry.File)"
        $artifact.SHA256 | Should -BeExactly $entry.SHA256
        $artifact.Specification | Should -BeNullOrEmpty
    }

    It 'keeps an unsupported Vagrant target explicit (<Case>)' -ForEach @(
        @{ Case = 'another distribution'; Id = 'alpine'; Architecture = 'x64' }
        @{ Case = 'an architecture without installer'; Id = 'windows'; Architecture = 'arm64' }
    ) {
        { Get-ModuleWorkstationArtifact -Name Vagrant -Target ([pscustomobject]@{ Id = $Id; Architecture = $Architecture }) } |
            Should -Throw -ExpectedMessage 'UnsupportedVagrantInstallerTarget'
    }

    It 'refuses an unknown distribution even when a lock entry has no platform' {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $lock = @{ SchemaVersion = 1; Version = '2.4.9'; Artifacts = @(@{ Architecture = 'x64'; File = 'v.apk'; SHA256 = 'c' }) }
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'build', 'vagrant-installers.lock.json')) -Text ($lock | ConvertTo-Json -Depth 4)
        Use-ModuleWorkstationRoot $root
        { Get-ModuleWorkstationArtifact -Name Vagrant -Target ([pscustomobject]@{ Id = 'alpine'; Architecture = 'x64' }) } | Should -Throw -ExpectedMessage 'UnsupportedVagrantInstallerTarget'
    }

    It 'rejects a malformed Vagrant lock (<Case>)' -ForEach @(
        @{ Case = 'another schema'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 2; Version = '2.4.9'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'x64'; File = 'v.msi'; SHA256 = 'c' }) } }
        @{ Case = 'another major version'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 1; Version = '3.0.0'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'x64'; File = 'v.msi'; SHA256 = 'c' }) } }
        @{ Case = 'a version with trailing text'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 1; Version = '2.4.9/../x'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'x64'; File = 'v.msi'; SHA256 = 'c' }) } }
        @{ Case = 'duplicate entries'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 1; Version = '2.4.9'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'x64'; File = 'v.msi'; SHA256 = 'c' }, @{ Platform = 'windows'; Architecture = 'x64'; File = 'w.msi'; SHA256 = 'd' }) } }
        @{ Case = 'a differently cased platform'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 1; Version = '2.4.9'; Artifacts = @(@{ Platform = 'Windows'; Architecture = 'x64'; File = 'v.msi'; SHA256 = 'c' }) } }
        @{ Case = 'a differently cased architecture'; Expected = 'UnsupportedVagrantInstallerTarget'; Lock = @{ SchemaVersion = 1; Version = '2.4.9'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'X64'; File = 'v.msi'; SHA256 = 'c' }) } }
        @{ Case = 'a file path'; Expected = 'VagrantInstallerPathInvalid'; Lock = @{ SchemaVersion = 1; Version = '2.4.9'; Artifacts = @(@{ Platform = 'windows'; Architecture = 'x64'; File = '../v.msi'; SHA256 = 'c' }) } }
    ) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'build', 'vagrant-installers.lock.json')) -Text ($Lock | ConvertTo-Json -Depth 4)
        Use-ModuleWorkstationRoot $root
        { Get-ModuleWorkstationArtifact -Name Vagrant -Target $windows } | Should -Throw -ExpectedMessage $Expected
    }
}

Describe 'Module tool download and installation' {
    BeforeEach {
        $script:commands = [Collections.Generic.List[object]]::new()
        $script:exitCode = 0
        Mock Invoke-DevelopmentCommand -ModuleName ModuleWorkstation {
            $script:commands.Add([pscustomobject]@{ FilePath = $FilePath; Arguments = @($Arguments); AllowFailure = [bool]$AllowFailure })
            [pscustomobject]@{ Outcome = 'Success'; ExitCode = $script:exitCode; Lines = @() }
        }
    }

    It 'downloads the selected artifact into the module cache through the checksum gate' {
        Mock Get-DevelopmentArchive -ModuleName DevelopmentWorkstation { "$Url|$Digest|$Destination" }
        $lock = Get-Content -LiteralPath ([IO.Path]::Combine($fixtureRoot, 'build', 'vagrant-installers.lock.json')) -Raw | ConvertFrom-Json
        $entry = @($lock.Artifacts | Where-Object { $_.Platform -ceq 'deb' })[0]
        $result = Save-ModuleWorkstationDownload -Name Vagrant -Target $debian
        $destination = [IO.Path]::Combine((Get-ModuleWorkstationCacheRoot), "Vagrant/downloads/$($entry.File)")
        $result | Should -BeExactly "https://releases.hashicorp.com/vagrant/$($lock.Version)/$($entry.File)|$($entry.SHA256)|$destination"
    }

    It 'installs Git from its pinned specification into the module cache' {
        Mock Get-DevelopmentSpecification -ModuleName ModuleWorkstation { $script:specification }
        Mock Install-DevelopmentGit -ModuleName DevelopmentWorkstation { $script:installedPlan = $Plan }
        $restart = Install-ModuleWorkstationTool -Name Git -Target $debian
        $restart | Should -BeOfType [bool]
        $restart | Should -BeFalse
        $installedPlan.InstallRoot | Should -BeExactly ([IO.Path]::Combine((Get-ModuleWorkstationCacheRoot), 'Git'))
        $installedPlan.Target | Should -Be $debian
        $installedPlan.Specification | Should -Be $specification
        $commands.Count | Should -Be 0
    }

    It 'installs the Windows Vagrant MSI quietly and reports exit code <ExitCode>' -ForEach @(
        @{ ExitCode = 0; Restart = $false }
        @{ ExitCode = 3010; Restart = $true }
    ) {
        Mock Save-ModuleWorkstationDownload -ModuleName ModuleWorkstation { 'C:/cache/vagrant.msi' }
        $script:exitCode = $ExitCode
        Install-ModuleWorkstationTool -Name Vagrant -Target $windows | Should -Be $Restart
        $commands[0].FilePath | Should -BeExactly 'msiexec.exe'
        $commands[0].Arguments | Should -Be @('/i', 'C:/cache/vagrant.msi', '/qn', '/norestart')
        $commands[0].AllowFailure | Should -BeTrue
    }

    It 'fails on any other MSI exit code' {
        Mock Save-ModuleWorkstationDownload -ModuleName ModuleWorkstation { 'C:/cache/vagrant.msi' }
        $script:exitCode = 1603
        { Install-ModuleWorkstationTool -Name Vagrant -Target $windows } | Should -Throw -ExpectedMessage 'VagrantInstallerFailed: 1603'
    }

    It 'installs the Linux package through <Manager> as <User>' -ForEach @(
        @{ Manager = 'apt-get'; User = 'root'; Arguments = @('install', '-y', '--no-install-recommends', '/cache/vagrant.deb') }
        @{ Manager = 'dnf'; User = 'root'; Arguments = @('install', '-y', '/cache/vagrant.deb') }
        @{ Manager = 'apt-get'; User = 'alice'; Arguments = @('install', '-y', '--no-install-recommends', '/cache/vagrant.deb') }
        @{ Manager = 'dnf'; User = 'Root'; Arguments = @('install', '-y', '/cache/vagrant.deb') }
    ) {
        Mock Save-ModuleWorkstationDownload -ModuleName ModuleWorkstation { '/cache/vagrant.deb' }
        Mock Get-ModuleWorkstationUserName -ModuleName ModuleWorkstation { $User }
        $target = if ($Manager -eq 'apt-get') { $debian } else { $fedora }
        Install-ModuleWorkstationTool -Name Vagrant -Target $target | Should -BeExactly $false
        # Only the exact root account installs directly; any other account goes through non-interactive sudo.
        if ($User -ceq 'root') {
            $commands[0].FilePath | Should -BeExactly $Manager
            $commands[0].Arguments | Should -Be $Arguments
        } else {
            $commands[0].FilePath | Should -BeExactly 'sudo'
            $commands[0].Arguments | Should -Be (@('-n', $Manager) + $Arguments)
        }
        $commands[0].AllowFailure | Should -BeFalse
    }

    It 'names the account running the installation' {
        & $script:moduleWorkstation { Get-ModuleWorkstationUserName } | Should -BeExactly ([Environment]::UserName)
    }
}
