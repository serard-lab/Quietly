#requires -Version 7.7
Set-StrictMode -Version Latest

Describe 'Add-QuietCiPullRequestSelection companion campaigns' {
    BeforeAll {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
        $null=Import-QuietTestLibrary -Name CiImpact
    }
    It 'uses the catalogue for a new companion and selects mutation and profiling independently' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Companions=[ordered]@{
                Box2=[pscustomobject]@{Name='Box2';Mutation=@{environment=@{QUIETLY_BOX_MUTATION='1'}}}
                Demo=[pscustomobject]@{Name='Demo';Mutation=$null}
            }}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('run-profile-mutation-box2','profiling-demo','mutation-serial','script-mutation')
        $plan.MutationParallel|Should -BeFalse
        $plan.RunAllScriptMutations|Should -BeTrue
        $plan.ScriptMutationNoInputCache|Should -BeFalse
        $plan.RenewImageCaches|Should -BeFalse
        $plan.RunEngineMutation|Should -BeFalse
        $plan.CompanionChecks.suite|Should -BeExactly @('Box2','Demo')
        $plan.CompanionChecks.campaign|Should -BeExactly @('mutation','profiling')
        $plan.FullSuites.Count|Should -Be 0
        $plan.RunTooling|Should -BeFalse
        $plan.RunPreview|Should -BeFalse
        $plan.RunReadyToRun|Should -BeFalse
        $plan.PullRequestOptions|Should -BeExactly @('run-profile-mutation-box2','profiling-demo','mutation-serial','script-mutation')
        $plan.Reasons.Companion|Should -BeExactly @('Box2','Demo','Mutations','Scripts')
    }

    It 'selects Linux image renewal without adding product or tooling qualification' {
        $plan=[pscustomobject]@{RunProducts=$false;RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('renew-images-caches')
        $plan.RenewImageCaches|Should -BeTrue
        $plan.RunProducts|Should -BeFalse
        $plan.RunTooling|Should -BeFalse
        $plan.FullSuites.Count|Should -Be 0
        $plan.Reasons.Count|Should -Be 1
        $plan.Reasons[0].Companion|Should -BeExactly 'Linux images'
        $plan.Reasons[0].Action|Should -BeExactly 'renew-images-caches'
    }

    It 'selects the engine mutation campaign without adding product or tooling qualification' {
        $plan=[pscustomobject]@{RunProducts=$false;RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('engine-mutation')
        $plan.RunEngineMutation|Should -BeTrue
        $plan.RunProducts|Should -BeFalse
        $plan.RunTooling|Should -BeFalse
        $plan.FullSuites.Count|Should -Be 0
        $plan.Reasons.Count|Should -Be 1
        $plan.Reasons[0].Companion|Should -BeExactly 'Core'
        $plan.Reasons[0].Action|Should -BeExactly 'engine-mutation'
    }

    It 'reads the requested script test worker counts without adding any other work' {
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('script-tests-workers-1','script-tests-workers-11')
        ,$plan.ScriptTestWorkers|Should -BeOfType [int[]]
        $plan.ScriptTestWorkers|Should -BeExactly @(1,11)
        $plan.RunTooling|Should -BeFalse
        $plan.RunAllScriptMutations|Should -BeFalse
        $plan.Reasons.Companion|Should -BeExactly @('Scripts','Scripts')
        $plan.Reasons.Action|Should -BeExactly @('script-tests-workers-1','script-tests-workers-11')
        $none=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $none -WorkspaceRoot $TestDrive -Options @('mutation-serial')
        ,$none.ScriptTestWorkers|Should -BeOfType [int[]]
        $none.ScriptTestWorkers.Count|Should -Be 0
    }

    It 'bypasses cache input without adding any mutation targets' {
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('script-mutation-no-input-cache')
        $plan.ScriptMutationNoInputCache|Should -BeTrue
        $plan.RunAllScriptMutations|Should -BeFalse
        $plan.RunTooling|Should -BeFalse
        $plan.MutationParallel|Should -BeTrue
        $plan.Reasons.Companion|Should -BeExactly 'Scripts'
        $plan.Reasons.Action|Should -BeExactly 'script-mutation-no-input-cache'
    }

    It 'schedules performance independently of profiling and mutation on the selected companion' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Companions=[ordered]@{Git=[pscustomobject]@{Name='Git';Mutation=@{environment=@{QUIETLY_GIT_MUTATION='1'}}};Demo=[pscustomobject]@{Name='Demo'}}}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('performance-git','profiling-git','run-profile-mutation-git','performance-demo')
        $plan.CompanionChecks.suite|Should -BeExactly @('Git','Git','Demo')
        $plan.CompanionChecks.campaign|Should -BeExactly @('performance','profiled-mutation','performance')
        $plan.Reasons.Companion|Should -BeExactly @('Git','Git','Git','Demo')
        $plan.FullSuites.Count|Should -Be 0
    }

    It 'rejects a mutation option on a companion without a mutation campaign' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Companions=[ordered]@{Demo=[pscustomobject]@{Name='Demo';Mutation=$null}}}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        {Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('run-profile-mutation-demo')} |
            Should -Throw '*CiCompanionNotAvailable: demo (Mutation)*'
    }

    It 'profiles the actual mutation pass when both options select the same companion' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Companions=[ordered]@{Box2=[pscustomobject]@{Name='Box2';Mutation=@{environment=@{QUIETLY_BOX_MUTATION='1'}}}}}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('profiling-box2','run-profile-mutation-box2')
        $plan.CompanionChecks.Count|Should -Be 1
        $plan.CompanionChecks[0].suite|Should -BeExactly 'Box2'
        $plan.CompanionChecks[0].campaign|Should -BeExactly 'profiled-mutation'
        $plan.MutationParallel|Should -BeTrue
    }

    It 'runs the mutation of a companion even when the tooling runs, and the legacy option only turns the tooling on' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Companions=[ordered]@{
                Core=[pscustomobject]@{Name='Core';Mutation=$null}
                Git=[pscustomobject]@{Name='Git';Mutation=@{environment=@{QUIETLY_GIT_MUTATION='1'}}}
            }}
        }
        $options=@('mutation','run-profile-mutation-git','readytorun')
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@([pscustomobject]@{Input='original'})}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options $options
        $plan.RunTooling|Should -BeTrue
        $plan.RunReadyToRun|Should -BeTrue
        $plan.CompanionChecks.suite|Should -BeExactly 'Git'
        $plan.CompanionChecks.campaign|Should -BeExactly 'mutation'
        $plan.Reasons[0].Input|Should -BeExactly 'original'
        $optionsReasons=@($plan.Reasons|Select-Object -Skip 1)
        $optionsReasons.Companion|Should -BeExactly @('Tooling','Git','ReadyToRun')
        $optionsReasons.Action|Should -BeExactly $options
        foreach($reason in $optionsReasons){
            $reason.Input|Should -BeExactly 'pull_request.body'
            $reason.Reason|Should -BeExactly 'RequestedByPullRequestChecklist'
        }
        $profiled=[pscustomobject]@{RunTooling=$true;FullSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $profiled -WorkspaceRoot $TestDrive -Options @('run-profile-mutation-git','profiling-git')
        $profiled.CompanionChecks.campaign|Should -BeExactly 'profiled-mutation'
        {Add-QuietCiPullRequestSelection -Plan $profiled -WorkspaceRoot $TestDrive -Options @('run-profile-mutation-core')}|Should -Throw '*CiCompanionNotAvailable: core (Mutation)*'
    }

    It 'requires Preview qualification exactly once and recomputes the dependent smokes <Case>' -ForEach @(
        @{Case='on its own';Existing=@();Options=@('preview');Full=@('Core');Smokes=@('Git','Demo');Suite='Core';Reads=1}
        @{Case='alongside an existing suite';Existing=@('Git');Options=@('profiling-git','preview');Full=@('Core','Git');Smokes=@('Demo');Suite='Selected';Reads=1}
        @{Case='with Core already qualified';Existing=@('Core');Options=@('preview');Full=@('Core');Smokes=@('Demo','Git');Suite='Core';Reads=0}
    ) {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Base='Core';SHA256=('0'*64);Companions=[ordered]@{
                Core=[pscustomobject]@{Name='Core';Image='base';requires=@();Mutation=$null}
                Git=[pscustomobject]@{Name='Git';Image='overlay';requires=@('Core');Mutation=$null}
                Demo=[pscustomobject]@{Name='Demo';Image='none';requires=@('Git');Mutation=$null}
            };Suites=[ordered]@{
                Core=@{Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@()}
                Git=@{Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@()}
                Demo=@{Group='Demo';Requires=@('Demo');CoreEvidence=$false;Qualification=@()}
            }}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=$Existing;SelectedSuites=$Existing;RunProducts=($Reads -eq 0);Suite=$(if($Reads -eq 0){'Core'}else{'None'});SmokeSuites=$(if($Reads -eq 0){$Smokes}else{@()});Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options $Options
        $plan.RunPreview|Should -BeTrue
        $plan.RunProducts|Should -BeTrue
        $plan.FullSuites|Should -BeExactly $Full
        $plan.SelectedSuites|Should -BeExactly $Full
        @($plan.SmokeSuites)|Should -BeExactly @($Smokes|Sort-Object)
        $plan.Suite|Should -BeExactly $Suite
        $plan.Reasons[-1].Companion|Should -BeExactly 'Core'
        Should -Invoke Read-QuietCiCompanions -ModuleName CiImpact -Exactly -Times $Reads
    }

    It 'ignores every option written with another case' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact { throw 'CatalogueRead' }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@('Core');Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options @('MUTATION','Profiling-git','READYTORUN','Renew-Images-Caches','Engine-Mutation','PREVIEW','Script-Mutation','Script-Mutation-No-Input-Cache','Script-tests-workers-2','Mutation-Serial')
        $plan.RunTooling|Should -BeFalse
        @($plan.CompanionChecks).Count|Should -Be 0
        foreach($flag in 'RunReadyToRun','RenewImageCaches','RunEngineMutation','RunPreview','RunAllScriptMutations','ScriptMutationNoInputCache'){$plan.$flag|Should -BeFalse -Because $flag}
        @($plan.ScriptTestWorkers).Count|Should -Be 0
        $plan.MutationParallel|Should -BeTrue
    }

    It 'adds Core for Preview when the plan names only core in lower case' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact {
            @{Base='Core';SHA256=('0'*64);Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';Image='base';requires=@();Mutation=$null}};Suites=[ordered]@{Core=@{Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@()}}}
        }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@('core');SelectedSuites=@('core');RunProducts=$true;Suite='core';SmokeSuites=@();Reasons=@()}
        Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options preview
        @($plan.FullSuites)|Should -BeExactly @('Core')
    }

    It 'fails explicitly when Preview cannot select Core' {
        Mock Read-QuietCiCompanions -ModuleName CiImpact { @{Companions=[ordered]@{Demo=@{Name='Demo'}}} }
        $plan=[pscustomobject]@{RunTooling=$false;FullSuites=@();Reasons=@()}
        {Add-QuietCiPullRequestSelection -Plan $plan -WorkspaceRoot $TestDrive -Options preview}|Should -Throw '*CiPreviewCoreUnavailable*'
    }
}
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CiFixtures.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CiImpact
    $seed=Get-QuietTestSeed

    $newCatalogue={param([Random]$Random)New-QuietCiCatalogue $Random}
    $ownedPath={param([Random]$Random,$Catalogue,[string]$Companion)Get-QuietCiOwnedPath $Random $Catalogue $Companion}
    # Independent oracle: companions outside Selected whose transitive requirements reach Selected.
    $expectedSmokes={param($Catalogue,[string[]]$SmokeRoots,[string[]]$Selected)
        if($null -eq $Selected){$Selected=$SmokeRoots}
        $map=$Catalogue.Configuration.Companions
        @(foreach($name in $map.Keys){
            if($name -cin $Selected){continue}
            $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);$stack=[Collections.Generic.Stack[string]]::new()
            foreach($dependency in $map[$name].requires){$stack.Push($dependency)}
            while($stack.Count){$current=$stack.Pop();if($seen.Add($current)){foreach($dependency in $map[$current].requires){$stack.Push($dependency)}}}
            if(@($seen|Where-Object {$_ -cin $SmokeRoots}).Count){$name}
        })|Sort-Object
    }
    $impact={param($Catalogue,[string[]]$Paths)
        $script:catalogue=$Catalogue
        Get-QuietCiImpact -WorkspaceRoot $TestDrive -ChangedPaths $Paths
    }
}

Describe 'Get-QuietCiImpact' {
    BeforeEach {
        Mock -ModuleName CiImpact Read-QuietCiCompanions { $script:catalogue.Configuration }
        Mock -ModuleName CiImpact Get-QuietWorkspaceProjects { $script:catalogue.Modules }
        Mock -ModuleName CiImpact Get-QuietCiProjectGraph { @() }
    }

    It 'selects exactly the owners of the changed paths and smokes their reverse dependency closure' {
        $null=Invoke-QuietProperty -Name 'impact-ownership' -Seed $seed -Count 60 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $owners=[string[]](Get-QuietRandomSubset $random @($catalogue.Configuration.Companions.Keys) 0.4)
            $paths=[Collections.Generic.List[string]]::new()
            $smokeOwners=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach($owner in $owners){
                $path=& $ownedPath $random $catalogue $owner
                $paths.Add($path)
                if(@($catalogue.Modules|Where-Object {$_.SolutionGroup -ceq $owner -and !$_.IsTest -and $path.StartsWith($_.Path+'/',[StringComparison]::Ordinal)}).Count){
                    [void]$smokeOwners.Add($owner)
                }
            }
            [pscustomobject]@{Catalogue=$catalogue;Owners=$owners;SmokeOwners=[string[]]@($smokeOwners);Paths=[string[]]$paths.ToArray()}
        } -Property {param($case)
            $result=& $impact $case.Catalogue $case.Paths
            $order=@($case.Catalogue.Configuration.Companions.Keys|Where-Object {$_ -cin $case.Owners})
            $smokes=@(& $expectedSmokes $case.Catalogue $case.SmokeOwners $case.Owners)
            if((@($result.FullSuites) -join ',') -cne ($order -join ',')){throw "full: $(@($result.FullSuites) -join ',') expected $($order -join ',')"}
            if((@($result.SmokeSuites) -join ',') -cne ($smokes -join ',')){throw "smoke: $(@($result.SmokeSuites) -join ',') expected $($smokes -join ',')"}
            if(@($result.SmokeSuites|Where-Object {$_ -cin @($result.FullSuites)}).Count){throw 'full and smoke overlap'}
            if($result.RunProducts -ne ($order.Count -gt 0)){throw 'RunProducts'}
            if($result.ConservativeFull -or $result.RunTooling){throw 'unexpected flags'}
            $expectedSuite=if($order.Count -eq 1){$order[0]}elseif($order.Count){'Selected'}else{'None'}
            $result.Suite -ceq $expectedSuite
        }
    }

    It 'does not select a compiled project from a sibling directory sharing its prefix' {
        $catalogue=New-QuietCiCatalogue ([Random]::new(3))
        $owner=@($catalogue.Modules|Where-Object {$_.SolutionGroup -ceq 'Core' -and !$_.IsTest})[0]
        $script:project=[pscustomobject]@{Module=$owner.Name;Path=($owner.Path+'/Native/Core.csproj');Group='Core';References=@();Packages=@();Imports=@();EvaluationFailure=$null}
        Mock -ModuleName CiImpact Get-QuietCiProjectGraph { $script:project }
        $plan=& $impact $catalogue @($owner.Path+'/NativeExtra/file.cs')
        @($plan.BuildProjects).Count|Should -Be 0
    }

    It 'selects nothing for documentation-only changes' {
        $null=Invoke-QuietProperty -Name 'impact-docs' -Seed $seed -Count 40 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $paths=@(1..$random.Next(1,5)|ForEach-Object {
                Get-QuietRandomItem $random @(('docs/'+(New-QuietRandomString $random)+'.md'),('icons/'+(New-QuietRandomString $random)+'.svg'),((& $ownedPath $random $catalogue 'Core') -replace '\.[a-z0-9]+$','.md'))
            })
            [pscustomobject]@{Catalogue=$catalogue;Paths=[string[]]$paths}
        } -Property {param($case)
            $result=& $impact $case.Catalogue $case.Paths
            @($result.FullSuites).Count -eq 0 -and @($result.SmokeSuites).Count -eq 0 -and !$result.RunProducts -and !$result.RunTooling -and !$result.ConservativeFull -and $result.Suite -ceq 'None'
        }
    }

    It 'keeps Git ignore files in the diff without changing selection' {
        $null=Invoke-QuietProperty -Name 'impact-gitignore-neutral' -Seed $seed -Count 30 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $paths=Get-QuietRandomSubset $random @('scripts/lib/Example.psm1',(& $ownedPath $random $catalogue 'Core'),'docs/a.md') 0.5
            [pscustomobject]@{Catalogue=$catalogue;Paths=[string[]]@($paths);Nested=('src/'+(New-QuietRandomString $random)+'/.gitignore')}
        } -Property {param($case)
            $before=& $impact $case.Catalogue $case.Paths
            $paths=@($case.Paths)+@('.gitignore',$case.Nested)
            $after=& $impact $case.Catalogue $paths
            if (($after.ChangedPaths -join '|') -cne ($paths -join '|')) { throw 'ChangedPaths lost an input' }
            $before=ConvertTo-Json -InputObject ($before | Select-Object * -ExcludeProperty ChangedPaths) -Depth 6 -Compress
            $after=ConvertTo-Json -InputObject ($after | Select-Object * -ExcludeProperty ChangedPaths) -Depth 6 -Compress
            $after -ceq $before
        }
    }

    It 'keeps editor, agent and search settings in the diff without changing selection' {
        $null=Invoke-QuietProperty -Name 'impact-editor-settings-neutral' -Seed $seed -Count 30 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $paths=Get-QuietRandomSubset $random @('scripts/lib/Example.psm1',(& $ownedPath $random $catalogue 'Core'),'docs/a.md','build/companions.yaml','.github/dependabot.yml') 0.5
            $settings=@('.ignore',((New-QuietRandomString $random)+'.code-workspace'),('.vscode/'+(New-QuietRandomString $random)+'.json'),('.vscode/'+(New-QuietRandomString $random)+'/'+(New-QuietRandomString $random)),('.claude/'+(New-QuietRandomString $random)+'.json'),('.claude/'+(New-QuietRandomString $random)+'/'+(New-QuietRandomString $random)))
            $added=[string[]](Get-QuietRandomSubset $random $settings 0.5)
            if(!$added.Count){$added=[string[]]@(Get-QuietRandomItem $random $settings)}
            [pscustomobject]@{Catalogue=$catalogue;Paths=[string[]]@($paths);Settings=$added}
        } -Property {param($case)
            $before=& $impact $case.Catalogue $case.Paths
            $paths=[string[]](Get-QuietShuffle ([Random]::new($case.Settings.Count)) (@($case.Paths)+@($case.Settings)))
            $after=& $impact $case.Catalogue $paths
            if (($after.ChangedPaths -join '|') -cne ($paths -join '|')) { throw 'ChangedPaths lost an input' }
            $alone=& $impact $case.Catalogue $case.Settings
            if($alone.RunProducts -or $alone.RunTooling -or $alone.ConservativeFull -or @($alone.Reasons).Count -or @($alone.ScriptPaths).Count -or @($alone.ScriptInputPaths).Count){throw 'settings alone selected work'}
            $project={param($Plan)ConvertTo-Json -InputObject ($Plan | Select-Object Suite,RunProducts,RunTooling,ConservativeFull,FullSuites,SmokeSuites,BuildProjects,@{Name='Scripts';Expression={@($_.ScriptPaths|Sort-Object)}},@{Name='Inputs';Expression={@($_.ScriptInputPaths|Sort-Object)}},@{Name='Why';Expression={@($_.Reasons|ForEach-Object {$_.Input+'|'+$_.Reason}|Sort-Object)}}) -Depth 6 -Compress}
            (& $project $after) -ceq (& $project $before)
        }
    }

    It 'never removes a selected or smoked suite when a path is added (monotonicity)' {
        $null=Invoke-QuietProperty -Name 'impact-monotonic' -Seed $seed -Count 50 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            # The last two are files that the checkout no longer holds, below a companion and below no companion.
            $pool=@(foreach($name in $catalogue.Configuration.Companions.Keys){& $ownedPath $random $catalogue $name})+@('docs/x.md','.github/actions/bootstrap/action.yml','build/companions.yaml','.github/workflows/release-tags.yml','src/Core/src/Gone.Module/a.ps1','src/Gone/a.ps1')
            $paths=[string[]](Get-QuietRandomSubset $random $pool 0.4)
            [pscustomobject]@{Catalogue=$catalogue;Paths=$paths;Extra=[string](Get-QuietRandomItem $random $pool)}
        } -Property {param($case)
            $before=& $impact $case.Catalogue $case.Paths
            $after=& $impact $case.Catalogue (@($case.Paths)+$case.Extra)
            $kept=@($before.FullSuites|Where-Object {$_ -cnotin @($after.FullSuites)})
            $covered=@(@($before.SmokeSuites)|Where-Object {$_ -cnotin (@($after.FullSuites)+@($after.SmokeSuites))})
            if($kept.Count -or $covered.Count){throw "dropped full=$($kept -join ',') smoke=$($covered -join ',')"}
            (!$before.RunTooling -or $after.RunTooling) -and (!$before.ConservativeFull -or $after.ConservativeFull)
        }
    }

    It 'does not depend on the order of the changed paths' {
        $null=Invoke-QuietProperty -Name 'impact-order' -Seed $seed -Count 50 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $paths=@(foreach($name in $catalogue.Configuration.Companions.Keys){if($random.Next(0,2)){& $ownedPath $random $catalogue $name}})+@('docs/a.md')
            [pscustomobject]@{Catalogue=$catalogue;Paths=[string[]]$paths;Shuffled=[string[]](Get-QuietShuffle $random $paths)}
        } -Property {param($case)
            $left=& $impact $case.Catalogue $case.Paths
            $right=& $impact $case.Catalogue $case.Shuffled
            foreach($name in 'Suite','RunProducts','RunTooling','ConservativeFull'){if($left.$name -ne $right.$name){throw $name}}
            (@($left.FullSuites) -join ',') -ceq (@($right.FullSuites) -join ',') -and (@($left.SmokeSuites) -join ',') -ceq (@($right.SmokeSuites) -join ',')
        }
    }

    It 'runs every companion and the full tooling for an input that every qualification job reads' {
        $null=Invoke-QuietProperty -Name 'impact-shared' -Seed $seed -Count 30 -Generator {param($random)
            $name=New-QuietRandomString $random
            $path=Get-QuietRandomItem $random @(('.github/containers/'+$name),('build-deps-powershell/'+$name+'.lock'),'build/companions.yaml','build/zig.lock.json','.gitattributes','LICENSE')
            [pscustomobject]@{Catalogue=(& $newCatalogue $random);Path=$path}
        } -Property {param($case)
            $result=& $impact $case.Catalogue @($case.Path)
            $all=@($case.Catalogue.Configuration.Companions.Keys)
            if(!$result.ConservativeFull -or !$result.RunTooling -or !$result.RunProducts){throw 'flags'}
            if(@($result.SmokeSuites).Count -or @($result.ScriptInputPaths).Count){throw 'smokes or inputs'}
            if(@($result.Reasons).Count -ne 1 -or $result.Reasons[0].Reason -cne 'SharedInputChanged' -or $result.Reasons[0].Input -cne $case.Path){throw 'reason'}
            (@($result.FullSuites) -join ',') -ceq ($all -join ',')
        }
    }

    It 'stops at a path that no rule names, whatever changes with it' {
        $null=Invoke-QuietProperty -Name 'impact-unclassified' -Seed $seed -Count 30 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $others=[string[]](Get-QuietRandomSubset $random @('docs/a.md','scripts/lib/Example.psm1','build/companions.yaml','.github/dependabot.yml',(& $ownedPath $random $catalogue 'Core')) 0.5)
            $unknown='build/'+(New-QuietRandomString $random)+'.txt'
            [pscustomobject]@{Catalogue=$catalogue;Unknown=$unknown;Paths=[string[]](Get-QuietShuffle $random (@($others)+@($unknown)))}
        } -Property {param($case)
            try{$null=& $impact $case.Catalogue $case.Paths}catch{return $_.Exception.Message -ceq ('CiImpactPathUnclassified: '+$case.Unknown)}
            throw 'the plan went on'
        }
    }

    It 'names every unclassified path once, in ordinal order' {
        $catalogue=& $newCatalogue ([Random]::new(7))
        {& $impact $catalogue @('b/x.txt','docs/a.md','a/y.txt','B/z.txt')}|Should -Throw -ExpectedMessage 'CiImpactPathUnclassified: B/z.txt, a/y.txt, b/x.txt'
    }

    It 'names the first twenty of <Count> unclassified paths and counts the others: <Suffix>' -ForEach @(
        @{Count=19;Suffix=''}
        @{Count=20;Suffix=''}
        @{Count=21;Suffix=' (+1 more)'}
        @{Count=23;Suffix=' (+3 more)'}
    ) {
        $catalogue=& $newCatalogue ([Random]::new(8))
        # Given from the last to the first: the message sorts them.
        $paths=[string[]]@($Count..1|ForEach-Object {'unknown/{0:00}.txt' -f $_})
        $shown=@(1..[Math]::Min(20,$Count)|ForEach-Object {'unknown/{0:00}.txt' -f $_})
        $message=try{$null=& $impact $catalogue $paths;'none'}catch{$_.Exception.Message}
        $message|Should -BeExactly ('CiImpactPathUnclassified: '+($shown -join ', ')+$Suffix)
    }

    It 'selects no suite for an owner whose <Field> matches a suite only without case' -ForEach @(
        @{Field='solution group';Module=[pscustomobject]@{Name='Quietly.git';Path='src/git/src/Quietly.git';SolutionGroup='git';IsTest=$false}}
        @{Field='test module name';Module=[pscustomobject]@{Name='T.GIT';Path='src/Other/test/T.GIT';SolutionGroup='Other';IsTest=$true}}
    ) {
        $catalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
            Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
            Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
            Modules=@($Module)}
        $result=& $impact $catalogue @($Module.Path+'/a.ps1')
        @($result.FullSuites).Count|Should -Be 0
        $result.RunProducts|Should -BeFalse
    }

    It 'maps <Path> to its scope' -ForEach @(
        @{Path='src/Git/src/Quietly.Git/a.ps1';Tooling=$false;Full='Git';Conservative=$false}
        # No companions-ci.yml of this checkout calls these workflows: only the script tests read them.
        @{Path='.github/workflows/distribution-ci.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/tooling-component-ci.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/tooling-ci.yml';Tooling=$true;Full='';Conservative=$false}
        @{Path='.github/workflows/core-ci.yml';Tooling=$false;Full='Core';Conservative=$false}
        @{Path='.github/workflows/Core-ci.yml';Tooling=$false;Full='Core';Conservative=$false}
        @{Path='.github/workflows/scripts-docs-check.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/scripts-docs-apply.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/sync-credits-check.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/sync-credits-apply.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/release-tags.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/zzz-ci.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/Tooling-ci.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.github/workflows/tooling-ci.ymlx.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        # The entry point of a pull request run, even when the checkout does not hold it: every companion, and the
        # script tests that read its file, but no full tooling.
        @{Path='.github/workflows/companions-ci.yml';ScriptInput=$true;Workflow=$true;Tooling=$false;Full='Core,Git';Conservative=$true}
        @{Path='scripts/New-RunProfile.ps1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/Invoke-RunProfile.ps1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/lib/RunProfileStore.psm1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='Quietly.Git/a.ps1';Tooling=$false;Full='Git';Conservative=$false}
        @{Path='scripts/RunProfiles/my-profile.profile.psd1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/RunProfiles/My-Profile.profile.psd1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/lib/RunToolCache.psm1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/Build-Workspace.ps1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/nested/data/x.json';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.gitignore';Tooling=$false;Full='';Conservative=$false}
        @{Path='scripts/nested/.gitignore';Tooling=$false;Full='';Conservative=$false}
        @{Path='src/Core/.gitignore';Tooling=$false;Full='';Conservative=$false}
        @{Path='src/Core/scripts/a.ps1';Tooling=$false;Full='Core';Conservative=$false}
        @{Path='src/Git/scripts/lib/a.psm1';Tooling=$false;Full='Git';Conservative=$false}
        @{Path='src/Git/scripts/data.json';Tooling=$false;Full='Git';Conservative=$false}
        @{Path='src/Git/scripts/a.CS';Tooling=$false;Full='Git';Conservative=$false}
        @{Path='.vscode/tasks.json';Tooling=$false;Full='';Conservative=$false}
        @{Path='.vscode/profiles/settings.json';Tooling=$false;Full='';Conservative=$false}
        @{Path='.claude/settings.json';Tooling=$false;Full='';Conservative=$false}
        @{Path='.claude/skills/review/notes.txt';Tooling=$false;Full='';Conservative=$false}
        @{Path='.ignore';Tooling=$false;Full='';Conservative=$false}
        @{Path='Quietly.code-workspace';Tooling=$false;Full='';Conservative=$false}
        @{Path='test/scripts/unit/lib/CiImpact.Tests.ps1';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='test/scripts/coverage.inventory.json';Script=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='test/scripts/README.md';Tooling=$false;Full='';Conservative=$false}
        @{Path='src/Git/Quietly.Git.slnx';Tooling=$false;Full='';Conservative=$false}
        @{Path='Quietly.slnx';Tooling=$false;Full='';Conservative=$false}
        @{Path='README.MD';Tooling=$false;Full='';Conservative=$false}
        # Read by repository scripts and their tests only.
        @{Path='.github/dependabot.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.wsl/wsl.conf.tpl';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.wsl/nested/machine.conf';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='.container.local.yaml.example';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='build/development-workstation.lock.json';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='build/script-shouldprocess.json';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        @{Path='build/vscode-extensions.json';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        # An action that no workflow of this checkout uses: only the script tests read it.
        @{Path='.github/actions/bootstrap/action.yml';ScriptInput=$true;Tooling=$false;Full='';Conservative=$false}
        # Read by every qualification job.
        @{Path='.github/containers/build-powershell.sh';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/companions.yaml';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/ci-images.lock.json';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/core-ci-packages.linux-musl-arm64.lock';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/engine-mutation-times.json';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/powershell-hosts.lock.json';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/vagrant-installers.lock.json';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build/zig.lock.json';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='build-deps-powershell/Update-ToolsLock.ps1';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='tools-versions.alpine.lock';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='.gitattributes';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='.editorconfig';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='.container.yaml';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
        @{Path='LICENSE';Shared=$true;Tooling=$true;Full='Core,Git';Conservative=$true}
    ) {
        $catalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
            Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
            Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
            Modules=@((New-QuietCiProject Core),(New-QuietCiProject Git))}
        $result=& $impact $catalogue @($Path)
        # The plan of a diff declares the schema that holds ScriptInputPaths.
        $result.SchemaVersion|Should -BeExactly 2
        # A path that selects nothing records no reason.
        if(!$Conservative -and !$Full){@($result.Reasons).Count|Should -Be 0}
        $result.RunTooling|Should -Be $Tooling
        (@($result.FullSuites) -join ',')|Should -BeExactly $Full
        $result.ConservativeFull|Should -Be $Conservative
        # A repository script is handed to the script impact instead of selecting a workflow.
        (@($result.ScriptPaths) -join ',')|Should -BeExactly $(if($Script){$Path}else{''})
        ,$result.ScriptPaths|Should -BeOfType [string[]]
        # So is a file that only the scripts and their tests read.
        (@($result.ScriptInputPaths) -join ',')|Should -BeExactly $(if($ScriptInput){$Path}else{''})
        ,$result.ScriptInputPaths|Should -BeOfType [string[]]
        # Only a changed workflow of the pull request run leaves companions to WorkflowSuites.
        (@($result.WorkflowSuites) -join ',')|Should -BeExactly $(if($Workflow){$Full}else{''})
        ,$result.WorkflowSuites|Should -BeOfType [string[]]
        if($Shared){(@($result.Reasons|ForEach-Object {$_.Input+'|'+$_.Companion+'|'+$_.Action+'|'+$_.Reason}) -join ',')|Should -BeExactly ($Path+'|*|full|SharedInputChanged')}
    }

    It 'stops at <Path>, which no rule names' -ForEach @(
        # Groups and modules that the catalogue does not hold.
        @{Path='src/Tooling/test/Quietly.Tooling.Tests/a.ps1'},@{Path='src/Distribution/test/Quietly.Distribution.Tests/a.ps1'}
        @{Path='Quietly.Tooling.TestsX/a.ps1'},@{Path='src/Tooling/test/Quietly.Tooling.TestsX/a.ps1'}
        # Look-alikes of the script trees and of companion automation.
        @{Path='Scripts/lib/x.psm1'},@{Path='scriptsx/a.ps1'},@{Path='Test/scripts/unit/x.Tests.ps1'},@{Path='test/scriptsx/a.ps1'}
        @{Path='src/Git/scripts/a.cs'},@{Path='src/Git/scripts/a.csproj'},@{Path='src/Git/Scripts/a.ps1'},@{Path='SRC/Git/scripts/a.ps1'}
        @{Path='src/Tooling/scripts/a.ps1'},@{Path='src/git/scripts/a.ps1'},@{Path='src/Git/scripts'},@{Path='src/Git/scriptsx/a.ps1'},@{Path='lib/src/Git/scripts/a.ps1'}
        # Look-alikes of the ignored settings.
        @{Path='build/.gitignore.example'},@{Path='build/.GITIGNORE'},@{Path='.vscode'},@{Path='.vscodex/tasks.json'},@{Path='.VSCODE/tasks.json'}
        @{Path='src/Core/.vscode/tasks.json'},@{Path='build/.ignore'},@{Path='.ignore.bak'},@{Path='.IGNORE'},@{Path='build/x.code-workspace'},@{Path='x.code-workspace.bak'}
        @{Path='.claude'},@{Path='.claudex/settings.json'},@{Path='.CLAUDE/settings.json'},@{Path='src/Core/.claude/settings.json'},@{Path='x/.claude/settings.json'}
        # Look-alikes of the workflows.
        @{Path='.GITHUB/workflows/ci.yml'},@{Path='.github/Workflows/ci.yml'},@{Path='.github/workflows/nested/ci.yml'},@{Path='.github/workflows/ci.yaml'}
        @{Path='.github/workflows/ci.YML'},@{Path='.github/workflows'},@{Path='x/.github/workflows/ci.yml'},@{Path='.github/workflows/ci.yml.bak'}
        # Look-alikes of the script inputs.
        @{Path='.github/dependabot.yaml'},@{Path='.github/Dependabot.yml'},@{Path='x/.github/dependabot.yml'},@{Path='.github/dependabot.yml.bak'}
        @{Path='.wsl'},@{Path='.WSL/wsl.conf.tpl'},@{Path='x/.wsl/wsl.conf.tpl'},@{Path='.wslx/wsl.conf.tpl'}
        @{Path='.container.local.yaml'},@{Path='.container.local.yaml.examplex'},@{Path='x/.container.local.yaml.example'},@{Path='xcontainerxlocalxyamlxexample'}
        @{Path='build/development-workstation.lock.jsonx'},@{Path='build/Script-shouldprocess.json'},@{Path='x/build/vscode-extensions.json'},@{Path='build/vscode-extensionsxjson'}
        # Look-alikes of the shared inputs.
        @{Path='.github/actions'},@{Path='.github/actionsx/a.yml'},@{Path='.github/Actions/a/action.yml'},@{Path='.github/containersx/a.sh'},@{Path='x/.github/containers/a.sh'}
        @{Path='build/Companions.yaml'},@{Path='build/companions.yaml.bak'},@{Path='x/build/companions.yaml'},@{Path='build/companionsxyaml'}
        @{Path='build/core-ci-packages..lock'},@{Path='build/core-ci-packages.LINUX.lock'},@{Path='build/core-ci-packages.a/b.lock'},@{Path='build/core-ci-packages.linux-x64.lockx'}
        @{Path='build/ci-images.lock.jsonx'},@{Path='build/engine-mutation-times.jsonx'},@{Path='build/powershell-hosts.lock.jsonx'},@{Path='build/vagrant-installers.lock.jsonx'},@{Path='build/zig.lock.jsonx'}
        @{Path='build-deps-powershell'},@{Path='build-deps-powershellx/a.lock'},@{Path='x/build-deps-powershell/a.lock'}
        @{Path='tools-versions.lock'},@{Path='tools-versions.1.lock'},@{Path='tools-versions.Alpine.lock'},@{Path='x/tools-versions.alpine.lock'},@{Path='tools-versions.alpine.lock.bak'}
        @{Path='src/.gitattributes'},@{Path='.gitattributes.bak'},@{Path='.GITATTRIBUTES'},@{Path='src/.editorconfig'},@{Path='.editorconfigx'}
        @{Path='x/.container.yaml'},@{Path='.container.yaml.bak'},@{Path='.containerxyaml'},@{Path='license'},@{Path='LICENSE.txt'},@{Path='src/LICENSE'}
        @{Path='build/x.txt'}
    ) {
        $catalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
            Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
            Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
            Modules=@((New-QuietCiProject Core),(New-QuietCiProject Git))}
        # The checkout holds the file: below src/, one that it no longer holds falls under the rule of removed paths.
        $held=[IO.Path]::Combine($TestDrive,'held-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($held,$Path))
        $script:catalogue=$catalogue
        {Get-QuietCiImpact -WorkspaceRoot $held -ChangedPaths @($Path)}|Should -Throw -ExpectedMessage ('CiImpactPathUnclassified: '+$Path)
    }

    Context 'paths that the checkout no longer holds' {
        BeforeAll {
            # Nothing is written below this root: every path given to it is a removed file.
            $emptyRoot=[IO.Path]::Combine($TestDrive,'removed-paths')
            $null=[IO.Directory]::CreateDirectory($emptyRoot)
            $removedCatalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
                Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
                Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
                Modules=@((New-QuietCiProject Core),(New-QuietCiProject Git))}
            $why={param($Plan)@($Plan.Reasons|ForEach-Object {$_.Input+'|'+$_.Companion+'|'+$_.Action+'|'+$_.Reason}) -join ','}
        }

        It 'qualifies <Full> and smokes <Smoke> for <Path>, removed below a companion with the module that owned it' -ForEach @(
            @{Path='src/Core/src/Gone.Module/Public/Get-X.ps1';Full='Core';Smoke='Git'}
            @{Path='src/Core/test/Gone.Tests/Gone.cs';Full='Core';Smoke='Git'}
            @{Path='src/Core/gone.txt';Full='Core';Smoke='Git'}
            @{Path='src/Git/src/Gone.Git/Gone.Git.csproj';Full='Git';Smoke=''}
            # A sibling whose name only starts like a module of the checkout.
            @{Path='src/Git/src/Quietly.GitX/a.ps1';Full='Git';Smoke=''}
        ) {
            $script:catalogue=$removedCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @($Path)
            (@($result.FullSuites) -join ',')|Should -BeExactly $Full
            (@($result.SmokeSuites) -join ',')|Should -BeExactly $Smoke
            $result.RunTooling|Should -BeFalse
            $result.ConservativeFull|Should -BeFalse
            @($result.BuildProjects).Count|Should -Be 0
            @($result.ScriptPaths).Count+@($result.ScriptInputPaths).Count|Should -Be 0
            $expected=@($Path+'|'+$Full+'|full|CompanionPathRemoved')+@(if($Smoke){'DependencyGraph|'+$Smoke+'|smoke|ChangedRuntimeDependency'})
            (& $why $result)|Should -BeExactly ($expected -join ',')
        }

        It 'qualifies every companion and the full tooling for <Path>, removed below a group that is no companion' -ForEach @(
            @{Path='src/Tooling/test/Gone.Tests/a.ps1'},@{Path='src/Gone/Gone.cs'},@{Path='src/git/src/Gone.Git/a.ps1'},@{Path='src/CORE/gone.txt'}
        ) {
            $script:catalogue=$removedCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @($Path)
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
            @($result.SmokeSuites).Count|Should -Be 0
            $result.RunTooling|Should -BeTrue
            $result.ConservativeFull|Should -BeTrue
            (& $why $result)|Should -BeExactly ($Path+'|*|full|OrphanSourceRemoved')
        }

        It 'records one reason for each removed path and joins their selections' {
            $script:catalogue=$removedCatalogue
            $paths='src/Git/src/Gone.Git/a.ps1','src/Git/src/Gone.Git/b.ps1','docs/a.md'
            $result=Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths $paths
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Git'
            $result.RunTooling|Should -BeFalse
            (& $why $result)|Should -BeExactly 'src/Git/src/Gone.Git/a.ps1|Git|full|CompanionPathRemoved,src/Git/src/Gone.Git/b.ps1|Git|full|CompanionPathRemoved'
            $both=Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @('src/Git/src/Gone.Git/a.ps1','src/Gone/a.ps1')
            (@($both.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
            $both.ConservativeFull|Should -BeTrue
            (& $why $both)|Should -BeExactly 'src/Git/src/Gone.Git/a.ps1|Git|full|CompanionPathRemoved,src/Gone/a.ps1|*|full|OrphanSourceRemoved'
        }

        It 'keeps the rule of its location for <Path>, removed with a rule that names it' -ForEach @(
            @{Path='src/Git/src/Quietly.Git/a.ps1';Recorded='src/Git/src/Quietly.Git/a.ps1|Git|full|SourceChanged'}
            @{Path='src/Git/scripts/a.ps1';Recorded='src/Git/scripts/a.ps1|Git|full|CompanionAutomationChanged'}
            # Only .cs and .csproj in that exact case leave companion automation: .CS stays in it, and smokes no dependent.
            @{Path='src/Core/scripts/a.CS';Recorded='src/Core/scripts/a.CS|Core|full|CompanionAutomationChanged'}
            @{Path='src/Git/scripts/a.Csproj';Recorded='src/Git/scripts/a.Csproj|Git|full|CompanionAutomationChanged'}
            @{Path='src/Git/Quietly.Git.slnx';Recorded=''}
            @{Path='src/Git/notes.md';Recorded=''}
        ) {
            $script:catalogue=$removedCatalogue
            (& $why (Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @($Path)))|Should -BeExactly $Recorded
        }

        It 'stops at <Path>, removed outside the directory of a group' -ForEach @(
            @{Path='src/gone.txt'},@{Path='Src/Core/gone.txt'},@{Path='SRC/Core/gone.txt'},@{Path='xsrc/Core/gone.txt'}
            @{Path='lib/src/Core/gone.txt'},@{Path='build/gone.txt'},@{Path='gone/src/a.txt'},@{Path='src'}
        ) {
            $script:catalogue=$removedCatalogue
            {Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @($Path)}|Should -Throw -ExpectedMessage ('CiImpactPathUnclassified: '+$Path)
        }

        It 'stops at a removed path that no rule names whatever a removed module selects with it' {
            $script:catalogue=$removedCatalogue
            {Get-QuietCiImpact -WorkspaceRoot $emptyRoot -ChangedPaths @('src/Gone/a.ps1','build/gone.txt','src/Core/gone.txt')}|Should -Throw -ExpectedMessage 'CiImpactPathUnclassified: build/gone.txt'
        }
    }

    Context 'workflows of a pull request run' {
        BeforeAll {
            # companions-ci.yml calls ci.yml and, through it, nested.yml, which calls back. It also names a workflow that
            # the checkout does not hold. A comment, a step that uses an action and another directory call nothing.
            $workflowRoot=[IO.Path]::Combine($TestDrive,'workflow-closure')
            $workflowFiles=[ordered]@{
                'companions-ci.yml'="jobs:`n  products:`n    uses: ./.github/workflows/ci.yml`n  gone:`n    uses:   ./.github/workflows/gone.yml   # removed`n  steps:`n      - uses: ./.github/workflows/step.yml`n      # uses: ./.github/workflows/commented.yml`n    uses: ./.github/actions/workflows/action.yml`n    uses: ./github/workflows/elsewhere.yml`n    uses: ./.github/workflows/quoted.yml and more`n"
                'ci.yml'="jobs:`n  nested:`n`tuses: ./.github/workflows/nested.yml`r`n"
                'nested.yml'="jobs:`n  back:`n    uses: ./.github/workflows/companions-ci.yml`n  deeper:`n    uses: ./.github/workflows/deep-er_1.x.yml`n"
                'other.yml'="jobs:`n  other:`n    uses: ./.github/workflows/unreached.yml`n"
            }
            # Written as they are: ci.yml ends its call with CR LF, which New-QuietTestFile would turn into LF.
            $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($workflowRoot,'.github','workflows'))
            foreach($entry in $workflowFiles.GetEnumerator()){[IO.File]::WriteAllText([IO.Path]::Combine($workflowRoot,'.github','workflows',$entry.Key),$entry.Value,[Text.UTF8Encoding]::new($false))}
            $workflowCatalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
                Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
                Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
                Modules=@((New-QuietCiProject Core),(New-QuietCiProject Git))}
        }

        It 'names companions-ci.yml and every workflow it calls, directly or not, once' {
            $names=& (Get-Module CiImpact) {param($Root)Get-QuietCiPullRequestWorkflows -WorkspaceRoot $Root} $workflowRoot
            ,$names|Should -BeOfType [Collections.Generic.HashSet[string]]
            (@($names|Sort-Object -CaseSensitive) -join ',')|Should -BeExactly 'ci.yml,companions-ci.yml,deep-er_1.x.yml,gone.yml,nested.yml'
            $names.Contains('CI.yml')|Should -BeFalse -Because 'a workflow file name keeps its case'
        }

        It 'names companions-ci.yml alone in a checkout without workflows' {
            $names=& (Get-Module CiImpact) {param($Root)Get-QuietCiPullRequestWorkflows -WorkspaceRoot $Root} ([IO.Path]::Combine($TestDrive,'no-workflows'))
            @($names) -join ','|Should -BeExactly 'companions-ci.yml'
        }

        It 'qualifies every companion for <File>, which a pull request run executes, and hands it to the script tests without the full tooling' -ForEach @(
            @{File='companions-ci.yml'},@{File='ci.yml'},@{File='nested.yml'},@{File='gone.yml'},@{File='deep-er_1.x.yml'}
        ) {
            $script:catalogue=$workflowCatalogue
            $path='.github/workflows/'+$File
            $result=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths @($path)
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
            (@($result.WorkflowSuites) -join ',')|Should -BeExactly 'Core,Git' -Because 'nothing but the workflow selected them'
            $result.RunProducts|Should -BeTrue
            $result.RunTooling|Should -BeFalse -Because 'a workflow holds no script that the mutation judges'
            $result.ConservativeFull|Should -BeTrue
            @($result.SmokeSuites).Count|Should -Be 0
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly $path
            (@($result.Reasons|ForEach-Object {$_.Input+'|'+$_.Companion+'|'+$_.Action+'|'+$_.Reason}) -join ',')|Should -BeExactly ($path+'|*|full|QualificationWorkflowChanged')
        }

        It 'leaves to WorkflowSuites <Workflow>, which <Label> does not select beside a workflow of the pull request run' -ForEach @(
            @{Label='a Git source';Paths=@('.github/workflows/ci.yml','src/Git/src/Quietly.Git/a.ps1');Workflow='Core'}
            @{Label='a Core source listed first';Paths=@('src/Core/src/Quietly/a.ps1','.github/workflows/ci.yml');Workflow='Git'}
            @{Label='a source of each companion';Paths=@('src/Core/src/Quietly/a.ps1','.github/workflows/ci.yml','src/Git/src/Quietly.Git/a.ps1');Workflow=''}
            @{Label='a shared input';Paths=@('.github/workflows/ci.yml','build/companions.yaml');Workflow=''}
            @{Label='a repository script';Paths=@('scripts/lib/A.psm1','.github/workflows/ci.yml');Workflow='Core,Git'}
            @{Label='a second workflow of the run';Paths=@('.github/workflows/nested.yml','.github/workflows/ci.yml');Workflow='Core,Git'}
        ) {
            $script:catalogue=$workflowCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths $Paths
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
            (@($result.SelectedSuites) -join ',')|Should -BeExactly 'Core,Git'
            $result.Suite|Should -BeExactly 'Selected'
            @($result.SmokeSuites).Count|Should -Be 0 -Because 'a companion that the workflow qualifies in full is never smoked'
            (@($result.WorkflowSuites) -join ',')|Should -BeExactly $Workflow
            ,$result.WorkflowSuites|Should -BeOfType [string[]]
        }

        It 'leaves no companion to WorkflowSuites for <Label>' -ForEach @(
            @{Label='a Core source';Paths=@('src/Core/src/Quietly/a.ps1')}
            @{Label='a shared input';Paths=@('build/companions.yaml')}
            @{Label='a workflow that no pull request run executes';Paths=@('.github/workflows/other.yml')}
            @{Label='the workflow of the tooling';Paths=@('.github/workflows/tooling-ci.yml')}
            @{Label='a documentation file';Paths=@('docs/a.md')}
        ) {
            $script:catalogue=$workflowCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths $Paths
            $result.WorkflowSuites.Count|Should -Be 0
            ,$result.WorkflowSuites|Should -BeOfType [string[]]
        }

        It 'leaves no companion to WorkflowSuites on a manual dispatch' {
            $script:catalogue=$workflowCatalogue
            $result=Get-QuietCiDispatchImpact -WorkspaceRoot $workflowRoot -Suite all
            $result.WorkflowSuites.Count|Should -Be 0
            ,$result.WorkflowSuites|Should -BeOfType [string[]]
        }

        It 'hands <File>, which no pull request run executes, to the script tests' -ForEach @(
            @{File='other.yml'},@{File='unreached.yml'},@{File='step.yml'},@{File='commented.yml'},@{File='action.yml'},@{File='elsewhere.yml'},@{File='quoted.yml'},@{File='CI.yml'}
        ) {
            $script:catalogue=$workflowCatalogue
            $path='.github/workflows/'+$File
            $result=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths @($path)
            $result.RunProducts|Should -BeFalse
            $result.RunTooling|Should -BeFalse
            $result.ConservativeFull|Should -BeFalse
            @($result.Reasons).Count|Should -Be 0
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly $path
        }

        It 'reads the workflows once for several changed ones, and never for a change elsewhere' {
            $script:catalogue=$workflowCatalogue
            Mock -ModuleName CiImpact Get-QuietCiPullRequestWorkflows {,[Collections.Generic.HashSet[string]]::new([string[]]@('companions-ci.yml','ci.yml'),[StringComparer]::Ordinal)}
            $result=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths @('.github/workflows/other.yml','.github/workflows/ci.yml','.github/workflows/unreached.yml')
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly '.github/workflows/other.yml,.github/workflows/ci.yml,.github/workflows/unreached.yml'
            $result.ConservativeFull|Should -BeTrue
            (@($result.Reasons|ForEach-Object {$_.Input+'|'+$_.Reason}) -join ',')|Should -BeExactly '.github/workflows/ci.yml|QualificationWorkflowChanged'
            Should -Invoke -ModuleName CiImpact Get-QuietCiPullRequestWorkflows -Times 1 -Exactly -ParameterFilter {$WorkspaceRoot -ceq $workflowRoot}
            $null=Get-QuietCiImpact -WorkspaceRoot $workflowRoot -ChangedPaths @('docs/a.md','.github/workflows/tooling-ci.yml','.github/workflows/core-ci.yml','build/companions.yaml')
            Should -Invoke -ModuleName CiImpact Get-QuietCiPullRequestWorkflows -Times 1 -Exactly
        }
    }

    Context 'local actions of a pull request run' {
        BeforeAll {
            # companions-ci.yml calls linux-images.yml and ci.yml. other.yml is called by none. layers and inner use each
            # other, as loop-a and loop-b do. gone has no file. A comment uses nothing.
            $actionRoot=[IO.Path]::Combine($TestDrive,'action-closure')
            $actionFiles=[ordered]@{
                '.github/workflows/companions-ci.yml'="jobs:`n  images:`n    uses: ./.github/workflows/linux-images.yml`n  products:`n    uses: ./.github/workflows/ci.yml`n  plan:`n    steps:`n      - uses: ./.github/actions/setup`n      - name: quoted`n        uses: `"./.github/actions/quoted`"   # with a comment`n      # - uses: ./.github/actions/commented`n      - uses: ./.github/actions/gone`n      - uses: ./.github/Actions/cased`n      - uses: ./.github/actions/trailing and more`n      - uses: x/.github/actions/elsewhere`n"
                '.github/workflows/linux-images.yml'="jobs:`n  prepare:`n    steps:`n      - uses: ./.github/actions/setup`n`t- uses: ./.github/actions/layers/`r`n      - uses: './.github/actions/group/deep'`n"
                '.github/workflows/ci.yml'="jobs:`n  test:`n    steps:`n      - uses: ./.github/actions/loop-a`n"
                '.github/workflows/other.yml'="jobs:`n  other:`n    steps:`n      - uses: ./.github/actions/unreached`n"
                '.github/actions/setup/action.yml'="runs:`n  steps:`n    - uses: actions/checkout@0000000000000000000000000000000000000000 # v1`n"
                '.github/actions/layers/action.yml'="runs:`n  steps:`n    - uses: ./.github/actions/inner`n"
                '.github/actions/inner/action.yaml'="runs:`n  steps:`n    - uses: ./.github/actions/layers`n    - uses: ./.github/actions/leaf`n"
                '.github/actions/loop-a/action.yml'="runs:`n  steps:`n    - uses: ./.github/actions/loop-b`n"
                '.github/actions/loop-b/action.yml'="runs:`n  steps:`n    - uses: ./.github/actions/loop-a`n"
                '.github/actions/unreached/action.yml'="runs:`n  steps:`n    - uses: ./.github/actions/behind-unreached`n"
            }
            # Written as they are: linux-images.yml ends a use with CR LF, which New-QuietTestFile would turn into LF.
            foreach($entry in $actionFiles.GetEnumerator()){
                $file=[IO.Path]::Combine($actionRoot,$entry.Key)
                $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
                [IO.File]::WriteAllText($file,$entry.Value,[Text.UTF8Encoding]::new($false))
            }
            $actionCatalogue=[pscustomobject]@{Configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core';
                Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
                Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'}}}
                Modules=@((New-QuietCiProject Core),(New-QuietCiProject Git))}
            $newActionMap={param([Collections.IDictionary]$Users)
                $map=[Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]]::new([StringComparer]::Ordinal)
                foreach($key in $Users.Keys){$map.Add($key,[Collections.Generic.HashSet[string]]::new([string[]]@($Users[$key]),[StringComparer]::Ordinal))}
                ,$map
            }
        }

        It 'maps every used action to the workflows that use it, directly or through another action' {
            $map=& (Get-Module CiImpact) {param($Root)Get-QuietCiActionWorkflows -WorkspaceRoot $Root -Workflows (Get-QuietCiPullRequestWorkflows -WorkspaceRoot $Root)} $actionRoot
            ,$map|Should -BeOfType ([Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]])
            $text=@(foreach($key in ($map.Keys|Sort-Object -CaseSensitive)){$key+'='+(@($map[$key]|Sort-Object -CaseSensitive) -join '+')}) -join ','
            $text|Should -BeExactly (@(
                '.github/actions/gone=companions-ci.yml','.github/actions/group/deep=linux-images.yml','.github/actions/inner=linux-images.yml'
                '.github/actions/layers=linux-images.yml','.github/actions/leaf=linux-images.yml','.github/actions/loop-a=ci.yml','.github/actions/loop-b=ci.yml'
                '.github/actions/quoted=companions-ci.yml','.github/actions/setup=companions-ci.yml+linux-images.yml'
            ) -join ',')
            $map.ContainsKey('.github/actions/Setup')|Should -BeFalse -Because 'an action directory keeps its case'
            $map['.github/actions/setup'].Contains('CI.yml')|Should -BeFalse -Because 'a workflow file name keeps its case'
        }

        It 'maps nothing without workflows' {
            $none=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $map=& (Get-Module CiImpact) {param($Root,$Workflows)Get-QuietCiActionWorkflows -WorkspaceRoot $Root -Workflows $Workflows} $actionRoot $none
            $map.Count|Should -Be 0
            $map=& (Get-Module CiImpact) {param($Root)Get-QuietCiActionWorkflows -WorkspaceRoot $Root -Workflows (Get-QuietCiPullRequestWorkflows -WorkspaceRoot $Root)} ([IO.Path]::Combine($TestDrive,'no-actions'))
            $map.Count|Should -Be 0
        }

        It 'reads <Path> as <Scope> for <Label>' -ForEach @(
            @{Label='no action';Users=@{};Path='.github/actions/a/action.yml';Scope='None'}
            @{Label='another action';Users=@{'.github/actions/b'='ci.yml'};Path='.github/actions/a/action.yml';Scope='None'}
            @{Label='an action whose name starts alike';Users=@{'.github/actions/a'='ci.yml'};Path='.github/actions/ab/action.yml';Scope='None'}
            @{Label='an action in another case';Users=@{'.github/actions/A'='ci.yml'};Path='.github/actions/a/action.yml';Scope='None'}
            @{Label='the directory of an action itself';Users=@{'.github/actions/a'='ci.yml'};Path='.github/actions/a';Scope='None'}
            @{Label='the image preparation alone';Users=@{'.github/actions/a'='linux-images.yml'};Path='.github/actions/a/action.yml';Scope='Images'}
            @{Label='a file beside the action';Users=@{'.github/actions/a'='linux-images.yml'};Path='.github/actions/a/lib/run.sh';Scope='Images'}
            @{Label='another workflow alone';Users=@{'.github/actions/a'='ci.yml'};Path='.github/actions/a/action.yml';Scope='Shared'}
            @{Label='a workflow named like the image preparation';Users=@{'.github/actions/a'='Linux-Images.yml'};Path='.github/actions/a/action.yml';Scope='Shared'}
            @{Label='the image preparation and another workflow';Users=@{'.github/actions/a'=@('linux-images.yml','ci.yml')};Path='.github/actions/a/action.yml';Scope='Shared'}
            @{Label='another workflow and the image preparation';Users=@{'.github/actions/a'=@('ci.yml','linux-images.yml')};Path='.github/actions/a/action.yml';Scope='Shared'}
            @{Label='an inner action of the image preparation below one that another workflow uses';Users=[ordered]@{'.github/actions/a/b'='linux-images.yml';'.github/actions/a'='ci.yml'};Path='.github/actions/a/b/action.yml';Scope='Shared'}
            @{Label='an outer action that another workflow uses above one of the image preparation';Users=[ordered]@{'.github/actions/a'='ci.yml';'.github/actions/a/b'='linux-images.yml'};Path='.github/actions/a/b/action.yml';Scope='Shared'}
            @{Label='two nested actions of the image preparation';Users=[ordered]@{'.github/actions/a'='linux-images.yml';'.github/actions/a/b'='linux-images.yml'};Path='.github/actions/a/b/action.yml';Scope='Images'}
            @{Label='an image action beside one that another workflow uses';Users=[ordered]@{'.github/actions/a'='linux-images.yml';'.github/actions/b'='ci.yml'};Path='.github/actions/a/action.yml';Scope='Images'}
        ) {
            $map=& $newActionMap $Users
            (& (Get-Module CiImpact) {param($Map,$Path)Get-QuietCiActionScope -ActionWorkflows $Map -Path $Path} $map $Path)|Should -BeExactly $Scope
        }

        It 'prepares the Linux images alone for <Path>, which the image preparation alone uses' -ForEach @(
            @{Path='.github/actions/layers/action.yml'},@{Path='.github/actions/inner/action.yaml'},@{Path='.github/actions/leaf/run.sh'},@{Path='.github/actions/group/deep/action.yml'}
        ) {
            $script:catalogue=$actionCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @($Path)
            $result.PrepareImages|Should -BeExactly $true
            $result.RunProducts|Should -BeFalse
            $result.RunTooling|Should -BeFalse
            $result.ConservativeFull|Should -BeFalse
            $result.Suite|Should -BeExactly 'None'
            @($result.FullSuites).Count+@($result.SmokeSuites).Count+@($result.BuildProjects).Count+@($result.ScriptPaths).Count|Should -Be 0
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly $Path
            (@($result.Reasons|ForEach-Object {$_.Input+'|'+($_.Package ?? '<null>')+'|'+($_.Project ?? '<null>')+'|'+$_.Companion+'|'+$_.Action+'|'+$_.Reason}) -join ',')|Should -BeExactly ($Path+'|<null>|<null>|Linux images|images|ImageActionChanged')
        }

        It 'hands <Path>, which no pull request run uses, to the script tests' -ForEach @(
            @{Path='.github/actions/unreached/action.yml'},@{Path='.github/actions/behind-unreached/action.yml'},@{Path='.github/actions/commented/action.yml'}
            @{Path='.github/actions/group/action.yml'},@{Path='.github/actions/group/other/action.yml'},@{Path='.github/actions/layersx/action.yml'}
            @{Path='.github/actions/cased/action.yml'},@{Path='.github/actions/trailing/action.yml'},@{Path='.github/actions/elsewhere/action.yml'}
        ) {
            $script:catalogue=$actionCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @($Path)
            $result.PrepareImages|Should -BeExactly $false
            $result.RunProducts|Should -BeFalse
            $result.RunTooling|Should -BeFalse
            $result.ConservativeFull|Should -BeFalse
            @($result.Reasons).Count|Should -Be 0
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly $Path
        }

        It 'qualifies everything for <Path>, which another workflow of a pull request run uses' -ForEach @(
            @{Path='.github/actions/setup/action.yml'},@{Path='.github/actions/quoted/action.yml'},@{Path='.github/actions/gone/action.yml'}
            @{Path='.github/actions/loop-a/action.yml'},@{Path='.github/actions/loop-b/action.yml'}
        ) {
            $script:catalogue=$actionCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @($Path)
            $result.PrepareImages|Should -BeExactly $false
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
            $result.RunTooling|Should -BeTrue
            $result.ConservativeFull|Should -BeTrue
            @($result.ScriptInputPaths).Count|Should -Be 0
            (@($result.Reasons|ForEach-Object {$_.Input+'|'+$_.Companion+'|'+$_.Action+'|'+$_.Reason}) -join ',')|Should -BeExactly ($Path+'|*|full|SharedInputChanged')
        }

        It 'keeps the image preparation of one action beside everything that another selects' {
            $script:catalogue=$actionCatalogue
            $result=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @('.github/actions/layers/action.yml','.github/actions/setup/action.yml','.github/actions/unreached/action.yml')
            $result.PrepareImages|Should -BeExactly $true
            $result.ConservativeFull|Should -BeTrue
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly '.github/actions/layers/action.yml,.github/actions/unreached/action.yml'
            (@($result.Reasons|ForEach-Object {$_.Reason}) -join ',')|Should -BeExactly 'ImageActionChanged,SharedInputChanged'
        }

        It 'prepares no image for a change that names no action' {
            $script:catalogue=$actionCatalogue
            (Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @('docs/a.md','build/companions.yaml','.github/containers/a.sh')).PrepareImages|Should -BeExactly $false
            (Get-QuietCiDispatchImpact -WorkspaceRoot $actionRoot -Suite all).PrepareImages|Should -BeExactly $false
        }

        It 'reads the workflows and the actions once for several changed actions, and never for a change elsewhere' {
            $script:catalogue=$actionCatalogue
            Mock -ModuleName CiImpact Get-QuietCiPullRequestWorkflows {,[Collections.Generic.HashSet[string]]::new([string[]]@('linux-images.yml'),[StringComparer]::Ordinal)}
            Mock -ModuleName CiImpact Get-QuietCiActionWorkflows {
                $map=[Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]]::new([StringComparer]::Ordinal)
                $map.Add('.github/actions/mocked',[Collections.Generic.HashSet[string]]::new([string[]]@('linux-images.yml'),[StringComparer]::Ordinal))
                ,$map
            }
            $result=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @('.github/actions/mocked/action.yml','.github/actions/setup/action.yml','.github/actions/mocked/run.sh')
            $result.PrepareImages|Should -BeExactly $true
            (@($result.ScriptInputPaths) -join ',')|Should -BeExactly '.github/actions/mocked/action.yml,.github/actions/setup/action.yml,.github/actions/mocked/run.sh'
            Should -Invoke -ModuleName CiImpact Get-QuietCiPullRequestWorkflows -Times 1 -Exactly -ParameterFilter {$WorkspaceRoot -ceq $actionRoot}
            Should -Invoke -ModuleName CiImpact Get-QuietCiActionWorkflows -Times 1 -Exactly -ParameterFilter {$WorkspaceRoot -ceq $actionRoot -and $Workflows.Count -eq 1 -and $Workflows.Contains('linux-images.yml')}
            $null=Get-QuietCiImpact -WorkspaceRoot $actionRoot -ChangedPaths @('docs/a.md','build/companions.yaml','.github/containers/a.sh','scripts/a.ps1')
            Should -Invoke -ModuleName CiImpact Get-QuietCiPullRequestWorkflows -Times 1 -Exactly
            Should -Invoke -ModuleName CiImpact Get-QuietCiActionWorkflows -Times 1 -Exactly
        }
    }

    It 'smokes a dependent companion when only its dependency is selected through a workflow' {
        $catalogue=& $newCatalogue ([Random]::new(1))
        $catalogue.Configuration.Companions.Clear()
        $catalogue.Configuration.Companions.Add('Core',[pscustomobject]@{Name='Core';requires=@();Image='base'})
        $catalogue.Configuration.Companions.Add('Git',[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'})
        $catalogue.Configuration.Suites.Clear()
        $catalogue.Configuration.Suites.Add('Core',[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'})
        $catalogue.Configuration.Suites.Add('Git',[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'})
        $result=& $impact $catalogue @('.github/workflows/core-ci.yml')
        $result.Suite|Should -BeExactly 'Core'
        @($result.SmokeSuites)|Should -Be @('Git')
        @($result.Reasons|Where-Object Action -CEQ 'smoke').Companion|Should -Be @('Git')
    }

    It 'rejects malformed changed paths with CiImpactPathInvalid before reading the catalogue' -ForEach @(
        @{Path=''},@{Path='a\b.ps1'},@{Path='/abs.ps1'},@{Path='src/../x.ps1'},@{Path="a$([char]0)b"},@{Path='..'}
    ) {
        $script:catalogue=& $newCatalogue ([Random]::new(2))
        {Get-QuietCiImpact -WorkspaceRoot $TestDrive -ChangedPaths @('docs/a.md',$Path)}|Should -Throw -ExpectedMessage 'CiImpactPathInvalid'
        Should -Invoke -ModuleName CiImpact Read-QuietCiCompanions -Times 0 -Exactly
    }

    It 'fails only with CiImpactPathInvalid or CiImpactPathUnclassified on fuzzed paths' {
        $null=Invoke-QuietProperty -Name 'impact-fuzz' -Seed $seed -Count 150 -Generator {param($random)
            [pscustomobject]@{Catalogue=(& $newCatalogue $random);Paths=[string[]]@(1..$random.Next(1,4)|ForEach-Object {New-QuietFuzzPath $random})}
        } -Property {param($case)
            try{$result=& $impact $case.Catalogue $case.Paths}catch{if($_.Exception.Message -cne 'CiImpactPathInvalid' -and $_.Exception.Message -cnotmatch '\ACiImpactPathUnclassified: [^\r\n]+\z'){throw};return $true}
            $result.SchemaVersion -eq 2
        }
    }
}

Describe 'Get-QuietCiDispatchImpact' {
    BeforeAll {
        $dispatch={param($Catalogue,[string[]]$Suite)
            $script:catalogue=$Catalogue
            Get-QuietCiDispatchImpact -WorkspaceRoot $TestDrive -Suite $Suite
        }
        # Every manual plan qualifies the requested companions and tooling only, never reads a diff, and explains each one.
        $assertShape={param($Result,[string[]]$Full,[bool]$Tooling=$false)
            $Result.SchemaVersion|Should -Be 2
            $Result.RunProducts|Should -Be ($Full.Count -gt 0)
            $Result.RunTooling|Should -Be $Tooling
            $Result.ConservativeFull|Should -BeFalse
            @($Result.ChangedPaths).Count|Should -Be 0
            @($Result.BuildProjects).Count|Should -Be 0
            @($Result.ScriptPaths).Count|Should -Be 0
            @($Result.ScriptInputPaths).Count|Should -Be 0
            ,$Result.ScriptInputPaths|Should -BeOfType [string[]]
            (@($Result.SelectedSuites) -join ',')|Should -BeExactly ($Full -join ',')
            $Result.Suite|Should -BeExactly $(if($Full.Count -eq 1){$Full[0]}elseif($Full.Count){'Selected'}else{'None'})
            $explained=@($Full)+@(if($Tooling){'Tooling'})
            (@($Result.Reasons|Where-Object Action -CEQ 'full'|ForEach-Object {$_.Input+'|'+$_.Companion+'|'+$_.Reason}) -join ',')|Should -BeExactly ((@($explained|ForEach-Object {'workflow_dispatch|'+$_+'|ManualDispatch'})) -join ',')
            (@($Result.Reasons|Where-Object Action -CEQ 'smoke'|ForEach-Object {$_.Companion}|Sort-Object) -join ',')|Should -BeExactly (@($Result.SmokeSuites) -join ',')
        }
    }
    BeforeEach {
        Mock -ModuleName CiImpact Read-QuietCiCompanions { $script:catalogue.Configuration }
    }

    It 'qualifies every companion and the full tooling for all, in catalogue order, without smokes' {
        $null=Invoke-QuietProperty -Name 'dispatch-all' -Seed $seed -Count 30 -Generator {param($random)
            [pscustomobject]@{Catalogue=(& $newCatalogue $random);Spelling=(Get-QuietRandomItem $random @('all','ALL','All',' all '))}
        } -Property {param($case)
            $result=& $dispatch $case.Catalogue @($case.Spelling)
            & $assertShape $result ([string[]]@($case.Catalogue.Configuration.Companions.Keys)) $true
            @($result.SmokeSuites).Count -eq 0
        }
    }

    It 'runs only the full tooling for <Spelling>' -ForEach @(
        @{Spelling=@('Tooling')}
        @{Spelling=@('tooling')}
        @{Spelling=@(' TOOLING , tooling ')}
    ) {
        $catalogue=& $newCatalogue ([Random]::new(5))
        $result=& $dispatch $catalogue $Spelling
        & $assertShape $result ([string[]]@()) $true
        @($result.SmokeSuites).Count|Should -Be 0
    }

    It 'adds the full tooling to the named companions for <Spelling>' -ForEach @(
        @{Spelling=@('Core','Tooling')}
        @{Spelling=@('tooling,core')}
    ) {
        $catalogue=& $newCatalogue ([Random]::new(6))
        $catalogue.Configuration.Companions.Clear()
        $catalogue.Configuration.Companions.Add('Core',[pscustomobject]@{Name='Core';requires=@();Image='base'})
        $result=& $dispatch $catalogue $Spelling
        & $assertShape $result ([string[]]@('Core')) $true
    }

    It 'qualifies the named companions and smokes their unselected dependents' {
        $null=Invoke-QuietProperty -Name 'dispatch-named' -Seed $seed -Count 60 -Generator {param($random)
            $catalogue=& $newCatalogue $random
            $names=[string[]](Get-QuietRandomSubset $random @($catalogue.Configuration.Companions.Keys) 0.4)
            if(!$names.Count){$names=[string[]]@(Get-QuietRandomItem $random @($catalogue.Configuration.Companions.Keys))}
            # Each name is spelled in a random case, possibly repeated, as items or as one comma-separated value.
            $spelled=@(foreach($name in [string[]](Get-QuietShuffle $random ([string[]]$names+[string[]](Get-QuietRandomSubset $random $names 0.3)))){if($random.Next(0,2)){$name.ToLowerInvariant()}else{$name.ToUpperInvariant()}})
            $suite=if($random.Next(0,2)){[string[]]$spelled}else{[string[]]@(($spelled|ForEach-Object {' '+$_+' '}) -join ',')}
            [pscustomobject]@{Catalogue=$catalogue;Names=$names;Suite=$suite}
        } -Property {param($case)
            $result=& $dispatch $case.Catalogue $case.Suite
            $order=[string[]]@($case.Catalogue.Configuration.Companions.Keys|Where-Object {$_ -cin $case.Names})
            & $assertShape $result $order
            (@($result.SmokeSuites) -join ',') -ceq (@(& $expectedSmokes $case.Catalogue $order) -join ',')
        }
    }

    It 'rejects <Name> with <Error> before planning anything' -ForEach @(
        @{Name='no value';Suite=$null;Error='CiDispatchSuiteRequired'}
        @{Name='an empty list';Suite=@();Error='CiDispatchSuiteRequired'}
        @{Name='blank items';Suite=@('',' ',' , ');Error='CiDispatchSuiteRequired'}
        @{Name='an unknown companion';Suite=@('Core','Nope');Error='CiDispatchSuiteUnknown: Nope'}
        @{Name='a companion prefix';Suite=@('Cor');Error='CiDispatchSuiteUnknown: Cor'}
        @{Name='a wildcard';Suite=@('*');Error='CiDispatchSuiteUnknown: `*'}
    ) {
        $catalogue=& $newCatalogue ([Random]::new(3))
        $catalogue.Configuration.Companions.Clear()
        $catalogue.Configuration.Companions.Add('Core',[pscustomobject]@{Name='Core';requires=@();Image='base'})
        {& $dispatch $catalogue $Suite}|Should -Throw -ExpectedMessage $Error
    }

    It 'smokes Git when only Core is dispatched' {
        $catalogue=& $newCatalogue ([Random]::new(4))
        $catalogue.Configuration.Companions.Clear()
        $catalogue.Configuration.Companions.Add('Core',[pscustomobject]@{Name='Core';requires=@();Image='base'})
        $catalogue.Configuration.Companions.Add('Git',[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'})
        $catalogue.Configuration.Suites.Clear()
        $catalogue.Configuration.Suites.Add('Core',[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Core'})
        $catalogue.Configuration.Suites.Add('Git',[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='T.Git'})
        $result=& $dispatch $catalogue @('core')
        & $assertShape $result ([string[]]@('Core'))
        @($result.SmokeSuites)|Should -Be @('Git')
        @($result.Reasons|Where-Object Action -CEQ 'smoke'|ForEach-Object {$_.Input+'|'+$_.Reason})|Should -Be @('DependencyGraph|ChangedRuntimeDependency')
    }
}

Describe 'Get-QuietCiImpact over the .NET project graph' {
    BeforeAll {
        $core='src/Core/src/Quietly';$git='src/Git/src/Quietly.Git'
        $tool='src/Tooling/test/Quietly.Tooling.Tests'
        $package={param([string]$Name,[string]$Version='',[string]$Override='')[pscustomobject]@{Name=$Name;Condition='';Version=$Version;VersionOverride=$Override}}
        $node={param([string]$Path,[string]$Module,[string]$Group,[string[]]$Imports=@(),[object[]]$Packages=@(),[string[]]$References=@(),[string]$Failure)
            [pscustomobject]@{Path=$Path;Module=$Module;Group=$Group;IsTest=$false;Packages=$Packages;References=$References;Imports=$Imports;Frameworks=@('net11.0');RequiresEvaluation=$false;EvaluationFailure=$(if($Failure){$Failure}else{$null})}
        }
        $p=@{
            Native="$core/Net/Core.Native/Core.Native.csproj";Base="$core/Net/Core.Base/Core.Base.csproj";Nat="$core/Net/Core.Nat/Core.Nat.csproj"
            Over="$core/Net/Core.Over/Core.Over.csproj";Shadow="$core/Net/Core.Native/Shadow.csproj";Git="$git/Net/Git.Native/Git.Native.csproj";Tool="$tool/Net/Tool/Tool.csproj"
        }
        # Consumers precede their dependencies so a single directional scan cannot find the full closure.
        $graph=@(
            (& $node $p.Tool 'Quietly.Tooling.Tests' 'Tooling' @('Directory.Build.props') @() @($p.Git))
            (& $node $p.Git 'Quietly.Git' 'Git' @('Directory.Packages.props') @((& $package 'Other.Pkg')) @($p.Native))
            (& $node $p.Native 'Quietly' 'Core' @('Directory.Build.props','Directory.Packages.props') @((& $package 'Foo.Bar')) @($p.Base))
            (& $node $p.Base 'Quietly' 'Core')
            (& $node $p.Nat 'Quietly' 'Core' @('Directory.Packages.props') @((& $package 'Foo.Bar' '1.0.0')))
            (& $node $p.Over 'Quietly' 'Core' @('Directory.Packages.props') @((& $package 'Foo.Bar' '' '2.0.0')))
            # Same directory as Core.Native but owned by Git, and a central package user that does not import the file.
            (& $node $p.Shadow 'Quietly.Git' 'Git' @() @((& $package 'Foo.Bar')))
        )
        $configuration=[pscustomobject]@{Path='c';SHA256=('0'*64);Base='Core'
            Companions=[ordered]@{Core=[pscustomobject]@{Name='Core';requires=@();Image='base'};Git=[pscustomobject]@{Name='Git';requires=@('Core');Image='overlay'}}
            Suites=[ordered]@{Core=[pscustomobject]@{Name='Core';Group='Core';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='Quietly.Tests'};Git=[pscustomobject]@{Name='Git';Group='Git';Requires=@('Git');CoreEvidence=$false;Qualification=@();TestsModule='Quietly.Git.Tests'}}}
        $modules=@((New-QuietCiProject Core),(New-QuietCiProject Core -Test),(New-QuietCiProject Git),(New-QuietCiProject Git -Test))
        $central={param([string]$Items,[string]$Properties='')
            '<Project><PropertyGroup><ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>'+$Properties+'</PropertyGroup><ItemGroup>'+$Items+'</ItemGroup></Project>'
        }
        $baseline=& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />'
        $smoke='DependencyGraph|<null>|<null>|Git|smoke|ChangedRuntimeDependency'
        $text={param($Reasons)@(foreach($reason in @($Reasons)){(@($reason.Input,$reason.Package,$reason.Project,$reason.Companion,$reason.Action,$reason.Reason)|ForEach-Object {if($null -eq $_){'<null>'}else{[string]$_}}) -join '|'})}
        $run={param([string[]]$Paths,[hashtable]$Previous=@{})Get-QuietCiImpact -WorkspaceRoot $TestDrive -ChangedPaths $Paths -PreviousFiles $Previous}
    }
    BeforeEach {
        $script:graph=$graph;$script:evaluated=$null;$script:ciConfiguration=$configuration;$script:ciModules=$modules
        Mock -ModuleName CiImpact Read-QuietCiCompanions { $script:ciConfiguration }
        Mock -ModuleName CiImpact Get-QuietWorkspaceProjects { $script:ciModules }
        Mock -ModuleName CiImpact Get-QuietCiProjectGraph { $script:evaluated=[bool]$Evaluate;$script:graph }
        $props=[IO.Path]::Combine($TestDrive,'Directory.Packages.props')
        if(Test-Path -LiteralPath $props){Remove-Item -LiteralPath $props}
    }

    It 'evaluates MSBuild for <Path> exactly when a C# or build file changes' -ForEach @(
        @{Path='docs/a.md';Evaluate=$false},@{Path='scripts/a.ps1';Evaluate=$false},@{Path='src/Core/src/Quietly/b.cs';Evaluate=$true}
        @{Path='src/Core/src/Quietly/b.csproj';Evaluate=$true},@{Path='Directory.Build.props';Evaluate=$true},@{Path='a/b.targets';Evaluate=$true}
    ) {
        $null=& $run @($Path)
        $script:evaluated|Should -Be $Evaluate
    }

    It 'runs every companion conservatively when a project cannot be evaluated' {
        $script:graph=@((& $node $p.Native 'Quietly' 'Core' -Failure 'MSB4025'))
        $result=& $run @('docs/a.md')
        (& $text $result.Reasons)|Should -Be @("MSBuildEvaluation|<null>|$($p.Native)|*|full|EvaluationUnavailable: MSB4025")
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
        $result.ConservativeFull|Should -BeTrue
        $result.RunTooling|Should -BeFalse
    }

    It 'records one shared reason for an input that every qualification job reads' {
        (& $text (& $run @('build/companions.yaml')).Reasons)|Should -Be @('build/companions.yaml|<null>|<null>|*|full|SharedInputChanged')
    }

    It 'records one shared reason for a workflow that a pull request run executes' {
        (& $text (& $run @('.github/workflows/companions-ci.yml')).Reasons)|Should -Be @('.github/workflows/companions-ci.yml|<null>|<null>|*|full|QualificationWorkflowChanged')
    }

    It 'qualifies the owner without building it for a non C# file beside a project' {
        $path="$core/Net/Core.Native/run.ps1"
        $result=& $run @($path)
        (& $text $result.Reasons)|Should -Be @("$path|<null>|$core|Core|full|SourceChanged",$smoke)
        @($result.BuildProjects).Count|Should -Be 0
        (@($result.ChangedPaths) -join ',')|Should -BeExactly $path
        $result.ConservativeFull|Should -BeFalse
    }

    It 'qualifies only the owning companion for its own automation, without building or smoking dependents' {
        $path='src/Core/scripts/Export-Reference.ps1'
        $result=& $run @($path)
        (& $text $result.Reasons)|Should -Be @("$path|<null>|<null>|Core|full|CompanionAutomationChanged")
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        @($result.SmokeSuites).Count|Should -Be 0
        @($result.BuildProjects).Count|Should -Be 0
        @($result.ScriptPaths).Count|Should -Be 0
        $result.ConservativeFull|Should -BeFalse
        $result.RunTooling|Should -BeFalse
    }

    It 'keeps the conservative plan for a shared input listed <Order> companion automation' -ForEach @(
        @{Order='after';Paths=@('src/Git/scripts/Export-Reference.ps1','build/companions.yaml')}
        @{Order='before';Paths=@('build/companions.yaml','src/Git/scripts/Export-Reference.ps1')}
    ) {
        $result=& $run $Paths
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
        $result.ConservativeFull|Should -BeTrue
        $result.RunTooling|Should -BeTrue
        (@(& $text $result.Reasons|Sort-Object) -join "`n")|Should -BeExactly (@('build/companions.yaml|<null>|<null>|*|full|SharedInputChanged','src/Git/scripts/Export-Reference.ps1|<null>|<null>|Git|full|CompanionAutomationChanged') -join "`n")
    }

    It 'stops at an unclassified path whatever a shared input or a script input selects <Order> it' -ForEach @(
        @{Order='after';Paths=@('build/x.txt','build/companions.yaml','.github/dependabot.yml','src/Git/scripts/Export-Reference.ps1')}
        @{Order='before';Paths=@('build/companions.yaml','.github/dependabot.yml','src/Git/scripts/Export-Reference.ps1','build/x.txt')}
    ) {
        {& $run $Paths}|Should -Throw -ExpectedMessage 'CiImpactPathUnclassified: build/x.txt'
    }

    It 'does not schedule dependent smokes for a Core test-only change' {
        $path='src/Core/test/Quietly.Tests/ReadyToRun.Tests.ps1'
        $result=& $run @($path)
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        @($result.SmokeSuites).Count|Should -Be 0
        $result.RunProducts|Should -BeTrue
        $result.RunTooling|Should -BeFalse
    }

    It 'builds a changed Core test project without scheduling dependent runtime smokes' {
        $testProject='src/Core/test/Quietly.Tests/Quietly.Tests.csproj'
        $script:graph=@((& $node $testProject 'Quietly.Tests' 'Core'))
        $script:graph[0].IsTest=$true
        $result=& $run @('src/Core/test/Quietly.Tests/AutomationContracts.cs')
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        @($result.BuildProjects)|Should -BeExactly $testProject
        @($result.SmokeSuites).Count|Should -Be 0
    }

    It 'does not smoke dependents when an inherited input only affects a Core test project' {
        $testProject='src/Core/test/Quietly.Tests/Quietly.Tests.csproj'
        $script:graph=@((& $node $testProject 'Quietly.Tests' 'Core' @('Directory.Build.props')))
        $script:graph[0].IsTest=$true
        $result=& $run @('Directory.Build.props')
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        @($result.BuildProjects)|Should -BeExactly $testProject
        @($result.SmokeSuites).Count|Should -Be 0
    }

    It 'builds the owning project of <Leaf>, its reverse and forward closures, without selecting dependents' -ForEach @(
        @{Leaf='Interop.cs'},@{Leaf='Nested/Interop.cs'},@{Leaf='Core.Native.csproj'}
    ) {
        $path="$core/Net/Core.Native/$Leaf"
        $result=& $run @($path)
        (& $text $result.Reasons)|Should -Be @("$path|<null>|$core|Core|full|SourceChanged","$path||$($p.Native)|Core|build|SourceChanged",$smoke)
        @($result.BuildProjects)|Should -Be @(@($p.Native,$p.Base,$p.Git,$p.Tool)|Sort-Object)
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        (@($result.SmokeSuites) -join ',')|Should -BeExactly 'Git'
    }

    It 'follows the forward reference closure transitively' {
        $result=& $run @("$git/Net/Git.Native/Repository.cs")
        @($result.BuildProjects)|Should -Be @(@($p.Native,$p.Base,$p.Git,$p.Tool)|Sort-Object)
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Git'
        @($result.SmokeSuites).Count|Should -Be 0
    }

    It 'visits cyclic prerequisites once without selecting their unrelated consumers' {
        $script:graph=@(
            (& $node $p.Shadow 'Quietly.Git' 'Git' -References @($p.Base))
            (& $node $p.Git 'Quietly.Git' 'Git' -References @($p.Native))
            (& $node $p.Native 'Quietly' 'Core' -References @($p.Base))
            (& $node $p.Base 'Quietly' 'Core' -References @($p.Nat))
            (& $node $p.Nat 'Quietly' 'Core' -References @($p.Base))
        )

        $result=& $run @("$core/Net/Core.Native/Interop.cs")
        @($result.BuildProjects)|Should -Be @(@($p.Native,$p.Base,$p.Nat,$p.Git)|Sort-Object)
        @($result.FullSuites)|Should -Be @('Core')
        @($result.SmokeSuites)|Should -Be @('Git')
    }

    It 'owns <Path> by module name only up to a separator' -ForEach @(
        @{Path='Quietly/a.ps1';Owned=$true}
        @{Path='src/Core/src/Quietly/a.ps1';Owned=$true}
        @{Path='QuietlyX/a.ps1';Owned=$false}
        @{Path='src/Core/src/QuietlyX/a.ps1';Owned=$false}
    ) {
        if($Owned){
            $result=& $run @($Path)
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
            $result.ConservativeFull|Should -BeFalse
        }else{
            # A sibling whose name only starts like the module belongs to nobody: no rule names it while the checkout holds it.
            $held=[IO.Path]::Combine($TestDrive,'held-'+[guid]::NewGuid().ToString('N'))
            $null=New-QuietTestFile ([IO.Path]::Combine($held,$Path))
            {Get-QuietCiImpact -WorkspaceRoot $held -ChangedPaths @($Path)}|Should -Throw -ExpectedMessage ('CiImpactPathUnclassified: '+$Path)
        }
    }

    It 'builds the importers of an inherited build input <Path>' -ForEach @(
        @{Path='Directory.Build.props';Affected=@('Tool','Native')}
        @{Path='global.json';Affected=@('Tool','Git','Native','Base','Nat','Over','Shadow')}
        @{Path='NuGet.Config';Affected=@()}
    ) {
        $result=& $run @($Path)
        $expected=@(foreach($key in $Affected){$project=$graph|Where-Object Path -CEQ $p[$key];"$Path||$($project.Path)|$($project.Group)|build|InheritedBuildInput"})
        ((& $text @($result.Reasons|Where-Object Action -CEQ 'build')) -join "`n")|Should -BeExactly ($expected -join "`n")
        $result.ConservativeFull|Should -BeFalse
        if(!$Affected.Count){@($result.BuildProjects).Count|Should -Be 0}
    }

    It 'selects the owner suites of the props importers' {
        $result=& $run @('Directory.Build.props')
        # Tool (Tooling) and Core.Native import it; Git.Native is only rebuilt as a reverse dependency.
        (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
        (@($result.SmokeSuites) -join ',')|Should -BeExactly 'Git'
        @($result.BuildProjects)|Should -Be @(@($p.Native,$p.Base,$p.Git,$p.Tool)|Sort-Object)
        $result.RunTooling|Should -BeFalse
    }

    Context 'imports, modules and global.json compared with their exact case' {
        BeforeEach {
            # A project that names every input with another case, in the directory of Core.Base.
            $script:caseProject="$core/Net/Core.Base/Case.csproj"
            $script:graph=@($graph)+@(& $node $script:caseProject 'quietly' 'Core' @('directory.packages.props','directory.build.props','global.JSON') @((& $package 'Foo.Bar')))
        }

        It 'never builds the project for <Case>' -ForEach @(
            @{Case='a central package bump';Paths=@('Directory.Packages.props');After='<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />';Properties='';Before=$true}
            @{Case='a bump under transitive pinning';Paths=@('Directory.Packages.props');After='<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />';Properties='<CentralPackageTransitivePinningEnabled>true</CentralPackageTransitivePinningEnabled>';Before=$true}
            @{Case='a restore policy change';Paths=@('Directory.Packages.props');After='<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />';Properties='';Changed='<CentralPackageVersionOverrideEnabled>false</CentralPackageVersionOverrideEnabled>';Before=$true}
            @{Case='a central file without baseline';Paths=@('Directory.Packages.props');After='<PackageVersion Include="Foo.Bar" Version="1.0.0" />';Properties='';Before=$false}
            @{Case='an inherited props file';Paths=@('Directory.Build.props');After=$null;Properties='';Before=$false}
            @{Case='a global.json spelled with another case';Paths=@('Global.json');After=$null;Properties='';Before=$false}
            @{Case='a C# change in its directory';Paths=@('src/Core/src/Quietly/Net/Core.Base/a.cs');After=$null;Properties='';Before=$false}
        ) {
            # Changed is a property only the new file declares: the restore policy differs from the baseline.
            if($null -ne $After){[IO.File]::WriteAllText([IO.Path]::Combine($TestDrive,'Directory.Packages.props'),(& $central $After ($Properties+$Changed)),[Text.UTF8Encoding]::new($false))}
            $previous=if($Before){@{'Directory.Packages.props'=(& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $Properties)}}else{@{}}
            $result=& $run $Paths $previous
            @($result.BuildProjects)|Should -Not -Contain $script:caseProject
        }

        It 'reads a central file that changes only by case outside its packages as a restore policy change' {
            [IO.File]::WriteAllText([IO.Path]::Combine($TestDrive,'Directory.Packages.props'),(& $central '<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />').Replace('>true<','>TRUE<'),[Text.UTF8Encoding]::new($false))
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$baseline}
            @($result.Reasons|Where-Object Action -CEQ 'build'|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -BeExactly @('CentralRestorePolicyChanged')
        }
    }

    Context 'Directory.Packages.props' {
        BeforeAll {
            $write={param([string]$Text)[IO.File]::WriteAllText([IO.Path]::Combine($TestDrive,'Directory.Packages.props'),$Text,[Text.UTF8Encoding]::new($false))}
            $expectBuilds={param([string[]]$Keys,[string]$Reason,[string]$Package)@(foreach($key in $Keys){$project=$graph|Where-Object Path -CEQ $p[$key];"Directory.Packages.props|$Package|$($project.Path)|$($project.Group)|build|$Reason"})}
        }

        It 'builds only central consumers of a bumped package without a local version' {
            & $write (& $central '<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />')
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$baseline}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Native') 'CentralPackageConsumer' 'foo.bar')
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core'
            $result.ConservativeFull|Should -BeFalse
        }

        It 'joins every bumped package in the build reason' {
            & $write (& $central '<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.1.0" />')
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$baseline}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Git','Native') 'CentralPackageConsumer' 'foo.bar,other.pkg')
            (@($result.FullSuites) -join ',')|Should -BeExactly 'Core,Git'
        }

        It 'builds every importer conservatively when transitive pinning is enabled' {
            $pinning='<CentralPackageTransitivePinningEnabled>true</CentralPackageTransitivePinningEnabled>'
            & $write (& $central '<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $pinning)
            $before=& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $pinning
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$before}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Git','Native','Nat','Over') 'TransitivePinningRequiresResolvedConsumerGraph' 'foo.bar')
            $result.ConservativeFull|Should -BeTrue
        }

        It 'treats a disabled transitive pinning <Value> as a plain central bump' -ForEach @(@{Value='false'},@{Value=' False '}) {
            $pinning="<CentralPackageTransitivePinningEnabled>$Value</CentralPackageTransitivePinningEnabled>"
            & $write (& $central '<PackageVersion Include="Foo.Bar" Version="1.1.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $pinning)
            $before=& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $pinning
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$before}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Native') 'CentralPackageConsumer' 'foo.bar')
            $result.ConservativeFull|Should -BeFalse
        }

        It 'builds nothing when pinning is enabled but no package changes' {
            $pinning='<CentralPackageTransitivePinningEnabled>true</CentralPackageTransitivePinningEnabled>'
            & $write (& $central '<PackageVersion Include="Other.Pkg" Version="3.0.0" /><PackageVersion Include="Foo.Bar" Version="1.0.0" />' $pinning)
            $before=& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' $pinning
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$before}
            @($result.Reasons).Count|Should -Be 0
            @($result.BuildProjects).Count|Should -Be 0
            $result.ConservativeFull|Should -BeFalse
            $result.RunProducts|Should -BeFalse
        }

        It 'builds every importer when the central restore policy changes' {
            & $write (& $central '<PackageVersion Include="Foo.Bar" Version="1.0.0" /><PackageVersion Include="Other.Pkg" Version="3.0.0" />' '<CentralPackageVersionOverrideEnabled>false</CentralPackageVersionOverrideEnabled>')
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$baseline}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Git','Native','Nat','Over') 'CentralRestorePolicyChanged' '')
            $result.ConservativeFull|Should -BeFalse
        }

        It 'treats a deleted central file as a restore policy change of every removed package' {
            $result=& $run @('Directory.Packages.props') @{'Directory.Packages.props'=$baseline}
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Git','Native','Nat','Over') 'CentralRestorePolicyChanged' 'foo.bar,other.pkg')
            $result.ConservativeFull|Should -BeFalse
        }

        It 'builds every importer conservatively without a baseline' {
            & $write $baseline
            $result=& $run @('Directory.Packages.props')
            (& $text @($result.Reasons|Where-Object Action -CEQ 'build'))|Should -Be (& $expectBuilds @('Git','Native','Nat','Over') 'BaselineUnavailable' '')
            $result.ConservativeFull|Should -BeTrue
        }
    }
}

Describe 'CiImpact entry points called by a script without try' {
    BeforeAll {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
        $library=Import-QuietTestLibrary -Name CiImpact
        # New-CiImpactPlan.ps1 stops at errors and calls both functions outside any try. Pester runs every test inside one,
        # and a try anywhere on the stack ends the function at a .NET exception whatever its preference. A runspace of its
        # own, set up as that script, has none: only the preference of the function decides whether the first error ends it.
        $invokeAlone={param([string]$Setup,[string]$Command,[hashtable]$Arguments)
            $shell=[powershell]::Create()
            try{
                $script='param($Path,$Setup,$Command,$Arguments) $ErrorActionPreference=''Stop''; $module=Import-Module -Name $Path -PassThru -DisableNameChecking -ErrorAction Stop; & $module ([scriptblock]::Create($Setup)); & $Command @Arguments'
                $null=$shell.AddScript($script).AddParameters(@{Path=$library.Path;Setup=$Setup;Command=$Command;Arguments=$Arguments})
                $output=@($shell.Invoke())
                [pscustomobject]@{Threw=$false;Output=$output;Message=''}
            }catch{[pscustomobject]@{Threw=$true;Output=@();Message=[string]$_.Exception.InnerException.Message+' '+$_.Exception.Message}}
            finally{$shell.Dispose()}
        }
    }

    It 'stops Get-QuietCiImpact at a central file it cannot read' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($TestDrive,'unreadable','Directory.Packages.props'))
        # Without a baseline the plan never needs the content, so nothing but the preference turns the failed read into a failure.
        $setup='function script:Read-QuietCiCompanions {[pscustomobject]@{Base=''Core'';Companions=[ordered]@{Core=[pscustomobject]@{Name=''Core'';requires=@()}};Suites=[ordered]@{}}}
function script:Get-QuietWorkspaceProjects {@()}
function script:Get-QuietCiProjectGraph {@()}'
        $outcome=& $invokeAlone $setup 'Get-QuietCiImpact' @{WorkspaceRoot=$TestDrive;ChangedPaths=@('unreadable/Directory.Packages.props')}
        $outcome.Threw|Should -BeTrue
        $outcome.Message|Should -Match 'ReadAllText'
    }

    It 'stops Get-QuietCiDispatchImpact at a catalogue key that is no name' {
        # The selection is a set of strings: adding an object key fails, and without the preference the plan would go on.
        $setup='function script:Read-QuietCiCompanions {
    $companions=[ordered]@{};$companions[[pscustomobject]@{Name=''Core''}]=$null
    [pscustomobject]@{Companions=$companions}
}
function script:Get-QuietCiDependentSmokes {@()}'
        $outcome=& $invokeAlone $setup 'Get-QuietCiDispatchImpact' @{WorkspaceRoot=$TestDrive;Suite=@('all')}
        $outcome.Threw|Should -BeTrue
        $outcome.Message|Should -BeLike '*"Add"*'
    }
}

Describe 'Test-QuietDevelopReceipt' {
    BeforeAll {
        $tree='a'*40
        $newReceipt={param([bool]$Performance,[bool]$Tooling,[bool]$Mutation)
            [pscustomobject]@{Tree=$tree;Ready=$true;RunId='17';RunAttempt='2';Windows='success';Linux='success'
                PerformanceRequired=$Performance;Performance=$(if($Performance){'success'}else{'skipped'})
                ToolingRequired=$Tooling;Tooling=$(if($Tooling){'success'}else{'skipped'});ToolingMutation=$(if($Tooling){'success'}else{'skipped'})
                MutationRequired=$Mutation;Mutation=$(if($Mutation){'success'}else{'skipped'});ReusedResults=@()}
        }
    }

    It 'rejects a receipt with <Case>' -ForEach @(
        @{Case='a reused result';Value=@([pscustomobject]@{Job='windows';Subject='Git'})}
        @{Case='no list of reused results';Value=$null}
        @{Case='reused results written as text';Value=''}
    ) {
        $receipt=& $newReceipt $true $true $true
        $receipt.ReusedResults=$Value
        Test-QuietDevelopReceipt -Receipt $receipt -Tree $tree -RunId '17' -RunAttempt '2'|Should -BeFalse
    }

    It 'rejects a null receipt without reading a member of it' {
        # Stop turns a member read of $null, which strict mode refuses, into a failure instead of a passing error record.
        & (Get-Module CiImpact) {param($tree) $ErrorActionPreference='Stop'; Test-QuietDevelopReceipt -Receipt $null -Tree $tree -RunId '17' -RunAttempt '2'} $tree|Should -BeFalse
    }

    It 'accepts every consistent receipt for the exact tree and attempt' -ForEach @(
        foreach($p in $false,$true){foreach($t in $false,$true){foreach($m in $false,$true){@{P=$p;T=$t;M=$m}}}}
    ) {
        Test-QuietDevelopReceipt -Receipt (& $newReceipt $P $T $M) -Tree $tree -RunId '17' -RunAttempt '2'|Should -BeTrue
    }

    It 'rejects a receipt whose <Field> differs only by case' -ForEach @(
        @{Field='Tree';Value=('A'*40)},@{Field='RunId';Value='R17'},@{Field='RunAttempt';Value='A2'},@{Field='Windows';Value='Success'},@{Field='Linux';Value='Success'}
        @{Field='Performance';Value='Success'},@{Field='Tooling';Value='Success'},@{Field='ToolingMutation';Value='Success'},@{Field='Mutation';Value='Success'}
    ) {
        $receipt=& $newReceipt $true $true $true
        $runId='r17';$attempt='a2';$receipt.RunId=$runId;$receipt.RunAttempt=$attempt
        Test-QuietDevelopReceipt -Receipt $receipt -Tree $tree -RunId $runId -RunAttempt $attempt|Should -BeTrue
        $receipt.$Field=$Value
        Test-QuietDevelopReceipt -Receipt $receipt -Tree $tree -RunId $runId -RunAttempt $attempt|Should -BeFalse
    }

    It 'rejects a receipt when any single field is altered' {
        $null=Invoke-QuietProperty -Name 'receipt-single-change' -Seed $seed -Count 200 -Generator {param($random)
            $flags=[bool[]]@(($random.Next(0,2) -eq 1),($random.Next(0,2) -eq 1),($random.Next(0,2) -eq 1))
            $field=Get-QuietRandomItem $random @('Tree','Ready','RunId','RunAttempt','Windows','Linux','PerformanceRequired','Performance','ToolingRequired','Tooling','ToolingMutation','MutationRequired','Mutation')
            [pscustomobject]@{Flags=$flags;Field=$field;Pick=$random.Next(0,1000)}
        } -Property {param($case)
            $receipt=& $newReceipt $case.Flags[0] $case.Flags[1] $case.Flags[2]
            $value=$receipt.($case.Field)
            $receipt.($case.Field)=switch($case.Field){
                'Tree'{'b'*40}
                {$_ -in 'Ready'}{Get-QuietRandomItem ([Random]::new($case.Pick)) @($false,'true',1,$null)}
                {$_ -in 'PerformanceRequired','ToolingRequired','MutationRequired'}{Get-QuietRandomItem ([Random]::new($case.Pick)) @((!$value),([string]$value),$null)}
                {$_ -in 'RunId','RunAttempt'}{Get-QuietRandomItem ([Random]::new($case.Pick)) @('18','0',' 17',$null)}
                default{Get-QuietRandomItem ([Random]::new($case.Pick)) @($(if($value -ceq 'success'){'skipped'}else{'success'}),'failure','Success',$null)}
            }
            $verdict=Test-QuietDevelopReceipt -Receipt $receipt -Tree $tree -RunId '17' -RunAttempt '2'
            $verdict -is [bool] -and !$verdict
        }
    }

    It 'rejects a malformed expected tree' -ForEach @(@{Tree='A'*40},@{Tree='a'*39},@{Tree=''},@{Tree=('a'*40)+"`n"}) {
        $receipt=& $newReceipt $false $false $false;$receipt.Tree=$Tree
        $verdict=Test-QuietDevelopReceipt -Receipt $receipt -Tree $Tree -RunId '17' -RunAttempt '2'
        $verdict|Should -BeOfType [bool]
        $verdict|Should -BeFalse
    }
}
