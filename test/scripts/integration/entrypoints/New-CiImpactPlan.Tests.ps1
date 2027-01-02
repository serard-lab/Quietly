#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeDiscovery {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-QuietTestLibrary -Name CiCompanions
    $companionCases=@((Read-QuietCiCompanions -WorkspaceRoot (Get-QuietTestWorkspaceRoot)).Companions.Keys|ForEach-Object {@{Companion=$_}})
}

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-QuietTestLibrary -Name CiCompanions
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'New-CiImpactPlan.ps1')
    $commitEntry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Commit-Workspace.ps1')
    $repository=Get-QuietTestWorkspaceRoot
    $yaml='src/Core/src/Quietly/resources/yaml/YamlDotNet.dll'
    $git={param([string[]]$Arguments)
        $output=& git -C $workspace @Arguments 2>&1
        if($LASTEXITCODE){throw ('git '+($Arguments -join ' ')+': '+($output -join "`n"))}
        ($output -join "`n").Trim()
    }
    # The fixture is the working tree of this repository (tracked and new files) committed into a fresh repository,
    # so it runs on shallow CI checkouts and covers the catalogue under review, not the last commit.
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    $listed=& git -C $repository ls-files -z --cached --others --exclude-standard
    if($LASTEXITCODE){throw 'git ls-files failed'}
    foreach($relative in @(($listed -join '').Split([char]0,[StringSplitOptions]::RemoveEmptyEntries)|Sort-Object -Unique)){
        $source=[IO.Path]::Combine($repository,$relative)
        if(![IO.File]::Exists($source)){continue}
        $target=[IO.Path]::Combine($workspace,$relative)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy($source,$target)
    }
    $null=& $git @('init','-q','-b','develop')
    # Child commit commands inherit this repository-local fixture configuration.
    $null=& $git @('config','--local','user.name','quiet-test')
    $null=& $git @('config','--local','user.email','quiet-test@invalid')
    $null=& $git @('config','--local','core.autocrlf','false')
    $null=& $git @('config','--local','commit.gpgsign','false')
    # The fixture lives under the run's own temporary directory, deep enough for Windows paths past 260 characters.
    $null=& $git @('config','--local','core.longpaths','true')
    $null=& $git @('add','-A')
    # The production repository tracks this lock inside the ignored resources directory.
    $null=& $git @('add','-f','--','src/Core/src/Quietly/resources/dependencies.lock.json')
    $null=& $git @('commit','-q','-m','base')
    $baseRevision=& $git @('rev-parse','HEAD')
    # The pinned YAML parser is a restored, ignored resource; copy it so the child never restores from the network.
    $parser=[IO.Path]::Combine($workspace,$yaml)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($parser))
    [IO.File]::Copy([IO.Path]::Combine($repository,$yaml),$parser)
    $catalogue=Read-QuietCiCompanions -WorkspaceRoot $workspace
    $dependents={param([string]$Name)
        $found=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        $queue=[Collections.Generic.Queue[string]]::new();$queue.Enqueue($Name)
        while($queue.Count){
            $current=$queue.Dequeue()
            foreach($companion in $catalogue.Companions.Values){
                if(@($companion.requires) -ccontains $current -and $found.Add($companion.Name)){$queue.Enqueue($companion.Name)}
            }
        }
        [string[]]@($found)
    }
    $commit={param([string]$Path)
        $null=& $git @('checkout','-q','--detach',$baseRevision)
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,$Path)) "# impact fixture`n"
        $null=& $git @('add','--',$Path)
        $null=& $git @('commit','-q','-m',('touch '+$Path))
        & $git @('rev-parse','HEAD')
    }
    $plan={param([string]$Revision,[string[]]$Extra=@(),[string]$Trigger='push')
        $outputPath=[IO.Path]::Combine($TestDrive,'output-'+[guid]::NewGuid().ToString('N')+'.txt')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$Revision,'-Event',$Trigger,'-OutputPath',$outputPath)+$Extra) -Environment @{GITHUB_STEP_SUMMARY=''} -TimeoutSeconds 300
        $values=[ordered]@{}
        if([IO.File]::Exists($outputPath)){
            foreach($line in [IO.File]::ReadAllLines($outputPath)){$index=$line.IndexOf('=');$values[$line.Substring(0,$index)]=$line.Substring($index+1)}
        }
        [pscustomobject]@{Run=$run;Values=$values;OutputPath=$outputPath}
    }
    $suites={param($Values)[string[]]@(($Values['matrix']|ConvertFrom-Json).include|ForEach-Object {$_.suite}|Sort-Object -CaseSensitive)}
    $images={param($Values)[string[]]@(($Values['image_suites']|ConvertFrom-Json)|Sort-Object -CaseSensitive)}
    $smokes={param($Values)[string[]]@(($Values['smoke_suites']|ConvertFrom-Json)|Sort-Object -CaseSensitive)}
    $commitPlanDriver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'commit-plan-driver.ps1')) @'
param($Entry,$Workspace,[switch]$Preview,[string]$PlanPath,[switch]$Watch,[switch]$MergePullRequest,
    [switch]$AllChanges,[switch]$WorkflowDocs)
$arguments = @{
    WorkspaceRoot = $Workspace
    Message = 'Exercise the commit plan contract'
    NoAll = !$AllChanges
    WhatIf = $Preview
    Confirm = $false
    Watch = $Watch
    MergePullRequest = $MergePullRequest
    NoCommitFileSnifferWarning = $true
    NoScriptDocDriftWarning = $true
    SkipCheck = @('WorkspaceSolutions','CompanionWorkflows','ScriptLayout','PowerShellSources','PowerShellStrictness','TestCaseMetadata',
        'ScriptsReadme','GitHubWorkflowDocs','ScriptShouldProcess','ScriptAnalyzer','ScriptsInventory',
        'Resources','ScriptContracts','AgentInstructions','DevWorkflowDocs','DocsCredits','Credits')
}
if ($WorkflowDocs) { $arguments.SkipCheck = @($arguments.SkipCheck | Where-Object { $_ -cne 'GitHubWorkflowDocs' }) }
if ($PlanPath) { $arguments.CiPlanPath = $PlanPath }
& $Entry @arguments
'@
}

AfterAll {
    # Git writes its objects read-only on Windows; clear the flag so TestDrive can be removed.
    if($workspace -and [IO.Directory]::Exists($workspace)){
        foreach($file in [IO.Directory]::EnumerateFiles($workspace,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
    }
}

Describe 'New-CiImpactPlan.ps1' {
    It 'regenerates workflow Mermaid documentation before staging <Change>' -ForEach @(
        @{Change='an untracked script'; IsWorkflow=$false},
        @{Change='a staged workflow'; IsWorkflow=$true}
    ) {
        $parent = & $commit 'docs/README-before-workflow-sync-fixture.md'
        $contract = 'docs/ci/github/script-preview-psgallery.md'
        $index = 'docs/ci/github/README.md'
        $map = 'docs/README-github-workflows-diagrams.md'
        $contractPath = [IO.Path]::Combine($workspace,$contract)
        $original = Get-Content -LiteralPath $contractPath -Raw -Encoding utf8
        $stale = $original -creplace '(?s)(<!-- workflow-generated:begin -->).*?(<!-- workflow-generated:end -->)', '$1 stale workflow graph $2'
        $utf8 = [Text.UTF8Encoding]::new($false)
        if ($IsWorkflow) {
            $source = '.github/workflows/preview-psgallery.yml'
            $sourcePath = [IO.Path]::Combine($workspace,$source)
            [IO.File]::AppendAllText($sourcePath,"`n  mermaid-regression-job:`n    runs-on: ubuntu-latest`n    steps:`n      - run: echo fixture`n",$utf8)
            $receipt = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash
            $stale = $stale -creplace '(?m)(<!-- workflow-source-sha256: )[0-9A-F]{64}',('${1}'+$receipt)
            $null = & $git @('add','--',$source)
        } else {
            $null = New-QuietTestFile ([IO.Path]::Combine($workspace,'scripts/Get-MermaidRegression.ps1')) '# Script change'
        }
        [IO.File]::WriteAllText($contractPath,$stale,$utf8)
        $null = New-QuietTestFile ([IO.Path]::Combine($workspace,$index)) 'stale workflow index'
        $null = New-QuietTestFile ([IO.Path]::Combine($workspace,$map)) 'stale workflow map'

        $paths = @($contract,$index,$map,'.git/index') | ForEach-Object { [IO.Path]::Combine($workspace,$_) }
        $hashes = (Get-FileHash -LiteralPath $paths).Hash
        $arguments = @($commitEntry,$workspace,'-AllChanges','-WorkflowDocs')
        $preview = Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList ($arguments+@('-Preview')) -TimeoutSeconds 300
        $preview.ExitCode | Should -Be 0 -Because ($preview.Output+$preview.Error)
        $preview.Output | Should -Match 'Summary: GitHubWorkflowDocs = Preview'
        (& $git @('rev-parse','HEAD')) | Should -BeExactly $parent
        (Get-FileHash -LiteralPath $paths).Hash | Should -Be $hashes

        $run = Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList $arguments -TimeoutSeconds 300
        $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
        (& $git @('rev-parse','HEAD^')) | Should -BeExactly $parent
        (& $git @('show',"HEAD:$contract")) | Should -Match 'flowchart TD'
        (& $git @('show',"HEAD:$index")) | Should -Match '\[preview-psgallery\.yml\]'
        (& $git @('show',"HEAD:$map")) | Should -Match 'Triggers and calls between workflows'
        if ($IsWorkflow) {
            (& $git @('show',"HEAD:$contract")) | Should -Match 'mermaid-regression-job'
            (& $git @('show',"HEAD:$map")) | Should -Match 'mermaid-regression-job'
        }
        (& $git @('status','--porcelain')) | Should -BeNullOrEmpty
    }

    It 'keeps layout enabled when ReadyToRun is checked on a scripts-only pull request' {
        $revision=& $commit 'test/scripts/unit/lib/ImpactFixture.Tests.ps1'
        $root=Get-QuietTestWorkspaceRoot
        $description=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github/pull_request_template.md'),[Text.Encoding]::UTF8)
        $description=$description -creplace '(?m)^- \[ \](?=[^\r\n]*<!-- ci:readytorun -->\r?$)','- [x]'
        $output=[IO.Path]::Combine($TestDrive,'checklist-plan.txt')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @(
            '-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$revision,'-PullRequestBody',$description,'-OutputPath',$output
        ) -Environment @{GITHUB_STEP_SUMMARY=''}
        $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
        $values=[IO.File]::ReadAllLines($output,[Text.Encoding]::UTF8)
        $values | Should -Contain 'tooling_scope=scripts'
        $values | Should -Contain 'run_products=false'
        $values | Should -Contain 'run_readytorun=true'
        $values | Should -Contain 'pr_ci_options=["readytorun"]'
    }

    It 'writes a standalone Markdown plan to a path relative to the checkout and honors preview' {
        $revision=& $commit 'docs/README-standalone-plan-fixture.md'
        $relative='.artifacts/standalone-plan.md'
        $markdown=[IO.Path]::Combine($workspace,$relative)
        $arguments=@('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$revision,'-MarkdownPath',$relative)
        $preview=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList ($arguments+@('-WhatIf'))
        $preview.ExitCode | Should -Be 0
        [IO.File]::Exists($markdown) | Should -BeFalse
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $arguments
        $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
        $text=Get-Content -LiteralPath $markdown -Raw -Encoding utf8
        $text | Should -Match ([regex]::Escape("Base: $baseRevision; candidate: $revision."))
        $text | Should -Match 'Tooling: none\.'
        $text | Should -Match 'Script test files: 0\.'
    }

    It 'generates the default plan from the new commit and ignores unstaged changes to a selected test' {
        $parent=& $commit 'docs/README-before-plan-fixture.md'
        $null=& $git @('update-ref','refs/remotes/origin/develop',$baseRevision)
        $path='test/scripts/unit/PlanCommitFixture.Tests.ps1'
        $file=New-QuietTestFile ([IO.Path]::Combine($workspace,$path)) "Describe 'commit plan fixture' { }`n"
        $null=& $git @('add','--',$path)
        Add-Content -LiteralPath $file -Encoding utf8 -Value '#ScriptsImpact: RequiresBuild'
        try {
            $run=Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList @($commitEntry,$workspace) -TimeoutSeconds 300
            $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
            $revision=& $git @('rev-parse','HEAD')
            $revision | Should -Not -BeExactly $parent
            (& $git @('rev-parse','HEAD^')) | Should -BeExactly $parent
            $markdown=[IO.Path]::Combine($workspace,'artifacts','plan.md')
            $run.Output | Should -Match ([regex]::Escape($markdown))
            [IO.File]::Exists($markdown) | Should -BeTrue -Because ($run.Output+$run.Error)
            $text=Get-Content -LiteralPath $markdown -Raw -Encoding utf8
            $text | Should -Match ([regex]::Escape("Base: $baseRevision; candidate: $revision."))
            $text | Should -Match ([regex]::Escape($path))
            $text | Should -Match 'Script tests require a Core/Git build: False\.'
            (& $git @('status','--porcelain')) | Should -BeExactly ('M '+$path)
        } finally {
            $null=& $git @('restore','--worktree','--',$path)
        }
    }

    It 'writes an overridden destination only after a commit succeeds' {
        $parent=& $commit 'docs/README-before-custom-plan-fixture.md'
        $null=& $git @('update-ref','-d','refs/remotes/origin/develop')
        $path='.artifacts/custom-commit-plan.md'
        $markdown=[IO.Path]::Combine($workspace,$path)
        $arguments=@($commitEntry,$workspace,'-PlanPath',$path)
        $failed=Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList $arguments
        $failed.ExitCode | Should -Not -Be 0
        ($failed.Output+$failed.Error) | Should -Match 'CommitWorkspaceNothingStaged'
        [IO.File]::Exists($markdown) | Should -BeFalse

        $change='docs/README-custom-plan-fixture.md'
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,$change)) "# custom plan fixture`n"
        $null=& $git @('add','--',$change)
        $preview=Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList ($arguments+@('-Preview','-Watch','-MergePullRequest')) -TimeoutSeconds 300
        $preview.ExitCode | Should -Be 0 -Because ($preview.Output+$preview.Error)
        (& $git @('rev-parse','HEAD')) | Should -BeExactly $parent
        (& $git @('diff','--cached','--name-only')) | Should -BeExactly $change
        [IO.File]::Exists($markdown) | Should -BeFalse

        $run=Invoke-QuietTestScript -ScriptPath $commitPlanDriver -ArgumentList $arguments -TimeoutSeconds 300
        $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
        $revision=& $git @('rev-parse','HEAD')
        $revision | Should -Not -BeExactly $parent
        [IO.File]::Exists($markdown) | Should -BeTrue -Because ($run.Output+$run.Error)
        (Get-Content -LiteralPath $markdown -Raw -Encoding utf8) | Should -Match ([regex]::Escape("Base: $parent; candidate: $revision."))
    }

    It 'returns the same plan with a null or omitted output path without writing reports' {
        $revision=& $commit 'docs/README-impact-object.md'
        $driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'read-plan-object.ps1')) @'
param($Entry,$Workspace,$Base,$Revision,$Mode,$OutputPath)
$arguments=@{WorkspaceRoot=$Workspace;Base=$Base;Revision=$Revision;AsObject=$true}
if($Mode -ceq 'Null'){$arguments.OutputPath=$null}
if($Mode -ceq 'File'){$arguments.OutputPath=$OutputPath}
$plan=@(& $Entry @arguments)
ConvertTo-Json -InputObject $plan -Depth 10 -Compress
'@
        $summary=[IO.Path]::Combine($TestDrive,'object-step-summary.md')
        $outputPath=[IO.Path]::Combine($TestDrive,'object-plan.txt')
        $reportPath=[IO.Path]::Combine($workspace,'artifacts','ci-plan','plan.json')
        $markdownPath=[IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md')
        $readReports={
            foreach($path in $reportPath,$markdownPath){
                if([IO.File]::Exists($path)){[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)}
            }
        }
        $before=ConvertTo-Json -InputObject @(& $readReports) -Compress
        $plans=@(foreach($mode in 'Omitted','Null','File'){
            $run=Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @($entry,$workspace,$baseRevision,$revision,$mode,$outputPath) -Environment @{GITHUB_STEP_SUMMARY=$summary}
            $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
            if($mode -cne 'File'){
                [IO.File]::Exists($outputPath) | Should -BeFalse
                [IO.File]::Exists($summary) | Should -BeFalse
                (ConvertTo-Json -InputObject @(& $readReports) -Compress) | Should -BeExactly $before
            }
            $observed=ConvertFrom-Json -InputObject $run.Output -NoEnumerate
            @($observed).Count | Should -Be 1
            $observed[0].ChangedPaths | Should -Be @('docs/README-impact-object.md')
            $observed[0].ToolingScope | Should -BeExactly 'none'
            $run.Output
        })
        $plans[0] | Should -BeExactly $plans[2]
        $plans[1] | Should -BeExactly $plans[2]
        [IO.File]::Exists($outputPath) | Should -BeTrue
        [IO.File]::Exists($summary) | Should -BeTrue
        [IO.File]::Exists($reportPath) | Should -BeTrue
        [IO.File]::Exists($markdownPath) | Should -BeTrue
    }

    It 'requires an output path for the existing file mode' {
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$baseRevision)
        $run.ExitCode | Should -Not -Be 0
        ($run.Output+$run.Error) | Should -Match 'CiImpactOutputPathRequired'
    }

    It 'returns YAML with typed fields and leaves explicit job outputs in GitHub format' {
        # A companion source change: script changes add a script-test selection this test does not read.
        $path='src/Core/src/Quietly/Private/YamlPreviewFixture.ps1'
        $revision=& $commit $path
        $summary=[IO.Path]::Combine($TestDrive,'yaml-step-summary.md')
        $outputPath=[IO.Path]::Combine($TestDrive,'yaml-job-outputs.txt')
        $arguments=@('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$revision,'-AsYaml')
        $yaml=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $arguments -Environment @{GITHUB_STEP_SUMMARY=$summary}
        $yaml.ExitCode | Should -Be 0 -Because ($yaml.Output+$yaml.Error)
        $parsed=[YamlDotNet.Serialization.DeserializerBuilder]::new().WithAttemptingUnquotedStringTypeDeserialization().Build().Deserialize($yaml.Output)
        $parsed['ToolingScope'] | Should -BeExactly 'none'
        $parsed['RunProducts'] | Should -BeOfType [bool]
        $parsed['RunProducts'] | Should -BeTrue
        $parsed['ChangedPaths'] | Should -Be @($path)
        $parsed['Reasons'][0]['Action'] | Should -BeExactly 'full'
        [IO.File]::Exists($summary) | Should -BeFalse

        $file=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList ($arguments+@('-OutputPath',$outputPath)) -Environment @{GITHUB_STEP_SUMMARY=$summary}
        $file.ExitCode | Should -Be 0 -Because ($file.Output+$file.Error)
        $file.Output | Should -BeExactly $yaml.Output
        [IO.File]::ReadAllText($outputPath,[Text.Encoding]::UTF8) | Should -Match '(?m)^tooling_scope=none$'
        [IO.File]::Exists($summary) | Should -BeTrue
    }

    It 'rejects simultaneous object and YAML output formats' {
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$baseRevision,'-AsObject','-AsYaml')
        $run.ExitCode | Should -Not -Be 0
        ($run.Output+$run.Error) | Should -Match 'CiImpactOutputFormatConflict'
    }

    It 'previews staged, unstaged and untracked paths while respecting Git ignore rules' {
        $null=& $git @('checkout','-q','--detach',$baseRevision)
        $staged='test/scripts/unit/LocalStaged.Tests.ps1'
        $unstaged='docs/README.md'
        $untracked='test/scripts/unit/LocalUntracked.Tests.ps1'
        $ignored='docs/roadmaps/local-impact.md'
        foreach($path in $staged,$untracked,$ignored){
            $null=New-QuietTestFile ([IO.Path]::Combine($workspace,$path)) '# local impact fixture'
        }
        $null=& $git @('add','--',$staged)
        [IO.File]::AppendAllText([IO.Path]::Combine($workspace,$unstaged),"`n<!-- local impact fixture -->`n",[Text.UTF8Encoding]::new($false))
        try{
            $outputPath=[IO.Path]::Combine($TestDrive,'working-tree-output.txt')
            $before=& $git @('status','--porcelain=v1','--untracked-files=all')
            $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-WorkingTree','-OutputPath',$outputPath) -TimeoutSeconds 300
            $run.ExitCode | Should -Be 0 -Because ($run.Output+$run.Error)
            $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','plan.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json
            $report.Revision | Should -BeExactly 'working-tree'
            @($report.Plan.ChangedPaths | Sort-Object) -join ',' | Should -BeExactly "$unstaged,$staged,$untracked"
            $report.Plan.ToolingScope | Should -BeExactly 'scripts'
            $report.Plan.RunScriptTooling | Should -BeTrue
            $report.Plan.RunProducts | Should -BeFalse
            $report.Plan.ScriptTestsRequireBuild | Should -BeFalse
            $report.Plan.ScriptTests | Should -Contain 'unit/LocalStaged.Tests.ps1'
            $report.Plan.ScriptTests | Should -Contain 'unit/LocalUntracked.Tests.ps1'
            (& $git @('status','--porcelain=v1','--untracked-files=all')) | Should -BeExactly $before
        }finally{
            $null=& $git @('reset','-q','HEAD','--',$staged)
            $null=& $git @('restore','--',$unstaged)
            foreach($path in $staged,$untracked,$ignored){[IO.File]::Delete([IO.Path]::Combine($workspace,$path))}
        }
    }

    It 'selects exactly <Companion> when only its sources change, and smokes its dependents' -ForEach $companionCases {
        $source="src/$Companion/src/$(if($Companion -ceq 'Core'){'Quietly'}else{"Quietly.$Companion"})/Private/ImpactFixture.ps1"
        $observed=& $plan (& $commit $source)
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        (& $suites $observed.Values) -join ','|Should -BeExactly $Companion
        (& $images $observed.Values) -join ','|Should -BeExactly $Companion -Because 'the warm-up job prepares exactly the qualified suites'
        $expectedSmokes=[string[]](& $dependents $Companion)
        (& $smokes $observed.Values) -join ','|Should -BeExactly ($expectedSmokes -join ',')
        $observed.Values['suite']|Should -BeExactly $Companion
        $observed.Values['run_products']|Should -BeExactly 'true'
        $observed.Values['run_tooling']|Should -BeExactly 'false'
        $observed.Values['run_smokes']|Should -BeExactly $(if($expectedSmokes.Count){'true'}else{'false'})
        $observed.Values['tooling_scope']|Should -BeExactly 'none'
        $observed.Values['script_tests']|Should -BeExactly '[]'
        $observed.Values['script_mutation_targets']|Should -BeExactly '[]'
        $row=($observed.Values['matrix']|ConvertFrom-Json).include[0]
        $row.solution_path|Should -BeExactly "src/$Companion/$Companion.slnx"
        $row.test_path|Should -BeExactly "src/$Companion/test"
    }

    It 'selects nothing for a documentation-only change' {
        $observed=& $plan (& $commit 'docs/README-impact-fixture.md')
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['suite']|Should -BeExactly 'None'
        $observed.Values['run_products']|Should -BeExactly 'false'
        $observed.Values['run_tooling']|Should -BeExactly 'false'
        $observed.Values['run_smokes']|Should -BeExactly 'false'
        $observed.Values['tooling_scope']|Should -BeExactly 'none'
        @(& $suites $observed.Values).Count|Should -Be 0
        @(& $images $observed.Values).Count|Should -Be 0
    }

    It 'keeps the same CI job selection when a companion commit also changes .gitignore' {
        $sourceRevision=& $commit 'src/Core/src/Quietly/Private/IgnoreFixture.ps1'
        $withoutIgnore=& $plan $sourceRevision
        $withoutIgnore.Run.ExitCode|Should -Be 0 -Because ($withoutIgnore.Run.Output+$withoutIgnore.Run.Error)
        $withoutIgnore.Values['suite']|Should -BeExactly 'Core'
        $withoutIgnore.Values['tooling_scope']|Should -BeExactly 'none'

        Add-Content -LiteralPath ([IO.Path]::Combine($workspace,'.gitignore')) -Encoding utf8 -Value '/ignore-impact-fixture/'
        $null=& $git @('add','--','.gitignore')
        $null=& $git @('commit','-q','-m','Update Git ignore rules')
        $withIgnore=& $plan (& $git @('rev-parse','HEAD'))
        $withIgnore.Run.ExitCode|Should -Be 0 -Because ($withIgnore.Run.Output+$withIgnore.Run.Error)

        (ConvertTo-Json -InputObject $withIgnore.Values -Compress)|Should -BeExactly (ConvertTo-Json -InputObject $withoutIgnore.Values -Compress)
        $receipt=Get-Content -LiteralPath ([IO.Path]::Combine($workspace,'artifacts','ci-plan','plan.json')) -Raw -Encoding utf8|ConvertFrom-Json
        $receipt.Plan.ChangedPaths|Should -Contain '.gitignore'
        $receipt.Plan.ConservativeFull|Should -BeFalse
    }

    It 'runs only the script tests <Tests> and mutation targets <Targets> when <Path> changes' -ForEach @(
        @{Path='test/scripts/unit/lib/ImpactFixture.Tests.ps1';Tests='unit/lib/ImpactFixture.Tests.ps1';Targets=''}
        @{Path='scripts/lib/ImpactFixture.psm1';Tests='';Targets=''}
        @{Path='scripts/Invoke-ImpactFixture.ps1';Tests='';Targets=''}
        @{Path='scripts/lib/CiPlanResults.psm1';Tests='unit/lib/CiPlanResults.Tests.ps1';Targets='CiPlanResults'}
    ) {
        $observed=& $plan (& $commit $Path)
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts'
        $observed.Values['run_tooling']|Should -BeExactly 'true'
        $observed.Values['run_products']|Should -BeExactly 'false'
        $observed.Values['run_smokes']|Should -BeExactly 'false'
        @(& $suites $observed.Values).Count|Should -Be 0 -Because 'companion qualification after a script change is a manual dispatch'
        @(& $images $observed.Values).Count|Should -Be 0
        $selectedTests=[string[]](ConvertFrom-Json $observed.Values['script_tests'])
        $selectedTargets=[string[]](ConvertFrom-Json $observed.Values['script_mutation_targets'])
        foreach($name in @(([string]$Tests).Split(',',[StringSplitOptions]::RemoveEmptyEntries))){$selectedTests|Should -Contain $name}
        $selectedTests|Should -Contain 'unit/quality/Inventory.Tests.ps1' -Because 'the inventory reads every script'
        $selectedTests|Should -Not -Contain 'unit/lib/CiImpact.Tests.ps1' -Because 'nothing it reaches changed'
        (@($selectedTargets) -join ',')|Should -BeExactly ([string]$Targets)
    }

    It 'plans the edited mutation module and its tests without a product or layout run' {
        $path='test/scripts/psmutant.config.json'
        $null=& $git @('checkout','-q','--detach',$baseRevision)
        $absolute=[IO.Path]::Combine($workspace,$path)
        $document=[IO.File]::ReadAllText($absolute,[Text.Encoding]::UTF8)|ConvertFrom-Json -AsHashtable
        $document['_minutes']['scripts/lib/SqliteDocumentation.psm1']=[int]$document['_minutes']['scripts/lib/SqliteDocumentation.psm1']+7
        [IO.File]::WriteAllText($absolute,(ConvertTo-Json -InputObject $document -Depth 10),[Text.UTF8Encoding]::new($false))
        $null=& $git @('add','--',$path)
        $null=& $git @('commit','-q','-m','change one mutation module')
        $observed=& $plan (& $git @('rev-parse','HEAD'))
        $observed.Run.ExitCode | Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['run_products'] | Should -BeExactly 'false'
        $observed.Values['tooling_scope'] | Should -BeExactly 'scripts'
        $observed.Values['script_mutation_targets'] | Should -BeExactly '["SqliteDocumentation"]'
        $observed.Values['script_tests'] | Should -BeExactly '["unit/lib/SqliteDocumentation.Tests.ps1"]'
    }

    It 'runs every script test with coverage and every target when the test runner <Path> changes' -ForEach @(
        @{Path='scripts/lib/ScriptsTests.psm1'}
    ) {
        $observed=& $plan (& $commit $Path)
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts'
        $observed.Values['script_tests']|Should -BeExactly 'all'
        $observed.Values['script_mutation_targets']|Should -BeExactly 'all'
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))
        $report|Should -Match 'Tooling: scripts\.'
        $report|Should -Match ('\| '+[regex]::Escape($Path)+' \|  \| unit/lib/CiImpact\.Tests\.ps1 \| Scripts \| script-test \| TestRunnerChanged \|')
    }

    It 'stops with CiImpactPathUnclassified, writing no output, when <Path> changes and no rule names it' -ForEach @(
        @{Path='build/impact-fixture.txt'}
        @{Path='impact-fixture/unknown.txt'}
    ) {
        $observed=& $plan (& $commit $Path)
        $observed.Run.ExitCode|Should -Not -Be 0
        ($observed.Run.Output+$observed.Run.Error)|Should -Match ('CiImpactPathUnclassified: '+[regex]::Escape($Path))
        [IO.File]::Exists($observed.OutputPath)|Should -BeFalse -Because 'a plan that names no rule for a path starts no job'
    }

    It 'plans <Case> when a module directory that the base held is removed' -ForEach @(
        @{Case='its companion and the smokes of its dependents';Path='src/Git/src/Impact.Fixture/Public/Get-Fixture.ps1';Companion='Git';Reason='CompanionPathRemoved'}
        @{Case='every companion and the full tooling, below no companion,';Path='src/ImpactFixture/test/Impact.Fixture.Tests/a.ps1';Companion='';Reason='OrphanSourceRemoved'}
    ) {
        # No module of the catalogue owns the file: the plan of the revision that adds it stops, the one that removes it does not.
        $added=& $commit $Path
        $null=& $git @('rm','-q','--',$Path)
        $null=& $git @('commit','-q','-m',('remove '+$Path))
        $removed=& $git @('rev-parse','HEAD')
        [IO.File]::Exists([IO.Path]::Combine($workspace,$Path))|Should -BeFalse
        $outputPath=[IO.Path]::Combine($TestDrive,'output-'+[guid]::NewGuid().ToString('N')+'.txt')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',$added,'-Revision',$removed,'-Event','push','-OutputPath',$outputPath) -Environment @{GITHUB_STEP_SUMMARY=''} -TimeoutSeconds 300
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $values=[ordered]@{}
        foreach($line in [IO.File]::ReadAllLines($outputPath)){$index=$line.IndexOf('=');$values[$line.Substring(0,$index)]=$line.Substring($index+1)}
        [IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))|Should -Match ('\| '+[regex]::Escape($Path)+' \|[^\r\n]*\| '+$Reason+' \|')
        if($Companion){
            (& $suites $values) -join ','|Should -BeExactly $Companion
            (& $smokes $values) -join ','|Should -BeExactly ((& $dependents $Companion) -join ',')
            $values['run_tooling']|Should -BeExactly 'false'
        }else{
            (& $suites $values) -join ','|Should -BeExactly ((@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ',')
            @(& $smokes $values).Count|Should -Be 0
            $values['tooling_scope']|Should -BeExactly 'full'
        }
    }

    It 'runs every script test and the mutation targets <Targets> when the script input <Path> changes, without any product' -ForEach @(
        @{Path='.github/dependabot.yml';Targets='[]'}
        @{Path='.wsl/podman-machine-default.wsl.conf';Targets='["Podman"]'}
        @{Path='.github/workflows/impact-fixture.yml';Targets='[]'}
        @{Path='.github/workflows/release-tags.yml';Targets='[]'}
        # An action that no workflow of a pull request run uses.
        @{Path='.github/actions/impact-fixture/action.yml';Targets='[]'}
    ) {
        $observed=& $plan (& $commit $Path)
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['suite']|Should -BeExactly 'None'
        $observed.Values['run_products']|Should -BeExactly 'false'
        $observed.Values['run_smokes']|Should -BeExactly 'false'
        $observed.Values['run_images']|Should -BeExactly 'false'
        $observed.Values['run_tooling']|Should -BeExactly 'true'
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts'
        $observed.Values['script_tests']|Should -BeExactly 'all'
        $observed.Values['script_mutation_targets']|Should -BeExactly $Targets
        @(& $suites $observed.Values).Count|Should -Be 0
        @(& $images $observed.Values).Count|Should -Be 0
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))
        $report|Should -Match ('\| '+[regex]::Escape($Path)+' \|  \| [^|]+ \| Scripts \| script-test \| ScriptInputChanged \|')
    }

    It 'runs every companion and the tooling when <Path> changes, which <Why>' -ForEach @(
        @{Path='.github/actions/bootstrap/action.yml';Why='the qualification jobs use';Reason='SharedInputChanged'}
    ) {
        $observed=& $plan (& $commit $Path)
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        [IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))|Should -Match ('\| '+[regex]::Escape($Path)+' \|[^\r\n]*\| '+$Reason+' \|')
        (& $suites $observed.Values) -join ','|Should -BeExactly ((@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ',')
        (& $images $observed.Values) -join ','|Should -BeExactly ((& $suites $observed.Values) -join ',')
        $observed.Values['run_images']|Should -BeExactly 'true'
        $observed.Values['run_tooling']|Should -BeExactly 'true'
        $observed.Values['tooling_scope']|Should -BeExactly 'full'
        $observed.Values['script_tests']|Should -BeExactly 'all'
        $observed.Values['script_mutation_targets']|Should -BeExactly 'all'
        @(& $smokes $observed.Values).Count|Should -Be 0 -Because 'a fully selected suite is never smoked'
        $observed.Values['run_engine_mutation']|Should -BeExactly 'true' -Because 'the campaign of the engine reads the actions of its jobs'
    }

    It 'runs every companion and every script test, the mutation targets <Targets> and the engine campaign <Mutation>, when a workflow of the pull request run changes <With>' -ForEach @(
        @{With='alone';Paths=@('.github/workflows/quietly-readytorun.yml');Targets='[]';Mutation='false'}
        @{With='with a script library';Paths=@('scripts/lib/CiPlanResults.psm1','.github/workflows/quietly-readytorun.yml');Targets='["CiPlanResults"]';Mutation='false'}
        @{With='with a Core source';Paths=@('.github/workflows/quietly-readytorun.yml','src/Core/src/Quietly/Private/WorkflowImpactFixture.ps1');Targets='[]';Mutation='true'}
    ) {
        $null=& $git @('checkout','-q','--detach',$baseRevision)
        foreach($path in $Paths){
            $null=New-QuietTestFile ([IO.Path]::Combine($workspace,$path)) "# impact fixture`n"
            $null=& $git @('add','--',$path)
        }
        $null=& $git @('commit','-q','-m','touch a workflow of the pull request run')
        $observed=& $plan (& $git @('rev-parse','HEAD')) @() 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))
        $report|Should -Match '\| \.github/workflows/quietly-readytorun\.yml \|[^\r\n]*\| \* \| full \| QualificationWorkflowChanged \|'
        $report|Should -Match '\| \.github/workflows/quietly-readytorun\.yml \|  \| [^|]+ \| Scripts \| script-test \| ScriptInputChanged \|'
        (& $suites $observed.Values) -join ','|Should -BeExactly ((@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ',')
        (& $images $observed.Values) -join ','|Should -BeExactly ((& $suites $observed.Values) -join ',')
        @(& $smokes $observed.Values).Count|Should -Be 0 -Because 'a fully selected suite is never smoked'
        $observed.Values['run_images']|Should -BeExactly 'true'
        $observed.Values['run_tooling']|Should -BeExactly 'true'
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts' -Because 'a workflow holds no script that the mutation judges'
        $observed.Values['script_tests']|Should -BeExactly 'all' -Because 'the script tests read every workflow'
        $observed.Values['script_mutation_targets']|Should -BeExactly $Targets -Because 'only the targets that the change reaches start a batch'
        $observed.Values['run_engine_coverage']|Should -BeExactly 'true' -Because 'Core is qualified'
        $observed.Values['run_engine_mutation']|Should -BeExactly $Mutation -Because 'the campaign follows a change of what it reads, not the workflow alone'
    }

    It 'prepares the Linux images and runs the script tests, without any product, when an action of the image preparation alone changes' {
        $path='.github/actions/cache-ci-layers/action.yml'
        $observed=& $plan (& $commit $path) @() 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['suite']|Should -BeExactly 'None'
        $observed.Values['run_images']|Should -BeExactly 'true'
        $observed.Values['renew_image_caches']|Should -BeExactly 'false'
        # The shared build follows the script tests, some of which need the engine.
        foreach($key in 'run_products','run_smokes','run_readytorun','run_companion_checks','run_engine_coverage','run_engine_mutation'){
            $observed.Values[$key]|Should -BeExactly 'false' -Because $key
        }
        @(& $suites $observed.Values).Count|Should -Be 0
        (& $images $observed.Values) -join ','|Should -BeExactly ((@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ',')
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts'
        $observed.Values['script_tests']|Should -BeExactly 'all'
        $observed.Values['script_mutation_targets']|Should -BeExactly '[]'
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))
        $report|Should -Match ('\| '+[regex]::Escape($path)+' \|[^\r\n]*\| Linux images \| images \| ImageActionChanged \|')
        $draft=& $plan (& $commit $path) @('-Draft') 'pull_request'
        $draft.Run.ExitCode|Should -Be 0 -Because ($draft.Run.Output+$draft.Run.Error)
        $draft.Values['run_images']|Should -BeExactly 'false'
    }

    It 'passes the cache checkbox without expanding the selected script mutation targets' {
        $body=@'
<!-- quietly-ci:begin -->
- [ ] Script mutation <!-- ci:script-mutation -->
- [x] Refresh mutation cache <!-- ci:script-mutation-no-input-cache -->
- [ ] Sequential <!-- ci:mutation-serial -->
- [ ] ReadyToRun <!-- ci:readytorun -->
- [ ] Preview <!-- ci:preview -->
<!-- quietly-ci:end -->
'@
        $observed=& $plan (& $commit 'scripts/lib/SqliteDocumentation.psm1') @('-PullRequestBody',$body) 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['script_mutation_no_input_cache']|Should -BeExactly 'true'
        $observed.Values['script_mutation_targets']|Should -BeExactly '["SqliteDocumentation"]'
    }

    It 'runs every script test with each checked worker count, whatever <Path> selects' -ForEach @(
        @{Path='scripts/lib/SqliteDocumentation.psm1';Targets='["SqliteDocumentation"]'}
        @{Path='docs/README-impact-workers.md';Targets='[]'}
    ) {
        $body=[IO.File]::ReadAllText([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -creplace '(?m)^- \[ \](?= .*<!-- ci:script-tests-workers-(1|5) -->)','- [x]'
        $observed=& $plan (& $commit $Path) @('-PullRequestBody',$body) 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['script_test_workers']|Should -BeExactly '[1,5]'
        $observed.Values['script_tests']|Should -BeExactly 'all'
        $observed.Values['script_mutation_targets']|Should -BeExactly $Targets
        $observed.Values['tooling_scope']|Should -BeExactly 'scripts'
        $observed.Values['run_tooling']|Should -BeExactly 'true'
        $observed.Values['tooling_requires_build']|Should -BeExactly 'true' -Because 'all the tests include those that drive the built engine'
    }

    It 'plans only the selected companion effects from the Git and Vagrant task-list checkboxes' {
        $body=Get-Content -LiteralPath ([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -Raw -Encoding utf8
        foreach ($option in @('performance-git','profiling-vagrant')) {
            $checkbox=[regex]::new('(?m)^- \[ \](?= [^\r\n]* <!-- ci:' + $option + ' -->\r?$)')
            $checkbox.Matches($body).Count|Should -Be 1 -Because "the PR template has one unchecked $option item"
            $body=$checkbox.Replace($body,'- [x]')
        }
        $observed=& $plan (& $commit 'docs/README-ci-checklist.md') @('-PullRequestBody',$body) 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $checks=($observed.Values['companion_checks']|ConvertFrom-Json).include
        $checks.suite|Should -BeExactly @('Git','Vagrant')
        $checks.campaign|Should -BeExactly @('performance','profiling')
        $observed.Values['run_companion_checks']|Should -BeExactly 'true'
        $observed.Values['run_shared_build']|Should -BeExactly 'true'
        $observed.Values['run_products']|Should -BeExactly 'false'
        $observed.Values['script_mutation_targets']|Should -BeExactly '[]'
    }

    It 'builds once for a mutation-only campaign, whose job tests the shared build and compiles only its mutants' {
        $body=Get-Content -LiteralPath ([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -Raw -Encoding utf8
        $checkbox=[regex]::new('(?m)^- \[ \](?= [^\r\n]* <!-- ci:run-profile-mutation-vagrant -->\r?$)')
        $checkbox.Matches($body).Count|Should -Be 1 -Because 'the PR template has one unchecked Vagrant mutation item'
        $body=$checkbox.Replace($body,'- [x]')
        $observed=& $plan (& $commit 'docs/README-ci-checklist.md') @('-PullRequestBody',$body) 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $checks=($observed.Values['companion_checks']|ConvertFrom-Json).include
        $checks.suite|Should -BeExactly 'Vagrant'
        $checks.campaign|Should -BeExactly 'mutation'
        $observed.Values['run_companion_checks']|Should -BeExactly 'true'
        $observed.Values['run_shared_build']|Should -BeExactly 'true' -Because 'the mutation job loads the shared build instead of compiling the workspace'
        $observed.Values['run_products']|Should -BeExactly 'false'
    }

    It 'validates every reusable call of the plan with the command of their validation job, and writes nothing when one is rejected' {
        # The planner beside its real libraries and a stand-in for Invoke-ComponentCheck.ps1 that records its arguments.
        $copy=[IO.Path]::Combine($TestDrive,'planner-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($copy)
        Copy-Item -LiteralPath ([IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib')) -Destination $copy -Recurse
        Copy-Item -LiteralPath $entry -Destination $copy
        $null=New-QuietTestFile ([IO.Path]::Combine($copy,'Invoke-ComponentCheck.ps1')) @'
param($WorkspaceRoot,$Suite,$QualificationMode,$SuitesJson,$SolutionPath,$SourcePath,$TestPath,$Campaign,[switch]$ValidateOnly,[switch]$Confirm)
$line=@($Suite,$QualificationMode,$SuitesJson,$SolutionPath,$SourcePath,$TestPath,$Campaign,[bool]$ValidateOnly,$PSBoundParameters.ContainsKey('Confirm'),[bool]$Confirm,$WorkspaceRoot) -join '|'
[IO.File]::AppendAllText($env:QUIETLY_PLAN_CALLS,$line+"`n")
if($Suite -ceq $env:QUIETLY_PLAN_REJECT){throw ('FixtureProfileRejected: '+$Suite)}
'@
        $body=Get-Content -LiteralPath ([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -Raw -Encoding utf8
        $checkbox=[regex]::new('(?m)^- \[ \](?= [^\r\n]* <!-- ci:performance-git -->\r?$)')
        $checkbox.Matches($body).Count|Should -Be 1
        $body=$checkbox.Replace($body,'- [x]')
        $revision=& $commit 'src/Core/src/Quietly/Private/ValidationFixture.ps1'
        $run={param([string]$Reject)
            $calls=[IO.Path]::Combine($TestDrive,'calls-'+[guid]::NewGuid().ToString('N')+'.txt')
            $outputPath=[IO.Path]::Combine($TestDrive,'validated-'+[guid]::NewGuid().ToString('N')+'.txt')
            $result=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine($copy,'New-CiImpactPlan.ps1')) -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',$baseRevision,'-Revision',$revision,'-Event','pull_request','-PullRequestBody',$body,'-OutputPath',$outputPath) -Environment @{GITHUB_STEP_SUMMARY='';QUIETLY_PLAN_CALLS=$calls;QUIETLY_PLAN_REJECT=$Reject} -TimeoutSeconds 300
            [pscustomobject]@{Result=$result;OutputPath=$outputPath;Calls=[string[]]@(if([IO.File]::Exists($calls)){[IO.File]::ReadAllLines($calls)})}
        }

        $accepted=& $run ''
        $accepted.Result.ExitCode|Should -Be 0 -Because ($accepted.Result.Output+$accepted.Result.Error)
        $values=[ordered]@{}
        foreach($line in [IO.File]::ReadAllLines($accepted.OutputPath)){$index=$line.IndexOf('=');$values[$line.Substring(0,$index)]=$line.Substring($index+1)}
        $rows=@(($values['matrix']|ConvertFrom-Json).include)
        $checks=@(($values['companion_checks']|ConvertFrom-Json).include)
        ($rows.suite -join ',')|Should -BeExactly 'Core'
        $values['smoke_suites']|Should -Match '\A\["' -Because 'Core has dependents to smoke'
        (@($checks|ForEach-Object {$_.suite+':'+$_.campaign}) -join ',')|Should -BeExactly 'Git:performance'
        # Suite, mode, suites, the three paths and the campaign, then: validation only, an explicit -Confirm:$false, the tree.
        $expected=@(
            foreach($row in $rows){@($row.suite,'full','',$row.solution_path,$row.source_path,$row.test_path,'') -join '|'}
            'SmokeBatch|smoke|'+$values['smoke_suites']+'||||'
            foreach($check in $checks){$check.suite+'||||||'+$check.campaign}
        )|ForEach-Object {$_+'|True|True|False|'+$workspace}
        ($accepted.Calls -join "`n")|Should -BeExactly ($expected -join "`n")

        $rejected=& $run 'SmokeBatch'
        $rejected.Result.ExitCode|Should -Be 1
        ($rejected.Result.Output+$rejected.Result.Error)|Should -Match 'FixtureProfileRejected: SmokeBatch'
        $rejected.Calls.Count|Should -Be 2 -Because 'the plan stops at the first rejected call'
        [IO.File]::Exists($rejected.OutputPath)|Should -BeFalse -Because 'a plan with a rejected call starts nothing'
    }

    It 'selects image preparation without product tests for a renewal-only PR' {
        $body=Get-Content -LiteralPath ([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -Raw -Encoding utf8
        $body=$body -creplace '(?m)^- \[ \](?= .*<!-- ci:renew-images-caches -->)', '- [x]'
        $observed=& $plan (& $commit 'docs/README-ci-image-renewal.md') @('-PullRequestBody',$body) 'pull_request'
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        $observed.Values['renew_image_caches']|Should -BeExactly 'true'
        $observed.Values['run_images']|Should -BeExactly 'true'
        $observed.Values['run_products']|Should -BeExactly 'false'
        $observed.Values['run_shared_build']|Should -BeExactly 'false'
        (& $images $observed.Values) -join ','|Should -BeExactly ((@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ',')
    }

    It 'starts no campaign for a draft pull request and keeps the selection it explains' {
        $revision=& $commit 'src/Git/src/Quietly.Git/Private/DraftFixture.ps1'
        $ready=& $plan $revision @() 'pull_request'
        $ready.Run.ExitCode|Should -Be 0 -Because ($ready.Run.Output+$ready.Run.Error)
        $ready.Values['draft']|Should -BeExactly 'false'
        $ready.Values['run_products']|Should -BeExactly 'true'
        $ready.Values['run_shared_build']|Should -BeExactly 'true'
        [IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))|Should -Not -Match 'Draft pull request'
        $draft=& $plan $revision @('-Draft') 'pull_request'
        $draft.Run.ExitCode|Should -Be 0 -Because ($draft.Run.Output+$draft.Run.Error)
        $draft.Values['draft']|Should -BeExactly 'true'
        foreach($key in 'run_products','run_tooling','run_smokes','run_readytorun','run_companion_checks','renew_image_caches','run_images','run_shared_build','run_engine_coverage','run_engine_mutation'){
            $draft.Values[$key]|Should -BeExactly 'false' -Because $key
        }
        (& $suites $draft.Values) -join ','|Should -BeExactly 'Git' -Because 'the plan still explains what the ready pull request will run'
        foreach($key in @($ready.Values.Keys|Where-Object {$_ -cnotmatch '\A(draft|run_|renew_image_caches)'})){$draft.Values[$key]|Should -BeExactly $ready.Values[$key] -Because $key}
        (@($draft.Values.Keys) -join ',')|Should -BeExactly (@($ready.Values.Keys) -join ',')
        [IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))|Should -Match 'Draft pull request: no campaign below starts until it is ready for review\. This run qualifies nothing\.'
    }

    It 'measures the engine with Core: its coverage and its mutation campaign on every event, the campaign alone when only checked' {
        $revision=& $commit 'src/Core/src/Quietly/Private/EngineMeasureFixture.ps1'
        $pull=& $plan $revision @() 'pull_request'
        $pull.Run.ExitCode|Should -Be 0 -Because ($pull.Run.Output+$pull.Run.Error)
        $pull.Values['run_engine_coverage']|Should -BeExactly 'true'
        $pull.Values['run_engine_mutation']|Should -BeExactly 'true' -Because 'the required check waits for the campaign'
        $push=& $plan $revision @() 'push'
        $push.Values['run_engine_coverage']|Should -BeExactly 'true'
        $push.Values['run_engine_mutation']|Should -BeExactly 'true'
        $draft=& $plan $revision @('-Draft') 'pull_request'
        $draft.Values['run_engine_coverage']|Should -BeExactly 'false'
        $draft.Values['run_engine_mutation']|Should -BeExactly 'false' -Because 'a draft starts no campaign'
        $gitRevision=& $commit 'src/Git/src/Quietly.Git/Private/EngineMeasureFixture.ps1'
        $companion=& $plan $gitRevision @() 'pull_request'
        $companion.Run.ExitCode|Should -Be 0 -Because ($companion.Run.Output+$companion.Run.Error)
        $companion.Values['run_engine_coverage']|Should -BeExactly 'false' -Because 'Core is not qualified in full'
        $companion.Values['run_engine_mutation']|Should -BeExactly 'false'
        $body=Get-Content -LiteralPath ([IO.Path]::Combine($repository,'.github','pull_request_template.md')) -Raw -Encoding utf8
        $body=$body -creplace '(?m)^- \[ \](?= .*<!-- ci:engine-mutation -->)', '- [x]'
        $checked=& $plan $gitRevision @('-PullRequestBody',$body) 'pull_request'
        $checked.Run.ExitCode|Should -Be 0 -Because ($checked.Run.Output+$checked.Run.Error)
        $checked.Values['run_engine_coverage']|Should -BeExactly 'false'
        $checked.Values['run_engine_mutation']|Should -BeExactly 'true' -Because 'the box adds the campaign to a pull request without Core'
        $documentation=& $commit 'docs/README-engine-measure-fixture.md'
        $alone=& $plan $documentation @('-PullRequestBody',$body) 'pull_request'
        $alone.Run.ExitCode|Should -Be 0 -Because ($alone.Run.Output+$alone.Run.Error)
        $alone.Values['run_products']|Should -BeExactly 'false'
        $alone.Values['run_shared_build']|Should -BeExactly 'true' -Because 'the batches install the shared build and compile no engine of their own'
        $checkedDraft=& $plan $gitRevision @('-PullRequestBody',$body,'-Draft') 'pull_request'
        $checkedDraft.Values['run_engine_mutation']|Should -BeExactly 'false' -Because 'a draft starts no campaign'
    }

    It 'starts no script campaign for a draft pull request that only changes a script library' {
        $revision=& $commit 'scripts/lib/CiPlanResults.psm1'
        $ready=& $plan $revision @() 'pull_request'
        $ready.Values['run_tooling']|Should -BeExactly 'true'
        $draft=& $plan $revision @('-Draft') 'pull_request'
        $draft.Run.ExitCode|Should -Be 0 -Because ($draft.Run.Output+$draft.Run.Error)
        $draft.Values['run_tooling']|Should -BeExactly 'false'
        $draft.Values['tooling_scope']|Should -BeExactly $ready.Values['tooling_scope']
        $draft.Values['script_mutation_targets']|Should -BeExactly $ready.Values['script_mutation_targets']
        $draft.Values['draft']|Should -BeExactly 'true'
    }

    It 'writes every output key once, in a stable order' {
        $observed=& $plan (& $commit 'docs/README-impact-keys.md')
        $observed.Values['script_mutation_no_input_cache']|Should -BeExactly 'false'
        @($observed.Values.Keys) -join ','|Should -BeExactly 'suite,run_products,run_tooling,companion_checks,draft,image_suites,matrix,mutation_parallel,pr_ci_options,renew_image_caches,run_companion_checks,run_engine_coverage,run_engine_mutation,run_images,run_readytorun,run_shared_build,run_smokes,script_mutation_no_input_cache,script_mutation_targets,script_test_workers,script_tests,smoke_suites,tooling_requires_build,tooling_scope'
    }

    It 'qualifies <Expected> in full on a manual dispatch of <Suite>, without reading a diff' -ForEach @(
        @{Suite='all';Expected='*';Tooling='full'},@{Suite='core';Expected='Core';Tooling='none'},@{Suite=' Git , Core ';Expected='Core,Git';Tooling='none'}
        @{Suite='Tooling';Expected='';Tooling='full'},@{Suite='core,tooling';Expected='Core';Tooling='full'}
    ) {
        $revision=$baseRevision
        $outputPath=[IO.Path]::Combine($TestDrive,'dispatch-'+[guid]::NewGuid().ToString('N')+'.txt')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Revision',$revision,'-Event','workflow_dispatch','-Suite',$Suite,'-OutputPath',$outputPath) -Environment @{GITHUB_STEP_SUMMARY=''} -TimeoutSeconds 300
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $values=[ordered]@{}
        foreach($line in [IO.File]::ReadAllLines($outputPath)){$index=$line.IndexOf('=');$values[$line.Substring(0,$index)]=$line.Substring($index+1)}
        $all=(@($catalogue.Companions.Keys)|Sort-Object -CaseSensitive) -join ','
        $full=if($Expected -ceq '*'){$all}else{$Expected}
        (& $suites $values) -join ','|Should -BeExactly $full
        (& $images $values) -join ','|Should -BeExactly $full
        $values['run_products']|Should -BeExactly $(if($full){'true'}else{'false'})
        $values['run_tooling']|Should -BeExactly $(if($Tooling -ceq 'full'){'true'}else{'false'})
        $values['tooling_scope']|Should -BeExactly $Tooling
        $values['script_tests']|Should -BeExactly $(if($Tooling -ceq 'full'){'all'}else{'[]'})
        $values['script_mutation_targets']|Should -BeExactly $(if($Tooling -ceq 'full'){'all'}else{'[]'})
        $values['script_test_workers']|Should -BeExactly '[]'
        $engine=$(if(','+$full+',' -clike '*,Core,*'){'true'}else{'false'})
        $values['run_engine_coverage']|Should -BeExactly $engine
        $values['run_engine_mutation']|Should -BeExactly $engine -Because 'a manual run measures the whole engine'
        @($values.Keys) -join ','|Should -BeExactly 'suite,run_products,run_tooling,companion_checks,draft,image_suites,matrix,mutation_parallel,pr_ci_options,renew_image_caches,run_companion_checks,run_engine_coverage,run_engine_mutation,run_images,run_readytorun,run_shared_build,run_smokes,script_mutation_no_input_cache,script_mutation_targets,script_test_workers,script_tests,smoke_suites,tooling_requires_build,tooling_scope'
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($workspace,'artifacts','ci-plan','impact.md'))
        $report|Should -Match 'Base: manual-dispatch;'
        $report|Should -Match '\| workflow_dispatch \|.*\| full \| ManualDispatch \|'
    }

    It 'rejects <Name> with <Error> and writes no outputs' -ForEach @(
        @{Name='a dispatch with a base';Arguments=@('-Event','workflow_dispatch','-Suite','all','-Base','BASE');Error='CiImpactDispatchTakesNoBase'}
        @{Name='a diff event without a base';Arguments=@('-Event','push');Error='CiImpactBaseRequired'}
        @{Name='a suite outside a dispatch';Arguments=@('-Event','pull_request','-Base','BASE','-Suite','Core');Error='CiImpactSuiteRequiresDispatch'}
        @{Name='a dispatch without a suite';Arguments=@('-Event','workflow_dispatch');Error='CiDispatchSuiteRequired'}
        @{Name='a draft on a push';Arguments=@('-Event','push','-Base','BASE','-Draft');Error='CiImpactDraftRequiresPullRequest'}
        @{Name='a draft on a dispatch';Arguments=@('-Event','workflow_dispatch','-Suite','all','-Draft');Error='CiImpactDraftRequiresPullRequest'}
        @{Name='a dispatch of an unknown companion';Arguments=@('-Event','workflow_dispatch','-Suite','Nope');Error='CiDispatchSuiteUnknown: Nope'}
    ) {
        $revision=$baseRevision
        $outputPath=[IO.Path]::Combine($TestDrive,'reject-'+[guid]::NewGuid().ToString('N')+'.txt')
        $arguments=@($Arguments|ForEach-Object {if($_ -ceq 'BASE'){$baseRevision}else{$_}})
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$workspace,'-Revision',$revision,'-OutputPath',$outputPath)+$arguments) -Environment @{GITHUB_STEP_SUMMARY=''} -TimeoutSeconds 300
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match ([regex]::Escape($Error))
        [IO.File]::Exists($outputPath)|Should -BeFalse
    }

    It 'fails with CiImpactCompleteDiffRequired when the base revision is unknown' {
        $revision=& $commit 'docs/README-impact-unknown.md'
        $outputPath=[IO.Path]::Combine($TestDrive,'unknown-base.txt')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-Base',('0'*40),'-Revision',$revision,'-OutputPath',$outputPath) -Environment @{GITHUB_STEP_SUMMARY=''} -TimeoutSeconds 300
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'CiImpactCompleteDiffRequired'
        [IO.File]::Exists($outputPath)|Should -BeFalse
    }

    It 'writes neither outputs nor the plan report under -WhatIf' {
        $revision=& $commit 'docs/README-impact-whatif.md'
        $report=[IO.Path]::Combine($workspace,'artifacts','ci-plan')
        if([IO.Directory]::Exists($report)){[IO.Directory]::Delete($report,$true)}
        $observed=& $plan $revision @('-WhatIf')
        $observed.Run.ExitCode|Should -Be 0 -Because ($observed.Run.Output+$observed.Run.Error)
        [IO.File]::Exists($observed.OutputPath)|Should -BeFalse
        [IO.Directory]::Exists($report)|Should -BeFalse
    }
}
