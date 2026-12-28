#requires -Version 7.7
<#
.SYNOPSIS
Accepts an All qualification receipt only for this exact revision and workflow attempt, with no reused result.
.PARAMETER ReceiptPath
Receipt downloaded from the current workflow run, never from an earlier run.
.PARAMETER Revision
Expected immutable workflow revision.
.PARAMETER RunId
Expected GitHub workflow run ID.
.PARAMETER RunAttempt
Expected GitHub workflow attempt.
.PARAMETER OutputPath
GitHub output file receiving qualified_sha after acceptance only.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$ReceiptPath,[Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{40}\z')][string]$Revision,
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]*\z')][string]$RunId,[Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]*\z')][string]$RunAttempt,
    [Parameter(Mandatory)][string]$OutputPath)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($ReceiptPath,'Validate current-run qualification and emit accepted revision')){return}
$ErrorActionPreference='Stop'
$file=Get-Item -LiteralPath $ReceiptPath -Force
if($file.Length -gt 16384 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'QualificationReceiptInvalid'}
$text=[IO.File]::ReadAllText($file.FullName,[Text.UTF8Encoding]::new($false,$true))
$document=[Text.Json.JsonDocument]::Parse($text)
try{
    if($document.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object){throw 'QualificationReceiptInvalid'}
    $keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($property in $document.RootElement.EnumerateObject()){if(!$keys.Add($property.Name)){throw 'QualificationReceiptDuplicateField'}}
}finally{$document.Dispose()}
$receipt=$text|ConvertFrom-Json
# The receipt is untrusted: an absent field rejects it, and strict mode refuses a read of an absent member.
# Scalars go through $field; the array is read in place, since a script block would unroll it.
$field={param([string]$Name)$receipt.PSObject.Properties[$Name]?.Value}
$reused=$receipt.PSObject.Properties['ReusedResults']
if((& $field 'Ready') -isnot [bool] -or !(& $field 'Ready') -or (& $field 'Revision') -cne $Revision -or (& $field 'Suite') -cne 'All' -or
    (& $field 'Windows') -cne 'success' -or (& $field 'Linux') -cne 'success' -or (& $field 'Mutation') -cne 'skipped' -or
    (& $field 'Performance') -cne 'success' -or (& $field 'PerformanceRequired') -isnot [bool] -or !(& $field 'PerformanceRequired') -or
    (& $field 'MutationRequired') -isnot [bool] -or (& $field 'MutationRequired') -or (& $field 'TtyQualification') -cne 'Excluded' -or
    [string](& $field 'RunId') -cne $RunId -or [string](& $field 'RunAttempt') -cne $RunAttempt -or
    $null -eq $reused -or $reused.Value -isnot [object[]] -or $reused.Value.Count){throw 'QualificationReceiptRejected'}
[IO.File]::AppendAllText($OutputPath,"qualified_sha=$Revision`n",[Text.UTF8Encoding]::new($false))
