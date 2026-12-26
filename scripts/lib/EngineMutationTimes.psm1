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

function Update-QuietEngineMutationTimes {
    <#
    .SYNOPSIS
    Refreshes build/engine-mutation-times.json from the batch reports of one engine mutation campaign.
    .DESCRIPTION
    A report gives the time of its batch, not of each source: the time is shared among the sources of the batch in
    proportion to their current weights, so repeated campaigns with other groupings refine the table. A source that no
    report measures keeps its entry; an entry whose source is gone is dropped. A batch that failed, or whose report
    holds no time, is named in a warning and skipped. Returns the previous and the new seconds of each measured source.
    .PARAMETER WorkspaceRoot
    Checkout that holds every source of the reports.
    .PARAMETER Sources
    Objects with the Path and the Bytes of each engine source of the checkout.
    .PARAMETER Path
    engine-qualification.json of the batches, or directories searched for it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Sources,[Parameter(Mandatory)][string[]]$Path)
    $times=Read-QuietEngineMutationTimes -WorkspaceRoot $WorkspaceRoot
    $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $WorkspaceRoot -Sources $Sources
    $reports=foreach($entry in $Path){
        $full=[IO.Path]::GetFullPath($entry)
        if([IO.Directory]::Exists($full)){Get-ChildItem -LiteralPath $full -Filter 'engine-qualification.json' -Recurse -File|ForEach-Object {$_.FullName}|Sort-Object}elseif([IO.File]::Exists($full)){$full}else{throw ('EngineMutationTimesInputMissing: '+$entry)}
    }
    $measured=[Collections.Generic.SortedDictionary[string,long]]::new([StringComparer]::Ordinal)
    foreach($report in $reports){
        $document=try{[IO.File]::ReadAllText($report)|ConvertFrom-Json -AsHashtable -Depth 64}catch{$null}
        if($document -isnot [Collections.IDictionary]){throw ('EngineMutationTimesInputMalformed: '+$report)}
        $files=@($document['Batch']?['Files'])
        $seconds=$document['Mutation']?['TestedSeconds']
        if(!$document['Batch'] -or $document['Mutation']?['Outcome'] -cne 'Success' -or $seconds -isnot [long]){Write-Warning ('No measured batch in '+$report);continue}
        [long]$total=0
        foreach($file in $files){
            if(!$weights.ContainsKey($file)){throw ('EngineMutationTimesSourceUnknown: '+$file)}
            if($measured.ContainsKey($file)){throw ('EngineMutationTimesSourceRepeated: '+$file)}
            $total+=[math]::Max(1,$weights[$file])
        }
        foreach($file in $files){$measured[$file]=[math]::Max(1,[math]::Round([decimal]$seconds*[math]::Max(1,$weights[$file])/$total))}
    }
    if(!$measured.Count){throw 'EngineMutationTimesUnmeasured: no report holds a measured batch'}
    $table=[Collections.Generic.SortedDictionary[string,long]]::new([StringComparer]::Ordinal)
    foreach($source in $Sources){if($times.ContainsKey($source.Path)){$table[$source.Path]=$times[$source.Path]}}
    foreach($file in $measured.Keys){$table[$file]=$measured[$file]}
    $json=ConvertTo-Json -InputObject ([ordered]@{SchemaVersion=1;Files=$table})
    [IO.File]::WriteAllText((Get-QuietEngineMutationTimesPath -WorkspaceRoot $WorkspaceRoot),(ConvertTo-QuietLfText $json)+"`n",[Text.UTF8Encoding]::new($false))
    foreach($file in $measured.Keys){[pscustomobject]@{File=$file;Previous=if($times.ContainsKey($file)){$times[$file]}else{$null};Seconds=$measured[$file]}}
}
Export-ModuleMember -Function Read-QuietEngineMutationTimes, Get-QuietEngineMutationWeights, Update-QuietEngineMutationTimes
