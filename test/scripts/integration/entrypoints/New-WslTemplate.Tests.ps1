#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'New-WslTemplate.ps1')
    # The entry point needs no wsl.exe, so it runs on every host against fixture checkouts.
    function New-Fixture([hashtable]$Templates) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root, '.wsl'))
        foreach ($name in $Templates.Keys) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.wsl', $name)) -Text $Templates[$name] }
        $root
    }
}

Describe 'New-WslTemplate.ps1' {
    It 'creates the local template from podman-machine-default' {
        $root = New-Fixture @{ 'podman-machine-default.wsl.conf' = "# shared`n[boot]`nsystemd=true`n" }
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $root, '-Distribution', 'podman-dev') -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'podman-dev'
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($root, '.wsl', 'local', 'podman-dev.wsl.conf'))
        $text | Should -BeLike "# /etc/wsl.conf of the podman-dev distribution.`n*`n`n[[]boot]`nsystemd=true`n"
        $text | Should -Not -Match '# shared'
    }

    It 'previews with -WhatIf and writes nothing' {
        $root = New-Fixture @{ 'podman-machine-default.wsl.conf' = "[boot]`nsystemd=true`n" }
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $root, '-Distribution', 'podman-dev', '-WhatIf') -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'What if: .*Create from \.wsl/podman-machine-default\.wsl\.conf'
        [IO.Directory]::Exists([IO.Path]::Combine($root, '.wsl', 'local')) | Should -BeFalse
    }

    It 'keeps an existing local template and fails without -Force' {
        $root = New-Fixture @{ 'podman-machine-default.wsl.conf' = "[a]`nk=new`n"; 'local/podman-dev.wsl.conf' = "[a]`nk=mine`n" }
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot', $root, '-Distribution', 'podman-dev') -TimeoutSeconds 60
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match 'WslTemplateExists'
        [IO.File]::ReadAllText([IO.Path]::Combine($root, '.wsl', 'local', 'podman-dev.wsl.conf')) | Should -BeExactly "[a]`nk=mine`n"
    }

    It 'completes -From with the templates of -WorkspaceRoot' {
        $root = New-Fixture @{ 'podman-machine-default.wsl.conf' = ''; 'local/podman-dev.wsl.conf' = ''; 'other.wsl.conf' = '' }
        $line = "& '$entryPoint' -WorkspaceRoot '$root' -From podman-"
        @(Get-QuietTestCompletion -Line $line -Directory $TestDrive) | Should -Be @('podman-dev', 'podman-machine-default')
    }
}
