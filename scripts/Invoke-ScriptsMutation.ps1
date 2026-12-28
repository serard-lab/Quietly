#requires -Version 7.7
<#
.SYNOPSIS
Mutation testing of the scripts/lib modules with PSMutant: each mutant runs the module's unit tests in a sandbox copy, and every module must score 100 %.
.PARAMETER Target
Module base names from test/scripts/psmutant.config.json (a CI batch); every module when omitted.
.PARAMETER Workers
PSMutant workers, each a pwsh process with its own sandbox copy; 0 (default) means the processors less one, at most
four: one run stops scaling there, so a larger campaign is split into batches (-Target) run side by side.
.PARAMETER Seed
Test seed shared by the baseline and every mutant run; generated and recorded when omitted.
.PARAMETER Headless
Disables the visible monitor (CI).
.PARAMETER RunDirectory
New run directory; defaults under the scripts-mutation report root.
.PARAMETER TimeoutSeconds
Wall-clock limit of the mutant loop (default 3600).
.PARAMETER WorkspaceRoot
Repository root; defaults to the parent of this scripts directory.
.PARAMETER ConfigPath
PSMutant configuration; defaults to <WorkspaceRoot>/test/scripts/psmutant.config.json.
.PARAMETER Offline
Requires the pinned test tools to be cached already.
.PARAMETER NoCache
Runs every mutant, without -Incremental, and leaves the cached reports untouched.
.PARAMETER RefreshCache
Runs every mutant, then saves the new report into the cache (CI input script_mutation_no_input_cache).
.PARAMETER CacheDirectory
Cache of the previous reports, one slot per selection of modules; defaults to <WorkspaceRoot>/.cache/script-mutation.
.PARAMETER ToolsDirectory
Cache of the pinned test tools; defaults to <WorkspaceRoot>/.cache/test-tools.
.PARAMETER NoDefenderExclusion
Keeps Defender scanning the campaign's temporary directory. Otherwise, on Windows, an elevated guardian outside the
process tree excludes it until the campaign ends; the directory is deleted, then the exclusion removed, in every case.
An unelevated campaign goes without the exclusion unless -AllowElevationPrompt is given.
.PARAMETER AllowElevationPrompt
Lets an unelevated campaign ask for administrator rights, through one Windows elevation prompt, for that exclusion.
Without it a campaign never asks for elevation.
.PARAMETER Resume
Earlier run directory whose partial PSMutant report the campaign continues; its seed is kept unless -Seed is given.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string[]]$Target=@(),[ValidateRange(0,64)][int]$Workers=0,[ValidateRange(0,2147483647)][int]$Seed=0,[switch]$Headless,[string]$RunDirectory,[ValidateRange(60,86400)][int]$TimeoutSeconds=3600,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))),[string]$ConfigPath,[switch]$Offline,[switch]$NoCache,[switch]$RefreshCache,[string]$CacheDirectory,[string]$ToolsDirectory,[switch]$NoDefenderExclusion,[switch]$AllowElevationPrompt,[string]$Resume)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-ScriptsMutation')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Invoke-ScriptsMutation.psm1')) -DisableNameChecking -ErrorAction Stop
if([string]::IsNullOrWhiteSpace($ConfigPath)){$ConfigPath=[IO.Path]::Combine($WorkspaceRoot,'test','scripts','psmutant.config.json')}
# -File passes a comma list as one string: split it here so CI and a terminal name the modules the same way.
$Target=@($Target|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_})
$outcome=Invoke-QuietScriptInvokeScriptsMutation -WorkspaceRoot $WorkspaceRoot -ConfigPath $ConfigPath -Target $Target -Workers $Workers -Seed $Seed -Headless:$Headless -RunDirectory $RunDirectory -TimeoutSeconds $TimeoutSeconds -Offline:$Offline -NoCache:$NoCache -RefreshCache:$RefreshCache -CacheDirectory $CacheDirectory -ToolsDirectory $ToolsDirectory -NoDefenderExclusion:$NoDefenderExclusion -AllowElevationPrompt:$AllowElevationPrompt -Resume $Resume
$outcome
if($outcome.ExitCode -ne 0){throw "Scripts mutation $($outcome.State); passed=$($outcome.Passed). See $($outcome.Markdown)"}
