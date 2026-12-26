#requires -Version 7.7
Set-StrictMode -Version Latest
function global:Get-QuietTestConfiguration {
    <#
    .SYNOPSIS
    Exposes the test subject's internal snapshot to companion assertions and fault injection.
    #>
    $core=Get-Module Quietly
    if(!$core){throw 'TestCoreNotImported'}
    return & $core {Get-QuietConfigurationSnapshot}
}
