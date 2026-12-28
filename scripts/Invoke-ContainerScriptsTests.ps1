#requires -Version 7.7
<#
.SYNOPSIS
Runs the script tests (test/scripts) of a Git snapshot of the checkout in a disposable Alpine .NET SDK container, to measure Linux results and coverage locally.
.PARAMETER WorkspaceRoot
Repository root; defaults to the parent of this scripts directory.
.PARAMETER RunDirectory
New host run directory; defaults under the container-scripts-tests report root.
.PARAMETER Image
Image reference; defaults to mcr.microsoft.com/dotnet/sdk:<global.json SDK>-alpine3.24.
.PARAMETER ContainerRuntime
podman or docker; empty reads the checkout .env, then prefers Podman.
.PARAMETER Pull
Pulls a missing image; without it a missing image fails with ContainerScriptsTestsImageMissing.
.PARAMETER Kind
Unit, Integration or All (default).
.PARAMETER Path
Test files or directories relative to test/scripts; the run becomes partial.
.PARAMETER Seed
Property and fuzz seed; generated and recorded by the guest when omitted.
.PARAMETER CoveragePlan
Optional CI plan of previously measured coverage groups. Requires a coverage run.
.PARAMETER Coverage
Measures coverage against test/scripts/coverage.targets.psd1 and enforces its threshold.
.PARAMETER SkipBuild
Skips the guest Initialize-Workspace -Restore and Build-Workspace -Suite Git steps.
.PARAMETER BuildArtifactDirectory
Directory of the shared CI build archive (build.zip and receipt.json) of the checkout's HEAD commit. The guest installs
and verifies it instead of compiling Core and Git. Refused with SkipBuild.
.PARAMETER TimeoutSeconds
Deadline of the guest test worker (default 3600).
.PARAMETER ThrottleLimit
Guest worker processes run at once; 0 (default) uses every guest processor but two, at least one.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot),[string]$RunDirectory,[string]$Image,[AllowEmptyString()][ValidateSet('','podman','docker')][string]$ContainerRuntime,[switch]$Pull,[ValidateSet('Unit','Integration','All')][string]$Kind='All',[string[]]$Path=@(),[ValidateRange(0,2147483647)][int]$Seed=0,[string]$CoveragePlan,[switch]$Coverage,[switch]$SkipBuild,[string]$BuildArtifactDirectory,[ValidateRange(1,6600)][int]$TimeoutSeconds=3600,[ValidateRange(0,64)][int]$ThrottleLimit=0)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-ContainerScriptsTests')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ContainerScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
$summary=Invoke-QuietContainerScriptsTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Image $Image -ContainerRuntime $ContainerRuntime -Pull:$Pull -Kind $Kind -Path $Path -Seed $Seed -CoveragePlan $CoveragePlan -Coverage:$Coverage -SkipBuild:$SkipBuild -BuildArtifactDirectory $BuildArtifactDirectory -TimeoutSeconds $TimeoutSeconds -ThrottleLimit $ThrottleLimit -Confirm:$false
[pscustomobject]@{State=$summary.State;Passed=$summary.Report.Passed;Failed=$summary.Report.Failed;Coverage=$summary.Report.Coverage;Image=$summary.Image.Id;Snapshot=$summary.Source.Snapshot;Dirty=$summary.Source.Dirty;Cleanup=$summary.Cleanup;RunDirectory=$summary.RunDirectory}
$reason=if($summary.Error){$summary.Error}else{[string]$summary.Report.Failed+' failed test(s)'}
if($summary.State -ne 'Success'){throw ('Container script tests '+$summary.State+': '+$reason+'. See '+$summary.RunDirectory)}
