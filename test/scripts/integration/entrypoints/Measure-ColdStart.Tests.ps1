#requires -Version 7.7
#ScriptsImpact: RequiresBuild
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entry = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Measure-ColdStart.ps1')
    $script:manifest = [IO.Path]::Combine((Get-QuietTestWorkspaceRoot), 'src/Core/src/Quietly/Quietly.psd1')
}

Describe 'Measure-ColdStart.ps1 on the built Core module' {
    It 'measures fresh real processes and writes an A/A report of three pairs' {
        $output = [IO.Path]::Combine($TestDrive, 'coldstart live', 'report.json')
        $run = Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-CandidateModule', $manifest, '-Runs', '3', '-Warmup', '0', '-BootstrapResamples', '100', '-OutputPath', $output, '-LogLevel', 'Off') -TimeoutSeconds 600
        $run.ExitCode | Should -Be 0 -Because $run.Error
        $report = [IO.File]::ReadAllText($output, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
        @($report.Pairs) | Should -HaveCount 3
        $report.Counters.'run.succeeded' | Should -Be 6
        $expected = if ($IsWindows) { @([IO.Path]::Combine([Environment]::SystemDirectory, 'cmd.exe'), '/d', '/c', 'exit', '0') } else { @('true') }
        @($report.Parameters.ChildCommand) | Should -BeExactly $expected
        foreach ($pair in $report.Pairs) {
            $pair.Baseline.Import | Should -BeGreaterThan 0
            $pair.Candidate.First | Should -BeGreaterThan 0
            $pair.Candidate.Second | Should -BeGreaterThan 0
        }
    }
}
