#requires -Version 7.7
<#
.SYNOPSIS
Exports, verifies, rebinds, or installs compiled distributions shared by GitHub CI jobs.
.PARAMETER Mode
Export, Verify an archive, Rebind a verified cache to the current revision, or Import.
.PARAMETER WorkspaceRoot
Checkout of the revision that produced the distributions.
.PARAMETER Directory
Directory containing build.zip and its checksum receipt.
.PARAMETER Revision
Exact checkout revision, normally GITHUB_SHA.
.PARAMETER Baseline
Includes the optional IL engine publications, the candidates of the ReadyToRun benchmark, in an export or validates
the cached variant.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Export','Verify','Rebind','Import')][string]$Mode,
    [string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),
    [string]$Directory='./artifacts/ci-build',
    [ValidatePattern('\A[a-f0-9]{40}\z')][string]$Revision=$env:GITHUB_SHA,
    [switch]$Baseline
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(!$Revision -or ($Baseline -and $Mode -cnotin @('Export','Rebind'))){throw 'CiBuildArtifactArgumentsInvalid'}
$root=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path)
$directoryPath=[IO.Path]::GetFullPath($Directory,$PWD.Path)
$archivePath=[IO.Path]::Combine($directoryPath,'build.zip')
$receiptPath=[IO.Path]::Combine($directoryPath,'receipt.json')
$baselinePath='artifacts/ci-build-baseline'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
$libraries=@(Get-QuietWorkspaceBuildProjects $root | ForEach-Object {
    if($_.Output -cnotmatch '\A(src/.+?/lib)/'){throw "CiBuildArtifactOutputOutsideModuleLib: $($_.Output)"}
    $Matches[1]
} | Sort-Object -Unique)
if(!$libraries.Count){throw 'CiBuildArtifactOutputsMissing'}
if(!$PSCmdlet.ShouldProcess($directoryPath,"$Mode compiled CI distributions")){return}

if($Mode -ceq 'Export'){
    if([IO.File]::Exists($archivePath) -or [IO.File]::Exists($receiptPath)){throw 'CiBuildArtifactAlreadyExists'}
    [void][IO.Directory]::CreateDirectory($directoryPath)
    $paths=@($libraries)
    if($Baseline){$paths+=$baselinePath}
    $zip=[IO.Compression.ZipFile]::Open($archivePath,[IO.Compression.ZipArchiveMode]::Create)
    try{
        foreach($path in $paths){
            $source=[IO.Path]::Combine($root,$path)
            foreach($file in Get-ChildItem -LiteralPath $source -File -Recurse -Force){
                if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CiBuildArtifactLinkRejected'}
                $relative=[IO.Path]::GetRelativePath($root,$file.FullName).Replace('\','/')
                $null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$file.FullName,$relative,[IO.Compression.CompressionLevel]::Fastest)
            }
        }
    }finally{$zip.Dispose()}
    $receipt=[ordered]@{SchemaVersion=1;Revision=$Revision;SHA256=(Get-FileHash -LiteralPath $archivePath).Hash;Baseline=[bool]$Baseline}
    [IO.File]::WriteAllText($receiptPath,($receipt | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    return
}

$receipt=Get-Content -LiteralPath $receiptPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
if($receipt.SchemaVersion -ne 1 -or $receipt.Baseline -isnot [bool] -or
    $receipt.SHA256 -cne (Get-FileHash -LiteralPath $archivePath).Hash){throw 'CiBuildArtifactReceiptMismatch'}
if($Mode -ceq 'Rebind'){
    if($receipt.Baseline -ne [bool]$Baseline){throw 'CiBuildArtifactVariantMismatch'}
    # The cache key fingerprints every build input; the checksum protects the cached archive.
    # Rebinding lets downstream jobs retain their exact-revision artifact contract.
    $receipt.Revision=$Revision
    [IO.File]::WriteAllText($receiptPath,($receipt | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    return
}
if($receipt.Revision -cne $Revision){throw 'CiBuildArtifactReceiptMismatch'}
if($Mode -ceq 'Verify'){return}

$paths=@($libraries)
if($receipt.Baseline){$paths+=$baselinePath}
$staging=[IO.Directory]::CreateTempSubdirectory('quietly-build-').FullName
try{
    [IO.Compression.ZipFile]::ExtractToDirectory($archivePath,$staging)
    foreach($path in $paths){
        if(![IO.Directory]::Exists([IO.Path]::Combine($staging,$path))){throw "CiBuildArtifactDistributionMissing: $path"}
        if(Test-Path -LiteralPath ([IO.Path]::Combine($root,$path))){throw "CiBuildArtifactDestinationExists: $path"}
    }
    foreach($path in $paths){
        $source=[IO.Path]::Combine($staging,$path)
        $target=[IO.Path]::Combine($root,$path)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        # Copy preserves the workspace layout when RUNNER_TEMP is on another volume.
        Copy-Item -LiteralPath $source -Destination $target -Recurse -Force
        if($IsLinux){
            foreach($apphost in Get-ChildItem -LiteralPath $target -Filter 'Quietly.Engine' -File -Recurse){
                [IO.File]::SetUnixFileMode($apphost.FullName,[IO.File]::GetUnixFileMode($apphost.FullName) -bor [IO.UnixFileMode]::UserExecute)
            }
        }
    }
}finally{[IO.Directory]::Delete($staging,$true)}
Write-Host "Installed compiled CI distributions for $Revision."
