#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CiFixtures.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CompanionWorkflows
    $seed=Get-QuietTestSeed
    # Profiles only test for build/companions.yml; its content comes from the mocked reader.
    $root=[IO.Path]::Combine($TestDrive,'workspace')
    $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','companions.yml')) 'mocked'
    $use={param($Catalogue)$script:catalogue=$Catalogue}
}

Describe 'CompanionWorkflows' {
    BeforeEach {
        Mock -ModuleName CompanionWorkflows Read-QuietCiCompanions { $script:catalogue.Configuration }
        Mock -ModuleName CompanionWorkflows Get-QuietWorkspaceProjects { $script:catalogue.Modules }
    }

    Context 'Get-QuietCompanionProfiles' {
        It 'takes both parent directories from the catalogue declaration' {
            & $use (New-QuietCiCatalogue ([Random]::new(3)))
            $script:catalogue.Configuration.Companions['Core']|Add-Member -Force -NotePropertyMembers @{SourcePath='src/Alternate/src/Product';TestPath='src/Alternate/test/Product.Tests'}
            $definition=Get-QuietCompanionProfiles -WorkspaceRoot $root|Where-Object Suite -CEQ Core
            $definition.SourcePath|Should -BeExactly 'src/Alternate/src'
            $definition.TestPath|Should -BeExactly 'src/Alternate/test'
        }
        It 'derives one profile per solution group with its paths and performance policy' {
            $null=Invoke-QuietProperty -Name 'workflow-profiles' -Seed $seed -Count 40 -Generator {param($random)
                $catalogue=New-QuietCiCatalogue $random
                # Some companions ship tests only.
                $drop=[object[]](Get-QuietRandomSubset $random @($catalogue.Configuration.Companions.Keys|Where-Object {$_ -cne 'Core'}) 0.3)
                $catalogue.Modules=@($catalogue.Modules|Where-Object {!($_.SolutionGroup -cin $drop -and !$_.IsTest)})
                [pscustomobject]@{Catalogue=$catalogue;Dropped=[string[]]$drop}
            } -Property {param($case)
                & $use $case.Catalogue
                $profiles=@(Get-QuietCompanionProfiles -WorkspaceRoot $root)
                $groups=@($case.Catalogue.Modules.SolutionGroup|Sort-Object -Unique)
                if((@($profiles.Suite) -join ',') -cne ($groups -join ',')){throw "groups $(@($profiles.Suite) -join ',')"}
                foreach($companionProfile in $profiles){
                    if((@($companionProfile.PSObject.Properties.Name) -join ',') -cne 'Suite,Root,SolutionPath,SourcePath,TestPath,Sources,Tests,CollectPerformance'){throw "shape $($companionProfile.Suite)"}
                    if($companionProfile.SolutionPath -cne "src/$($companionProfile.Suite)/$($companionProfile.Suite).slnx" -or $companionProfile.TestPath -cne "src/$($companionProfile.Suite)/test" -or $companionProfile.Root -cne "src/$($companionProfile.Suite)"){throw "paths $($companionProfile.Suite)"}
                    $members=@($case.Catalogue.Modules|Where-Object SolutionGroup -CEQ $companionProfile.Suite)
                    $sources=@($members|Where-Object {!$_.IsTest}|ForEach-Object {$_.Path});$tests=@($members|Where-Object IsTest|ForEach-Object {$_.Path})
                    if((@($companionProfile.Sources) -join ',') -cne (@($sources) -join ',') -or (@($companionProfile.Tests) -join ',') -cne (@($tests) -join ',')){throw "members $($companionProfile.Suite)"}
                    if($companionProfile.SourcePath -cne $(if(@($sources).Count){"src/$($companionProfile.Suite)/src"}else{''})){throw "source $($companionProfile.Suite)"}
                    if($companionProfile.CollectPerformance -ne ($companionProfile.Suite -ceq 'Core')){throw "performance $($companionProfile.Suite)"}
                }
                $true
            }
        }

        It 'collects performance only for the group named exactly by a suite with core evidence' {
            & $use (New-QuietCiCatalogue ([Random]::new(3)))
            $script:catalogue.Configuration.Suites.Add('Shadow',[pscustomobject]@{Name='Shadow';Group='CORE';Requires=@('Core');CoreEvidence=$true;Qualification=@();TestsModule='T.Shadow';TestsManifest=$null;Command='Invoke-QuietXTests'})
            foreach($suite in @($script:catalogue.Configuration.Suites.Values|Where-Object Group -CEQ 'Core')){$suite.CoreEvidence=$false}
            (Get-QuietCompanionProfiles -WorkspaceRoot $root|Where-Object Suite -CEQ Core).CollectPerformance|Should -BeFalse
        }

        It 'rejects a solution group that is not a declared companion' {
            & $use (New-QuietCiCatalogue ([Random]::new(3)))
            $script:catalogue.Modules+=New-QuietCiProject Stray -Test
            {Get-QuietCompanionProfiles -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'CompanionCiProfileMissing: Stray'
        }

        It 'requires the catalogue once grouped projects exist and ignores legacy fixtures without one' {
            $bare=[IO.Path]::Combine($TestDrive,'bare');[void][IO.Directory]::CreateDirectory($bare)
            & $use (New-QuietCiCatalogue ([Random]::new(4)))
            {Get-QuietCompanionProfiles -WorkspaceRoot $bare}|Should -Throw -ExpectedMessage 'CompanionCiCatalogueRequired'
            $script:catalogue.Modules=@([pscustomobject]@{Name='Quietly.Legacy';Path='Quietly.Legacy';SolutionGroup='Legacy';IsTest=$false})
            @(Get-QuietCompanionProfiles -WorkspaceRoot $bare).Count|Should -Be 0
            Should -Invoke -ModuleName CompanionWorkflows Read-QuietCiCompanions -Times 0 -Exactly
        }
    }

    Context 'Sync-QuietCompanionWorkflows' {
        BeforeEach {
            & $use (New-QuietCiCatalogue ([Random]::new(5)))
            # The image rule has its own tests in CiCompanions.Tests.ps1; here it only gates the writes.
            Mock -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages {}
        }

        It 'checks the companion image rule on the read configuration' {
            Mock -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages { throw 'CiCompanionImageMustBeOverlay: Fixture' }
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $root -Apply -Confirm:$false}|Should -Throw -ExpectedMessage 'CiCompanionImageMustBeOverlay: Fixture'
            Should -Invoke -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages -Times 1 -Exactly -ParameterFilter {$WorkspaceRoot -ceq $root -and [object]::ReferenceEquals($Configuration,$script:catalogue.Configuration)}
        }

        It 'requires declared <Property> to exist before checking the images' -ForEach @(
            @{Property='SourcePath';Relative='src/Core/src/Quietly'},
            @{Property='TestPath';Relative='src/Core/test/Quietly.Tests'}
        ) {
            $script:catalogue.Configuration.Companions['Core']|Add-Member -NotePropertyName $Property -NotePropertyValue $Relative -Force
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $root -Apply -Confirm:$false}|
                Should -Throw -ExpectedMessage ('CiCompanionPathMissing: '+$Relative)
            Should -Invoke -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages -Times 0 -Exactly
            $null=New-Item -Path ([IO.Path]::Combine($root,$Relative)) -ItemType Directory
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $root -Apply -Confirm:$false}|Should -Not -Throw
        }

        It 'skips the image rule without a catalogue, then still requires one for grouped projects' {
            $bare=[IO.Path]::Combine($TestDrive,'sync-bare');[void][IO.Directory]::CreateDirectory($bare)
            $script:catalogue.Modules=@([pscustomobject]@{Name='Quietly.Legacy';Path='Quietly.Legacy';SolutionGroup='Legacy';IsTest=$false})
            @(Sync-QuietCompanionWorkflows -WorkspaceRoot $bare).Count|Should -Be 0
            & $use (New-QuietCiCatalogue ([Random]::new(5)))
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $bare}|Should -Throw -ExpectedMessage 'CompanionCiCatalogueRequired'
            Should -Invoke -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages -Times 0 -Exactly
            Should -Invoke -ModuleName CompanionWorkflows Read-QuietCiCompanions -Times 0 -Exactly
        }

        It 'rejects a solution group without a CI profile after the catalogue checks' {
            $script:catalogue.Modules+=New-QuietCiProject Stray -Test
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'CompanionCiProfileMissing: Stray'
            Should -Invoke -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages -Times 1 -Exactly
        }
    }

    Context 'Assert-QuietCompanionProfile' {
        BeforeEach { & $use (New-QuietCiCatalogue ([Random]::new(6))) }

        It 'accepts All without paths and rejects All with <Name>' -ForEach @(
            @{Name='a solution';Arguments=@{SolutionPath='x.slnx'}},@{Name='a source path';Arguments=@{SourcePath='src'}},@{Name='a test path';Arguments=@{TestPath='test'}}
        ) {
            {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite All}|Should -Not -Throw
            {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite All @Arguments}|Should -Throw -ExpectedMessage 'AllDoesNotHaveCompanionPaths'
        }

        It 'accepts the discovered paths, omitted paths, and rejects any other value' {
            foreach($companionProfile in Get-QuietCompanionProfiles -WorkspaceRoot $root){
                {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite $companionProfile.Suite}|Should -Not -Throw
                {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite $companionProfile.Suite -SolutionPath $companionProfile.SolutionPath -SourcePath $companionProfile.SourcePath -TestPath $companionProfile.TestPath}|Should -Not -Throw
                foreach($name in 'SolutionPath','SourcePath','TestPath'){
                    $arguments=@{$name=($companionProfile.$name+'x').ToUpperInvariant()}
                    {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite $companionProfile.Suite @arguments}|Should -Throw -ExpectedMessage ('CompanionProfilePathMismatch: '+$name)
                }
            }
        }

        It 'rejects a path of the discovered profile written with another case' {
            $companionProfile=@(Get-QuietCompanionProfiles -WorkspaceRoot $root|Where-Object Suite -CEQ Core)[0]
            {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite Core -SolutionPath $companionProfile.SolutionPath.ToUpperInvariant()}|Should -Throw -ExpectedMessage 'CompanionProfilePathMismatch: SolutionPath'
        }

        It 'rejects an unknown or differently cased suite' -ForEach @(@{Suite='Nope'},@{Suite='core'},@{Suite='all'}) {
            {Assert-QuietCompanionProfile -WorkspaceRoot $root -Suite $Suite}|Should -Throw -ExpectedMessage ('CompanionProfileUnknown: '+$Suite)
        }
    }

    Context 'Get-QuietCompanionsCiComponentChecks' {
        BeforeAll {
            # One line per call: its arguments as Name=value, in the order they are emitted.
            $render={param($Calls)(@($Calls|ForEach-Object {$call=$_;(@($call.Keys|ForEach-Object {$_+'='+$call[$_]}) -join ';')}) -join "`n")}
            $core=[ordered]@{suite='Core';solution_path='src/Core/Core.slnx';source_path='src/Core/src';test_path='src/Core/test';run_preview=$false}
        }

        It 'lists nothing for a plan that starts no reusable call' {
            @(Get-QuietCompanionsCiComponentChecks).Count|Should -Be 0
            @(Get-QuietCompanionsCiComponentChecks -Products @() -SmokeSuites @() -CompanionChecks @()).Count|Should -Be 0
        }

        It 'lists each product row in full mode with the paths its matrix row passes, an empty one included' {
            $rows=@($core,[pscustomobject]@{suite='Docs';solution_path='src/Docs/Docs.slnx';source_path='';test_path='src/Docs/test'})
            & $render (Get-QuietCompanionsCiComponentChecks -Products $rows)|Should -BeExactly (@(
                'Suite=Core;QualificationMode=full;SolutionPath=src/Core/Core.slnx;SourcePath=src/Core/src;TestPath=src/Core/test'
                'Suite=Docs;QualificationMode=full;SolutionPath=src/Docs/Docs.slnx;SourcePath=;TestPath=src/Docs/test'
            ) -join "`n")
        }

        It 'lists one grouped smoke carrying <Suites> as a JSON array' -ForEach @(
            @{Suites=@('Git','Vagrant');Json='["Git","Vagrant"]'},@{Suites=@('Git');Json='["Git"]'}
        ) {
            & $render (Get-QuietCompanionsCiComponentChecks -SmokeSuites $Suites)|Should -BeExactly ('Suite=SmokeBatch;QualificationMode=smoke;SuitesJson='+$Json)
        }

        It 'lists the products, the smoke, then each campaign with its companion' {
            $checks=@([ordered]@{suite='Git';campaign='mutation'},[pscustomobject]@{suite='Core';campaign='performance'})
            $calls=@(Get-QuietCompanionsCiComponentChecks -Products @($core) -SmokeSuites Git -CompanionChecks $checks)
            & $render $calls|Should -BeExactly (@(
                'Suite=Core;QualificationMode=full;SolutionPath=src/Core/Core.slnx;SourcePath=src/Core/src;TestPath=src/Core/test'
                'Suite=SmokeBatch;QualificationMode=smoke;SuitesJson=["Git"]'
                'Suite=Git;Campaign=mutation'
                'Suite=Core;Campaign=performance'
            ) -join "`n")
            # Each call is splatted on Invoke-ComponentCheck.ps1: every value is a string.
            foreach($call in $calls){foreach($value in $call.Values){$value|Should -BeOfType ([string])}}
        }
    }

    It 'checks, previews and refreshes the current YAML catalogue checklist using its exact path' {
        $currentRoot=[IO.Path]::Combine($TestDrive,'current-checklist')
        $cataloguePath=New-QuietTestFile ([IO.Path]::Combine($currentRoot,'build','companions.yaml')) 'fixture'
        $companions=[ordered]@{Core=@{Name='Core';Mutation=$true;SourcePath=$null;TestPath=$null};Box2=@{Name='Box2';Mutation=$true;SourcePath=$null;TestPath=$null}}
        & $use @{Modules=@();Configuration=@{Path=$cataloguePath;Companions=$companions}}
        Mock -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages {}
        $path=[IO.Path]::Combine($currentRoot,'.github','pull_request_template.md')
        $null=Import-QuietTestLibrary -Name PullRequestChecklist
        $template="<!-- quietcli-ci:begin -->`n- [ ] Scripts <!-- ci:script-mutation -->`n- [ ] Serial <!-- ci:mutation-serial -->`n- [ ] R2R <!-- ci:readytorun -->`n- [ ] Preview <!-- ci:preview -->`n<!-- quietcli-ci:end -->`n"
        $expected=Expand-QuietPullRequestTemplate -Template $template -Configuration @{Companions=$companions}
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::WriteAllText($path,($expected.Replace("`n","`r`n")),[Text.UTF8Encoding]::new($false))
        {Sync-QuietCompanionWorkflows -WorkspaceRoot $currentRoot}|Should -Not -Throw
        $stale=$expected.Replace('Box2','Old').Replace('box2','old')
        [IO.File]::WriteAllText($path,$stale,[Text.Encoding]::UTF8)
        {Sync-QuietCompanionWorkflows -WorkspaceRoot $currentRoot}|Should -Throw '*CompanionPullRequestTemplateDrift*'
        Sync-QuietCompanionWorkflows -WorkspaceRoot $currentRoot -Apply -WhatIf
        [IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)|Should -BeExactly $stale
        Sync-QuietCompanionWorkflows -WorkspaceRoot $currentRoot -Apply -Confirm:$false
        [IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)|Should -BeExactly $expected
        [IO.File]::ReadAllBytes($path)[0]|Should -Be ([byte][char]'<')
    }

    Context 'pull request checklist details' {
        BeforeAll {
            $null=Import-QuietTestLibrary -Name PullRequestChecklist
            $script:checklistCompanions=[ordered]@{Core=@{Name='Core';Mutation=$true;SourcePath=$null;TestPath=$null};Box2=@{Name='Box2';Mutation=$true;SourcePath=$null;TestPath=$null}}
            # Returns {Root, Path, Expected} with the expected checklist written, for a catalogue file named <FileName>.
            $script:newChecklist={param([string]$FileName='companions.yaml')
                $checkoutRoot=[IO.Path]::Combine($TestDrive,'checklist-'+[guid]::NewGuid().ToString('N'))
                $null=New-QuietTestFile ([IO.Path]::Combine($checkoutRoot,'build','companions.yaml')) 'fixture'
                $template="<!-- quietcli-ci:begin -->`n- [ ] Scripts <!-- ci:script-mutation -->`n- [ ] Serial <!-- ci:mutation-serial -->`n- [ ] R2R <!-- ci:readytorun -->`n- [ ] Preview <!-- ci:preview -->`n<!-- quietcli-ci:end -->`n"
                $expected=Expand-QuietPullRequestTemplate -Template $template -Configuration @{Companions=$script:checklistCompanions}
                $path=New-QuietTestFile ([IO.Path]::Combine($checkoutRoot,'.github','pull_request_template.md')) $expected
                & $use @{Modules=@();Configuration=@{Path=[IO.Path]::Combine($checkoutRoot,'build',$FileName);Companions=$script:checklistCompanions}}
                [pscustomobject]@{Root=$checkoutRoot;Path=$path;Expected=$expected}
            }
        }
        BeforeEach { Mock -ModuleName CompanionWorkflows Assert-QuietCiCompanionImages {} }

        It 'reports a checklist that differs from the catalogue only by case as drift' {
            $checklist=& $script:newChecklist
            $checklist.Expected|Should -BeLike '*Box2*'
            [IO.File]::WriteAllText($checklist.Path,$checklist.Expected.Replace('Box2','BOX2'),[Text.UTF8Encoding]::new($false))
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $checklist.Root}|Should -Throw -ExpectedMessage 'CompanionPullRequestTemplateDrift'
        }

        It 'leaves the checklist alone for a catalogue whose file name is not exactly companions.yaml' {
            $checklist=& $script:newChecklist 'Companions.YAML'
            [IO.File]::WriteAllText($checklist.Path,'stale',[Text.UTF8Encoding]::new($false))
            {Sync-QuietCompanionWorkflows -WorkspaceRoot $checklist.Root -Apply -Confirm:$false}|Should -Not -Throw
            [IO.File]::ReadAllText($checklist.Path)|Should -BeExactly 'stale'
        }

        It 'names the checkbox synchronization and the template in its WhatIf message' {
            $checklist=& $script:newChecklist
            $stale=$checklist.Expected.Replace('Box2','Old').Replace('box2','old')
            [IO.File]::WriteAllText($checklist.Path,$stale,[Text.UTF8Encoding]::new($false))
            $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
            $null=Start-Transcript -LiteralPath $transcript
            try{Sync-QuietCompanionWorkflows -WorkspaceRoot $checklist.Root -Apply -WhatIf}finally{$null=Stop-Transcript}
            ([IO.File]::ReadAllText($transcript) -replace '\s+',' ')|Should -BeLike ('*What if: Performing the operation "Synchronize the companion checkboxes" on target "'+$checklist.Path+'"*')
            [IO.File]::ReadAllText($checklist.Path)|Should -BeExactly $stale
        }
    }
}
