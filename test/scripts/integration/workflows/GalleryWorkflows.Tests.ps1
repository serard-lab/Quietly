#requires -Version 7.7
Set-StrictMode -Version Latest
# Contracts of the Gallery workflows: a module tag pushed on the canonical repository publishes to the Gallery through
# publish-psgallery.yml, only for a qualified revision, then the batch leader alone attaches the exact published
# packages to GitHub releases. A manual preview builds packages and publishes nothing.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $root=Get-QuietTestWorkspaceRoot
    # The pinned YAML parser shipped with Core.
    $null=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','yaml','YamlDotNet.dll'))
    $parser=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build()
    $load={param([string]$Name)$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows',$Name),[Text.Encoding]::UTF8))}
    $tags=& $load 'release-tags.yml'
    $gallery=& $load 'publish-psgallery.yml'
    $preview=& $load 'preview-psgallery.yml'
    $github=$tags['jobs']['github-release']
}

Describe 'release-tags.yml' {
    It 'starts only from a pushed module tag, never by hand' {
        @($tags['on'].Keys) -join ','|Should -BeExactly 'push'
        @($tags['on']['push']['tags']) -join ','|Should -BeExactly 'Quietly/v*,Quietly.*/v*'
    }

    It 'plans only a tag whose commit develop contains, before the job that reaches the Gallery' {
        # develop only receives pull requests that passed the required CI: a tag elsewhere must not start a release.
        $plan=$tags['jobs']['plan']
        $plan.ContainsKey('needs')|Should -BeFalse
        $runs=@($plan['steps']|Where-Object {$_.ContainsKey('run')})
        $runs.Count|Should -Be 1
        [string]$runs[0]['run']|Should -BeExactly './scripts/Get-QuietReleasePlan.ps1 -Tag $env:GITHUB_REF_NAME -Revision $env:GITHUB_SHA -ReadBatch -DeliveryBranch develop -OutputPath $env:GITHUB_OUTPUT'
        $runs[0]['id']|Should -BeExactly 'release'
        # Every other job waits for that plan, directly or through the release job.
        foreach($name in @($tags['jobs'].Keys|Where-Object {$_ -cne 'plan'})){@($tags['jobs'][$name]['needs'])|Should -Contain 'plan'}
    }

    It 'lets only the leader of a tag batch start the Gallery release, for the whole batch' {
        $release=$tags['jobs']['release']
        $release['needs']|Should -BeExactly 'plan'
        $release['if']|Should -BeExactly "needs.plan.outputs.is_leader == 'true'"
        $release['uses']|Should -BeExactly './.github/workflows/publish-psgallery.yml'
        $release['with']['release_tags']|Should -BeExactly '${{ needs.plan.outputs.release_tags }}'
    }

    It 'hands the Gallery key to the called workflow by name, and no other secret' {
        # Without this the psgallery environment secret is an empty string in the called publish job, with no error.
        $secrets=$tags['jobs']['release']['secrets']
        $secrets|Should -BeOfType ([Collections.IDictionary]) -Because 'secrets: inherit would hand over every secret'
        @($secrets.Keys) -join ','|Should -BeExactly 'PSGALLERY_API_KEY'
        $secrets['PSGALLERY_API_KEY']|Should -BeExactly '${{ secrets.PSGALLERY_API_KEY }}'
        $github.ContainsKey('secrets')|Should -BeFalse
    }

    It 'grants write access only to the GitHub release job' {
        $github['permissions']['contents']|Should -BeExactly 'write'
        $tags['jobs']['release']['permissions']['contents']|Should -BeExactly 'read'
        $gallery['permissions']['contents']|Should -BeExactly 'read'
    }

    It 'lets only the leader of a successful batch publish the GitHub releases' {
        @($github['needs']) -join ','|Should -BeExactly 'plan,release'
        $github['if']|Should -BeExactly "needs.release.result == 'success' && needs.plan.outputs.is_leader == 'true'"
    }

    It 'attaches the packages and receipts of the publishing attempt, without rebuilding or republishing' {
        $gallery['on']['workflow_call']['outputs']['artifact_name']['value']|Should -BeExactly '${{ jobs.package.outputs.artifact_name }}'
        $gallery['on']['workflow_call']['outputs']['publication_artifact_name']['value']|Should -BeExactly '${{ jobs.publish.outputs.artifact_name }}'
        $downloads=@($github['steps']|Where-Object {[string]$_['uses'] -clike 'actions/download-artifact@*'})
        @($downloads|ForEach-Object {$_['with']['name']}) -join ','|Should -BeExactly '${{ needs.release.outputs.artifact_name }},${{ needs.release.outputs.publication_artifact_name }}'
        $run=@($github['steps']|ForEach-Object {[string]$_['run']}) -join "`n"
        $run|Should -Match 'Publish-QuietGitHubRelease\.ps1'
        $run|Should -Not -Match 'Build-Workspace|Publish-QuietGallery'
    }
}

Describe 'publish-psgallery.yml' {
    It 'qualifies the revision itself unless it receives a qualified revision' {
        $gallery['jobs']['qualification']['if']|Should -BeExactly "inputs.qualified_sha == ''"
    }

    It 'reuses a qualification only through a receipt of this run for this revision' {
        $reuse=$gallery['jobs']['reuse-qualification']
        $reuse['if']|Should -BeExactly "inputs.qualified_sha != '' && inputs.qualified_sha == github.sha"
        [string]$reuse['steps'][-1]['run']|Should -Match '\A\./scripts/Assert-QualificationReceipt\.ps1 .*-Revision \$env:GITHUB_SHA -RunId \$env:GITHUB_RUN_ID -RunAttempt \$env:GITHUB_RUN_ATTEMPT -OutputPath \$env:GITHUB_OUTPUT'
    }

    It 'never asks for the current branch head, so a qualified checkpoint stays publishable when develop advances' {
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','publish-psgallery.yml'),[Text.Encoding]::UTF8)
        $text|Should -Not -Match '/git/ref/heads/develop|steps\.current\.outputs\.allowed'
        $text|Should -Match 'Get-QuietReleasePlan\.ps1'
    }

    It 'packages only the checkpointed revision, from the shared build of the run' {
        (@($gallery['jobs']['package']['needs']) -join ',')|Should -BeExactly 'checkpoint,build'
        $gallery['jobs']['package']['if']|Should -BeExactly '${{ !cancelled() && needs.checkpoint.result == ''success'' && needs.checkpoint.outputs.qualified_sha == github.sha && needs.build.outputs.artifact != '''' }}'
    }

    It 'publishes only a requested, non-preview tag push of the canonical repository at the checkpointed revision' {
        $gallery['jobs']['publish']['if']|Should -BeExactly ('${{ !cancelled() && inputs.publish == true && inputs.preview_build != true && github.repository == ''serard-lab/Quietly'' && github.event_name == ''push'' && startsWith(github.ref, ''refs/tags/Quietly'') && needs.checkpoint.result == ''success'' && needs.checkpoint.outputs.qualified_sha == github.sha }}')
    }

    It 'accepts the Gallery key without requiring it, and reads it only in the publish step of the psgallery environment' {
        $declared=$gallery['on']['workflow_call']['secrets']
        @($declared.Keys) -join ','|Should -BeExactly 'PSGALLERY_API_KEY'
        [string]$declared['PSGALLERY_API_KEY']['required']|Should -BeExactly 'false' -Because 'a preview caller passes no key'
        $gallery['on']['workflow_dispatch'].ContainsKey('secrets')|Should -BeFalse
        # Only a job that names the environment receives the value; every other job would read an empty string.
        $environments=@($gallery['jobs'].Keys|Where-Object {$gallery['jobs'][$_].ContainsKey('environment')})
        $environments -join ','|Should -BeExactly 'publish'
        $gallery['jobs']['publish']['environment']|Should -BeExactly 'psgallery'
        $readers=@(foreach($name in @($gallery['jobs'].Keys)){
            foreach($step in @($gallery['jobs'][$name]['steps'])){
                if($step -and $step.ContainsKey('env') -and $step['env'].ContainsKey('PSGALLERY_API_KEY')){$name+'/'+$step['name']+'='+$step['env']['PSGALLERY_API_KEY']}
            }
        })
        $readers -join ','|Should -BeExactly 'publish/Publish the selected verified business package=${{ secrets.PSGALLERY_API_KEY }}'
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','publish-psgallery.yml'),[Text.Encoding]::UTF8)
        [regex]::Matches($text,'\bsecrets\.\w+').Count|Should -Be 1
    }
}

Describe 'preview-psgallery.yml' {
    It 'starts only by hand, from develop on the canonical repository' {
        @($preview['on'].Keys) -join ','|Should -BeExactly 'workflow_dispatch'
        $preview['jobs']['preview']['if']|Should -BeExactly '${{ github.repository == ''serard-lab/Quietly'' && github.ref == ''refs/heads/develop'' }}'
    }

    It 'builds preview packages without publishing them' {
        [string]$preview['jobs']['preview']['with']['publish']|Should -BeExactly 'false'
        [string]$preview['jobs']['preview']['with']['preview_build']|Should -BeExactly 'true'
    }

    It 'passes no secret, so a preview never holds the Gallery key' {
        $preview['jobs']['preview'].ContainsKey('secrets')|Should -BeFalse
    }
}
