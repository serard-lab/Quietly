#requires -Version 7.7
Set-StrictMode -Version Latest
function Assert-QuietCiPlanResults {
    <#
    .SYNOPSIS
    Rejects failed, cancelled, missing or wrongly skipped jobs required by the selective plan.
    .DESCRIPTION
    The plan of a draft pull request starts no campaign (CiPlanDraftStartsCampaign otherwise). Its receipt records
    QualificationMode 'draft' and Ready false: it proves that the run happened, never that the revision is qualified.
    .PARAMETER Needs
    GitHub needs object with planning outputs and actual results.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Needs)
    $issues=[Collections.Generic.List[string]]::new()
    # A job is a dictionary from GitHub and may be anything in a malformed input: strict mode refuses an absent member,
    # so members are read here, $null when absent.
    $member={param($Value,[string]$Name) if($Value -is [Collections.IDictionary]){$Value[$Name]}elseif($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    foreach($name in @('plan','source-checks')){
        if(!$Needs.Contains($name) -or (& $member $Needs[$name] 'result') -cne 'success'){$issues.Add('CiPlanPrerequisiteRequired: '+$name)}
    }
    $outputs=& $member $Needs['plan'] 'outputs'
    if($outputs -isnot [Collections.IDictionary]){$outputs=@{}}
    $draft=$outputs['draft']
    if($draft -cnotin @('true','false')){$issues.Add('CiPlanOutputMissing: draft')}
    $isDraft=$draft -ceq 'true'
    $renew=$outputs['renew_image_caches'] -ceq 'true'
    $requirements=[ordered]@{
        products='run_products';smokes='run_smokes';'tooling-only'='run_tooling';'companion-checks'='run_companion_checks';readytorun='run_readytorun'
        # One flag starts the measurements of the engine, by host or by batch, and the report that merges them: both must succeed.
        'engine-coverage'='run_engine_coverage';'engine-coverage-report'='run_engine_coverage'
        'engine-mutation'='run_engine_mutation';'engine-mutation-report'='run_engine_mutation'
    }
    foreach($name in $requirements.Keys){
        $flag=$outputs[$requirements[$name]]
        if($flag -cnotin @('true','false')){$issues.Add('CiPlanOutputMissing: '+$requirements[$name])}
        if(!$Needs.Contains($name)){$issues.Add('CiPlanJobMissing: '+$name);continue}
        if($flag -cnotin @('true','false')){continue}
        # The flag is exactly true or false here.
        $on=[bool]::Parse($flag)
        if($isDraft -and $on){$issues.Add('CiPlanDraftStartsCampaign: '+$name)}
        $expected=if($on){'success'}else{'skipped'}
        # An empty matrix has no runner. The report still has to verify every batch of this revision.
        # PSMutant-Equivalent: -ceq -> -eq: the name is a key of the table above, which spells engine-mutation in one case only.
        $matrix=$name -ceq 'engine-mutation' -and $on
        if($matrix -and $outputs['run_engine_coverage'] -ceq 'true'){
            $coverage=& $member $Needs['engine-coverage'] 'outputs'
            # PSMutant-Equivalent: -ceq -> -eq: the expected value is two brackets, which have no case variant.
            if((& $member $coverage 'pending') -ceq '[]'){$expected='skipped'}
        }
        $observed=& $member $Needs[$name] 'result'
        if($observed -cne $expected){$issues.Add('CiPlanScopeResultMismatch: '+$name+' expected '+$expected+'; observed '+$observed)}
    }
    if($renew -and (& $member $Needs['images'] 'result') -cne 'success'){
        $issues.Add('CiPlanImageCacheRenewalRequired')
    }
    if($isDraft -and $renew){$issues.Add('CiPlanDraftStartsCampaign: images')}
    # A plan that asks for the images, for a changed action of their preparation alone too, needs them prepared.
    if($outputs['run_images'] -ceq 'true' -and (& $member $Needs['images'] 'result') -cne 'success'){$issues.Add('CiPlanImagesRequired')}
    foreach($name in @($Needs.Keys|Sort-Object)){
        if($name -cnotin @('plan','source-checks') -and !$requirements.Contains($name) -and (& $member $Needs[$name] 'result') -cnotin @('success','skipped')){$issues.Add('CiPlanJobFailed: '+$name)}
    }
    if($issues.Count){throw ($issues -join "`n")}
    [pscustomobject]@{SchemaVersion=2;Ready=!$isDraft;QualificationMode=$(if($isDraft){'draft'}else{'selected'});Jobs=$Needs}
}
Export-ModuleMember -Function Assert-QuietCiPlanResults
