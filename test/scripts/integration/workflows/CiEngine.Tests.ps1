#requires -Version 7.7
Set-StrictMode -Version Latest
# Contracts of ci.yml, the per-suite engine: a cache-only run qualifies nothing, the Linux job saves the NuGet
# packages it restored under the key it resolved before the build, the Windows job prepares the profilers only when a
# Core run collects performance, no job runs a native TTY campaign, and performance evidence gates the qualification.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $root=Get-QuietTestWorkspaceRoot
    # The pinned YAML parser shipped with Core.
    $null=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','yaml','YamlDotNet.dll'))
    $parser=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build()
    $engine=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','ci.yml'),[Text.Encoding]::UTF8))
    $indexOf={param([object[]]$Steps,[scriptblock]$Match)@(0..($Steps.Count-1)|Where-Object {& $Match $Steps[$_]})}
}

Describe 'Cache-only runs of ci.yml' {
    It 'keeps images_only an opt-in of manual runs' {
        $engine['on']['workflow_dispatch']['inputs']['images_only']['default']|Should -BeExactly 'false'
    }

    It 'starts no <Job> job in a cache-only run' -ForEach @(@{Job='qualification-gate'},@{Job='windows'},@{Job='tooling'},@{Job='linux-result'},@{Job='performance-results'}) {
        $engine['jobs'].ContainsKey($Job)|Should -BeTrue
        [string]$engine['jobs'][$Job]['if']|Should -Match '!inputs\.images_only'
    }
}

Describe 'NuGet packages of the Linux job' {
    BeforeAll {
        $steps=@($engine['jobs']['linux-result']['steps'])
        $nuget={param($Step,[string]$Kind)[string]$Step['uses'] -clike "actions/cache/$Kind@*" -and $Step['with'] -and [string]$Step['with']['path'] -ceq '~/.nuget/packages'}
        $restore=@(& $indexOf $steps {param($s)& $nuget $s 'restore'})
        $save=@(& $indexOf $steps {param($s)& $nuget $s 'save'})
        $builds=@(& $indexOf $steps {param($s)[string]$s['run'] -match 'Build-Workspace\.ps1'})
        $tests=@(& $indexOf $steps {param($s)[string]$s['run'] -match 'Invoke-GitHubCi\.ps1'})
    }

    It 'restores once before the builds and saves once, as the last step, after the tests' {
        $restore.Count|Should -Be 1
        $save.Count|Should -Be 1
        $builds.Count|Should -Be 1
        $tests.Count|Should -Be 1
        $restore[0]|Should -BeLessThan $builds[0]
        $builds[-1]|Should -BeLessThan $tests[0]
        $tests[0]|Should -BeLessThan $save[0]
        $save[0]|Should -Be ($steps.Count-1)
    }

    It 'pins the restore and save actions to the same commit' {
        [string]$steps[$restore[0]]['uses']|Should -Match '\Aactions/cache/restore@[a-f0-9]{40}\z'
        [string]$steps[$save[0]]['uses']|Should -BeExactly ([string]$steps[$restore[0]]['uses']).Replace('/restore@','/save@')
    }

    It 'saves under the key resolved by the restore step, not a hash computed after the build' {
        $id=[string]$steps[$restore[0]]['id']
        $id|Should -Match '\A[A-Za-z_][A-Za-z0-9_-]*\z'
        $steps[$save[0]]['with']['key']|Should -BeExactly ('${{ steps.'+$id+'.outputs.cache-primary-key }}')
    }

    It 'saves only after a successful job that missed the exact key' {
        $id=[string]$steps[$restore[0]]['id']
        # A row that reused an earlier result restored no package: saving its folder would store an empty cache.
        $steps[$save[0]]['if']|Should -BeExactly ('${{ success() && steps.reuse.outputs.reused != ''true'' && steps.'+$id+".outputs.cache-hit != 'true' }}")
    }

    It 'verifies the installed build and compiles nothing' {
        [string]$steps[$builds[0]]['run']|Should -Match '(?:^|\s)-RequireVerifiedBuild(?:\s|$)'
        $steps[$builds[0]]['if']|Should -BeExactly "steps.reuse.outputs.reused != 'true'"
    }
}

Describe 'Profiler preparation of the Windows job' {
    BeforeAll {
        $prepare=@($engine['jobs']['windows']['steps']|Where-Object {[string]$_['run'] -match 'Initialize-Profilers\.ps1'})
    }

    It 'prepares the profilers in one step, only for a Core run that collects performance and runs its row' {
        $prepare.Count|Should -Be 1
        $prepare[0]['if']|Should -BeExactly "steps.reuse.outputs.reused != 'true' && needs.linux-matrix.outputs.has_core == 'true' && inputs.collect_performance" -Because 'a reused row profiles nothing'
    }

    It 'names both pinned profilers literally' {
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseInput([string]$prepare[0]['run'],[ref]$tokens,[ref]$errors)
        $errors.Count|Should -Be 0
        $command=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -match '(^|[\\/])Initialize-Profilers\.ps1$'},$true))
        $command.Count|Should -Be 1
        $elements=$command[0].CommandElements
        $index=@(0..($elements.Count-1)|Where-Object {$elements[$_] -is [Management.Automation.Language.CommandParameterAst] -and $elements[$_].ParameterName -ieq 'Module'})
        $index.Count|Should -Be 1
        (@($elements[$index[0]+1].SafeGetValue())|Sort-Object) -join ','|Should -BeExactly 'dottrace,profiler'
    }
}

Describe 'Native TTY scope of ci.yml' {
    It 'forwards the TTY exclusion to the <Job> job' -ForEach @(@{Job='windows'},@{Job='linux-result'}) {
        (@($engine['jobs'][$Job]['steps']|ForEach-Object {[string]$_['run']}) -join "`n")|Should -BeLike '*SkipTty=$true*'
    }

    It 'skips mutation and TTY explicitly in the qualification gate' {
        $gate=@($engine['jobs']['qualification-gate']['steps']|ForEach-Object {[string]$_['run']}) -join "`n"
        $gate|Should -Match '(?<!\S)-MutationResult\s+skipped(?=\s|$)'
        $gate|Should -Match '(?<!\S)-SkipTty(?=\s|$)'
    }
}

Describe 'Performance evidence of ci.yml' {
    It 'gates the qualification on the performance evidence' {
        @($engine['jobs']['qualification-gate']['needs'])|Should -Contain 'performance-results'
        (@($engine['jobs']['qualification-gate']['steps']|ForEach-Object {[string]$_['run']}) -join "`n")|Should -BeLike '*-PerformanceResult $env:PERFORMANCE_RESULT*'
    }

    It 'collects performance by default on <Trigger>' -ForEach @(@{Trigger='workflow_call'},@{Trigger='workflow_dispatch'}) {
        $on=foreach($key in @($engine.Keys)){if([string]$key -cin @('on','true','True')){$engine[$key]}}
        $option=$on[$Trigger]['inputs']['collect_performance']
        $option['type']|Should -BeExactly 'boolean'
        [string]$option['default']|Should -BeExactly 'true'
    }

    It 'aggregates the matrix evidence even after a failure, only for a full Core run that collects performance' {
        $engine['jobs']['performance-results']['if']|Should -BeExactly "`${{ always() && !inputs.images_only && (inputs.qualification_mode == '' || inputs.qualification_mode == 'full') && inputs.collect_performance && needs.linux-matrix.outputs.has_core == 'true' }}"
    }

    It 'reads the evidence of the rows that ran and of those that reused a result, with the receipts that name their revisions' {
        $steps=@($engine['jobs']['performance-results']['steps'])
        $download=@($steps|Where-Object {[string]$_['uses'] -like 'actions/download-artifact@*'})
        (@($download|ForEach-Object {[string]$_['with']['pattern']}) -join '|')|Should -BeExactly 'serard-lab-quietly-core-evidence-*-${{ inputs.suite || ''All'' }}|serard-lab-quietly-reused-evidence-*-${{ inputs.suite || ''All'' }}|serard-lab-quietly-result-reuse-${{ inputs.suite || ''All'' }}-*'
        (@($download|ForEach-Object {[string]$_['with']['path']}) -join '|')|Should -BeExactly 'artifacts/matrix-evidence|artifacts/matrix-evidence|artifacts/result-reuse'
        (@($download|ForEach-Object {[string]$_['with']['merge-multiple']}) -join '|')|Should -BeExactly 'false|false|true' -Because 'each bundle keeps the directory of its artifact, and the receipts share one'
        (@($download|ForEach-Object {[string]$_['if']}) -join '|')|Should -BeExactly 'always()|always() && inputs.reuse_results|always() && inputs.reuse_results'
        # The reused evidence of a row is the artifact its reuse step uploads.
        foreach($job in 'windows','linux-result'){
            $use=@($engine['jobs'][$job]['steps']|Where-Object {[string]$_['uses'] -ceq './.github/actions/result-cache-use'})[0]
            [string]$use['with']['evidence-artifact']|Should -BeLike 'serard-lab-quietly-reused-evidence-*-${{ inputs.suite || ''All'' }}' -Because $job
        }
        $render=@($steps|Where-Object {[string]$_['run'] -match 'New-CorePerformanceReport\.ps1'})
        $render.Count|Should -Be 1
        [string]$render[0]['run']|Should -BeLike '*New-CorePerformanceReport.ps1 * -Revision $env:GITHUB_SHA * -ReuseDirectory ./artifacts/result-reuse*'
        foreach($step in $download){[Array]::IndexOf($steps,$step)|Should -BeLessThan ([Array]::IndexOf($steps,$render[0]))}
    }

    It 'reports the performance of the <Job> job only when a Core run collects it' -ForEach @(@{Job='windows'},@{Job='linux-result'}) {
        $jobSteps=@($engine['jobs'][$Job]['steps'])
        (@($jobSteps|ForEach-Object {[string]$_['run']}) -join "`n")|Should -Not -BeLike "*if(`$env:QUIETLY_SUITE -ne 'Git')*"
        $report=@($jobSteps|Where-Object {[string]$_['run'] -match 'New-CorePerformanceReport\.ps1'})
        $report.Count|Should -Be 1
        [string]$report[0]['env']['QUIETLY_COLLECT_PERFORMANCE']|Should -BeExactly '${{ inputs.collect_performance }}'
        [string]$report[0]['run']|Should -BeLike "*if(`$env:QUIETLY_COLLECT_PERFORMANCE -ceq 'true' -and `$env:QUIETLY_SUITE_HAS_CORE -ceq 'true'){*New-CorePerformanceReport.ps1*"
    }
}

Describe 'Core evidence uploads of ci.yml' {
    It 'uploads the evidence of <Job> once, hidden owned files included, and fails without it' -ForEach @(@{Job='windows'},@{Job='linux-result'}) {
        $uploads=@($engine['jobs'][$Job]['steps']|Where-Object {[string]$_['uses'] -like 'actions/upload-artifact@*' -and [string]$_['with']['name'] -like 'serard-lab-quietly-core-evidence-*'})
        $uploads.Count|Should -Be 1
        [string]$uploads[0]['with']['include-hidden-files']|Should -BeExactly 'true'
        [string]$uploads[0]['with']['path']|Should -BeExactly 'artifacts/evidence'
        [string]$uploads[0]['with']['if-no-files-found']|Should -BeExactly 'error'
        [string]$uploads[0]['if']|Should -BeExactly "always() && steps.reuse.outputs.reused != 'true'"
    }
}

Describe 'Result reuse of the product rows of ci.yml' {
    It 'reuses a <Job> row whenever the caller asks, a Core row that collects performance included' -ForEach @(@{Job='windows'},@{Job='linux-result'}) {
        $job=$engine['jobs'][$Job]
        $job['env'].ContainsKey('QUIETLY_RESULT_REUSE')|Should -BeFalse -Because 'no row is left out: the performance report accepts the evidence a reused row brings'
        [string]$job['env']['QUIETLY_RESULT_CONTEXT']|Should -BeLike '*"collect_performance":{2}*toJson(inputs.collect_performance)*' -Because 'a profiled row never reuses the result of an unprofiled one'
        $steps=@($job['steps'])
        $use=@($steps|Where-Object {[string]$_['uses'] -ceq './.github/actions/result-cache-use'})
        $use.Count|Should -Be 1
        [string]$use[0]['id']|Should -BeExactly 'reuse'
        [string]$use[0]['if']|Should -BeExactly 'inputs.reuse_results'
        [string]$use[0]['with']['kind']|Should -BeExactly 'product'
        [string]$use[0]['with']['matrix']|Should -BeExactly '${{ toJson(matrix) }}'
        [string]$use[0]['with']['evidence-directory']|Should -BeExactly 'artifacts/reused-evidence'
        [string]$use[0]['with']['receipt-artifact']|Should -BeLike 'serard-lab-quietly-result-reuse-${{ inputs.suite || ''All'' }}-*-${{ github.sha }}-attempt${{ github.run_attempt }}'
        [string]$use[0]['with']['evidence-artifact']|Should -BeLike 'serard-lab-quietly-reused-evidence-*'
        $save=@($steps|Where-Object {[string]$_['uses'] -ceq './.github/actions/result-cache-save'})
        $save.Count|Should -Be 1
        [string]$save[0]['if']|Should -BeExactly "success() && inputs.reuse_results && steps.reuse.outputs.reused != 'true'"
        [string]$save[0]['with']['evidence-directory']|Should -BeExactly 'artifacts/evidence'
        foreach($field in 'kind','job','subject','context','matrix'){[string]$save[0]['with'][$field]|Should -BeExactly ([string]$use[0]['with'][$field]) -Because $field}
        $at=[Array]::IndexOf($steps,$use[0])
        $at|Should -BeLessThan ([Array]::IndexOf($steps,$save[0]))
        # Every step after the decision that builds, loads, profiles or runs is skipped for a reused row.
        foreach($step in $steps[($at+1)..($steps.Count-1)]){
            $text=[string]$step['run']+[string]$step['uses']
            if($text -cmatch 'Build-Workspace|Invoke-GitHubCi|New-CoreEvidenceBundle|Initialize-Workspace|Initialize-Profilers|load-ci-build|load-ci-image-bundle|cache-nuget'){
                [string]$step['if']|Should -BeLike "*steps.reuse.outputs.reused != 'true'*" -Because $text
            }
        }
    }

    It 'lists the reuse receipts of its suite in the gate, downloaded only when reuse was asked' {
        $steps=@($engine['jobs']['qualification-gate']['steps'])
        $download=@($steps|Where-Object {[string]$_['uses'] -like 'actions/download-artifact@*'})
        $download.Count|Should -Be 1
        [string]$download[0]['if']|Should -BeExactly 'inputs.reuse_results'
        [string]$download[0]['with']['pattern']|Should -BeExactly 'serard-lab-quietly-result-reuse-${{ inputs.suite || ''All'' }}-*'
        [string]$download[0]['with']['path']|Should -BeExactly 'artifacts/result-reuse'
        [string]$download[0]['with']['merge-multiple']|Should -BeExactly 'true'
        [string]@($steps|Where-Object {$_['id'] -ceq 'gate'})[0]['run']|Should -Match ([regex]::Escape('-ReuseDirectory ./artifacts/result-reuse'))
        $reuseInput=$engine['on']['workflow_call']['inputs']['reuse_results']
        [string]$reuseInput['type']|Should -BeExactly 'boolean'
        [string]$reuseInput['default']|Should -BeExactly 'false'
        $engine['on']['workflow_dispatch']['inputs'].ContainsKey('reuse_results')|Should -BeFalse -Because 'a manual run qualifies afresh'
    }
}
