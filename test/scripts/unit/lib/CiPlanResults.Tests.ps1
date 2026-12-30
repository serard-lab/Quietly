#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CiPlanResults
    $seed=Get-QuietTestSeed
    $prerequisites=@('plan','source-checks')
    $scoped=[ordered]@{products='run_products';smokes='run_smokes';'tooling-only'='run_tooling';'companion-checks'='run_companion_checks';readytorun='run_readytorun'
        'engine-coverage'='run_engine_coverage';'engine-coverage-report'='run_engine_coverage'
        'engine-mutation'='run_engine_mutation';'engine-mutation-report'='run_engine_mutation'}
    # The report that merges the hosts or the batches of the engine has no flag of its own: it reads the one of its measurements.
    $declaring=@($scoped.Keys|Where-Object {$_ -cnotin 'engine-coverage-report','engine-mutation-report'})
    $flagNameOf={param([string]$Job)if($Job -cin 'engine-coverage-report','engine-mutation-report'){$Job -creplace '-report\z',''}else{$Job}}
    $results=@('success','skipped','failure','cancelled','Success',$null)
    $flags=@('true','false','True','',$null,'<absent>')
    $draftOf={param([hashtable]$Flag)if($Flag.ContainsKey('draft')){$Flag['draft']}else{'false'}}
    # Builds a needs object; '<absent>' removes the job or the flag. The draft output is 'false' unless Flag names it.
    $newNeeds={param([hashtable]$Prerequisite,[hashtable]$Flag,[hashtable]$Result,[hashtable]$Extra=@{})
        $needs=[ordered]@{}
        foreach($name in $prerequisites){if($Prerequisite[$name] -cne '<absent>'){$needs[$name]=[pscustomobject]@{result=$Prerequisite[$name]}}}
        if($needs.Contains('plan')){
            $outputs=[ordered]@{};foreach($name in $declaring){if($Flag[$name] -cne '<absent>'){$outputs[$scoped[$name]]=$Flag[$name]}}
            if((& $draftOf $Flag) -cne '<absent>'){$outputs['draft']=& $draftOf $Flag}
            $needs['plan']=[pscustomobject]@{result=$Prerequisite['plan'];outputs=$outputs}
        }
        foreach($name in $scoped.Keys){if($Result[$name] -cne '<absent>'){$needs[$name]=[pscustomobject]@{result=$Result[$name]}}}
        foreach($name in $Extra.Keys){$needs[$name]=[pscustomobject]@{result=$Extra[$name]}}
        $needs
    }
    # Independent oracle written from the contract: prerequisites succeed, the draft state is known, each scoped job
    # matches its flag, a draft starts nothing, others never fail.
    $expectedIssues={param([hashtable]$Prerequisite,[hashtable]$Flag,[hashtable]$Result,[hashtable]$Extra=@{})
        $issues=[Collections.Generic.List[string]]::new()
        foreach($name in $prerequisites){if($Prerequisite[$name] -ceq '<absent>' -or $Prerequisite[$name] -cne 'success'){$issues.Add("CiPlanPrerequisiteRequired: $name")}}
        $draft=if($Prerequisite['plan'] -ceq '<absent>'){$null}else{& $draftOf $Flag}
        if($draft -cne 'true' -and $draft -cne 'false'){$issues.Add('CiPlanOutputMissing: draft')}
        foreach($name in $scoped.Keys){
            $declared=if($Prerequisite['plan'] -ceq '<absent>'){$null}else{$Flag[(& $flagNameOf $name)]}
            $known=$declared -ceq 'true' -or $declared -ceq 'false'
            if(!$known){$issues.Add("CiPlanOutputMissing: $($scoped[$name])")}
            if($Result[$name] -ceq '<absent>'){$issues.Add("CiPlanJobMissing: $name");continue}
            if(!$known){continue}
            if($draft -ceq 'true' -and $declared -ceq 'true'){$issues.Add("CiPlanDraftStartsCampaign: $name")}
            $expected=if($declared -ceq 'true'){'success'}else{'skipped'}
            if($Result[$name] -cne $expected){$issues.Add("CiPlanScopeResultMismatch: $name expected $expected; observed $($Result[$name])")}
        }
        foreach($name in @($Extra.Keys|Sort-Object)){if($Extra[$name] -cne 'success' -and $Extra[$name] -cne 'skipped'){$issues.Add("CiPlanJobFailed: $name")}}
        ,$issues.ToArray()
    }
    $observedIssues={param($Needs)
        try{
            $receipt=Assert-QuietCiPlanResults -Needs $Needs
            $mode=if($Needs.plan.outputs['draft'] -ceq 'true'){'draft'}else{'selected'}
            if($receipt.Ready -ne ($mode -ceq 'selected') -or $receipt.SchemaVersion -ne 2 -or $receipt.QualificationMode -cne $mode){throw 'receipt'}
            return ,@()
        }
        catch{return ,[string[]]$_.Exception.Message.Split("`n")}
    }
}

Describe 'Assert-QuietCiPlanResults' {
    It 'requires both reports even when the coverage host restored the complete mutation matrix' {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        foreach($name in 'engine-coverage','engine-mutation'){$flag[$name]='true';$result[$name+'-report']='success'}
        $result['engine-coverage']='success'
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result
        $needs['engine-coverage']=@{result='success';outputs=@{pending='[]'}}
        (Assert-QuietCiPlanResults -Needs $needs).Ready|Should -BeTrue
        $needs['engine-mutation-report'].result='skipped'
        {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw '*CiPlanScopeResultMismatch: engine-mutation-report*'
        $needs['engine-mutation-report'].result='success'
        foreach($invalid in '[2]','[ ]','', 'null'){
            $needs['engine-coverage'].outputs.pending=$invalid
            {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw '*CiPlanScopeResultMismatch: engine-mutation expected success*'
        }
    }

    It 'still requires the mutation matrix when the coverage flag is <Coverage>, not exactly true' -ForEach @(@{Coverage='True'},@{Coverage='TRUE'}) {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $flag['engine-mutation']='true';$result['engine-mutation-report']='success'
        $flag['engine-coverage']=$Coverage;$result['engine-coverage']='success';$result['engine-coverage-report']='success'
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result
        # The coverage host restored every batch, so the matrix is empty and its job is skipped.
        $needs['engine-coverage']=@{result='success';outputs=@{pending='[]'}}
        $observed=& $observedIssues $needs
        $observed|Should -BeExactly @(
            'CiPlanOutputMissing: run_engine_coverage','CiPlanOutputMissing: run_engine_coverage'
            'CiPlanScopeResultMismatch: engine-mutation expected success; observed skipped')
    }

    It 'requires successful image preparation for a requested cache renewal' {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result @{images='skipped'}
        $needs.plan.outputs['renew_image_caches']='true'
        {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw '*CiPlanImageCacheRenewalRequired*'
        $needs.images.result='success'
        (Assert-QuietCiPlanResults -Needs $needs).Ready|Should -BeTrue
    }

    It 'requires prepared images for a plan that asks for them: <Label>' -ForEach @(
        @{Label='skipped';Images='skipped';Asked='true';Expected='CiPlanImagesRequired'}
        @{Label='absent';Images='<absent>';Asked='true';Expected='CiPlanImagesRequired'}
        @{Label='failed';Images='failure';Asked='true';Expected="CiPlanImagesRequired`nCiPlanJobFailed: images"}
        @{Label='written in another case';Images='Success';Asked='true';Expected="CiPlanImagesRequired`nCiPlanJobFailed: images"}
        @{Label='prepared';Images='success';Asked='true';Expected=''}
        @{Label='not asked for';Images='skipped';Asked='false';Expected=''}
        @{Label='asked for in another case, which asks for nothing';Images='skipped';Asked='True';Expected=''}
    ) {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result $(if($Images -ceq '<absent>'){@{}}else{@{images=$Images}})
        $needs.plan.outputs['run_images']=$Asked
        $observed=& $observedIssues $needs
        (@($observed) -join "`n")|Should -BeExactly $Expected
    }

    It 'reads the jobs as the dictionaries that Assert-CiPlanResults.ps1 parses from JSON' {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $flag['products']='true';$result['products']='success'
        $json=(& $newNeeds @{plan='success';'source-checks'='success'} $flag $result @{images='skipped'})|ConvertTo-Json -Depth 5
        $needs=$json|ConvertFrom-Json -AsHashtable
        $needs['products']|Should -BeOfType [Collections.IDictionary]
        (Assert-QuietCiPlanResults -Needs $needs).Ready|Should -BeTrue
        $needs['products']['result']='failure'
        {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw -ExpectedMessage 'CiPlanScopeResultMismatch: products expected success; observed failure'
    }

    It 'accepts the plan of a draft that runs nothing, with a receipt that is never ready' {
        $flag=@{draft='true'};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $receipt=Assert-QuietCiPlanResults -Needs (& $newNeeds @{plan='success';'source-checks'='success'} $flag $result @{images='skipped';build='skipped'})
        $receipt.Ready|Should -BeFalse
        $receipt.Ready|Should -BeOfType [bool]
        $receipt.QualificationMode|Should -BeExactly 'draft'
        $receipt.SchemaVersion|Should -Be 2
    }

    It 'rejects a draft plan that starts <Job>' -ForEach @(
        foreach($job in 'products','smokes','tooling-only','companion-checks','readytorun'){@{Job=$job;Started=@($job)}}
        foreach($job in 'engine-coverage','engine-mutation'){@{Job=$job;Started=@($job,($job+'-report'))}}
    ) {
        $flag=@{draft='true'};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $flag[$Job]='true';foreach($name in $Started){$result[$name]='success'}
        $observed=& $observedIssues (& $newNeeds @{plan='success';'source-checks'='success'} $flag $result)
        $observed|Should -BeExactly @($Started|ForEach-Object {"CiPlanDraftStartsCampaign: $_"})
    }

    It 'rejects a draft plan that renews the image caches, even when the images succeeded' {
        $flag=@{draft='true'};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result @{images='success'}
        $needs.plan.outputs['renew_image_caches']='true'
        {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw -ExpectedMessage 'CiPlanDraftStartsCampaign: images'
        $needs.plan.outputs['draft']='false'
        (Assert-QuietCiPlanResults -Needs $needs).QualificationMode|Should -BeExactly 'selected'
    }

    It 'requires the draft state: <Label>' -ForEach @(
        @{Label='absent';Draft='<absent>'}
        @{Label='empty';Draft=''}
        @{Label='null';Draft=$null}
        @{Label='True with a capital';Draft='True'}
    ) {
        $flag=@{draft=$Draft};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        {Assert-QuietCiPlanResults -Needs (& $newNeeds @{plan='success';'source-checks'='success'} $flag $result)}|Should -Throw -ExpectedMessage 'CiPlanOutputMissing: draft'
    }

    It 'accepts every consistent selective plan' -ForEach @(
        foreach($mask in 0..127){@{Mask=$mask}}
    ) {
        $prerequisite=@{plan='success';'source-checks'='success'}
        $flag=@{};$result=@{};$index=0
        foreach($name in $declaring){$on=($Mask -shr $index) -band 1;$flag[$name]=if($on){'true'}else{'false'};$result[$name]=if($on){'success'}else{'skipped'};$index++}
        foreach($job in 'engine-coverage','engine-mutation'){$result[$job+'-report']=$result[$job]}
        $receipt=Assert-QuietCiPlanResults -Needs (& $newNeeds $prerequisite $flag $result @{images='skipped';'extra-checks'='success'})
        $receipt.Ready|Should -BeTrue
        $receipt.Jobs.Contains('images')|Should -BeTrue
    }

    It 'reports exactly the issues of <Job> with flag <FlagValue> and result <ResultValue>' -ForEach @(
        foreach($job in 'products','smokes','tooling-only','companion-checks','readytorun','engine-coverage','engine-mutation'){foreach($f in 'true','false','True','',$null,'<absent>'){foreach($r in 'success','skipped','failure','cancelled','<absent>'){@{Job=$job;FlagValue=$f;ResultValue=$r}}}}
    ) {
        $prerequisite=@{plan='success';'source-checks'='success'}
        $flag=@{};$result=@{};foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $flag[$Job]=$FlagValue;$result[$Job]=$ResultValue
        $observed=& $observedIssues (& $newNeeds $prerequisite $flag $result)
        $expected=& $expectedIssues $prerequisite $flag $result
        ($observed -join "`n")|Should -BeExactly ($expected -join "`n")
    }

    It 'requires the merged <Job> report beside its measurements: a <Result> report fails the plan' -ForEach @(
        foreach($job in 'engine-coverage','engine-mutation'){foreach($r in 'failure','cancelled','skipped'){@{Job=$job;Result=$r}}}
    ) {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $flag[$Job]='true';$result[$Job]='success';$result[$Job+'-report']=$Result
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result
        {Assert-QuietCiPlanResults -Needs $needs}|Should -Throw -ExpectedMessage "CiPlanScopeResultMismatch: $Job-report expected success; observed $Result"
        $needs[$Job+'-report'].result='success'
        (Assert-QuietCiPlanResults -Needs $needs).Ready|Should -BeTrue
    }

    It 'matches the oracle on random combinations of prerequisites, flags, results and extra jobs' {
        $null=Invoke-QuietProperty -Name 'plan-results' -Seed $seed -Count 400 -Generator {param($random)
            $prerequisite=@{};foreach($name in $prerequisites){$prerequisite[$name]=Get-QuietRandomItem $random @('success','success','success','failure','skipped','cancelled','<absent>')}
            $flag=@{};$result=@{};foreach($name in $scoped.Keys){$flag[$name]=Get-QuietRandomItem $random $flags;$result[$name]=Get-QuietRandomItem $random (@($results)+'<absent>')}
            $flag['draft']=Get-QuietRandomItem $random @('false','false','false','true','true','True','',$null,'<absent>')
            $extra=@{};foreach($index in 1..$random.Next(0,4)){$extra['job-'+(New-QuietRandomString $random 'abc' 1 3)]=Get-QuietRandomItem $random $results}
            [pscustomobject]@{Prerequisite=$prerequisite;Flag=$flag;Result=$result;Extra=$extra}
        } -Property {param($case)
            $observed=& $observedIssues (& $newNeeds $case.Prerequisite $case.Flag $case.Result $case.Extra)
            $expected=& $expectedIssues $case.Prerequisite $case.Flag $case.Result $case.Extra
            if(($observed -join "`n") -cne ($expected -join "`n")){throw "observed [$($observed -join ' | ')] expected [$($expected -join ' | ')]"}
            $true
        }
    }

    It 'reads <Label> written with another case as <Reading>' -ForEach @(
        @{Label='a successful prerequisite';Reading='a failure';Edit={param($n)$n['plan'].result='Success'};Expected='CiPlanPrerequisiteRequired: plan'}
        @{Label='a draft';Reading='an unknown state, never a draft';Edit={param($n)$n.plan.outputs['draft']='True';$n.plan.outputs['run_products']='true';$n['products'].result='success'};Expected='CiPlanOutputMissing: draft'}
        @{Label='a cache renewal';Reading='no renewal';Edit={param($n)$n.plan.outputs['renew_image_caches']='True';$n.Remove('images')};Expected=''}
        @{Label='a draft that renews the caches';Reading='no draft and no renewal';Edit={param($n)$n.plan.outputs['draft']='True';$n.plan.outputs['renew_image_caches']='True'};Expected='CiPlanOutputMissing: draft'}
        @{Label='a successful image preparation';Reading='a failed one';Edit={param($n)$n.plan.outputs['renew_image_caches']='true';$n['images'].result='Success'};Expected="CiPlanImageCacheRenewalRequired`nCiPlanJobFailed: images"}
        @{Label='a successful extra job';Reading='a failed one';Edit={param($n)$n['extra']=[pscustomobject]@{result='Success'}};Expected='CiPlanJobFailed: extra'}
    ) {
        $flag=@{};$result=@{}
        foreach($name in $scoped.Keys){$flag[$name]='false';$result[$name]='skipped'}
        $needs=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result @{images='success'}
        & $Edit $needs
        $observed=& $observedIssues $needs
        ($observed -join "`n")|Should -BeExactly $Expected
    }

    It 'judges a failed job named <Name> with another case as an ordinary job' -ForEach @(
        @{Name='Plan'}
        @{Name='Source-Checks'}
    ) {
        $flag=@{};$result=@{}
        foreach($job in $scoped.Keys){$flag[$job]='false';$result[$job]='skipped'}
        $ordered=& $newNeeds @{plan='success';'source-checks'='success'} $flag $result
        # Job identifiers are case-sensitive, so the prerequisite and its look-alike can both be present.
        $needs=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach($entry in $ordered.GetEnumerator()){$needs[$entry.Key]=$entry.Value}
        $needs[$Name]=[pscustomobject]@{result='failure'}
        (& $observedIssues $needs)|Should -BeExactly @("CiPlanJobFailed: $Name")
    }

    It 'never crashes on malformed needs entries' -ForEach @(
        @{Name='a plan without outputs';Needs=[ordered]@{plan=[pscustomobject]@{result='success'}}}
        @{Name='a null plan';Needs=[ordered]@{plan=$null}}
        @{Name='scalar entries';Needs=[ordered]@{plan='success';products='success'}}
        @{Name='non-string outputs';Needs=[ordered]@{plan=[pscustomobject]@{result='success';outputs=@{run_products=$true;run_smokes=1}}}}
        @{Name='an empty object';Needs=[ordered]@{}}
    ) {
        $message=try{$null=Assert-QuietCiPlanResults -Needs $Needs;'<accepted>'}catch{$_.Exception.Message}
        $message|Should -Not -BeExactly '<accepted>'
        foreach($line in $message.Split("`n")){$line|Should -Match '\ACiPlan(PrerequisiteRequired|OutputMissing|JobMissing|ScopeResultMismatch|JobFailed): '}
        $message.Split("`n")|Should -Contain 'CiPlanOutputMissing: draft'
    }
}
