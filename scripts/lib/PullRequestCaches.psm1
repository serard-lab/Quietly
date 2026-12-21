#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietPullRequestCaches {
    <#
    .SYNOPSIS
    Lists the GitHub Actions caches saved in the scope of one pull request.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER Number
    Pull request number; its cache scope is refs/pull/<number>/merge.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output. Defaults to the bounded process helper.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z')][string]$Repository,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$Number,
        [scriptblock]$GitHubCommand
    )
    if(!$GitHubCommand){$GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $PSScriptRoot gh $arguments}}
    $ref="refs/pull/$Number/merge"
    $seen=[Collections.Generic.HashSet[long]]::new()
    # One bounded request per page of 100. The whole list is read before anything is deleted, so pages never shift.
    for($page=1;$page -le 100;$page++){
        $text=& $GitHubCommand @('api','--method','GET',"repos/$Repository/actions/caches",'-f',"ref=$ref",'-f','per_page=100','-f',"page=$page")
        try{$document=ConvertFrom-Json -InputObject ([string]$text) -Depth 8 -DateKind String -NoEnumerate -ErrorAction Stop}catch{throw 'PullRequestCacheListingInvalid'}
        if($document -isnot [Management.Automation.PSCustomObject] -or !$document.PSObject.Properties['actions_caches'] -or $document.actions_caches -isnot [array]){throw 'PullRequestCacheListingInvalid'}
        foreach($cache in $document.actions_caches){
            if($cache -isnot [Management.Automation.PSCustomObject]){throw 'PullRequestCacheListingInvalid'}
            # A cache may lack any field: strict mode refuses an absent member, so fields are read by name and fail the typed checks.
            $field={param([string]$Name) $cache.PSObject.Properties[$Name]?.Value}
            $cacheId=& $field 'id';$cacheSize=& $field 'size_in_bytes';$cacheKey=& $field 'key';$created=& $field 'created_at'
            if($cacheId -isnot [long] -or $cacheId -lt 1 -or $cacheSize -isnot [long] -or $cacheSize -lt 0 -or $cacheKey -isnot [string]){throw 'PullRequestCacheListingInvalid'}
            # Dates stay text until here: ConvertFrom-Json would read them with the kind and culture of the host.
            $moment=[datetimeoffset]::MinValue
            if($created -isnot [string] -or $created -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z' -or ![datetimeoffset]::TryParse($created,[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$moment)){throw 'PullRequestCacheListingInvalid'}
            # The filter is applied by GitHub. A cache of another ref is never deleted on the word of that filter alone.
            if((& $field 'ref') -cne $ref){throw 'PullRequestCacheListingUnfiltered'}
            if($seen.Add($cacheId)){[pscustomobject]@{Id=$cacheId;Key=$cacheKey;Bytes=$cacheSize;Created=$moment}}
        }
        if($document.actions_caches.Count -lt 100){return}
    }
    throw 'PullRequestCacheListingTooLong'
}

function Remove-QuietPullRequestCaches {
    <#
    .SYNOPSIS
    Reports the GitHub Actions caches of one pull request and, with Apply, deletes them.
    .DESCRIPTION
    Without SupersededFamily every cache of the pull request is selected. With it, only the caches that a newer cache of
    the same group replaces: a key <family>-<scope>-<SHA-256 of its content>, with an optional suffix such as
    -renew-<run>-<attempt>, belongs to the group <family>-<scope>, the text before its hash, and each group keeps its
    newest cache. A key of no listed family, or of a listed family without that shape, is never selected.
    .PARAMETER Repository
    GitHub owner/repository.
    .PARAMETER Number
    Pull request number; its cache scope is refs/pull/<number>/merge.
    .PARAMETER SupersededFamily
    Cache key families, such as serard-lab-quietcli-buildkit-v2, whose superseded caches are selected instead of every
    cache.
    .PARAMETER Apply
    Deletes the selected caches. Without it nothing is deleted.
    .PARAMETER GitHubCommand
    Runs one gh argument vector and returns its output. Defaults to the bounded process helper.
    #>
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z')][string]$Repository,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$Number,
        [ValidateNotNullOrEmpty()][ValidatePattern('\A[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?\z')][string[]]$SupersededFamily,
        [switch]$Apply,
        [scriptblock]$GitHubCommand
    )
    if(!$GitHubCommand){$GitHubCommand={param($arguments) Invoke-QuietPullRequestTool $PSScriptRoot gh $arguments}}
    $ref="refs/pull/$Number/merge"
    $caches=@(Get-QuietPullRequestCaches -Repository $Repository -Number $Number -GitHubCommand $GitHubCommand)
    $kept=0
    if($PSBoundParameters.ContainsKey('SupersededFamily')){
        $groups=[Collections.Generic.Dictionary[string,Collections.Generic.List[object]]]::new([StringComparer]::Ordinal)
        foreach($cache in $caches){
            foreach($family in $SupersededFamily){
                # The group is the text before the hash, whichever listed family starts it.
                if($cache.Key -cnotmatch ('\A(?<group>'+[regex]::Escape($family)+'-[A-Za-z0-9._-]+?)-[0-9a-f]{64}(?:-[A-Za-z0-9._-]+)?\z')){continue}
                if(!$groups.ContainsKey($Matches['group'])){$groups[$Matches['group']]=[Collections.Generic.List[object]]::new()}
                $groups[$Matches['group']].Add($cache)
                break
            }
        }
        # Each group keeps its newest cache, the higher id between two saved in the same instant.
        $superseded=[Collections.Generic.HashSet[long]]::new()
        foreach($group in $groups.Values){
            $kept++
            foreach($cache in @($group|Sort-Object -Stable -Descending -Property Created,Id|Select-Object -Skip 1)){[void]$superseded.Add($cache.Id)}
        }
        # Deleted in listing order, as without a family.
        $caches=@($caches|Where-Object {$superseded.Contains($_.Id)})
    }
    $deleted=0;$failed=0
    if($Apply -and $caches.Count -and $PSCmdlet.ShouldProcess("$ref of $Repository","Delete $($caches.Count) GitHub Actions caches")){
        foreach($cache in $caches){
            # One failure does not keep the other caches: a cache GitHub evicted since the listing is already gone.
            try{$null=& $GitHubCommand @('api','--method','DELETE',"repos/$Repository/actions/caches/$($cache.Id)");$deleted++}catch{$failed++}
        }
    }
    $report=[pscustomobject]@{Repository=$Repository;Ref=$ref;Found=$caches.Count;Bytes=[long](($caches|ForEach-Object {$_.Bytes}|Measure-Object -Sum).Sum);Kept=$kept;Deleted=$deleted;Failed=$failed}
    if($failed){throw ('PullRequestCacheDeleteFailed: '+$failed+' of '+$caches.Count)}
    $report
}

Export-ModuleMember -Function Get-QuietPullRequestCaches,Remove-QuietPullRequestCaches
