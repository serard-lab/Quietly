#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietScriptTestWorkspacePackage {
<#
.SYNOPSIS
Verifies a complete package set without executing it; TestImport explicitly enables an import smoke check afterwards.
.PARAMETER PackageDirectory
Archives and manifests from a trusted source. Hashes alone do not authenticate their author.
.PARAMETER ExtractionDirectory
New destination owned by this verification.
.PARAMETER TestImport
Explicitly executes the verified Core and Git modules after every archive is verified.
.PARAMETER MaxFiles
Maximum file count across the distribution.
.PARAMETER MaxFileBytes
Maximum uncompressed size of one file.
.PARAMETER MaxTotalBytes
Maximum uncompressed distribution size.
#>
[CmdletBinding(SupportsShouldProcess)]param(
    [Parameter(Mandatory)][string]$PackageDirectory,
    [Parameter(Mandatory)][string]$ExtractionDirectory,
    [switch]$TestImport,
    [ValidateRange(1,100000)][int]$MaxFiles=10000,
    [ValidateRange(1,1073741824)][long]$MaxFileBytes=134217728,
    [ValidateRange(1,4294967296)][long]$MaxTotalBytes=536870912
)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Test-WorkspacePackage.ps1'))),'Execute automation: Test-WorkspacePackage')){return}
$ErrorActionPreference='Stop'
$PackageDirectory=[IO.Path]::GetFullPath($PackageDirectory,$PWD.Path)
$ExtractionDirectory=[IO.Path]::GetFullPath($ExtractionDirectory,$PWD.Path)
function Assert-PackageRelativePath {
    <#
    .SYNOPSIS
    Rejects ambiguous, rooted, platform-dependent and traversing archive paths.
    .PARAMETER Path
    Portable slash-separated relative file name.
    #>
    param([string]$Path)
    if([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 512 -or $Path.Contains('\') -or $Path.Contains(':')){throw 'ArchiveUnsafePath'}
    # A rooted path yields an empty first segment, and '.' or '..' end with a dot, so the segment rules reject them,
    # as they reject a NUL with the other control characters.
    foreach($part in $Path.Split('/')){
        if(!$part -or $part.Length -gt 255 -or $part.EndsWith('.') -or $part.EndsWith(' ') -or $part -match '[\x00-\x1f<>"|?*]' -or $part -match '^(?i:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)'){throw 'ArchiveUnsafePath'}
    }
}
function Assert-PackageDirectoryBounds {
    <#
    .SYNOPSIS
    Bounds ZIP central-directory allocation before ZipArchive materializes entries; ZIP64 and multi-volume inputs are unnecessary here.
    .PARAMETER Path
    Package ZIP path.
    .PARAMETER FileLimit
    Maximum entry count.
    .PARAMETER ByteLimit
    Maximum compressed package size plus bounded metadata.
    #>
    param([string]$Path,[int]$FileLimit,[long]$ByteLimit)
    $stream=[IO.File]::OpenRead($Path)
    try{
        if($stream.Length -gt $ByteLimit+16777216 -or $stream.Length -lt 22){throw 'ArchiveContainerSizeLimit'}
        # The longest end-of-directory record: 22 bytes and a comment of 65535.
        # PSMutant-Equivalent: 65557 -> 65558: a record starting one byte earlier would carry a comment of 65536 bytes, more than its 16-bit length field holds.
        $length=[int][Math]::Min(65557,$stream.Length);$tail=[byte[]]::new($length);$stream.Position=$stream.Length-$length
        [void]$stream.ReadExactlyAsync([Memory[byte]]::new($tail)).AsTask().GetAwaiter().GetResult()
        for($index=$length-22;$index -ge 0;$index--){
            if([BitConverter]::ToUInt32($tail,$index) -ne 0x06054b50){continue}
            if($index+22+[BitConverter]::ToUInt16($tail,$index+20) -ne $length){continue}
            $entries=[BitConverter]::ToUInt16($tail,$index+10);$size=[BitConverter]::ToUInt32($tail,$index+12)
            if($entries -eq 65535 -or $entries -gt $FileLimit -or $size -gt $FileLimit*1024 -or [BitConverter]::ToUInt16($tail,$index+4) -ne 0 -or [BitConverter]::ToUInt16($tail,$index+6) -ne 0 -or [BitConverter]::ToUInt16($tail,$index+8) -ne $entries){throw 'ArchiveDirectoryLimit'}
            return
        }
        throw 'ArchiveDirectoryMissing'
    }finally{$stream.Dispose()}
}
if(Test-Path -LiteralPath $ExtractionDirectory){throw 'ExtractionDirectoryAlreadyExists'}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
$projectCatalogue=@(Get-QuietWorkspaceProjects (Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent))
$expected=@($projectCatalogue.Name)
$manifests=@(Get-ChildItem -LiteralPath $PackageDirectory -Filter '*.manifest.json' -File)
$archives=@(Get-ChildItem -LiteralPath $PackageDirectory -Filter '*.zip' -File)
if($manifests.Count -ne $expected.Count -or $archives.Count -ne $expected.Count){throw 'PackageSetIncompleteOrUnexpected'}
$plans=[Collections.Generic.List[object]]::new()
$names=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$total=0L;$fileCount=0
# Phase one validates and hashes *all* ZIP members. Nothing is extracted or imported.
foreach($manifestFile in $manifests){
    if($manifestFile.Length -gt 8388608){throw 'PackageManifestTooLarge'}
    $manifest=Get-Content -LiteralPath $manifestFile.FullName -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable
    $name=[string]$manifest.Module
    if($name -cnotin $expected -or $manifestFile.Name -cne ($name+'.manifest.json') -or !$names.Add($name)){throw 'UnexpectedPackageModule'}
    $declared=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    if($manifest.Files.Count -gt $MaxFiles){throw 'PackageManifestFileLimit'}
    $portable=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($file in $manifest.Files){
        Assert-PackageRelativePath $file.Path
        if(!$portable.Add($file.Path) -or $declared.ContainsKey($file.Path)){throw 'DuplicatePackagePath'}
        if($file.SHA256 -cnotmatch '\A[A-F0-9]{64}\z' -or $file.Bytes -isnot [long] -and $file.Bytes -isnot [int] -or $file.Bytes -lt 0 -or $file.Bytes -gt $MaxFileBytes){throw 'InvalidPackageFileMetadata'}
        if($name -notmatch '\.Tests$' -and [IO.Path]::GetFileName($file.Path) -match '\.Tests\.|Fixture|\.sqlite$'){throw 'TestOrCaptureInBusinessPackage'}
        $declared.Add($file.Path,$file)
    }
    if(!$declared.ContainsKey($name+'.psd1')){throw 'PackageModuleManifestMissing'}
    $archivePath=[IO.Path]::Combine($PackageDirectory,($name+'.zip'))
    Assert-PackageDirectoryBounds $archivePath $MaxFiles $MaxTotalBytes
    $zip=[IO.Compression.ZipFile]::OpenRead($archivePath)
    try{
        if($zip.Entries.Count -ne $declared.Count){throw 'UnexpectedArchiveFiles'}
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($entry in $zip.Entries){
            Assert-PackageRelativePath $entry.FullName
            if(!$entry.FullName.StartsWith($name+'/',[StringComparison]::Ordinal)){throw 'ArchiveModuleBoundaryViolation'}
            $relative=$entry.FullName.Substring($name.Length+1)
            if(!$declared.ContainsKey($relative) -or !$seen.Add($relative)){throw 'UndeclaredOrDuplicateArchiveFile'}
            $mode=($entry.ExternalAttributes -shr 16) -band 0xf000
            if($mode -notin @(0,0x8000)){throw 'ArchiveSpecialFileRejected'}
            $file=$declared[$relative]
            $total+=$entry.Length;$fileCount++
            if($entry.Length -ne $file.Bytes -or $entry.Length -gt $MaxFileBytes -or $total -gt $MaxTotalBytes -or $fileCount -gt $MaxFiles){throw 'ArchiveSizeLimit'}
            $entryStream=$entry.Open()
            try{$hash=Copy-PackageEntryBounded $entryStream $entry.Length}finally{$entryStream.Dispose()}
            # PSMutant-Equivalent: -cne -> -ne: both hashes are upper-case hexadecimal, the computed one by construction and the declared one by its validation above.
            if($hash -cne $file.SHA256){throw 'ArchiveHashMismatch'}
        }
    }finally{$zip.Dispose()}
    $plans.Add(@{Name=$name;Archive=$archivePath;Files=$declared})
}
# Phase two copies only validated entries and rechecks hashes against replacement races.
$ExtractionDirectory=[IO.Path]::GetFullPath($ExtractionDirectory)
# The staging directory is renamed to the destination or deleted before this function ends: nothing reads its name.
# PSMutant-Equivalent: '.verify-' -> '': the staging name only has to be a new sibling of the destination, which the GUID alone makes it.
# PSMutant-Equivalent: 'N' -> '': the default GUID format is as unique as the compact one, and nothing reads the staging name.
$ownedDirectory=$ExtractionDirectory+'.verify-'+[guid]::NewGuid().ToString('N')
if($IsWindows){[void][IO.Directory]::CreateDirectory($ownedDirectory)}else{[void][IO.Directory]::CreateDirectory($ownedDirectory,([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute))} # coverage: windows-only
try{[IO.Directory]::Move($ownedDirectory,$ExtractionDirectory)}catch{[IO.Directory]::Delete($ownedDirectory);throw}
foreach($plan in $plans){
    $zip=[IO.Compression.ZipFile]::OpenRead($plan.Archive)
    try{
        foreach($entry in $zip.Entries){
            Assert-PackageRelativePath $entry.FullName
            if(!$entry.FullName.StartsWith($plan.Name+'/',[StringComparison]::Ordinal)){throw 'ArchiveChangedAfterValidation'}
            $relative=$entry.FullName.Substring($plan.Name.Length+1)
            if(!$plan.Files.ContainsKey($relative) -or $entry.Length -ne $plan.Files[$relative].Bytes){throw 'ArchiveChangedAfterValidation'}
            $destination=[IO.Path]::Combine($ExtractionDirectory,$entry.FullName)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            $inputStream=$entry.Open();$outputStream=[IO.FileStream]::new($destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try{$hash=Copy-PackageEntryBounded $inputStream $entry.Length $outputStream}finally{$outputStream.Dispose();$inputStream.Dispose()}
            # PSMutant-Equivalent: -cne -> -ne: both hashes are upper-case hexadecimal, the computed one by construction and the declared one by its validation in phase one.
            if($hash -cne $plan.Files[$relative].SHA256){throw 'ArchiveChangedAfterValidation'}
        }
        if($zip.Entries.Count -ne $plan.Files.Count){throw 'ArchiveChangedAfterValidation'}
    }finally{$zip.Dispose()}
}
$handlers=$null
if($TestImport){
    $previousModulePath=$env:PSModulePath
    try{
        $env:PSModulePath=$ExtractionDirectory+[IO.Path]::PathSeparator+$previousModulePath
        foreach($project in $projectCatalogue){
            if(!$project.IsTest){Import-Module ([IO.Path]::Combine($ExtractionDirectory,($project.Name+'/'+$project.Name+'.psd1'))) -Force -DisableNameChecking -ErrorAction Stop}
        }
        $handlers=@(Get-QuietHandler).Count
    }finally{$env:PSModulePath=$previousModulePath}
}
[pscustomobject]@{Verified=$true;Authenticated=$false;ImportTested=[bool]$TestImport;ExtractionDirectory=$ExtractionDirectory;Files=$fileCount;UncompressedBytes=$total;Handlers=$handlers;Modules=$expected;ImportedModules=@(if($TestImport){$projectCatalogue | Where-Object {!$_.IsTest} | ForEach-Object {$_.Name}})}

}
function Copy-PackageEntryBounded {
    <#
    .SYNOPSIS
    Hashes actual decompressed bytes while enforcing the declared size before writing excess data.
    .PARAMETER InputStream
    Open ZIP entry.
    .PARAMETER ExpectedBytes
    Validated uncompressed length.
    .PARAMETER OutputStream
    Optional destination; omitted during preflight verification.
    #>
    param([IO.Stream]$InputStream,[long]$ExpectedBytes,[IO.Stream]$OutputStream)
    $hash=[Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    $buffer=[byte[]]::new(32768);$total=0L
    try{
        # A zero-byte read ends the loop; the condition has no comparison, so no mutant can turn it into an endless loop.
        while(($count=$InputStream.ReadAsync($buffer,0,$buffer.Length).GetAwaiter().GetResult())){
            $total+=$count
            if($total -gt $ExpectedBytes){throw 'ArchiveActualSizeLimit'}
            $hash.AppendData($buffer,0,$count)
            if($OutputStream){[void]$OutputStream.WriteAsync($buffer,0,$count).GetAwaiter().GetResult()}
        }
        if($total -ne $ExpectedBytes){throw 'ArchiveTruncatedFile'}
        return [Convert]::ToHexString($hash.GetHashAndReset())
    }finally{$hash.Dispose()}
}
Export-ModuleMember -Function 'Invoke-QuietScriptTestWorkspacePackage'
