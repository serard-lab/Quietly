#requires -Version 7.7
<#
.SYNOPSIS
Tests owned complex repositories with Core-only human, byte and NUL-record callbacks.
.PARAMETER WorkspaceRoot
Local monorepo supplying the exact built Core.
.PARAMETER RunDirectory
Fresh owned fixture/report location below the current run, retained on failures.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::InputEncoding=$utf8;[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
if(Get-Module Quietly,Quietly.*){throw 'ContaminatedControlledStatusProcess'}
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
foreach($name in @('Status.Aggregation','Status.Execution','Status.Fixtures','Status.Assertions')){. ([IO.Path]::Combine($PSScriptRoot,"$name.ps1"))}
[void][IO.Directory]::CreateDirectory($RunDirectory)
$validation=Test-QuietControlledStatusAssertions
$git=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
$fixtures=New-QuietControlledStatusFixtures -Root ([IO.Path]::Combine($RunDirectory,'fixtures')) -GitPath $git
Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'fixture-manifest.json')) $fixtures
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/TestConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Initialize-QuietTestConfiguration -DatabasePath ([IO.Path]::Combine($RunDirectory,'measurements.sqlite')) -Hosting $(if($env:QUIETLY_EXPECT_ENGINE_MODE){$env:QUIETLY_EXPECT_ENGINE_MODE}else{'Auto'})
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psd1'))
$core=Get-Module Quietly
$expectedPath=[IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psm1'))
if($core.Path -cne $expectedPath -or (Get-Alias quiet).ResolvedCommand.Module.Path -cne $expectedPath){throw 'ControlledStatusCorePathMismatch'}
$observed=[Collections.Generic.List[object]]::new()
try{
    foreach($fixture in $fixtures){
        if((Get-Module Quietly.Git) -or @(Get-QuietHandler).Count){throw 'ControlledStatusBusinessCompanionLoaded'}
        Stop-QuietEngine
        $human=Invoke-QuietStatusComparison -RepositoryPath $fixture.Path -GitPath $git -WarmIterations 3
        $oracle=Get-QuietStatusOracle $fixture.Entries
        $samples=[Collections.Generic.List[object]]::new()
        foreach($mode in @('Bytes','Text')){
            foreach($block in @(1024,16384)){
                $state=@{Hash=[Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256);Bytes=0L;Records=0L;CompleteCalls=0}
                # Text is cut into NUL records by Core; bytes stay whole native blocks, which the callback scans itself.
                $framing=if($mode -eq 'Text'){@{RecordByte=0}}else{@{}}
                try{
                    $result=quiet -AsObject -WorkingDirectory $fixture.Path -TimeoutSeconds 60 -ReadBlockBytes $block -StdOutEncoding ($mode -ceq 'Text' ? 'Utf8' : 'Bytes') @framing -Data $state -OnOutput {
                        param($event,$runtime)
                        if($event.Stream -ne 'stdout'){return}
                        if($event.Kind -eq 'Bytes'){
                            $runtime.Data.Hash.AppendData($event.Bytes);$runtime.Data.Bytes+=$event.ByteCount
                            foreach($value in $event.Bytes){if($value -eq 0){$runtime.Data.Records++}}
                        }else{
                            $bytes=[Text.Encoding]::UTF8.GetBytes($event.Text+[char]0)
                            $runtime.Data.Hash.AppendData($bytes);$runtime.Data.Bytes+=$bytes.Length;$runtime.Data.Records++
                        }
                    } -OnComplete {
                        param($runtime)
                        $runtime.Data.CompleteCalls++
                        [pscustomobject]@{Bytes=$runtime.Data.Bytes;Records=$runtime.Data.Records;CompleteCalls=$runtime.Data.CompleteCalls;SHA256=[Convert]::ToHexString($runtime.Data.Hash.GetHashAndReset())}
                    } -FilePath $git -ArgumentList @('status','--porcelain=v2','-z','--untracked-files=all','--ignored=matching')
                    Assert-QuietControlledStatus $result $oracle
                    $samples.Add(@{Mode=$mode;ReadBlockBytes=$block;Business=$result.Data;Outcome=$result.Outcome;SourceComplete=$result.Completeness.Source;AnalysisComplete=$result.Completeness.Analysis;ElapsedMs=$result.Execution.ElapsedMs;CallbackMs=$result.Execution.CallbackMs})
                }finally{$state.Hash.Dispose()}
            }
        }
        if((Get-Module Quietly.Git) -or @(Get-QuietHandler).Count){throw 'ControlledStatusBusinessCompanionLoaded'}
        $engine=Get-QuietEngine
        if($engine.Engine.RuntimeIdentifier -cne [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier){throw 'ControlledStatusEngineRidMismatch'}
        if($env:QUIETLY_EXPECT_ENGINE_MODE -and $engine.Mode -cne $env:QUIETLY_EXPECT_ENGINE_MODE){throw 'ControlledStatusEngineModeMismatch'}
        $observed.Add(@{Name=$fixture.Name;Oracle=$oracle;Human=$human;Samples=$samples.ToArray();GitModuleLoaded=$false;RegisteredHandlers=0;EngineMode=$engine.Mode;EngineRid=$engine.Engine.RuntimeIdentifier})
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'controlled-status.partial.json')) @{Scenarios=$observed.ToArray();Validation=$validation}
        @{Kind='Progress';Scenario=$fixture.Name;Completed=$observed.Count}|ConvertTo-Json -Compress
    }
    $evidence=[pscustomobject]@{Kind='ControlledGitStatus';Passed=$observed.Count;Failed=0;Scenarios=$observed.ToArray();Validation=$validation;CorePath=$core.Path;GitModuleLoaded=$false;RegisteredHandlers=0;ProcessId=$PID;PowerShellVersion=$PSVersionTable.PSVersion.ToString();RuntimeIdentifier=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier;FixtureRoot=[IO.Path]::Combine($RunDirectory,'fixtures');Limits='Disposable fixtures only; no network or external repositories. Human output is compared with the independent runner; porcelain bytes are predicted from literal fixture states. Source/analysis completeness, exact byte/record counts, digest and one completion are required. Engine sessions restart between scenarios; the managed assembly and filesystem caches may remain warm.'}
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'controlled-status.json')) $evidence
    @{Kind='Result';Evidence=$evidence}|ConvertTo-Json -Depth 20 -Compress
}finally{Stop-QuietEngine}
