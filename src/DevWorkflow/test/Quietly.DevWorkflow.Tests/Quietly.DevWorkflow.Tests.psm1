#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietDevWorkflowTests {
    <#
    .SYNOPSIS
    Checks that the selected checkout loaded the companion and its Core dependency.
    .PARAMETER WorkspaceRoot
    Quietly checkout providing the imported modules.
    .PARAMETER OnProgress
    Optional progress callback receiving the case, state, passed and failed counts, then the message of a failed case.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot, [scriptblock]$OnProgress)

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
    $caseMetadata = @{
        'loads the companion and Core from the selected checkout' = @{TestKind='Integration'; Dependencies=@('FileSystem', 'EngineState')}
    }
    $passed = 0
    $failed = 0
    $results = foreach ($caseName in $cases.Keys) {
        if ($env:QUIETLY_TEST_CASE -and $caseName -notlike $env:QUIETLY_TEST_CASE) { continue }
        $label = "[Integration] $caseName"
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
