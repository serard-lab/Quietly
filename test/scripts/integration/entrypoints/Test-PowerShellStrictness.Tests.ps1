#requires -Version 7.7
# Runs the real entry point, and its Invoke-WorkspaceChecks.ps1 registry entry, in a child pwsh on fixture workspaces:
# it reports success, fails with the coded error, still inspects under WhatIf and never writes to the workspace it checks.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Test-PowerShellStrictness.ps1')
    $script:strict="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$value=1`nWrite-Output `$value`n"
    $script:newWorkspace={
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) '{"SchemaVersion":1,"StableVersion":"7.7.0","Hosts":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','M.psm1')) $script:strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Thing.ps1')) $script:strict
        $root
    }
    # Every file of a tree with its hash, to prove that a run wrote nothing.
    $script:snapshot={
        param([string]$Root)
        @([IO.Directory]::EnumerateFiles($Root,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object {$_+' '+(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash}) -join "`n"
    }
    $script:run={
        param([hashtable]$Arguments)
        Invoke-QuietTestEntryPoint -ScriptPath $script:entry -Arguments $Arguments -Directory $TestDrive -TimeoutSeconds 300
    }
}

Describe 'Test-PowerShellStrictness.ps1' {
    It 'reports success on a strict workspace and writes nothing' {
        $root=& $script:newWorkspace
        $before=& $script:snapshot $root
        $outcome=& $script:run @{WorkspaceRoot=$root}
        $outcome.Error|Should -BeNullOrEmpty -Because $outcome.Text
        $outcome.Results.Count|Should -Be 1
        $outcome.Results[0].Check|Should -BeExactly 'PowerShellStrictness'
        $outcome.Results[0].Files|Should -Be 2
        $outcome.Results[0].LatestVersion|Should -BeExactly '7.7'
        $outcome.Results[0].State|Should -BeExactly 'Success'
        & $script:snapshot $root|Should -BeExactly $before
    }

    It 'fails with the coded error that lists every violation' {
        $root=& $script:newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Lax.ps1')) "#requires -Version 7.6`n`$value=1`n"
        $outcome=& $script:run @{WorkspaceRoot=$root}
        $outcome.Results.Count|Should -Be 0
        $outcome.Error|Should -BeExactly 'PowerShellStrictnessInvalid: scripts/Get-Lax.ps1: RequiresVersionOutdated 7.6 < 7.7; scripts/Get-Lax.ps1: StrictModeMissing'
    }

    It 'fails when the lock is missing beside src' {
        $root=& $script:newWorkspace
        [IO.File]::Delete([IO.Path]::Combine($root,'build','powershell-hosts.lock.json'))
        (& $script:run @{WorkspaceRoot=$root}).Error|Should -BeExactly 'PowerShellStrictnessLockMissing'
    }

    It 'still inspects under WhatIf, so that a commit preview never passes unchecked, and writes nothing' {
        $root=& $script:newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Lax.ps1')) "`$value=1`n"
        $before=& $script:snapshot $root
        $outcome=& $script:run @{WorkspaceRoot=$root;WhatIf=$true}
        $outcome.Results.Count|Should -Be 0
        $outcome.Error|Should -BeExactly 'PowerShellStrictnessInvalid: scripts/Get-Lax.ps1: RequiresVersionMissing; scripts/Get-Lax.ps1: StrictModeMissing'
        & $script:snapshot $root|Should -BeExactly $before
    }

    It 'holds its own sources to the rule, against the lock of this checkout' {
        $null=Import-QuietTestLibrary -Name 'PowerShellStrictness'
        $root=Get-QuietTestWorkspaceRoot
        $latest=Get-QuietPowerShellLatestVersion -WorkspaceRoot $root
        foreach($path in @('Test-PowerShellStrictness.ps1','Sync-PowerShellStrictness.ps1','lib/PowerShellStrictness.psm1')){
            $text=[IO.File]::ReadAllText([IO.Path]::Combine((Get-QuietTestScriptsRoot),$path),[Text.UTF8Encoding]::new($false,$true))
            $violations=Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest
            ($violations -join '; ')|Should -BeExactly '' -Because $path
        }
    }
}

Describe 'Invoke-WorkspaceChecks.ps1 -Check PowerShellStrictness' {
    BeforeAll {
        $script:registry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-WorkspaceChecks.ps1')
    }

    It 'runs the registered check and reports its success' {
        $root=& $script:newWorkspace
        $run=Invoke-QuietTestScript -ScriptPath $script:registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','PowerShellStrictness') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'Summary: PowerShellStrictness = Success'
    }

    It 'fails the registry on a violation' {
        $root=& $script:newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Lax.ps1')) "`$value=1`n"
        $run=Invoke-QuietTestScript -ScriptPath $script:registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','PowerShellStrictness') -TimeoutSeconds 120
        $run.ExitCode|Should -Not -Be 0
        $run.Output|Should -Match 'Workspace check failed: PowerShellStrictness; PowerShellStrictnessInvalid: scripts/Get-Lax\.ps1: RequiresVersionMissing'
    }

    It 'reports an explicit skip instead of a success' {
        $root=& $script:newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Lax.ps1')) "`$value=1`n"
        $run=Invoke-QuietTestScript -ScriptPath $script:registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','PowerShellStrictness','-SkipCheck','PowerShellStrictness') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'Skipped'
        $run.Output|Should -Not -Match 'PowerShellStrictness = Success'
    }
}
