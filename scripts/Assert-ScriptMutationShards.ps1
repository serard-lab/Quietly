#requires -Version 7.7
<#
.SYNOPSIS
Accepts the script mutation campaign only when the result.json files of the CI batches cover every selected module once, each batch passing.
.PARAMETER ReportRoot
Downloaded batch artifacts; every result.json below it is read.
.PARAMETER OutputPath
New completion receipt destination; an existing file is rejected.
.PARAMETER WorkspaceRoot
Checkout supplying the authoritative PSMutant configuration.
.PARAMETER ConfigPath
PSMutant configuration; defaults to <workspace>/test/scripts/psmutant.config.json.
.PARAMETER Target
Selected module names; only their batches are required. Omitted, every configured module is required.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$ReportRoot,[Parameter(Mandatory)][string]$OutputPath,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))),[string]$ConfigPath,[string[]]$Target)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($OutputPath,'Verify every script mutation batch and save a completion receipt')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptMutationConfig.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptMutationReport.psm1')) -DisableNameChecking -ErrorAction Stop
if([string]::IsNullOrWhiteSpace($ConfigPath)){$ConfigPath=[IO.Path]::Combine($WorkspaceRoot,'test','scripts','psmutant.config.json')}
$config=Read-QuietScriptMutationConfig -Path $ConfigPath -WorkspaceRoot $WorkspaceRoot
$Target=@($Target|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_})
# A selective run qualifies only the modules its changes reach; each one must still be complete.
if($PSBoundParameters.ContainsKey('Target') -and !$Target.Count){throw 'ScriptMutationTargetSelectionEmpty'}
$modules=@(Select-QuietScriptMutationModules -Config $config -Name $Target)
$results=@(Read-QuietScriptMutationResults -ReportRoot $ReportRoot)
$receipt=Assert-QuietScriptMutationShards -Modules $modules -Results $results
$destination=[IO.Path]::GetFullPath($OutputPath,$PWD.ProviderPath)
if([IO.File]::Exists($destination)){throw 'ScriptMutationCompletionReceiptExists'}
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
[IO.File]::WriteAllText($destination,($receipt|ConvertTo-Json -Depth 4)+"`n",[Text.UTF8Encoding]::new($false))
$receipt
