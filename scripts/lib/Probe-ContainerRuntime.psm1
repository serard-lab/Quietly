Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'BinaryHeaders.psm1')) -DisableNameChecking -ErrorAction Stop
function Invoke-QuietScriptProbeContainerRuntime {
#requires -Version 7.7
<#
.SYNOPSIS
Collects Linux host identity and explicitly loads verified SQLite assets inside an owned diagnostic container.
.PARAMETER OutputPath
Owned JSON report path inside the container.
.PARAMETER AssetsRoot
Read-only diagnostic input convention: RID directories and assets.json beside them.
.PARAMETER ExpectedRuntimeIdentifier
Portable target whose SQLite ABI is checked independently from the reported RID.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$OutputPath,[Parameter(Mandatory)][string]$AssetsRoot,
    [Parameter(Mandatory)][ValidatePattern('^linux-(musl-)?(x64|arm64)$')][string]$ExpectedRuntimeIdentifier)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Probe-ContainerRuntime.ps1'))),'Execute automation: Probe-ContainerRuntime')){return}
$ErrorActionPreference='Stop'
$inventory=@(Get-Content -LiteralPath ([IO.Path]::Combine($AssetsRoot,'assets.json')) -Raw -Encoding utf8|ConvertFrom-Json)
$report=New-QuietRuntimeProbeReport -HostExecutable ([Environment]::ProcessPath) -MapsLines (Read-QuietRuntimeHostLines '/proc/self/maps') -OsReleaseLines (Read-QuietRuntimeHostLines '/etc/os-release')
# Each phase is saved before the next native load, so a crashing load still leaves the last phase on disk.
Save-QuietRuntimeProbe -Path $OutputPath -Report $report
$report.Phase='RawNativeLoad';Save-QuietRuntimeProbe -Path $OutputPath -Report $report
$report.RawNative=Invoke-QuietRuntimeNativeProbe -Rid $report.RuntimeIdentifier -AssetsRoot $AssetsRoot -Inventory $inventory -ElfMachine $report.ElfMachine -Libc $report.Libc
$report.Phase='ExpectedNativeLoad';Save-QuietRuntimeProbe -Path $OutputPath -Report $report
$report.ExpectedNative=Invoke-QuietRuntimeNativeProbe -Rid $ExpectedRuntimeIdentifier -AssetsRoot $AssetsRoot -Inventory $inventory -ElfMachine $report.ElfMachine -Libc $report.Libc
$report.Phase='Complete';Save-QuietRuntimeProbe -Path $OutputPath -Report $report
}
function Read-QuietRuntimeHostLines {
    <#
    .SYNOPSIS
    Reads one host identity file (/proc/self/maps, /etc/os-release) as UTF-8 lines.
    .PARAMETER Path
    Host file; a missing file fails the probe.
    #>
    param([Parameter(Mandatory)][string]$Path)
    @(Get-Content -LiteralPath $Path -Encoding utf8 -ErrorAction Stop)
}
function Get-QuietRuntimeLibc {
    <#
    .SYNOPSIS
    Classifies the C library actually mapped into this process from /proc/self/maps lines.
    .PARAMETER MapsLines
    Lines of /proc/self/maps; only the pathnames of musl loaders/libraries and glibc's libc.so.6 are retained, once each.
    .OUTPUTS
    Libc (Musl, Gnu or Unknown; musl wins when both appear) and the distinct LoadedLibcPaths.
    #>
    param([AllowEmptyCollection()][string[]]$MapsLines=@())
    # The pathname is the sixth maps field; it may contain spaces and carries " (deleted)" once its file is replaced.
    # An anonymous mapping has no sixth field: skipping past the end yields an empty path, which matches no library; strict mode refuses the index.
    $paths=@(@(foreach($line in $MapsLines){
        $path=[string](($line -split '\s+',6)|Select-Object -Skip 5) -creplace ' \(deleted\)$',''
        if($path -cmatch '/(?:ld-musl[^/]*|libc\.musl[^/]*|libc\.so\.6)$'){$path}
    })|Select-Object -Unique)
    # PSMutant-Equivalent: -cmatch -> -match: every path passed the case-sensitive filter above, so its last segment is libc.so.6 or starts with ld-musl or libc.musl in lower case.
    $libc=if(!$paths.Count){'Unknown'}elseif(@($paths|Where-Object {$_ -cmatch '/(?:ld-musl|libc\.musl)[^/]*$'}).Count){'Musl'}else{'Gnu'}
    [pscustomobject]@{Libc=$libc;LoadedLibcPaths=$paths}
}
function ConvertFrom-QuietOsRelease {
    <#
    .SYNOPSIS
    Extracts ID and VERSION_ID from os-release lines, unquoting their values; other keys are ignored.
    .PARAMETER Lines
    Lines of /etc/os-release. Keys are case-sensitive; a later assignment replaces an earlier one.
    #>
    param([AllowEmptyCollection()][string[]]$Lines=@())
    $os=@{}
    foreach($line in $Lines){if($line -cmatch '^(ID|VERSION_ID)=(.*)$'){$os[$Matches[1]]=$Matches[2].Trim('"',"'")}}
    $os
}
function New-QuietRuntimeProbeReport {
    <#
    .SYNOPSIS
    Builds the Identity phase of the probe report from the running host and its identity files.
    .PARAMETER HostExecutable
    ELF executable of the running PowerShell host; its machine field is the ABI the assets must match.
    .PARAMETER MapsLines
    Lines of /proc/self/maps.
    .PARAMETER OsReleaseLines
    Lines of /etc/os-release.
    #>
    param([Parameter(Mandatory)][string]$HostExecutable,[AllowEmptyCollection()][string[]]$MapsLines=@(),[AllowEmptyCollection()][string[]]$OsReleaseLines=@())
    $libc=Get-QuietRuntimeLibc -MapsLines $MapsLines
    [ordered]@{SchemaVersion=1;Phase='Identity';Linux=$IsLinux;PowerShellVersion=$PSVersionTable.PSVersion.ToString();RuntimeIdentifier=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier;
        FrameworkMajor=[Environment]::Version.Major;FrameworkDescription=[Runtime.InteropServices.RuntimeInformation]::FrameworkDescription;RuntimeDirectory=[Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory();
        ProcessArchitecture=[Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant();OSArchitecture=[Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant();
        HostExecutable=$HostExecutable;ElfMachine=(Get-QuietElfHeader $HostExecutable).Machine;Libc=$libc.Libc;LoadedLibcPaths=$libc.LoadedLibcPaths;OSRelease=(ConvertFrom-QuietOsRelease -Lines $OsReleaseLines);
        RuntimeRoots=@{DOTNET_ROOT=$env:DOTNET_ROOT;DOTNET_ROOT_X64=$env:DOTNET_ROOT_X64;DOTNET_ROOT_ARM64=$env:DOTNET_ROOT_ARM64};RawNative=$null;ExpectedNative=$null}
}
function Save-QuietRuntimeProbe {
    <#
    .SYNOPSIS
    Writes the current report as UTF-8 JSON without BOM, with LF line endings.
    .PARAMETER Path
    Owned report path, rewritten at each phase.
    .PARAMETER Report
    Report built by New-QuietRuntimeProbeReport.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][Collections.IDictionary]$Report)
    [void][IO.File]::WriteAllTextAsync($Path,(ConvertTo-QuietLfText ($Report|ConvertTo-Json -Depth 12))+"`n",[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
}
function Get-QuietNativeExportString {
    <#
    .SYNOPSIS
    Loads one native library, calls one exported no-argument function returning a UTF-8 string, and frees the library again.
    .PARAMETER Path
    Native library already verified by the caller; no database is opened and the product is not initialized.
    .PARAMETER Export
    Exported C function taking no argument and returning a constant char pointer, such as sqlite3_libversion.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Export)
    # Add-Type of an identical definition is a no-op once the type exists in this session.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
/// <summary>A no-argument native function returning a constant string; used only by an explicit diagnostic load.</summary>
[UnmanagedFunctionPointer(CallingConvention.Cdecl)]
public delegate IntPtr QuietRuntimeNativeString();
'@
    $handle=[Runtime.InteropServices.NativeLibrary]::Load($Path)
    try{
        $address=[Runtime.InteropServices.NativeLibrary]::GetExport($handle,$Export)
        $callback=[Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer($address,[QuietRuntimeNativeString])
        [Runtime.InteropServices.Marshal]::PtrToStringUTF8($callback.Invoke())
    }finally{[Runtime.InteropServices.NativeLibrary]::Free($handle)}
}
function Invoke-QuietRuntimeNativeProbe {
    <#
    .SYNOPSIS
    Loads exactly one checksum-verified diagnostic asset without initializing a database or the product.
    .PARAMETER Rid
    Literal directory selected by either the reported or requested RID.
    .PARAMETER AssetsRoot
    Root holding <Rid>/libe_sqlite3.so.
    .PARAMETER Inventory
    Entries of assets.json: Rid and upper-case SHA256.
    .PARAMETER ElfMachine
    ELF machine of the running host.
    .PARAMETER Libc
    C library family of the running host (Musl, Gnu or Unknown).
    #>
    param([string]$Rid,[string]$AssetsRoot,[AllowEmptyCollection()][object[]]$Inventory=@(),[int]$ElfMachine,[string]$Libc)
    if($Rid -cnotmatch '^[a-z][a-z0-9_.-]+$' -or $Rid.Contains('..')){return @{Outcome='InvalidRid';HashMatches=$false}}
    $file=[IO.Path]::Combine($AssetsRoot,($Rid+'/libe_sqlite3.so'))
    if(!(Test-Path -LiteralPath $file -PathType Leaf)){return @{Outcome='Missing';HashMatches=$false;Path=$file}}
    $entries=@($Inventory|Where-Object Rid -CEQ $Rid)
    $hash=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    # PSMutant-Equivalent: 0 -> (-1): the hash is compared only when the list holds one entry, its first and its last.
    if($entries.Count -ne 1 -or $hash -cne $entries[0].SHA256){return @{Outcome='IntegrityFailure';HashMatches=$false;Path=$file}}
    $native=Get-QuietElfHeader $file
    $family=if($Rid.Contains('-musl-')){'Musl'}else{'Gnu'}
    if($native.Machine -ne $ElfMachine -or $family -cne $Libc){return @{Outcome='SkippedIncompatibleHost';HashMatches=$true;Path=$file;SHA256=$hash}}
    try{@{Outcome='Success';HashMatches=$true;Path=$file;SHA256=$hash;SQLiteVersion=(Get-QuietNativeExportString -Path $file -Export 'sqlite3_libversion')}}
    catch{@{Outcome='Failed';HashMatches=$true;Path=$file;SHA256=$hash;Error=$_.Exception.Message}}
}
Export-ModuleMember -Function 'Invoke-QuietScriptProbeContainerRuntime'
