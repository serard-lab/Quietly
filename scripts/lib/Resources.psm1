#requires -Version 7.7

Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
function Test-QuietResourceAssemblyType {
    <#
    .SYNOPSIS
    Reports whether a managed type name is already resolvable in the current process.
    .PARAMETER AssemblyType
    Qualified managed type name to resolve.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AssemblyType)
    return $null -ne ($AssemblyType -as [type])
}

function Import-QuietResourceAssembly {
    <#
    .SYNOPSIS
    Loads an assembly from a checksum-verified resource path.
    .PARAMETER Path
    Absolute path to the verified assembly file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    return [Reflection.Assembly]::LoadFrom($Path)
}

function Assert-QuietResource {
    <#
    .SYNOPSIS
    Verifies a pinned resource, restores its package when necessary, and optionally loads a managed type.
    .PARAMETER WorkspaceRoot
    Source workspace owning the resource manifest and restore script.
    .PARAMETER RelativePath
    Exact module-relative path declared by dependencies.lock.json.
    .PARAMETER AssemblyType
    Optional managed type whose assembly must match the pinned resource.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot=(Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),[Parameter(Mandatory)][string]$RelativePath,[string]$AssemblyType)
    $module=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly')
    $manifest=Get-Content -LiteralPath ([IO.Path]::Combine($module,'resources/dependencies.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
    $entries=@($manifest.Files|Where-Object Path -CEQ $RelativePath)
    if($entries.Count -ne 1 -or $RelativePath -notmatch '^resources/[A-Za-z0-9_./-]+$' -or $RelativePath -match '(^|/)\.\.(/|$)'){throw ('ResourceNotDeclared: '+$RelativePath)}
    # PSMutant-Equivalent: 0 -> (-1): the line above throws unless exactly one entry declares the path, so the first entry is also the last one.
    $entry=$entries[0];$path=[IO.Path]::Combine($module,$RelativePath)
    $exists=Test-Path -LiteralPath $path -PathType Leaf
    $intact={(Get-FileHash -LiteralPath $path).Hash -ceq $entry.SHA256}
    $valid=$exists -and (& $intact)
    $restored=$false
    if(!$valid){
        if($entry.Package -ceq 'quietcli-pty'){throw ('SourceBuiltResourceMissing: '+$RelativePath+'; run Build-PtyBridge.ps1 explicitly.')}
        if(!$PSCmdlet.ShouldProcess($path,('Restore checksum-pinned package '+$entry.Package))){return [pscustomobject]@{State='Planned';Path=$path;Loaded=$false;Restored=$false}}
        if($exists){Write-Host ('Progress: Replace pinned resource with mismatched checksum '+$RelativePath)}
        else{Write-Host ('Progress: Extract pinned resource for this checkout '+$RelativePath)}
        $restoreScript=[IO.Path]::Combine($WorkspaceRoot,'scripts','Restore-CoreResources.ps1')
        if(!(Test-Path -LiteralPath $restoreScript -PathType Leaf)){$restoreScript=[IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),'Restore-CoreResources.ps1')}
        $null=& $restoreScript -WorkspaceRoot $WorkspaceRoot -IncludePackage $entry.Package -Confirm:$false
        $restored=$true
    }
    if(!(Test-Path -LiteralPath $path) -or !(& $intact)){throw ('ResourceIntegrityFailed: '+$RelativePath)}
    $loaded=$false
    if($AssemblyType){
        $type=$AssemblyType -as [type]
        if(Test-QuietResourceAssemblyType -AssemblyType $AssemblyType){
            # PSMutant-Equivalent: -cne -> -ne: the integrity check above proved the pinned digest to be the uppercase hexadecimal text Get-FileHash returns, as is the digest compared here.
            if((Get-FileHash -LiteralPath $type.Assembly.Location).Hash -cne $entry.SHA256){throw 'ResourceAssemblyConflict: restart PowerShell before loading a different assembly.'}
        }
        $null=Import-QuietResourceAssembly -Path $path
        if(!(Test-QuietResourceAssemblyType -AssemblyType $AssemblyType)){throw ('ResourceAssemblyTypeMissing: '+$AssemblyType)}
        $loaded=$true
    }
    [pscustomobject]@{State='Ready';Path=$path;SHA256=$entry.SHA256;Restored=$restored;Loaded=$loaded}
}

# Alias registration is module API setup and must remain available when consumers import under -WhatIf.
Set-Alias -Name Ensure-QuietResource -Value Assert-QuietResource -WhatIf:$false
Export-ModuleMember -Function 'Assert-QuietResource' -Alias 'Ensure-QuietResource'
