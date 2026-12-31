#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot),'Set-QuietCoreDependency.ps1')
    $root = [IO.Path]::Combine($TestDrive,'workspace')
    $core = [IO.Path]::Combine($root,'src/Core/src/Quietly/Quietly.psd1')
    $git = [IO.Path]::Combine($root,'src/Git/src/Quietly.Git/Quietly.Git.psd1')
    $vagrant = [IO.Path]::Combine($root,'src/Vagrant/src/Quietly.Vagrant/Quietly.Vagrant.psd1')
    $dependent = "@{ModuleVersion='0.2.0';RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})}"
}

Describe 'Set-QuietCoreDependency.ps1' {
    BeforeEach {
        $null = New-QuietTestFile -Path $core -Text "@{ModuleVersion='0.2.0'}"
        $null = New-QuietTestFile -Path $git -Text $dependent
        $null = New-QuietTestFile -Path $vagrant -Text $dependent
    }

    It 'declares the minimum of one module and leaves the others alone' {
        $run = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot',$root,'-Module','Git','-CoreVersion','0.0.1')
        $run.ExitCode | Should -Be 0 -Because $run.Error
        (Import-PowerShellDataFile -LiteralPath $git).RequiredModules[0].ModuleVersion | Should -BeExactly '0.0.1'
        [IO.File]::ReadAllText($vagrant) | Should -BeExactly $dependent
        @(Get-ChildItem -LiteralPath $root -Recurse -File).Count | Should -Be 3
    }

    It 'reports an unchanged minimum without asking to write' {
        $run = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot',$root,'-Module','Git','-CoreVersion','0.2.0','-WhatIf')
        $run.ExitCode | Should -Be 0 -Because $run.Error
        $run.Output | Should -Not -Match 'What if'
        # A Linux host colours the property names even in a redirected output.
        ($run.Output -replace '\x1b\[[0-9;]*m','') | Should -Match 'Updated\s+: False'
    }

    It 'previews without writing' {
        $run = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot',$root,'-Module','Vagrant','-CoreVersion','0.0.1','-WhatIf')
        $run.ExitCode | Should -Be 0 -Because $run.Error
        $run.Output | Should -Match 'Require Quietly 0\.0\.1'
        [IO.File]::ReadAllText($vagrant) | Should -BeExactly $dependent
        @(Get-ChildItem -LiteralPath $root -Recurse -File).Count | Should -Be 3
    }

    It 'fails with its code for a minimum above Core' {
        $run = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-WorkspaceRoot',$root,'-Module','Git','-CoreVersion','0.3.0')
        $run.ExitCode | Should -Not -Be 0
        $run.Error | Should -Match 'CoreDependencyAboveCore'
        [IO.File]::ReadAllText($git) | Should -BeExactly $dependent
    }
}
