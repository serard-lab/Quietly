#requires -Version 7.7
# tooling-ci.yml always publishes three separate results from all of its jobs, and ci.yml hands each one, plus the
# overall tooling workflow result, to Assert-QualificationGate. ci.yml also builds Core without the Git companion for
# every suite with Core evidence and hands that result to the gate.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $root=Get-QuietTestWorkspaceRoot
    # The pinned YAML parser shipped with Core.
    $null=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','yaml','YamlDotNet.dll'))
    $parser=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build()
    $tooling=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','tooling-ci.yml'),[Text.Encoding]::UTF8))
    $ci=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','ci.yml'),[Text.Encoding]::UTF8))
    $job=$tooling['jobs']['results']
    $step=@($ci['jobs']['qualification-gate']['steps']|Where-Object {$_['id'] -ceq 'gate'})[0]
}

Describe 'Tooling results wiring' {
    It 'runs the results job always, after every tooling job' {
        [string]$job['if']|Should -BeExactly '${{ always() }}'
        (@($job['needs']|Sort-Object) -join ',')|Should -BeExactly 'script-mutation,script-mutation-complete,script-tests,script-tests-alpine'
    }

    It 'exposes <Name> from the results step through the reusable workflow' -ForEach @(@{Name='functional_result'},@{Name='mutation_result'},@{Name='completion_result'}) {
        [string]$tooling['on']['workflow_call']['outputs'][$Name]['value']|Should -BeExactly ('${{ jobs.results.outputs.'+$Name+' }}')
        [string]$job['outputs'][$Name]|Should -BeExactly ('${{ steps.results.outputs.'+$Name+' }}')
    }

    It 'passes <Output> to the gate as -<Parameter>, skipped when tooling does not run' -ForEach @(
        @{Variable='TOOLING_RESULT';Output='functional_result';Parameter='ToolingResult'}
        @{Variable='TOOLING_MUTATION_RESULT';Output='mutation_result';Parameter='ToolingMutationResult'}
        @{Variable='TOOLING_COMPLETION_RESULT';Output='completion_result';Parameter='ToolingCompletionResult'}
    ) {
        [string]$step['env'][$Variable]|Should -BeExactly ('${{ !inputs.run_tooling && ''skipped'' || needs.tooling.outputs.'+$Output+' }}')
        ([string]$step['run']).Contains('-'+$Parameter+' $env:'+$Variable)|Should -BeTrue
    }

    It 'passes the overall tooling workflow result to the gate' {
        [string]$step['env']['TOOLING_WORKFLOW_RESULT']|Should -BeExactly '${{ needs.tooling.result }}'
        ([string]$step['run']).Contains('-ToolingWorkflowResult $env:TOOLING_WORKFLOW_RESULT')|Should -BeTrue
    }
}

Describe 'Core independence in the product qualification' {
    BeforeAll {
        $independence=$ci['jobs']['core-independence']
        $steps=@($independence['steps'])
        $usesOf={param([string]$Action)@($steps|Where-Object {[string]$_['uses'] -ceq $Action})}
    }

    It 'runs once the matrix is known, only for a full qualification of a suite with Core evidence' {
        [string]$independence['needs']|Should -BeExactly 'linux-matrix'
        [string]$independence['if']|Should -BeExactly "`${{ !cancelled() && needs.linux-matrix.result == 'success' && needs.linux-matrix.outputs.has_core == 'true' && !inputs.images_only && (inputs.qualification_mode == '' || inputs.qualification_mode == 'full') }}"
        [string]$independence['timeout-minutes']|Should -BeExactly '25'
        @($steps|Where-Object {([string]$_['run']).Contains('./scripts/Test-CoreIndependence.ps1')}).Count|Should -Be 1
    }

    It 'installs the shared build of the caller in its Git-free copy instead of compiling Core again' {
        $load=@(& $usesOf './.github/actions/load-ci-build')
        $load.Count|Should -Be 1
        [string]$load[0]['if']|Should -BeExactly "inputs.build_artifact != '' && steps.reuse.outputs.reused != 'true'"
        [string]$load[0]['with']['artifact']|Should -BeExactly '${{ inputs.build_artifact }}'
        $run=@($steps|Where-Object {([string]$_['run']).Contains('./scripts/Test-CoreIndependence.ps1')})[0]
        [array]::IndexOf($steps,$load[0])|Should -BeLessThan ([array]::IndexOf($steps,$run))
        [string]$run['env']['BUILD_ARTIFACT']|Should -BeExactly '${{ inputs.build_artifact }}'
        $lines=@(([string]$run['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries))
        $lines|Should -Contain "if(`$env:BUILD_ARTIFACT){`$options.BuildArtifactDirectory='./artifacts/ci-build'}"
        $lines[-1]|Should -BeExactly './scripts/Test-CoreIndependence.ps1 @options' -Because 'without a shared build the copy compiles Core itself'
    }

    It 'passes its result to the gate as -IndependenceResult' {
        @($ci['jobs']['qualification-gate']['needs'])|Should -Contain 'core-independence'
        [string]$step['env']['INDEPENDENCE_RESULT']|Should -BeExactly '${{ needs.core-independence.result }}'
        ([string]$step['run']).Contains('-IndependenceResult $env:INDEPENDENCE_RESULT')|Should -BeTrue
    }

    It 'decides reuse before the NuGet cache, names its receipt for the gate and records only what ran' {
        $use=@(& $usesOf './.github/actions/result-cache-use')
        $use.Count|Should -Be 1
        [string]$use[0]['if']|Should -BeExactly 'inputs.reuse_results'
        [string]$use[0]['with']['kind']|Should -BeExactly 'core-independence'
        # The gate downloads serard-lab-quietcli-result-reuse-<suite>-*: a reused result then withholds qualified_sha.
        [string]$use[0]['with']['receipt-artifact']|Should -BeLike 'serard-lab-quietcli-result-reuse-${{ inputs.suite || ''All'' }}-core-independence-*'
        [array]::IndexOf($steps,$use[0])|Should -BeLessThan ([array]::IndexOf($steps,@(& $usesOf './.github/actions/cache-nuget')[0]))
        [string]@(& $usesOf './.github/actions/cache-nuget')[0]['if']|Should -BeExactly "steps.reuse.outputs.reused != 'true'"
        $save=@(& $usesOf './.github/actions/result-cache-save')
        [string]$save[0]['if']|Should -BeExactly "success() && inputs.reuse_results && steps.reuse.outputs.reused != 'true'"
        foreach($field in 'kind','job','subject','context'){[string]$save[0]['with'][$field]|Should -BeExactly ([string]$use[0]['with'][$field]) -Because $field}
        [string]$save[0]['with']['evidence-directory']|Should -BeExactly 'artifacts/core-independence'
    }

    It 'names its evidence after the suite, so two suites of one run never collide' {
        $upload=@($steps|Where-Object {[string]$_['uses'] -like 'actions/upload-artifact@*'})
        $upload.Count|Should -Be 1
        [string]$upload[0]['with']['name']|Should -BeExactly 'serard-lab-quietcli-core-independence-${{ inputs.suite || ''All'' }}'
    }
}
