# Objectif : Vérifier le bootstrap sans autoload dans un processus isolé, avec une longue ligne synthétique.
#requires -Version 7.7
<#
.SYNOPSIS
Checks that the engine-independent CI process reader rejects an oversized unterminated record.
.PARAMETER WorkspaceRoot
QuietCli2 workspace.
#>
[CmdletBinding()]param([string]$WorkspaceRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false);[Console]::InputEncoding=$utf8;[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
. ([IO.Path]::Combine($WorkspaceRoot,'scripts/Initialize-CiProcess.ps1'))
$fixture=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/fixture/QuietCli.Fixture.dll')
# The reader's first cmdlets would auto-load these modules, and the first auto-load reads the module analysis cache of
# every PSModulePath entry: memory that grows with the host's installed modules, not with the record. Load them first.
Import-Module Microsoft.PowerShell.Management,Microsoft.PowerShell.Utility -ErrorAction Stop
$before=[GC]::GetTotalMemory($true);$rejected=$false
try{$null=Invoke-CiProcess -FilePath dotnet -ArgumentList @($fixture,'emit','16777216') -MaxRecordChars 8192 -OnOutput {param($e,$s)}}catch{$rejected=$_.Exception.Message -eq 'CiRecordTooLarge'}
$delta=[GC]::GetTotalMemory($true)-$before
@{Rejected=$rejected;ManagedDeltaBytes=$delta;ExpectedNativeBytes=16777216}|ConvertTo-Json -Compress
