#requires -Version 7.7
Set-StrictMode -Version Latest
foreach($library in @('TestCaseMetadata','TestCaseScheduling')){
    $path=[IO.Path]::Combine([IO.Path]::GetFullPath('../../../..',$PSScriptRoot),'scripts/lib/'+$library+'.psm1')
    if(Test-Path -LiteralPath $path){Import-Module $path -ErrorAction Stop}
}
. ([IO.Path]::Combine($PSScriptRoot,'VagrantLine.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'VagrantFuzz.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'VagrantParser.Mutation.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'../../src/Quietly.Vagrant/src/Commands.ps1'))
function Invoke-QuietVagrantTests {
    <#
    .SYNOPSIS
    Runs the Vagrant --machine-readable parser/engine suite: deterministic line cases, the shared
    up/provision engine against the fixture process, and the seeded fuzz campaign.
    .PARAMETER WorkspaceRoot
    Quietly workspace root.
    .PARAMETER OnProgress
    Receives name, state, passed and failed counters.
    #>
    [CmdletBinding()]param([Parameter(Mandatory)][string]$WorkspaceRoot,[scriptblock]$OnProgress,[string]$RunDirectory)
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
    if (!$RunDirectory) { $RunDirectory = [IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'tests'),[guid]::NewGuid().ToString('N')) }
    $root = [IO.Path]::Combine($RunDirectory,'vagrant-fixtures')
    [void][IO.Directory]::CreateDirectory($root)
    $RootDirectory = $root
    $dotnet = (Get-Command dotnet -CommandType Application | Select-Object -First 1).Source
    $fixture = [IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/fixture/Quietly.Fixture.dll')
    $cases = [ordered]@{}
    $lineCases = Get-QuietVagrantLineCases -RootDirectory $root -WorkspaceRoot $WorkspaceRoot
    foreach ($entry in $lineCases.GetEnumerator()) { $cases[$entry.Key] = $entry.Value }
    $fuzzCases = Get-QuietVagrantFuzzCases -RootDirectory $root -WorkspaceRoot $WorkspaceRoot
    foreach ($entry in $fuzzCases.GetEnumerator()) { $cases[$entry.Key] = $entry.Value }
    if ($env:QUIETLY_VAGRANT_PARSER_MUTATION -eq '1') {
        $cases['Vagrant parser PowerShell-source mutants are detected'] = {
            $mutationRoot = [IO.Path]::Combine($root,'mutation-run')
            [void][IO.Directory]::CreateDirectory($mutationRoot)
            $summary = Invoke-QuietVagrantParserMutation -WorkspaceRoot $WorkspaceRoot -RunDirectory $mutationRoot
            Write-WorkspaceJson ([IO.Path]::Combine($mutationRoot,'summary.json')) $summary
            if($env:QUIETLY_CAMPAIGN_REPORT_ROOT){
                [void][IO.Directory]::CreateDirectory($env:QUIETLY_CAMPAIGN_REPORT_ROOT)
                [IO.File]::Copy([IO.Path]::Combine($mutationRoot,'summary.json'),[IO.Path]::Combine($env:QUIETLY_CAMPAIGN_REPORT_ROOT,'vagrant-parser.json'))
            }
            if ($summary.Failed -gt 0) {
                $offenders = ($summary.Cases | Where-Object { $_.Outcome -ne 'Killed' } | ForEach-Object { $_.Name + '=' + $_.Outcome }) -join ', '
                throw "Vagrant parser mutation campaign had survivors/infrastructure failures: $offenders"
            }
        }
    }
    $caseMetadata=@{
        'Vagrant parser PowerShell-source mutants are detected'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState');EnabledWhen='QUIETLY_VAGRANT_PARSER_MUTATION=1'}
        'ConvertFrom-QuietVagrantMachineReadableLine matches the independent oracle on interleaved web/db lines'=@{TestKind='Unit';Dependencies=@()}
        'a ui/info Running provisioner line is recognized as the ProvisionerStarted trigger shape'=@{TestKind='Unit';Dependencies=@()}
        'real provisioner prefixes preserve exact machine identity across generated names and malformed messages'=@{TestKind='Unit';Dependencies=@()}
        'an escaped comma in Vagrant data is correctly un-escaped'=@{TestKind='Unit';Dependencies=@()}
        'a malformed or truncated line is dropped without throwing'=@{TestKind='Unit';Dependencies=@()}
        'Get-QuietVagrantProviderLabel reports docker by default and docker via podman when DOCKER_HOST points at a podman socket'=@{TestKind='Integration';Dependencies=@('ProcessEnvironment')}
        'the Vagrant factory prepares callbacks that emit valid events and set the Ui header and lanes'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState','ProcessEnvironment')}
        'up and provision factories produce the same events and lanes from the same transcript'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        '--no-provision is purely the absence of the trigger line: zero ProvisionerStarted events, no special-casing'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a silent machine keeps its last-written lane entry while another machine keeps advancing'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'registered Vagrant handlers deliver live events through the outer native pipeline and preserve failure visibility'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a value the caller redacts reaches no Vagrant event, lane or result'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'bounded fuzz: random multi-machine --machine-readable transcripts survive arbitrary chunk fragmentation'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'bounded malformed timestamps and missing fields are rejected without partial events'=@{TestKind='Unit';Dependencies=@()}
    }
    $inventory=Get-QuietCompanionTestInventory -ManifestPath ([IO.Path]::Combine($PSScriptRoot,'Quietly.Vagrant.Tests.psd1'))
    Assert-QuietTestCaseMetadata -CaseNames $inventory.CaseNames -Metadata $caseMetadata
    $passed=0;$failed=0;$ttyExcluded=0;$skipped=0;$stoppedAt=$null;$results=[Collections.Generic.List[object]]::new()
    $selected=[Collections.Generic.List[string]]::new()
    $activeMetadata=Get-QuietActiveCaseMetadata -Metadata $caseMetadata
    Assert-QuietTestCaseMetadata -CaseNames @($cases.Keys) -Metadata $activeMetadata
    $pattern=$env:QUIETLY_TEST_CASE;$stopOnFirst=$env:QUIETLY_TEST_STOP_ON_FIRST_FAILURE -ceq '1'
    foreach($name in $cases.Keys){
        if($env:QUIETLY_TEST_SKIP_TTY -ceq '1' -and $name -clike 'PTY *'){$ttyExcluded++;continue}
        if($pattern -and $name -notlike $pattern){$skipped++;continue}
        $selected.Add($name)
    }
    $policy=Get-QuietTestExecutionPolicy -ManifestPath $inventory.ManifestPath -CaseNames $inventory.CaseNames
    $budget=1
    if($env:QUIETLY_TEST_MAX_CONCURRENCY -and (![int]::TryParse($env:QUIETLY_TEST_MAX_CONCURRENCY,[ref]$budget) -or $budget -lt 1 -or $budget -gt 32)){throw 'TestMaxConcurrencyInvalid'}
    $plan=Get-QuietTestExecutionPlan -CaseNames $selected.ToArray() -Policy $policy -MaxConcurrency $budget
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'vagrant-execution-plan.json')) $plan
    $batches=[Collections.Generic.List[object]]::new()
    foreach($stage in $plan.Stages){
        if($stoppedAt){$skipped+=$stage.Cases.Count;continue}
        if($stage.Mode -ceq 'IsolatedProcess' -and $env:QUIETLY_TEST_CASE_WORKER -cne '1'){
            $counts=@{Passed=$passed;Failed=$failed}
            $batch=Invoke-QuietTestCaseWorkers -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Cases $stage.Cases.ToArray() -SuiteName 'Vagrant' -MaxConcurrency $plan.MaxConcurrency -StopOnFirstFailure:$stopOnFirst -SkipTty:($env:QUIETLY_TEST_SKIP_TTY -ceq '1') -ExpectedRuntimeIdentifier $env:QUIETLY_TEST_EXPECT_RID -OnCase {
                param($name,$caseState,$caseResult)
                if($caseState -ceq 'Passed'){$counts.Passed++}elseif($caseState -ceq 'Failed'){$counts.Failed++}
                if($OnProgress){& $OnProgress ('['+$caseMetadata[$name].TestKind+'] '+$name) $caseState $counts.Passed $counts.Failed $caseResult.PSObject.Properties['Error']?.Value}
            }
            $passed=$counts.Passed;$failed=$counts.Failed;$skipped+=$batch.NotStarted.Count;$batches.Add($batch)
            foreach($item in $batch.Cases){
                $item|Add-Member NoteProperty TestKind $caseMetadata[$item.Name].TestKind
                $item|Add-Member NoteProperty Dependencies @($caseMetadata[$item.Name].Dependencies)
                $results.Add($item)
            }
            if($stopOnFirst -and @($batch.Cases|Where-Object State -CEQ Failed).Count){$stoppedAt='Stopped after an observed failure'}
            continue
        }
        foreach($planned in $stage.Cases){
            if($stoppedAt){$skipped++;continue}
            $name=$planned.Name;$metadata=$caseMetadata[$name];$progressName='['+$metadata.TestKind+'] '+$name
            if($OnProgress){& $OnProgress $progressName 'Running' $passed $failed}
            $failure=$null
            try{$null=& $cases[$name];$passed++;$state='Passed'}catch{$failed++;$state='Failed';$failure=$_.Exception.Message}
            $results.Add([pscustomobject]@{Name=$name;State=$state;Error=$failure;TestKind=$metadata.TestKind;Dependencies=@($metadata.Dependencies);ExecutionMode=$planned.Mode})
            if($OnProgress){& $OnProgress $progressName $state $passed $failed $failure}
            if($state -ceq 'Failed' -and $stopOnFirst){$stoppedAt='Stopped after an observed failure'}
        }
    }
    $transcriptsComplete=@($results|Where-Object {$_.Name -ceq 'bounded fuzz: random multi-machine --machine-readable transcripts survive arbitrary chunk fragmentation' -and $_.State -ceq 'Passed'}).Count -eq 1
    $malformedComplete=@($results|Where-Object {$_.Name -ceq 'bounded malformed timestamps and missing fields are rejected without partial events' -and $_.State -ceq 'Passed'}).Count -eq 1
    [pscustomobject]@{ Project='Quietly.Vagrant';Passed=$passed;Failed=$failed;Partial=[bool]$pattern;Incomplete=[bool]$stoppedAt;StoppedAt=$stoppedAt;Skipped=$skipped;TtyExcluded=$ttyExcluded;Cases=$results.ToArray();FixtureDirectory=$root;Seed=20261108;FragmentedTranscripts=if($transcriptsComplete){200}else{$null};MalformedInputs=if($malformedComplete){800}else{$null};ExecutionPlan=$plan;ParallelBatches=$batches.ToArray()}
}
Export-ModuleMember -Function Invoke-QuietVagrantTests
