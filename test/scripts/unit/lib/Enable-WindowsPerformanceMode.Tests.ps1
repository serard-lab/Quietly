#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name Enable-WindowsPerformanceMode
}

Describe 'Invoke-QuietScriptEnableWindowsPerformanceMode' {
    BeforeEach {
        Mock -ModuleName Enable-WindowsPerformanceMode Assert-QuietWindowsPerformanceModeHost {}
        Mock -ModuleName Enable-WindowsPerformanceMode Invoke-QuietWindowsPerformanceModeCommand { 0 }
    }

    It 'activates High performance and reports success' {
        Invoke-QuietScriptEnableWindowsPerformanceMode -Confirm:$false | Should -BeExactly 'Windows High performance power plan is active.'
        Should -Invoke -ModuleName Enable-WindowsPerformanceMode Invoke-QuietWindowsPerformanceModeCommand -Exactly -Times 1 -ParameterFilter { ($Arguments -join ' ') -ceq '/setactive SCHEME_MIN' }
    }

    It 'does not invoke powercfg in preview' {
        Invoke-QuietScriptEnableWindowsPerformanceMode -WhatIf | Should -BeNullOrEmpty
        Should -Invoke -ModuleName Enable-WindowsPerformanceMode Invoke-QuietWindowsPerformanceModeCommand -Exactly -Times 0
    }

    It 'describes the intended operation in the ShouldProcess preview' {
        $command = Get-Command Invoke-QuietScriptEnableWindowsPerformanceMode
        $shouldProcess = $command.ScriptBlock.Ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                $node.Member.Extent.Text -ceq 'ShouldProcess'
        }, $true)

        $shouldProcess | Should -Not -BeNullOrEmpty
        $shouldProcess.Extent.Text | Should -BeExactly "`$PSCmdlet.ShouldProcess('Windows power plan', 'Activate High performance (SCHEME_MIN)')"
    }

    It 'reports a failed powercfg invocation' {
        Mock -ModuleName Enable-WindowsPerformanceMode Invoke-QuietWindowsPerformanceModeCommand { 1 }
        { Invoke-QuietScriptEnableWindowsPerformanceMode -Confirm:$false } | Should -Throw -ExpectedMessage 'WindowsPerformanceModeEnableFailed: powercfg.exe exited with code 1.'
    }
}

Describe 'Windows PerformanceMode host and command' {
    It 'refuses a host other than Windows' {
        $module = $script:library
        Invoke-QuietTestAsPlatform -Module $module -Platform Linux -ScriptBlock {
            { & $module { Assert-QuietWindowsPerformanceModeHost } } | Should -Throw -ExpectedMessage 'WindowsPerformanceModeRequiresWindows: this operation is available only on Windows.'
        }
        Invoke-QuietTestAsPlatform -Module $module -Platform Windows -ScriptBlock {
            { & $module { Assert-QuietWindowsPerformanceModeHost } } | Should -Not -Throw
        }
    }

    It 'runs powercfg.exe and returns its exit code last' {
        # The help switch is read-only; elsewhere than Windows the tool is missing, so the call path ends in CommandNotFoundException.
        $call = { @(& ($script:library) { Invoke-QuietWindowsPerformanceModeCommand -Arguments @('/?') -ErrorAction SilentlyContinue }) }
        if ($IsWindows) { @(& $call)[-1] | Should -Be 0 }
        else { $call | Should -Throw -ExceptionType ([Management.Automation.CommandNotFoundException]) }
    }
}
