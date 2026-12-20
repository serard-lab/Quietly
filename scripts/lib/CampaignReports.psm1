#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'PerformanceCharts.psm1')) -DisableNameChecking -ErrorAction Stop

function Read-QuietCampaignEvidence {
    <# .SYNOPSIS
    Reads one JSON file from the selected campaign directory when present.
    .PARAMETER Path
    Expected evidence file.
    #>
    param([string]$Path)
    if([IO.File]::Exists($Path)){
        $encoding=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
        [IO.File]::ReadAllText($Path,$encoding) | ConvertFrom-Json
    }
}

function Get-QuietCampaignCharts {
    <# .SYNOPSIS
    Projects known evidence files into independent mutation and profiling series.
    .PARAMETER Directory
    Campaign output directory.
    .PARAMETER Kind
    Evidence contract for the selected campaign.
    #>
    param([string]$Directory,[string]$Kind)
    # Evidence may be absent or partial: strict mode refuses an absent member, so every evidence field is read by name.
    $member={param($Value,[string]$Name) if($Value -is [Collections.IDictionary]){$Value[$Name]}elseif($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    if($Kind -eq 'ScriptMutation'){
        # The judged result.json of Invoke-ScriptsMutation; PSMutant counts a timed-out mutant as killed.
        $evidence=Read-QuietCampaignEvidence ([IO.Path]::Combine($Directory,'result.json'))
        foreach($file in (& $member $evidence 'Files')){
            $counts=[ordered]@{'Killed by a test'=[int](& $member $file 'Killed')-[int](& $member $file 'TimedOut');'Timed out'=(& $member $file 'TimedOut');Survived=(& $member $file 'Survived')}
            [pscustomobject]@{Heading=(& $member $file 'Name');Unit='Mutants';Rows=@(foreach($key in $counts.Keys){[pscustomobject]@{Label=$key;Value=$counts[$key]}})}
        }
        return
    }
    $performance=Read-QuietCampaignEvidence ([IO.Path]::Combine($Directory,'component-performance.json'))
    if($performance){
        [pscustomobject]@{
            Heading='Performance'
            Unit='Milliseconds'
            Rows=@([pscustomobject]@{Label='Test run elapsed time';Value=(& $member $performance 'TestRunElapsedMs')})
        }
    }
    foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($Directory,'mutation-evidence')) -Filter '*.json' -File -ErrorAction SilentlyContinue){
        $evidence=Read-QuietCampaignEvidence $file.FullName
        $results=& $member $evidence 'Results'
        $outcomes=if($results){$results|ForEach-Object {& $member $_ 'State'}}else{& $member $evidence 'Cases'|ForEach-Object {& $member $_ 'Outcome'}}
        $rows=@($outcomes|Group-Object|ForEach-Object {[pscustomobject]@{Label=$_.Name;Value=$_.Count}})
        $selected=& $member $evidence 'Selected';$completed=& $member $evidence 'Completed'
        if($selected -gt $completed){$rows+=[pscustomobject]@{Label='Pending';Value=$selected-$completed}}
        [pscustomobject]@{Heading=$file.BaseName;Unit='Mutants';Rows=$rows}
    }
    foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($Directory,'profiling')) -Filter '*.profile.json' -File -ErrorAction SilentlyContinue){
        $trace=Read-QuietCampaignEvidence $file.FullName
        foreach($series in @(@{Title='Top functions';Rows=(& $member $trace 'TopFunctionsBySelfDuration')},@{Title='Top lines';Rows=(& $member $trace 'TopLinesBySelfDuration')})){
            $rows=@(foreach($row in $series.Rows|Select-Object -First 8){
                # PSMutant-Equivalent: -ceq -> -eq: the two local series titles differ by more than case and never come from the trace.
                $label=if($series.Title -ceq 'Top functions' -and (& $member $row 'Function')){& $member $row 'Function'}else{[IO.Path]::GetFileName((& $member $row 'File'))+':'+(& $member $row 'Line')}
                [pscustomobject]@{Label=$label;Value=(& $member $row 'SelfMs')}
            })
            [pscustomobject]@{Heading=$series.Title;Unit='Self time (ms)';Rows=$rows}
        }
    }
}

function Write-QuietCampaignReport {
    <# .SYNOPSIS
    Writes Markdown and standalone HTML tables and an optional GitHub job summary.
    .PARAMETER Directory
    Owned directory for this campaign.
    .PARAMETER Kind
    Source evidence contract.
    .PARAMETER Title
    Human-readable campaign title.
    .PARAMETER Outcome
    Outcome of the campaign step, independent of the report content.
    .PARAMETER SummaryPath
    Optional GitHub Markdown summary file to append to.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Directory,[Parameter(Mandatory)][ValidateSet('ScriptMutation','Component')][string]$Kind,[Parameter(Mandatory)][string]$Title,[Parameter(Mandatory)][ValidateSet('success','failure','cancelled')][string]$Outcome,[string]$SummaryPath)
    if(!$PSCmdlet.ShouldProcess($Directory,'Write campaign reports')){return}
    $directoryPath=[IO.Path]::GetFullPath($Directory,(Get-Location).ProviderPath)
    $charts=@(Get-QuietCampaignCharts -Directory $directoryPath -Kind $Kind)
    $titleText=ConvertTo-QuietChartText $Title 120
    $markdown=[Collections.Generic.List[string]]::new()
    $markdown.AddRange([string[]]@("# $titleText",'',"Campaign outcome **$Outcome**.",''))
    $html=[Collections.Generic.List[string]]::new()
    $html.AddRange([string[]]@('<!doctype html>',('<html lang="en"><meta charset="utf-8"><title>{0}</title>' -f (ConvertTo-QuietChartXml $titleText)),
        '<style>body{font:1rem system-ui;max-width:60rem;margin:2rem auto;padding:0 1rem}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:.4rem;border-bottom:1px solid #888}td:last-child{text-align:right}</style>',
        ('<h1>{0}</h1><p>Campaign outcome <strong>{1}</strong>.</p>' -f (ConvertTo-QuietChartXml $titleText),$Outcome)))
    if(!@($charts|Where-Object {$_.Rows.Count}).Count){
        $markdown.Add('No campaign measurements were produced.');$markdown.Add('')
        $html.Add('<p>No campaign measurements were produced.</p>')
    }
    foreach($chart in $charts){
        $rows=@($chart.Rows|Where-Object {$null -ne $_.Value -and [double]::IsFinite([double]$_.Value) -and $_.Value -ge 0})
        if(!$rows.Count){continue}
        $heading=ConvertTo-QuietChartText $chart.Heading 100
        $values=@($rows|ForEach-Object {([double]$_.Value).ToString('0.###',[Globalization.CultureInfo]::InvariantCulture)})
        $markdown.AddRange([string[]]@("## $heading",'',('| Item | '+$chart.Unit+' |'),'| --- | ---: |'))
        $html.Add(('<h2>{0}</h2><table><thead><tr><th>Item</th><th>{1}</th></tr></thead><tbody>' -f (ConvertTo-QuietChartXml $heading),(ConvertTo-QuietChartXml $chart.Unit)))
        for($i=0;$i -lt $rows.Count;$i++){
            $markdown.Add(('| {0} | {1} |' -f (ConvertTo-QuietChartText $rows[$i].Label 100),$values[$i]))
            $html.Add(('<tr><th scope="row">{0}</th><td>{1}</td></tr>' -f (ConvertTo-QuietChartXml $rows[$i].Label),$values[$i]))
        }
        $markdown.Add('');$html.Add('</tbody></table>')
    }
    $html.Add('</html>')
    $short=($markdown -join "`n")+"`n"
    $details=''
    if($Kind -eq 'ScriptMutation' -and ($evidence=Read-QuietCampaignEvidence ([IO.Path]::Combine($directoryPath,'result.json')))){
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptMutationReport.psm1')) -DisableNameChecking -ErrorAction Stop
        # A result without State reads as Unknown; strict mode refuses the absent member.
        $recorded=[string]$evidence.PSObject.Properties['State']?.Value
        $state=if([string]::IsNullOrWhiteSpace($recorded)){'Unknown'}else{$recorded}
        $details="`n"+(ConvertTo-QuietScriptsMutationMarkdown -Outcome $evidence -State $state)
    }
    $encoding=[Text.UTF8Encoding]::new($false)
    [void][IO.Directory]::CreateDirectory($directoryPath)
    [IO.File]::WriteAllText([IO.Path]::Combine($directoryPath,'report.md'),$short+$details,$encoding)
    [IO.File]::WriteAllText([IO.Path]::Combine($directoryPath,'report.html'),($html -join "`n")+"`n",$encoding)
    if($SummaryPath){[IO.File]::AppendAllText([IO.Path]::GetFullPath($SummaryPath,(Get-Location).ProviderPath),$short,$encoding)}
}

Export-ModuleMember -Function Write-QuietCampaignReport
