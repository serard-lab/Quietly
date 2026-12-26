#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietEngineMutationRunJobs {
    <#
    .SYNOPSIS
    Lists the engine mutation batch jobs of one hosted run: the number, conclusion, start and end of each.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER RunId
    Workflow run identifier.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Repository,[Parameter(Mandatory)][string]$RunId,[Parameter(Mandatory)][scriptblock]$GitHubCommand)
    # A page of whole jobs, with their steps, is larger than the bounded output of the GitHub CLI: jq keeps the fields read here.
    $projection='{jobs: [.jobs[] | {name, conclusion, started_at, completed_at}]}'
    for($page=1;$page -le 20;$page++){
        $text=[string](& $GitHubCommand @('api','--method','GET',"repos/$Repository/actions/runs/$RunId/jobs",'-f','per_page=100','-f',"page=$page",'--jq',$projection))
        $document=try{ConvertFrom-Json -InputObject $text -AsHashtable}catch{$null}
        if($document -isnot [Collections.IDictionary] -or $document['jobs'] -isnot [array]){throw ('EngineMutationRunInvalid: '+$RunId)}
        foreach($job in $document['jobs']){
            if($job['name'] -cnotmatch '\AEngine mutation \(batch (?<Batch>[0-9]+) of [0-9]+\)\z'){continue}
            $batch=[int]$Matches['Batch']
            if(!$job['conclusion'] -or $job['started_at'] -isnot [datetime] -or $job['completed_at'] -isnot [datetime]){throw ('EngineMutationRunUnfinished: '+$RunId)}
            [pscustomobject]@{Batch=$batch;Conclusion=$job['conclusion'];Start=$job['started_at'];End=$job['completed_at']}
        }
        if($document['jobs'].Count -lt 100){return}
    }
    throw ('EngineMutationRunTooLong: '+$RunId)
}

function Compare-QuietEngineMutationRuns {
    <#
    .SYNOPSIS
    Summarizes the times of the engine mutation batches of hosted runs, one object per run, to compare them.
    .DESCRIPTION
    Minutes are those of the whole job of each batch, setup included, to one decimal. LastStart and Elapsed count from
    the start of the first batch, so they show the wait for free runners that the time of the batches does not.
    .PARAMETER RunId
    Finished workflow runs, in the order of the result. An element may hold several identifiers separated by commas.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output. Defaults to the bounded process helper.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9]+(,[0-9]+)*\z')][string[]]$RunId,
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z')][string]$Repository,
        [scriptblock]$GitHubCommand
    )
    if(!$GitHubCommand){$GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $PSScriptRoot gh $arguments}}
    foreach($id in $RunId -split ','){
        $jobs=@(Get-QuietEngineMutationRunJobs -Repository $Repository -RunId $id -GitHubCommand $GitHubCommand)
        if(!$jobs.Count){throw ('EngineMutationRunWithoutBatches: '+$id)}
        $first=($jobs.Start|Measure-Object -Minimum).Minimum
        $minutes=@($jobs|ForEach-Object {($_.End-$_.Start).TotalMinutes})
        $time=$minutes|Measure-Object -Sum -Average -Minimum -Maximum -StandardDeviation
        [pscustomobject]@{
            RunId=$id
            Batches=$jobs.Count
            Failed=@($jobs|Where-Object {$_.Conclusion -cne 'success'}).Count
            Longest=[math]::Round($time.Maximum,1)
            LongestBatch=$jobs[$minutes.IndexOf($time.Maximum)].Batch
            Shortest=[math]::Round($time.Minimum,1)
            Average=[math]::Round($time.Average,1)
            Deviation=[math]::Round($time.StandardDeviation,1)
            Total=[math]::Round($time.Sum,1)
            LastStart=[math]::Round((($jobs.Start|Measure-Object -Maximum).Maximum-$first).TotalMinutes,1)
            Elapsed=[math]::Round((($jobs.End|Measure-Object -Maximum).Maximum-$first).TotalMinutes,1)
        }
    }
}
Export-ModuleMember -Function Compare-QuietEngineMutationRuns
