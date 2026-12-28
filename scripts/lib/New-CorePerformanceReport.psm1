#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PerformanceStatistics.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PerformanceWorkloads.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PerformanceCharts.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiResultReuse.psm1')) -DisableNameChecking -ErrorAction Stop
function Invoke-QuietScriptNewCorePerformanceReport {
<#
.SYNOPSIS
Produces readable per-job or combined performance evidence without requiring a CLR trace viewer.
.PARAMETER EvidenceRoot
One published bundle or the directory containing all downloaded matrix bundles.
.PARAMETER OutputDirectory
Report destination; may equal a bundle root, but never a raw report input directory.
.PARAMETER Revision
Expected exact workflow revision.
.PARAMETER ExpectedReports
Required matrix receipt count; zero disables only this cardinality check.
.PARAMETER Suite
Core/All requires integration and profiling; Git-only reports those as outside its scope.
.PARAMETER ReuseDirectory
Downloaded reuse receipts of the run. A bundle of another revision is accepted only at a revision that a product
receipt of this suite names, and the report says so; without receipts, every bundle must be of Revision.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$EvidenceRoot,[string]$OutputDirectory,[string]$Revision,[int]$ExpectedReports=0,[ValidateSet('Core','All','Git','Integration')][string]$Suite='All',[string]$ReuseDirectory)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../New-CorePerformanceReport.ps1'))),'Execute automation: New-CorePerformanceReport')){return}
$ErrorActionPreference='Stop'
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$manifests=@(Get-QuietPerformanceManifestFiles -EvidenceRoot $EvidenceRoot)
$evidence=New-QuietPerformanceEvidence
$reused=Get-QuietPerformanceReusedRevisions -ReuseDirectory $ReuseDirectory -Suite $Suite
foreach($manifestFile in $manifests){Add-QuietPerformanceManifest -Evidence $evidence -ManifestFile $manifestFile -Revision $Revision -Suite $Suite -ReusedRevision $reused}
if(!$evidence.Rows.Count){$evidence.Gaps.Add('No readable test result was produced or downloaded.')}
if($ExpectedReports -gt 0 -and $evidence.Rows.Count -ne $ExpectedReports){$evidence.Gaps.Add("Expected $ExpectedReports matrix reports, found $($evidence.Rows.Count).")}
$document=New-QuietPerformanceReportDocument -Evidence $evidence -Revision $Revision -Suite $Suite
$paths=Write-QuietPerformanceReportFiles -OutputDirectory $OutputDirectory -Document $document -Evidence $evidence -Revision $Revision -ExpectedReports $ExpectedReports -ManifestCount $manifests.Count
Write-QuietPerformanceReportManifest -OutputDirectory $OutputDirectory -Paths $paths -Gaps $evidence.Gaps.ToArray() -Revision $Revision -EvidenceRoot $EvidenceRoot -Manifests $manifests
[pscustomobject]@{Markdown=$paths.Markdown;Html=$paths.Html;Json=$paths.Json;Rows=$evidence.Rows.Count;Gaps=$evidence.Gaps.Count}
if($evidence.Gaps.Count){throw 'PerformanceReportEvidenceIncomplete'}
}
function ConvertTo-QuietReportCell {
    <#
    .SYNOPSIS
    Escapes untrusted metadata for a single Markdown table cell.
    .PARAMETER Value
    Value to render; null means unavailable.
    #>
    param($Value)
    if($null -eq $Value){return '-'}
    ([string]$Value).Replace('|','\|').Replace("`r",' ').Replace("`n",' ').Replace('<','&lt;').Replace('>','&gt;')
}
function Format-QuietReportRow {
    <#
    .SYNOPSIS
    Renders one Markdown table row, escaping every cell.
    .PARAMETER Cells
    Cell values in column order.
    #>
    param([AllowEmptyCollection()][object[]]$Cells)
    '| '+(($Cells|ForEach-Object {ConvertTo-QuietReportCell $_}) -join ' | ')+' |'
}
function Format-QuietReportNumber {
    <#
    .SYNOPSIS
    Formats a measured finite number without culture-dependent separators or invented values.
    .PARAMETER Value
    Observed numeric value.
    #>
    param($Value)
    if($null -eq $Value -or ![double]::IsFinite([double]$Value)){return '-'}
    ([double]$Value).ToString('0.00',[Globalization.CultureInfo]::InvariantCulture)
}
function Get-QuietReportMedian {
    <#
    .SYNOPSIS
    Computes the median of present observed timings for readable comparison tables.
    .PARAMETER Values
    Numeric observations.
    #>
    param([object[]]$Values)
    $items=@($Values|Where-Object {$null -ne $_}|Sort-Object)
    if(!$items.Count){return}
    if($items.Count%2){return $items[[int][Math]::Floor($items.Count/2)]}
    return ($items[$items.Count/2-1]+$items[$items.Count/2])/2
}
function Format-QuietReportP95 {
    <#
    .SYNOPSIS
    Formats a nearest-rank p95 and says when it is only the largest observation.
    .PARAMETER Statistics
    Get-QuietPerformanceStatistics result, or null.
    #>
    param($Statistics)
    # Absent statistics have no members, which format as '-'; strict mode refuses to read them as members.
    $text=Format-QuietReportNumber (Get-QuietPerformanceMember $Statistics 'P95')
    if(Get-QuietPerformanceMember $Statistics 'P95IsMax'){$text+=' (max)'}
    $text
}
function Format-QuietReportRange {
    <#
    .SYNOPSIS
    Formats a low-high interval of measured numbers.
    .PARAMETER Low
    Lower bound.
    .PARAMETER High
    Upper bound.
    #>
    param($Low,$High)
    if($null -eq $Low -or $null -eq $High){return '-'}
    (Format-QuietReportNumber $Low)+' – '+(Format-QuietReportNumber $High)
}
function Get-QuietPerformanceManifestFiles {
    <#
    .SYNOPSIS
    Finds the evidence manifests of one bundle (at the root) or of downloaded bundles (one directory down).
    .PARAMETER EvidenceRoot
    Bundle or download root; an absent root has no manifest.
    #>
    param([string]$EvidenceRoot)
    if(!(Test-Path $EvidenceRoot)){return}
    Get-ChildItem -LiteralPath $EvidenceRoot -Recurse -File -Filter evidence-manifest.json|Where-Object {[IO.Path]::GetRelativePath([IO.Path]::GetFullPath($EvidenceRoot),$_.FullName).Replace('\','/') -match '^(?:[^/]+/)?evidence-manifest\.json$'}
}
function New-QuietPerformanceEvidence {
    <#
    .SYNOPSIS
    Creates the empty evidence collected from every bundle before rendering.
    #>
    [pscustomobject]@{
        Rows=[Collections.Generic.List[object]]::new();Gaps=[Collections.Generic.List[string]]::new()
        ScenarioLines=[Collections.Generic.List[string]]::new();ProfileLines=[Collections.Generic.List[string]]::new()
        Hotspots=[Collections.Generic.List[object]]::new();Collectors=[Collections.Generic.List[object]]::new()
        Workloads=[Collections.Generic.List[object]]::new();Definitions=@(Get-QuietPerformanceWorkloadCatalog)
        Identities=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        ReusedBundles=[Collections.Generic.List[string]]::new();ReusedRevisions=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    }
}
function Get-QuietPerformanceReusedRevisions {
    <#
    .SYNOPSIS
    Returns the revisions at which a product row of this suite reused an earlier green result, from its reuse receipt.
    .PARAMETER ReuseDirectory
    Downloaded reuse receipts of the run; empty reads none.
    .PARAMETER Suite
    Suite of the report: a receipt of another suite or of another kind of job names no revision of its rows.
    #>
    param([string]$ReuseDirectory,[string]$Suite)
    $revisions=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if($ReuseDirectory){
        foreach($receipt in (Read-QuietCiResultReuseReceipts -Directory $ReuseDirectory)){
            # PSMutant-Equivalent: -cne -> -ne: Read-QuietCiResultReuseReceipts admits the lower-case kinds only.
            if($receipt.Kind -cne 'product'){continue}
            foreach($result in @($receipt.Results)){if($result.Subject -ceq $Suite){[void]$revisions.Add([string]$result.Revision)}}
        }
    }
    ,$revisions
}
function Select-QuietPerformanceSummaryEntries {
    <#
    .SYNOPSIS
    Selects the functional result summaries of a manifest, preferring guest summaries when a container run has them.
    .PARAMETER Files
    Manifest file entries; profiling summaries are never functional results.
    #>
    param([AllowEmptyCollection()][object[]]$Files)
    $main=@($Files|Where-Object {$_.Path -match '^(?:[^/]+/)?(?:guest/)?summary\.json$' -and $_.Path -notmatch '(^|/)profiling/'})
    $guest=@($main|Where-Object Path -Match '/guest/summary\.json$')
    if($guest.Count){$guest}else{$main}
}
function Add-QuietPerformanceManifest {
    <#
    .SYNOPSIS
    Verifies one bundle manifest (revision, file hashes) and adds its gaps and functional summaries to the evidence.
    .PARAMETER Evidence
    Evidence from New-QuietPerformanceEvidence.
    .PARAMETER ManifestFile
    evidence-manifest.json of one bundle.
    .PARAMETER Revision
    Expected exact workflow revision.
    .PARAMETER Suite
    Selected suite, passed to each summary.
    .PARAMETER ReusedRevision
    Revisions of the results that rows of this run reused, from Get-QuietPerformanceReusedRevisions.
    #>
    param([Parameter(Mandatory)]$Evidence,[Parameter(Mandatory)][IO.FileInfo]$ManifestFile,[string]$Revision,[string]$Suite,[Collections.Generic.HashSet[string]]$ReusedRevision)
    $bundle=Split-Path $ManifestFile.FullName -Parent
    try{$manifest=Get-Content $ManifestFile.FullName -Raw -Encoding utf8|ConvertFrom-Json}catch{$Evidence.Gaps.Add('Unreadable evidence manifest: '+$ManifestFile.FullName);return}
    if($manifest.Revision -cne $Revision){
        # A row that reused its result brings the bundle of the run that produced it: accepted at that revision only.
        if($null -eq $ReusedRevision -or !$ReusedRevision.Contains([string]$manifest.Revision)){$Evidence.Gaps.Add('Revision mismatch: '+$ManifestFile.FullName);return}
        $Evidence.ReusedBundles.Add($ManifestFile.FullName)
        [void]$Evidence.ReusedRevisions.Add([string]$manifest.Revision)
    }
    foreach($file in $manifest.Files){
        $path=[IO.Path]::Combine($bundle,$file.Path)
        if(!(Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $file.SHA256){$Evidence.Gaps.Add('Missing/modified evidence: '+$file.Path)}
    }
    foreach($gap in $manifest.EvidenceGaps){$Evidence.Gaps.Add([string]$gap)}
    foreach($entry in @(Select-QuietPerformanceSummaryEntries @($manifest.Files))){
        Add-QuietPerformanceSummary -Evidence $Evidence -SummaryPath ([IO.Path]::Combine($bundle,$entry.Path)) -EntryPath $entry.Path -Suite $Suite
    }
}
function Get-QuietPerformanceHostMode {
    <#
    .SYNOPSIS
    Names the engine hosting of one result: the profiled target identity first, then the engine identity, otherwise '-'.
    .PARAMETER Summary
    Parsed functional summary.
    #>
    param([Parameter(Mandatory)]$Summary)
    $profileData=Get-QuietPerformanceMember $Summary 'Profiling'
    # A summary may lack either identity: strict mode refuses an absent member, so both are read by name.
    $identity=Get-QuietPerformanceMember $Summary 'EngineIdentity'
    if($profileData -and $profileData.PSObject.Properties['TargetIdentity']){Get-QuietPerformanceMember $profileData.TargetIdentity 'EngineMode'}elseif($identity){Get-QuietPerformanceMember $identity 'Mode'}else{'-'}
}
function New-QuietPerformanceRow {
    <#
    .SYNOPSIS
    Builds the matrix row of one environment from its summary and fresh-import evidence.
    .PARAMETER Summary
    Parsed functional summary.
    .PARAMETER Label
    Environment label: RID / PowerShell version / hosting mode.
    .PARAMETER Mode
    Hosting mode.
    .PARAMETER Import
    FreshSessionImport performance record, or null.
    .PARAMETER Suite
    Selected suite; Git-only reports put profiling outside the selected scope.
    .PARAMETER EntryPath
    Manifest-relative summary path.
    #>
    param([Parameter(Mandatory)]$Summary,[string]$Label,[string]$Mode,$Import,[string]$Suite,[string]$EntryPath)
    $row=[ordered]@{Label=$Label;RID=$Summary.State.Platform;PowerShell=$Summary.PowerShellVersion;CLR=$Summary.HostRuntime;Mode=$Mode;State=$Summary.State.State;Passed=$Summary.State.Passed;Failed=$Summary.State.Failed;ImportMedianMs=$null;ImportP95Ms=$null;ImportCount=$null;ImportP95IsMax=$null;AllocatedMiB=$null;ControlledStates=0;Profiling=$(if($Suite -ceq 'Git'){'Outside selected scope'}else{'Missing (phase not reached)'});ClrCollectors=0;Source=$EntryPath}
    if($Import){
        $row.ImportMedianMs=$Import.Statistics.ElapsedMs.Import.Median;$row.ImportP95Ms=$Import.Statistics.ElapsedMs.Import.P95;$row.AllocatedMiB=$Import.Statistics.AllocatedBytes.PairedDelta.Median/1MB
        $importCount=Get-QuietPerformanceMember $Import.Statistics.ElapsedMs.Import 'Count'
        if($null -ne $importCount -and [int]$importCount -gt 0){$row.ImportCount=[int]$importCount;$row.ImportP95IsMax=(Get-QuietPerformanceRank -Count ([int]$importCount) -Quantile 0.95) -eq [int]$importCount}
    }
    $row
}
function Add-QuietPerformanceScenarioLines {
    <#
    .SYNOPSIS
    Adds one Markdown row per controlled Git scenario: first call, warm medians and transport checks.
    .PARAMETER Evidence
    Evidence receiving the rows.
    .PARAMETER Label
    Environment label.
    .PARAMETER Controlled
    ControlledGitStatus integration record.
    #>
    param([Parameter(Mandatory)]$Evidence,[string]$Label,[Parameter(Mandatory)]$Controlled)
    foreach($scenario in $Controlled.Scenarios){
        $warm=@($scenario.Human.Samples|Where-Object Kind -EQ WarmEngine)
        $Evidence.ScenarioLines.Add((Format-QuietReportRow @($Label,$scenario.Name,(Format-QuietReportNumber $scenario.Human.Samples[0].InvocationMs),(Format-QuietReportNumber (Get-QuietReportMedian @($warm|ForEach-Object {$_.InvocationMs}))),(Format-QuietReportNumber (Get-QuietReportMedian @($warm|ForEach-Object {$_.ReferenceMs}))),(Format-QuietReportNumber (Get-QuietReportMedian @($warm|ForEach-Object {$_.CallbackMs}))),$scenario.Samples.Count)))
    }
}
function Add-QuietPerformanceProfiling {
    <#
    .SYNOPSIS
    Adds the PowerShell line profile and the CLR collectors of one environment, and returns its profiled workloads.
    .PARAMETER Evidence
    Evidence receiving profile lines, hotspots, collectors and gaps.
    .PARAMETER Label
    Environment label.
    .PARAMETER ProfileData
    Profiling record of the summary.
    .PARAMETER SummaryDirectory
    Directory of the summary; its profiling/powershell-lines.json holds the line profile.
    .PARAMETER Suite
    Selected suite; a Git-only report does not require line evidence.
    #>
    param([Parameter(Mandatory)]$Evidence,[string]$Label,[Parameter(Mandatory)]$ProfileData,[string]$SummaryDirectory,[string]$Suite)
    $profiledWorkloads=$null
    $linePath=[IO.Path]::Combine($SummaryDirectory,'profiling/powershell-lines.json')
    if(Test-Path $linePath){
        try{
            $lineData=Get-Content $linePath -Raw -Encoding utf8|ConvertFrom-Json
            $profiledWorkloads=@(Get-QuietPerformanceMember $lineData 'Workloads')
            $workloadOf={param($line)$name=Get-QuietPerformanceMember $line 'Workload';if($name){[string]$name}else{'All'}}
            foreach($group in $lineData.Lines|Group-Object -Property {(& $workloadOf $_)+' / '+$_.Category}|Sort-Object Name){
                $self=($group.Group|Measure-Object SelfMs -Sum).Sum
                $Evidence.ProfileLines.Add('| '+(ConvertTo-QuietReportCell $Label)+' | PS lines | '+(ConvertTo-QuietReportCell $group.Name)+' | '+(Format-QuietReportNumber $self)+' ms self wall time |')
            }
            foreach($line in @($lineData.Lines|Sort-Object SelfMs -Descending|Select-Object -First 50)){
                $Evidence.Hotspots.Add([pscustomobject]@{Host=$Label;Workload=(& $workloadOf $line);Category=$line.Category;Path=$line.Path;Line=$line.Line;Hits=$line.Hits;SelfMs=$line.SelfMs;InclusiveMs=$line.InclusiveMs})
            }
        }catch{$Evidence.Gaps.Add('Unreadable PowerShell line evidence: '+$Label)}
    }elseif($Suite -ne 'Git'){$Evidence.Gaps.Add('Missing PowerShell line evidence: '+$Label)}
    # A profile without collectors has none to list; strict mode refuses the absent member.
    foreach($collector in (Get-QuietPerformanceMember $ProfileData 'Collectors')){
        $Evidence.Collectors.Add([pscustomobject]@{Host=$Label;PID=$collector.TargetProcessId;Trace=$collector.Trace;Speedscope=$collector.Speedscope;Bytes=$collector.TraceBytes;SHA256=$collector.SHA256})
    }
    foreach($collector in (Get-QuietPerformanceMember $ProfileData 'Collectors')){
        foreach($property in $collector.ObservedFrameNames.PSObject.Properties){
            $Evidence.ProfileLines.Add('| '+(ConvertTo-QuietReportCell $Label)+' | CLR PID '+$collector.TargetProcessId+' | '+$property.Name+' | '+$property.Value+' distinct frame names |')
        }
    }
    , $profiledWorkloads
}
function Add-QuietPerformanceWorkloads {
    <#
    .SYNOPSIS
    Adds the measured workload rows of one environment and the gaps of its required startup and phase timers.
    .PARAMETER Evidence
    Evidence receiving workloads and gaps; its Definitions hold the workload catalog.
    .PARAMETER Label
    Environment label.
    .PARAMETER Core
    Core suite result, or null.
    .PARAMETER ProfiledWorkloads
    Workloads of the PowerShell line profile, or null.
    #>
    param([Parameter(Mandatory)]$Evidence,[string]$Label,$Core,$ProfiledWorkloads)
    $measured=Get-QuietPerformanceWorkloadRows -Label $Label -Core $Core -ProfiledWorkloads $ProfiledWorkloads -Catalog $Evidence.Definitions
    foreach($workloadRow in $measured.Rows){$Evidence.Workloads.Add($workloadRow)}
    if($measured.Rejected){$Evidence.Gaps.Add('Workload values that are not finite numbers: '+$measured.Rejected+' in '+$Label)}
    $startup=@(Get-QuietPerformanceItems @(Get-QuietPerformanceMember $Core 'Performance') 'FreshProcessStartup')
    # PSMutant-Equivalent: 0 -> (-1): the samples are read only when there is exactly one startup record, whose first and last item are the same record.
    if($startup.Count -ne 1 -or @(Get-QuietPerformanceMember $startup[0] 'Samples').Count -ne 28){$Evidence.Gaps.Add('Fresh-process startup/timer evidence incomplete: '+$Label)}
    foreach($definition in $Evidence.Definitions|Where-Object {[bool](Get-QuietPerformanceMember $_ 'Instrumented')}){
        foreach($stage in @('FirstCall','WarmCall')){
            $phaseRows=@($measured.Rows|Where-Object {$_.Measure -ceq $definition.Measure -and $_.Variant -ceq ('telemetry=on, '+$stage)})
            # PSMutant-Equivalent: -ceq -> -eq: the stage is one of the two literals FirstCall and WarmCall of the loop above, which differ by more than case.
            $expected=if($stage -ceq 'FirstCall'){7}else{21}
            # Absent statistics have no Count, which never equals the expected observations; strict mode refuses to read it as a member.
            # PSMutant-Equivalent: 0 -> (-1): the statistics are read only when there is exactly one phase row, whose first and last item are the same row.
            if($phaseRows.Count -ne 1 -or (Get-QuietPerformanceMember (Get-QuietPerformanceMember $phaseRows[0] 'Statistics') 'Count') -ne $expected){$Evidence.Gaps.Add('Required phase timer incomplete: '+$definition.Measure+' / '+$stage+' in '+$Label)}
        }
    }
}
function Add-QuietPerformanceSummary {
    <#
    .SYNOPSIS
    Adds one functional result: its matrix row, controlled Git scenarios, profiling, workloads and gaps.
    .PARAMETER Evidence
    Evidence from New-QuietPerformanceEvidence.
    .PARAMETER SummaryPath
    Absolute summary.json path.
    .PARAMETER EntryPath
    Manifest-relative summary path, used in gaps and rows.
    .PARAMETER Suite
    Selected suite; Git-only reports neither require nor collect Core integration and workloads.
    #>
    param([Parameter(Mandatory)]$Evidence,[string]$SummaryPath,[string]$EntryPath,[string]$Suite)
    try{$summary=Get-Content $SummaryPath -Raw -Encoding utf8|ConvertFrom-Json}catch{$Evidence.Gaps.Add('Unreadable result JSON: '+$EntryPath);return}
    if(!$summary.PSObject.Properties['Suites'] -or $summary.State -is [string]){return}
    $core=@($summary.Suites|Where-Object Project -EQ 'Quietly')|Select-Object -First 1
    # A Git-only result has no Core suite, which reads as no record. A suite may lack either record list, and a record
    # its Kind: strict mode refuses an absent member, so they are read by name.
    $import=@(Get-QuietPerformanceMember $core 'Performance'|Where-Object {(Get-QuietPerformanceMember $_ 'Kind') -eq 'FreshSessionImport'})|Select-Object -First 1
    $controlled=@(Get-QuietPerformanceMember $core 'Integration'|Where-Object {(Get-QuietPerformanceMember $_ 'Kind') -eq 'ControlledGitStatus'})|Select-Object -First 1
    $mode=Get-QuietPerformanceHostMode -Summary $summary
    $label=$summary.State.Platform+' / '+$summary.PowerShellVersion+' / '+$mode
    if(!$Evidence.Identities.Add($label)){$Evidence.Gaps.Add('Duplicate matrix environment: '+$label)}
    $row=New-QuietPerformanceRow -Summary $summary -Label $label -Mode $mode -Import $import -Suite $Suite -EntryPath $EntryPath
    if($controlled){
        $row.ControlledStates=@(Get-QuietPerformanceMember $controlled 'Scenarios').Count
        Add-QuietPerformanceScenarioLines -Evidence $Evidence -Label $label -Controlled $controlled
    }
    $profiledWorkloads=$null
    $profileData=Get-QuietPerformanceMember $summary 'Profiling'
    if($profileData){
        $row.Profiling=Get-QuietPerformanceMember $profileData 'State'
        $row.ClrCollectors=@(Get-QuietPerformanceMember $profileData 'Collectors').Count
        $profiledWorkloads=Add-QuietPerformanceProfiling -Evidence $Evidence -Label $label -ProfileData $profileData -SummaryDirectory (Split-Path $SummaryPath -Parent) -Suite $Suite
    }
    if($Suite -ne 'Git'){Add-QuietPerformanceWorkloads -Evidence $Evidence -Label $label -Core $core -ProfiledWorkloads $profiledWorkloads}
    if($Suite -ne 'Git' -and (!$import -or !$controlled -or $row.Profiling -ne 'Success')){$Evidence.Gaps.Add('Mandatory integration/profiling incomplete: '+$label)}
    if($row.State -ne 'Success' -or $row.Passed -le 0){$Evidence.Gaps.Add('Functional run did not succeed or contained no passing tests: '+$label)}
    $Evidence.Rows.Add([pscustomobject]$row)
}
function Add-QuietReportChart {
    <#
    .SYNOPSIS
    Reserves a chart slot: Markdown receives the Mermaid source, HTML receives the inline SVG.
    .DESCRIPTION
    The slot is an HTML comment that escaped report text cannot produce, because table cells encode '<'.
    .PARAMETER Text
    Report source being built.
    .PARAMETER Charts
    Charts already reserved; the slot number is the index of this chart.
    .PARAMETER Mermaid
    Fenced Mermaid block for the Markdown report.
    .PARAMETER Svg
    Script-free SVG for the HTML report.
    #>
    param([Parameter(Mandatory)][Text.StringBuilder]$Text,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Charts,[string]$Mermaid,[string]$Svg)
    [void]$Text.AppendLine('<!--quiet-chart:'+$Charts.Count+'-->')
    [void]$Text.AppendLine()
    $Charts.Add([pscustomobject]@{Mermaid=$Mermaid;Svg=$Svg})
}
function Add-QuietReportWorkloadSections {
    <#
    .SYNOPSIS
    Appends the workload definitions, coverage overview, per-workload charts and per-environment statistics.
    .PARAMETER Text
    Report source being built.
    .PARAMETER Charts
    Chart slots of the report.
    .PARAMETER Evidence
    Collected evidence.
    #>
    param([Parameter(Mandatory)][Text.StringBuilder]$Text,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Charts,[Parameter(Mandatory)]$Evidence)
    $workloads=$Evidence.Workloads
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('## Workloads')
    [void]$Text.AppendLine('')
    [void]$Text.AppendLine('Fresh-process startup uses four independent arms: telemetry on/off, diagnostic timers on/off, with rotating order and seven retained fresh processes per arm. Each process measures its real import, first git --version and three warm calls. The 21 warm observations belong to seven process subjects, not 21 independent fresh processes. This fixed workload is separate from the eight Git states. No user configuration or database is used.')
    [void]$Text.AppendLine('')
    [void]$Text.AppendLine('Phase timers measure result construction, caller metadata projection, save round-trip, writer queue wait, same-path write-gate wait, schema validation plus metadata JSON encoding, writer preparation/lookup and SQLite write. Save round-trip includes the worker phases and IPC/adaptation: never add it to those phases. Queue wait may include earlier background preparation; a near-zero writer preparation timer can mean preparation already completed. SQLite write includes binding, stepping, reset, locks and implicit transaction durability, not disk time alone. Telemetry-off save timings stay unavailable, never zero. Timers contain no business Data and are not stored in SQLite. Diagnostic short-call totals provide a control for timer overhead.')
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('Each workload is measured on its own. N is the number of observations behind the row. Quartiles and p95 use the nearest rank. A p95 marked **(max)** is the largest observation, which is always the case below 20 observations: it describes the worst run, not a stable tail. Q1–Q3 is the dispersion of the middle half. Instrumented rows use explicit phase timers or the line profiler; compare only matching methods and arms. `-` means no observation, never zero.')
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('### Coverage at a glance')
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('Observations and environments behind each workload. Dashed boxes have no observation. Import and the first call are timed but not profiled.')
    [void]$Text.AppendLine()
    $coverage=@(Get-QuietPerformanceWorkloadCoverage -Workloads $workloads.ToArray() -Catalog $Evidence.Definitions)
    Add-QuietReportChart -Text $Text -Charts $Charts -Mermaid (ConvertTo-QuietPerformanceMermaidOverview $coverage) -Svg (ConvertTo-QuietPerformanceSvgOverview $coverage)
    [void]$Text.AppendLine('### Definitions')
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('| Workload | Measure | Phase | Source | Limits |')
    [void]$Text.AppendLine('|---|---|---|---|---|')
    $described=[Collections.Generic.HashSet[ValueTuple[string,string]]]::new()
    foreach($workloadRow in $workloads){
        if(!$described.Add([ValueTuple[string,string]]::new($workloadRow.Workload,$workloadRow.Measure))){continue}
        [void]$Text.AppendLine((Format-QuietReportRow @($workloadRow.Workload,$workloadRow.Measure,$workloadRow.Phase,$workloadRow.Source,$workloadRow.Limits)))
    }
    $series=@(Get-QuietPerformanceChartSeries -Workloads $workloads.ToArray())
    if($series.Count){
        [void]$Text.AppendLine()
        [void]$Text.AppendLine('### Charts by workload')
        [void]$Text.AppendLine()
        [void]$Text.AppendLine('One chart per measure and variant, one bar per environment: the bar is the median, the thin line spans Q1–Q3, and the number at the tip is the median with its N. Bars of different environments are side by side, not ranked: their runtimes differ (see the note above). The tables below hold every statistic.')
        $chartGroups=[ordered]@{}
        foreach($chart in $series){if(!$chartGroups.Contains($chart.Workload)){$chartGroups[$chart.Workload]=[Collections.Generic.List[object]]::new()};$chartGroups[$chart.Workload].Add($chart)}
        foreach($chartGroup in $chartGroups.GetEnumerator()){
            [void]$Text.AppendLine()
            [void]$Text.AppendLine('<details open><summary>'+[Net.WebUtility]::HtmlEncode($chartGroup.Key)+' ('+$chartGroup.Value.Count+' charts)</summary>')
            [void]$Text.AppendLine()
            foreach($chart in $chartGroup.Value){
                Add-QuietReportChart -Text $Text -Charts $Charts -Mermaid (ConvertTo-QuietPerformanceMermaidChart $chart) -Svg (ConvertTo-QuietPerformanceSvgChart $chart)
                [void]$Text.AppendLine('<sub>'+(ConvertTo-QuietReportCell (Get-QuietPerformanceChartCaption $chart))+'</sub>')
                [void]$Text.AppendLine()
            }
            [void]$Text.AppendLine('</details>')
        }
    }
    [void]$Text.AppendLine()
    [void]$Text.AppendLine('### Statistics by environment')
    foreach($group in $workloads|Group-Object Host){
        [void]$Text.AppendLine()
        [void]$Text.AppendLine('#### '+(ConvertTo-QuietReportCell $group.Name))
        [void]$Text.AppendLine()
        [void]$Text.AppendLine('| Workload | Measure | Variant | N | Median ms | Q1–Q3 ms | Min–Max ms | p95 ms |')
        [void]$Text.AppendLine('|---|---|---|---:|---:|---:|---:|---:|')
        foreach($workloadRow in $group.Group){
            # Absent statistics have no members: a count of 0 and '-' for every value. Strict mode refuses them as members.
            $s=Get-QuietPerformanceMember $workloadRow 'Statistics'
            $stat={param([string]$Name) Get-QuietPerformanceMember $s $Name}
            [void]$Text.AppendLine((Format-QuietReportRow @($workloadRow.Workload,$workloadRow.Measure,$workloadRow.Variant,[int](& $stat 'Count'),(Format-QuietReportNumber (& $stat 'Median')),(Format-QuietReportRange (& $stat 'Q1') (& $stat 'Q3')),(Format-QuietReportRange (& $stat 'Min') (& $stat 'Max')),(Format-QuietReportP95 $s))))
        }
    }
}
function New-QuietPerformanceReportDocument {
    <#
    .SYNOPSIS
    Renders the report source (Markdown with chart slots) and its charts from the collected evidence.
    .PARAMETER Evidence
    Collected evidence.
    .PARAMETER Revision
    Workflow revision named in the report.
    .PARAMETER Suite
    Selected suite; Git-only reports have no workload sections.
    .OUTPUTS
    Source (LF text with chart slots), Charts and RuntimeNote.
    #>
    param([Parameter(Mandatory)]$Evidence,[string]$Revision,[string]$Suite)
    $text=[Text.StringBuilder]::new()
    $charts=[Collections.Generic.List[object]]::new()
    $gaps=$Evidence.Gaps
    [void]$text.AppendLine('# Performance results')
    [void]$text.AppendLine()
    [void]$text.AppendLine('Revision: `'+$Revision+'`. Generated: '+[DateTimeOffset]::UtcNow.ToString('o')+'.')
    [void]$text.AppendLine()
    [void]$text.AppendLine($(if($gaps.Count){'**Evidence status: INCOMPLETE or FAILED.** Read the explicit gaps below; missing measurements are not passes.'}else{'**Evidence status: COMPLETE for the reports listed below.** All listed functional runs and requested profilers succeeded.'}))
    [void]$text.AppendLine()
    if($Evidence.ReusedBundles.Count){
        [void]$text.AppendLine('**Reused evidence: '+$Evidence.ReusedBundles.Count+' evidence bundle(s) read here were not measured on this revision.** Their jobs reused the green result of an earlier run, which no change since then reaches, and bring its measurements, taken at revision '+((@($Evidence.ReusedRevisions)|ForEach-Object {'`'+$_+'`'}) -join ', ')+'. The reuse receipts of the run name each job and the run it reused.')
        [void]$text.AppendLine()
    }
    [void]$text.AppendLine('This report is readable without opening CLR traces. Import and Git timing samples are uninstrumented; profiling runs separately. Results describe these machines and versions, not a universal OS speed ranking. Allocations are cumulative managed allocations corrected by a paired baseline, not retained memory. `-` means unavailable, never zero.')
    if($Suite -eq 'Git'){[void]$text.AppendLine();[void]$text.AppendLine('**Scope: Git-only. Core integration, fresh imports and profilers were not requested for these reports.**')}
    [void]$text.AppendLine()
    [void]$text.AppendLine('## Matrix and import comparison')
    [void]$text.AppendLine()
    [void]$text.AppendLine('| RID | PowerShell | CLR | Hosting | State | Passed | Failed | Duration: import median ms | Import p95 ms | Allocated MiB | Git states | Profiling | CLR collectors |')
    [void]$text.AppendLine('|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---|---:|')
    foreach($row in $Evidence.Rows){
        $importP95=Format-QuietReportNumber $row.ImportP95Ms
        if($row.ImportP95IsMax){$importP95+=' (max of '+$row.ImportCount+')'}
        [void]$text.AppendLine((Format-QuietReportRow @($row.RID,$row.PowerShell,$row.CLR,$row.Mode,$row.State,$row.Passed,$row.Failed,(Format-QuietReportNumber $row.ImportMedianMs),$importP95,(Format-QuietReportNumber $row.AllocatedMiB),$row.ControlledStates,$row.Profiling,$row.ClrCollectors)))
    }
    $runtimeNote=Get-QuietPerformanceRuntimeNote @($Evidence.Rows)
    [void]$text.AppendLine()
    [void]$text.AppendLine($runtimeNote)
    if($Suite -ne 'Git'){Add-QuietReportWorkloadSections -Text $text -Charts $charts -Evidence $Evidence}
    [void]$text.AppendLine()
    [void]$text.AppendLine('## Controlled Git scenarios')
    [void]$text.AppendLine()
    [void]$text.AppendLine('Eight owned states cover unborn, clean, mixed index/worktree edits, conflict, detached HEAD, linked worktree, dirty local submodule and 512 generated Unicode paths. Each has four human-status calls and four porcelain-v2 byte/NUL-text calls at two read sizes. The companion Git module is forbidden. Exact state oracles, output counts/digests, zero exit, complete streams and one completion are required.')
    [void]$text.AppendLine()
    [void]$text.AppendLine('| Host | Fixture | Duration: first quiet ms | Warm quiet median ms | Git reference median ms | Callback median ms | v2 transport checks |')
    [void]$text.AppendLine('|---|---|---:|---:|---:|---:|---:|')
    foreach($line in $Evidence.ScenarioLines){[void]$text.AppendLine($line)}
    [void]$text.AppendLine()
    [void]$text.AppendLine('## Where the instrumented work appears')
    [void]$text.AppendLine()
    [void]$text.AppendLine('User callback/workload and Core facade lines come from Profiler 4.3.0. CLR stacks come from pinned dotnet-trace 10.0.750501. An isolated engine has its own collector; integrated hosting shares the PowerShell PID. PS self wall time can include C# calls and waits. Distinct CLR frame-name counts identify code origins, **not CPU percentages or time shares**. These columns must not be added together. Native Git execution and unresolved frames are not relabeled as Core C#.')
    [void]$text.AppendLine()
    [void]$text.AppendLine('| Host | Observation | Code category | Measured value |')
    [void]$text.AppendLine('|---|---|---|---:|')
    foreach($line in $Evidence.ProfileLines){[void]$text.AppendLine($line)}
    [void]$text.AppendLine()
    [void]$text.AppendLine('## PowerShell line hotspots by environment')
    [void]$text.AppendLine()
    [void]$text.AppendLine('Up to 50 observed lines per environment, ordered by self wall time. Inclusive and self times overlap and are not an additive CPU breakdown. Paths and line numbers identify source locations; hits are instrumented observations.')
    [void]$text.AppendLine()
    foreach($group in $Evidence.Hotspots|Group-Object Host){
        [void]$text.AppendLine('### '+(ConvertTo-QuietReportCell $group.Name))
        [void]$text.AppendLine()
        [void]$text.AppendLine('| Workload | Category | Source | Line | Hits | Self ms | Inclusive ms |')
        [void]$text.AppendLine('|---|---|---|---:|---:|---:|---:|')
        foreach($line in $group.Group){
            [void]$text.AppendLine((Format-QuietReportRow @($line.Workload,$line.Category,$line.Path,$line.Line,$line.Hits,(Format-QuietReportNumber $line.SelfMs),(Format-QuietReportNumber $line.InclusiveMs))))
        }
        [void]$text.AppendLine()
    }
    [void]$text.AppendLine('## CLR trace provenance')
    [void]$text.AppendLine()
    [void]$text.AppendLine('Trace and speedscope names refer to their original per-environment evidence artifacts; the combined HTML is self-contained and does not need those files to display the tables.')
    [void]$text.AppendLine()
    [void]$text.AppendLine('| Host | PID | Trace | Speedscope | Trace bytes | SHA-256 |')
    [void]$text.AppendLine('|---|---:|---|---|---:|---|')
    foreach($collector in $Evidence.Collectors){
        [void]$text.AppendLine((Format-QuietReportRow @($collector.Host,$collector.PID,$collector.Trace,$collector.Speedscope,$collector.Bytes,$collector.SHA256)))
    }
    [void]$text.AppendLine()
    [void]$text.AppendLine('## Evidence gaps and interpretation')
    [void]$text.AppendLine()
    if($gaps.Count){foreach($gap in $gaps){[void]$text.AppendLine('- '+(ConvertTo-QuietReportCell $gap))}}else{[void]$text.AppendLine('- No missing or modified evidence was detected in the supplied bundles.')}
    [void]$text.AppendLine('- Fresh-import samples use seven retained pairs after one discarded warm-up pair, with no user profile and warm filesystem caches. First engine calls and warm calls are separate observations. With seven imports, the import p95 is the largest of the seven.')
    [void]$text.AppendLine('- '+$runtimeNote)
    [void]$text.AppendLine('- Distinct CLR frame-name counts identify where code comes from. They are never CPU shares, and they cover the whole profiled run, not one workload. Profiler collectors attach after import and engine start, so import and the first call are measured but not profiled.')
    [void]$text.AppendLine('- Assertions have no machine-dependent speed threshold. Property/fuzz inputs, seeds and targeted mutation outcomes remain in the JSON receipts. A small mutant catalogue is not exhaustive coverage.')
    [void]$text.AppendLine('- This report verifies supplied checksums and identifies the workflow revision/run. Checksums alone do not authenticate the author, and local results do not prove unexecuted ARM64 or remote matrix jobs.')
    [void]$text.AppendLine('- Detailed JSON, partial failure logs, source identities, fixture manifests, PS speedscope/line data and raw/converted CLR traces remain beside this Markdown report in the job artifacts.')
    [pscustomobject]@{Source=(ConvertTo-QuietLfText $text.ToString());Charts=$charts;RuntimeNote=$runtimeNote}
}
function Get-QuietPerformanceHtmlHead {
    <#
    .SYNOPSIS
    Returns the self-contained HTML head: strict content security policy, no external resource, light and dark styles.
    #>
    @'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="referrer" content="no-referrer"><title>Quietly performance evidence</title>
<style>
:root{--page:#f5f7fa;--surface:#fcfcfb;--ink:#17283b;--ink-2:#52514e;--muted:#898781;--grid:#c9d3df;--head:#e5edf7;--title:#123e69;--link:#005fa9;--series:#2a78d6;--hover:#eef3fa}
@media (prefers-color-scheme:dark){:root{--page:#0d0d0d;--surface:#1a1a19;--ink:#f0efec;--ink-2:#c3c2b7;--muted:#898781;--grid:#2c2c2a;--head:#22262c;--title:#9ec5f4;--link:#86b6ef;--series:#3987e5;--hover:#24272b}}
body{font:16px/1.5 system-ui,sans-serif;margin:2rem 16px;color:var(--ink);background:var(--page)}main{max-width:100rem;margin:auto}table{display:block;overflow-x:auto;border-collapse:collapse;background:var(--surface);margin:1rem 0}th,td{padding:.5rem .7rem;border:1px solid var(--grid);text-align:left}th{background:var(--head)}h1,h2,h3,h4{color:var(--title)}code{overflow-wrap:anywhere}td{overflow-wrap:anywhere}a{color:var(--link)}
details{margin:1rem 0}summary{cursor:pointer;font-weight:600;color:var(--title)}sub{display:block;color:var(--ink-2);line-height:1.4;margin:-.25rem 0 1rem}
.qc-figure{margin:1rem 0;padding:.75rem;background:var(--surface);border:1px solid var(--grid);border-radius:6px;overflow-x:auto}.qc{display:block;font:12px system-ui,sans-serif}
.qc-title{fill:var(--ink);font-weight:600;font-size:13px}.qc-key,.qc-n,.qc-box-detail{fill:var(--ink-2)}.qc-label{fill:var(--ink-2)}.qc-value{fill:var(--ink);font-variant-numeric:tabular-nums}
.qc-axis{stroke:var(--grid);stroke-width:1}.qc-bar{fill:var(--series)}.qc-whisker{stroke:var(--ink);stroke-width:1.5}.qc-hit{fill:transparent}.qc-row:hover .qc-hit{fill:var(--hover)}
.qc-box{fill:var(--surface);stroke:var(--series);stroke-width:1.5}.qc-gap{stroke:var(--muted);stroke-dasharray:4 3}.qc-box-name{fill:var(--ink);font-weight:600}
</style></head><body><main>
'@
}
function Write-QuietPerformanceReportFiles {
    <#
    .SYNOPSIS
    Writes PERFORMANCES_RESULTS.md (Mermaid charts), .html (inline SVG charts) and .json as UTF-8 without BOM.
    .PARAMETER OutputDirectory
    Existing report destination.
    .PARAMETER Document
    Report from New-QuietPerformanceReportDocument.
    .PARAMETER Evidence
    Collected evidence for the JSON record.
    .PARAMETER Revision
    Workflow revision.
    .PARAMETER ExpectedReports
    Required matrix receipt count recorded in the JSON.
    .PARAMETER ManifestCount
    Number of bundle manifests read.
    .OUTPUTS
    Markdown, Html and Json paths.
    #>
    param([Parameter(Mandatory)][string]$OutputDirectory,[Parameter(Mandatory)]$Document,[Parameter(Mandatory)]$Evidence,[string]$Revision,[int]$ExpectedReports,[int]$ManifestCount)
    $markdown=[IO.Path]::Combine($OutputDirectory,'PERFORMANCES_RESULTS.md')
    $jsonPath=[IO.Path]::Combine($OutputDirectory,'PERFORMANCES_RESULTS.json')
    $htmlPath=[IO.Path]::Combine($OutputDirectory,'PERFORMANCES_RESULTS.html')
    $charts=$Document.Charts
    $slot=[regex]'<!--quiet-chart:(\d+)-->'
    $markdownText=$slot.Replace($Document.Source,{param($match)$charts[[int]$match.Groups[1].Value].Mermaid})
    [void][IO.File]::WriteAllTextAsync($markdown,$markdownText,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
    $body=(Microsoft.PowerShell.Utility\ConvertFrom-Markdown -InputObject $Document.Source).Html
    $body=$slot.Replace($body,{param($match)'<figure class="qc-figure">'+$charts[[int]$match.Groups[1].Value].Svg+'</figure>'})
    [IO.File]::WriteAllText($htmlPath,(ConvertTo-QuietLfText ((Get-QuietPerformanceHtmlHead)+$body+"`n</main></body></html>`n")),[Text.UTF8Encoding]::new($false))
    $workloadRecords=@(foreach($workloadRow in $Evidence.Workloads){
        # Absent statistics have no members: a count of 0 and null values. Strict mode refuses them as members.
        $s=Get-QuietPerformanceMember $workloadRow 'Statistics'
        $stat={param([string]$Name) Get-QuietPerformanceMember $s $Name}
        [ordered]@{Host=$workloadRow.Host;Workload=$workloadRow.Workload;Measure=$workloadRow.Measure;Variant=$workloadRow.Variant;Phase=$workloadRow.Phase;Instrumented=$workloadRow.Instrumented;Source=$workloadRow.Source;Limits=$workloadRow.Limits;Count=[int](& $stat 'Count');Min=(& $stat 'Min');Q1=(& $stat 'Q1');Median=(& $stat 'Median');Q3=(& $stat 'Q3');Max=(& $stat 'Max');Iqr=(& $stat 'Iqr');P95=(& $stat 'P95');P95IsMax=(& $stat 'P95IsMax')}
    })
    # Ordered keys keep the JSON byte-identical between runs; hashtable order varies per process.
    $record=[ordered]@{Revision=$Revision;Rows=$Evidence.Rows.ToArray();Workloads=$workloadRecords;RuntimeNote=$Document.RuntimeNote;Statistics='Nearest-rank quartiles and p95; P95IsMax marks a p95 equal to the largest observation (always true below 20 observations).';ProfilingLines=$Evidence.Hotspots.ToArray();Collectors=$Evidence.Collectors.ToArray();EvidenceGaps=$Evidence.Gaps.ToArray();ExpectedReports=$ExpectedReports;ManifestCount=$ManifestCount}
    # Present only when a bundle comes from an earlier run: a report measured on its own revision keeps its record as it was.
    if($Evidence.ReusedBundles.Count){$record.ReusedManifestCount=$Evidence.ReusedBundles.Count;$record.ReusedRevisions=[string[]]@($Evidence.ReusedRevisions)}
    Write-WorkspaceJson $jsonPath $record
    [pscustomobject]@{Markdown=$markdown;Html=$htmlPath;Json=$jsonPath}
}
function Write-QuietPerformanceReportManifest {
    <#
    .SYNOPSIS
    Records the three report files in the output's evidence manifest: updates a bundle manifest, or creates a combined one.
    .PARAMETER OutputDirectory
    Report destination.
    .PARAMETER Paths
    Markdown, Html and Json paths.
    .PARAMETER Gaps
    Evidence gaps recorded in a new combined manifest.
    .PARAMETER Revision
    Workflow revision.
    .PARAMETER EvidenceRoot
    Root the source manifests are made relative to.
    .PARAMETER Manifests
    Source bundle manifests.
    #>
    param([Parameter(Mandatory)][string]$OutputDirectory,[Parameter(Mandatory)]$Paths,[AllowEmptyCollection()][string[]]$Gaps=@(),[string]$Revision,[string]$EvidenceRoot,[AllowEmptyCollection()][object[]]$Manifests=@())
    $reports=@($Paths.Markdown,$Paths.Json,$Paths.Html)
    $records=@(foreach($path in $reports){[ordered]@{Path=[IO.Path]::GetFileName($path);Bytes=(Get-Item $path).Length;SHA256=(Get-FileHash $path -Algorithm SHA256).Hash}})
    $localManifest=[IO.Path]::Combine($OutputDirectory,'evidence-manifest.json')
    if(Test-Path $localManifest){
        $manifest=Get-Content $localManifest -Raw -Encoding utf8|ConvertFrom-Json
        $manifest.Files=@($manifest.Files|Where-Object Path -NotIn @('PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.json','PERFORMANCES_RESULTS.html'))+$records
        Write-WorkspaceJson $localManifest $manifest
    }else{
        Write-WorkspaceJson $localManifest ([ordered]@{
            Revision=$Revision;Repository=$env:GITHUB_REPOSITORY;RunId=$env:GITHUB_RUN_ID;RunAttempt=$env:GITHUB_RUN_ATTEMPT
            # Hashed through .NET: the PowerShell provider would read a backslash in a Linux name as a separator.
            EvidenceGaps=$Gaps;SourceManifests=@(foreach($file in $Manifests){[ordered]@{Path=[IO.Path]::GetRelativePath([IO.Path]::GetFullPath($EvidenceRoot),$file.FullName).Replace('\','/');SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($file.FullName)))}})
            Files=$records
        })
    }
}
Export-ModuleMember -Function 'Invoke-QuietScriptNewCorePerformanceReport'
