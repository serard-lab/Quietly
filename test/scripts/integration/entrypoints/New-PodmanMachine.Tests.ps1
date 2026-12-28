#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'New-PodmanMachine.ps1')
    # No test may reach a real Podman: each run names a podman that does not exist, or fails before calling it.
    function New-Fixture([string]$Template = "[boot]`nsystemd=true`n") {
        $workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace, '.wsl'))
        if ($Template) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, '.wsl', 'podman-machine-default.wsl.conf')) -Text $Template }
        $workspace
    }
    function Get-Entries([string]$Workspace) { @([IO.Directory]::GetFileSystemEntries($Workspace, '*', [IO.SearchOption]::AllDirectories)).Count }
}

Describe 'New-PodmanMachine.ps1' {
    It 'fails without podman <Case>, writing nothing' -ForEach @(@{ Case = 'on a run'; Preview = @() }, @{ Case = 'on a preview'; Preview = @('-WhatIf') }) {
        $workspace = New-Fixture
        $before = Get-Entries $workspace
        $podman = 'quiet-missing-podman-' + [guid]::NewGuid().ToString('N')
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList (@('-Name', 'dev', '-WorkspaceRoot', $workspace, '-Podman', $podman, '-Default') + $Preview) -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match ('PodmanUnavailable: ' + $podman)
        Get-Entries $workspace | Should -Be $before
    }

    It 'fails on an invalid template before calling podman' {
        $workspace = New-Fixture "systemd=true`n"
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Name', 'dev', '-WorkspaceRoot', $workspace, '-Podman', 'quiet-missing-podman') -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match 'WslTemplateInvalid: podman-machine-default\.wsl\.conf: line 1'
    }

    It 'rejects an invalid machine name' {
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Name', 'a b', '-WorkspaceRoot', (New-Fixture), '-Podman', 'quiet-missing-podman') -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Not -Match 'PodmanUnavailable'
    }
}
