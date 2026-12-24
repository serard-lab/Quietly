#requires -Version 7.7
<#
.SYNOPSIS
Removes the projects that .claude.json lists twice because of the case of the drive letter, or undoes it with -Undo.
.DESCRIPTION
Claude Code keeps one entry per project path, so a folder opened as c:/code/app and as C:/code/app has two. An entry
is removed only when its twin holds the same content. The file is first copied to <file>.<UTC stamp>.bak, and every
other byte stays as it is. -Undo puts the newest backup back and keeps the replaced file as <file>.<UTC stamp>.undone.
Both refuse to run while a claude process runs; -WhatIf only warns.
.PARAMETER Keep
Drive letter case of the entry kept: Lower (default) or Upper.
.PARAMETER Undo
Restores the newest backup instead of removing anything.
.PARAMETER Path
Configuration file; defaults to .claude.json in the user profile.
#>
[CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='Remove')]
param(
    [Parameter(ParameterSetName='Remove')][ValidateSet('Lower','Upper',IgnoreCase=$false)][string]$Keep,
    [Parameter(Mandatory,ParameterSetName='Undo')][switch]$Undo,
    [string]$Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ClaudeConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptRemoveDuplicateClaudeProject @PSBoundParameters
