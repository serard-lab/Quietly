#requires -Version 7.7
<#
.SYNOPSIS
Packages discovered, independently versioned source/test modules with source evidence; never publishes them.
.PARAMETER WorkspaceRoot
Quietly root.
.PARAMETER OutputDirectory
New artifact directory.
.PARAMETER RequireReadyToRun
Rejects packages unless the net11.0 engine, and every shipped library distribution such as the Git parser, is verified ReadyToRun for all six release RIDs.
.PARAMETER Module
Optional exact source project names to package; omitted packages are not archived.
#>
[CmdletBinding(SupportsShouldProcess)]param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[Parameter(Mandatory)][string]$OutputDirectory,[switch]$RequireReadyToRun,[string[]]$Module=@())
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop

if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: New-WorkspacePackage')){return}
$ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentDocuments.psm1')) -DisableNameChecking -ErrorAction Stop
$WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path)
$OutputDirectory=[IO.Path]::GetFullPath($OutputDirectory,$PWD.Path)
Assert-QuietPtyPublications $WorkspaceRoot
$identity=Get-QuietWorkspaceIdentity $WorkspaceRoot
foreach($name in $Module){if($name -cnotin @($identity.Projects.Name)){throw ('PackageProjectUnknown: '+$name)}}
$roots=if($Module.Count){$Module}else{@($identity.Projects.Name)}
$selected=@(Get-QuietWorkspaceBuildSelection -WorkspaceRoot $WorkspaceRoot -Module $roots)
foreach($distribution in @(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $selected)){
    $null=Test-QuietBuildManifest $WorkspaceRoot $distribution.Output
}
foreach($rid in @(if($selected -ccontains 'Quietly'){(Get-QuietRuntimeTargets $WorkspaceRoot).Rid})){
    $build=Test-QuietBuildManifest $WorkspaceRoot ('src/Core/src/Quietly/lib/engine/'+$rid)
    if($build.RuntimeIdentifier -cne $rid){throw ('EngineDistributionMissing: '+$rid)}
    if($RequireReadyToRun){
        $portable=Test-QuietBuildManifest $WorkspaceRoot 'src/Core/src/Quietly/lib/engine'
        if($rid -cnotin @($portable.ReadyToRunTargets) -or !$build.ReadyToRun -or $build.Configuration -cne 'Release'){throw ('ReadyToRunDistributionMissing: engine/'+$rid)}
    }
}
if($RequireReadyToRun){
    # A shipped library is precompiled in <output>/<rid> slots that its portable manifest names.
    $shipped=@(Get-QuietWorkspaceProjects $WorkspaceRoot|Where-Object {$_.Name -cin $selected -and !$_.IsTest}|ForEach-Object {$_.Name})
    foreach($distribution in @(Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object {$_.Package -cin $shipped -and $_.Project -cne 'src/Core/src/Quietly/engine/Quietly.Engine.csproj'})){
        $portable=Test-QuietBuildManifest $WorkspaceRoot $distribution.Output
        foreach($rid in (Get-QuietRuntimeTargets $WorkspaceRoot).Rid){
            $slot=Test-QuietBuildManifest $WorkspaceRoot ($distribution.Output+'/'+$rid)
            if($rid -cnotin @($portable.ReadyToRunTargets) -or !$slot.ReadyToRun -or $slot.RuntimeIdentifier -cne $rid -or $slot.Configuration -cne 'Release'){throw ('ReadyToRunDistributionMissing: '+$distribution.Output+'/'+$rid)}
        }
    }
}
if(Test-Path -LiteralPath $OutputDirectory){throw 'PackageOutputAlreadyExists'}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
foreach($repository in $identity.Projects | Where-Object {!$Module.Count -or $_.Name -cin $Module}){
    $source=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $repository.Path);$stage=[IO.Path]::Combine($OutputDirectory,$repository.Name)
    [void][IO.Directory]::CreateDirectory($stage)
    foreach($item in Get-ChildItem -LiteralPath $source -Force){
        if($item.Name -in @('.git','.gitignore','bin','obj','artifacts','engine','fixture','engine-tests','parser-tests','tools','recall-tools','global.json')){continue}
        Copy-Item -LiteralPath $item.FullName -Destination $stage -Recurse
    }
    if(!(Test-Path -LiteralPath ([IO.Path]::Combine($stage,($repository.Name+'.psd1'))))){throw 'PackageManifestMissing'}
    if($repository.Name -eq 'Quietly'){Copy-QuietProductionAgentDocuments -WorkspaceRoot $WorkspaceRoot -ModuleDirectory $stage}
    $files=foreach($file in Get-ChildItem -LiteralPath $stage -Recurse -File|Sort-Object FullName){@{Path=[IO.Path]::GetRelativePath($stage,$file.FullName).Replace('\','/');SHA256=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash;Bytes=$file.Length}}
    Write-WorkspaceJson ([IO.Path]::Combine($OutputDirectory,($repository.Name+'.manifest.json'))) @{Module=$repository.Name;Revision=$identity.Repository.Revision;Tree=$identity.Repository.Tree;Dirty=$identity.Repository.Dirty;SourceSHA256=$repository.SourceSHA256;Files=@($files)}
    $archive=[IO.Path]::Combine($OutputDirectory,($repository.Name+'.zip'))
    $output=[IO.FileStream]::new($archive,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None,32768,$true)
    $zip=[IO.Compression.ZipArchive]::new($output,[IO.Compression.ZipArchiveMode]::Create,$false,[Text.Encoding]::UTF8)
    try{
        [string[]]$paths=@(Get-ChildItem -LiteralPath $stage -Recurse -File|ForEach-Object{$_.FullName})
        [Array]::Sort($paths,[StringComparer]::Ordinal)
        foreach($file in $paths){
            $relative=$repository.Name+'/'+[IO.Path]::GetRelativePath($stage,$file).Replace('\','/')
            $entry=$zip.CreateEntry($relative,[IO.Compression.CompressionLevel]::Optimal)
            $entry.LastWriteTime=[DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $entry.ExternalAttributes=-2119958528
            $inputStream=[IO.FileStream]::new($file,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read,32768,$true)
            $entryStream=$entry.Open()
            try{[void]$inputStream.CopyToAsync($entryStream).GetAwaiter().GetResult()}finally{$entryStream.Dispose();$inputStream.Dispose()}
        }
    }finally{$zip.Dispose();$output.Dispose()}
    [pscustomobject]@{Module=$repository.Name;Archive=$archive;SHA256=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash;Published=$false}
}
