#requires -Version 7.7
<#
.SYNOPSIS
Checks workflow documentation receipts, generated job graphs and the regenerable GitHub index.
.PARAMETER WorkspaceRoot
Repository containing .github/workflows and docs/ci/github.
.PARAMETER Apply
Regenerates graph blocks and README after all authored documents match their source receipt.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[switch]$Apply)
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/TextLines.psm1')) -DisableNameChecking -ErrorAction Stop

$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkflowDocumentation.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Sync-DocsCredits.psm1')) -DisableNameChecking -ErrorAction Stop
$entries=@(Get-QuietWorkflowDocumentation $WorkspaceRoot -WhatIf:$WhatIfPreference)
$updates=[Collections.Generic.List[object]]::new()
foreach($entry in $entries){
    $path=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $entry.DocRelativePath)
    if(!(Test-Path -LiteralPath $path -PathType Leaf)){throw ('WorkflowDocumentationMissing: '+$entry.RelativePath)}
    $text=ConvertTo-QuietLfText ([IO.File]::ReadAllTextAsync($path,[Text.UTF8Encoding]::new($false,$true)).GetAwaiter().GetResult())
    $receipt=[regex]::Match($text,'(?m)^<!-- workflow-source-sha256: ([A-F0-9]{64}) -->$')
    if(!$receipt.Success -or $receipt.Groups[1].Value -cne $entry.SourceSHA256){throw ('WorkflowDocumentationStale: review '+$entry.DocRelativePath+' against '+$entry.RelativePath)}
    foreach($heading in @('Purpose','Triggers','Scripts and effects','Validation and limits')){
        if($text -notmatch ('(?m)^## '+[regex]::Escape($heading)+'$')){throw ('WorkflowDocumentationSectionMissing: '+$entry.DocRelativePath+'/'+$heading)}
    }
    $pattern='(?s)<!-- workflow-generated:begin -->.*?<!-- workflow-generated:end -->'
    if([regex]::Matches($text,$pattern).Count -ne 1){throw ('WorkflowDocumentationGraphMissing: '+$entry.DocRelativePath)}
    $expected=[regex]::Replace($text,$pattern,[Text.RegularExpressions.MatchEvaluator]{param($m)
    $null = $m
    $entry.Generated})
    if($expected -cne $text){$updates.Add(@{Path=$path;Content=$expected})}
}
$readme=[IO.Path]::Combine($WorkspaceRoot,'docs/ci/github/README.md')
$expected=Get-QuietWorkflowReadme $entries
# Credits are shared with the existing documentation generator, and remain part of the index contract.
$relative=[IO.Path]::GetRelativePath((Split-Path $readme -Parent),([IO.Path]::Combine($WorkspaceRoot,'CREDITS.md'))).Replace('\','/')
$credits=Format-QuietDocsCreditsBlock -Link $relative
$expected+="`n"+$credits+"`n"
$current=if(Test-Path -LiteralPath $readme){ConvertTo-QuietLfText ([IO.File]::ReadAllTextAsync($readme,[Text.Encoding]::UTF8).GetAwaiter().GetResult())}else{$null}
if($current -cne $expected){$updates.Add(@{Path=$readme;Content=$expected})}
if(!$Apply -and $updates.Count){throw ('WorkflowDocumentationGeneratedContentStale: '+($updates.Path -join ', '))}
foreach($update in $updates){
    if($PSCmdlet.ShouldProcess($update.Path,'Regenerate workflow documentation graph/index')){
        [void][IO.Directory]::CreateDirectory((Split-Path $update.Path -Parent))
        [void][IO.File]::WriteAllTextAsync($update.Path,$update.Content,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
    }
}
[pscustomobject]@{Check='GitHubWorkflowDocs';Workflows=$entries.Count;Changes=$updates.Count;Applied=[bool]$Apply -and !$WhatIfPreference}
