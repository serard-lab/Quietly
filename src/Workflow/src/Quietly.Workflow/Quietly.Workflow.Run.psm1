#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Runtime.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Console.psm1')) -DisableNameChecking -ErrorAction Stop

function ConvertTo-QuietWorkflowLiteral {
    <#
    .SYNOPSIS
    Writes one value as PowerShell source that evaluates to it and to nothing else.
    .DESCRIPTION
    Text is single-quoted, with every character that PowerShell reads as a single quote doubled, so that
    nothing in it is expanded or run. A boolean is $true or $false, a number is written invariantly, a
    list is its values separated by commas. Anything else is refused by returning $null.
    .PARAMETER Value
    Text, boolean, number, or a list of them.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Value)
    if ($Value -is [string]) { return "'" + ($Value -creplace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'" }
    if ($Value -is [bool]) { return $(if ($Value) { '$true' } else { '$false' }) }
    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        $text = [Management.Automation.LanguagePrimitives]::ConvertTo($Value, [string], [cultureinfo]::InvariantCulture)
        # A number that is not a plain one (infinity, not-a-number) travels as text.
        if ($text -cmatch '\A-?\d+(?:\.\d+)?(?:E[+-]?\d+)?\z') { return $(if ($text.StartsWith('-', [StringComparison]::Ordinal)) { '(' + $text + ')' } else { $text }) }
        return "'" + $text + "'"
    }
    if ($Value -is [Collections.IList] -and $Value.Count) {
        $parts = [Collections.Generic.List[string]]::new()
        $flat = $true
        foreach ($item in $Value) {
            $part = if ($item -is [Collections.IList]) { $null } else { ConvertTo-QuietWorkflowLiteral -Value $item }
            if ($null -eq $part) { $flat = $false; break }
            $parts.Add($part)
        }
        if ($flat) { return $(if ($parts.Count -eq 1) { '@(' + $parts[0] + ')' } else { $parts -join ',' }) }
    }
    $null
}

function ConvertTo-QuietWorkflowScriptCommand {
    <#
    .SYNOPSIS
    Turns a resolved Run step into the command that a fresh "pwsh -NoProfile -Command" runs.
    .DESCRIPTION
    The command first sets the output of the process to UTF-8: quiet decodes strictly, and a process
    started without a window otherwise writes in the code page of the machine. It then calls the script
    with each value written as a literal, and exits as "pwsh -File" would: with the exit code of the
    script, with 1 when the script stops on an error, with 0 otherwise.
    A value that is not text, a boolean, a number or a list of them is refused with
    WorkflowStepArgumentUnsupported.
    .PARAMETER Script
    Full path of the script.
    .PARAMETER Parameter
    Parameters of the step: Name, HasValue, Value.
    .PARAMETER Target
    Script of the step, as the description names it, for the refusal.
    .PARAMETER Confirmed
    A person already authorized the step: the script does not ask for its own confirmation, which nobody
    could answer in a process without a console.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Script, [AllowEmptyCollection()][object[]]$Parameter = @(), [Parameter(Mandatory)][string]$Target, [switch]$Confirmed)
    $words = [Collections.Generic.List[string]]::new()
    $words.Add('& ' + (ConvertTo-QuietWorkflowLiteral -Value $Script))
    foreach ($entry in $Parameter) {
        if ($entry.Name -and $entry.Name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z') { throw ('WorkflowStepArgumentUnsupported: {0} takes no parameter named <{1}>.' -f $Target, $entry.Name) }
        if (!$entry.HasValue) { $words.Add('-' + $entry.Name); continue }
        $literal = ConvertTo-QuietWorkflowLiteral -Value $entry.Value
        if ($null -eq $literal) {
            $kind = if ($null -eq $entry.Value) { 'nothing' } else { 'a ' + $entry.Value.GetType().Name }
            throw ('WorkflowStepArgumentUnsupported: {0} {1} is {2}.' -f $Target, $(if ($entry.Name) { '-' + $entry.Name } else { 'a value' }), $kind)
        }
        $words.Add($(if ($entry.Name) { '-{0}:{1}' -f $entry.Name, $literal } else { $literal }))
    }
    '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding; ' +
        $(if ($Confirmed) { '$ConfirmPreference = ''None''; ' } else { '' }) + ($words -join ' ') +
        '; if (!$?) { if ($LASTEXITCODE) { exit $LASTEXITCODE }; exit 1 }; exit 0'
}

function Invoke-QuietWorkflowPlan {
    <#
    .SYNOPSIS
    Runs the steps of a resolved task, one fresh process each, through the quiet of the runtime object.
    .DESCRIPTION
    Everything is checked before the first step: the authorization, the typed target, the scripts and
    their arguments. A Run step is a fresh "pwsh -NoProfile" that calls the script; an Exec step is the
    native command.
    The steps run in order and stop at the first one that fails; the others are reported NotRun.
    With -WhatIf nothing runs, no authorization is needed and every step is reported Planned.
    The result never throws for a failed step: read State, which is Succeeded only when every step succeeded.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet.
    .PARAMETER Plan
    Result of Resolve-QuietWorkflowTask.
    .PARAMETER WorkingDirectory
    Directory in which every step runs.
    .PARAMETER ScriptRoot
    Directory of the scripts that Run steps name.
    .PARAMETER LogDirectory
    Directory receiving one log file per step. Created when the first step runs.
    .PARAMETER Authorize
    Actions that a person authorized for this call. A plan that needs one that is not listed is refused.
    .PARAMETER Typed
    What the person typed, compared in full to the typed target of the plan.
    .PARAMETER Console
    Console of the person who can give what is missing. When it is interactive, a missing authorization or
    typed target is asked there once every step is checked, and a refusal reports every step Declined.
    A console that has a Watch block surrounds the run of the steps with it, to draw them as they run.
    .PARAMETER OnStep
    Block called with each step report as it changes state.
    .PARAMETER OnLine
    Block called with the stream name and the text of each line as it arrives.
    .PARAMETER TailLines
    Number of last lines kept per step.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Mandatory)][object]$Plan,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [string]$ScriptRoot,
        [string]$LogDirectory,
        [AllowEmptyCollection()][string[]]$Authorize = @(),
        [string]$Typed,
        [AllowNull()][object]$Console,
        [scriptblock]$OnStep,
        [scriptblock]$OnLine,
        [ValidateRange(0, 2000)][int]$TailLines = 20
    )
    $null = Get-QuietWorkflowRuntimeQuiet -Runtime $Runtime
    if (![IO.Directory]::Exists($WorkingDirectory)) { throw ('WorkflowWorkingDirectoryMissing: <{0}>' -f $WorkingDirectory) }
    $steps = @($Plan.Steps)
    if (!$steps.Count) { throw ('WorkflowPlanEmpty: ' + $Plan.Task) }
    $preview = [bool]$WhatIfPreference
    $needsAction = [bool]$Plan.Authorize -and $Plan.Authorize -cnotin $Authorize
    $needsTyped = [bool]$Plan.Typed -and $Typed -cne $Plan.Typed
    # What is missing is asked at the console, once the steps are known to be runnable; without a person to ask, it is refused here.
    $ask = !$preview -and ($needsAction -or $needsTyped) -and $null -ne $Console -and $Console.Interactive
    if (!$preview -and !$ask) {
        if ($needsAction) { throw ('WorkflowAuthorizationRequired: {0} needs {1}' -f $Plan.Task, $Plan.Authorize) }
        if ($needsTyped) { throw ('WorkflowTypedMismatch: {0} runs once <{1}> is typed in full.' -f $Plan.Task, $Plan.Typed) }
    }
    # No step starts before what is missing has been given, so a plan that needs it only ever runs confirmed.
    $confirmed = [bool]$Plan.Authorize -or [bool]$Plan.Typed
    $shell = [Environment]::ProcessPath
    if (!$shell -or [IO.Path]::GetFileNameWithoutExtension($shell) -cne 'pwsh') { $shell = 'pwsh' }
    $reports = [Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($step in $steps) {
        $index++
        if ($step.Keyword -ceq 'Run') {
            if (!$ScriptRoot) { throw ('WorkflowScriptRootMissing: ' + $step.Target) }
            if ($step.Target -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\.ps1\z') { throw ('WorkflowScriptMissing: ' + $step.Target) }
            $script = [IO.Path]::Combine([IO.Path]::GetFullPath($ScriptRoot), $step.Target)
            if (![IO.File]::Exists($script)) { throw ('WorkflowScriptMissing: ' + $step.Target) }
            $file = $shell
            $arguments = @('-NoProfile', '-Command', (ConvertTo-QuietWorkflowScriptCommand -Script $script -Parameter $step.Parameters -Target $step.Target -Confirmed:$confirmed))
            $shown = $step.Target
        } elseif ($step.Keyword -ceq 'Exec') {
            $file = $step.Target
            $arguments = @($step.Arguments | ForEach-Object {
                    if ($_ -isnot [string] -and $_ -isnot [ValueType]) { throw ('WorkflowStepArgumentUnsupported: {0} takes an argument that is a {1}.' -f $step.Target, $_.GetType().Name) }
                    [Management.Automation.LanguagePrimitives]::ConvertTo($_, [string], [cultureinfo]::InvariantCulture)
                })
            $shown = $step.Target
        } else { throw ('WorkflowStepInvalid: ' + $step.Keyword) }
        $log = if ($LogDirectory) { [IO.Path]::Combine([IO.Path]::GetFullPath($LogDirectory), ('{0:00}-{1}.log' -f $index, ($shown -creplace '[^A-Za-z0-9._-]', '_'))) } else { $null }
        $reports.Add([pscustomobject]@{
            Index = $index; Keyword = $step.Keyword; Target = $step.Target; Arguments = @($step.Arguments)
            FilePath = $file; ArgumentList = [string[]]$arguments
            State = 'NotRun'; Outcome = $null; ErrorCodes = @(); LogFile = $log; TotalLines = 0; Tail = @()
        })
    }
    $result = { param($state) [pscustomobject]@{ Task = $Plan.Task; State = $state; Steps = $reports.ToArray(); LogDirectory = $(if ($LogDirectory) { [IO.Path]::GetFullPath($LogDirectory) } else { $null }) } }
    if ($ask) {
        $grant = Request-QuietWorkflowAuthorization -Console $Console -Plan $Plan -Target $WorkingDirectory
        if (!$grant.Granted) {
            foreach ($report in $reports) { $report.State = 'Declined'; if ($OnStep) { $null = & $OnStep $report } }
            return & $result 'Declined'
        }
    }
    # The steps are one block, so that a console with a Watch block can surround them with its own drawing.
    $progress = @{ Started = $false; State = $null }
    $steps = {
        param($watchStep, $watchLine)
        if ($progress.Started) { throw 'WorkflowConsoleInvalid: Watch ran the steps twice.' }
        $progress.Started = $true
        $heardStep = $OnStep
        $heardLine = $OnLine
        $tell = { param($changed) if ($heardStep) { $null = & $heardStep $changed }; if ($watchStep) { $null = & $watchStep $changed } }.GetNewClosure()
        $hear = $heardLine
        if ($watchLine) { $hear = { param($stream, $text) if ($heardLine) { $null = & $heardLine $stream $text }; $null = & $watchLine $stream $text }.GetNewClosure() }
        $state = 'Succeeded'
        foreach ($report in $reports) {
            if ($state -cne 'Succeeded' -and $state -cne 'Planned') { break }
            $what = '{0} {1}' -f $report.Target, (@($report.Arguments | ForEach-Object { [string]$_ }) -join ' ')
            if (!$PSCmdlet.ShouldProcess($what.TrimEnd(), ('Step {0} of {1} of task {2}' -f $report.Index, $reports.Count, $Plan.Task))) {
                $report.State = if ($preview) { 'Planned' } else { 'Declined' }
                $state = $report.State
                & $tell $report
                continue
            }
            $report.State = 'Running'
            & $tell $report
            $call = @{ Runtime = $Runtime; FilePath = $report.FilePath; ArgumentList = $report.ArgumentList; WorkingDirectory = $WorkingDirectory; MaxLines = $TailLines }
            if ($report.LogFile) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($report.LogFile))
                $call['LogFile'] = $report.LogFile
            }
            if ($hear) { $call['OnLine'] = $hear }
            $native = Invoke-QuietWorkflowNative @call
            $report.Outcome = $native.Outcome
            $report.ErrorCodes = @($native.ErrorCodes)
            $report.TotalLines = $native.TotalLines
            $report.Tail = @($native.Lines | ForEach-Object { $_.Text })
            $report.State = if ($native.Succeeded) { 'Succeeded' } else { 'Failed' }
            $state = $report.State
            & $tell $report
        }
        $progress.State = $state
    }
    $watch = if (!$preview -and $null -ne $Console) { $Console.PSObject.Properties['Watch']?.Value } else { $null }
    if ($null -ne $watch -and $watch -isnot [scriptblock]) { throw 'WorkflowConsoleInvalid: Watch is not a block.' }
    if ($watch) {
        $null = & $watch ([pscustomobject]@{ Task = $Plan.Task; Steps = $reports.ToArray(); LogDirectory = $(if ($LogDirectory) { [IO.Path]::GetFullPath($LogDirectory) } else { $null }) }) $Console $steps
        if ($null -eq $progress.State) { throw 'WorkflowConsoleInvalid: Watch did not run the steps.' }
    } else { $null = & $steps $null $null }
    & $result $progress.State
}

Export-ModuleMember -Function 'ConvertTo-QuietWorkflowLiteral','ConvertTo-QuietWorkflowScriptCommand','Invoke-QuietWorkflowPlan'
