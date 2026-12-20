#Objective: Finds the script files that a script or a test names, so a change selects the tests and mutation targets it reaches.
#requires -Version 7.7

function Get-QuietScriptTreeFiles {
    <#
    .SYNOPSIS
    Lists the files under a directory, skipping links; nothing when it does not exist.
    .PARAMETER Directory
    Directory to walk.
    #>
    param([Parameter(Mandatory)][string]$Directory)
    if(![IO.Directory]::Exists($Directory)){return}
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($Directory)
    [string]$current=$null
    while($pending.TryPop([ref]$current)){
        foreach($entry in [IO.DirectoryInfo]::new($current).EnumerateFileSystemInfos()){
            if($entry.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)){continue}
            if($entry -is [IO.DirectoryInfo]){$pending.Push($entry.FullName)}else{$entry.FullName}
        }
    }
}

function Get-QuietScriptReferences {
    <#
    .SYNOPSIS
    Returns, as full paths, the scripts files one file names: each '<name>.psm1' or '<name>.ps1' file name that ends a
    quoted literal (with or without a path before it) and each Import-QuietTestLibrary name, resolved under lib/ and
    the scripts root.
    .DESCRIPTION
    A dependency the scan cannot see (a name built at run time) is the one way to miss a change, so scripts import each
    other by literal file name.
    .PARAMETER ScriptsRoot
    Scripts root.
    .PARAMETER Path
    File to scan.
    .PARAMETER ReferenceCache
    Optional map from a scanned file to its result, filled and reused so that each file is read and scanned once.
    Valid only while no file changes: a caller shares it within one computation.
    #>
    param([Parameter(Mandatory)][string]$ScriptsRoot,[Parameter(Mandatory)][string]$Path,[Collections.Generic.Dictionary[string,string[]]]$ReferenceCache)
    $known=$null
    if($ReferenceCache -and $ReferenceCache.TryGetValue($Path,[ref]$known)){return $known}
    $ScriptsRoot=[IO.Path]::GetFullPath($ScriptsRoot)
    # A file name ends a quoted literal and starts it or follows a path separator: 'A.psm1', "../B.ps1", "$PSScriptRoot/C.psm1".
    # The static Matches keeps the compiled pattern in the regex cache across calls.
    $found=[string[]]@(foreach($match in [regex]::Matches([IO.File]::ReadAllText($Path),'[''"/\\]([A-Za-z0-9][A-Za-z0-9._-]*)\.(psm1|ps1)[''"]|Import-QuietTestLibrary\s+(?:-Name\s+)?[''"]?([A-Za-z0-9][A-Za-z0-9._-]*)')){
        $name=if($match.Groups[3].Success){$match.Groups[3].Value+'.psm1'}else{$match.Groups[1].Value+'.'+$match.Groups[2].Value}
        foreach($candidate in [IO.Path]::Combine($ScriptsRoot,'lib',$name),[IO.Path]::Combine($ScriptsRoot,$name)){if([IO.File]::Exists($candidate)){[IO.Path]::GetFullPath($candidate)}}
    })
    if($ReferenceCache){$ReferenceCache[$Path]=$found}
    $found
}

Set-StrictMode -Version Latest
Export-ModuleMember -Function Get-QuietScriptTreeFiles, Get-QuietScriptReferences
