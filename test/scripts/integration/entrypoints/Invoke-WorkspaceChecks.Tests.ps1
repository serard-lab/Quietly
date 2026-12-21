#requires -Version 7.7
Set-StrictMode -Version Latest
# The check registry in a fresh pwsh: an explicit omission is reported as skipped, never as a success, and an unknown
# check name is refused. The checks themselves have their own tests.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:registry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-WorkspaceChecks.ps1')
    $script:root=[IO.Path]::Combine($TestDrive,'workspace')
    [void][IO.Directory]::CreateDirectory($script:root)
}

Describe 'Invoke-WorkspaceChecks.ps1' {
    It 'reports a selected check that is also skipped as Skipped, without running it' {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@('ScriptShouldProcess');SkipCheck=@('ScriptShouldProcess')} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Results).Count|Should -Be 1
        $run.Results[0].Check|Should -BeExactly 'ScriptShouldProcess'
        $run.Results[0].State|Should -BeExactly 'Skipped'
    }

    It 'reports the seconds each check took, and the total' {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@('AgentInstructions')} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Results).Count|Should -Be 1
        $run.Results[0].State|Should -BeExactly 'Success'
        $run.Results[0].Seconds|Should -BeOfType ([double])
        $run.Results[0].Seconds|Should -BeGreaterOrEqual 0
        $run.Text|Should -Match 'Summary: AgentInstructions = Success in \d+(\.\d)? s'
        $run.Text|Should -Match 'Summary: workspace checks took \d+(\.\d)? s'
    }

    It 'refuses an unknown check name' {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@('unknown')} -Directory $TestDrive
        $run.Error|Should -Not -BeNullOrEmpty
        @($run.Results)|Should -BeNullOrEmpty
    }
}
