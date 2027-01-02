#requires -Version 7.7
#requires -PSEdition Core
<#
.SYNOPSIS
Shows where the Quietly development flow stands on the current branch, or runs one of its tasks.
.DESCRIPTION
The flow is the description that Quietly.DevWorkflow holds: which tasks a branch kind goes through, in which
order, and which of them need a person's authorization. This entry point loads the checkout's own build
through Invoke-Quiet.ps1 and hands it to the flow.

Without a task, or with "status", it observes the repository and prints each task of the branch with its
state. "next" runs the first task that is ready as is. Any other word runs that task. The parameters of a
task follow as Name=Value words; repeat a name to give a list.

A task runs its steps one process each, and stops at the first that fails. A task that needs an
authorization runs only with -Authorize and its action; merge, release and tag also need -Typed and their
target in full. With -WhatIf nothing starts and none is needed: the steps are printed as planned.
The observation itself is read-only and runs in every case.

At a keyboard the Host console asks what is missing: the parameters that the task declares with Ask, then
the authorization, which the answer of the person gives for that task, once. Without a task it opens the
board: the status, a task to choose, its result, again. A redirected stream, a script or an agent gets the
Plain console, which never asks.
.PARAMETER Task
status, next, or a task of the flow: start, prepare, check, commit, plan, push, open, watch, merge, finish, release, tag.
.PARAMETER Argument
Parameters of the task, as Name=Value words.
.PARAMETER Workspace
Where start works: checkout or worktree. Defaults to what the flow says for the kind of branch.
.PARAMETER Authorize
Action that a person authorized for this call, such as Push.
.PARAMETER Typed
Target typed in full for a task that asks for it: the pull request number or the version.
.PARAMETER WorkspaceRoot
Checkout or worktree to work in. Defaults to the checkout that holds this script.
.PARAMETER Console
Auto (default), Host, Spectre or Plain. Auto is Host when input and output are a terminal, and Plain
otherwise. Spectre draws menus moved with the arrow keys and a live panel of the running steps, with the
Spectre.Console assembly of the checkout's build; it needs a terminal.
.PARAMETER AsObject
Returns the result object instead of printing lines, and leaves the verdict to the caller.
.EXAMPLE
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1
Prints the status of the current branch.
.EXAMPLE
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 commit 'Message=Read duplicate keys'
Runs the commit task with its message.
.EXAMPLE
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 push -Authorize Push -WhatIf
Prints what push would run, and starts nothing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Position=0)][ValidateNotNullOrEmpty()][string]$Task='status',
    [Parameter(Position=1,ValueFromRemainingArguments)][string[]]$Argument=@(),
    [string]$Workspace,
    [string]$Authorize,
    [string]$Typed,
    [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot),
    [ValidateSet('Auto','Host','Spectre','Plain')][string]$Console='Auto',
    [switch]$AsObject
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/DevWorkflow.psm1')) -DisableNameChecking -ErrorAction Stop
$values=ConvertTo-QuietDevWorkflowArgument -Argument $Argument
$target=[IO.Path]::GetFullPath($WorkspaceRoot)
# The only effects are the steps of a task: they start when this guard allows it, and are previewed otherwise.
$interactive=$Host.Name -ceq 'ConsoleHost' -and ![Console]::IsInputRedirected -and ![Console]::IsOutputRedirected
$choice=Resolve-QuietDevWorkflowConsole -Console $Console -Interactive $interactive -TaskGiven $PSBoundParameters.ContainsKey('Task')
$subject=if($choice.Board){'Run the tasks chosen on the board of the development flow'}else{'Run task {0} of the development flow' -f $Task}
$start=($choice.Board -or $Task -cne 'status') -and $PSCmdlet.ShouldProcess($target,$subject)
# From here the preview travels as an explicit argument. Started with -File, this script owns the global
# preference, which would otherwise also stop the read-only queries and the module imports.
$WhatIfPreference=$false
$call=@{Task=$Task;Parameter=$values;WorkspaceRoot=$target}
if($Workspace){$call['Workspace']=$Workspace}
if($Authorize){$call['Authorize']=@($Authorize)}
if($Typed){$call['Typed']=$Typed}
$result=& ([IO.Path]::Combine($PSScriptRoot,'Invoke-Quiet.ps1')) -Companion Git,Workflow,DevWorkflow -WhatIf:$false -Confirm:$false -Code {
    param($runtime)
    $port=switch -CaseSensitive ($choice.Name){'Host'{New-QuietWorkflowHostConsole}'Spectre'{New-QuietWorkflowSpectreConsole -Runtime $runtime}default{New-QuietWorkflowPlainConsole}}
    # The board shows each result itself, as it comes: nothing is left to print after it.
    if($choice.Board){return [pscustomobject]@{Outcome=@(Invoke-QuietDevWorkflowBoard -Runtime $runtime -Console $port -WorkspaceRoot $target -WhatIf:(!$start) -Confirm:$false);Lines=@()}}
    $outcome=Invoke-QuietDevWorkflow -Runtime $runtime @call -Console $port -WhatIf:(!$start) -Confirm:$false
    [pscustomobject]@{
        Outcome=$outcome
        Lines=@(if($null -eq $outcome.Run){Format-QuietDevWorkflowStatus -Status $outcome.Status}else{Format-QuietDevWorkflowRun -Result $outcome})
    }
}
if($AsObject){return $result.Outcome}
$result.Lines
if(!$choice.Board){Assert-QuietDevWorkflowRun -Result $result.Outcome}
