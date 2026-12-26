#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
function Invoke-QuietScriptInvokeGitHubRunWorker {
<#
.SYNOPSIS
Read-only GitHub polling worker, with durable success/failure/cancellation/timeout reports.
.PARAMETER RunId
Existing run identifier.
.PARAMETER Repository
GitHub owner/repository.
.PARAMETER WorkspaceRoot
Project workspace to identify in the monitor.
.PARAMETER RunDirectory
Private status and report directory.
#>
[CmdletBinding(SupportsShouldProcess)]param([long]$RunId,[string]$Repository,[string]$WorkspaceRoot,[string]$RunDirectory)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Invoke-GitHubRunWorker.ps1'))),'Execute automation: Invoke-GitHubRunWorker')){return}
# Returns the final state; the entry point turns any state but Success into exit code 1.
Watch-QuietGitHubRun -RunId $RunId -Repository $Repository -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory

}

function Read-QuietGitHubJson {
    <#
    .SYNOPSIS
    Reads only the selected JSON projection through the documented gh API interface.
    .PARAMETER Endpoint
    GitHub API endpoint under the explicitly selected repository.
    .PARAMETER Projection
    jq projection selecting bounded run/job metadata.
    #>
    param([string]$Endpoint,[string]$Projection)
    $state=@{Json=[Text.StringBuilder]::new()}
    $r=Invoke-CiProcess -FilePath gh -ArgumentList @('api',$Endpoint,'--jq',$Projection) -TimeoutSeconds 45 -State $state -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){if($s.Json.Length+$e.Text.Length -gt 131072){throw 'RemoteStatusTooLarge'};[void]$s.Json.Append($e.Text)}}
    if($r.Outcome -ne 'Success'){throw 'GitHubStatusUnavailable'}
    return $state.Json.ToString()|ConvertFrom-Json
}

function Watch-QuietGitHubRun {
    <#
    .SYNOPSIS
    Polls one run until it completes or its deadline passes, saves its jobs, status and summary, and returns the final state.
    .DESCRIPTION
    Never cancels the remote run. A query failure or an oversized answer ends the watch as Crash; the status and the
    summary are written in every case.
    .PARAMETER RunId
    Existing run identifier.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER WorkspaceRoot
    Project workspace to identify in the monitor.
    .PARAMETER RunDirectory
    Private status and report directory.
    .PARAMETER PollMilliseconds
    Delay between two polls of an active run, 10 seconds by default.
    .PARAMETER Minutes
    Deadline from the start of the watch, 358 minutes by default: a run that qualifies Core waits for the engine
    mutation batches, up to 150 minutes each once a runner is free.
    #>
    param([long]$RunId,[string]$Repository,[string]$WorkspaceRoot,[string]$RunDirectory,[ValidateRange(1,600000)][int]$PollMilliseconds=10000,[ValidateRange(0,1440)][int]$Minutes=358)
    $ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
    $state=@{Project='Quietly + Quietly.Git';Task='GitHub CI images and tests';Workspace=$WorkspaceRoot;ProjectDirectory=((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly'));Platform='GitHub';State='Running';ProcessId=$PID;Passed=$null;Failed=$null;StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;Case='Waiting for remote job metadata; test counters unknown';Error=$null;RunId=$RunId;Runs=@()}
    try{
        $deadline=[DateTimeOffset]::UtcNow.AddMinutes($Minutes)
        do{
            $run=Read-QuietGitHubJson "repos/$Repository/actions/runs/$RunId" '{status,conclusion,html_url,head_sha,run_started_at}'
            # GitHub lists at most 100 jobs a page, and a run that qualifies Core has more.
            $jobs=@(for($page=1;;$page++){
                $listed=@(Read-QuietGitHubJson "repos/$Repository/actions/runs/$RunId/jobs?per_page=100&page=$page" '.jobs | map({id,name,status,conclusion,started_at,completed_at,runner_name})')
                $listed
                if($listed.Count -lt 100){break}
            })
            $state.Runs=@($jobs|ForEach-Object {@{Platform=$_.name;State=if($_.conclusion){$_.conclusion}else{$_.status};StartedUtc=$_.started_at;FinishedUtc=$_.completed_at;Identity=[string]$_.id;Runner=$_.runner_name}})
            $state.Case='Run '+$RunId+' | '+$run.status+' | heartbeat; individual test counts remain unknown';$state.Revision=$run.head_sha
            Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'jobs.json')) $jobs
            if($run.status -eq 'completed'){$state.State=switch($run.conclusion){success{'Success'} cancelled{'Cancelled'} timed_out{'Timeout'} default{'Failed'}};break}
            if([DateTimeOffset]::UtcNow -gt $deadline){$state.State='Timeout';$state.Error='Remote run may still be active; it was not cancelled';break}
            Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state
            [void][Threading.Tasks.Task]::Delay($PollMilliseconds).GetAwaiter().GetResult()
        }while($true)
    }catch{$state.State='Crash';$state.Error=$_.Exception.Message}
    finally{$state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state};Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state}
    $state
}

Export-ModuleMember -Function 'Invoke-QuietScriptInvokeGitHubRunWorker'
