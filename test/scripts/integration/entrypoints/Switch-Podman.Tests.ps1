#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Switch-Podman.ps1')
    # No test may reach a real Podman: each run names a podman that does not exist, or fails before calling it.
    function New-Fixture {
        $workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($workspace)
        $workspace
    }
    function Get-Entries([string]$Workspace) { @([IO.Directory]::GetFileSystemEntries($Workspace, '*', [IO.SearchOption]::AllDirectories)).Count }
}

Describe 'Switch-Podman.ps1' {
    It 'fails without podman <Case>, writing nothing' -ForEach @(@{ Case = 'on a run'; Preview = @() }, @{ Case = 'on a preview'; Preview = @('-WhatIf') }) {
        $workspace = New-Fixture
        $podman = 'quiet-missing-podman-' + [guid]::NewGuid().ToString('N')
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList (@('-Name', 'dev', '-WorkspaceRoot', $workspace, '-Podman', $podman, '-Start', '-Default') + $Preview) -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match ('PodmanUnavailable: ' + $podman)
        Get-Entries $workspace | Should -Be 0
    }

    It 'rejects an invalid machine name' {
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Name', 'a b', '-WorkspaceRoot', (New-Fixture), '-Podman', 'quiet-missing-podman') -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Not -Match 'PodmanUnavailable'
    }
}
