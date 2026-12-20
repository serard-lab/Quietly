#requires -Version 7.7

function ConvertFrom-QuietMutationCacheKey {
    <#
    .SYNOPSIS
    Splits the GitHub cache key of one script mutation job into operating system, target or batch, run and attempt.
    .PARAMETER Key
    Cache key. The key of any other cache gives nothing.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Key)
    # Keys saved before the repository prefix start with the operating system. Both forms end with run and attempt.
    $tail='(?<target>.+)-(?<run>[1-9][0-9]{0,17})-(?<attempt>[1-9][0-9]{0,8})\z'
    if($Key -cnotmatch ('\Aserard-lab-quietcli-script-mutation-(?<os>[A-Za-z]+)-'+$tail) -and $Key -cnotmatch ('\A(?<os>[A-Za-z]+)-quietcli-script-mutation-'+$tail)){return}
    [pscustomobject]@{Os=$Matches['os'];Target=$Matches['target'];Run=[long]$Matches['run'];Attempt=[int]$Matches['attempt']}
}

function Get-QuietMutationCacheField {
    <#
    .SYNOPSIS
    Returns one property of a parsed JSON object, or nothing when the value is not an object or has no such property.
    .PARAMETER Object
    Parsed JSON value.
    .PARAMETER Name
    Property name.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Object,[Parameter(Mandatory)][string]$Name)
    # The comma keeps a JSON array whole: the pipeline would otherwise hand back its items, or nothing for an empty one.
    if($Object -is [Management.Automation.PSCustomObject] -and $Object.PSObject.Properties[$Name]){,$Object.PSObject.Properties[$Name].Value}
}

function ConvertFrom-QuietMutationCacheListing {
    <#
    .SYNOPSIS
    Lists the script mutation entries of a GitHub Actions cache listing; the entries of other caches are skipped.
    .PARAMETER Json
    One page of GET /repos/{owner}/{repo}/actions/caches, or the array of pages written by gh api --paginate --slurp.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
    if([string]::IsNullOrWhiteSpace($Json)){throw 'MutationCacheListingInvalid: json'}
    # Dates stay strings: the parser would otherwise convert them with the kind and culture of the host.
    try{$pages=@(ConvertFrom-Json -InputObject $Json -Depth 8 -DateKind String -ErrorAction Stop)}catch{throw 'MutationCacheListingInvalid: json'}
    foreach($page in $pages){
        $caches=Get-QuietMutationCacheField -Object $page -Name 'actions_caches'
        if($caches -isnot [array]){throw 'MutationCacheListingInvalid: page'}
        foreach($cache in $caches){
            $key=Get-QuietMutationCacheField -Object $cache -Name 'key'
            if($key -isnot [string]){throw 'MutationCacheListingInvalid: entry'}
            $name=ConvertFrom-QuietMutationCacheKey -Key $key
            if(!$name){continue}
            $ref=Get-QuietMutationCacheField -Object $cache -Name 'ref'
            $bytes=Get-QuietMutationCacheField -Object $cache -Name 'size_in_bytes'
            $created=Get-QuietMutationCacheField -Object $cache -Name 'created_at'
            $moment=[datetimeoffset]::MinValue
            if($ref -isnot [string] -or !$ref -or $bytes -isnot [long] -or $bytes -lt 0){throw 'MutationCacheListingInvalid: entry'}
            if($created -isnot [string] -or $created -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z'){throw 'MutationCacheListingInvalid: entry'}
            if(![datetimeoffset]::TryParse($created,[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$moment)){throw 'MutationCacheListingInvalid: entry'}
            [pscustomobject]@{Os=$name.Os;Target=$name.Target;Run=$name.Run;Attempt=$name.Attempt;Ref=$ref;Bytes=$bytes;Created=$moment}
        }
    }
}

function Read-QuietMutationCacheListing {
    <#
    .SYNOPSIS
    Lists the script mutation entries of a saved GitHub Actions cache listing.
    .PARAMETER Path
    Full path of the saved JSON listing: strict UTF-8, at most 16 MiB.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $file=[IO.FileInfo]::new($Path)
    if(!$file.Exists){throw 'MutationCacheListingMissing'}
    if($file.Length -gt 16777216){throw 'MutationCacheListingInvalid: file'}
    # A decoder that throws on a malformed sequence, where the default one substitutes a replacement character.
    try{$json=[IO.File]::ReadAllText($file.FullName,[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback))}catch{throw 'MutationCacheListingInvalid: encoding'}
    ConvertFrom-QuietMutationCacheListing -Json $json
}

function Measure-QuietMutationCaches {
    <#
    .SYNOPSIS
    Counts, per target or batch, operating system and ref, the saved caches and those with the size of the cache saved before them.
    .PARAMETER Entry
    Entries listed by ConvertFrom-QuietMutationCacheListing.
    .PARAMETER Top
    Number of groups listed, those with the most entries first. The totals always cover every group.
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Entry=@(),[ValidateRange(1,100000)][int]$Top=10)
    # A restore reads the newest cache of one batch (one target, before batches) and operating system, within one ref: that is one group.
    $groups=[Collections.Generic.SortedDictionary[string,Collections.Generic.List[object]]]::new([StringComparer]::Ordinal)
    foreach($item in $Entry){
        $name=$item.Target+[char]10+$item.Os+[char]10+$item.Ref
        if(!$groups.ContainsKey($name)){$groups[$name]=[Collections.Generic.List[object]]::new()}
        $groups[$name].Add($item)
    }
    $rows=@(foreach($group in $groups.Values){
        $ordered=@($group|Sort-Object -Stable -Property Created,Run,Attempt)
        # No size equals the missing size before the first cache.
        $same=0;$previous=$null
        foreach($item in $ordered){if($item.Bytes -eq $previous){$same++};$previous=$item.Bytes}
        # Every entry of a group has its target, operating system and ref: the last one names the group too.
        $last=$ordered[-1]
        [pscustomobject]@{
            Target=$last.Target;Os=$last.Os;Ref=$last.Ref;Entries=$ordered.Count;SameSizeAsPrevious=$same
            DistinctSizes=@($ordered.Bytes|Sort-Object -Unique).Count;Bytes=[long](($ordered.Bytes|Measure-Object -Sum).Sum)
            LastBytes=$last.Bytes;LastCreated=$last.Created
        }
    })
    # Strict mode refuses member enumeration on no rows, so each row gives its own counts.
    [pscustomobject]@{
        Entries=$Entry.Count;Groups=$rows.Count
        SameSizeAsPrevious=[int](($rows|ForEach-Object {$_.SameSizeAsPrevious}|Measure-Object -Sum).Sum)
        DistinctSizes=[int](($rows|ForEach-Object {$_.DistinctSizes}|Measure-Object -Sum).Sum)
        Bytes=[long](($rows|ForEach-Object {$_.Bytes}|Measure-Object -Sum).Sum)
        Targets=@($rows|Sort-Object -Stable -Descending -Property Entries|Select-Object -First $Top)
    }
}

Set-StrictMode -Version Latest
Export-ModuleMember -Function ConvertFrom-QuietMutationCacheKey,ConvertFrom-QuietMutationCacheListing,Read-QuietMutationCacheListing,Measure-QuietMutationCaches
