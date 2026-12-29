#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestShards.psm1')) -DisableNameChecking -ErrorAction Stop

function Resolve-QuietScriptsTestEngine {
    <#
    .SYNOPSIS
    Finds the Quietly Core engine of this checkout that a run can dogfood: {Manifest, Reason}.
    .DESCRIPTION
    Manifest is the Core module manifest when every output its BuildProjects declare passes Test-QuietBuildManifest,
    that is, built from the current sources. Otherwise Manifest is null and Reason says why: a missing, stale or modified
    build never fails the run, it only runs without the engine.
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $relative='src/Core/src/Quietly'
    # Full path: the separators of the relative path become the platform's, for the printed runner line.
    $manifest=[IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,$relative,'Quietly.psd1'))
    try{
        if(![IO.File]::Exists($manifest)){throw 'CoreManifestMissing'}
        $data=Import-PowerShellDataFile -LiteralPath $manifest
        foreach($project in @($data.PrivateData.Quietly.BuildProjects)){
            foreach($output in @($project.Outputs.Values)){$null=Test-QuietBuildManifest $WorkspaceRoot ($relative+'/'+$output)}
        }
        [pscustomobject]@{Manifest=$manifest;Reason=$null}
    }catch{[pscustomobject]@{Manifest=$null;Reason=$_.Exception.Message}}
}

function Invoke-QuietScriptsTestQuietLauncher {
    <#
    .SYNOPSIS
    Launcher of one work item: runs its Pester worker with Invoke-Quietly and relays the tests it parses.
    .DESCRIPTION
    Imports the Core engine the request names, then runs Invoke-QuietScriptsTestWorker in a child pwsh through
    Invoke-Quietly. The -OnOutput callback receives the child's output line by line: a standard output line goes through
    Add-QuietScriptsTestLiveLine on a relay state, and only what it returns reaches this process's standard output, one
    '[<mark>][<blocks> > <test>]' line per test and the 'Tests expected: <n>' announcement; a standard error line goes
    to this process's standard error. The child saves the item's report and status as it does without a launcher.
    When the engine cannot run the child, or its outcome is not Success, the reason goes to standard error, and to
    status.json when the child saved neither a report nor an error of its own.
    .PARAMETER RequestPath
    The item's request.json (New-QuietScriptsTestShardRequest), naming EngineManifest and TimeoutSeconds.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $problem=$null
    try{
        Import-Module $request.EngineManifest -Global -DisableNameChecking -ErrorAction Stop
        $command=Get-QuietScriptsWorkerCommand -ModulePath ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestWorkers.psm1')) -WorkerFunction 'Invoke-QuietScriptsTestWorker' -RequestPath $RequestPath
        # The run's own limit: the engine never stops an item that the run still waits for.
        $result=Invoke-Quietly -Mode Script -AsObject -Context 'scripts-tests' -WorkingDirectory $request.WorkspaceRoot -TimeoutSeconds ([int]$request.TimeoutSeconds) -RecordDelimiter "`n" -MaxRecordBytes 1048576 -Data @{State=(New-QuietScriptsTestRelayState)} -OnOutput {
            param($record,$runtime)
            $line=([string]$record.Text).TrimEnd("`r","`n")
            # PSMutant-Equivalent: -cne -> -ne: the engine names a record's stream stdout, stderr or terminal, in lowercase only.
            if([string]$record.Stream -cne 'stdout'){[Console]::Error.WriteLine($line);return}
            $found=Add-QuietScriptsTestLiveLine -State $runtime.Data.State -Line $line
            if($null -ne $found){[Console]::Out.WriteLine($found)}
        } -OnComplete {
            param($runtime)
            $state=$runtime.Data.State
            [pscustomobject]@{Passed=$state.Passed;Failed=$state.Failed;Skipped=$state.Skipped;Inconclusive=$state.Inconclusive}
        } -FilePath $command.FilePath -ArgumentList $command.ArgumentList
        if([string]$result.Outcome -cne 'Success'){$problem='Invoke-Quietly outcome: '+$result.Outcome}
    }catch{$problem='Quietly launcher: '+$_.Exception.Message}
    if($null -eq $problem){return}
    [Console]::Error.WriteLine($problem)
    $statusPath=[IO.Path]::Combine($request.RunDirectory,'status.json')
    $saved=try{(Get-Content -LiteralPath $statusPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable)['Error']}catch{$null}
    if(![IO.File]::Exists([IO.Path]::Combine($request.RunDirectory,'report.json')) -and [string]::IsNullOrWhiteSpace([string]$saved)){Write-WorkspaceJson $statusPath ([ordered]@{Error=$problem})}
}

Export-ModuleMember -Function Resolve-QuietScriptsTestEngine,Invoke-QuietScriptsTestQuietLauncher
