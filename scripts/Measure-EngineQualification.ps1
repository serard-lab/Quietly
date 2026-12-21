#requires -Version 7.7
<#
.SYNOPSIS
Measures the line and branch coverage (coverlet.console) and, on request, the mutation score (Stryker.NET) of the C# engine, and reports each one apart.
.DESCRIPTION
Coverage runs the four modes of the built C# engine case runner on a scratch copy. Mutation is a campaign: it runs
only with -Measure Mutation, on a scratch copy of the engine sources, through the MSTest adapter of the cases. Both
write engine-qualification.json and report.md; neither builds, commits or publishes anything.
.PARAMETER Measure
Coverage (default), Mutation, or both.
.PARAMETER Mutate
Stryker mutate globs that bound a mutation run, for example '**/RecallOptions.cs'; the result is then partial.
.PARAMETER Concurrency
Stryker workers (default 2).
.PARAMETER RunDirectory
New output directory; defaults to artifacts/engine-qualification/<UTC stamp>.
.PARAMETER ToolsDirectory
Cache of the pinned tools; defaults to .cache/engine-tools.
.PARAMETER Offline
Requires the pinned tools to be cached already.
.PARAMETER TimeoutSeconds
Deadline of each coverage mode (at most 3600) and of the mutation campaign (default 7200).
.PARAMETER WorkspaceRoot
Repository root; defaults to the parent of this scripts directory.
.EXAMPLE
./scripts/Measure-EngineQualification.ps1
.EXAMPLE
./scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'
#>
[CmdletBinding(SupportsShouldProcess)]
param([string[]]$Measure=@('Coverage'),[string[]]$Mutate=@(),[ValidateRange(1,64)][int]$Concurrency=2,[string]$RunDirectory,[string]$ToolsDirectory,[switch]$Offline,[ValidateRange(60,7200)][int]$TimeoutSeconds=7200,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Measure-EngineQualification')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineQualification.psm1')) -DisableNameChecking -ErrorAction Stop
# -File passes a comma list as one string: split it here so CI and a terminal name the values the same way.
$Measure=@($Measure|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_}|Select-Object -Unique)
$Mutate=@($Mutate|ForEach-Object {$_ -split ','}|ForEach-Object {$_.Trim()}|Where-Object {$_})
$outcome=Invoke-QuietEngineQualification -WorkspaceRoot $WorkspaceRoot -Measure $Measure -Mutate $Mutate -Concurrency $Concurrency -RunDirectory $RunDirectory -ToolsDirectory $ToolsDirectory -Offline:$Offline -TimeoutSeconds $TimeoutSeconds
$outcome
if($outcome.Failed){throw "Engine measurement failed. See $($outcome.Markdown)"}
