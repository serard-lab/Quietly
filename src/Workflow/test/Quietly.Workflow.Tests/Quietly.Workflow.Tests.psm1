#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietWorkflowTests {
    <#
    .SYNOPSIS
    Runs the workflow engine suite: module loading, description loading and static validation, runtime and native calls.
    .PARAMETER WorkspaceRoot
    Quietly checkout providing the imported modules.
    .PARAMETER OnProgress
    Optional progress callback receiving the case, state, passed and failed counts, then the message of a failed case.
    .PARAMETER RunDirectory
    Directory owned by the run, for the descriptions that the cases write. Defaults to a new one under the report root.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot, [scriptblock]$OnProgress, [string]$RunDirectory)
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
    if (!$RunDirectory) { $RunDirectory = [IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'tests'),[guid]::NewGuid().ToString('N')) }
    $RootDirectory = [IO.Path]::Combine($RunDirectory,'workflow-fixtures')
    [void][IO.Directory]::CreateDirectory($RootDirectory)

    # The cases are functions of this run: they read its directories.
    . ([IO.Path]::Combine($PSScriptRoot,'Workflow.Tests.ps1'))
    $cases = [ordered]@{}
    $cases['loads the companion and Core from the selected checkout'] = {
        foreach ($entry in @{
            'Quietly.Workflow' = 'src/Workflow/src/Quietly.Workflow'
            'Quietly' = 'src/Core/src/Quietly'
        }.GetEnumerator()) {
            $expected = [IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot, $entry.Value, $entry.Key + '.psm1'))
            # Inspect all modules so a separately installed module cannot satisfy the assertion.
            $loaded = @(Get-Module -Name $entry.Key -All)
            if (!$loaded.Count -or @($loaded | Where-Object Path -CNE $expected).Count) {
                throw "CompanionModulePathMismatch: $($entry.Key)"
            }
        }
    }
    $engineCases = Get-QuietWorkflowCases -RootDirectory $RootDirectory -WorkspaceRoot $WorkspaceRoot
    foreach ($entry in $engineCases.GetEnumerator()) { $cases[$entry.Key] = $entry.Value }
    $caseMetadata = @{
        'a valid description loads into tasks, lines and routes in declaration order' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'every violation of a description carries its exact code and line' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'what the consumer does not declare is not checked, and what it declares is' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'an invalid description is refused before any of it is evaluated, and a load leaves no keyword behind' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'generated valid descriptions load exactly what they declare (seeded property)' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'damaged descriptions yield coded violations or a coded refusal, never anything else (seeded fuzz)' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a flow resolves its route, the state of each task and the next task from the facts' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a task resolves into its steps with evaluated arguments, and what is not given is dropped' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a resolved Run step holds exactly the given parameters, in order (seeded property)' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a runtime without a quiet command is refused before anything runs' = @{TestKind='Unit'; Dependencies=@()}
        'a native call reaches quiet only through the runtime object and keeps a bounded tail' = @{TestKind='Unit'; Dependencies=@()}
        'the verdict of a native call needs success, a complete source and analysis, and no error' = @{TestKind='Unit'; Dependencies=@()}
        'the session runtime names the loaded Core, and a real native call returns its lines' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'EngineState')}
        'a plan is checked in full before its first step: authorization, typed target, scripts and arguments' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the steps of a plan run in order through quiet, stop at the first failure and report what ran' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a Run step reaches its script in a fresh process with every value intact, and its output is logged' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'EngineState')}
        'an answer is judged by the engine, whatever the console: default, choice, refusal, and a console that cannot ask' = @{TestKind='Unit'; Dependencies=@()}
        'the host console turns typed lines into answers: a number or a name, several of them, an empty line for the default' = @{TestKind='Unit'; Dependencies=@()}
        'a task asks what it declares, in order, offers its defaults, and skips what the caller gave' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a missing authorization is asked at the console once the plan is checked, and a refusal starts nothing' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a console with a Watch block surrounds the run of the steps, once, and hears every step and every line' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the Spectre console answers from the keys a person presses and draws the steps while they run, on the assembly that Core ships' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'EngineState')}
        'a flow renders as a document: its tasks, a diagram of each line and its routes, the same text each time' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'loads the companion and Core from the selected checkout' =@{TestKind='Integration'; Dependencies=@('FileSystem', 'EngineState')}
    }
    $passed = 0
    $failed = 0
    $results = foreach ($caseName in $cases.Keys) {
        if ($env:QUIETLY_TEST_CASE -and $caseName -notlike $env:QUIETLY_TEST_CASE) { continue }
        $label = '[' + $caseMetadata[$caseName].TestKind + '] ' + $caseName
        if ($OnProgress) { $null = & $OnProgress $label 'Running' $passed $failed }
        $errorText = $null
        try {
            & $cases[$caseName]
            $state = 'Passed'
            $passed++
        } catch {
            $state = 'Failed'
            $errorText = $_.ToString()
            $failed++
        }
        if ($OnProgress) { $null = & $OnProgress $label $state $passed $failed $errorText }
        [pscustomobject]@{Name=$caseName; State=$state; Error=$errorText; TestKind=$caseMetadata[$caseName].TestKind; Dependencies=$caseMetadata[$caseName].Dependencies}
    }
    if (!$passed -and !$failed) { throw 'CompanionTestCaseNotFound' }
    [pscustomobject]@{
        Project='Quietly.Workflow.Tests'; Passed=$passed; Failed=$failed; Skipped=0
        Partial=[bool]$env:QUIETLY_TEST_CASE; Incomplete=$false; StoppedAt=$null; Cases=@($results)
    }
}

Export-ModuleMember -Function 'Invoke-QuietWorkflowTests'
