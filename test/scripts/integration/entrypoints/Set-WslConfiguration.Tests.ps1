#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Set-WslConfiguration.ps1')
    # The Windows scope needs no wsl.exe, so the entry point runs on every host against fixture folders.
    function New-Fixture([string]$Template) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $workspace = [IO.Path]::Combine($root, 'workspace')
        $profileDirectory = [IO.Path]::Combine($root, 'profile')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace, '.wsl'))
        [void][IO.Directory]::CreateDirectory($profileDirectory)
        if ($Template) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, '.wsl', 'wsl.conf.tpl')) -Text $Template }
        [pscustomobject]@{ Workspace = $workspace; Profile = $profileDirectory; Target = [IO.Path]::Combine($profileDirectory, '.wslconfig') }
    }
}

Describe 'Set-WslConfiguration.ps1' {
    It 'creates .wslconfig from the template' {
        $fixture = New-Fixture "[wsl2]`nmemory=8GB`n"
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $fixture.Workspace, '-Scope', 'Windows', '-UserProfile', $fixture.Profile) -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'Created'
        $result.Output | Should -Match 'wsl\.exe --shutdown'
        [IO.File]::ReadAllText($fixture.Target) | Should -BeExactly "[wsl2]`nmemory=8GB`n"
    }

    It 'previews with -WhatIf and writes nothing' {
        $fixture = New-Fixture "[wsl2]`nmemory=8GB`n"
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $fixture.Workspace, '-Scope', 'Windows', '-UserProfile', $fixture.Profile, '-WhatIf') -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'What if: .*Create from'
        @([IO.Directory]::GetFileSystemEntries($fixture.Profile)).Count | Should -Be 0
    }

    It 'completes -Distribution with the distribution templates of -WorkspaceRoot' {
        $fixture = New-Fixture ''
        foreach ($name in 'podman-dev', 'podman-machine-default', 'other') { $null = New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Workspace, '.wsl', $name + '.wsl.conf')) -Text '' }
        $line = "& '$entryPoint' -WorkspaceRoot '$($fixture.Workspace)' -Distribution podman-"
        @(Get-QuietTestCompletion -Line $line -Directory $TestDrive) | Should -Be @('podman-dev', 'podman-machine-default')
    }

    It 'fails without a Windows template' {
        $fixture = New-Fixture ''
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $fixture.Workspace, '-Scope', 'Windows', '-UserProfile', $fixture.Profile) -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match 'WslTemplateMissing: wsl\.conf\.tpl'
        @([IO.Directory]::GetFileSystemEntries($fixture.Profile)).Count | Should -Be 0
    }
}
