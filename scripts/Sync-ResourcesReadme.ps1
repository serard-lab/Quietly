#requires -Version 7.7
<#
.SYNOPSIS
Checks or regenerates docs/resources/README.md from resource locks and source references.
.PARAMETER WorkspaceRoot
Repository to inspect.
.PARAMETER Apply
Writes generated documentation through ShouldProcess.
.PARAMETER SourceDirectory
Directories, relative to WorkspaceRoot, searched for sources that reference resources. Defaults to scripts, src and
test, so scratch trees such as .claude_tmp are never read.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[switch]$Apply,[string[]]$SourceDirectory=@('scripts','src','test'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ResourceDocumentation.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Sync-DocsCredits.psm1')) -DisableNameChecking -ErrorAction Stop
$expected=Get-QuietResourceDocumentation $WorkspaceRoot -SourceDirectory $SourceDirectory
$credits=Format-QuietDocsCreditsBlock -Link '../../CREDITS.md'
$expected+="`n"+$credits+"`n"
$path=[IO.Path]::Combine($WorkspaceRoot,'docs/resources/README.md')
$current=if(Test-Path $path){ConvertTo-QuietLfText ([IO.File]::ReadAllTextAsync($path,[Text.Encoding]::UTF8).GetAwaiter().GetResult())}else{$null}
$stale=$current -cne $expected
if($stale -and !$Apply){throw 'ResourcesReadmeStale: run Sync-ResourcesReadme.ps1 -Apply after reviewing resource changes.'}
if($stale -and $PSCmdlet.ShouldProcess($path,'Write resource inventory and dependencies')){
    [void][IO.Directory]::CreateDirectory((Split-Path $path -Parent))
    [void][IO.File]::WriteAllTextAsync($path,$expected,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
}
[pscustomobject]@{Check='Resources';State=$(if($stale -and $WhatIfPreference){'Planned'}else{'Success'});Path=$path;Updated=$stale -and $Apply -and !$WhatIfPreference}
