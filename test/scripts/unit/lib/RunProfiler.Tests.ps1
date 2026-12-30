#requires -Version 7.7
Set-StrictMode -Version Latest

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:profiler=Import-QuietTestLibrary -Name 'RunProfiler'
    # A fixture initializer stands in for scripts/Initialize-Profilers.ps1, which would download the pinned tools.
    $script:initializer=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'scripts','Initialize-Profilers.ps1')) @'
[CmdletBinding(SupportsShouldProcess)]
param($OutputDirectory,$Module)
if($PSBoundParameters['Confirm']){throw 'UnexpectedProfilerConfirmation'}
@{ProfilerModulePath=[IO.Path]::Combine($OutputDirectory,$Module+'.psd1')}
'@
    $script:realInitializer=& $script:profiler {$script:ProfilerInitializer}
    & $script:profiler {param($Path) $script:ProfilerInitializer=$Path} $script:initializer

    # The real Profiler returns a Profiler.Trace object; the report selects it by type name.
    if(-not ('Profiler.Trace' -as [type])){
        Add-Type -TypeDefinition 'namespace Profiler { public class Trace { public System.TimeSpan TotalDuration; public object[] Top50SelfDuration; public object[] Top50FunctionSelfDuration; } }'
    }
    # Writes a pinned Profiler manifest whose Trace-Script runs the block and returns Body's result.
    function New-TestProfilerModule {
        param([string]$Body)
        $directory=[IO.Path]::Combine($TestDrive,'profiler-'+[guid]::NewGuid().ToString('N'),'Profiler')
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'Profiler.psm1')) ("function Trace-Script { param([scriptblock]`$ScriptBlock,[switch]`$DisableWarning) `$null=& `$ScriptBlock; $Body }")
        New-QuietTestFile ([IO.Path]::Combine($directory,'Profiler.psd1')) "@{ ModuleVersion = '4.3.0'; RootModule = 'Profiler.psm1'; FunctionsToExport = @('Trace-Script') }"
    }
    function New-TestLogger {
        $logger=[pscustomobject]@{Messages=[Collections.Generic.List[string]]::new();Counters=[Collections.Generic.List[string]]::new()}
        $logger|Add-Member -MemberType ScriptMethod -Name Info -Value {param($Message) $this.Messages.Add($Message)}
        $logger|Add-Member -MemberType ScriptMethod -Name Increment -Value {param($Name) $this.Counters.Add($Name)}
        $logger
    }
}

AfterAll {
    if($script:profiler){& $script:profiler {param($Path) $script:ProfilerInitializer=$Path} $script:realInitializer}
}

Describe 'Invoke-QuietProfiledTestCommand' {
    BeforeEach {
        $script:profiledCall=$null
        $script:doubles=@{'Invoke-RunProfiled'={
            param($ScriptBlock,$OutputDirectory,$Label,$ProfilerModulePath)
            $script:profiledCall=[pscustomobject]@{Label=$Label;ProfilerModulePath=$ProfilerModulePath}
            & $ScriptBlock
            $null=New-Item -Path $OutputDirectory -ItemType Directory -Force
            $path=[IO.Path]::Combine($OutputDirectory,$Label+'.profile.json')
            [IO.File]::WriteAllText($path,'{}',[Text.UTF8Encoding]::new($false))
            $path
        }}
    }

    It 'keeps tests in the tracing process, returns their output, and restores the worker environment' {
        $before=$env:QUIETLY_TEST_CASE_WORKER
        try{
            $env:QUIETLY_TEST_CASE_WORKER='previous-worker'
            Use-QuietTestFunctionDouble -Module $script:profiler -Doubles $script:doubles -Action {
                $script:result=& $script:profiler {Invoke-QuietProfiledTestCommand -TestCommand {"worker=$env:QUIETLY_TEST_CASE_WORKER"; 'summary'} -WorkspaceRoot $TestDrive -RunDirectory $TestDrive -Suite Box}
            }
            $env:QUIETLY_TEST_CASE_WORKER|Should -BeExactly 'previous-worker'
        }finally{$env:QUIETLY_TEST_CASE_WORKER=$before}
        $script:result.Output|Should -BeExactly @('worker=1','summary')
        $script:result.Profiling.State|Should -BeExactly 'Success'
        $script:result.Profiling.Companion|Should -BeExactly 'Box'
        $script:result.Profiling.Report|Should -BeExactly ([IO.Path]::Combine($TestDrive,'profiling','Box.profile.json'))
        $script:profiledCall.Label|Should -BeExactly 'Box'
        $script:profiledCall.ProfilerModulePath|Should -BeExactly ([IO.Path]::Combine($TestDrive,'.cache','profilers','profiler.psd1'))
    }

    It 'requires a written trace before reporting success and restores the worker environment on failure' {
        $missing=@{'Invoke-RunProfiled'={param($ScriptBlock,$OutputDirectory,$Label,$ProfilerModulePath) [IO.Path]::Combine($OutputDirectory,'missing.json')}}
        $before=$env:QUIETLY_TEST_CASE_WORKER
        Use-QuietTestFunctionDouble -Module $script:profiler -Doubles $missing -Action {
            {& $script:profiler {Invoke-QuietProfiledTestCommand -TestCommand {'summary'} -WorkspaceRoot $TestDrive -RunDirectory $TestDrive -Suite Box}} | Should -Throw '*CompanionProfilingReportMissing*'
        }
        $env:QUIETLY_TEST_CASE_WORKER|Should -Be $before
    }
}

Describe 'Invoke-RunProfiled' {
    It 'points to the repository profiler initializer before substituting the fixture' {
        [IO.Path]::GetFullPath($script:realInitializer)|Should -BeExactly ([IO.Path]::Combine((Get-QuietTestScriptsRoot),'Initialize-Profilers.ps1'))
    }

    It 'writes the top lines and functions as a JSON report and logs the run' {
        $long='prefix-'+('x'*250)
        $manifest=New-TestProfilerModule @"
`$row=[pscustomobject]@{File='a.ps1';Line=3;Function='f';Module='m';HitCount=2;SelfDuration=[TimeSpan]::FromTicks(12346);Duration=[TimeSpan]::FromTicks(46789);SelfPercent=37.5;Text='$long'}
`$short=[pscustomobject]@{File='b.ps1';Line=1;Function='g';Module='';HitCount=1;SelfDuration=[TimeSpan]::Zero;Duration=[TimeSpan]::Zero;SelfPercent=0;Text='short'}
'noise'
[Profiler.Trace]::new()
`$trace=[Profiler.Trace]::new();`$trace.TotalDuration=[TimeSpan]::FromTicks(123457);`$trace.Top50SelfDuration=@(`$row,`$short);`$trace.Top50FunctionSelfDuration=@(`$short)
`$trace
"@
        $logger=New-TestLogger
        $output=[IO.Path]::Combine($TestDrive,'reports-'+[guid]::NewGuid().ToString('N'))
        $path=Invoke-RunProfiled -ScriptBlock {'traced'} -OutputDirectory $output -Label 'Box.1' -ProfilerModulePath $manifest -Logger $logger
        $path|Should -BeExactly ([IO.Path]::Combine($output,'Box.1.profile.json'))
        $report=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
        $report.Label|Should -BeExactly 'Box.1'
        $report.ProfilerVersion|Should -BeExactly '4.3.0'
        $report.TotalMs|Should -Be 12.346
        $report.TopLinesBySelfDuration.Count|Should -Be 2
        $report.TopLinesBySelfDuration[0].SelfMs|Should -Be 1.235
        $report.TopLinesBySelfDuration[0].DurationMs|Should -Be 4.679
        $report.TopLinesBySelfDuration[0].Text.Length|Should -Be 200
        $report.TopLinesBySelfDuration[0].Text|Should -BeExactly ($long.Substring(0,199)+'…')
        $report.TopLinesBySelfDuration[1].Text|Should -BeExactly 'short'
        $report.TopFunctionsBySelfDuration[0].Function|Should -BeExactly 'g'
        $logger.Counters|Should -Be @('profiler.runs','profiler.exported')
        $logger.Messages[0]|Should -BeExactly "profiling 'Box.1' with Profiler 4.3.0"
        $logger.Messages[1]|Should -BeExactly "profile written to $path"
        [IO.File]::ReadAllText($path)|Should -MatchExactly '\}\n\z'
        # The logger is optional.
        Invoke-RunProfiled -ScriptBlock {'traced'} -OutputDirectory $output -Label 'Box.2' -ProfilerModulePath $manifest|Should -BeExactly ([IO.Path]::Combine($output,'Box.2.profile.json'))
    }

    It 'keeps a 200-character line text and shortens a longer one to 199 characters and an ellipsis' {
        $rows=& $script:profiler {
            $zero=@{SelfDuration=[TimeSpan]::Zero;Duration=[TimeSpan]::Zero}
            Convert-RunTraceRows @([pscustomobject](@{Text='y'*200}+$zero),[pscustomobject](@{Text='z'*201}+$zero))
        }
        $rows[0].Text|Should -BeExactly ('y'*200)
        $rows[1].Text|Should -BeExactly (('z'*199)+'…')
    }

    It 'refuses <Case> as a label, which names the report file' -ForEach @(
        @{Case='a path';Label='../Box'},@{Case='a space';Label='a b'},@{Case='81 characters';Label='x'*81},@{Case='a trailing newline';Label="Box`n"}
    ) {
        {Invoke-RunProfiled -ScriptBlock {} -OutputDirectory $TestDrive -Label $Label -ProfilerModulePath 'unused.psd1'}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-RunProfiled'
    }

    It 'fails without a trace and counts the failure' {
        $manifest=New-TestProfilerModule "'no trace'"
        $logger=New-TestLogger
        {Invoke-RunProfiled -ScriptBlock {} -OutputDirectory $TestDrive -Label 'Empty' -ProfilerModulePath $manifest -Logger $logger}|Should -Throw '*RunProfilerNoTrace*'
        $logger.Counters|Should -Be @('profiler.runs','profiler.failed')
        {Invoke-RunProfiled -ScriptBlock {} -OutputDirectory $TestDrive -Label 'Empty' -ProfilerModulePath $manifest}|Should -Throw '*RunProfilerNoTrace*'
    }
}

Describe 'Resolve-RunProfilerModule' {
    BeforeAll {
        $newManifest={param([string]$Version,[string]$Root=$TestDrive,[string]$Path='Profiler')
            New-QuietTestFile ([IO.Path]::Combine($Root,'profiler-'+[guid]::NewGuid().ToString('N'),$Path,'Profiler.psd1')) "@{ ModuleVersion = '$Version'; RootModule = 'Profiler.psm1' }"
        }
    }
    BeforeEach {
        $saved=$env:QUIETLY_PROFILER_MODULE
        $env:QUIETLY_PROFILER_MODULE=$null
    }
    AfterEach {
        $env:QUIETLY_PROFILER_MODULE=$saved
    }

    It 'accepts an explicit pinned manifest and returns its full path' {
        $path=& $newManifest '4.3.0'
        $relative=[IO.Path]::GetRelativePath((Get-Location).ProviderPath,$path)
        Resolve-RunProfilerModule -Path $relative|Should -BeExactly $path
    }

    It 'rejects another Profiler version' {
        $path=& $newManifest '4.2.0'
        {Resolve-RunProfilerModule -Path $path}|Should -Throw -ExpectedMessage 'RunProfilerVersionMismatch: expected 4.3.0, found 4.2.0'
    }

    It 'uses QUIETLY_PROFILER_MODULE when no path is given' {
        $env:QUIETLY_PROFILER_MODULE=& $newManifest '4.3.0'
        Resolve-RunProfilerModule|Should -BeExactly $env:QUIETLY_PROFILER_MODULE
    }

    It 'prefers an explicit path over the environment' {
        $env:QUIETLY_PROFILER_MODULE=& $newManifest '4.2.0'
        $explicit=& $newManifest '4.3.0'
        Resolve-RunProfilerModule -Path $explicit|Should -BeExactly $explicit
    }

    It 'explains how to install the profiler when the selected manifest is missing' {
        {Resolve-RunProfilerModule -Path ([IO.Path]::Combine($TestDrive,'missing','Profiler.psd1'))}|Should -Throw -ExpectedMessage 'RunProfilerNotFound: run scripts/Initialize-Profilers.ps1*'
        $env:QUIETLY_PROFILER_MODULE=[IO.Path]::Combine($TestDrive,'also-missing.psd1')
        {Resolve-RunProfilerModule}|Should -Throw -ExpectedMessage 'RunProfilerNotFound*'
    }

    It 'does not accept a directory as the manifest' {
        $directory=[IO.Path]::Combine($TestDrive,'not-a-file-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        {Resolve-RunProfilerModule -Path $directory}|Should -Throw -ExpectedMessage 'RunProfilerNotFound*'
    }

    It 'probes the pinned profilers of the workspace cache' {
        $default=& $script:profiler {$script:ProfilerCache}
        $default|Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot)),'.tmp','profilers'))
        $cache=[IO.Path]::Combine($TestDrive,'cache-'+[guid]::NewGuid().ToString('N'),'profilers')
        try{
            & $script:profiler {param($Path)$script:ProfilerCache=$Path} $cache
            {Resolve-RunProfilerModule}|Should -Throw -ExpectedMessage 'RunProfilerNotFound*'
            # A manifest outside the pinned layout is not the cached tool.
            $null=& $newManifest '4.2.0' $cache 'Profiler'
            {Resolve-RunProfilerModule}|Should -Throw -ExpectedMessage 'RunProfilerNotFound*'
            $pinned=New-QuietTestFile ([IO.Path]::Combine($cache,'pinned','Profiler','Profiler.psd1')) "@{ ModuleVersion = '4.3.0'; RootModule = 'Profiler.psm1' }"
            Resolve-RunProfilerModule|Should -BeExactly $pinned
        }finally{& $script:profiler {param($Path)$script:ProfilerCache=$Path} $default}
    }
}
