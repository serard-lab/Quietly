#requires -Version 7.7
<#
.SYNOPSIS
Lists the surviving script mutants that the mutation gate counts in downloaded CI batch artifacts, without the declared equivalents.
.DESCRIPTION
Reads every result.json below ReportRoot and returns {File, Line, Function, Operator, Description} for each survivor
that neither the PSMutant configuration nor a PSMutant-Equivalent comment right above its line declares equivalent.
The comments are read from WorkspaceRoot: run it on a checkout of the revision the batches tested. Writes nothing.
.PARAMETER ReportRoot
Downloaded batch artifacts, such as the output of gh run download; every result.json below it is read.
.PARAMETER WorkspaceRoot
Checkout of the tested revision, supplying the PSMutant configuration and the inline declarations.
.PARAMETER ConfigPath
PSMutant configuration; defaults to <workspace>/test/scripts/psmutant.config.json.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$ReportRoot,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))),[string]$ConfigPath)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($ReportRoot,'List the counted survivors of the script mutation batches (read-only)')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptMutationConfig.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptMutationReport.psm1')) -DisableNameChecking -ErrorAction Stop
if([string]::IsNullOrWhiteSpace($ConfigPath)){$ConfigPath=[IO.Path]::Combine($WorkspaceRoot,'test','scripts','psmutant.config.json')}
$config=Read-QuietScriptMutationConfig -Path $ConfigPath -WorkspaceRoot $WorkspaceRoot
Get-QuietScriptMutationSurvivors -Modules $config.Modules -Results @(Read-QuietScriptMutationResults -ReportRoot $ReportRoot) -WorkspaceRoot $WorkspaceRoot
