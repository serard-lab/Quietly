function Invoke-QuietScriptUnblockPowerShellHost {
#requires -Version 7.7
<#
.SYNOPSIS
Removes the downloaded-from-Internet mark (Zone.Identifier) from every file of one extracted PowerShell directory.
.DESCRIPTION
Windows Explorer copies the mark of a browser-downloaded archive onto each extracted file; PowerShell then refuses some of its own modules' format files. Only the given directory is changed, links inside it are not followed, and nothing else is removed.
.PARAMETER Path
Extracted PowerShell directory, with pwsh.exe or pwsh at its root.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Path)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Unblock-PowerShellHost.ps1'))),'Execute automation: Unblock-PowerShellHost')){return}
$ErrorActionPreference='Stop'
$directory=Resolve-QuietPowerShellHostDirectory -Path $Path
$scan=Get-QuietMarkedHostFiles -Directory $directory
foreach($file in $scan.Marked){Clear-QuietDownloadMark -Path $file}
$remaining=@($scan.Marked|Where-Object {Test-QuietDownloadMark -Path $_})
if($remaining.Count){throw ('PowerShellHostUnblockIncomplete: '+$remaining[0])}
[pscustomobject]@{Directory=$directory;Scanned=$scan.Scanned;Unblocked=$scan.Marked.Count}
}

function Resolve-QuietPowerShellHostDirectory {
    <#
    .SYNOPSIS
    Resolves the directory to unblock and requires it to be a real directory holding a PowerShell executable at its root.
    .PARAMETER Path
    Directory given by the caller, absolute or relative to the current location.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $directory=[IO.Path]::GetFullPath($Path,$PWD.Path)
    if(![IO.Directory]::Exists($directory)){throw 'PowerShellHostDirectoryMissing'}
    # A link would extend the change to wherever it points.
    if([IO.DirectoryInfo]::new($directory).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'PowerShellHostDirectoryIsLink'}
    if(![IO.File]::Exists([IO.Path]::Combine($directory,'pwsh.exe')) -and ![IO.File]::Exists([IO.Path]::Combine($directory,'pwsh'))){throw 'PowerShellHostExecutableMissing'}
    $directory
}

function Get-QuietMarkedHostFiles {
    <#
    .SYNOPSIS
    Lists the files of a directory tree that carry the downloaded-from-Internet mark, without following links.
    .PARAMETER Directory
    Validated directory.
    .OUTPUTS
    Scanned (number of files read) and Marked (full paths of the marked files).
    #>
    param([Parameter(Mandatory)][string]$Directory)
    $options=[IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories=$true
    # Hidden and system files are scanned too; only links are skipped, so the walk never leaves the directory.
    $options.AttributesToSkip=[IO.FileAttributes]::ReparsePoint
    $marked=[Collections.Generic.List[string]]::new();$scanned=0
    foreach($file in [IO.Directory]::EnumerateFiles($Directory,'*',$options)){
        $scanned++
        if(Test-QuietDownloadMark -Path $file){$marked.Add($file)}
    }
    [pscustomobject]@{Scanned=$scanned;Marked=$marked.ToArray()}
}

function Test-QuietDownloadMark {
    <#
    .SYNOPSIS
    Tells whether one file carries a Zone.Identifier alternate data stream; always false outside Windows.
    .PARAMETER Path
    Existing file.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if(!$IsWindows){return $false}
    [bool](Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue) # coverage: windows-only
}

function Clear-QuietDownloadMark {
    <#
    .SYNOPSIS
    Removes the Zone.Identifier alternate data stream of one file; the file content is unchanged.
    .PARAMETER Path
    File that carries the mark.
    #>
    param([Parameter(Mandatory)][string]$Path)
    # The caller already confirmed the whole operation once.
    Remove-Item -LiteralPath $Path -Stream 'Zone.Identifier' -Confirm:$false -ErrorAction Stop # coverage: windows-only
}

Set-StrictMode -Version Latest
Export-ModuleMember -Function 'Invoke-QuietScriptUnblockPowerShellHost'
