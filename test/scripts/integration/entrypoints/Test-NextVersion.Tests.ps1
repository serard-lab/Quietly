#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot),'Test-NextVersion.ps1')
    $root = [IO.Path]::Combine($TestDrive,'workspace')
    $null = New-QuietTestFile -Path ([IO.Path]::Combine($root,'src/Core/src/Quietly/Quietly.psd1')) -Text "@{ModuleVersion='0.2.0'}"
    $git = New-QuietTestFile -Path ([IO.Path]::Combine($root,'src/Git/src/Quietly.Git/Quietly.Git.psd1')) -Text "@{ModuleVersion='0.2.0';RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})}"
    $before = (Get-FileHash -LiteralPath $git).Hash
}

Describe 'Test-NextVersion.ps1' {
    It 'installs and loads the dependent of a lower preview with the real client' {
        $run = Invoke-QuietTestEntryPoint -ScriptPath $entryPoint -Arguments @{Version='0.0.1-preview';WorkspaceRoot=$root;OutputDirectory=[IO.Path]::Combine($TestDrive,'accepted')} -Directory $TestDrive
        $run.Error | Should -BeNullOrEmpty -Because $run.Text
        @($run.Results).Count | Should -Be 1
        $run.Results[0].Dependent | Should -BeExactly 'Quietly.Git'
        $run.Results[0].Minimum | Should -BeExactly '0.0.1'
        $run.Results[0].Installs | Should -BeTrue
        $run.Results[0].Loads | Should -BeTrue
        (Get-FileHash -LiteralPath $git).Hash | Should -BeExactly $before
    }

    It 'fails for a minimum above the version, and leaves no repository registered' {
        $run = Invoke-QuietTestEntryPoint -ScriptPath $entryPoint -Arguments @{Version='0.0.1-preview';Minimum='0.0.2';WorkspaceRoot=$root;OutputDirectory=[IO.Path]::Combine($TestDrive,'refused')} -Directory $TestDrive
        $run.Results[0].Loads | Should -BeFalse
        $run.Error | Should -BeExactly 'NextVersionRefused: Quietly.Git requires Quietly 0.0.2 and refuses 0.0.1-preview'
        $feed = ([uri][IO.Path]::Combine($TestDrive,'refused','feed')).AbsoluteUri
        @(Get-PSResourceRepository | Where-Object { $_.Uri.AbsoluteUri -eq $feed }).Count | Should -Be 0
    }

    It 'previews without writing' {
        $files = @(Get-ChildItem -LiteralPath $root -Recurse -Force).Count
        $run = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Version','0.0.1-preview','-WorkspaceRoot',$root,'-WhatIf')
        $run.ExitCode | Should -Be 0 -Because $run.Error
        $run.Output | Should -Match 'Quietly\.Git \(requires 0\.0\.1\)'
        @(Get-ChildItem -LiteralPath $root -Recurse -Force).Count | Should -Be $files
    }
}
