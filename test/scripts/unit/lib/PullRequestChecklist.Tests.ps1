#requires -Version 7.7
Set-StrictMode -Version Latest

Describe 'Expandable companion task list' {
    BeforeAll {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
        $null=Import-QuietTestLibrary -Name PullRequestChecklist
        $template=@'
<!-- quietly-ci:begin -->
- [ ] Repository scripts <!-- ci:script-mutation -->
- [ ] Sequential <!-- ci:mutation-serial -->
- [ ] ReadyToRun <!-- ci:readytorun -->
- [ ] Preview <!-- ci:preview -->
<!-- quietly-ci:end -->
'@
    }

    It 'closes an indented example with a longer, unindented fence' {
        $body="  ~~~markdown`n$template`n~~~~`n$template"
        $parsed=Read-QuietPullRequestChecklist $body
        $parsed.StartLine|Should -Be 8
        $parsed.EndLine|Should -Be 13
    }

    It 'requires exact case in delimiters, rows and explicit options' {
        $upper=$template.Replace('quietly-ci','QUIETLY-CI')
        (Read-QuietPullRequestChecklist $upper).StartLine|Should -Be -1
        {Read-QuietPullRequestChecklist ($template.Replace('ci:end','ci:END'))}|Should -Throw -ExpectedMessage 'PullRequestCiChecklistInvalidRow'
        {Read-QuietPullRequestChecklist ($template.Replace('ci:preview','ci:Preview'))}|Should -Throw -ExpectedMessage 'PullRequestCiChecklistInvalidRow'
        foreach($selection in @(@{Ids=@('MUTATION')},@{Ids=@('mutation','MUTATION')},@{Ids=@('Preview')})){
            {New-QuietPullRequestBody -Body '' -Template $template -CiOption $selection.Ids}|Should -Throw -ExpectedMessage 'PullRequestCiChecklistUnknownOption'
        }
        $rendered=New-QuietPullRequestBody -Body '' -Template "$upper`n$template" -CiOption 'preview'
        $rendered|Should -BeExactly ($upper+"`n"+$template.Replace('- [ ] Preview','- [x] Preview')+"`n")
    }

    It 'preserves every line around the original block and the expanded template' {
        $body="First`nSecond`n$template`nThird`nFourth"
        $expanded=Expand-QuietPullRequestTemplate -Template $body -Configuration @{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $expanded.StartsWith("First`nSecond`n<!-- quietly-ci:begin -->")|Should -BeTrue
        $expanded.EndsWith("<!-- quietly-ci:end -->`nThird`nFourth")|Should -BeTrue
        (New-QuietPullRequestBody -Body $body -Template $template -CiOption preview)|Should -BeExactly ($body.Replace('- [ ] Preview','- [x] Preview')+"`n")
    }

    It 'preserves a single line on each side of the original block' {
        $body="First`n$template`nLast"
        $expanded=Expand-QuietPullRequestTemplate -Template $body -Configuration @{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $expanded.StartsWith("First`n<!-- quietly-ci:begin -->")|Should -BeTrue
        $expanded.EndsWith("<!-- quietly-ci:end -->`nLast")|Should -BeTrue
        (New-QuietPullRequestBody -Body $body -Template $template -CiOption preview)|Should -BeExactly ($body.Replace('- [ ] Preview','- [x] Preview')+"`n")
    }

    It 'reserves the exact target names and renders each shared effect with its link' {
        $config=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};scripts=@{Name='scripts';Mutation=$false}}}
        $lines=(Expand-QuietPullRequestTemplate -Template $template -Configuration $config).Split("`n")
        $url='https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md'
        ($lines -cmatch 'ci:script-mutation-no-input-cache ')|Should -BeExactly "- [ ] **Scripts** — [Refresh mutation cache]($url#refresh-the-script-mutation-cache) <!-- ci:script-mutation-no-input-cache -->"
        ($lines -cmatch 'ci:readytorun ')|Should -BeExactly "- [ ] **Core** — [ReadyToRun comparison]($url#readytorun-performance) <!-- ci:readytorun -->"
        ($lines -cmatch 'ci:preview ')|Should -BeExactly "- [ ] **Core** — [PowerShell Preview]($url#powershell-preview) <!-- ci:preview -->"
        ($lines -cmatch '\*\*scripts\*\*')|Should -HaveCount 2
        ($lines -cmatch 'ci:run-profile-mutation-scripts ')|Should -BeNullOrEmpty
    }

    It 'uses the plural starting with two workers' {
        Mock Get-QuietPullRequestScriptTestWorkers -ModuleName PullRequestChecklist { 1,2 }
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration @{Companions=@{}}
        $expanded|Should -MatchExactly '\[Tests, 2 workers\]'
    }

    It 'renders a new companion with a digit in its name and leaves generated items unchecked' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Box2=@{Name='Box2';Mutation=$true};Extra=@{Name='Extra';Mutation=$false}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $parsed=Read-QuietPullRequestChecklist $expanded
        $parsed.Available|Should -Contain 'run-profile-mutation-box2'
        $parsed.Available|Should -Contain 'profiling-extra'
        $parsed.Available|Should -Contain 'performance-extra'
        $expanded|Should -Match '(?m)^- \[ \] \*\*Box2\*\* .*<!-- ci:run-profile-mutation-box2 -->$'
        $expanded|Should -Not -Match '(?m)^\|'
        $parsed.Available|Should -Not -Contain 'run-profile-mutation-extra'
        $parsed.Selected.Count|Should -Be 0
        $body=New-QuietPullRequestBody -Body 'Description' -Template $expanded -CiOption @('profiling-box2','run-profile-mutation-box2')
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('profiling-box2','run-profile-mutation-box2')
    }

    It 'requires every shared option and preserves its canonical position' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Box2=@{Name='Box2';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $parsed=Read-QuietPullRequestChecklist $expanded
        $parsed.Available|Should -BeExactly @('script-mutation','performance-box2','performance-core','profiling-box2','profiling-core','run-profile-mutation-box2','run-profile-mutation-core','script-mutation-no-input-cache','script-tests-workers-1','script-tests-workers-3','script-tests-workers-5','script-tests-workers-8','script-tests-workers-11','mutation-serial','readytorun','preview','engine-mutation','renew-images-caches')
        foreach($id in 'script-mutation','mutation-serial','readytorun','preview'){
            $incomplete=$template -creplace ("(?m)^- .* ci:$id -->\r?\n"),''
            {Read-QuietPullRequestChecklist $incomplete}|Should -Throw '*PullRequestCiChecklistIncomplete*'
        }
        $mixed=$template.Replace('<!-- quietly-ci:end -->',"- [ ] Legacy <!-- ci:mutation -->`n<!-- quietly-ci:end -->")
        {Read-QuietPullRequestChecklist $mixed}|Should -Throw '*PullRequestCiChecklistIncomplete*'
    }

    It 'renders the optional Linux cache renewal box and retains a checked selection' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $body=New-QuietPullRequestBody -Body 'Description' -Template $expanded -CiOption @('renew-images-caches')
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('renew-images-caches')
        (Read-QuietPullRequestChecklist $template).Available|Should -Not -Contain 'renew-images-caches'
    }

    It 'renders the optional engine mutation box once, on the Core row, and retains a checked selection' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Box2=@{Name='Box2';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $rows=@($expanded -split "`n"|Where-Object {$_ -cmatch 'ci:engine-mutation'})
        $rows|Should -BeExactly @('- [ ] **Core** — [Engine mutation testing](https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md#engine-mutation) <!-- ci:engine-mutation -->')
        $body=New-QuietPullRequestBody -Body 'Description' -Template $expanded -CiOption @('engine-mutation')
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('engine-mutation')
        (Read-QuietPullRequestChecklist $template).Available|Should -Not -Contain 'engine-mutation'
    }

    It 'renders one script test box per worker count, for Scripts alone, and retains the checked ones' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $rows=@($expanded -split "`n"|Where-Object {$_ -cmatch 'ci:script-tests-workers-'})
        $rows.Count|Should -Be 5
        $rows[0]|Should -BeExactly '- [ ] **Scripts** — [Tests, 1 worker](https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md#script-test-workers) <!-- ci:script-tests-workers-1 -->'
        $rows[1]|Should -Match '\*\*Scripts\*\* — \[Tests, 3 workers\]'
        $body=New-QuietPullRequestBody -Body 'Description' -Template $expanded -CiOption @('script-tests-workers-11','script-tests-workers-1')
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('script-tests-workers-1','script-tests-workers-11')
        (Read-QuietPullRequestChecklist $template).Available|Should -Not -Contain 'script-tests-workers-1' -Because 'older descriptions omit the rows'
        {Read-QuietPullRequestChecklist $body.Replace('workers-11 ','workers-2 ')}|Should -Throw '*PullRequestCiChecklistUnknownOption*'
    }

    It 'accepts both old descriptions and the optional cache checkbox in canonical order' {
        (Read-QuietPullRequestChecklist $template).Selected.Count|Should -Be 0
        $extended=$template.Replace('<!-- quietly-ci:end -->',"- [ ] Refresh <!-- ci:script-mutation-no-input-cache -->`n<!-- quietly-ci:end -->")
        $selected=New-QuietPullRequestBody -Body $template -Template $extended -CiOption @('script-mutation-no-input-cache','script-mutation','preview')
        $parsed=Read-QuietPullRequestChecklist $selected
        $parsed.Available|Should -BeExactly @('script-mutation','script-mutation-no-input-cache','mutation-serial','readytorun','preview')
        $parsed.Selected|Should -BeExactly @('script-mutation','script-mutation-no-input-cache','preview')
        (Read-QuietPullRequestChecklist (New-QuietPullRequestBody -Body $selected -Template $extended)).Selected|Should -BeExactly $parsed.Selected
    }

    It 'migrates a legacy selection to script mutation alone, retaining the other selected options' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $legacy=$template -creplace '(?m)^- .* ci:mutation-serial -->\r?\n',''
        $legacy=$legacy.Replace('- [ ] Repository scripts <!-- ci:script-mutation -->','- [x] Legacy <!-- ci:mutation -->').Replace('- [ ] Preview','- [x] Preview')
        $body=New-QuietPullRequestBody -Body $legacy -Template $expanded
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('script-mutation','preview') -Because 'Core declares a mutation campaign here, but the legacy option never selects it'
        {Expand-QuietPullRequestTemplate -Template $legacy -Configuration $catalogue}|Should -Throw '*PullRequestCiChecklistTemplateInvalid*'
    }

    It 'replaces obsolete options with linked effects for the current catalogue' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Box2=@{Name='Box2';Mutation=$true}}}
        $obsolete=$template.Replace('<!-- quietly-ci:end -->',"- [ ] Old <!-- ci:profiling-old -->`n- [ ] Old mutation <!-- ci:run-profile-mutation-old -->`n<!-- quietly-ci:end -->")
        $expanded=Expand-QuietPullRequestTemplate -Template $obsolete -Configuration $catalogue
        $expanded|Should -Match '(?m)^- \[ \] \*\*Box2\*\* — \[Mutation testing\]\(https://[^)]+#companion-mutation\) <!-- ci:run-profile-mutation-box2 -->$'
        $expanded|Should -Match '(?m)^- \[ \] \*\*Box2\*\* — \[Profiling\]\(https://[^)]+#companion-profiling\) <!-- ci:profiling-box2 -->$'
        $expanded|Should -Match '(?m)^- \[ \] \*\*Box2\*\* — \[Performance\]\(https://[^)]+#companion-performance\) <!-- ci:performance-box2 -->$'
        $expanded|Should -Not -Match 'ci:.*-old'
    }

    It 'renders every option as a native task and preserves normalized choices' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Git=@{Name='Git';Mutation=$true};Vagrant=@{Name='Vagrant';Mutation=$true}}}
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $body=New-QuietPullRequestBody -Body 'My change' -Template $expanded -Footer 'Footer' -CiOption @('performance-git','profiling-vagrant','script-mutation','mutation-serial')
        $body|Should -Match '(?s)My change.*quietly-ci:begin.*quietly-ci:end.*Footer'
        $body|Should -Not -Match '(?m)^\|'
        $body|Should -Match '(?m)^- \[x\] \*\*Git\*\* .+ <!-- ci:performance-git -->$'
        $body|Should -Match '(?m)^- \[ \] \*\*Core\*\* .+ <!-- ci:performance-core -->$'
        ([regex]::Matches($body,'(?m)^- \[[ x]\] .+ <!-- ci:[a-z0-9-]+ -->$')).Count|Should -Be 21
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly @('script-mutation','performance-git','profiling-vagrant','mutation-serial')
        (Read-QuietPullRequestChecklist ($body.Replace('[x]','[X]').Replace("`n","`r`n"))).Selected|Should -BeExactly @('script-mutation','performance-git','profiling-vagrant','mutation-serial')
        $cleared=New-QuietPullRequestBody -Body $body -Template $expanded -CiOption @()
        (Read-QuietPullRequestChecklist $cleared).Selected.Count|Should -Be 0
        (Expand-QuietPullRequestTemplate -Template $expanded -Configuration $catalogue)|Should -BeExactly $expanded
    }

    It 'preserves both sides of the generated checklist and permits trailing whitespace' {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true};Box2=@{Name='Box2';Mutation=$true}}}
        $wrapped="## Additional CI validation`n`n$template`n`nExisting notes"
        $expanded=Expand-QuietPullRequestTemplate -Template $wrapped -Configuration $catalogue
        $expanded|Should -Match '(?s)^## Additional CI validation\r?\n\r?\n<!-- quietly-ci:begin -->.*<!-- quietly-ci:end -->\r?\n\r?\nExisting notes$'
        $expanded|Should -Match '(?m)^- \[ \] .+ <!-- ci:performance-box2 -->$'
        $spaced=$expanded -creplace '(?m)^(.*<!-- ci:performance-box2 -->)$', '$1  '
        (Read-QuietPullRequestChecklist $spaced).Available|Should -Contain 'performance-box2'
    }

    It 'pins only the managed guide links and sends script mutation to its own section, at a revision of <Digits> digits' -ForEach @(@{Digits=40},@{Digits=64}) {
        $catalogue=@{Companions=[ordered]@{Core=@{Name='Core';Mutation=$true}}}
        $canonical='https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md'
        $guide='https://github.com/example/quiet/blob/'+('a'*$Digits)+'/docs/README-pull-request-ci.md'
        $expanded=Expand-QuietPullRequestTemplate -Template $template -Configuration $catalogue
        $text="See [current guide]($canonical#companion-mutation).`r`nChoose a check.`rReview the results."
        $body=New-QuietPullRequestBody -Body $text -Template $expanded -CiOption script-mutation -GuideUrl $guide

        $expectedText="See [current guide]($canonical#companion-mutation).`nChoose a check.`nReview the results."
        $body.StartsWith($expectedText,[StringComparison]::Ordinal)|Should -BeTrue
        [regex]::Matches($body,[regex]::Escape($canonical)).Count|Should -Be 1
        $body|Should -Match ([regex]::Escape("[Mutation testing]($guide#repository-script-mutation) <!-- ci:script-mutation -->"))
        $body|Should -Match ([regex]::Escape("[Mutation testing]($guide#companion-mutation) <!-- ci:run-profile-mutation-core -->"))
        $body|Should -Match ([regex]::Escape("[Details]($guide#sequential-mutation-workers) <!-- ci:mutation-serial -->"))
        (Read-QuietPullRequestChecklist $body).Selected|Should -BeExactly 'script-mutation'
        $preview=New-QuietPullRequestBody -Body $text -Template $expanded
        $preview|Should -Match ([regex]::Escape("[Mutation testing]($canonical#repository-script-mutation) <!-- ci:script-mutation -->"))
    }
}
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name PullRequestChecklist
    $null=Import-QuietTestLibrary -Name PullRequestCi
    $null=Import-QuietTestLibrary -Name CiImpact
    $root=Get-QuietTestWorkspaceRoot
    $template=@'
## Additional CI validation

<!-- quietly-ci:begin -->
- [ ] Run extended mutation testing <!-- ci:mutation -->
- [ ] Compare IL and ReadyToRun cold-start performance <!-- ci:readytorun -->
- [ ] Add PowerShell Preview hosts to the Core matrix <!-- ci:preview -->
<!-- quietly-ci:end -->
'@
}

Describe 'Pull request CI checklist' {
    It 'writes the description, checked options and footer in order with Unicode intact' {
        $body=New-QuietPullRequestBody -Body 'Résumé : café' -Template $template -Footer 'Pièce jointe' -CiOption preview,mutation
        $body | Should -Match '(?s)Résumé : café.*quietly-ci:begin.*quietly-ci:end.*Pièce jointe'
        ((Read-QuietPullRequestChecklist $body).Selected -join ',') | Should -BeExactly 'mutation,preview'
    }

    It 'preserves an existing selection with CRLF and uppercase X and replaces it when explicitly supplied' {
        $body=New-QuietPullRequestBody -Body 'Description' -Template $template -CiOption readytorun
        $changed=$body.Replace('[x]','[X]').Replace("`n","`r`n")
        ((Read-QuietPullRequestChecklist (New-QuietPullRequestBody -Body $changed -Template $template)).Selected -join ',') | Should -BeExactly 'readytorun'
        $updated=New-QuietPullRequestBody -Body $changed -Template $template -CiOption @()
        ([regex]::Matches($updated,'quietly-ci:begin')).Count | Should -Be 1
        (Read-QuietPullRequestChecklist $updated).Selected.Count | Should -Be 0
    }

    It 'ignores a fenced checklist and ordinary tasks outside the managed block' {
        $body="~~~markdown`n$template`n~~~`n- [x] ordinary task"
        $result=Read-QuietPullRequestChecklist $body
        $result.StartLine | Should -Be -1
        $result.Selected.Count | Should -Be 0
        $real=New-QuietPullRequestBody -Body '' -Template $template -CiOption mutation
        $mixed=Read-QuietPullRequestChecklist ("~~~~markdown`n~~~`nxxx~~~~`n$template`n  ~~~~~ `n"+$real)
        $mixed.Selected | Should -BeExactly 'mutation'
        $mixed.StartLine | Should -BeGreaterThan 5
    }

    It 'requires a fence closer to end the line and recognizes the managed block by its exact line range' {
        $text="~~~markdown`n~~~~ extra text`n$template`n~~~`n"
        $example=Read-QuietPullRequestChecklist $text
        $example.StartLine | Should -Be -1
        $block=$template.Substring($template.IndexOf('<!-- quietly-ci:begin -->')).TrimEnd()
        $result=Read-QuietPullRequestChecklist ($block.Replace(" -->`n- [", " -->`n`n- ["))
        $result.StartLine | Should -Be 0
        $result.EndLine | Should -Be 7
    }

    It 'rejects duplicate checklists, repeated options and unknown options' {
        {Read-QuietPullRequestChecklist "$template`n$template"} | Should -Throw '*PullRequestCiChecklistDuplicate*'
        {Read-QuietPullRequestChecklist ($template.Replace('ci:preview','ci:mutation'))} | Should -Throw '*PullRequestCiChecklistDuplicateOption*'
        {Read-QuietPullRequestChecklist ($template.Replace('ci:preview','ci:new-option'))} | Should -Throw '*PullRequestCiChecklistUnknownOption*'
    }

    It 'rejects missing rows and delimiters and rejects ordinary text inside the block' {
        {Read-QuietPullRequestChecklist ($template -creplace '(?m)^- .* ci:preview -->\r?\n?','')} | Should -Throw '*PullRequestCiChecklistIncomplete*'
        {Read-QuietPullRequestChecklist ($template.Replace('<!-- quietly-ci:end -->',''))} | Should -Throw '*PullRequestCiChecklistIncomplete*'
        {Read-QuietPullRequestChecklist ($template.Replace('<!-- quietly-ci:begin -->',''))} | Should -Throw '*PullRequestCiChecklistIncomplete*'
        {Read-QuietPullRequestChecklist ($template+"`n<!-- quietly-ci:end -->`n")} | Should -Throw '*PullRequestCiChecklistIncomplete*'
        {Read-QuietPullRequestChecklist ($template.Replace('- [ ]','- [o]'))} | Should -Throw '*PullRequestCiChecklistInvalidRow*'
        {Read-QuietPullRequestChecklist ($template.Replace('<!-- quietly-ci:begin -->',"<!-- quietly-ci:begin -->`n~~~markdown"))} |
            Should -Throw '*PullRequestCiChecklistInvalidRow*'
    }

    It 'retains the original text above and below a checklist when replacing its selection' {
        $block=$template.Substring($template.IndexOf('<!-- quietly-ci:begin -->')).TrimEnd()
        $body="Résumé du changement`n`n$block`n`nPièces existantes"
        $expected=$body.Replace('- [ ] Add PowerShell Preview','- [x] Add PowerShell Preview')+"`n`nFooter`n"
        New-QuietPullRequestBody -Body $body -Template $template -Footer 'Footer' -CiOption preview | Should -BeExactly $expected
    }

    It 'validates footer and template inputs and refuses an unclosed Markdown fence' {
        {New-QuietPullRequestBody -Body '' -Template 'No checklist'} | Should -Throw '*PullRequestCiChecklistTemplateInvalid*'
        {New-QuietPullRequestBody -Body '' -Template ($template.Replace('[ ]','[x]'))} | Should -Throw '*PullRequestCiChecklistTemplateInvalid*'
        $onlyBlock=$template.Substring($template.IndexOf('<!-- quietly-ci:begin -->')).TrimEnd()
        {New-QuietPullRequestBody -Body '' -Template $template -Footer $onlyBlock} | Should -Throw '*PullRequestCiChecklistFooterDuplicate*'
        {New-QuietPullRequestBody -Body '' -Template $template -CiOption invalid} | Should -Throw '*PullRequestCiChecklistUnknownOption*'
        {New-QuietPullRequestBody -Body '~~~markdown' -Template $template} | Should -Throw '*PullRequestCiChecklistNotVisible*'
        (New-QuietPullRequestBody -Body $onlyBlock -Template $onlyBlock) | Should -BeExactly ($onlyBlock+"`n")
        (New-QuietPullRequestBody -Body ($onlyBlock+"`nnotes") -Template $onlyBlock) | Should -BeExactly ($onlyBlock+"`nnotes`n")
    }

    It 'invalidates prior evidence when only a checkbox changes on the same SHA' {
        $snapshot=@{number=7;head=@{sha='a'*40};base=@{sha='b'*40};merge_commit_sha='c'*40;body=$template}
        $evidence=@{Number=7;Head='a'*40;Base='b'*40;Revision='c'*40;Options=@()}
        (Test-QuietPullRequestCiSelection $snapshot $evidence) | Should -BeTrue
        $snapshot.body=New-QuietPullRequestBody -Body 'Description' -Template $template -CiOption preview
        (Test-QuietPullRequestCiSelection $snapshot $evidence) | Should -BeFalse
        $evidence.Options=@('PREVIEW')
        (Test-QuietPullRequestCiSelection $snapshot $evidence) | Should -BeFalse
        $evidence.Options=@('preview')
        (Test-QuietPullRequestCiSelection $snapshot $evidence) | Should -BeTrue
    }

    It 'rejects any individually changed receipt identity field' {
        $snapshot=@{number=7;head=@{sha='a'*40};base=@{sha='b'*40};merge_commit_sha='c'*40;body=$template}
        $original=@{Number=7;Head='a'*40;Base='b'*40;Revision='c'*40;Options=@()}
        foreach($field in 'Number','Head','Base','Revision'){
            $evidence=$original.Clone()
            $evidence[$field]=if($field -ceq 'Number'){8}else{$original[$field].ToUpperInvariant()}
            (Test-QuietPullRequestCiSelection $snapshot $evidence) | Should -BeFalse -Because $field
        }
    }

    It 'matches evidence with draft <Evidence> to a pull request with draft <Snapshot>: <Expected>' -ForEach @(
        @{Evidence=$true;Snapshot=$true;Expected=$true}
        @{Evidence=$true;Snapshot=$false;Expected=$false}
        @{Evidence=$false;Snapshot=$true;Expected=$false}
        @{Evidence=$false;Snapshot=$false;Expected=$true}
        @{Evidence='<absent>';Snapshot=$false;Expected=$true}
        @{Evidence='<absent>';Snapshot=$true;Expected=$false}
        @{Evidence=$true;Snapshot='<absent>';Expected=$false}
        @{Evidence=$false;Snapshot='<absent>';Expected=$true}
    ) {
        $current=@{number=7;head=@{sha='a'*40};base=@{sha='b'*40};merge_commit_sha='c'*40;body=$template}
        $proof=@{Number=7;Head='a'*40;Base='b'*40;Revision='c'*40;Options=@()}
        if($Snapshot -isnot [string]){$current['draft']=$Snapshot}
        if($Evidence -isnot [string]){$proof['Draft']=$Evidence}
        (Test-QuietPullRequestCiSelection $current $proof) | Should -Be $Expected -Because 'a draft run starts no campaign, so it never stands for a full run'
    }

    It 'adds Preview, ReadyToRun and full Tooling without replacing the mandatory suite' {
        $plan=Get-QuietCiDispatchImpact -WorkspaceRoot $root -Suite Git
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $root -Options mutation,readytorun,preview
        $plan.FullSuites | Should -Contain 'Git'
        $plan.FullSuites | Should -Contain 'Core'
        $plan.RunTooling | Should -BeTrue
        $plan.RunReadyToRun | Should -BeTrue
        $plan.RunPreview | Should -BeTrue
        $plan.Reasons.Reason | Should -Contain 'RequestedByPullRequestChecklist'
    }
}

Describe 'Freshness of the PR CI receipt' {
    BeforeEach {
        $script:head='a'*40
        $script:base='b'*40
        $script:merge='c'*40
        $script:apiBody=$template
        $script:receiptOptions=@()
        $script:attempt=2
        $script:receiptAttempt=2
        $script:conclusion='success'
        $script:apiState='open'
        $script:draft=$false
        $script:runId=123
        $script:runStatus='completed'
        $script:runHead=$script:head
        $script:runBranch='chore/work'
        $script:runEvent='pull_request'
        $script:runPulls=@(7)
        $script:newerRuns=@()
        $script:apiOverride=@{}
        $script:editDuringDownload=$false
        $script:captureDirectory=$null
        $script:oversizedReceipt=$false
        $script:receiptAtLimit=$false
        $script:receiptOverride=@{}
        Mock Invoke-QuietPullRequestTool -ModuleName PullRequestCi {
            if($FilePath -cne 'gh'){throw 'Unexpected executable'}
            if($ArgumentList[1] -ceq 'download'){
                $headArguments=$ArgumentList[0..7] -join '|'
                if($headArguments -cne "run|download|$script:runId|--repo|example/Quietly|--name|serard-lab-quietly-ci-plan-results-attempt-$script:attempt|--dir"){throw 'Unexpected download arguments'}
                $script:captureDirectory=$ArgumentList[-1]
                $receipt=@{
                    Result=@{Ready=$true};RunId='123';RunAttempt=$script:receiptAttempt;Revision=$script:merge
                    PullRequest=@{Number=7;Head=$script:head;Base=$script:base;Revision=$script:merge;Options=$script:receiptOptions}
                }
                foreach($key in $script:receiptOverride.Keys){$receipt[$key]=$script:receiptOverride[$key]}
                $json=if($script:oversizedReceipt){' '* (1MB+1)}else{ConvertTo-Json $receipt -Depth 6}
                if($script:receiptAtLimit){$json=$json.PadRight(1MB)}
                [IO.File]::WriteAllText([IO.Path]::Combine($ArgumentList[-1],'receipt.json'),$json)
                if($script:editDuringDownload){$script:apiBody=$script:apiBody.Replace('[ ]','[x]')}
            }elseif($ArgumentList[1] -ceq '--method'){
                if(($ArgumentList[0..10] -join '|') -cne "api|--method|GET|repos/example/Quietly/actions/workflows/companions-ci.yml/runs|-f|event=pull_request|-f|head_sha=$script:head|-f|per_page=30|--jq" -or !$ArgumentList[11]){
                    throw 'Unexpected workflow lookup arguments'
                }
                ConvertTo-Json -InputObject @(@($script:newerRuns)+@(@{id=$script:runId;head_sha=$script:runHead;head_branch=$script:runBranch;event=$script:runEvent;status=$script:runStatus;conclusion=$script:conclusion;run_attempt=$script:attempt;pulls=$script:runPulls}))
            }else{
                if(($ArgumentList[0..2] -join '|') -cne 'api|repos/example/Quietly/pulls/7|--jq' -or !$ArgumentList[3]){throw 'Unexpected pull request lookup arguments'}
                $data=@{number=7;state=$script:apiState;draft=$script:draft;body=$script:apiBody;merge_commit_sha=$script:merge;head=@{sha=$script:head;ref='chore/work'};base=@{sha=$script:base;ref='develop'}}
                foreach($key in $script:apiOverride.Keys){
                    if($null -eq $script:apiOverride[$key]){$data.Remove($key)}
                    else{$data[$key]=$script:apiOverride[$key]}
                }
                ConvertTo-Json -Depth 5 $data
            }
        }
    }

    It 'returns the exact open PR snapshot and distinguishes a missing merge revision or a closed PR' {
        $snapshot=Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 7
        $snapshot.body | Should -BeExactly $template
        $snapshot.head.ref | Should -BeExactly 'chore/work'
        $snapshot.merge_commit_sha | Should -BeExactly $script:merge
        $script:apiState='closed'
        {Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 7} | Should -Throw '*PullRequestCiSnapshotUnavailable*'
        $script:apiState='open'
        $script:merge=''
        {Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 7} | Should -Throw '*PullRequestCiSnapshotUnavailable*'
    }

    It 'refuses <Case> before any GitHub request' -ForEach @(
        @{Case='a repository without an owner';Repository='Quietly';Number=7}
        @{Case='a repository with a third segment';Repository='example/Quietly/pulls';Number=7}
        @{Case='a repository with a space';Repository='example/Qui etly';Number=7}
        @{Case='a repository with a trailing newline';Repository="example/Quietly`n";Number=7}
        @{Case='the number zero';Repository='example/Quietly';Number=0}
    ) {
        {Read-QuietPullRequestCiSnapshot $root $Repository $Number} | Should -Throw -ErrorId 'ParameterArgumentValidationError,Read-QuietPullRequestCiSnapshot'
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 0
    }

    It 'reads the first pull request of a repository' {
        $adapter={param($arguments) ConvertTo-Json -Depth 5 @{number=1;state='open';draft=$false;body='';merge_commit_sha='c'*40;head=@{sha='a'*40;ref='chore/work'};base=@{sha='b'*40;ref='develop'}}}
        (Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 1 -GitHubCommand $adapter).number | Should -Be 1
    }

    It 'accepts the object names of a SHA-256 repository' {
        $script:head='a'*64;$script:base='b'*64;$script:merge='c'*64
        $snapshot=Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 7
        $snapshot.head.sha | Should -BeExactly ($script:head)
        $snapshot.base.sha | Should -BeExactly ($script:base)
        $snapshot.merge_commit_sha | Should -BeExactly ($script:merge)
    }

    It 'rejects snapshot field <Key> when it cannot identify the checked revision' -ForEach @(
        @{Key='body';Value=$null},@{Key='number';Value=8},@{Key='head';Value=@{sha='bad'}},@{Key='base';Value=@{sha='bad'}}
        @{Key='state';Value='OPEN'}
        @{Key='head';Value=@{sha='A'*40}}
        @{Key='base';Value=@{sha='B'*40}}
        @{Key='merge_commit_sha';Value='C'*40}
    ) {
        $script:apiOverride[$Key]=$Value
        {Read-QuietPullRequestCiSnapshot $root 'example/Quietly' 7} | Should -Throw '*PullRequestCiSnapshotUnavailable*'
    }

    It 'accepts the first attempt of run one' {
        $script:attempt=1
        $script:receiptAttempt=1
        $script:runId=1
        $script:receiptOverride.RunId='1'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
    }

    It 'rejects a case change in the <Field> supplied by a workflow adapter' -ForEach @(
        @{Field='run ID';Id='1e3';ReceiptId='1E3';Attempt=2;ReceiptAttempt=2}
        @{Field='attempt';Id=123;ReceiptId='123';Attempt='2e0';ReceiptAttempt='2E0'}
    ) {
        $script:runId=$Id
        $script:receiptOverride.RunId=$ReceiptId
        $script:attempt=$Attempt
        $script:receiptAttempt=$ReceiptAttempt
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptStale*'
    }

    It 'uses the latest eligible run even when an older run failed' {
        $script:newerRuns=@(@{id=122;head_sha=$script:head;head_branch='chore/work';event='pull_request';status='completed';conclusion='failure';run_attempt=1;pulls=@(7)})
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
    }

    It 'ignores only the exact skipped conclusion' {
        $script:newerRuns=@(@{id=456;head_sha=$script:head;head_branch='chore/work';event='pull_request';status='completed';conclusion='SKIPPED';run_attempt=1;pulls=@(7)})
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
    }

    It 'accepts exact evidence and rereads the PR' {
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
        Test-Path -LiteralPath $script:captureDirectory | Should -BeFalse
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 2 -ParameterFilter {$ArgumentList[1] -like 'repos/*/pulls/7'}
    }

    It 'uses the injected GitHub adapter for the snapshot, run lookup, artifact and final reread' {
        $snapshotJson=ConvertTo-Json -Compress -Depth 5 @{
            number=7;state='open';draft=$false;body=$template;merge_commit_sha=$script:merge
            head=@{sha=$script:head;ref='chore/work'};base=@{sha=$script:base;ref='develop'}
        }
        $runJson=ConvertTo-Json -Compress -InputObject @(
            @{id=123;head_sha=$script:head;head_branch='chore/work';event='pull_request';status='completed';conclusion='success';run_attempt=2;pulls=@(7)}
        )
        $receiptJson=ConvertTo-Json -Compress -Depth 5 @{
            Result=@{Ready=$true};RunId='123';RunAttempt=2;Revision=$script:merge
            PullRequest=@{Number=7;Head=$script:head;Base=$script:base;Revision=$script:merge;Options=@()}
        }
        $calls=[Collections.Generic.List[string]]::new()
        $adapter={
            param($arguments)
            $calls.Add($arguments[1])
            switch ($arguments[1]) {
                'repos/example/Quietly/pulls/7' {$snapshotJson}
                '--method' {$runJson}
                'download' {[IO.File]::WriteAllText([IO.Path]::Combine($arguments[-1],'receipt.json'),$receiptJson)}
                default {throw 'Unexpected adapter call'}
            }
        }.GetNewClosure()
        Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -GitHubCommand $adapter
        ($calls -join ',') | Should -BeExactly 'repos/example/Quietly/pulls/7,--method,download,repos/example/Quietly/pulls/7'
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 0
    }

    It 'accepts a valid receipt at the exact size limit' {
        $script:receiptAtLimit=$true
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
    }

    It 'rejects a receipt with invalid <Key> despite a successful workflow run' -ForEach @(
        @{Key='PullRequest';Value=$null},@{Key='Result';Value=@{Ready=$false}},@{Key='RunId';Value='456'}
        @{Key='Revision';Value='C'*40}
    ) {
        $script:receiptOverride[$Key]=$Value
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptStale*'
    }

    It 'rejects the receipt of a draft run once the pull request is ready, and accepts one that records a full run' {
        $script:receiptOverride['PullRequest']=@{Number=7;Head=$script:head;Base=$script:base;Revision=$script:merge;Options=$script:receiptOptions;Draft=$true}
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptStale*'
        $script:receiptOverride['PullRequest'].Draft=$false
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
    }

    It 'rejects a green run for a different checklist or a different attempt' {
        $script:apiBody=New-QuietPullRequestBody -Body '' -Template $template -CiOption preview
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptStale*'
        $script:receiptOptions=@('preview')
        $script:receiptAttempt=1
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptStale*'
    }

    It 'rejects a cancelled latest run without downloading an artifact' {
        $script:conclusion='cancelled'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 0 -ParameterFilter {$ArgumentList[1] -ceq 'download'}
    }

    It 'ignores the skipped run of a title-only edit, and still requires a run that qualified' {
        $script:newerRuns=@(@{id=456;head_sha=$script:head;head_branch='chore/work';event='pull_request';status='completed';conclusion='skipped';run_attempt=1;pulls=@(7)})
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Not -Throw
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 1 -ParameterFilter {$ArgumentList[1] -ceq 'download'}
        $script:conclusion='skipped'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
        Should -Invoke Invoke-QuietPullRequestTool -ModuleName PullRequestCi -Exactly -Times 1 -ParameterFilter {$ArgumentList[1] -ceq 'download'}
    }

    It 'rejects <Field> on a superficially similar successful run' -ForEach @(
        @{Field='runId';Value=0},@{Field='runHead';Value=('d'*40)},@{Field='runBranch';Value='chore/other'},
        @{Field='runEvent';Value='workflow_dispatch'},@{Field='runStatus';Value='in_progress'},@{Field='attempt';Value=0}
        @{Field='runHead';Value=('A'*40)}
        @{Field='runBranch';Value='Chore/work'}
        @{Field='runEvent';Value='PULL_REQUEST'}
        @{Field='runStatus';Value='COMPLETED'}
        @{Field='conclusion';Value='SUCCESS'}
    ) {
        Set-Variable -Name $Field -Scope Script -Value $Value
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
    }

    It 'associates an empty PR list only with an exact check link' {
        $script:runPulls=@()
        $link=@([pscustomobject]@{detailsUrl='https://github.com/example/Quietly/actions/runs/123/job/1'})
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -CheckRollup $link} | Should -Not -Throw
        $link[0].detailsUrl='https://github.com/example/quietly/actions/runs/123/job/1'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -CheckRollup $link} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
        $link[0].detailsUrl='https://github.com/example/Quietly/actions/runs/1234/job/1'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -CheckRollup $link} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
        $link[0].detailsUrl='https://example.invalid/?redirect=https://github.com/example/Quietly/actions/runs/123/job/1'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -CheckRollup $link} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
        $link[0].detailsUrl='https://github.com/example/Quietly/actions/runs/123/job/1'
        $script:runPulls=@(8)
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head -CheckRollup $link} | Should -Throw '*PullRequestCiLatestRunNotSuccessful*'
    }

    It 'checks the requested SHA and rejects draft, mid-download change and oversized evidence' {
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 ('x'*40)} | Should -Throw '*PullRequestCiCheckpointChanged*'
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 ('A'*40)} | Should -Throw '*PullRequestCiCheckpointChanged*'
        $script:draft=$true
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiCheckpointChanged*'
        $script:draft=$false
        $script:editDuringDownload=$true
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiCheckpointChanged*'
        $script:editDuringDownload=$false
        $script:oversizedReceipt=$true
        {Assert-QuietPullRequestCiEvidence $root 'example/Quietly' 7 $script:head} | Should -Throw '*PullRequestCiReceiptInvalid*'
    }
}
