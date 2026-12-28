#requires -Version 7.7
Set-StrictMode -Version Latest



function Read-QuietPullRequestChecklist {
    <#
    .SYNOPSIS
    Reads the single delimited CI checklist and returns its selected identifiers and source range.
    .PARAMETER Body
    Raw pull request Markdown.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Body)

    $lines = $Body -split '\r\n|\n|\r'
    $options = [ordered]@{'script-mutation'=$false; 'mutation-serial'=$false; readytorun=$false; preview=$false}
    $legacy = [string[]]@('mutation','readytorun','preview')
    $standard = [string[]]@($options.Keys)
    $options['mutation']=$false
    $companions = [Collections.Generic.List[string]]::new()
    # Older PR descriptions can omit these optional rows.
    $options['script-mutation-no-input-cache']=$false
    $options['renew-images-caches']=$false
    $options['engine-mutation']=$false
    $workerOptions=[string[]]@(Get-QuietPullRequestScriptTestWorkers|ForEach-Object {'script-tests-workers-'+$_})
    foreach($id in $workerOptions){$options[$id]=$false}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $start = $end = -1
    $fence = ''
    $index = -1
    foreach ($line in $lines) {
        $index++
        $inside = $start -ne -1 -and $end -eq -1
        if ($fence) {
            # The final delimiter can repeat, so a longer closing fence also ends the example.
            # PSMutant-Equivalent: -cmatch -> -match: both the captured delimiter and the rest of the pattern match only punctuation and whitespace.
            if ($line -cmatch ('^ {0,3}' + [regex]::Escape($fence) + '+\s*$')) {$fence = ''}
        # PSMutant-Equivalent: -cmatch -> -match: the opening delimiter contains only backticks or tildes after optional spaces.
        } elseif (!$inside -and $line -cmatch '^ {0,3}(`{3,}|~{3,})') {
            $fence = $Matches[1]
        } elseif ($line -ceq '<!-- quietly-ci:begin -->') {
            if ($start -ne -1) {throw 'PullRequestCiChecklistDuplicate'}
            $start = $index
        } elseif ($line -ceq '<!-- quietly-ci:end -->') {
            if (!$inside) { throw 'PullRequestCiChecklistIncomplete' }
            if (!$seen.SetEquals($legacy) -and (!$seen.IsSupersetOf($standard) -or $seen.Contains('mutation'))) {
                throw 'PullRequestCiChecklistIncomplete'
            }
            $end = $index
        } elseif ($inside -and ![string]::IsNullOrWhiteSpace($line)) {
            if ($line -cnotmatch '^\s*- \[([ xX])\] .+ <!-- ci:([a-z0-9-]+) -->\s*$') {throw 'PullRequestCiChecklistInvalidRow'}
            $id = $Matches[2]
            # PSMutant-Equivalent: -cne -> -ne: a space has no case and neither checkbox mark can compare equal to it.
            $checked=$Matches[1] -cne ' '
            # PSMutant-Equivalent: -cmatch -> -match: the row grammar has already limited the identifier to lowercase ASCII, digits and hyphens.
            if($id -cmatch '\A(?:run-profile-mutation|profiling|performance)-[a-z][a-z0-9]*\z'){
                $companions.Add($id)
            # PSMutant-Equivalent: -cnotin -> -notin: the validated row identifier and all built-in option keys are lowercase.
            }elseif($id -cnotin $options.Keys){
                throw 'PullRequestCiChecklistUnknownOption'
            }
            if (!$seen.Add($id)) {throw 'PullRequestCiChecklistDuplicateOption'}
            $options[$id] = $checked
        }
    }
    if ($start -ne -1 -and $end -eq -1) {throw 'PullRequestCiChecklistIncomplete'}
    $companionOptions=$companions.ToArray()
    [Array]::Sort($companionOptions,[StringComparer]::Ordinal)
    $canonical=@('mutation','script-mutation')+$companionOptions+@('script-mutation-no-input-cache')+$workerOptions+@('mutation-serial','readytorun','preview','engine-mutation','renew-images-caches')
    [pscustomobject]@{
        StartLine = $start
        EndLine = $end
        Available = [string[]]@($canonical | Where-Object {$seen.Contains($_)})
        Selected = [string[]]@($canonical | Where-Object {$options[$_]})
    }
}

function Get-QuietPullRequestScriptTestWorkers {
    <#
    .SYNOPSIS
    Lists the worker counts a pull request can request for the script tests, one checkbox each.
    #>
    [int[]]@(1,3,5,8,11)
}

function New-QuietPullRequestBody {
    <#
    .SYNOPSIS
    Composes a pull request body, standard checklist and optional Markdown footer.
    .PARAMETER Body
    Original pull request description.
    .PARAMETER Template
    Versioned Markdown template with the standard CI checklist.
    .PARAMETER Footer
    Optional Markdown appended below the checklist.
    .PARAMETER CiOption
    Explicit selection overriding the incoming checklist; an empty array deselects every option.
    .PARAMETER GuideUrl
    Published GitHub URL of the CI guide at the pull request revision.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Body,
        [Parameter(Mandatory)][string]$Template,
        [AllowEmptyString()][string]$Footer,
        [AllowEmptyCollection()][string[]]$CiOption,
        [ValidatePattern('\Ahttps://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/blob/(?:[a-f0-9]{40}|[a-f0-9]{64})/docs/README-pull-request-ci\.md\z')]
        [string]$GuideUrl
    )

    $source = Read-QuietPullRequestChecklist $Body
    $standard = Read-QuietPullRequestChecklist $Template
    if ($standard.StartLine -lt 0 -or $standard.Selected.Count) {throw 'PullRequestCiChecklistTemplateInvalid'}
    if ((Read-QuietPullRequestChecklist $Footer).StartLine -ge 0) {throw 'PullRequestCiChecklistFooterDuplicate'}
    $selection = if ($PSBoundParameters.ContainsKey('CiOption')) {$CiOption} else {$source.Selected}
    # PSMutant-Equivalent: -cin -> -in: another casing of mutation stays in the selection either way, and the unknown-option check below refuses it.
    if ('mutation' -cin $selection) {
        # PSMutant-Equivalent: -cin -> -in: Available is a subset of the parser's canonical lowercase option list.
        if ('script-mutation' -cin $standard.Available) {
            $selection = @($selection | Where-Object {$_ -cne 'mutation'}) + @('script-mutation')
        }
    }
    foreach ($id in $selection) {
        if ($id -cnotin $standard.Available) {throw 'PullRequestCiChecklistUnknownOption'}
    }
    $checklist = ($Template -split '\r\n|\n|\r')[$standard.StartLine..$standard.EndLine]
    if ($GuideUrl) {
        $checklist = $checklist.Replace('https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md', $GuideUrl)
    }
    foreach ($id in $selection) {
        # PSMutant-Equivalent: -creplace -> -replace: both the checked identifier and the anchored row suffix passed the lowercase checklist grammar.
        $checklist = $checklist -creplace ("^- \[ \](.*<!-- ci:" + [regex]::Escape($id) + " -->\s*)$"), '- [x]$1'
    }
    if ($source.StartLine -ge 0) {
        $lines = $Body -split '\r\n|\n|\r'
        $updated = @(
            if ($source.StartLine -gt 0) {$lines[0..($source.StartLine - 1)]}
            $checklist
            if ($source.EndLine + 1 -lt $lines.Count) {$lines[($source.EndLine + 1)..($lines.Count - 1)]}
        )
        $parts = @($updated -join "`n"; $Footer)
    } else {
        $parts = @($Body; ($Template -creplace '(?s)<!-- quietly-ci:begin -->.*?<!-- quietly-ci:end -->', ($checklist -join "`n")); $Footer)
    }
    $result = (($parts | Where-Object {![string]::IsNullOrWhiteSpace($_)} | ForEach-Object {$_.TrimEnd("`r", "`n")}) -join "`n`n") + "`n"
    # PSMutant-Equivalent: -creplace -> -replace: the pattern matches only carriage returns and line feeds, which have no case.
    $result = $result -creplace '\r\n?', "`n"
    if ((Read-QuietPullRequestChecklist $result).StartLine -lt 0) {throw 'PullRequestCiChecklistNotVisible'}
    $result
}

function Expand-QuietPullRequestTemplate {
    <#
    .SYNOPSIS
    Renders clickable GitHub task-list items for the supported effects of each target.
    .PARAMETER Template
    Markdown containing the standard checklist and shared options.
    .PARAMETER Configuration
    Validated companion catalogue.
    #>
    param([Parameter(Mandatory)][string]$Template,[Parameter(Mandatory)]$Configuration)
    $lines=$Template -split '\r\n|\n|\r'
    $body=Read-QuietPullRequestChecklist $Template
    # PSMutant-Equivalent: -cnotin -> -notin: Available only contains lowercase canonical option names from the parser.
    if('script-mutation' -cnotin $body.Available){throw 'PullRequestCiChecklistTemplateInvalid'}
    $helpUrl='https://github.com/serard-lab/Quietly/blob/develop/docs/README-pull-request-ci.md'
    $targets = @($Configuration.Companions.Values | ForEach-Object { $_.Name }) + @('Scripts')
    $effects = Get-QuietPullRequestEffectMap
    $expanded = @(
        if ($body.StartLine -gt 0) { $lines[0..($body.StartLine - 1)] }
        '<!-- quietly-ci:begin -->'
        ''
        foreach ($target in $targets) {
            foreach ($effect in $effects.Keys) {
                $definition = $effects[$effect]
                $option = Get-QuietPullRequestEffectOption $definition $target
                # PSMutant-Equivalent: -cne -> -ne: the effect map defines all display titles locally, with no case variants of Mutation testing.
                if ($option -and ($effect -cne 'Mutation testing' -or $target -ceq 'Scripts' -or $Configuration.Companions[$target].Mutation)) {
                    # PSMutant-Equivalent: -ceq -> -eq: all option formats are fixed lowercase strings with lowercase companion names.
                    $anchor = if ($option -ceq 'script-mutation') { 'repository-script-mutation' } else { $definition.Anchor }
                    "- [ ] **$target** — [$effect]($helpUrl#$anchor) <!-- ci:$option -->"
                }
            }
        }
        "- [ ] **Core** — [Engine mutation testing]($helpUrl#engine-mutation) <!-- ci:engine-mutation -->"
        "- [ ] [Renew images caches]($helpUrl#renew-images-caches) <!-- ci:renew-images-caches -->"
        "- [ ] Run mutation workers sequentially for all targets [Details]($helpUrl#sequential-mutation-workers) <!-- ci:mutation-serial -->"
        '<!-- quietly-ci:end -->'
        if ($body.EndLine + 1 -lt $lines.Count) { $lines[($body.EndLine + 1)..($lines.Count - 1)] }
    )
    $expanded -join [char]10
}

function Get-QuietPullRequestEffectMap {
    <#
    .SYNOPSIS
    Defines the supported CI effects and their option identifiers.
    #>
    $effects=[ordered]@{
        'Mutation testing' = @{Anchor='companion-mutation'; Companion='run-profile-mutation-{0}'; Scripts='script-mutation'}
        'Performance' = @{Anchor='companion-performance'; Companion='performance-{0}'}
        'Profiling' = @{Anchor='companion-profiling'; Companion='profiling-{0}'}
        'Refresh mutation cache' = @{Anchor='refresh-the-script-mutation-cache'; Scripts='script-mutation-no-input-cache'}
        'ReadyToRun comparison' = @{Anchor='readytorun-performance'; Core='readytorun'}
        'PowerShell Preview' = @{Anchor='powershell-preview'; Core='preview'}
    }
    foreach($count in Get-QuietPullRequestScriptTestWorkers){
        $effects['Tests, '+$count+' worker'+$(if($count -gt 1){'s'})]=@{Anchor='script-test-workers';Scripts='script-tests-workers-'+$count}
    }
    $effects
}

function Get-QuietPullRequestEffectOption {
    <#
    .SYNOPSIS
    Resolves the stable CI option for one effect and target.
    .PARAMETER Effect
    Effect definition from the shared effect map.
    .PARAMETER Target
    Named companion or Scripts.
    #>
    param([hashtable]$Effect,[string]$Target)
    if ($Target -cin @('Core','Scripts') -and $Effect.ContainsKey($Target)) { return $Effect[$Target] }
    # An effect without a Companion template has no entry: the indexer reads it as $null where strict mode refuses the member.
    if ($Target -cne 'Scripts' -and $Effect['Companion']) {
        return ($Effect['Companion'] -f $Target.ToLowerInvariant())
    }
}

Export-ModuleMember -Function Read-QuietPullRequestChecklist,New-QuietPullRequestBody,Expand-QuietPullRequestTemplate
