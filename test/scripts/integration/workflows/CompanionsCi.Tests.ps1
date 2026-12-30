#requires -Version 7.7
Set-StrictMode -Version Latest
# Contracts between companions-ci.yml (one call of ci.yml per selected suite) and ci.yml (the per-suite engine):
# a develop run has exactly one image producer per RID, and qualification never races it.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-QuietTestLibrary -Name CiCompanions
    $root=Get-QuietTestWorkspaceRoot
    # Reading the catalogue loads the pinned YAML parser shipped with Core.
    $null=Read-QuietCiCompanions -WorkspaceRoot $root
    $parser=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build()
    $load={param([string]$Name)$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows',$Name),[Text.Encoding]::UTF8))}
    $companions=& $load 'companions-ci.yml'
    $engine=& $load 'ci.yml'
    $warm=$companions['jobs']['images']
    $producer=$engine['jobs']['linux-images']
    $ready=& $load 'quietly-readytorun.yml'
    $imageJob=(& $load 'linux-images.yml')['jobs']['prepare']
    $runs={param($Job)[string[]]@($Job['steps']|ForEach-Object {[string]$_['run']})}
    $stepIndex={param($Job,[scriptblock]$Match)
        $steps=@($Job['steps'])
        for($index=0;$index -lt $steps.Count;$index++){if(& $Match $steps[$index]){return $index}}
        -1
    }
}

Describe 'Core performance evidence on PR and develop' {
    It 'routes both automatic events through the same qualification and performance steps' {
        $companions['on'].ContainsKey('pull_request')|Should -BeTrue
        @($companions['on']['push']['branches'])|Should -Contain 'develop'
        $products=@($companions['jobs'].Values|Where-Object {[string]$_['uses'] -ceq './.github/workflows/ci.yml'})
        $products.Count|Should -Be 1
        [string]$products[0]['with']['collect_performance']|Should -BeExactly '${{ matrix.collect_performance }}'
        [string]$products[0]['with']['suite']|Should -BeExactly '${{ matrix.suite }}'
        $companions['jobs'].ContainsKey('products')|Should -BeTrue
        # One shared product workflow: no per-product copy of the engine.
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'.github','workflows')) -File|Where-Object Name -CIn @('core-ci.yml','git-ci.yml','vagrant-ci.yml')).Count|Should -Be 0
        [string]$products[0]['if']|Should -Not -Match 'github.event_name.*push'
        $calls=(& $runs $engine['jobs']['windows']) -join "`n"
        $calls|Should -Match 'Invoke-GitHubCi.ps1'
        $calls|Should -Not -Match 'github.event_name'
        @($engine['jobs']['performance-results']['steps']|Where-Object {([string]$_['run']).Contains('New-CorePerformanceReport.ps1')}).Count|Should -Be 1
    }

    It 'keeps startup WhatIf inert without a manifest, executable or configuration directory' {
        $directory=[IO.Path]::Combine($TestDrive,'startup-preview')
        $probe=[IO.Path]::Combine($root,'src/Core/test/Quietly.Tests/Startup.Probe.ps1')
        $result=Invoke-QuietTestScript -ScriptPath $probe -ArgumentList @('-Manifest','missing.psd1','-Executable','missing.exe','-ConfigurationDirectory',$directory,'-MeasurePhases','-WhatIf') -TimeoutSeconds 60
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        Test-Path -LiteralPath $directory|Should -BeFalse
    }
}

Describe 'Shared Linux image production' {
    It 'selects the same native targets for production and qualification' {
        Import-QuietTestLibrary -Name GitHubCi|Out-Null
        $rows=@((Get-GitHubCiLinuxMatrix).include|ForEach-Object {$_.rid+'@'+$_.runner}|Sort-Object)
        $rows -join ','|Should -BeExactly 'linux-arm64@ubuntu-24.04-arm,linux-musl-arm64@ubuntu-24.04-arm,linux-musl-x64@ubuntu-26.04,linux-x64@ubuntu-26.04'
        # One entry point names the targets; the image workflow receives them from each of its three callers.
        $command='./scripts/Select-GitHubCiMatrix.ps1 -TargetsOnly -OutputPath $env:GITHUB_OUTPUT'
        [string]$imageJob['strategy']['matrix']|Should -BeExactly '${{ fromJson(inputs.matrix_json) }}'
        $declared=(& $load 'linux-images.yml')['on']['workflow_call']['inputs']['matrix_json']
        [string]$declared['type']|Should -BeExactly 'string'
        [string]$declared['required']|Should -BeExactly 'true'
        $declared.ContainsKey('default')|Should -BeFalse -Because 'a default would be a second copy of the targets'
        # ci.yml: the Linux matrix job feeds the image producer and the test driver.
        ((& $runs $engine['jobs']['linux-matrix']) -join "`n").Contains($command)|Should -BeTrue
        [string]$engine['jobs']['linux-matrix']['outputs']['matrix']|Should -BeExactly '${{ steps.matrix.outputs.matrix }}'
        [string]$producer['with']['matrix_json']|Should -BeExactly '${{ needs.linux-matrix.outputs.matrix }}'
        [string]$engine['jobs']['linux-result']['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.linux-matrix.outputs.matrix) }}'
        # companions-ci.yml: the plan job feeds the shared image job.
        $named=@($companions['jobs']['plan']['steps']|Where-Object {[string]$_['id'] -ceq 'linux_matrix'})
        $named.Count|Should -Be 1
        [string]$named[0]['run']|Should -BeExactly $command
        $named[0].ContainsKey('if')|Should -BeFalse
        [string]$companions['jobs']['plan']['outputs']['linux_matrix']|Should -BeExactly '${{ steps.linux_matrix.outputs.matrix }}'
        [string]$warm['with']['matrix_json']|Should -BeExactly '${{ needs.plan.outputs.linux_matrix }}'
        # quietly-readytorun.yml: its own matrix job feeds its image call and its report job.
        $source=$ready['jobs']['linux-matrix']
        @(& $runs $source)|Should -Contain $command
        [string]$source['outputs']['matrix']|Should -BeExactly '${{ steps.matrix.outputs.matrix }}'
        $source.ContainsKey('if')|Should -BeFalse
        @($ready['jobs']['linux-images']['needs']) -join ','|Should -BeExactly 'linux-matrix'
        [string]$ready['jobs']['linux-images']['with']['matrix_json']|Should -BeExactly '${{ needs.linux-matrix.outputs.matrix }}'
        $report=$ready['jobs']['readytorun-linux']
        @($report['needs']) -join ','|Should -BeExactly 'linux-matrix,linux-images,build'
        [string]$report['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.linux-matrix.outputs.matrix) }}'
        ([string]$report['if']).Contains("!cancelled() && needs.linux-matrix.result == 'success' && (")|Should -BeTrue
    }

    It 'runs shared preparation for selected PR tests as well as develop' {
        @($warm['needs']) -join ','|Should -BeExactly 'plan,source-checks'
        [string]$warm['if']|Should -BeExactly "needs.plan.outputs.run_images == 'true'"
        [string]$warm['with']['suites_json']|Should -BeExactly '${{ needs.plan.outputs.image_suites }}'
        [string]$warm['with']['publish_cache']|Should -Match 'refs/heads/develop'
        [string]$warm['with']['publish_cache']|Should -Not -Match 'pull_request'
        [string]$warm['with']['artifact_scope']|Should -BeExactly 'workspace'
        [string]$warm['with']['renew_cache']|Should -BeExactly '${{ needs.plan.outputs.renew_image_caches == ''true'' }}'
        [string]$companions['jobs']['plan']['outputs']['image_suites']|Should -BeExactly '${{ steps.plan.outputs.image_suites }}'
        [string]$companions['jobs']['plan']['outputs']['run_images']|Should -BeExactly '${{ steps.plan.outputs.run_images }}'
    }

    It 'publishes the bundle after archive generation' {
        $prepare=& $stepIndex $imageJob {param($step)$step['name'] -ceq 'Prepare and archive the selected image chains'}
        $upload=& $stepIndex $imageJob {param($step)$step['with'] -and ([string]$step['with']['name']).StartsWith('serard-lab-quietly-prepared-images-')}
        $prepare|Should -BeGreaterOrEqual 0
        $upload|Should -BeGreaterThan $prepare
        [string]$imageJob['steps'][$upload]['with']['overwrite']|Should -BeExactly 'true'
        [string]$imageJob['steps'][$upload]['with']['if-no-files-found']|Should -BeExactly 'error'
        [string]$imageJob['steps'][$upload]['with']['path']|Should -Match 'cache-matched-key.*registry-hit.*images.tar'
    }

    It 'starts Docker on an archive miss and saves a new archive only after a local build' {
        $key=& $stepIndex $imageJob {param($step)$step['id'] -ceq 'image_key'}
        $cache=& $stepIndex $imageJob {param($step)$step['id'] -ceq 'image_cache'}
        $docker=& $stepIndex $imageJob {param($step)$step['uses'] -ceq './.github/actions/cache-ci-layers' -and $step['with']['mode'] -ceq 'restore'}
        $prepare=& $stepIndex $imageJob {param($step)$step['name'] -ceq 'Prepare and archive the selected image chains'}
        $reuse=& $stepIndex $imageJob {param($step)([string]$step['run']).Contains('-ReuseArchive')}
        $save=& $stepIndex $imageJob {param($step)$step['name'] -ceq 'Save the exact final image archive'}
        $key | Should -BeGreaterOrEqual 0
        $cache | Should -BeGreaterThan $key
        $docker | Should -BeGreaterThan $cache
        $prepare | Should -BeGreaterThan $docker
        $reuse | Should -BeGreaterThan $prepare
        $save | Should -BeGreaterThan $reuse
        $steps=$imageJob['steps']
        $steps[$key]['run'] | Should -Match '-CacheKey'
        $steps[$cache]['with']['key'] | Should -BeExactly '${{ steps.image_key.outputs.key }}-lookup'
        $steps[$cache]['with']['restore-keys'].Trim() -split '\r?\n' | Should -BeExactly @('${{ steps.image_key.outputs.key }}-renew-','${{ steps.image_key.outputs.key }}')
        $steps[$cache]['if'] | Should -BeExactly '${{ !inputs.images_only && !inputs.renew_cache }}'
        $steps[$docker]['if'] | Should -BeExactly '${{ !inputs.renew_cache && (inputs.images_only || !steps.image_cache.outputs.cache-matched-key) }}'
        $steps[$prepare]['id'] | Should -BeExactly 'prepare_bundle'
        $steps[$prepare]['if'] | Should -BeExactly '${{ !inputs.images_only && !steps.image_cache.outputs.cache-matched-key }}'
        $steps[$prepare]['run'] | Should -Match '-RenewCache:.*-TransferRegistryReferences -PassThru'
        $steps[$reuse]['if'] | Should -BeExactly '${{ !inputs.images_only && steps.image_cache.outputs.cache-matched-key }}'
        $steps[$reuse]['env']['ARCHIVE_CACHE_KEY'] | Should -BeExactly '${{ steps.image_cache.outputs.cache-matched-key }}'
        $steps[$save]['if'] | Should -BeExactly '${{ steps.prepare_bundle.outputs.registry-hit == ''false'' }}'
        $steps[$save]['with']['path'] | Should -BeExactly $steps[$cache]['with']['path']
        $steps[$save]['with']['key'] | Should -BeExactly '${{ inputs.renew_cache && format(''{0}-renew-{1}-{2}'', steps.image_key.outputs.key, github.run_id, github.run_attempt) || steps.image_key.outputs.key }}'
    }

    It 'saves BuildKit layers only for a missed primary key with changed nonempty indexes' {
        $steps=$imageJob['steps']
        $restore=& $stepIndex $imageJob {param($step)$step['id'] -ceq 'layer_cache'}
        $save=& $stepIndex $imageJob {param($step)$step['uses'] -ceq './.github/actions/cache-ci-layers' -and $step['with']['mode'] -ceq 'save'}
        $restore|Should -BeGreaterOrEqual 0
        $save|Should -BeGreaterThan $restore
        $steps[$restore]['with']['mode']|Should -BeExactly 'restore'
        $steps[$save]['with']['key']|Should -BeExactly '${{ steps.layer_cache.outputs.cache-primary-key }}'
        $condition=$steps[$save]['if']
        $condition|Should -Match ([regex]::Escape("steps.layer_cache.outcome == 'success' && steps.layer_cache.outputs.cache-hit != 'true'"))
        $condition|Should -Match ([regex]::Escape("hashFiles('.cache/ci-buildkit/*/index.json') != ''"))
        $condition|Should -Match ([regex]::Escape("hashFiles('.cache/ci-buildkit/*/index.json') != steps.layer_cache.outputs.restored-indexes"))
        $action=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','actions','cache-ci-layers','action.yml'),[Text.Encoding]::UTF8))
        # DOCKER_HOST names the daemon, so a build or push under the private registry configuration keeps it.
        $setup=@($action['runs']['steps']|Where-Object {[string]$_['uses'] -like 'docker/setup-docker-action@*'})
        $setup.Count|Should -Be 1
        [string]$setup[0]['with']['set-host']|Should -BeExactly 'true'
        $action['outputs']['cache-primary-key']['value']|Should -BeExactly '${{ steps.restore.outputs.cache-primary-key }}'
        $action['outputs']['cache-hit']['value']|Should -BeExactly '${{ steps.restore.outputs.cache-hit }}'
        $action['outputs']['restored-indexes']['value']|Should -BeExactly '${{ steps.enable.outputs.restored-indexes }}'
        $action['runs']['steps'][2]['env']['RESTORED_INDEXES']|Should -BeExactly '${{ hashFiles(''.cache/ci-buildkit/*/index.json'') }}'
    }

    It 'keys the archive by its unique native image plans, independently of suite order and aliases' {
        $export=[IO.Path]::Combine($root,'scripts','Export-CiImageBundle.ps1')
        $probe=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'image-key.ps1')) @'
$ErrorActionPreference='Stop'
@{
    Core=(& $env:IMAGE_EXPORT_SCRIPT -Suite Core -RuntimeIdentifier linux-x64 -CacheKey -InformationAction Ignore)
    WithAlias=(& $env:IMAGE_EXPORT_SCRIPT -Suite Core,Vagrant -RuntimeIdentifier linux-x64 -CacheKey -InformationAction Ignore)
    Alpine=(& $env:IMAGE_EXPORT_SCRIPT -Suite Core -RuntimeIdentifier linux-musl-x64 -CacheKey -InformationAction Ignore)
    CoreAndGit=(& $env:IMAGE_EXPORT_SCRIPT -Suite Core,Git -RuntimeIdentifier linux-x64 -CacheKey -InformationAction Ignore)
    Reordered=(& $env:IMAGE_EXPORT_SCRIPT -Suite Git,Core,Core -RuntimeIdentifier linux-x64 -CacheKey -InformationAction Ignore)
} | ConvertTo-Json -Compress
'@
        $result=Invoke-QuietTestScript -ScriptPath $probe -Environment @{IMAGE_EXPORT_SCRIPT=$export}
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $jsonLine=@($result.Output -split '\r?\n' | Where-Object { $_.TrimStart().StartsWith('{') } | Select-Object -Last 1)
        $jsonLine.Count | Should -Be 1 -Because $result.Output
        $keys=$jsonLine[0] | ConvertFrom-Json
        $keys.Core | Should -Match '\A[0-9a-f]{64}\z'
        $keys.WithAlias | Should -BeExactly $keys.Core
        $keys.Alpine | Should -Not -BeExactly $keys.Core
        $keys.CoreAndGit | Should -Not -BeExactly $keys.Core
        $keys.Reordered | Should -BeExactly $keys.CoreAndGit
    }

    It 'previews archive reuse without opening a receipt or creating the archive directory' {
        $export=[IO.Path]::Combine($root,'scripts','Export-CiImageBundle.ps1')
        $directory=[IO.Path]::Combine($TestDrive,'cache-preview')
        $arguments=@('-Suite','Core','-RuntimeIdentifier','linux-x64','-OutputDirectory',$directory,'-Revision',('e'*40),'-RunId','315','-ReuseArchive','-WhatIf')
        $result=Invoke-QuietTestScript -ScriptPath $export -ArgumentList $arguments
        $result.ExitCode | Should -Be 0 -Because $result.Error
        Test-Path -LiteralPath $directory | Should -BeFalse
    }

    It 'hands off a verified renewed cache key without moving the archive or accepting another run' {
        $export=[IO.Path]::Combine($root,'scripts','Export-CiImageBundle.ps1')
        $import=[IO.Path]::Combine($root,'scripts','Import-CiImageBundle.ps1')
        $planner=[IO.Path]::Combine($root,'scripts','New-CiSuiteImage.ps1')
        $probe=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'archive-receipt-identity.ps1')) @'
$ErrorActionPreference='Stop'
$plan=& $env:PLAN_SCRIPT -Suite Core -RuntimeIdentifier linux-x64 -PlanOnly
@{Fingerprint=$plan.Fingerprint;ArchiveKey=(& $env:EXPORT_SCRIPT -Suite Core -RuntimeIdentifier linux-x64 -CacheKey)} | ConvertTo-Json
'@
        $identity=Invoke-QuietTestScript -ScriptPath $probe -Environment @{PLAN_SCRIPT=$planner;EXPORT_SCRIPT=$export}
        $identity.ExitCode|Should -Be 0 -Because $identity.Error
        $ids=$identity.Output | ConvertFrom-Json
        $key="serard-lab-quietly-ci-archive-v1-linux-x64-$($ids.ArchiveKey)-renew-315-2"
        $directory=[IO.Path]::Combine($TestDrive,'restored-archive')
        $archive=New-QuietTestFile ([IO.Path]::Combine($directory,'images.tar')) 'Fixture image archive'
        $receipt=@{SchemaVersion=2;Revision=('a'*40);RunId='314';RuntimeIdentifier='linux-x64';ArchiveSha256=(Get-FileHash -LiteralPath $archive).Hash;Fingerprints=@($ids.Fingerprint)}
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'bundle.json')) (ConvertTo-Json $receipt)
        $arguments=@('-Suite','Core','-RuntimeIdentifier','linux-x64','-OutputDirectory',$directory,'-Revision',('e'*40),'-RunId','315','-ReuseArchive','-RestoredCacheKey',$key)
        $result=Invoke-QuietTestScript -ScriptPath $export -ArgumentList $arguments
        $result.ExitCode|Should -Be 0 -Because $result.Error
        $handoff=[IO.Path]::Combine($TestDrive,'receipt-only')
        foreach($name in 'bundle.json','handoff.json'){
            $null=New-QuietTestFile ([IO.Path]::Combine($handoff,$name)) (Get-Content -LiteralPath ([IO.Path]::Combine($directory,$name)) -Raw -Encoding utf8)
        }
        $read=@('-Suite','Core','-RuntimeIdentifier','linux-x64','-Directory',$handoff,'-Revision',('e'*40),'-GetCacheKey','-RunId')
        $current=Invoke-QuietTestScript -ScriptPath $import -ArgumentList ($read+@('315'))
        $current.ExitCode|Should -Be 0 -Because $current.Error
        $current.Output.Trim()|Should -BeExactly $key
        $stale=Invoke-QuietTestScript -ScriptPath $import -ArgumentList ($read+@('316'))
        $stale.ExitCode|Should -Not -Be 0
        $stale.Error|Should -Match 'CiImageHandoffIdentityMismatch'
    }

    It 'hands off registry digests without a Docker build and bypasses the registry for a renewal' {
        $fixture=[IO.Path]::Combine($TestDrive,'image-preparation')
        $scripts=[IO.Path]::Combine($fixture,'scripts')
        $lib=[IO.Path]::Combine($scripts,'lib')
        [void][IO.Directory]::CreateDirectory($lib)
        Copy-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','Export-CiImageBundle.ps1')) -Destination $scripts
        Copy-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','lib','WorkspaceJson.psm1')) -Destination ([IO.Path]::Combine($lib,'Common.psm1'))
        Copy-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','lib','TextLines.psm1')) -Destination $lib
        $null=New-QuietTestFile ([IO.Path]::Combine($lib,'CiCompanions.psm1')) @'
function Read-QuietCiCompanions { param($WorkspaceRoot) @{} }
function Invoke-QuietCiSuiteImages {
    [CmdletBinding(SupportsShouldProcess)]
    param($WorkspaceRoot,$Configuration,$Suite,$RuntimeIdentifier,$ContainerRuntime,[switch]$RegistryCache,[switch]$PublishCache,[switch]$ProbeOnly)
    if($env:EXPECT_RENEW -ceq 'true'){
        if($RegistryCache -or $ProbeOnly -or $PublishCache){throw 'Renewal used the registry'}
        return [pscustomobject]@{CacheHit=$false;Chains=@()}
    }
    if(!$RegistryCache -or !$ProbeOnly){throw 'A verified registry image should require only a metadata probe'}
    [pscustomobject]@{CacheHit=$true;Chains=@([pscustomobject]@{Receipt=[pscustomobject]@{Fingerprint=('f'*64);RegistryDigest=('sha256:'+('a'*64))}})}
}
'@
        $null=New-QuietTestFile ([IO.Path]::Combine($lib,'CiImages.psm1')) @'
function Export-QuietCiImageBundle {
    param($WorkspaceRoot,$RuntimeIdentifier,$Directory,$Revision,$RunId,$Receipts)
    [void][IO.Directory]::CreateDirectory($Directory)
    [IO.File]::WriteAllText([IO.Path]::Combine($Directory,'images.tar'),'Built archive',[Text.Encoding]::UTF8)
}
'@
        $export=[IO.Path]::Combine($scripts,'Export-CiImageBundle.ps1')
        $arguments=@('-Suite','Core','-RuntimeIdentifier','linux-x64','-Revision',('e'*40),'-RunId','315','-TransferRegistryReferences')
        $registry=[IO.Path]::Combine($fixture,'registry')
        $reused=Invoke-QuietTestScript -ScriptPath $export -ArgumentList ($arguments+@('-OutputDirectory',$registry)) -Environment @{EXPECT_RENEW='false'}
        $reused.ExitCode|Should -Be 0 -Because $reused.Error
        @(Get-ChildItem -LiteralPath $registry -Name)|Should -BeExactly @('handoff.json')
        $handoff=Get-Content -LiteralPath ([IO.Path]::Combine($registry,'handoff.json')) -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
        $handoff.RegistryDigests[('f'*64)]|Should -BeExactly ('sha256:'+('a'*64))
        $fresh=[IO.Path]::Combine($fixture,'renewed')
        $renewed=Invoke-QuietTestScript -ScriptPath $export -ArgumentList ($arguments+@('-OutputDirectory',$fresh,'-RenewCache')) -Environment @{EXPECT_RENEW='true'}
        $renewed.ExitCode|Should -Be 0 -Because $renewed.Error
        @(Get-ChildItem -LiteralPath $fresh -Name)|Should -BeExactly @('images.tar')
    }

    It 'routes all three producer calls through the same implementation' {
        foreach($job in $warm,$producer,$ready['jobs']['linux-images']){
            [string]$job['uses']|Should -BeExactly './.github/workflows/linux-images.yml'
        }
    }

    It 'requires a verified producer handoff before each Linux consumer starts' {
        foreach($job in $engine['jobs']['linux-result'],$ready['jobs']['readytorun-linux']){
            @($job['needs'])|Should -Contain 'linux-images'
            [string]$job['if']|Should -Match "needs.linux-images.result == 'success'"
            [string]$job['if']|Should -Match "inputs.images_prepared && needs.linux-images.result == 'skipped'"
            $commands=(& $runs $job) -join "`n"
            $commands|Should -Not -Match 'New-Ci(?:Suite)?Image\.ps1|QUIETLY_REGISTRY_TOKEN'
            $load=& $stepIndex $job {param($step)$step['uses'] -ceq './.github/actions/load-ci-image-bundle'}
            $load|Should -BeGreaterOrEqual 0
            $job['steps'][$load]['with']['rid']|Should -BeExactly '${{ matrix.rid }}'
        }
        $action=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','actions','load-ci-image-bundle','action.yml'),[Text.Encoding]::UTF8))
        $restore=@($action['runs']['steps']|Where-Object {$_['uses'] -like 'actions/cache/restore@*'})
        $restore.Count|Should -Be 1
        $restore[0]['with']['key']|Should -BeExactly '${{ steps.key.outputs.cache-key }}'
        $restore[0]['with']['fail-on-cache-miss']|Should -BeExactly 'true'
        $restore[0]['with'].ContainsKey('restore-keys')|Should -BeFalse
        @($companions['jobs']['readytorun']['needs'])|Should -Contain 'images'
        [string]$companions['jobs']['readytorun']['with']['images_prepared']|Should -BeExactly 'true'
    }
}

Describe 'companions-ci.yml manual qualification' {
    BeforeAll {
        $planStep=@($companions['jobs']['plan']['steps']|Where-Object {[string]$_['id'] -ceq 'plan'})[0]
        # Runs the production entry point against a stub that records the actual planner arguments.
        $invokePlanStep={param([string]$EventName,$DraftValue)
            $directory=[IO.Path]::Combine($TestDrive,'plan-step-'+[guid]::NewGuid().ToString('N'))
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,'scripts','New-CiImpactPlan.ps1')) @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$Base,[string]$Revision,[string]$Event,[string[]]$Suite,[string]$OutputPath,[string]$PullRequestBody,[switch]$Draft)
[IO.File]::WriteAllText($env:RECORDED_CALL,(ConvertTo-Json -Compress -InputObject ([ordered]@{Bound=@($PSBoundParameters.Keys|Where-Object {$_ -cne 'Confirm'}|Sort-Object);Base=$Base;Revision=$Revision;Event=$Event;Suite=@($Suite);Body=$PullRequestBody;Draft=[bool]$Draft})))
'@
            Copy-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','Invoke-GitHubCiPlan.ps1')) -Destination ([IO.Path]::Combine($directory,'scripts'))
            $step=[IO.Path]::Combine($directory,'step.ps1')
            $null=New-QuietTestFile $step ("Set-Location -LiteralPath `$PSScriptRoot`n"+[string]$planStep['run'])
            $output=[IO.Path]::Combine($directory,'called.json')
            $payloadPath=[IO.Path]::Combine($directory,'event.json')
            $data=@{before='a'*40;pull_request=@{number=42;body="Résumé`n~~~`n- [x] raw`n~~~";head=@{sha='c'*40};base=@{sha='a'*40}}}
            if($null -ne $DraftValue){$data.pull_request.draft=$DraftValue}
            [IO.File]::WriteAllText($payloadPath,(ConvertTo-Json $data -Depth 5 -Compress))
            $run=Invoke-QuietTestScript -ScriptPath $step -Environment @{
                GITHUB_EVENT_NAME=$EventName;GITHUB_SHA=('b'*40);GITHUB_OUTPUT=[IO.Path]::Combine($directory,'outputs.txt')
                GITHUB_EVENT_PATH=$payloadPath;GITHUB_REF='refs/pull/42/merge';RECORDED_CALL=$output;DISPATCH_SUITES='Core,Git'
            } -TimeoutSeconds 120
            $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
            [IO.File]::ReadAllText($output)|ConvertFrom-Json
        }
    }

    It 'accepts a manual dispatch whose suites input defaults to every companion' {
        $companions['on'].Keys|Should -Contain 'workflow_dispatch'
        $declared=$companions['on']['workflow_dispatch']['inputs']['suites']
        [string]$declared['type']|Should -BeExactly 'string'
        [string]$declared['required']|Should -BeExactly 'false'
        [string]$declared['default']|Should -BeExactly 'all'
        @($companions['on']['workflow_dispatch']['inputs'].Keys) -join ','|Should -BeExactly 'suites'
    }

    It 'forwards the dispatch input, not a base, to the planner' {
        [string]$planStep['env']['DISPATCH_SUITES']|Should -BeExactly '${{ inputs.suites }}'
        $called=& $invokePlanStep 'workflow_dispatch'
        ($called.Bound -join ',')|Should -BeExactly 'Event,OutputPath,Revision,Suite'
        $called.Event|Should -BeExactly 'workflow_dispatch'
        ($called.Suite -join ',')|Should -BeExactly 'Core,Git'
        $called.Revision|Should -BeExactly ('b'*40)
    }

    It 'plans <EventName> from the diff base, without a suite' -ForEach @(@{EventName='pull_request'},@{EventName='push'}) {
        $called=& $invokePlanStep $EventName
        ($called.Bound -join ',')|Should -BeExactly $(if($EventName -ceq 'pull_request'){'Base,Draft,Event,OutputPath,PullRequestBody,Revision'}else{'Base,Event,OutputPath,Revision'})
        $called.Draft|Should -BeFalse -Because 'a payload without a draft state plans the full selection'
        if($EventName -ceq 'pull_request'){$called.Body|Should -BeExactly "Résumé`n~~~`n- [x] raw`n~~~"}
        $called.Base|Should -BeExactly ('a'*40)
        $called.Event|Should -BeExactly $EventName
    }

    It 'plans a draft only when the pull request payload says <Label>' -ForEach @(
        @{Label='draft: true';Value=$true;Expected=$true},@{Label='draft: false';Value=$false;Expected=$false},
        @{Label='a draft that is not a boolean';Value='yes';Expected=$false},@{Label='draft: 0';Value=0;Expected=$false}
    ) {
        $called=& $invokePlanStep 'pull_request' $Value
        $called.Draft|Should -Be $Expected
        ($called.Bound -join ',')|Should -BeExactly 'Base,Draft,Event,OutputPath,PullRequestBody,Revision'
    }

    It 'runs nothing for a draft, plans it when it leaves the draft state, and never reports the required check for a draft' {
        (@($companions['on']['pull_request']['types']) -join ',')|Should -BeExactly 'opened,synchronize,reopened,edited,ready_for_review'
        [string]$companions['jobs']['plan']['outputs']['draft']|Should -BeExactly '${{ steps.plan.outputs.draft }}'
        $status=$companions['jobs']['ci-status']
        $titleOnly="github.event.action == 'edited' && github.event.changes.body == null && github.event.changes.base == null"
        [string]$status['name']|Should -BeExactly ('${{ ('+$titleOnly+') && ''Quietly unchanged CI'' || (github.event.pull_request.draft || needs.plan.outputs.draft == ''true'') && ''Quietly draft CI'' || ''Quietly required CI'' }}')
        @($status['needs'])|Should -Contain 'plan'
        [string]$status['if']|Should -BeExactly ('${{ always() && !('+$titleOnly+') && !github.event.pull_request.draft }}')
        # Only the jobs that start on their own and the gate read the draft state; every other job stops on a skipped plan.
        foreach($name in @($companions['jobs'].Keys|Where-Object {$_ -cnotin 'ci-status','plan','source-checks'})){
            ([string]$companions['jobs'][$name]['if'])|Should -Not -Match 'draft' -Because "$name follows the plan flags"
        }
    }

    It 'skips every job of a title-only edit, in a group that cancels no run' {
        $titleOnly="github.event.action == 'edited' && github.event.changes.body == null && github.event.changes.base == null"
        [string]$companions['concurrency']['group']|Should -BeExactly ('quietly-companions-${{ github.event_name == ''pull_request'' && !('+$titleOnly+') && github.ref || github.run_id }}')
        [string]$companions['concurrency']['cancel-in-progress']|Should -BeExactly '${{ github.event_name == ''pull_request'' }}'
        # A job without needs starts on its own, so it carries the condition; every other job stops on a skipped plan.
        $roots=@($companions['jobs'].Keys|Where-Object {!$companions['jobs'][$_].ContainsKey('needs')}|Sort-Object -CaseSensitive)
        $roots -join ','|Should -BeExactly 'plan,source-checks'
        foreach($name in $roots){[string]$companions['jobs'][$name]['if']|Should -BeExactly ('${{ !('+$titleOnly+') && !github.event.pull_request.draft }}')}
        foreach($name in @($companions['jobs'].Keys|Where-Object {$_ -cnotin $roots -and $_ -cne 'ci-status'})){
            $job=$companions['jobs'][$name]
            @($job['needs'])|Should -Contain 'plan' -Because "$name stops when the plan is skipped"
            $condition=[string]$job['if']
            # A status function replaces the default success condition: such a job must name the plan result itself.
            if($condition -cmatch 'always\(\)|cancelled\(\)'){$condition|Should -Match ([regex]::Escape("needs.plan.result == 'success'")) -Because "$name overrides the default success condition"}
        }
    }

    It 'runs the whole check registry before any campaign and stores the ScriptAnalyzer findings' {
        $shapeOf={param($Job)@($Job['steps']|ForEach-Object {if($_['uses']){([string]$_['uses']) -creplace '@.*\z',''}else{[string]$_['run']}}) -join ' | '}
        $job=$companions['jobs']['source-checks']
        $job.ContainsKey('needs')|Should -BeFalse -Because 'it runs alongside planning'
        [string]$job['runs-on']|Should -BeExactly 'ubuntu-26.04'
        [int]$job['timeout-minutes']|Should -Be 20
        # actions/cache, not its restore half: no other job stores the findings.
        (& $shapeOf $job)|Should -BeExactly 'actions/checkout | ./.github/actions/setup-powershell | ./.github/actions/cache-resources | ./.github/actions/cache-test-tools | actions/cache | ./scripts/Invoke-WorkspaceChecks.ps1'
        $analysis=@($job['steps'])[4]['with']
        [string]$analysis['path']|Should -BeExactly '.cache/script-analysis/*.json' -Because 'only the per-file documents are cached, never the runs/ scratch directory'
        [string]$analysis['key']|Should -BeExactly 'serard-lab-quietly-script-analysis-${{ runner.os }}-${{ github.run_id }}-${{ github.run_attempt }}'
        ([string]$analysis['restore-keys']).Trim()|Should -BeExactly 'serard-lab-quietly-script-analysis-${{ runner.os }}-' -Because 'documents are keyed by file and analyzer configuration content'
        # The docs check keeps the workflow map only: the registry runs here, once per revision.
        @((& $load 'scripts-docs-check.yml')['jobs'].Keys) -join ','|Should -BeExactly 'diagrams'
    }

    It 'replans edits and gates the strict ReadyToRun call' {
        $companions['on']['pull_request']['types'] | Should -Contain 'edited'
        $companions['jobs']['readytorun']['if'] | Should -Match "needs.plan.outputs.run_readytorun == 'true'"
        $companions['jobs']['readytorun']['with']['require_complete'] | Should -Be 'true'
        $companions['jobs']['ci-status']['needs'] | Should -Contain 'readytorun'
        $companions['jobs']['products']['with']['run_preview'] | Should -BeExactly '${{ matrix.run_preview }}'
    }

    It 'retains ReadyToRun reports after either comparison outcome and leaves build failures to diagnostics' {
        foreach ($job in $ready['jobs']['readytorun'],$ready['jobs']['readytorun-linux']) {
            $steps = @($job['steps'])
            $comparison = @($steps | Where-Object { $_['id'] -ceq 'comparison' })
            $comparison.Count | Should -Be 1
            $comparison[0]['run'] | Should -Match 'REQUIRE_COMPLETE'
            $comparison[0]['run'] | Should -Match 'ReadyToRunComparisonMissing'
            $reports = @($steps | Where-Object { $_['with'] -and $_['with']['path'] -like 'artifacts/coldstart*' })
            $reports.Count | Should -Be 1
            $reports[0]['if'] | Should -BeExactly "`${{ !cancelled() && (steps.comparison.outcome == 'success' || steps.comparison.outcome == 'failure') }}"
            $reports[0]['with']['if-no-files-found'] | Should -BeExactly 'warn'
        }
    }

    It 'restores the pinned Core resources before installing either benchmark variant' {
        foreach ($job in 'readytorun','readytorun-linux') {
            $steps = @($ready['jobs'][$job]['steps'])
            $restore = @($steps | Where-Object { [string]$_['run'] -match '^\./scripts/Initialize-Workspace\.ps1 -Restore\s*$' })
            $restore.Count | Should -Be 1
            $restore[0]['if'] | Should -BeNullOrEmpty
            $builds = @($steps | Where-Object { [string]$_['run'] -match '\./scripts/New-IlCandidate\.ps1' -or $_['uses'] -ceq './.github/actions/load-ci-build' })
            $builds.Count | Should -Be 2
            foreach ($build in $builds) {
                [Array]::IndexOf($steps, $restore[0]) | Should -BeLessThan ([Array]::IndexOf($steps, $build))
            }
        }
    }

    It 'compares the default ReadyToRun build, as the baseline, with an IL candidate on <Job>' -ForEach @(
        @{Job='readytorun';Gate='Invoke-ColdStartGate'},@{Job='readytorun-linux';Gate='Invoke-ContainerColdStartWorker'}
    ) {
        $runs = @($ready['jobs'][$Job]['steps'] | ForEach-Object { [string]$_['run'] })
        @($runs -match 'Build-Workspace\.ps1').Count | Should -Be 0 -Because 'the installed shared build is the baseline'
        @($runs -match '\./scripts/New-IlCandidate\.ps1 -SharedBuild ').Count | Should -Be 1
        $comparison = @($runs -match "\./scripts/$Gate\.ps1")
        $comparison.Count | Should -Be 1
        $comparison[0] | Should -Match '-BaselineLabel readytorun -CandidateModule \$env:CANDIDATE_MODULE -CandidateLabel il '
    }

    It 'uses direct A/B for PR qualification and offers A/A explicitly on manual dispatch' {
        $manual = $ready['on']['workflow_dispatch']['inputs']['aa_control']
        [string]$manual['type'] | Should -BeExactly 'boolean'
        [string]$manual['default'] | Should -BeExactly 'false'
        [string]$ready['on']['workflow_call']['inputs']['aa_control']['default'] | Should -BeExactly 'false'
        $companions['jobs']['readytorun']['with'].ContainsKey('aa_control') | Should -BeFalse
        foreach ($job in $ready['jobs']['readytorun'], $ready['jobs']['readytorun-linux']) {
            $comparison = $job['steps'] | Where-Object { $_['id'] -ceq 'comparison' }
            [string]$comparison['env']['AA_CONTROL'] | Should -BeExactly '${{ inputs.aa_control }}'
            $comparison['run'] | Should -Match ([regex]::Escape('-SkipAaControl:($env:AA_CONTROL -cne ''true'')'))
            $comparison['run'] | Should -Match 'if \(\$env:REQUIRE_COMPLETE -ceq ''true''\) \{ throw \}'
        }
    }
}

Describe 'companions-ci.yml qualification ordering' {
    It 'starts product qualification only after successful image preparation' {
        $products=$companions['jobs']['products']
        @($products['needs'])|Should -Contain 'images'
        $guard=[string]$products['if']
        foreach($clause in @('always()','!cancelled()',"needs.images.result == 'success'","needs.plan.result == 'success'","needs.source-checks.result == 'success'","needs.plan.outputs.run_products == 'true'")){
            $guard.Contains($clause)|Should -BeTrue -Because $clause
        }
    }

    It 'tells every per-suite call whether the warm-up owned the images' {
        [string]$companions['jobs']['products']['with']['images_prepared']|Should -BeExactly '${{ needs.images.result == ''success'' }}'
    }

    It 'reports the warm-up result to the required status' {
        @($companions['jobs']['ci-status']['needs'])|Should -Contain 'images'
    }
}

Describe 'companions-ci.yml script-only plans' {
    It 'exposes the plan output <Name> from the plan step' -ForEach @(
        @{Name='tooling_scope'},@{Name='script_tests'},@{Name='script_test_workers'},@{Name='script_mutation_targets'},@{Name='script_mutation_no_input_cache'},@{Name='run_tooling'},
        @{Name='run_shared_build'},@{Name='tooling_requires_build'},@{Name='draft'}
    ) {
        [string]$companions['jobs']['plan']['outputs'][$Name]|Should -BeExactly ('${{ steps.plan.outputs.'+$Name+' }}')
    }

    It 'starts the tooling after the plan and the source checks' {
        $tooling=$companions['jobs']['tooling-only']
        [string]$tooling['name']|Should -BeExactly 'Development & Infrastructural scripts' -Because 'GitHub shows it before each job of tooling-ci.yml'
        (@($tooling['needs'])|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'build-windows,plan,source-checks'
        $guard=[string]$tooling['if']
        foreach($clause in @('always()','!cancelled()',"needs.plan.result == 'success'","needs.source-checks.result == 'success'","needs.plan.outputs.run_tooling == 'true'")){
            $guard.Contains($clause)|Should -BeTrue -Because $clause
        }
    }

    It 'passes the planned selection <Name> to tooling-ci.yml' -ForEach @(
        @{Name='scope';Source='tooling_scope'},@{Name='script_tests';Source='script_tests'},@{Name='script_mutation_targets';Source='script_mutation_targets'}
    ) {
        $with=$companions['jobs']['tooling-only']['with']
        (@($with.Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'build_artifact,mutation_parallel,reuse_results,scope,script_mutation_no_input_cache,script_mutation_targets,script_test_workers,script_tests'
        [string]$with[$Name]|Should -BeExactly ('${{ needs.plan.outputs.'+$Source+' }}')
    }

    It 'lets only a pull request reuse earlier green results, in the products and in tooling' {
        foreach($name in 'products','tooling-only'){
            [string]$companions['jobs'][$name]['with']['reuse_results']|Should -BeExactly "`${{ github.event_name == 'pull_request' }}" -Because $name
        }
    }

    It 'passes the cache choice as a boolean to tooling' {
        $companions['jobs']['tooling-only']['with']['script_mutation_no_input_cache']|Should -BeExactly '${{ needs.plan.outputs.script_mutation_no_input_cache == ''true'' }}'
    }

    It 'consumes the companion checks matrix and makes its results required' {
        $job=$companions['jobs']['companion-checks']
        $job['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.plan.outputs.companion_checks) }}'
        $job['strategy']['max-parallel']|Should -BeExactly '${{ needs.plan.outputs.mutation_parallel == ''true'' && 6 || 1 }}'
        $job['with']['campaign']|Should -BeExactly '${{ matrix.campaign }}'
        $companions['jobs']['ci-status']['needs']|Should -Contain 'companion-checks'
    }

    It 'makes the engine mutation batches and their merged report required, at 100 % each' {
        $needs=@($companions['jobs']['ci-status']['needs'])
        foreach($name in 'engine-mutation','engine-mutation-report'){
            $needs|Should -Contain $name
            $job=$companions['jobs'][$name]
            $job.ContainsKey('continue-on-error')|Should -BeFalse -Because $name
            $measures=@($job['steps']|Where-Object {[string]$_['run'] -clike '*Measure-EngineQualification.ps1*' -and [string]$_['run'] -cnotlike '* -Reuse *'})
            $measures.Count|Should -Be 1 -Because $name
            [string]$measures[0]['run']|Should -Match ' -Target 100$' -Because $name
            $measures[0].ContainsKey('continue-on-error')|Should -BeFalse -Because $name
        }
        [string]$companions['jobs']['engine-mutation']['if']|Should -Match "needs\.plan\.outputs\.run_engine_mutation == 'true'"
        [string]$companions['jobs']['engine-mutation']['if']|Should -Not -Match 'github\.event_name'
        @($companions['jobs']['engine-mutation-report']['needs'])|Should -Contain 'engine-mutation'
    }

    It 'runs every batch of the count that the mutation command splits the engine into' {
        $job=$companions['jobs']['engine-mutation']
        $run=[string]@($job['steps']|Where-Object {[string]$_['run'] -clike './scripts/Measure-EngineQualification.ps1 -Measure Mutation *'})[0]['run']
        $run|Should -Match ' -BatchCount [0-9]+ '
        $count=[int][regex]::Match($run,' -BatchCount ([0-9]+) ').Groups[1].Value
        $matrix=[string]$job['strategy']['matrix']['batch']
        $matrix|Should -Match 'fromJson\(needs.engine-coverage.outputs.pending \|\|'
        (ConvertFrom-Json ([regex]::Match($matrix,'\[[0-9,]+\]').Value))|Should -Be @(1..$count)
        $pre=@($companions['jobs']['engine-coverage']['steps']|Where-Object {$_['id'] -ceq 'prefilter'})[0]
        $pre['run']|Should -Match " -BatchCount $count -Concurrency 4 "
        $pre['if']|Should -BeExactly "steps.previous_matrix.outcome == 'success'"
        $seed=@($companions['jobs']['engine-coverage']['steps']|Where-Object {$_['id'] -ceq 'matrix_seed'})[0]
        $seed['if']|Should -Match "needs.plan.outputs.run_engine_mutation == 'true'"
        $context=@($companions['jobs']['engine-coverage']['steps']|Where-Object {$_['id'] -ceq 'coverage_context'})[0]
        $context['env']['COVERAGE_INPUTS']|Should -Match 'scripts/lib/EngineQualification\.psm1'
        $context['env']['COVERAGE_INPUTS']|Should -Not -Match 'scripts/lib/\*\.psm1'
        $companions['jobs']['engine-mutation-report']['if']|Should -Match "needs.engine-coverage.outputs.pending == '\[\]'"
        [string]$job['name']|Should -BeExactly ('Engine mutation (batch ${{ matrix.batch }} of '+$count+')')
    }

    It 'merges, for each batch, the report that the plan of this attempt names' {
        $job=$companions['jobs']['engine-mutation-report']
        @($job['needs'])|Should -Contain 'engine-coverage'
        $merge=@($job['steps']|Where-Object {[string]$_['run'] -clike './scripts/Measure-EngineQualification.ps1 -Merge *'})
        $merge.Count|Should -Be 1
        # A rerun finds the reports of its earlier attempts beside its own, so the merge must know which batches ran now.
        [string]$merge[0]['env']['PENDING']|Should -BeExactly '${{ needs.engine-coverage.outputs.pending }}'
        [string]$merge[0]['run']|Should -Match ' -Pending \$env:PENDING ' -Because 'the expression never enters the command line'
        $download=@($job['steps']|Where-Object {([string]$_['uses']).StartsWith('actions/download-artifact@',[StringComparison]::Ordinal)})
        $download.Count|Should -Be 1
        [string]$download[0]['with']['pattern']|Should -BeExactly 'serard-lab-quietly-engine-mutation-Windows-batch*' -Because 'it takes the reports of the jobs and the ones that the plan restored'
        $restored=@($companions['jobs']['engine-coverage']['steps']|Where-Object {[string]$_['with']?['name'] -ceq 'serard-lab-quietly-engine-mutation-Windows-batch-reused'})
        $restored.Count|Should -Be 1
        [string]$restored[0]['with']['overwrite']|Should -BeExactly 'true' -Because 'each attempt replaces the reports that the plan before it restored'
    }

    It 'gives each mutation batch the shared build, whose engine its process cases start' {
        $job=$companions['jobs']['engine-mutation']
        $job['runs-on']|Should -BeExactly 'windows-2025'
        @($job['needs'])|Should -Contain 'build-windows'
        $steps=@($job['steps'])
        $loads=@($steps|Where-Object {$_['uses'] -ceq './.github/actions/load-ci-build'})
        $loads.Count|Should -Be 1
        $loads[0]['with']['artifact']|Should -BeExactly '${{ needs.build-windows.outputs.artifact }}'
        [string]$loads[0]['if']|Should -BeExactly '${{ steps.reuse.outputs.reused != ''true'' }}' -Because 'only a batch that reuses its previous report starts no engine'
        $loads[0].ContainsKey('continue-on-error')|Should -BeFalse
        $restore=[array]::IndexOf($steps,@($steps|Where-Object {$_['run'] -ceq './scripts/Initialize-Workspace.ps1 -Restore'})[0])
        $measure=[array]::IndexOf($steps,@($steps|Where-Object {[string]$_['run'] -clike './scripts/Measure-EngineQualification.ps1 -Measure Mutation *'})[0])
        $restore|Should -BeGreaterThan -1
        [array]::IndexOf($steps,$loads[0])|Should -BeGreaterThan $restore
        [array]::IndexOf($steps,$loads[0])|Should -BeLessThan $measure
    }

    It 'reuses the previous report of a batch before its setup, never in a manual run' {
        $job=$companions['jobs']['engine-mutation']
        $steps=@($job['steps'])
        $name='serard-lab-quietly-engine-mutation-${{ runner.os }}-batch${{ matrix.batch }}'
        $seed=@($steps|Where-Object {$_['id'] -ceq 'seed'})
        $seed.Count|Should -Be 1
        [string]$seed[0]['if']|Should -BeExactly '${{ github.event_name != ''workflow_dispatch'' }}'
        [string]$seed[0]['continue-on-error']|Should -BeExactly 'true' -Because 'a failed lookup only costs time: the batch then runs'
        [string]$seed[0]['env']['SEED_NAME']|Should -BeExactly $name
        # The same scopes as the script mutation: its own branch, the base branch and the default branch.
        $script=(& $load 'tooling-ci.yml')['jobs']['script-mutation']
        $reference=@($script['steps']|Where-Object {$_['id'] -ceq 'seed'})[0]
        [string]$seed[0]['run']|Should -BeExactly ([string]$reference['run'])
        foreach($key in 'GH_TOKEN','HEAD_REPOSITORY_ID','HEAD_BRANCH','BASE_BRANCH','DEFAULT_BRANCH'){[string]$seed[0]['env'][$key]|Should -BeExactly ([string]$reference['env'][$key]) -Because $key}
        $download=@($steps|Where-Object {([string]$_['uses']).StartsWith('actions/download-artifact@',[StringComparison]::Ordinal)})
        $download.Count|Should -Be 1
        [string]$download[0]['with']['name']|Should -BeExactly $name
        [string]$download[0]['with']['run-id']|Should -BeExactly '${{ steps.seed.outputs.run-id }}'
        [string]$download[0]['continue-on-error']|Should -BeExactly 'true'
        $upload=@($steps|Where-Object {([string]$_['uses']).StartsWith('actions/upload-artifact@',[StringComparison]::Ordinal)})
        [string]$upload[0]['with']['name']|Should -BeExactly $name -Because 'the report of this run is the one the next run reuses'
        $reuse=@($steps|Where-Object {$_['id'] -ceq 'reuse'})
        $reuse.Count|Should -Be 1
        foreach($step in $download[0],$reuse[0]){[string]$step['if']|Should -BeExactly '${{ steps.seed.outputs.run-id != '''' }}'}
        $reuse[0].ContainsKey('continue-on-error')|Should -BeFalse
        $measure=@($steps|Where-Object {[string]$_['run'] -clike './scripts/Measure-EngineQualification.ps1 -Measure Mutation *'})[0]
        ([string]$reuse[0]['run']).Replace(' -Reuse '+[string]$download[0]['with']['path']+' -OutputPath $env:GITHUB_OUTPUT','')|Should -BeExactly ([string]$measure['run']) -Because 'both must name the same batch, count and workers'
        $at={param($step)[array]::IndexOf($steps,$step)}
        (& $at $seed[0])|Should -BeLessThan (& $at $download[0])
        (& $at $download[0])|Should -BeLessThan (& $at $reuse[0])
        (& $at $upload[0])|Should -BeGreaterThan (& $at $measure)
        [string]$upload[0]['if']|Should -BeExactly 'always()'
        # Everything between the reuse and the upload is the work that a reused batch skips.
        foreach($step in $steps[((& $at $reuse[0])+1)..(& $at $measure)]){[string]$step['if']|Should -BeExactly '${{ steps.reuse.outputs.reused != ''true'' }}'}
    }

    It 'starts the mutation batches only after a coverage the run measures has passed: <Case>' -ForEach @(
        @{Case='coverage passed';Mutation='true';Coverage='true';Report='success';Artifact='7';Starts=$true}
        @{Case='coverage under its target';Mutation='true';Coverage='true';Report='failure';Artifact='7';Starts=$false}
        @{Case='coverage cancelled';Mutation='true';Coverage='true';Report='cancelled';Artifact='7';Starts=$false}
        @{Case='coverage planned but skipped';Mutation='true';Coverage='true';Report='skipped';Artifact='7';Starts=$false}
        @{Case='campaign alone';Mutation='true';Coverage='false';Report='skipped';Artifact='7';Starts=$true}
        @{Case='campaign alone, no build to install';Mutation='true';Coverage='false';Report='skipped';Artifact='';Starts=$false}
        @{Case='no campaign';Mutation='false';Coverage='false';Report='skipped';Artifact='7';Starts=$false}
        @{Case='coverage alone, when a changed workflow alone qualifies Core';Mutation='false';Coverage='true';Report='success';Artifact='7';Starts=$false}
    ) {
        $job=$companions['jobs']['engine-mutation']
        @($job['needs'])|Should -Contain 'engine-coverage-report'
        $values=[ordered]@{'!cancelled()'='$true';'needs.plan.result'="'success'";'needs.source-checks.result'="'success'"
            'needs.engine-coverage.result'="'success'";'needs.engine-coverage.outputs.pending'="'[2]'"
            'needs.plan.outputs.run_engine_mutation'="'$Mutation'";'needs.plan.outputs.run_engine_coverage'="'$Coverage'"
            'needs.engine-coverage-report.result'="'$Report'";'needs.build-windows.outputs.artifact'="'$Artifact'";'&&'='-and';'||'='-or';'!='='-cne';'=='='-ceq'}
        $expression=([string]$job['if']) -creplace '\A\$\{\{ | \}\}\z',''
        foreach($name in $values.Keys){$expression=$expression.Replace($name,$values[$name])}
        $expression|Should -Not -Match 'needs\.|\(\)|!' -Because 'every term of the condition is known here'
        (& ([scriptblock]::Create($expression)))|Should -Be $Starts
    }

    It 'makes the engine coverage of both hosts and its merged report required, at 100 %' {
        $needs=@($companions['jobs']['ci-status']['needs'])
        foreach($name in 'engine-coverage','engine-coverage-report'){
            $needs|Should -Contain $name
            $companions['jobs'][$name].ContainsKey('continue-on-error')|Should -BeFalse -Because $name
        }
        $measures=@($companions['jobs']['engine-coverage-report']['steps']|Where-Object {[string]$_['run'] -clike '*Measure-EngineQualification.ps1*'})
        $measures.Count|Should -Be 1
        [string]$measures[0]['run']|Should -Match ' -Target 100$'
        $measures[0].ContainsKey('continue-on-error')|Should -BeFalse
    }

    It 'has no layout-tests or distribution job and no output that starts one' {
        foreach($name in 'layout-tests','distribution'){$companions['jobs'].ContainsKey($name)|Should -BeFalse -Because $name}
        foreach($name in 'run_layout','run_distribution'){$companions['jobs']['plan']['outputs'].ContainsKey($name)|Should -BeFalse -Because $name}
        @($companions['jobs']['ci-status']['needs'])|Should -Not -Contain 'layout-tests'
    }

    It 'keeps every product and smoke job behind the source checks' -ForEach @(@{Job='products'},@{Job='smokes'}) {
        @($companions['jobs'][$Job]['needs'])|Should -Contain 'source-checks'
        [string]$companions['jobs'][$Job]['if']|Should -Match "needs\.source-checks\.result == 'success'"
    }
}

Describe 'ci.yml Linux matrix resources' {
    It 'restores the pinned resource archives before resolving the companion catalogue' {
        $job=$engine['jobs']['linux-matrix']
        # The bootstrap action restores the archives, after the pinned host and the container runtime.
        $cacheIndex=& $stepIndex $job {param($step)$step['uses'] -ceq './.github/actions/bootstrap'}
        $matrixIndex=& $stepIndex $job {param($step)$step['id'] -ceq 'matrix'}
        $cacheIndex|Should -BeGreaterOrEqual 0
        $cacheIndex|Should -BeLessThan $matrixIndex
        $job['steps'][$matrixIndex]['run']|Should -Match 'Initialize-CiCompanions.ps1'
    }
}

Describe 'ci.yml per-suite producer' {
    It 'declares images_prepared as an optional boolean defaulting to false' {
        $declared=$engine['on']['workflow_call']['inputs']['images_prepared']
        [string]$declared['type']|Should -BeExactly 'boolean'
        [string]$declared['required']|Should -BeExactly 'false'
        [string]$declared['default']|Should -BeExactly 'false'
    }

    It 'skips its producer when the caller prepared the images' {
        ([string]$producer['if']).Contains('!inputs.images_prepared')|Should -BeTrue
        ([string]$producer['with']['publish_cache']).Contains("github.ref == 'refs/heads/develop'")|Should -BeTrue
    }

}

Describe 'Shared build artifact' {
    It 'compiles product code in shared-build.yml alone: every other workflow only verifies an installed build' {
        $compilers=@(foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Filter '*.yml' -File){
            $workflow=& $load $file.Name
            foreach($name in @($workflow['jobs'].Keys)){
                if(!$workflow['jobs'][$name].ContainsKey('steps')){continue}
                foreach($step in @($workflow['jobs'][$name]['steps'])){
                    foreach($line in ([string]$step['run']) -split '\r?\n'){
                        if($line -cmatch 'Build-Workspace\.ps1' -and $line -cnotmatch '\s-RequireVerifiedBuild(?:\s|$)'){$file.Name+'/'+$name}
                        if($line -cmatch 'New-IlCandidate\.ps1' -and $line -cnotmatch '\s-SharedBuild(?:\s|$)'){$file.Name+'/'+$name}
                        if($line -cmatch 'Test-CoreIndependence\.ps1' -and $line -cnotmatch '\s-BuildArtifactDirectory\s'){$file.Name+'/'+$name}
                        if($line -cmatch 'Invoke-ComponentCheck\.ps1' -and $line -cnotmatch '\s-(?:SkipBuild|ValidateOnly)(?:\s|$)'){$file.Name+'/'+$name}
                    }
                }
            }
        })
        $compilers -join ','|Should -BeExactly 'shared-build.yml/build'
    }

    It 'loads a build only in a job that needs its producer, or in a workflow whose caller must hand it over' {
        $seen=0
        foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Filter '*.yml' -File){
            $workflow=& $load $file.Name
            foreach($name in @($workflow['jobs'].Keys)){
                $job=$workflow['jobs'][$name]
                $artifacts=@(if($job.ContainsKey('steps')){$job['steps']|Where-Object {$_['uses'] -ceq './.github/actions/load-ci-build'}|ForEach-Object {[string]$_['with']['artifact']}}elseif($job.ContainsKey('with') -and $job['with'].ContainsKey('build_artifact')){[string]$job['with']['build_artifact']})
                foreach($artifact in $artifacts){
                    $seen++
                    if($artifact -ceq '${{ inputs.build_artifact }}'){
                        # Neither workflow can start without a caller, and every caller passes the build of its own run.
                        $file.Name|Should -BeIn 'tooling-ci.yml','workspace-component-ci.yml'
                        (@($workflow['on'].Keys) -join ',')|Should -BeExactly 'workflow_call'
                        continue
                    }
                    $producers=if($artifact -ceq '${{ needs[matrix.build].outputs.artifact }}'){@($job['strategy']['matrix']['include']|ForEach-Object {[string]$_['build']})}else{
                        $artifact|Should -Match 'needs\.build(?:-windows)?\.outputs\.artifact \}\}\z'
                        [regex]::Match($artifact,'needs\.([a-z-]+)\.outputs').Groups[1].Value
                    }
                    foreach($producer in $producers){
                        @($job['needs'])|Should -Contain $producer -Because "$($file.Name)/$name installs the build of $producer"
                        [string]$workflow['jobs'][$producer]['uses']|Should -BeExactly './.github/workflows/shared-build.yml'
                    }
                }
            }
        }
        $seen|Should -BeGreaterThan 15
    }

    It 'gives every call of a workflow that compiles nothing the build of its run' {
        foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Filter '*.yml' -File){
            $jobs=(& $load $file.Name)['jobs']
            foreach($name in @($jobs.Keys)){
                if(([string]$jobs[$name]['uses']) -cmatch '/(?:tooling-ci|workspace-component-ci)\.yml\z'){$jobs[$name]['with'].ContainsKey('build_artifact')|Should -BeTrue -Because "$($file.Name)/$name"}
            }
        }
        [string](& $load 'workspace-component-ci.yml')['on']['workflow_call']['inputs']['build_artifact']['required']|Should -BeExactly 'true'
        # An empty ID would make download-artifact fetch every artifact of the run.
        $action=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','actions','load-ci-build','action.yml'),[Text.Encoding]::UTF8))
        $guard=@($action['runs']['steps'])[0]
        $guard['if']|Should -BeExactly "inputs.artifact == ''"
        $guard['run']|Should -BeExactly "throw 'SharedBuildArtifactRequired'"
    }

    It 'measures the engine coverage of each host on the build of its own system' {
        $job=$companions['jobs']['engine-coverage']
        $use=@($job['steps']|Where-Object {$_['id'] -ceq 'reuse'})[0]
        $use['if']|Should -BeExactly "github.event_name == 'pull_request'"
        $use['with']['kind']|Should -BeExactly 'engine-coverage'
        $use['with']['matrix']|Should -BeExactly '${{ toJson(matrix) }}'
        $measure=@($job['steps']|Where-Object {$_['name'] -ceq 'Measure the line and branch coverage of the engine'})[0]
        $measure['if']|Should -BeExactly "steps.reuse.outputs.reused != 'true'"
        (@($job['strategy']['matrix']['include']|ForEach-Object {[string]$_['runner']+'='+[string]$_['build']}) -join ',')|Should -BeExactly 'windows-2025=build-windows,ubuntu-26.04=build-linux'
        [string]$job['runs-on']|Should -BeExactly '${{ matrix.runner }}'
        foreach($producer in 'build-windows','build-linux'){[string]$job['if']|Should -Match ([regex]::Escape("needs.$producer.outputs.artifact != ''"))}
        $linux=$companions['jobs']['build-linux']
        $linux['if']|Should -BeExactly "needs.plan.outputs.run_engine_coverage == 'true'"
        [string]$linux['with']['runner']|Should -BeExactly 'ubuntu-26.04'
        $companions['jobs']['ci-status']['needs']|Should -Contain 'build-linux'
    }

    It 'compiles once in a <Name> run that no caller gave a build' -ForEach @(@{Name='ci.yml'},@{Name='quietly-readytorun.yml'}) {
        $workflow=& $load $Name
        $call=$workflow['jobs']['build']
        $call['uses']|Should -BeExactly './.github/workflows/shared-build.yml'
        [string]$call['if']|Should -Match ([regex]::Escape("inputs.build_artifact == ''"))
        $accepted="(needs.build.result == 'success' || (inputs.build_artifact != '' && needs.build.result == 'skipped'))"
        $users=@($workflow['jobs'].Keys|Where-Object {@($workflow['jobs'][$_]['needs']) -ccontains 'build'})
        $users.Count|Should -BeGreaterThan 1
        foreach($user in $users){([string]$workflow['jobs'][$user]['if']).Contains($accepted)|Should -BeTrue -Because "$Name/$user"}
    }

    It 'keeps component NuGet caching for isolated mutations, which compile their mutants' {
        $workflow=& $load 'workspace-component-ci.yml'
        $step=@($workflow['jobs']['component']['steps'] | Where-Object {$_['uses'] -ceq './.github/actions/cache-nuget'})
        $step.Count|Should -Be 1
        $step[0]['if']|Should -BeExactly "`${{ inputs.campaign == 'mutation' || inputs.campaign == 'profiled-mutation' }}"
    }

    It 'loads the shared build for every component campaign, mutation included, before a run that skips the build' {
        $workflow=& $load 'workspace-component-ci.yml'
        $steps=@($workflow['jobs']['component']['steps'])
        $loads=@($steps|Where-Object {$_['uses'] -ceq './.github/actions/load-ci-build'})
        $loads.Count|Should -Be 1
        $loads[0].ContainsKey('if')|Should -BeFalse -Because 'the test worker verifies the built distributions in every campaign'
        $run=[array]::IndexOf($steps,@($steps|Where-Object {$_['id'] -ceq 'campaign'})[0])
        [array]::IndexOf($steps,$loads[0])|Should -BeLessThan $run
        [string]$steps[$run]['run']|Should -Match '\s-SkipBuild(?:\s|$)'
    }

    It 'compiles once on a cache miss and uploads an immutable artifact on either path' {
        $shared=& $load 'shared-build.yml'
        $job=$shared['jobs']['build']
        $steps=@($job['steps'])
        $build=$steps|Where-Object {$_['run'] -match '\./scripts/Build-Workspace\.ps1'}
        @($build).Count|Should -Be 1
        $build['if']|Should -BeExactly "steps.build_cache.outputs.cache-hit != 'true'"
        $cache=$steps|Where-Object {$_['id'] -ceq 'build_cache'}
        # Content-addressed key: reused across commits until compile inputs change, never per SHA or run.
        $key=[string]$cache['with']['key']
        $key|Should -Match '^serard-lab-quietly-shared-build-v\d+-\$\{\{ runner\.os \}\}-\$\{\{ runner\.arch \}\}-\$\{\{ hashFiles\('
        $key|Should -Not -Match 'github\.(sha|run_id|run_number|run_attempt)'
        # hashFiles alone names the build: no step has to run, and nothing can differ, before the cache lookup.
        $key|Should -Not -Match 'steps\.'
        $hashed=@([regex]::Matches($key,"'([^']+)'")|ForEach-Object{$_.Groups[1].Value})
        $hashed|Should -BeExactly @('src/**/*.cs','src/**/*.csproj','Directory.Build.props','Directory.Packages.props','global.json','src/Core/src/Quietly/protocol.json','scripts/Build-Workspace.ps1','scripts/lib/SourceIdentity.psm1','scripts/lib/WorkspaceProjects.psm1','scripts/lib/WorkspacePublication.psm1','.github/workflows/shared-build.yml','scripts/Sync-CiBuildArtifact.ps1','scripts/lib/RuntimeTargets.psm1','src/Core/src/Quietly/runtime-targets.json')
        foreach($path in $hashed|Where-Object {$_ -cnotmatch '\*'}){[IO.File]::Exists([IO.Path]::Combine($root,$path))|Should -BeTrue -Because "$path is hashed into the build key"}
        (& $stepIndex $job {param($step)$step['uses'] -ceq './.github/actions/setup-powershell'})|Should -BeLessThan (& $stepIndex $job {param($step)$step['id'] -ceq 'build_cache'})
        $key|Should -Not -Match 'inputs\.' -Because 'a host has one build, every variant included, so one entry per content'
        [string]$job['runs-on']|Should -BeExactly '${{ inputs.runner }}'
        (@($shared['on']['workflow_call']['inputs'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'runner,use_cache'
        # Windows alone precompiles every RID and prepares the IL publications of the benchmark.
        [string]$build['run']|Should -Match 'if\(\$IsWindows\)\{'
        foreach($part in '$parameters.ReadyToRun=$true','$parameters.ReadyToRunBaselineDirectory=','-Mode Export -Baseline:$IsWindows'){([string]$build['run']).Contains($part)|Should -BeTrue -Because $part}
        # A run may hold the build of each system: their artifacts must not share a name.
        [string]@($steps|Where-Object {$_['id'] -ceq 'upload'})[0]['with']['name']|Should -BeExactly 'serard-lab-quietly-shared-build-${{ runner.os }}-${{ github.sha }}-attempt${{ github.run_attempt }}'
        $cache['if']|Should -BeExactly 'inputs.use_cache'
        $cache['with'].ContainsKey('restore-keys')|Should -BeFalse
        $job['outputs']['artifact']|Should -BeExactly '${{ steps.upload.outputs.artifact-id }}'
        $verify=& $stepIndex $job {param($step)$step['run'] -match 'Sync-CiBuildArtifact.ps1 -Mode Verify'}
        $upload=& $stepIndex $job {param($step)$step['id'] -ceq 'upload'}
        $verify|Should -BeGreaterOrEqual 0
        $verify|Should -BeLessThan $upload
        $steps[$upload]['if']|Should -BeNullOrEmpty
        $shared['on']['workflow_call']['outputs']['artifact']['value']|Should -BeExactly '${{ jobs.build.outputs.artifact }}'
        # Saved in the scope of the run, pull request or develop: no event filter.
        $save=@($steps|Where-Object {([string]$_['uses']) -clike 'actions/cache/save@*'})
        $save.Count|Should -Be 1
        $save[0]['if']|Should -BeExactly "inputs.use_cache && steps.build_cache.outputs.cache-hit != 'true'"
        $companions['jobs']['ci-status']['needs']|Should -Contain 'build-windows'
    }

    It 'builds once for every event that selects a compiled consumer, develop and manual runs included' {
        $call=$companions['jobs']['build-windows']
        $call['uses']|Should -BeExactly './.github/workflows/shared-build.yml'
        $call['if']|Should -BeExactly "needs.plan.outputs.run_shared_build == 'true'"
        [string]$call['with']['runner']|Should -BeExactly 'windows-2025'
        $call['with'].ContainsKey('use_cache')|Should -BeFalse
        foreach($name in 'build-windows','products','smokes','tooling-only','companion-checks','readytorun'){
            [string]$companions['jobs'][$name]['if']|Should -Not -Match 'github\.event_name' -Because "$name waits for the shared build on every event"
        }
    }

    It 'qualifies and packages a release from one fresh shared build' {
        $gallery=& $load 'publish-psgallery.yml'
        $call=$gallery['jobs']['build']
        $call['uses']|Should -BeExactly './.github/workflows/shared-build.yml'
        $call.ContainsKey('if')|Should -BeFalse
        [string]$call['with']['use_cache']|Should -BeExactly 'false' -Because 'a release compiles its tagged sources itself'
        $gallery['jobs']['qualification']['needs']|Should -BeExactly 'build'
        $gallery['jobs']['qualification']['with']['build_artifact']|Should -BeExactly '${{ needs.build.outputs.artifact }}'
        $package=$gallery['jobs']['package']
        @($package['needs'])|Should -Contain 'build'
        [string]$package['if']|Should -Match ([regex]::Escape("needs.build.outputs.artifact != ''"))
        $steps=@($package['steps'])
        $loads=@($steps|Where-Object {$_['uses'] -ceq './.github/actions/load-ci-build'})
        $loads.Count|Should -Be 1
        $loads[0]['with']['artifact']|Should -BeExactly '${{ needs.build.outputs.artifact }}'
        $verified=@($steps|Where-Object {([string]$_['run']) -match 'Build-Workspace\.ps1'})
        $verified.Count|Should -Be 1
        [string]$verified[0]['run']|Should -Match 'Build-Workspace\.ps1 -RequireVerifiedBuild -Configuration Release -ReadyToRun -ReadyToRunRuntimeIdentifier'
        [array]::IndexOf($steps,$loads[0])|Should -BeLessThan ([array]::IndexOf($steps,$verified[0]))
    }

    It 'passes the producer ID to each consumer instead of letting a PR fall back to compilation' {
        foreach($name in 'products','smokes','tooling-only','companion-checks','readytorun'){
            $job=$companions['jobs'][$name]
            $job['needs']|Should -Contain 'build-windows'
            $job['with']['build_artifact']|Should -BeExactly '${{ needs.build-windows.outputs.artifact }}'
            $job['if']|Should -Match "needs\.build-windows\.outputs\.artifact != ''"
        }
        foreach($name in 'windows','linux-result'){
            $steps=@($engine['jobs'][$name]['steps'])
            ($steps|Where-Object {$_['run'] -match 'Build-Workspace\.ps1 -RequireVerifiedBuild'})['if']|Should -BeExactly "steps.reuse.outputs.reused != 'true'"
        }
    }
}

Describe 'Cache keys and artifact names' {
    BeforeAll {
        $prefix='serard-lab-quietly-'
        # Every workflow and composite action, as (file, job or action, step).
        $allSteps=@(
            foreach($file in Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Filter '*.yml' -File){
                $workflow=& $load $file.Name
                foreach($name in @($workflow['jobs'].Keys)){
                    # A job that calls a reusable workflow has no steps of its own.
                    if(!$workflow['jobs'][$name].ContainsKey('steps')){continue}
                    foreach($step in @($workflow['jobs'][$name]['steps'])){[pscustomobject]@{Owner=$file.Name+'/'+$name;Step=$step}}
                }
            }
            foreach($directory in Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','actions')) -Directory){
                $action=$parser.Deserialize([IO.File]::ReadAllText([IO.Path]::Combine($directory.FullName,'action.yml'),[Text.Encoding]::UTF8))
                foreach($step in @($action['runs']['steps'])){[pscustomobject]@{Owner='actions/'+$directory.Name;Step=$step}}
            }
        )
        # A value is prefixed when it starts with the prefix, or starts with one expression whose every branch is a
        # prefixed literal, a value handed over by a step, a job or an input, or a format() of one of those.
        $prefixed={param([string]$Value)
            $text=$Value.Trim()
            if($text.StartsWith($prefix,[StringComparison]::Ordinal)){return $true}
            if($text -cnotmatch '\A\$\{\{(?<expression>(?:(?!\}\}).)+)\}\}(?:-[a-z-]*)?\z'){return $false}
            # Literals compared with an input select a branch; they never name anything.
            $expression=[regex]::Replace($Matches['expression'],"[=!]=\s*'[^']*'",'')
            $handover='(?:steps|needs|inputs)\.[A-Za-z0-9_.-]+'
            # format('{0}…', handover, …) starts with the handed-over value; any other literal must carry the prefix.
            $expression=[regex]::Replace($expression,"format\(\s*'\{0\}[^']*'\s*,\s*($handover)[^()]*\)",'$1')
            $literals=@([regex]::Matches($expression,"'([^']*)'")|ForEach-Object{$_.Groups[1].Value})
            if(@($literals|Where-Object{!$_.StartsWith($prefix,[StringComparison]::Ordinal)}).Count){return $false}
            # Without a literal, the name is whatever a step, a job or an input handed over.
            $literals.Count -gt 0 -or $expression -cmatch "\b$handover"
        }
    }

    It 'starts every cache key and restore key with the repository prefix' {
        $seen=0
        foreach($entry in $allSteps|Where-Object {([string]$_.Step['uses']) -clike 'actions/cache*'}){
            $values=@([string]$entry.Step['with']['key'])
            if($entry.Step['with'].ContainsKey('restore-keys')){$values+=@(([string]$entry.Step['with']['restore-keys']).Trim() -split '\r?\n')}
            foreach($value in $values){
                (& $prefixed $value)|Should -BeTrue -Because "$($entry.Owner) uses the cache key '$value'"
                $seen++
            }
        }
        $seen|Should -BeGreaterThan 20
    }

    It 'starts every artifact name and pattern with the repository prefix' {
        $seen=0
        foreach($entry in $allSteps|Where-Object {([string]$_.Step['uses']) -cmatch '\Aactions/(?:upload|download)-artifact@'}){
            foreach($field in 'name','pattern'){
                if(!$entry.Step['with'].ContainsKey($field)){continue}
                $value=[string]$entry.Step['with'][$field]
                (& $prefixed $value)|Should -BeTrue -Because "$($entry.Owner) names the artifact '$value'"
                $seen++
            }
        }
        $seen|Should -BeGreaterThan 30
    }

    It 'rejects a name without the prefix: <Value>' -ForEach @(
        @{Value='quietly-ci-plan'}
        @{Value='${{ runner.os }}-serard-lab-quietly-resources'}
        @{Value="`${{ inputs.suite == 'All' && 'serard-lab-quietly-gate' || 'quietly-gate' }}"}
        @{Value="`${{ format('{0}-quietly', github.sha) }}"}
        @{Value="`${{ format('quietly-{0}', steps.plan.outputs.name) }}"}
        @{Value='${{ github.sha }}'}
        @{Value=''}
    ) {
        (& $prefixed $Value)|Should -BeFalse
    }

    It 'hashes every compile input the build manifests verify into the shared build key' {
        # hashFiles patterns are written by hand; the closure is computed. A compile input outside the patterns
        # would let a stale build be restored under an unchanged key.
        Import-Module ([IO.Path]::Combine($root,'scripts','lib','SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($root,'scripts','lib','WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
        $cache=@((& $load 'shared-build.yml')['jobs']['build']['steps'])|Where-Object {$_['id'] -ceq 'build_cache'}
        $patterns=@([regex]::Matches([string]$cache['with']['key'],"'([^']+)'")|ForEach-Object{$_.Groups[1].Value})
        $expressions=@(foreach($pattern in $patterns){'\A'+(([regex]::Escape($pattern) -replace '\\\*\\\*/','(?:.+/)?') -replace '\\\*','[^/]*')+'\z'})
        $projects=@(Get-QuietWorkspaceBuildProjects $root|Select-Object -ExpandProperty Project -Unique)
        $inputs=@(@(foreach($project in $projects){(Get-QuietBinaryInputs $root $project).Path})|Sort-Object -Unique)
        $inputs.Count|Should -BeGreaterThan 100
        $uncovered=@(foreach($path in $inputs){if(!@($expressions|Where-Object {$path -cmatch $_}).Count){$path}})
        $uncovered -join ','|Should -BeNullOrEmpty -Because 'every compile input must change the shared build key'
        # A pattern that matches no compile input and no archive input would be dead weight in the key.
        foreach($index in 0..($patterns.Count-1)){
            $matched=@($inputs|Where-Object {$_ -cmatch $expressions[$index]}).Count -gt 0 -or [IO.File]::Exists([IO.Path]::Combine($root,$patterns[$index]))
            $matched|Should -BeTrue -Because "$($patterns[$index]) is hashed into the build key"
        }
    }

    It 'caches NuGet packages only through the prefixed, per-architecture key' {
        # The built-in setup-dotnet cache names its own key, without the prefix and without the architecture.
        foreach($entry in $allSteps|Where-Object {([string]$_.Step['uses']) -clike 'actions/setup-dotnet@*'}){
            foreach($option in 'cache','cache-dependency-path'){$entry.Step['with'].ContainsKey($option)|Should -BeFalse -Because "$($entry.Owner) must use ./.github/actions/cache-nuget"}
        }
        $expected="serard-lab-quietly-nuget-`${{ runner.os }}-`${{ runner.arch }}-`${{ hashFiles('**/*.csproj', 'Directory.Packages.props', 'Directory.Build.props', 'global.json') }}"
        $keys=@($allSteps|Where-Object {$_.Step['with'] -and ([string]$_.Step['with']['path']) -ceq '~/.nuget/packages' -and ([string]$_.Step['uses']) -cnotlike 'actions/cache/save@*'})
        ($keys.Owner|Sort-Object) -join ','|Should -BeExactly 'actions/cache-nuget,ci.yml/linux-result'
        foreach($entry in $keys){[string]$entry.Step['with']['key']|Should -BeExactly $expected -Because "$($entry.Owner) shares the NuGet cache of its OS and architecture"}
        $users=@($allSteps|Where-Object {([string]$_.Step['uses']) -ceq './.github/actions/cache-nuget'}|ForEach-Object {$_.Owner})
        ($users|Sort-Object) -join ','|Should -BeExactly 'ci.yml/core-independence,ci.yml/windows,companions-ci.yml/engine-mutation,publish-psgallery.yml/package,shared-build.yml/build,workspace-component-ci.yml/component' -Because 'a job that only installs the shared build restores no package'
    }
}

Describe 'ReadyToRun builds in the workflows' {
    It 'verifies the ReadyToRun build of the tested RID in ci.yml and of every RID in publish-psgallery.yml' {
        $ci=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','ci.yml'),[Text.Encoding]::UTF8)
        $ci|Should -Match 'Build-Workspace\.ps1 -RequireVerifiedBuild [^\r\n]*-ReadyToRunRuntimeIdentifier \$env:MATRIX_RID'
        $publish=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','publish-psgallery.yml'),[Text.Encoding]::UTF8)
        $publish|Should -Match 'Build-Workspace\.ps1[^\r\n]*-ReadyToRunRuntimeIdentifier @\(\(Get-QuietRuntimeTargets \$PWD\.Path\)\.Rid\)'
        $publish|Should -Match 'New-QuietGalleryPackage\.ps1[^\r\n]+-RequireReadyToRun'
    }

    It 'runs the ReadyToRun comparison only on request, with Docker and without publication' {
        @($ready['on'].Keys|Sort-Object)|Should -Be @('workflow_call','workflow_dispatch')
        [string]$ready['on']['workflow_call']['inputs']['require_complete']['default']|Should -BeExactly 'false'
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','quietly-readytorun.yml'),[Text.Encoding]::UTF8)
        $text|Should -Not -Match 'Invoke-ContainerColdStart\.ps1|--runtime podman|-PublishCache'
        $text|Should -Match 'Invoke-ContainerColdStartWorker\.ps1[^\r\n]+-ContainerRuntime docker'
    }
}

Describe 'companions-ci.yml superseded image caches' {
    BeforeAll {
        $prune=$companions['jobs']['image-caches']
    }

    It 'runs after the image preparation of a pull request of this repository, whatever its outcome' {
        @($prune['needs']) -join ','|Should -BeExactly 'plan,images'
        [string]$prune['if']|Should -BeExactly '${{ !cancelled() && needs.plan.result == ''success'' && needs.images.result != ''skipped'' && github.event_name == ''pull_request'' && github.event.pull_request.head.repo.full_name == github.repository }}' -Because 'a failed image job may still have saved a cache, and the token of a fork cannot delete'
        [string]$prune['runs-on']|Should -BeExactly 'ubuntu-26.04'
        [int]$prune['timeout-minutes']|Should -Be 10
    }

    It 'may delete caches, and holds nothing else' {
        (@($prune['permissions'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'actions,contents'
        $prune['permissions']['actions']|Should -BeExactly 'write'
        $prune['permissions']['contents']|Should -BeExactly 'read'
        @($companions['permissions'].Keys|Where-Object {[string]$companions['permissions'][$_] -ceq 'write'}).Count|Should -Be 0 -Because 'no other job of the workflow may delete'
    }

    It 'keeps the newest BuildKit cache and image archive of each target, and deletes the older ones of the pull request' {
        $steps=@($prune['steps'])
        $steps.Count|Should -Be 3
        [string]$steps[0]['uses']|Should -BeLike 'actions/checkout@*'
        [string]$steps[0]['with']['persist-credentials']|Should -BeExactly 'false'
        $steps[0]['with'].ContainsKey('ref')|Should -BeFalse -Because 'a pull request of this repository runs its own version of the workflow anyway'
        [string]$steps[1]['uses']|Should -BeExactly './.github/actions/setup-powershell'
        [string]$steps[2]['run']|Should -BeExactly './scripts/Remove-PullRequestCaches.ps1 -Repository $env:GITHUB_REPOSITORY -Number ([int]$env:PULL_REQUEST) -SupersededFamily serard-lab-quietly-buildkit-v2,serard-lab-quietly-ci-archive-v1 -Apply -Confirm:$false'
        (@($steps[2]['env'].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'GH_TOKEN,PULL_REQUEST'
        [string]$steps[2]['env']['GH_TOKEN']|Should -BeExactly '${{ github.token }}'
        [string]$steps[2]['env']['PULL_REQUEST']|Should -BeExactly '${{ github.event.pull_request.number }}'
    }

    It 'names the two families under which linux-images.yml saves, each followed by its target and content hash' {
        $images=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','linux-images.yml'),[Text.Encoding]::UTF8)
        $images|Should -Match ([regex]::Escape("key: serard-lab-quietly-buildkit-v2-`${{ matrix.rid }}-`${{ hashFiles("))
        $images|Should -Match ([regex]::Escape('"key=serard-lab-quietly-ci-archive-v1-$env:IMAGE_RID-$key'))
        $images|Should -Match ([regex]::Escape("format('{0}-renew-{1}-{2}', steps.image_key.outputs.key, github.run_id, github.run_attempt)")) -Because 'a renewed archive keeps its family, target and hash before the suffix'
    }

    It 'leaves the required check to the qualification: a failed cleanup blocks no merge' {
        @($companions['jobs']['ci-status']['needs'])|Should -Not -Contain 'image-caches'
    }
}
