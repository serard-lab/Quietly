#requires -Version 7.7
Set-StrictMode -Version Latest
# The check registry in a fresh pwsh: an explicit omission is reported as skipped and a check that -WhatIf only previews
# as a preview, never as a success, and an unknown check name is refused. The checks themselves have their own tests.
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

    It 'reports <Check>, which -WhatIf only previews, as Preview and never as Success' -ForEach @(
        @{Check='ScriptAnalyzer'}
        @{Check='ScriptsInventory'}
        @{Check='AgentInstructions'}
    ) {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@($Check);WhatIf=$true} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Results).Count|Should -Be 1
        $run.Results[0].Check|Should -BeExactly $Check
        $run.Results[0].State|Should -BeExactly 'Preview'
        $run.Text|Should -Match ('Summary: '+$Check+' = Preview in \d+(\.\d)? s')
        $run.Text|Should -Not -Match ($Check+' = Success')
    }

    It 'reports a previewed check as Preview when pwsh -File starts the registry, and exits 0' {
        $run=Invoke-QuietTestScript -ScriptPath $script:registry -ArgumentList @('-WorkspaceRoot',$script:root,'-Check','AgentInstructions','-WhatIf') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'Summary: AgentInstructions = Preview in \d+(\.\d)? s'
        $run.Output|Should -Not -Match 'AgentInstructions = Success'
    }

    It 'keeps Success under -WhatIf for a check that still inspects and returns its result' {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@('PowerShellStrictness');WhatIf=$true} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        @($run.Results).Count|Should -Be 1
        $run.Results[0].State|Should -BeExactly 'Success'
        $run.Text|Should -Match 'Summary: PowerShellStrictness = Success in \d+(\.\d)? s'
    }

    It 'still fails under -WhatIf on a check that inspects and finds a violation' {
        $lax=[IO.Path]::Combine($TestDrive,'lax')
        $null=New-QuietTestFile ([IO.Path]::Combine($lax,'build','powershell-hosts.lock.json')) '{"SchemaVersion":1,"StableVersion":"7.7.0","Hosts":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($lax,'scripts','Get-Lax.ps1')) "`$value=1`n"
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$lax;Check=@('PowerShellStrictness');WhatIf=$true} -Directory $TestDrive
        $run.Error|Should -BeLike 'PowerShellStrictnessInvalid: scripts/Get-Lax.ps1:*'
        @($run.Results)|Should -BeNullOrEmpty
        $run.Text|Should -Match 'Summary: PowerShellStrictness = Failed in \d+(\.\d)? s'
        $run.Text|Should -Not -Match 'PowerShellStrictness = (Success|Preview)'
    }

    It 'refuses an unknown check name' {
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$script:root;Check=@('unknown')} -Directory $TestDrive
        $run.Error|Should -Not -BeNullOrEmpty
        @($run.Results)|Should -BeNullOrEmpty
    }
}
