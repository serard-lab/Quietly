#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietEngineMutationTimesPath {
    # The table is a reviewed declaration: every job of one revision reads the same one.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    [IO.Path]::Combine([IO.Path]::GetFullPath($WorkspaceRoot),'build','engine-mutation-times.json')
}

function Read-QuietEngineMutationTimes {
    <#
    .SYNOPSIS
    Reads the seconds that the mutants of each engine source took, from build/engine-mutation-times.json.
    .DESCRIPTION
    Returns a case-sensitive dictionary from workspace path to seconds, empty when the workspace has no table.
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $times=[Collections.Generic.Dictionary[string,long]]::new([StringComparer]::Ordinal)
    $path=Get-QuietEngineMutationTimesPath -WorkspaceRoot $WorkspaceRoot
    if([IO.File]::Exists($path)){
        $document=try{[IO.File]::ReadAllText($path)|ConvertFrom-Json -AsHashtable}catch{$null}
        if($document -isnot [Collections.IDictionary] -or $document['SchemaVersion'] -ne 1 -or $document['Files'] -isnot [Collections.IDictionary]){throw ('EngineMutationTimesMalformed: '+$path)}
        foreach($file in $document['Files'].Keys){
            $seconds=$document['Files'][$file]
            if($seconds -isnot [long] -or $seconds -lt 1){throw ('EngineMutationTimesMalformed: '+$file)}
            $times[$file]=$seconds
        }
    }
    $times
}

function Get-QuietEngineMutationWeights {
    <#
    .SYNOPSIS
    Weighs engine sources by the time their mutants take, to balance the batches of a mutation campaign.
    .DESCRIPTION
    A source of the table weighs its seconds. Another one weighs its size at the average seconds per byte of the
    sources that the table does name, one second at least. When the table names none of them, each weighs its bytes.
    Every weight is a whole number, so every host computes the same split.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Sources
    Objects with the Path and the Bytes of each engine source.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Sources)
    $times=Read-QuietEngineMutationTimes -WorkspaceRoot $WorkspaceRoot
    [long]$bytes=0;[long]$seconds=0
    foreach($source in $Sources){if($times.ContainsKey($source.Path)){$bytes+=$source.Bytes;$seconds+=$times[$source.Path]}}
    $weights=[Collections.Generic.Dictionary[string,long]]::new([StringComparer]::Ordinal)
    foreach($source in $Sources){
        $weights[$source.Path]=if(!$bytes){$source.Bytes}elseif($times.ContainsKey($source.Path)){$times[$source.Path]}else{[math]::Max(1,[math]::Ceiling([decimal]$source.Bytes*$seconds/$bytes))}
    }
    $weights
}

function Read-QuietEngineMutationCampaigns {
    # Returns the index, the sources and the seconds of each measured batch. Each path is one campaign, which measures a
    # source once; a batch that failed, or whose report holds no time, is named in a warning and skipped.
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Weights,[Parameter(Mandatory)][string[]]$Path)
    foreach($entry in $Path){
        $full=[IO.Path]::GetFullPath($entry)
        $reports=if([IO.Directory]::Exists($full)){Get-ChildItem -LiteralPath $full -Filter 'engine-qualification.json' -Recurse -File|ForEach-Object {$_.FullName}|Sort-Object}elseif([IO.File]::Exists($full)){$full}else{throw ('EngineMutationTimesInputMissing: '+$entry)}
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($report in $reports){
            $document=try{[IO.File]::ReadAllText($report)|ConvertFrom-Json -AsHashtable}catch{$null}
            if($document -isnot [Collections.IDictionary]){throw ('EngineMutationTimesInputMalformed: '+$report)}
            $files=@($document['Batch']?['Files'])
            $seconds=$document['Mutation']?['TestedSeconds']
            if(!$document['Batch'] -or $document['Mutation']?['Outcome'] -cne 'Success' -or $seconds -isnot [long]){Write-Warning ('No measured batch in '+$report);continue}
            foreach($file in $files){
                if(!$Weights.ContainsKey($file)){throw ('EngineMutationTimesSourceUnknown: '+$file)}
                if(!$seen.Add($file)){throw ('EngineMutationTimesSourceRepeated: '+$file)}
            }
            [pscustomobject]@{Index=$document['Batch']['Index'];Files=$files;Seconds=$seconds}
        }
    }
}

function Get-QuietEngineMutationDrift {
    <#
    .SYNOPSIS
    Compares the time that the table predicts for each batch of a campaign with the time its mutants took.
    .DESCRIPTION
    Returns one object per measured batch, in the order of the reports. Writes nothing.
    .PARAMETER WorkspaceRoot
    Checkout that holds every source of the reports.
    .PARAMETER Sources
    Objects with the Path and the Bytes of each engine source of the checkout.
    .PARAMETER Path
    engine-qualification.json of the batches, or directories searched for it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Sources,[Parameter(Mandatory)][string[]]$Path)
    $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $WorkspaceRoot -Sources $Sources
    foreach($batch in Read-QuietEngineMutationCampaigns -Weights $weights -Path $Path){
        [long]$predicted=0
        foreach($file in $batch.Files){$predicted+=[math]::Max(1,$weights[$file])}
        [pscustomobject]@{Batch=$batch.Index;PredictedSeconds=$predicted;MeasuredSeconds=$batch.Seconds;Ratio=[math]::Round($batch.Seconds/$predicted,2);Files=$batch.Files}
    }
}

function Update-QuietEngineMutationTimes {
    <#
    .SYNOPSIS
    Refreshes build/engine-mutation-times.json from the batch reports of one or more engine mutation campaigns.
    .DESCRIPTION
    A report gives the time of its batch, not of each source: the time is shared among the sources of the batch in
    proportion to their current weights. Several campaigns that group the sources otherwise tell them apart: the times
    are scaled to each batch in turn, ten times over, and the last campaign is met exactly. A source that no report
    measures keeps its entry; an entry whose source is gone is dropped. A batch that failed, or whose report holds no
    time, is named in a warning and skipped. Returns the previous and the new seconds of each measured source.
    .PARAMETER WorkspaceRoot
    Checkout that holds every source of the reports.
    .PARAMETER Sources
    Objects with the Path and the Bytes of each engine source of the checkout.
    .PARAMETER Path
    One campaign each, the newest last: a directory searched for engine-qualification.json, or one such file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Sources,[Parameter(Mandatory)][string[]]$Path)
    $times=Read-QuietEngineMutationTimes -WorkspaceRoot $WorkspaceRoot
    $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $WorkspaceRoot -Sources $Sources
    $batches=@(Read-QuietEngineMutationCampaigns -Weights $weights -Path $Path)
    if(!$batches.Count){throw 'EngineMutationTimesUnmeasured: no report holds a measured batch'}
    $fitted=[Collections.Generic.SortedDictionary[string,decimal]]::new([StringComparer]::Ordinal)
    foreach($batch in $batches){foreach($file in $batch.Files){$fitted[$file]=[math]::Max(1,$weights[$file])}}
    # Few rounds on purpose: campaigns never agree exactly, and more rounds would fit their noise.
    foreach($round in 1..10){
        foreach($batch in $batches){
            [decimal]$total=0
            foreach($file in $batch.Files){$total+=$fitted[$file]}
            # A batch of no second counts as one, or its sources would weigh nothing in the next round.
            foreach($file in $batch.Files){$fitted[$file]=$fitted[$file]*[math]::Max(1,$batch.Seconds)/$total}
        }
    }
    $table=[Collections.Generic.SortedDictionary[string,long]]::new([StringComparer]::Ordinal)
    foreach($source in $Sources){if($times.ContainsKey($source.Path)){$table[$source.Path]=$times[$source.Path]}}
    foreach($file in $fitted.Keys){$table[$file]=[math]::Max(1,[math]::Round($fitted[$file]))}
    $json=ConvertTo-Json -InputObject ([ordered]@{SchemaVersion=1;Files=$table})
    [IO.File]::WriteAllText((Get-QuietEngineMutationTimesPath -WorkspaceRoot $WorkspaceRoot),(ConvertTo-QuietLfText $json)+"`n",[Text.UTF8Encoding]::new($false))
    foreach($file in $fitted.Keys){[pscustomobject]@{File=$file;Previous=$times[$file];Seconds=$table[$file]}}
}
Export-ModuleMember -Function Read-QuietEngineMutationTimes, Get-QuietEngineMutationWeights, Get-QuietEngineMutationDrift, Update-QuietEngineMutationTimes
