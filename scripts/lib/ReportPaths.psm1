#requires -Version 7.7
Set-StrictMode -Version Latest
# Shared local report locations; explicit run paths remain authoritative.
function Get-QuietReportRoot {
    <#
    .SYNOPSIS
    Returns the workspace directory of one report category: .tmp locally, artifacts in CI for its upload contracts.
    .PARAMETER WorkspaceRoot
    Absolute or current-directory-relative monorepo root.
    .PARAMETER Category
    Single report category, never a relative path.
    .PARAMETER ContinuousIntegration
    Uses workspace artifacts for existing CI upload contracts.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]*$',Options='None')][string]$Category,[bool]$ContinuousIntegration=($env:CI -ceq 'true' -or $env:GITHUB_ACTIONS -ceq 'true'))
    $workspace=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path))
    # Never the system temporary directory: every temporary file stays in the workspace, under a folder that Git ignores.
    return [IO.Path]::Combine($workspace,$(if($ContinuousIntegration){'artifacts'}else{'.tmp'}),$Category)
}

Export-ModuleMember -Function 'Get-QuietReportRoot'
