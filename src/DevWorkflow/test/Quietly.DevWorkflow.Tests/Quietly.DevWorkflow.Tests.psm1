#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietDevWorkflowTests {
    <#
    .SYNOPSIS
    Runs the Quietly development flow suite: module loading, the description against the checkout's scripts, routes and the Ref keyword.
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
    $RootDirectory = [IO.Path]::Combine($RunDirectory,'devworkflow-fixtures')
    [void][IO.Directory]::CreateDirectory($RootDirectory)

    # The cases are functions of this run: they read its directories.
    . ([IO.Path]::Combine($PSScriptRoot,'DevWorkflow.Tests.ps1'))
    $cases = [ordered]@{}
    $cases['loads the companion and Core from the selected checkout'] = {
        foreach ($entry in @{
            'Quietly.DevWorkflow' = 'src/DevWorkflow/src/Quietly.DevWorkflow'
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
    $flowCases = Get-QuietDevWorkflowCases -RootDirectory $RootDirectory -WorkspaceRoot $WorkspaceRoot
    foreach ($entry in $flowCases.GetEnumerator()) { $cases[$entry.Key] = $entry.Value }
    $caseMetadata = @{
        'the Quietly description is valid against the scripts of the checkout' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the flow declares its tasks, lines and authorizations' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'each branch kind reaches one line and one workspace, release is owned, anything else reaches none' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'a malformed Ref is refused by its code, and a well-formed one becomes one route' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the tasks of the flow resolve into the expected script and git calls' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the real planner accepts the call of the plan task, and refuses it without a destination' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'EngineState')}
        'a git status is read into the branch, its head and what is pending, and an unknown line is refused' = @{TestKind='Unit'; Dependencies=@()}
        'the facts come from read-only git answers, and what cannot be observed is listed, never guessed' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'the status of a real repository follows its branch, its tree, its tag and its worktree' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'GitProcess', 'EngineState')}
        'a task runs where the repository stands, with its authorization, and a preview runs nothing' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'GitProcess', 'EngineState')}
        'at a console a task shows its views, asks what is missing and takes the answer as its authorization; the board runs one task per choice' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'NativeProcess', 'GitProcess', 'EngineState')}
        'the Git keyword expands to a git call' = @{TestKind='Integration'; Dependencies=@('FileSystem')}
        'loads the companion and Core from the selected checkout' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'EngineState')}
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
        Project='Quietly.DevWorkflow.Tests'; Passed=$passed; Failed=$failed; Skipped=0
        Partial=[bool]$env:QUIETLY_TEST_CASE; Incomplete=$false; StoppedAt=$null; Cases=@($results)
    }
}

Export-ModuleMember -Function 'Invoke-QuietDevWorkflowTests'
