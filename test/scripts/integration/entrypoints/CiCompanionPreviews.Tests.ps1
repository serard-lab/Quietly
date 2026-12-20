#requires -Version 7.7
# Runs the companion entry points under WhatIf in a child pwsh against a checkout that does not exist: a preview
# reads nothing it would have to create and leaves no file behind.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:scripts=Get-QuietTestScriptsRoot
}

Describe 'Companion entry point previews' {
    It 'previews <Script> without creating the checkout' -ForEach @(
        @{Script='Initialize-CiCompanions.ps1';Arguments=@('-OutputPath','<missing>/output.txt')}
        @{Script='New-CiSuiteImage.ps1';Arguments=@('-RuntimeIdentifier','linux-arm64')}
    ) {
        $missing=[IO.Path]::Combine($TestDrive,'absent-'+[guid]::NewGuid().ToString('N'))
        $list=@('-WorkspaceRoot',$missing)+@($Arguments|ForEach-Object {$_.Replace('<missing>',$missing)})+@('-WhatIf')
        $result=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine($script:scripts,$Script)) -ArgumentList $list -TimeoutSeconds 120
        $result.TimedOut|Should -BeFalse
        $result.ExitCode|Should -Be 0 -Because $result.Error
        [IO.Directory]::Exists($missing)|Should -BeFalse
    }
}
