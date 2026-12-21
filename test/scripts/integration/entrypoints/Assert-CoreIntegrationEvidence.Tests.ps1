#requires -Version 7.7
Set-StrictMode -Version Latest
# The Core/All evidence gate accepts only complete import, startup and Core-only controlled Git receipts, and names
# the first missing or damaged part. All receipts run through one child pwsh to keep the gate's strict mode isolated.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:gate=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Assert-CoreIntegrationEvidence.ps1')
    $script:harness=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Invoke-Gate.ps1')) @'
param([string]$Gate,[string]$CasesPath)
$outcomes=foreach($summary in @(Get-Content -LiteralPath $CasesPath -Raw|ConvertFrom-Json)){
    try{$null=& $Gate -Summary $summary;'Accepted'}catch{$_.Exception.Message}
}
ConvertTo-Json -InputObject @($outcomes) -Compress
'@
    # One complete receipt; the controlled Git byte/record counts vary with the generator.
    function New-ValidSummary([Random]$Random){
        $scenarios=@(foreach($name in 'unborn','clean','mixed','conflict','detached','linked-worktree','submodule','bulk'){
            $bytes=$Random.Next(0,65536);$records=$Random.Next(0,1024)
            $samples=@(foreach($mode in 'Bytes','Text'){foreach($size in 1024,16384){
                @{Mode=$mode;ReadBlockBytes=$size;Outcome='Success';SourceComplete=$true;AnalysisComplete=$true;Business=@{CompleteCalls=1;SHA256=('A'*64);Bytes=$bytes;Records=$records}}
            }})
            @{Name=$name;GitModuleLoaded=$false;RegisteredHandlers=0;Samples=$samples;Human=@{Samples=@(1,2,3,4)};EngineRid='linux-x64';Oracle=@{SHA256=('A'*64);Bytes=$bytes;Records=$records}}
        })
        $startup=@(foreach($telemetry in $false,$true){foreach($timers in $false,$true){foreach($repeat in 1..7){
            @{TelemetryEnabled=$telemetry;MeasurePhases=$timers;DatabaseCreated=$telemetry;Calls=@(foreach($call in 0..3){
                @{Stage=$(if($call){'WarmCall'}else{'FirstCall'});InvocationMs=20;ExecutionMs=10;NativeMs=8;ResultConstructionMs=1;MetadataProjectionMs=1;SaveRoundTripMs=$(if($telemetry){5}else{$null});QueueWaitMs=1;WriteGateWaitMs=1;ValidationMs=1;WriterPreparationMs=1;SqliteWriteMs=1}
            })}
        }}})
        @{Failed=0
            Performance=@(
                @{Kind='FreshSessionImport';Samples=@(1..14);Iterations=7;Validation=@{MutantsKilled=4}}
                @{Kind='ImportDiagnostics';Count=10;Samples=@(foreach($mode in 'Import','Import','Import','CmdletOperations','PreloadManagement','PreloadUtility','PreloadBoth','Read','Parse','DotSource'){@{Mode=$mode}})}
                @{Kind='FreshProcessStartup';Iterations=7;Samples=$startup}
            )
            Integration=@(@{Kind='ControlledGitStatus';Passed=8;Failed=0;GitModuleLoaded=$false;RegisteredHandlers=0;RuntimeIdentifier='linux-x64';Scenarios=$scenarios;Validation=@{ValidCases=32;DamagedCases=448;Mutations=@(1..5|ForEach-Object {@{State='Killed'}})}})
        }
    }
    function Invoke-Gate([object[]]$Summaries){
        $path=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.json')
        [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $Summaries -Depth 20),[Text.UTF8Encoding]::new($false))
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($gate,$path) -TimeoutSeconds 300
        $run.ExitCode|Should -Be 0 -Because $run.Error
        @(ConvertFrom-Json @($run.Output.Trim() -split '\r?\n')[-1])
    }
    $script:damages=@(
        @{Label='a failed case';Change={param($r)$r.Failed=1};Error='CoreIntegrationEvidenceMissing'}
        @{Label='no performance evidence';Change={param($r)$r.Performance=@()};Error='CoreIntegrationEvidenceMissing'}
        @{Label='no controlled Git evidence';Change={param($r)$r.Integration=@()};Error='CoreIntegrationEvidenceMissing'}
        @{Label='a short import series';Change={param($r)$r.Performance[0].Samples=@(1)};Error='CoreImportEvidenceIncomplete'}
        @{Label='an import series without killed mutants';Change={param($r)$r.Performance[0].Validation.MutantsKilled=3};Error='CoreImportEvidenceIncomplete'}
        @{Label='nine diagnostics';Change={param($r)$r.Performance[1].Count=9};Error='CoreImportDiagnosticsIncomplete'}
        @{Label='an unknown diagnostic mode';Change={param($r)$r.Performance[1].Samples[9].Mode='Unknown'};Error='CoreImportDiagnosticModeMissing'}
        @{Label='no startup samples';Change={param($r)$r.Performance[2].Samples=@()};Error='CoreStartupEvidenceIncomplete'}
        @{Label='a startup arm with six samples';Change={param($r)$r.Performance[2].Samples[0].TelemetryEnabled=$true};Error='CoreStartupArmMissing'}
        @{Label='a database created with telemetry disabled';Change={param($r)$r.Performance[2].Samples[0].DatabaseCreated=$true};Error='CoreStartupCallEvidenceIncomplete'}
        @{Label='two first calls';Change={param($r)$r.Performance[2].Samples[0].Calls[1].Stage='FirstCall'};Error='CoreStartupCallEvidenceIncomplete'}
        @{Label='a missing SQLite timer';Change={param($r)$r.Performance[2].Samples[-1].Calls[0].SqliteWriteMs=$null};Error='CoreStartupTimerMissingOrInvalid'}
        @{Label='a negative queue timer';Change={param($r)$r.Performance[2].Samples[-1].Calls[0].QueueWaitMs=-1};Error='CoreStartupTimerMissingOrInvalid'}
        @{Label='a text timer';Change={param($r)$r.Performance[2].Samples[-1].Calls[0].InvocationMs='20'};Error='CoreStartupTimerMissingOrInvalid'}
        @{Label='storage measured with telemetry disabled';Change={param($r)$r.Performance[2].Samples[0].Calls[0].SaveRoundTripMs=1};Error='CoreStartupDisabledStorageMeasured'}
        @{Label='the Git module loaded';Change={param($r)$r.Integration[0].GitModuleLoaded=$true};Error='CoreControlledStatusIncomplete'}
        @{Label='nine passed scenarios';Change={param($r)$r.Integration[0].Passed=9};Error='CoreControlledStatusIncomplete'}
        @{Label='a registered handler';Change={param($r)$r.Integration[0].RegisteredHandlers=1};Error='CoreControlledStatusIncomplete'}
        @{Label='a renamed scenario';Change={param($r)$r.Integration[0].Scenarios[7].Name='bulky'};Error='CoreControlledScenarioMissing: bulk'}
        @{Label='a scenario with the Git module';Change={param($r)$r.Integration[0].Scenarios[0].GitModuleLoaded=$true};Error='CoreControlledScenarioIncomplete'}
        @{Label='a scenario from another RID';Change={param($r)$r.Integration[0].Scenarios[0].EngineRid='wrong'};Error='CoreControlledScenarioIncomplete'}
        @{Label='three human samples';Change={param($r)$r.Integration[0].Scenarios[0].Human.Samples=@(1,2,3)};Error='CoreControlledScenarioIncomplete'}
        @{Label='an unread block size';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].ReadBlockBytes=2048};Error='CoreControlledTransportMissing'}
        @{Label='an incomplete source';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].SourceComplete=$false};Error='CoreControlledSampleFailed'}
        @{Label='an incomplete analysis';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].AnalysisComplete=$false};Error='CoreControlledSampleFailed'}
        @{Label='a failed outcome';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].Outcome='Failed'};Error='CoreControlledSampleFailed'}
        @{Label='another business hash';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].Business.SHA256=('B'*64)};Error='CoreControlledSampleFailed'}
        @{Label='two complete calls';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].Business.CompleteCalls=2};Error='CoreControlledSampleFailed'}
        @{Label='another byte count';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].Business.Bytes=-1};Error='CoreControlledSampleFailed'}
        @{Label='another record count';Change={param($r)$r.Integration[0].Scenarios[0].Samples[0].Business.Records=-1};Error='CoreControlledSampleFailed'}
        @{Label='a surviving assertion mutant';Change={param($r)$r.Integration[0].Validation.Mutations[0].State='Survived'};Error='CoreControlledAssertionQualificationIncomplete'}
        @{Label='fewer damaged assertion cases';Change={param($r)$r.Integration[0].Validation.DamagedCases=447};Error='CoreControlledAssertionQualificationIncomplete'}
    )
}

Describe 'Assert-CoreIntegrationEvidence.ps1' {
    It 'accepts generated complete receipts and names each damaged part' {
        $random=[Random]::new((Get-QuietTestSeed))
        $valid=@(1..8|ForEach-Object {New-ValidSummary $random})
        $damaged=@(foreach($damage in $damages){
            $receipt=New-ValidSummary $random|ConvertTo-Json -Depth 20|ConvertFrom-Json
            & $damage.Change $receipt
            $receipt
        })
        $outcomes=Invoke-Gate ($valid+$damaged)
        $outcomes|Should -HaveCount ($valid.Count+$damages.Count)
        @($outcomes|Select-Object -First $valid.Count|Sort-Object -Unique)|Should -Be @('Accepted')
        for($index=0;$index -lt $damages.Count;$index++){
            $outcomes[$valid.Count+$index]|Should -BeExactly $damages[$index].Error -Because $damages[$index].Label
        }
    }
}
