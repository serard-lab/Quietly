#requires -Version 7.7
#requires -PSEdition Core
<#
.SYNOPSIS
Checks or writes docs/README-dev-workflow.md, the document generated from the Quietly development flow.
.DESCRIPTION
The document lists the tasks of the flow, draws each line and lists the routes, from the description that
Quietly.DevWorkflow holds. It is never edited by hand.

Default mode loads and validates the description, renders it and compares: a document that is missing or
that differs stops with DevWorkflowDocsStale, and nothing is written. -Apply writes the document when it
differs, and supports -WhatIf and -Confirm. Neither mode needs a build, a process or the network.
.PARAMETER WorkspaceRoot
Checkout whose description is rendered. Defaults to the checkout that holds this script.
.PARAMETER Path
Document to check or write. Defaults to docs/README-dev-workflow.md of the checkout.
.PARAMETER Apply
Writes the document when it differs from the description.
.EXAMPLE
pwsh -NoProfile -File scripts/Sync-DevWorkflowDocs.ps1
Reports whether the document is current; writes nothing.
.EXAMPLE
pwsh -NoProfile -File scripts/Sync-DevWorkflowDocs.ps1 -Apply
Writes the document after a change of the description.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot),
    [string]$Path,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/DevWorkflowDocs.psm1')) -DisableNameChecking -ErrorAction Stop
$call=@{WorkspaceRoot=$WorkspaceRoot;Apply=$Apply}
if($Path){$call['Path']=$Path}
$target=if($Path){$Path}else{[IO.Path]::Combine($WorkspaceRoot,'docs','README-dev-workflow.md')}
# The check reads and compares under -WhatIf too: only the write of -Apply is an effect, and it is decided here.
$write=$Apply -and $PSCmdlet.ShouldProcess($target,'Write the document of the development flow when it differs')
# Started with -File, this script owns the global preference, which would also stop the loading of the
# description. From here the decision travels as the explicit -WhatIf of the call.
$WhatIfPreference=$false
Sync-QuietDevWorkflowDocument @call -WhatIf:($Apply -and !$write) -Confirm:$false
