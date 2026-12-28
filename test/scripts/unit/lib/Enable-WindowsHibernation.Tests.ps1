#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name Enable-WindowsHibernation
}

Describe 'Invoke-QuietScriptEnableWindowsHibernation' {
    BeforeEach {
        Mock -ModuleName Enable-WindowsHibernation Assert-QuietWindowsHibernationHost {}
        Mock -ModuleName Enable-WindowsHibernation Invoke-QuietWindowsHibernationCommand { 0 }
    }

    It 'enables hibernation and reports success' {
        Invoke-QuietScriptEnableWindowsHibernation -Confirm:$false | Should -BeExactly 'Windows hibernation is enabled.'
        Should -Invoke -ModuleName Enable-WindowsHibernation Invoke-QuietWindowsHibernationCommand -Exactly -Times 1 -ParameterFilter { ($Arguments -join ' ') -ceq '/hibernate on' }
    }

    It 'does not invoke powercfg in preview' {
        Invoke-QuietScriptEnableWindowsHibernation -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Enable-WindowsHibernation Invoke-QuietWindowsHibernationCommand -Exactly -Times 0
    }

    It 'describes the intended operation in the ShouldProcess preview' {
        $command = Get-Command Invoke-QuietScriptEnableWindowsHibernation
        $shouldProcess = $command.ScriptBlock.Ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                $node.Member.Extent.Text -ceq 'ShouldProcess'
        }, $true)

        $shouldProcess | Should -Not -BeNullOrEmpty
        $shouldProcess.Extent.Text | Should -BeExactly "`$PSCmdlet.ShouldProcess('Windows hibernation configuration', 'Enable hibernation')"
    }

    It 'reports a failed powercfg invocation' {
        Mock -ModuleName Enable-WindowsHibernation Invoke-QuietWindowsHibernationCommand { 1 }
        { Invoke-QuietScriptEnableWindowsHibernation -Confirm:$false } | Should -Throw -ExpectedMessage 'WindowsHibernationEnableFailed: powercfg.exe exited with code 1.*'
    }
}

Describe 'Windows Hibernation host and command' {
    It 'refuses a host other than Windows' {
        $module = $script:library
        Invoke-QuietTestAsPlatform -Module $module -Platform Linux -ScriptBlock {
            { & $module { Assert-QuietWindowsHibernationHost } } | Should -Throw -ExpectedMessage 'WindowsHibernationRequiresWindows: this operation is available only on Windows.'
        }
        Invoke-QuietTestAsPlatform -Module $module -Platform Windows -ScriptBlock {
            { & $module { Assert-QuietWindowsHibernationHost } } | Should -Not -Throw
        }
    }

    It 'runs powercfg.exe and returns its exit code last' {
        # The help switch is read-only; elsewhere than Windows the tool is missing, so the call path ends in CommandNotFoundException.
        $call = { @(& ($script:library) { Invoke-QuietWindowsHibernationCommand -Arguments @('/?') -ErrorAction SilentlyContinue }) }
        if ($IsWindows) { @(& $call)[-1] | Should -Be 0 }
        else { $call | Should -Throw -ExceptionType ([Management.Automation.CommandNotFoundException]) }
    }
}
