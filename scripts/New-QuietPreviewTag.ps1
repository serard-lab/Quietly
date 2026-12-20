#requires -Version 7.7
<#
.SYNOPSIS
Creates a local annotated timestamp preview tag or an exact module release tag.
.DESCRIPTION
Without Version, tags the exact HEAD of a clean repository without committing or pushing.
With Version and versions differing from HEAD, commits the manifest edits on the current work branch
only; no tag is created and no branch is pushed. Deliver that commit through a pull request.
With Version matching HEAD (or NoCommit), creates annotated tags and pushes exactly those tags once HEAD
is contained in the remote delivery branch, unless NoPush. With PushTag, atomically pushes existing local
release tags after the same delivery check. Existing release tags are rejected locally and remotely.
WhatIf permits a dirty checkout and uses local metadata only, without writes or network calls.
.PARAMETER WorkspaceRoot
QuietCli2 repository root; defaults to this script's checkout, independently of the current directory.
.PARAMETER Timestamp
Optional reproducible instant; defaults to the current UTC time at invocation.
.PARAMETER Release
Uses the public module namespace and complete manifest version; pushing this tag requests publication.
.PARAMETER Module
Exactly one independently versioned source component (alias or full package name, not All); release creation
requires its public packaging capability. Release several modules together with Invoke-QuietRelease.ps1.
.PARAMETER Version
Requested version; selects the commit/tag/push release mode instead of legacy local timestamp tagging.
.PARAMETER Preview
Explicit positive preview number, or null to detect the next numeric preview from local and remote tags.
.PARAMETER NextPreview
Detects the next numeric preview of the selected package from local and remote tags.
.PARAMETER NoCommit
Requires selected manifest versions already committed; skips automatic version edits and commit.
.PARAMETER NoPush
Creates only local tags; still reads remote tags to detect existing identities.
.PARAMETER PushTag
Existing local annotated release tags to push atomically, including every member of their batch.
.PARAMETER Remote
Configured Git remote, origin by default.
.PARAMETER DeliveryBranch
Protected remote branch that must already contain the tagged commit, develop by default.
.PARAMETER Message
Optional release commit message.
.EXAMPLE
./scripts/New-QuietPreviewTag.ps1 -WhatIf
.EXAMPLE
$tag = ./scripts/New-QuietPreviewTag.ps1
.EXAMPLE
./scripts/New-QuietPreviewTag.ps1 -PushTag Quietly/v0.2.0-preview1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium',DefaultParameterSetName='Local')]
param(
    [string]$WorkspaceRoot = (Split-Path $PSScriptRoot -Parent),
    [Parameter(ParameterSetName='Local')][DateTimeOffset]$Timestamp = [DateTimeOffset]::UtcNow,
    [Parameter(ParameterSetName='Local')][switch]$Release,
    [string[]]$Module=@('Core'),
    [Parameter(Mandatory,ParameterSetName='Publish')][string]$Version,
    [Parameter(ParameterSetName='Publish')][Nullable[int]]$Preview,
    [Parameter(ParameterSetName='Publish')][switch]$NextPreview,
    [Parameter(ParameterSetName='Publish')][switch]$NoCommit,
    [Parameter(ParameterSetName='Publish')][switch]$NoPush,
    [Parameter(Mandatory,ParameterSetName='PushTags')][string[]]$PushTag,
    [Parameter(ParameterSetName='Publish')][Parameter(ParameterSetName='PushTags')][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Remote='origin',
    [Parameter(ParameterSetName='Publish')][Parameter(ParameterSetName='PushTags')][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._/-]*\z')][string]$DeliveryBranch='develop',
    [Parameter(ParameterSetName='Publish')][string]$Message
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/New-QuietPreviewTag.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptNewQuietPreviewTag @PSBoundParameters
