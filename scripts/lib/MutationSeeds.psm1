#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop

function Read-QuietMutationSeedPage {
    <#
    .SYNOPSIS
    Parses one page of a GitHub listing and returns its array of entries.
    .PARAMETER Text
    Output of the GitHub CLI.
    .PARAMETER Collection
    Name of the array property of the page, such as artifacts or workflow_runs.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Collection)
    try{$document=ConvertFrom-Json -InputObject $Text -Depth 8 -DateKind String -NoEnumerate -ErrorAction Stop}catch{throw 'MutationSeedListingInvalid'}
    if($document -isnot [Management.Automation.PSCustomObject] -or !$document.PSObject.Properties[$Collection]){throw 'MutationSeedListingInvalid'}
    $entries=$document.PSObject.Properties[$Collection].Value
    if($entries -isnot [array]){throw 'MutationSeedListingInvalid'}
    # The comma keeps the array whole, even an empty one or one of a single entry.
    ,$entries
}

function ConvertFrom-QuietMutationSeedArtifact {
    <#
    .SYNOPSIS
    Checks one artifact of a GitHub listing and returns its id, name, size, expiry, creation and run.
    .DESCRIPTION
    Run is null when the artifact names no run. A run's head branch and head repository may be null: such a run matches
    no branch and no repository, so Find-QuietMutationSeed never trusts its artifact as a seed.
    .PARAMETER Entry
    One parsed entry of an artifacts array.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Entry)
    if($Entry -isnot [Management.Automation.PSCustomObject]){throw 'MutationSeedListingInvalid'}
    # A field may be absent: strict mode refuses an absent member, so fields are read by name and fail the typed checks.
    $field={param($Object,[string]$Name) $Object.PSObject.Properties[$Name]?.Value}
    $id=& $field $Entry 'id';$name=& $field $Entry 'name';$bytes=& $field $Entry 'size_in_bytes';$expired=& $field $Entry 'expired';$created=& $field $Entry 'created_at'
    if($id -isnot [long] -or $id -lt 1 -or $name -isnot [string] -or $bytes -isnot [long] -or $bytes -lt 0 -or $expired -isnot [bool]){throw 'MutationSeedListingInvalid'}
    $moment=[datetimeoffset]::MinValue
    if($created -isnot [string] -or $created -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z' -or ![datetimeoffset]::TryParse($created,[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$moment)){throw 'MutationSeedListingInvalid'}
    $run=$null
    $workflowRun=& $field $Entry 'workflow_run'
    if($null -ne $workflowRun){
        # A run that is not an object has no id member, so the id check refuses it.
        $runId=& $field $workflowRun 'id';$branch=& $field $workflowRun 'head_branch';$head=& $field $workflowRun 'head_repository_id'
        if($runId -isnot [long] -or $runId -lt 1 -or ($null -ne $branch -and $branch -isnot [string]) -or ($null -ne $head -and $head -isnot [long])){throw 'MutationSeedListingInvalid'}
        $run=[pscustomobject]@{Id=$runId;Branch=$branch;HeadRepositoryId=$head}
    }
    [pscustomobject]@{Id=$id;Name=$name;Bytes=$bytes;Expired=$expired;Created=$moment;Run=$run}
}

function Find-QuietMutationSeed {
    <#
    .SYNOPSIS
    Returns the newest script mutation seed artifact that a run may restore, or nothing.
    .DESCRIPTION
    A seed is the report directory a script mutation batch uploads after its campaign, under one name per batch. A run
    may restore the seed of an earlier run of its own branch and head repository, or of a trusted branch of this
    repository: the same scopes in which it could restore a GitHub Actions cache. Its own branch comes first, then the
    newest, then the higher artifact id. An expired seed is never returned.
    .PARAMETER Repository
    GitHub owner/repository that runs the workflow.
    .PARAMETER Name
    Exact artifact name of the batch's seed.
    .PARAMETER RepositoryId
    Id of that repository.
    .PARAMETER HeadRepositoryId
    Id of the repository the code of the run comes from: the head of a pull request, else the repository itself.
    .PARAMETER Branch
    Branch of the run: the head branch of a pull request, else the branch or tag the run is for.
    .PARAMETER TrustedBranch
    Branches of the repository whose seeds the run may also restore, such as the base branch of a pull request and the
    default branch. Empty names are ignored.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output. Defaults to the bounded process helper.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z')][string]$Repository,
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+\z')][string]$Name,
        [Parameter(Mandatory)][ValidateRange('Positive')][long]$RepositoryId,
        [Parameter(Mandatory)][ValidateRange('Positive')][long]$HeadRepositoryId,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Branch,
        [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$TrustedBranch=@(),
        [scriptblock]$GitHubCommand
    )
    if(!$GitHubCommand){$GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $PSScriptRoot gh $arguments}}
    $trusted=[string[]]@($TrustedBranch|Where-Object {$_})
    $accepted=[Collections.Generic.List[object]]::new()
    # One bounded request per page of 100. Twenty pages hold the seeds of 2000 runs, past any retention of this name.
    for($page=1;$page -le 20;$page++){
        $artifacts=Read-QuietMutationSeedPage -Text (& $GitHubCommand @('api','--method','GET',"repos/$Repository/actions/artifacts",'-f',"name=$Name",'-f','per_page=100','-f',"page=$page")) -Collection 'artifacts'
        foreach($entry in $artifacts){
            $artifact=ConvertFrom-QuietMutationSeedArtifact -Entry $entry
            # The filter is applied by GitHub. Another artifact is never restored on the word of that filter alone.
            if($artifact.Name -cne $Name){throw 'MutationSeedListingUnfiltered'}
            if($artifact.Expired -or !$artifact.Run){continue}
            $run=$artifact.Run
            $own=$run.HeadRepositoryId -eq $HeadRepositoryId -and $run.Branch -ceq $Branch
            # A fork may name a branch like a trusted one: only this repository's own branches are trusted.
            if(!$own -and !($run.HeadRepositoryId -eq $RepositoryId -and $run.Branch -cin $trusted)){continue}
            $accepted.Add([pscustomobject]@{Id=$artifact.Id;RunId=$run.Id;Branch=$run.Branch;Created=$artifact.Created;Own=$own})
        }
        if($artifacts.Count -lt 100){return $accepted|Sort-Object -Stable -Descending -Property Own,Created,Id|Select-Object -First 1}
    }
    throw 'MutationSeedListingTooLong'
}

function Get-QuietMutationSeedRuns {
    <#
    .SYNOPSIS
    Lists the ids of the pull request runs of one branch whose code came from this repository.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER Branch
    Head branch of the pull request.
    .PARAMETER RepositoryId
    Id of that repository: a run of a fork's branch of the same name is left out.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Repository,[Parameter(Mandatory)][string]$Branch,[Parameter(Mandatory)][long]$RepositoryId,[Parameter(Mandatory)][scriptblock]$GitHubCommand)
    # A full page of runs is larger than the bounded output of the GitHub CLI: jq keeps the four fields read here. The
    # spaces make every caller quote the expression, so no shell reads its | as a pipe.
    $projection='{workflow_runs: [.workflow_runs[] | {id, head_branch, event, head_repository_id: .head_repository.id}]}'
    $seen=[Collections.Generic.HashSet[long]]::new()
    for($page=1;$page -le 20;$page++){
        $runs=Read-QuietMutationSeedPage -Text (& $GitHubCommand @('api','--method','GET',"repos/$Repository/actions/runs",'-f',"branch=$Branch",'-f','event=pull_request','-f','per_page=100','-f',"page=$page",'--jq',$projection)) -Collection 'workflow_runs'
        foreach($run in $runs){
            if($run -isnot [Management.Automation.PSCustomObject]){throw 'MutationSeedListingInvalid'}
            $id=$run.PSObject.Properties['id']?.Value;$head=$run.PSObject.Properties['head_repository_id']?.Value
            if($id -isnot [long] -or $id -lt 1 -or ($null -ne $head -and $head -isnot [long])){throw 'MutationSeedListingInvalid'}
            # Both filters are applied by GitHub. A run of another branch or event is never cleaned on their word alone.
            if($run.PSObject.Properties['head_branch']?.Value -cne $Branch -or $run.PSObject.Properties['event']?.Value -cne 'pull_request'){throw 'MutationSeedListingUnfiltered'}
            if($head -eq $RepositoryId -and $seen.Add($id)){$id}
        }
        if($runs.Count -lt 100){return}
    }
    throw 'MutationSeedListingTooLong'
}

function Remove-QuietMutationSeeds {
    <#
    .SYNOPSIS
    Reports the script mutation seed artifacts of the pull request runs of one branch and, with Apply, deletes them.
    .DESCRIPTION
    Once a pull request is closed, nothing restores the seeds of its runs: only the runs of its branch and of this
    repository's trusted branches may. Only artifacts named serard-lab-quietcli-script-mutation-seed-* of pull request
    runs of the branch, from this repository, are selected, and expired ones are left alone.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER Branch
    Head branch of the closed pull request.
    .PARAMETER RepositoryId
    Id of that repository.
    .PARAMETER Apply
    Deletes the selected artifacts. Without it nothing is deleted.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output. Defaults to the bounded process helper.
    #>
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z')][string]$Repository,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Branch,
        [Parameter(Mandatory)][ValidateRange('Positive')][long]$RepositoryId,
        [switch]$Apply,
        [scriptblock]$GitHubCommand
    )
    if(!$GitHubCommand){$GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $PSScriptRoot gh $arguments}}
    $runs=@(Get-QuietMutationSeedRuns -Repository $Repository -Branch $Branch -RepositoryId $RepositoryId -GitHubCommand $GitHubCommand)
    # Every run is listed before the first deletion, so pages never shift under the reader.
    $seeds=[Collections.Generic.List[object]]::new()
    foreach($run in $runs){
        for($page=1;;$page++){
            if($page -gt 10){throw 'MutationSeedListingTooLong'}
            $artifacts=Read-QuietMutationSeedPage -Text (& $GitHubCommand @('api','--method','GET',"repos/$Repository/actions/runs/$run/artifacts",'-f','per_page=100','-f',"page=$page")) -Collection 'artifacts'
            foreach($entry in $artifacts){
                $artifact=ConvertFrom-QuietMutationSeedArtifact -Entry $entry
                # tooling-ci.yml names the seed of each batch serard-lab-quietcli-script-mutation-seed-<runner OS>-<batch>.
                if(!$artifact.Expired -and $artifact.Name.StartsWith('serard-lab-quietcli-script-mutation-seed-',[StringComparison]::Ordinal)){$seeds.Add($artifact)}
            }
            if($artifacts.Count -lt 100){break}
        }
    }
    $deleted=0;$failed=0
    if($Apply -and $seeds.Count -and $PSCmdlet.ShouldProcess("$Branch of $Repository","Delete $($seeds.Count) script mutation seed artifacts")){
        foreach($seed in $seeds){
            # One failure does not keep the other seeds: an artifact that expired since the listing is already gone.
            try{$null=& $GitHubCommand @('api','--method','DELETE',"repos/$Repository/actions/artifacts/$($seed.Id)");$deleted++}catch{$failed++}
        }
    }
    $report=[pscustomobject]@{Repository=$Repository;Branch=$Branch;Runs=$runs.Count;Found=$seeds.Count;Bytes=[long](($seeds|ForEach-Object {$_.Bytes}|Measure-Object -Sum).Sum);Deleted=$deleted;Failed=$failed}
    if($failed){throw ('MutationSeedDeleteFailed: '+$failed+' of '+$seeds.Count)}
    $report
}

Export-ModuleMember -Function Find-QuietMutationSeed,Remove-QuietMutationSeeds
