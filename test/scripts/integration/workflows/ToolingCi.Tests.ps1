#requires -Version 7.7
Set-StrictMode -Version Latest
# Contracts between tooling-ci.yml and the script test platform: every script test host, every mutation module, one completion gate.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-QuietTestLibrary -Name CiCompanions
    Import-QuietTestLibrary -Name ScriptMutationConfig
    Import-QuietTestLibrary -Name ScriptsImpact
    $root=Get-QuietTestWorkspaceRoot
    # Reading the catalogue loads the pinned YAML parser shipped with Core.
    $null=Read-QuietCiCompanions -WorkspaceRoot $root
    $workflow=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build().Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','tooling-ci.yml'),[Text.Encoding]::UTF8))
    $jobs=$workflow['jobs']
    $runs={param($Job)(@($Job['steps']|ForEach-Object {[string]$_['run']})) -join "`n"}
    $uses={param($Job,$Prefix)@($Job['steps']|Where-Object {([string]$_['uses']).StartsWith($Prefix,[StringComparison]::Ordinal)})}
    $indexOf={param($Job,$Step)[Array]::IndexOf(@($Job['steps']),$Step)}
    # Runs the script of a step in a child process, as a pwsh step does, in the given directory.
    $runStep={param($Step,[string]$Directory,[hashtable]$Environment)
        $script=New-QuietTestFile ([IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.ps1')) ("Set-Location -LiteralPath `$env:STEP_DIRECTORY`n`$ErrorActionPreference='stop'`n"+[string]$Step['run'])
        Invoke-QuietTestScript -ScriptPath $script -Environment ($Environment+@{STEP_DIRECTORY=$Directory;NO_COLOR='1'}) -TimeoutSeconds 120
    }
    $targets=@((Read-QuietScriptMutationConfig -Path ([IO.Path]::Combine($root,'test','scripts','psmutant.config.json')) -WorkspaceRoot $root).Modules)
}

Describe 'tooling-ci.yml selection' {
    It 'defaults every input to the full campaign, so callers without inputs keep it' {
        $inputs=$workflow['on']['workflow_call']['inputs']
        (@($inputs.Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'build_artifact,mutation_parallel,reuse_results,scope,script_mutation_no_input_cache,script_mutation_targets,script_test_workers,script_tests'
        [string]$inputs['build_artifact']['type']|Should -BeExactly 'string'
        [string]$inputs['build_artifact']['default']|Should -BeExactly ''
        [string]$inputs['mutation_parallel']['type']|Should -BeExactly 'boolean'
        [string]$inputs['mutation_parallel']['default']|Should -BeExactly 'true'
        [string]$inputs['scope']['default']|Should -BeExactly 'full'
        [string]$inputs['script_tests']['default']|Should -BeExactly 'all'
        [string]$inputs['script_test_workers']['default']|Should -BeExactly '[]'
        [string]$inputs['script_mutation_targets']['default']|Should -BeExactly 'all'
        [string]$inputs['script_mutation_no_input_cache']['type']|Should -BeExactly 'boolean'
        [string]$inputs['script_mutation_no_input_cache']['default']|Should -BeExactly 'false'
        [string]$inputs['reuse_results']['type']|Should -BeExactly 'boolean'
        [string]$inputs['reuse_results']['default']|Should -BeExactly 'false'
    }

    It 'validates the selection once and exposes only booleans and JSON lists' {
        $job=$jobs['script-selection']
        $job.ContainsKey('needs')|Should -BeFalse
        $job.ContainsKey('if')|Should -BeFalse -Because 'an invalid selection must fail the campaign, not skip it'
        (@($job['outputs'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'batches,requires_build,run_mutation,run_tests,targets,tests,windows_targets,workers'
        $step=@($job['steps']|Where-Object {$_['id'] -ceq 'select'})[0]
        [string]$step['env']['TOOLING_SCOPE']|Should -BeExactly '${{ inputs.scope }}'
        [string]$step['env']['SCRIPT_TESTS']|Should -BeExactly '${{ inputs.script_tests }}'
        [string]$step['env']['SCRIPT_TEST_WORKERS']|Should -BeExactly '${{ inputs.script_test_workers }}'
        [string]$step['env']['SCRIPT_MUTATION_TARGETS']|Should -BeExactly '${{ inputs.script_mutation_targets }}'
        [string]$step['run']|Should -Match ([regex]::Escape('Resolve-QuietScriptsCiSelection -WorkspaceRoot . -Scope $env:TOOLING_SCOPE -Tests $env:SCRIPT_TESTS -Targets $env:SCRIPT_MUTATION_TARGETS -MutationBatchCount 16 -WindowsMutationBatchCount 2 -Workers $env:SCRIPT_TEST_WORKERS'))
        [string]$step['run']|Should -Match ([regex]::Escape('workers=(ConvertTo-Json -InputObject $selection.TestWorkers -Compress);')) -Because 'one count still serializes as a JSON array'
    }

    It 'writes the outputs of the selection <Selection> for the jobs: <Expected>' -ForEach @(
        @{Scope='full';Selection='all';Expected='sixteen Linux rows and two Windows rows'}
        @{Scope='scripts';Selection='["RunLog","Common"]';Expected='a Windows row for Common alone'}
        @{Scope='scripts';Selection='["RunLog"]';Expected='no Windows row'}
        @{Scope='scripts';Selection='[]';Expected='no row'}
    ) {
        $step=@($jobs['script-selection']['steps']|Where-Object {$_['id'] -ceq 'select'})[0]
        $file=New-QuietTestFile ([IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')) ''
        $tests=if($Scope -ceq 'full'){'all'}else{'[]'}
        $run=& $runStep $step $root @{TOOLING_SCOPE=$Scope;SCRIPT_TESTS=$tests;SCRIPT_TEST_WORKERS='[]';SCRIPT_MUTATION_TARGETS=$Selection;GITHUB_OUTPUT=$file}
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $outputs=@{};foreach($line in [IO.File]::ReadAllLines($file)){$name,$value=$line.Split('=',2);$outputs[$name]=$value}
        (@($outputs.Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly ((@($jobs['script-selection']['outputs'].Keys)|Sort-Object -CaseSensitive) -join ',')
        $outputs['tests']|Should -BeExactly $tests
        $outputs['workers']|Should -BeExactly '[0]'
        $all=$Selection -ceq 'all'
        $names=if($all){@($targets.Name)}else{@($targets.Name|Where-Object {$_ -cin @(ConvertFrom-Json $Selection)})}
        $onWindows=@($targets|Where-Object {$_.Windows -and $_.Name -cin $names}|ForEach-Object {$_.Name})
        @(ConvertFrom-Json $outputs['targets']) -join ','|Should -BeExactly ($names -join ',')
        $outputs['windows_targets']|Should -BeExactly (ConvertTo-Json -InputObject $onWindows -Compress) -Because 'the completion gate compares it with []'
        $outputs['run_mutation']|Should -BeExactly $(if($names.Count){'true'}else{'false'})
        $rows=ConvertFrom-Json $outputs['batches'] -NoEnumerate
        ,$rows|Should -BeOfType [object[]] -Because 'one batch still serializes as a JSON array'
        foreach($row in $rows){
            ($row.PSObject.Properties.Name -join ',')|Should -BeExactly 'name,os,targets' -Because 'the matrix reads lower-case members'
            $row.name|Should -Match $(if($row.os -ceq 'windows-2025'){'\Awindows-\d\d\z'}else{'\Abatch-\d\d\z'})
            $row.os|Should -BeIn @('ubuntu-26.04','windows-2025')
        }
        @($rows|Where-Object {$_.os -ceq 'ubuntu-26.04'}|ForEach-Object {$_.targets}|Sort-Object -CaseSensitive) -join ','|Should -BeExactly (@($names|Sort-Object -CaseSensitive) -join ',')
        @($rows|Where-Object {$_.os -ceq 'windows-2025'}|ForEach-Object {$_.targets}|Sort-Object -CaseSensitive) -join ','|Should -BeExactly (@($onWindows|Sort-Object -CaseSensitive) -join ',')
        if($all){@($rows).Count|Should -Be 18 -Because 'max-parallel lets that many run at once'}
    }

    It 'leaves the build of Core without Git to the product qualification' {
        # ci.yml runs core-independence for every suite that declares Core evidence; scripts never qualify Core.
        $jobs.ContainsKey('core-independence')|Should -BeFalse
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','tooling-ci.yml'))|Should -Not -Match 'Test-CoreIndependence'
    }
}

Describe 'tooling-ci.yml script tests' {
    It 'compiles nothing: the caller hands over the build' {
        foreach($name in $jobs.Keys){
            (& $uses $jobs[$name] './.github/actions/cache-nuget').Count|Should -Be 0 -Because $name
            @($jobs[$name]['steps']|Where-Object {([string]$_['run']).Contains('Build-Workspace.ps1')}).Count|Should -Be 0 -Because $name
        }
    }

    It 'runs every script test with coverage, or only the selected files, on Windows and Linux' {
        $job=$jobs['script-tests']
        (@($job['strategy']['matrix']['os'])|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'ubuntu-26.04,windows-2025'
        [string]$job['needs']|Should -BeExactly 'script-selection'
        [string]$job['if']|Should -BeExactly 'needs.script-selection.outputs.run_tests == ''true'''
        $commands=& $runs $job
        $commands|Should -Match ([regex]::Escape('./scripts/Initialize-TestTools.ps1'))
        $step=@($job['steps']|Where-Object {$_['id'] -ceq 'script_tests'})[0]
        [string]$step['env']['SCRIPT_TESTS']|Should -BeExactly '${{ steps.reuse.outputs.tests || needs.script-selection.outputs.tests }}'
        $lines=@(([string]$step['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries))
        $lines.Count|Should -Be 5
        $lines[1]|Should -BeExactly '$options=@{Headless=$true;RunDirectory=''./artifacts/script-tests'';ThrottleLimit=$workers;TimeoutSeconds=5400}'
        $lines[2]|Should -BeExactly 'if($env:SCRIPT_TESTS -ceq ''all''){$options.Coverage=$true}else{$options.Path=[string[]](ConvertFrom-Json $env:SCRIPT_TESTS)}'
        $lines[3]|Should -BeExactly 'if($env:COVERAGE_PLAN){$options.Coverage=$true;$options.CoveragePlan=$env:COVERAGE_PLAN}'
        $lines[4]|Should -BeExactly './scripts/Invoke-ScriptsTests.ps1 @options'
        [int]$job['timeout-minutes']*60|Should -BeGreaterThan 5400 -Because 'the runner reports its own timeout before the job is killed'
        [string]$step['run']|Should -Not -Match 'Kind|FullNameFilter|Tag' -Because 'only the impact selection may make a run partial'
    }

    It 'runs <Job> once per worker count, each with its own name and artifact' -ForEach @(@{Job='script-tests'},@{Job='script-tests-alpine'}) {
        $matrix=$jobs[$Job]['strategy']['matrix']
        [string]$matrix['workers']|Should -BeExactly '${{ fromJson(needs.script-selection.outputs.workers) }}'
        [string]$jobs[$Job]['strategy']['fail-fast']|Should -BeExactly 'false' -Because 'another count still tells whether the failure depends on the grouping'
        [string]$jobs[$Job]['name']|Should -Match ([regex]::Escape('workers ${{ matrix.workers || ''auto'' }}'))
        $step=@($jobs[$Job]['steps']|Where-Object {$_['id'] -ceq 'script_tests'})[0]
        [string]$step['env']['WORKERS']|Should -BeExactly '${{ matrix.workers }}'
        [string]$step['env']['COVERAGE_PLAN']|Should -BeExactly '${{ steps.reuse.outputs.coverage_plan }}'
        [string]$step['run']|Should -Match '\$options\.CoveragePlan=\$env:COVERAGE_PLAN'
        [string]$step['run']|Should -Match ([regex]::Escape('ThrottleLimit=$workers;'))
        $line=@(([string]$step['run']).Split("`n")|Where-Object {$_.StartsWith('$workers=')})
        $line.Count|Should -Be 1
        $saved=$env:WORKERS
        try{
            $count={param([string]$Requested)$env:WORKERS=$Requested;& ([scriptblock]::Create($line[0]+';$workers'))}
            & $count '5'|Should -Be 5 -Because 'a requested count is passed as it is'
            & $count '0'|Should -Be ([Math]::Max(1,[Environment]::ProcessorCount-1)) -Because 'a hosted runner keeps one processor free by default'
        }finally{$env:WORKERS=$saved}
        [string]@(& $uses $jobs[$Job] 'actions/upload-artifact@')[0]['with']['name']|Should -Match ([regex]::Escape('-workers${{ matrix.workers || ''auto'' }}-'))
    }

    It 'installs the engine only when a selected test declares it' {
        $load=@(& $uses $jobs['script-tests'] './.github/actions/load-ci-build')
        $load.Count|Should -Be 1
        [string]$load[0]['if']|Should -BeExactly "needs.script-selection.outputs.requires_build == 'true' && steps.reuse.outputs.reused != 'true'"
        [string]$load[0]['with']['artifact']|Should -BeExactly '${{ inputs.build_artifact }}'
    }

    It 'runs the same selection on Alpine musl in the digest-pinned SDK container, with its own bound and artifact' {
        $job=$jobs['script-tests-alpine']
        [string]$job['runs-on']|Should -BeExactly 'ubuntu-26.04'
        [int]$job['timeout-minutes']|Should -Be 150 -Because 'the guest prepares its own tools and resources before the tests'
        @($job['strategy']['matrix'].Keys) -join ','|Should -BeExactly 'workers'
        [string]$job['needs']|Should -BeExactly 'script-selection'
        [string]$job['if']|Should -BeExactly 'needs.script-selection.outputs.run_tests == ''true'''
        (& $uses $job './.github/actions/cache-nuget').Count|Should -Be 0 -Because 'the guest restores its own packages'
        $step=@($job['steps']|Where-Object {$_['id'] -ceq 'script_tests'})[0]
        [string]$step['env']['SCRIPT_TESTS']|Should -BeExactly '${{ steps.reuse.outputs.tests || needs.script-selection.outputs.tests }}'
        [string]$step['env']['REQUIRES_BUILD']|Should -BeExactly '${{ needs.script-selection.outputs.requires_build }}'
        $lines=@(([string]$step['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries))
        $lines[-1]|Should -BeExactly './scripts/Invoke-ContainerScriptsTests.ps1 @options'
        $lines[2]|Should -Match ([regex]::Escape("Image=`$env:SCRIPTS_TESTS_IMAGE;Pull=`$true;RunDirectory='./artifacts/script-tests'"))
        $upload=@(& $uses $job 'actions/upload-artifact@')
        $upload.Count|Should -Be 1
        [string]$upload[0]['with']['name']|Should -BeExactly 'serard-lab-quietly-script-tests-alpine-workers${{ matrix.workers || ''auto'' }}-${{ github.sha }}-attempt${{ github.run_attempt }}'
    }

    It 'hands the shared build to the Alpine guest instead of compiling Core and Git in it' {
        $job=$jobs['script-tests-alpine']
        $load=@(& $uses $job './.github/actions/load-ci-build')
        $load.Count|Should -Be 1 -Because 'the six engine publications of the shared build include linux-musl-x64'
        [string]$load[0]['if']|Should -BeExactly "needs.script-selection.outputs.requires_build == 'true' && steps.reuse.outputs.reused != 'true'"
        [string]$load[0]['with']['artifact']|Should -BeExactly '${{ inputs.build_artifact }}'
        $step=@($job['steps']|Where-Object {$_['id'] -ceq 'script_tests'})[0]
        [array]::IndexOf(@($job['steps']),$load[0])|Should -BeLessThan ([array]::IndexOf(@($job['steps']),$step))
        $lines=@(([string]$step['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries))
        $lines|Should -Contain "if(`$env:REQUIRES_BUILD -ceq 'true'){`$options.BuildArtifactDirectory='./artifacts/ci-build'}"
        (& $uses $job './.github/actions/cache-nuget').Count|Should -Be 0 -Because 'the guest restores its own packages'
    }

    It 'restores the pinned test tool archives before initializing them' -ForEach @(@{Job='script-tests'},@{Job='script-tests-alpine'},@{Job='script-mutation'}) {
        $restore=@(& $uses $jobs[$Job] './.github/actions/cache-test-tools')
        $restore.Count|Should -Be 1
        $initialize=@($jobs[$Job]['steps']|Where-Object {([string]$_['run']).Contains('./scripts/Initialize-TestTools.ps1')})[0]
        (& $indexOf $jobs[$Job] $restore[0])|Should -BeLessThan (& $indexOf $jobs[$Job] $initialize)
    }
}

Describe 'tooling-ci.yml script mutation' {
    It 'runs the selected modules in batches, one job each' {
        @($targets).Count|Should -BeGreaterThan 0
        $job=$jobs['script-mutation']
        (@($job['strategy']['matrix'].Keys) -join ',')|Should -BeExactly 'batch'
        $rows=[string]$job['strategy']['matrix']['batch']
        $rows|Should -Match 'needs.script-selection.outputs.batches' -Because 'a cold run needs every row'
        foreach($platform in 'Linux','Windows'){
            $rows|Should -Match ('needs.script-tests.outputs.pending_'+$platform)
            $rows|Should -Match ('needs.script-tests.outputs.planned_'+$platform)
        }
        $plan=@($jobs['script-tests']['steps']|Where-Object {$_['id'] -ceq 'prefilter'})[0]
        [string]$plan['if']|Should -Match 'inputs.reuse_results && !inputs.script_mutation_no_input_cache'
        [string]$plan['run']|Should -Match ' -Action Plan -Kind script-mutation '
        [string]$job['strategy']['fail-fast']|Should -BeExactly 'false'
        [string]$job['strategy']['max-parallel']|Should -BeExactly '${{ inputs.mutation_parallel && 18 || 1 }}' -Because 'the sixteen Linux batches and the two Windows ones then run at once'
        [string]$job['runs-on']|Should -BeExactly '${{ matrix.batch.os }}' -Because 'each row names its runner image'
        [string]$job['name']|Should -BeExactly 'Script mutation (${{ matrix.batch.name }})'
        (& $runs $job)|Should -Not -Match '-NoCache' -Because 'the previous report is what makes a batch incremental'
        (& $runs $job)|Should -Not -Match '\$\{\{' -Because 'the batch reaches the script through env'
    }

    It 'waits for every script test job and starts only when each one passed or had no test to run' {
        $job=$jobs['script-mutation']
        @($job['needs'])|Should -Be @('script-selection','script-tests','script-tests-alpine')
        [string]$job['if']|Should -Match ([regex]::Escape( '${{ !cancelled() && needs.script-selection.outputs.run_mutation == ''true'' && contains(fromJson(''["success","skipped"]''), needs.script-tests.result) && contains(fromJson(''["success","skipped"]''), needs.script-tests-alpine.result) && !(')) -Because 'without !cancelled(), a selection without tests would skip the mutation too'
        [string]$job['if']|Should -Match '!needs.script-tests.outputs.pending_Linux && !needs.script-tests.outputs.pending_Windows'
    }

    It 'runs one PSMutant campaign over the whole batch in a fresh process' {
        $initialize=@($jobs['script-mutation']['steps']|Where-Object {([string]$_['run']).Contains('./scripts/Initialize-TestTools.ps1')})[0]
        [string]$initialize['run']|Should -BeExactly './scripts/Initialize-TestTools.ps1 -Tool pester,psmutant -Confirm:$false' -Because 'the campaign runs -Offline'
        $campaign=@($jobs['script-mutation']['steps']|Where-Object {$_['id'] -ceq 'script_mutation'})[0]
        [string]$campaign['env']['MUTATION_TARGETS']|Should -BeExactly '${{ toJson(matrix.batch.targets) }}'
        [string]$campaign['env']['MUTATION_WORKERS']|Should -BeExactly '${{ !inputs.mutation_parallel && 1 || 0 }}' -Because '0 lets the driver take the processors less one, at most four, and only || can yield the falsy 0'
        $lines=@(([string]$campaign['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries)|ForEach-Object {$_.Trim()})
        $lines|Should -Be @(
            '$targets=[string[]](ConvertFrom-Json $env:MUTATION_TARGETS)'
            '$options=@(''-Headless'',''-Offline'',''-Target'',($targets -join '',''),''-Workers'',$env:MUTATION_WORKERS,''-TimeoutSeconds'',''8400'',''-RunDirectory'',"./artifacts/script-mutation/$env:BATCH_NAME",''-CacheDirectory'',''./.cache/script-mutation'')'
            'if($env:SCRIPT_MUTATION_NO_INPUT_CACHE -ceq ''true''){$options+=''-RefreshCache''}'
            'pwsh -NoProfile -File ./scripts/Invoke-ScriptsMutation.ps1 @options'
            'if($LASTEXITCODE -ne 0){throw "ScriptMutationBatchFailed: $env:BATCH_NAME"}'
        ) -Because 'the run directory of the batch is the one Assert-ScriptMutationShards reads'
        [int]$jobs['script-mutation']['timeout-minutes']*60|Should -BeGreaterThan 8400 -Because 'PSMutant writes its partial report before the runner kills the job'
    }

    It 'runs the batch with -Workers <Workers> when no_input_cache is <NoCache>, and exits with the campaign''s code <Code>' -ForEach @(
        @{Workers='0';NoCache='false';Code=0;Tail=''}
        @{Workers='1';NoCache='true';Code=0;Tail=' -RefreshCache'}
        @{Workers='0';NoCache='false';Code=1;Tail=''}
    ) {
        $campaign=@($jobs['script-mutation']['steps']|Where-Object {$_['id'] -ceq 'script_mutation'})[0]
        [string]$campaign['env']['BATCH_NAME']|Should -BeExactly '${{ matrix.batch.name }}'
        # The step runs in a child process whose pwsh command is a double that prints its arguments.
        $script=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.ps1')
        $double='function pwsh { Write-Host ("Arguments: "+($args -join " ")); $global:LASTEXITCODE=[int]$env:CODE }'
        [IO.File]::WriteAllText($script,$double+"`n"+[string]$campaign['run'],[Text.UTF8Encoding]::new($false))
        $saved=@{};$values=@{BATCH_NAME='batch-05';MUTATION_TARGETS='["A","B","C"]';MUTATION_WORKERS=$Workers;SCRIPT_MUTATION_NO_INPUT_CACHE=$NoCache;CODE=[string]$Code;NO_COLOR='1'}
        try{
            foreach($name in $values.Keys){$saved[$name]=[Environment]::GetEnvironmentVariable($name);[Environment]::SetEnvironmentVariable($name,$values[$name])}
            $lines=@(& ([Environment]::ProcessPath) -NoProfile -File $script 2>&1|ForEach-Object {[string]$_});$exit=$LASTEXITCODE
        }finally{foreach($name in $saved.Keys){[Environment]::SetEnvironmentVariable($name,$saved[$name])}}
        $lines[0]|Should -BeExactly ("Arguments: -NoProfile -File ./scripts/Invoke-ScriptsMutation.ps1 -Headless -Offline -Target A,B,C -Workers $Workers -TimeoutSeconds 8400 -RunDirectory ./artifacts/script-mutation/batch-05 -CacheDirectory ./.cache/script-mutation"+$Tail)
        $exit|Should -Be $Code
        if($Code){($lines -join "`n")|Should -Match 'ScriptMutationBatchFailed: batch-05'}
    }

    It 'renders the batch with the outcome of its campaign step' {
        $render=@($jobs['script-mutation']['steps']|Where-Object {([string]$_['run']).Contains('./scripts/Export-CampaignReport.ps1')})
        $render.Count|Should -Be 1
        [string]$render[0]['env']['BATCH_NAME']|Should -BeExactly '${{ matrix.batch.name }}'
        $lines=@(([string]$render[0]['run']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries)|ForEach-Object {$_.Trim()}|Where-Object {!$_.StartsWith('#')})
        $lines|Should -Be @(
            'if(![IO.Directory]::Exists([IO.Path]::Combine($PWD.Path,''artifacts'',''script-mutation'',$env:BATCH_NAME))){return}'
            './scripts/Export-CampaignReport.ps1 -Kind ScriptMutation -Title "Script mutation $env:BATCH_NAME" -Outcome $env:CAMPAIGN_OUTCOME -Directory ./artifacts/script-mutation/$env:BATCH_NAME -SummaryPath $env:GITHUB_STEP_SUMMARY'
        )
    }

    It 'uploads the judged result, PSMutant''s report, the rendered report, the configuration, the verdict journal and the worker logs of the batch' {
        $upload=@(& $uses $jobs['script-mutation'] 'actions/upload-artifact@')[0]
        @(([string]$upload['with']['path']).Split("`n",[StringSplitOptions]::RemoveEmptyEntries)|ForEach-Object {$_.Trim()})|Should -Be @(
            'artifacts/script-mutation/*/result.json'
            'artifacts/script-mutation/*/matrix-entry.json'
            'artifacts/script-mutation/*/report.json'
            'artifacts/script-mutation/*/report.md'
            'artifacts/script-mutation/*/report.html'
            'artifacts/script-mutation/*/psmutant.config.json'
            'artifacts/script-mutation/*/mutants.jsonl'
            'artifacts/script-mutation/*/worker.stdout.log'
            'artifacts/script-mutation/*/worker.stderr.log'
        )
        [string]$upload['with']['if-no-files-found']|Should -BeExactly 'error'
    }

    It 'deals the real configuration into sixteen batches of balanced duration, every module in exactly one' {
        $batches=@(Get-QuietScriptMutationBatches -Catalogue $targets -Selected $targets.Name -Count 16)
        ($batches.Name -join ',')|Should -BeExactly (@(1..16|ForEach-Object {'batch-{0:00}' -f $_}) -join ',')
        (@($batches|ForEach-Object {$_.Targets}|Sort-Object -CaseSensitive) -join ',')|Should -BeExactly (@($targets.Name|Sort-Object -CaseSensitive) -join ',')
        $minutes=@{};foreach($target in $targets){$minutes[$target.Name]=$target.Minutes}
        $loads=@($batches|ForEach-Object {($_.Targets|ForEach-Object {$minutes[$_]}|Measure-Object -Sum).Sum})
        $longest=($targets.Minutes|Measure-Object -Maximum).Maximum
        ($loads|Measure-Object -Maximum).Maximum|Should -BeLessOrEqual ([Math]::Max($longest,($loads|Measure-Object -Average).Average+1)) -Because 'no batch may wait for another one longer than a single target lasts'
    }

    It 'judges the modules with Windows-only lines on Windows too, in two batches' {
        $windows=@($targets|Where-Object {$_.Windows})
        ($windows.Name -join ',')|Should -BeExactly 'Common,EditorExtensions,Fix-WindowsDefender,Unblock-PowerShellHost'
        $batches=@(Get-QuietScriptMutationBatches -Catalogue $windows -Selected $windows.Name -Count 2 -Prefix windows)
        (@($batches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')|Should -BeExactly 'windows-01=Common;windows-02=EditorExtensions,Fix-WindowsDefender,Unblock-PowerShellHost'
    }

    It 'restores the newest seed artifact a run may trust and uploads its own, even after a failed campaign' {
        $job=$jobs['script-mutation']
        $campaign=@($job['steps']|Where-Object {$_['id'] -ceq 'script_mutation'})[0]
        @(& $uses $job 'actions/cache').Count|Should -Be 0 -Because 'GitHub evicts a cache of the repository once the image caches fill its 10 GiB'
        $name='serard-lab-quietly-script-mutation-seed-${{ runner.os }}-${{ matrix.batch.name }}'
        $select=@($job['steps']|Where-Object {$_['id'] -ceq 'seed'})
        $select.Count|Should -Be 1
        [string]$select[0]['if']|Should -BeExactly '${{ !inputs.script_mutation_no_input_cache && steps.reuse.outputs.reused != ''true'' }}' -Because 'a reused batch runs no mutant, so it needs no seed'
        [string]$select[0]['continue-on-error']|Should -BeExactly 'true' -Because 'a failed lookup only costs time: every mutant then runs'
        [string]$select[0]['run']|Should -BeExactly './scripts/Select-MutationSeed.ps1 -Repository $env:GITHUB_REPOSITORY -Name $env:SEED_NAME -RepositoryId ([long]$env:GITHUB_REPOSITORY_ID) -HeadRepositoryId ([long]$env:HEAD_REPOSITORY_ID) -Branch $env:HEAD_BRANCH -TrustedBranch $env:BASE_BRANCH,$env:DEFAULT_BRANCH -OutputPath $env:GITHUB_OUTPUT -Confirm:$false'
        $environment=$select[0]['env']
        (@($environment.Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'BASE_BRANCH,DEFAULT_BRANCH,GH_TOKEN,HEAD_BRANCH,HEAD_REPOSITORY_ID,SEED_NAME'
        [string]$environment['SEED_NAME']|Should -BeExactly $name
        [string]$environment['GH_TOKEN']|Should -BeExactly '${{ github.token }}'
        # The scopes in which the run could restore a cache: its own branch, the base branch and the default branch.
        [string]$environment['HEAD_REPOSITORY_ID']|Should -BeExactly '${{ github.event.pull_request.head.repo.id || github.repository_id }}'
        [string]$environment['HEAD_BRANCH']|Should -BeExactly '${{ github.head_ref || github.ref_name }}'
        [string]$environment['BASE_BRANCH']|Should -BeExactly '${{ github.base_ref }}'
        [string]$environment['DEFAULT_BRANCH']|Should -BeExactly '${{ github.event.repository.default_branch }}'
        $download=@(& $uses $job 'actions/download-artifact@')
        $download.Count|Should -Be 1
        [string]$download[0]['if']|Should -BeExactly '${{ steps.seed.outputs.run-id != '''' }}'
        [string]$download[0]['continue-on-error']|Should -BeExactly 'true'
        (@($download[0]['with'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'github-token,name,path,run-id'
        [string]$download[0]['with']['name']|Should -BeExactly $name -Because 'a name, unlike an artifact id, extracts the seed into the path itself'
        [string]$download[0]['with']['run-id']|Should -BeExactly '${{ steps.seed.outputs.run-id }}'
        [string]$download[0]['with']['github-token']|Should -BeExactly '${{ github.token }}'
        [string]$download[0]['with']['path']|Should -BeExactly '.cache/script-mutation' -Because 'the campaign reads its previous report there'
        $campaign['env']['SCRIPT_MUTATION_NO_INPUT_CACHE']|Should -BeExactly '${{ inputs.script_mutation_no_input_cache }}'
        $upload=@(& $uses $job 'actions/upload-artifact@'|Where-Object {[string]$_['with']['name'] -ceq $name})
        $upload.Count|Should -Be 1
        [string]$upload[0]['if']|Should -BeExactly 'always() && steps.script_mutation.outcome != '''' && steps.script_mutation.outcome != ''skipped''' -Because 'the driver writes only a complete report into the seed directory'
        [string]$upload[0]['if']|Should -Not -Match 'script_mutation_no_input_cache' -Because 'a refreshed report seeds the next run'
        [string]$upload[0]['with']['path']|Should -BeExactly '.cache/script-mutation'
        [string]$upload[0]['with']['include-hidden-files']|Should -BeExactly 'true' -Because 'upload-artifact leaves out what sits under a dot folder'
        [string]$upload[0]['with']['if-no-files-found']|Should -BeExactly 'ignore' -Because 'a batch stopped before its first complete report has no seed'
        [string]$upload[0]['with']['overwrite']|Should -BeExactly 'true' -Because 'a rerun replaces the seed of its run'
        [int]$upload[0]['with']['retention-days']|Should -Be 30
        (& $indexOf $job $select[0])|Should -BeLessThan (& $indexOf $job $download[0])
        (& $indexOf $job $download[0])|Should -BeLessThan (& $indexOf $job $campaign)
        (& $indexOf $job $upload[0])|Should -BeGreaterThan (& $indexOf $job $campaign)
        $bootstrap=@(& $uses $job './.github/actions/bootstrap')[0]
        (& $indexOf $job $bootstrap)|Should -BeLessThan (& $indexOf $job $select[0]) -Because 'the selection is a repository script'
    }

    It 'may read the artifacts of earlier runs, and nothing more' {
        $job=$jobs['script-mutation']
        (@($job['permissions'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'actions,contents'
        $job['permissions']['actions']|Should -BeExactly 'read'
        $job['permissions']['contents']|Should -BeExactly 'read'
        @($workflow['permissions'].Keys) -join ','|Should -BeExactly 'contents' -Because 'only the mutation batches read other runs'
    }

    It 'names its seed with the prefix the pull request cleanup deletes' {
        $seeds=[IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','lib','MutationSeeds.psm1'))
        $seeds|Should -Match ([regex]::Escape("`$artifact.Name.StartsWith('serard-lab-quietly-script-mutation-seed-',[StringComparison]::Ordinal)"))
        $names=@($jobs['script-mutation']['steps']|Where-Object {$_.ContainsKey('with') -and ([string]$_['with']['name']).Contains('-seed-')}|ForEach-Object {[string]$_['with']['name']})
        $names.Count|Should -Be 2
        foreach($value in $names){$value|Should -BeLike 'serard-lab-quietly-script-mutation-seed-*'}
    }

    It 'requires every module of this revision and attempt before accepting the campaign' {
        $complete=$jobs['script-mutation-complete']
        @($complete['needs'])|Should -Be @('script-selection','script-tests','script-tests-alpine','script-mutation')
        [string]$complete['if']|Should -BeExactly '${{ always() && !cancelled() && needs.script-selection.outputs.run_mutation != ''false'' }}' -Because 'a failed selection must still fail here'
        [string]@($complete['steps']|Where-Object {$_['env'] -and $_['env'].ContainsKey('MUTATION_TARGETS')})[0]['env']['MUTATION_TARGETS']|Should -BeExactly '${{ needs.script-selection.outputs.targets }}'
        [string]@($complete['steps']|Where-Object {$_['env'] -and $_['env'].ContainsKey('MUTATION_TARGETS')})[0]['env']['WINDOWS_MUTATION_TARGETS']|Should -BeExactly '${{ needs.script-selection.outputs.windows_targets }}'
        $linux,$windows=@(& $uses $complete 'actions/download-artifact@')
        [string]$linux['with']['pattern']|Should -BeExactly 'serard-lab-quietly-script-mutation-${{ github.sha }}-batch-*-attempt${{ github.run_attempt }}'
        [string]$linux['with']['path']|Should -BeExactly 'artifacts/script-mutation-shards/linux'
        $linux.ContainsKey('if')|Should -BeFalse
        [string]$windows['with']['pattern']|Should -BeExactly 'serard-lab-quietly-script-mutation-${{ github.sha }}-windows-*-attempt${{ github.run_attempt }}'
        [string]$windows['with']['path']|Should -BeExactly 'artifacts/script-mutation-shards/windows'
        [string]$windows['if']|Should -BeExactly 'needs.script-selection.outputs.windows_targets != ''[]''' -Because 'a selection without Windows module has no such batch'
        $upload=@($jobs['script-mutation']['steps']|Where-Object {([string]$_['uses']).StartsWith('actions/upload-artifact@',[StringComparison]::Ordinal)})[0]
        [string]$upload['with']['name']|Should -BeExactly 'serard-lab-quietly-script-mutation-${{ github.sha }}-${{ matrix.batch.name }}-attempt${{ github.run_attempt }}'
        $commands=& $runs $complete
        $commands|Should -Match ([regex]::Escape('$env:SHARD_RESULT -ceq ''skipped'' -and $env:COMPLETE_REUSE -ceq ''true'''))
    }

    It 'verifies the batches of each host apart when the Windows modules are <Windows>' -ForEach @(
        @{Windows='["Common","Fix-WindowsDefender"]';Calls=@('./artifacts/script-mutation-shards/linux|Common,RunLog|./artifacts/script-mutation-complete/receipt.json','./artifacts/script-mutation-shards/windows|Common,Fix-WindowsDefender|./artifacts/script-mutation-complete/windows-receipt.json')}
        @{Windows='["Common"]';Calls=@('./artifacts/script-mutation-shards/linux|Common,RunLog|./artifacts/script-mutation-complete/receipt.json','./artifacts/script-mutation-shards/windows|Common|./artifacts/script-mutation-complete/windows-receipt.json')}
        @{Windows='[]';Calls=@('./artifacts/script-mutation-shards/linux|Common,RunLog|./artifacts/script-mutation-complete/receipt.json')}
    ) {
        $step=@($jobs['script-mutation-complete']['steps']|Where-Object {$_['env'] -and $_['env'].ContainsKey('MUTATION_TARGETS')})[0]
        # A checkout whose assertion is a double that prints what it was asked.
        $checkout=[IO.Path]::Combine($TestDrive,'checkout-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($checkout,'scripts','Assert-ScriptMutationShards.ps1')) '[CmdletBinding(SupportsShouldProcess)]param([string]$ReportRoot,[string]$OutputPath,[string[]]$Target) "CALL $ReportRoot|$($Target -join '','')|$OutputPath"'
        $values=@{SHARD_RESULT='success';MUTATION_TARGETS='["Common","RunLog"]';WINDOWS_MUTATION_TARGETS=$Windows}
        $run=& $runStep $step $checkout $values
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        @($run.Output.Split("`n")|ForEach-Object {$_.Trim()}|Where-Object {$_.StartsWith('CALL ')}|ForEach-Object {$_.Substring(5)})|Should -Be $Calls
        $values.SHARD_RESULT='skipped'
        $values.COMPLETE_REUSE='false'
        (& $runStep $step $checkout $values).ExitCode|Should -Not -Be 0
        $values.COMPLETE_REUSE='true'
        (& $runStep $step $checkout $values).ExitCode|Should -Be 0
        $values.SHARD_RESULT='failure'
        $failed=& $runStep $step $checkout $values
        $failed.ExitCode|Should -Not -Be 0
        $failed.Output|Should -Not -Match 'CALL' -Because 'a failed batch of either host stops the gate first'
    }
}

Describe 'tooling-ci.yml results' {
    It 'reports the script jobs through the existing functional, mutation and completion results' {
        $needs=@($jobs['results']['needs'])
        foreach($name in 'script-tests','script-tests-alpine','script-mutation','script-mutation-complete'){$needs|Should -Contain $name}
        foreach($name in 'run-profiles-mutation','mutation-complete'){$jobs.ContainsKey($name)|Should -BeFalse -Because 'PSMutant mutates the run-profile libraries with the other scripts'}
        [string]$jobs['results']['if']|Should -BeExactly '${{ always() }}'
        (& $runs $jobs['results'])|Should -Match ([regex]::Escape('./scripts/Write-ToolingResults.ps1 -NeedsJson $env:TOOLING_NEEDS'))
    }
}

Describe 'Campaign report artifacts' {
    It 'renders the <Kind> report after the campaign and before upload, even on failure' -ForEach @(
        @{JobName='script-mutation'; StepId='script_mutation'; Kind='ScriptMutation'; ArtifactPath='artifacts/script-mutation/*/report.html'}
        @{JobName='component'; StepId='campaign'; Kind='Component'; ArtifactPath='artifacts/component'}
    ) {
        $job=if($Kind -ceq 'Component'){
            $path=[IO.Path]::Combine($root,'.github','workflows','workspace-component-ci.yml')
            $component=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build().Deserialize([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8))
            $component['jobs'][$JobName]
        }else{$jobs[$JobName]}
        $campaign=@($job['steps']|Where-Object {$_['id'] -ceq $StepId})[0]
        $render=@($job['steps']|Where-Object {([string]$_['run']).Contains('./scripts/Export-CampaignReport.ps1')})[0]
        $upload=@(& $uses $job 'actions/upload-artifact@')[0]
        (& $indexOf $job $campaign)|Should -BeLessThan (& $indexOf $job $render)
        (& $indexOf $job $render)|Should -BeLessThan (& $indexOf $job $upload)
        [string]$render['if']|Should -Match '^always\(\)'
        [string]$upload['if']|Should -Match '^always\(\)'
        [string]$render['env']['CAMPAIGN_OUTCOME']|Should -BeExactly ('${{ steps.'+$StepId+'.outcome }}')
        [string]$render['run']|Should -Match ([regex]::Escape('-Kind '+$Kind))
        [string]$render['run']|Should -Match ([regex]::Escape('-SummaryPath $env:GITHUB_STEP_SUMMARY'))
        ([string]$upload['with']['path']).Split("`n")|Should -Contain $ArtifactPath
    }
}

Describe 'tooling-ci.yml jobs' {
    It 'runs no private Tooling or Distribution suite' {
        $jobs.ContainsKey('tooling')|Should -BeFalse
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','tooling-ci.yml'))|Should -Not -Match '-Suite (Tooling|Distribution)\b'
    }
}

Describe 'tooling-ci.yml result reuse' {
    It 'decides reuse in <Job> only when asked, before the NuGet cache, and records only what ran' -ForEach @(
        @{Job='script-tests';Kind='script-tests';Recorded='always() && inputs.reuse_results && steps.script_tests.outcome != '''' && steps.script_tests.outcome != ''skipped'''}
        @{Job='script-tests-alpine';Kind='script-tests';Recorded='always() && inputs.reuse_results && steps.script_tests.outcome != '''' && steps.script_tests.outcome != ''skipped'''}
    ) {
        $steps=@($jobs[$Job]['steps'])
        $use=@(& $uses $jobs[$Job] './.github/actions/result-cache-use')
        $use.Count|Should -Be 1
        [string]$use[0]['id']|Should -BeExactly 'reuse'
        [string]$use[0]['if']|Should -BeExactly 'inputs.reuse_results'
        [string]$use[0]['with']['kind']|Should -BeExactly $Kind
        [string]$use[0]['with']['receipt-artifact']|Should -BeLike 'serard-lab-quietly-result-reuse-tooling-*-${{ github.sha }}-attempt${{ github.run_attempt }}'
        $save=@(& $uses $jobs[$Job] './.github/actions/result-cache-save')
        $save.Count|Should -Be 1
        [string]$save[0]['if']|Should -BeExactly $Recorded
        foreach($field in 'kind','job','subject','context'){[string]$save[0]['with'][$field]|Should -BeExactly ([string]$use[0]['with'][$field]) -Because $field}
        $at=& $indexOf $jobs[$Job] $use[0]
        foreach($nuget in @(& $uses $jobs[$Job] './.github/actions/cache-nuget')){(& $indexOf $jobs[$Job] $nuget)|Should -BeGreaterThan $at}
        $run=@($steps|Where-Object {$_['id'] -ceq 'script_tests'})
        $run.Count|Should -Be 1
        [string]$run[0]['if']|Should -BeLike "*steps.reuse.outputs.reused != 'true'*"
    }

    It 'reuses a script mutation batch as a whole, under the name its own report would have, and records only a batch that passed' {
        $job=$jobs['script-mutation']
        $steps=@($job['steps'])
        [string]$job['env']['QUIETLY_RESULT_CONTEXT']|Should -BeExactly '${{ format(''{{"job":"script-mutation","batch":{0},"parallel":{1}}}'', toJson(matrix.batch.name), toJson(inputs.mutation_parallel)) }}' -Because 'the batch and the worker mode are all a result depends on besides the tree and the runner image'
        $use=@(& $uses $job './.github/actions/result-cache-use')
        $use.Count|Should -Be 1
        [string]$use[0]['id']|Should -BeExactly 'reuse'
        [string]$use[0]['if']|Should -BeExactly 'inputs.reuse_results && !inputs.script_mutation_no_input_cache' -Because 'a refresh of the mutation cache runs every mutant'
        (@($use[0]['with'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'context,evidence-artifact,evidence-directory,job,kind,receipt-artifact,subject' -Because 'the batch of a matrix row is an object, which a context cannot hold'
        [string]$use[0]['with']['kind']|Should -BeExactly 'script-mutation'
        [string]$use[0]['with']['job']|Should -BeExactly 'script-mutation-${{ matrix.batch.name }}'
        [string]$use[0]['with']['subject']|Should -BeExactly '${{ toJson(matrix.batch.targets) }}'
        [string]$use[0]['with']['context']|Should -BeExactly '${{ env.QUIETLY_RESULT_CONTEXT }}'
        [string]$use[0]['with']['evidence-directory']|Should -BeExactly 'artifacts/reused-evidence'
        [string]$use[0]['with']['receipt-artifact']|Should -BeExactly 'serard-lab-quietly-result-reuse-tooling-script-mutation-${{ matrix.batch.name }}-${{ github.sha }}-attempt${{ github.run_attempt }}'
        # script-mutation-complete reads the batches by this name, whether a batch ran or reused its report.
        $report=@(& $uses $job 'actions/upload-artifact@')[0]
        [string]$use[0]['with']['evidence-artifact']|Should -BeExactly ([string]$report['with']['name'])
        $save=@(& $uses $job './.github/actions/result-cache-save')
        $save.Count|Should -Be 1
        [string]$save[0]['if']|Should -BeExactly "success() && inputs.reuse_results && steps.reuse.outputs.reused != 'true'"
        [string]$save[0]['with']['evidence-directory']|Should -BeExactly 'artifacts/script-mutation/${{ matrix.batch.name }}' -Because 'the run directory of the batch holds the result that script-mutation-complete reads'
        foreach($field in 'kind','job','subject','context'){[string]$save[0]['with'][$field]|Should -BeExactly ([string]$use[0]['with'][$field]) -Because $field}
        $at=& $indexOf $job $use[0]
        $bootstrap=@(& $uses $job './.github/actions/bootstrap')[0]
        (& $indexOf $job $bootstrap)|Should -BeLessThan $at -Because 'the decision is a repository script'
        $campaign=@($steps|Where-Object {$_['id'] -ceq 'script_mutation'})[0]
        (& $indexOf $job $campaign)|Should -BeLessThan (& $indexOf $job $save[0])
        (& $indexOf $job $save[0])|Should -BeLessThan (& $indexOf $job $report) -Because 'the matrix entry is written beside the successful result before the artifact is packed'
        # Every later step that prepares a tool, finds a seed or runs the campaign is skipped for a reused batch.
        $guarded=@($steps[($at+1)..($steps.Count-1)]|Where-Object {([string]$_['run']+[string]$_['uses']+[string]$_['id']) -cmatch 'cache-test-tools|Initialize-TestTools|Restore-CoreResources|Select-MutationSeed|script_mutation'})
        $guarded.Count|Should -Be 5
        foreach($step in $guarded){[string]$step['if']|Should -BeLike "*steps.reuse.outputs.reused != 'true'*" -Because ([string]$step['name']+[string]$step['uses'])}
        # The steps after the campaign follow its outcome, which is skipped with it.
        foreach($step in @($steps|Where-Object {[string]$_['if'] -clike 'always()*'})){[string]$step['if']|Should -BeLike "*steps.script_mutation.outcome != 'skipped'*"}
    }

    It 'records the green script test files from the report of each host' {
        [string]@(& $uses $jobs['script-tests'] './.github/actions/result-cache-save')[0]['with']['report-path']|Should -BeExactly 'artifacts/script-tests/report.json'
        [string]@(& $uses $jobs['script-tests-alpine'] './.github/actions/result-cache-save')[0]['with']['report-path']|Should -BeExactly 'artifacts/script-tests/guest/report.json'
        [string]$jobs['script-tests-alpine']['env']['QUIETLY_RESULT_CONTEXT']|Should -BeLike ('*"image":"'+[string]$jobs['script-tests-alpine']['env']['SCRIPTS_TESTS_IMAGE']+'"*')
    }
}
