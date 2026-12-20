#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
function Start-QuietCiCompanionProcess {
    <#
    .SYNOPSIS
    Starts one companion worker process with inherited streams (adapter replaced by test doubles).
    .PARAMETER Runner
    PowerShell executable.
    .PARAMETER Arguments
    Complete argument vector.
    .PARAMETER WorkingDirectory
    Checkout the worker runs from.
    #>
    param([string]$Runner,[string[]]$Arguments,[string]$WorkingDirectory)
    Start-CiProcess -FilePath $Runner -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -Confirm:$false
}
function Get-QuietCiCompanionRunner {
    <#
    .SYNOPSIS
    Returns the PowerShell executable of this host (adapter: each platform has its own name).
    #>
    [IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
}
function Wait-QuietCiCompanionPoll {
    <#
    .SYNOPSIS
    Pauses between two scheduler passes (adapter replaced by test doubles).
    .PARAMETER Milliseconds
    Length of the pause.
    #>
    param([Parameter(Mandatory)][int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}
function Read-QuietCiCompanionProgress {
    <#
    .SYNOPSIS
    Counts each published terminal case receipt once without opening mutable worker status files.
    .PARAMETER Worker
    Owned worker directory and its per-process receipt/name caches.
    #>
    param([Parameter(Mandatory)]$Worker)
    $directory=[IO.Path]::Combine($Worker.Directory,'core-cases')
    if(Test-Path -LiteralPath $directory){
        foreach($case in Get-ChildItem -LiteralPath $directory -Directory -ErrorAction Stop){
            $path=[IO.Path]::Combine($case.FullName,'case-result.json')
            if($Worker.Receipts.Contains($path) -or !(Test-Path -LiteralPath $path)){continue}
            $receipt=Get-Content -LiteralPath $path -Encoding utf8 -Raw -ErrorAction Stop|ConvertFrom-Json -ErrorAction Stop
            # A receipt may lack a field or be null JSON: strict mode refuses an absent member, so the fields are read by name.
            $name=if($null -ne $receipt){$receipt.PSObject.Properties['Name']?.Value}
            $state=if($null -ne $receipt){$receipt.PSObject.Properties['State']?.Value}
            if($name -isnot [string] -or [string]::IsNullOrWhiteSpace($name) -or $state -cnotin @('Passed','Failed') -or $Worker.CaseStates.ContainsKey($name)){throw ('CompanionCaseReceiptInvalid: '+$Worker.Name)}
            $Worker.CaseStates.Add($name,[string]$state)
            [void]$Worker.Receipts.Add($path)
        }
    }
    # PSMutant-Equivalent: -ceq -> -eq: the loop above stores only the exact literals Passed and Failed, so no stored state differs from them by case.
    $passed=@($Worker.CaseStates.Values|Where-Object {$_ -ceq 'Passed'}).Count
    # PSMutant-Equivalent: -ceq -> -eq: the loop above stores only the exact literals Passed and Failed, so no stored state differs from them by case.
    $failed=@($Worker.CaseStates.Values|Where-Object {$_ -ceq 'Failed'}).Count
    [pscustomobject]@{Passed=$passed;Failed=$failed}
}
function Invoke-QuietCiCompanionWorkers {
    <#
    .SYNOPSIS
    Runs companion suites in bounded isolated processes after the caller has accepted Core.
    .PARAMETER WorkspaceRoot
    Already built checkout, shared read-only by the test processes.
    .PARAMETER RunDirectory
    Parent reports directory; every suite owns a separate child directory and configuration.
    .PARAMETER Selections
    Declared non-Core suites. The caller supplies the accepted Core prerequisite.
    .PARAMETER CoreSummary
    Successful, complete Core result; rejected before any child starts otherwise.
    .PARAMETER ExpectedRuntimeIdentifier
    Required actual host and engine architecture.
    .PARAMETER SkipTty
    Preserves the caller's explicit terminal campaign exclusion.
    .PARAMETER MaxConcurrency
    Maximum simultaneous companion processes; each uses one internal worker.
    .PARAMETER TimeoutSeconds
    Deadline for each owned process tree.
    .PARAMETER OnProgress
    Receives counters from immutable terminal case receipts and exited-worker summaries.
    .PARAMETER WorkerPath
    Explicit worker for owned process fixtures; defaults to Invoke-TestWorker.ps1.
    .PARAMETER WorkerBudget
    Shared test-worker budget divided among admitted companion slots; omitted preserves one internal slot each.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot,[string]$RunDirectory,[object[]]$Selections,[Parameter(Mandatory)]$CoreSummary,
        [string]$ExpectedRuntimeIdentifier,[switch]$SkipTty,
        [ValidateRange(1,32)][int]$MaxConcurrency=2,[ValidateRange(1,7200)][int]$TimeoutSeconds=1800,
        [scriptblock]$OnProgress,[string]$WorkerPath=([IO.Path]::Combine($PSScriptRoot,'../Invoke-TestWorker.ps1')),[ValidateRange(0,32)][int]$WorkerBudget=0)
    if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,'Run isolated companion suites after Core')){return}
    # CoreSummary is mandatory: parameter binding already refuses null.
    # Partial and Incomplete are optional: strict mode refuses an absent property read as a member.
    if(!$CoreSummary.PSObject.Properties['Failed'] -or $CoreSummary.Failed -ne 0 -or $CoreSummary.PSObject.Properties['Partial']?.Value -or $CoreSummary.PSObject.Properties['Incomplete']?.Value){throw 'CompanionFanoutRequiresSuccessfulCompleteCore'}
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($selection in $Selections){
        if($selection.Name -cnotmatch '\A[A-Z][A-Za-z0-9]*\z' -or $selection.Name -ieq 'Core' -or !$names.Add($selection.Name)){throw 'CompanionWorkerSelectionInvalid'}
    }
    if(!$WorkerBudget){$WorkerBudget=[Math]::Max(1,[Math]::Min($MaxConcurrency,$Selections.Count))}
    $MaxConcurrency=[Math]::Min($MaxConcurrency,$WorkerBudget)
    $slots=[Math]::Max(1,[Math]::Min($MaxConcurrency,$Selections.Count))
    # At least one: the slots never exceed MaxConcurrency, which the line above caps at the budget.
    $internalConcurrency=[int][Math]::Floor($WorkerBudget/$slots)
    $pending=[Collections.Generic.Queue[object]]::new()
    foreach($selection in $Selections){$pending.Enqueue($selection)}
    $active=[Collections.Generic.List[object]]::new()
    $completed=[Collections.Generic.List[object]]::new()
    $runner=Get-QuietCiCompanionRunner
    try{
        while($true){
            while($pending.Count -and $active.Count -lt $MaxConcurrency){
                $selection=$pending.Dequeue()
                $directory=[IO.Path]::Combine($RunDirectory,('companions/'+$selection.Name))
                if(Test-Path -LiteralPath $directory){throw 'CompanionWorkerDirectoryExists'}
                [void][IO.Directory]::CreateDirectory($directory)
                # Streams remain inherited: no automatic capture, spool or business-output history.
                $arguments=@('-NoProfile','-File',$WorkerPath,'-WorkspaceRoot',$WorkspaceRoot,'-RunDirectory',$directory,'-Suite',$selection.Name,'-MaxConcurrency',[string]$internalConcurrency)
                if($SkipTty){$arguments+='-SkipTty'}
                if($ExpectedRuntimeIdentifier){$arguments+=@('-ExpectedRuntimeIdentifier',$ExpectedRuntimeIdentifier)}
                $process=Start-QuietCiCompanionProcess -Runner $runner -Arguments $arguments -WorkingDirectory $WorkspaceRoot
                $active.Add([pscustomobject]@{Name=$selection.Name;Directory=$directory;Process=$process;Started=[DateTimeOffset]::UtcNow;Receipts=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);CaseStates=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)})
            }
            foreach($worker in @($active.ToArray())){
                if(([DateTimeOffset]::UtcNow-$worker.Started).TotalSeconds -gt $TimeoutSeconds){throw ('CompanionWorkerTimeout: '+$worker.Name)}
                if(!$worker.Process.HasExited){continue}
                $path=[IO.Path]::Combine($worker.Directory,'summary.json')
                if(!(Test-Path -LiteralPath $path)){throw ('CompanionWorkerSummaryMissing: '+$worker.Name)}
                $summary=Get-Content -LiteralPath $path -Encoding utf8 -Raw|ConvertFrom-Json
                if($worker.Process.ExitCode -ne 0 -or $summary.State.State -cne 'Success' -or $summary.State.Failed -ne 0 -or @($summary.Suites).Count -ne 1){throw ('CompanionWorkerFailed: '+$worker.Name)}
                $completed.Add([pscustomobject]@{Name=$worker.Name;Summary=$summary})
                $worker.Process.Dispose();[void]$active.Remove($worker)
            }
            if($OnProgress){
                $passed=0;$failed=0
                # A completed worker adds no failure: the gate above refuses a summary that reports one.
                foreach($entry in $completed){$passed+=$entry.Summary.State.Passed}
                foreach($worker in $active){
                    $progress=Read-QuietCiCompanionProgress -Worker $worker
                    $passed+=$progress.Passed;$failed+=$progress.Failed
                }
                $null=& $OnProgress $passed $failed
            }
            if(!$pending.Count -and !$active.Count){break}
            Wait-QuietCiCompanionPoll -Milliseconds 100
        }
        # Preserve declarative suite order independently of completion order.
        foreach($selection in $Selections){($completed|Where-Object Name -CEQ $selection.Name).Summary}
    }finally{
        # Kill does nothing for a worker that already exited.
        foreach($worker in $active){try{$worker.Process.Kill($true);$worker.Process.WaitForExit()}finally{$worker.Process.Dispose()}}
    }
}
Export-ModuleMember -Function Invoke-QuietCiCompanionWorkers
