#requires -Version 7.7
Set-StrictMode -Version Latest
# Sync-GitHubWorkflowsReadme.ps1 in a fresh pwsh on a workspace holding one workflow and its contract: it previews
# without writing, renders the job graph from needs, and refuses any drift between the workflow, its contract and the
# index. It parses the workflows with the pinned YAML parser of this checkout and refuses malformed YAML.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $scripts=Get-QuietTestScriptsRoot
    $script:sync=[IO.Path]::Combine($scripts,'Sync-GitHubWorkflowsReadme.ps1')
    $script:registry=[IO.Path]::Combine($scripts,'Invoke-WorkspaceChecks.ps1')
    $script:yaml="name: Fixture`non:`n  workflow_dispatch:`njobs:`n  build:`n    runs-on: ubuntu-latest`n  verify:`n    needs: build`n    runs-on: ubuntu-latest`n    steps:`n      - run: Import-Module ./scripts/lib/Runner.psm1`n"
    # Returns {Root, Workflow, Contract, Index, Hash}: a workflow and its contract, not yet synchronized.
    $script:newCase={
        $root=[IO.Path]::Combine($TestDrive,'case-'+[guid]::NewGuid().ToString('N').Substring(0,8))
        $workflow=New-QuietTestFile ([IO.Path]::Combine($root,'.github','workflows','fixture.yml')) $script:yaml
        $hash=(Get-FileHash -LiteralPath $workflow).Hash
        $contract=New-QuietTestFile ([IO.Path]::Combine($root,'docs','ci','github','script-fixture.md')) (@('# Fixture','',('<!-- workflow-source-sha256: '+$hash+' -->'),'','## Purpose','','Owned validation fixture.','','## Triggers','','Manual only.','','<!-- workflow-generated:begin -->','<!-- workflow-generated:end -->','','## Scripts and effects','','No business execution.','','## Validation and limits','','Fixture only.','') -join "`n")
        [pscustomobject]@{Root=$root;Workflow=$workflow;Contract=$contract;Index=[IO.Path]::Combine($root,'docs','ci','github','README.md');Hash=$hash}
    }
    $script:run={param([string]$Root,[hashtable]$Arguments=@{})
        Invoke-QuietTestEntryPoint -ScriptPath $script:sync -Arguments (@{WorkspaceRoot=$Root}+$Arguments) -Directory $TestDrive
    }
    $script:applied={
        $case=& $script:newCase
        $run=& $script:run $case.Root @{Apply=$true;Confirm=$false}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $case
    }
}

Describe 'Sync-GitHubWorkflowsReadme.ps1' {
    It 'previews under WhatIf without writing the index' {
        $case=& $script:newCase
        $run=& $script:run $case.Root @{Apply=$true;WhatIf=$true}
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        [IO.File]::Exists($case.Index)|Should -BeFalse
    }

    It 'renders the job graph from needs, keeps module paths whole, and passes the registry check' {
        $case=& $script:applied
        $contract=[IO.File]::ReadAllText($case.Contract)
        $contract|Should -BeLikeExactly '*job_build --> job_verify*'
        $contract|Should -BeLikeExactly '*./scripts/lib/Runner.psm1*'
        [IO.File]::Exists($case.Index)|Should -BeTrue
        $check=Invoke-QuietTestEntryPoint -ScriptPath $script:registry -Arguments @{WorkspaceRoot=$case.Root;Check=@('GitHubWorkflowDocs')} -Directory $TestDrive
        $check.Error|Should -BeNullOrEmpty -Because $check.Text
    }

    It 'refuses a contract whose <Variant> drifted' -ForEach @(
        @{Variant='graph'}
        @{Variant='receipt'}
        @{Variant='section'}
        @{Variant='index'}
        @{Variant='source'}
    ) {
        $case=& $script:applied
        $contract=[IO.File]::ReadAllText($case.Contract)
        switch($Variant){
            'graph'{$null=New-QuietTestFile $case.Contract $contract.Replace('job_build --> job_verify','job_verify --> job_build')}
            'receipt'{$null=New-QuietTestFile $case.Contract $contract.Replace($case.Hash,('F'*64))}
            'section'{$null=New-QuietTestFile $case.Contract $contract.Replace('## Triggers','## Missing')}
            'index'{$null=New-QuietTestFile $case.Index 'stale'}
            'source'{$null=New-QuietTestFile $case.Workflow ($script:yaml+"# Changed workflow`n")}
        }
        (& $script:run $case.Root).Error|Should -Not -BeNullOrEmpty
    }

    It 'refuses a malformed workflow: <Case>' -ForEach @(
        @{Case='unclosed flow sequence';Yaml='jobs: [broken'}
        @{Case='scalar jobs';Yaml='jobs: plain'}
        @{Case='no jobs';Yaml='name: no-jobs'}
        @{Case='a need on a missing job';Yaml='jobs: {build: {needs: missing, runs-on: ubuntu-latest}}'}
        @{Case='job ids that collide as diagram nodes';Yaml='jobs: {a-b: {runs-on: ubuntu-latest}, a_b: {runs-on: ubuntu-latest}}'}
    ) {
        $case=& $script:applied
        $null=New-QuietTestFile $case.Workflow ($Yaml+"`n")
        (& $script:run $case.Root).Error|Should -Not -BeNullOrEmpty
    }
}
