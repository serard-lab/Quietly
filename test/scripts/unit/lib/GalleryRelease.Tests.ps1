#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:release=Import-QuietTestLibrary -Name 'GalleryRelease'
    # The functions import these on first use; loading them first lets the doubles bind in the module scope.
    & $script:release {
        $lib=Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($lib,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($lib,'ModulePackage.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:revision='a'*40
}

Describe 'Gallery release targets' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $script:projects=[Collections.Generic.List[object]]::new()
        $script:addProject={
            param([string]$Suite,[string]$Name,[string]$Version,[string]$Publishable,[switch]$Test)
            $directory=[IO.Path]::Combine($root,$Name)
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psm1')) ''
            $policy=if($Publishable){"PrivateData = @{ Quietly = @{ Publishable = $Publishable } }"}else{''}
            $parts=$Version.Split('-',2)
            $prerelease=if($parts.Count -gt 1){"PrivateData = @{ PSData = @{ Prerelease = '$($parts[1])' }; Quietly = @{ Publishable = $Publishable } }"}else{$policy}
            $null=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.psd1')) "@{ RootModule = '$Name.psm1'; ModuleVersion = '$($parts[0])'; GUID = '$([guid]::NewGuid())'; $prerelease }"
            $script:projects.Add([pscustomobject]@{Name=$Name;Directory=$directory;IsTest=[bool]$Test;Suite=$Suite;Manifest=@{Name=$Name}})
        }
        & $script:addProject Core 'Quietly' '1.4.0' '$true'
        & $script:addProject Core 'Quietly.Tests' '1.0.0' '$true' -Test
        & $script:addProject Git 'Quietly.Git' '2.0.0-preview3' '$true'
        & $script:addProject Vagrant 'Quietly.Vagrant' '0.9.0' '$false'
        Mock Get-QuietWorkspaceProjects -ModuleName GalleryRelease {$script:projects}
    }

    Context 'Get-QuietGalleryReleaseTargets' {
        It 'lists publishable business modules in discovery order, never test companions' {
            $targets=@(Get-QuietGalleryReleaseTargets -WorkspaceRoot $root)
            $targets.Module|Should -Be @('Quietly','Quietly.Git')
            $targets[1].Component|Should -BeExactly 'Git'
            $targets[1].Version|Should -BeExactly '2.0.0-preview3'
            $targets[0].Publishable|Should -BeTrue
            $targets[0].Manifest.Name|Should -BeExactly 'Quietly'
        }

        It 'includes disabled modules only on request' {
            $targets=@(Get-QuietGalleryReleaseTargets -WorkspaceRoot $root -IncludeDisabled)
            $targets.Module|Should -Contain 'Quietly.Vagrant'
            ($targets|Where-Object Component -EQ 'Vagrant').Publishable|Should -BeFalse
            $targets.Module|Should -Not -Contain 'Quietly.Tests'
        }

        It 'treats an undeclared policy as not publishable and rejects a non-boolean one' {
            & $script:addProject Other 'Quietly.Other' '1.0.0' ''
            @(Get-QuietGalleryReleaseTargets -WorkspaceRoot $root).Module|Should -Not -Contain 'Quietly.Other'
            & $script:addProject Bad 'Quietly.Bad' '1.0.0' "'yes'"
            {Get-QuietGalleryReleaseTargets -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'GalleryPublicationPolicyMustBeBoolean'
        }
    }

    Context 'Select-QuietGalleryReleaseTargets' {
        It 'selects by component alias or package name in any case, once, in discovery order' {
            @(Select-QuietGalleryReleaseTargets -WorkspaceRoot $root -Module 'git','Quietly','GIT').Module|Should -Be @('Quietly','Quietly.Git')
            @(Select-QuietGalleryReleaseTargets -WorkspaceRoot $root).Module|Should -Be @('Quietly') -Because 'Core is the default selection'
            @(Select-QuietGalleryReleaseTargets -WorkspaceRoot $root -Module 'quietly.git').Module|Should -Be @('Quietly.Git')
        }

        It 'expands All to every publishable module' {
            @(Select-QuietGalleryReleaseTargets -WorkspaceRoot $root -Module 'All').Module|Should -Be @('Quietly','Quietly.Git')
            @(Select-QuietGalleryReleaseTargets -WorkspaceRoot $root -Module 'all').Module|Should -Be @('Quietly','Quietly.Git')
        }

        It 'rejects <Case>' -ForEach @(
            @{Case='an unknown module';Module=@('Docker');Error='GalleryReleaseModuleUnknown: Docker'}
            @{Case='a disabled module';Module=@('Vagrant');Error='GalleryReleaseModuleNotPublishable: Quietly.Vagrant'}
            @{Case='a test companion';Module=@('Quietly.Tests');Error='GalleryReleaseModuleUnknown: Quietly.Tests'}
            @{Case='an empty selection';Module=@();Error='GalleryModuleSelectionRequired'}
        ) {
            {Select-QuietGalleryReleaseTargets -WorkspaceRoot $root -Module $Module}|Should -Throw -ExpectedMessage $Error
        }
    }

    Context 'Resolve-QuietGalleryReleaseTag' {
        It 'resolves a tag whose version matches its manifest' {
            $plan=Resolve-QuietGalleryReleaseTag -WorkspaceRoot $root -Tag 'Quietly.Git/v2.0.0-preview3'
            $plan.Module|Should -BeExactly 'Quietly.Git'
            $plan.Component|Should -BeExactly 'Git'
            $plan.Version|Should -BeExactly '2.0.0-preview3'
            $plan.Project|Should -BeExactly 'Quietly.Git'
            $plan.Published|Should -BeExactly $false
        }

        It 'rejects the malformed tag <Tag>' -ForEach @(
            @{Tag='Quietly/1.4.0'},@{Tag='Quietly/v01.4.0'},@{Tag='Quietly/v1.4'}
            @{Tag='Quietly/v1.4.0-rc.1'},@{Tag='Quietly/v1.4.0+build'},@{Tag='v1.4.0'},@{Tag='Core/v1.4.0/extra'}
            @{Tag='Quietly/V1.4.0'},@{Tag='Quietly/v1.4.0-1rc'},@{Tag='Quietly/v99999999999.0.0'}
        ) {
            {Resolve-QuietGalleryReleaseTag -WorkspaceRoot $root -Tag $Tag}|Should -Throw -ExpectedMessage 'GalleryReleaseTagInvalid'
        }

        It 'rejects <Case>' -ForEach @(
            @{Case='a component alias instead of the package name';Tag='Core/v1.4.0';Error='GalleryReleaseModuleUnknown'}
            @{Case='a disabled module';Tag='Quietly.Vagrant/v0.9.0';Error='GalleryReleaseModuleNotPublishable: Quietly.Vagrant'}
            @{Case='another version than the manifest';Tag='Quietly/v1.4.1';Error='GalleryReleaseTagManifestMismatch'}
            @{Case='a prerelease label in another case';Tag='Quietly.Git/v2.0.0-PREVIEW3';Error='GalleryReleaseTagManifestMismatch'}
            @{Case='a missing prerelease label';Tag='Quietly.Git/v2.0.0';Error='GalleryReleaseTagManifestMismatch'}
        ) {
            {Resolve-QuietGalleryReleaseTag -WorkspaceRoot $root -Tag $Tag}|Should -Throw -ExpectedMessage $Error
        }
    }

    Context 'Resolve-QuietGalleryReleaseBatch' {
        BeforeEach {
            $script:core='Quietly/v1.4.0'
            $script:git='Quietly.Git/v2.0.0-preview3'
            $script:annotation={param([string]$Json) "Release batch`n`nQuietly-Release-Batch: $Json`n"}
        }

        It 'treats a tag without a batch record as a batch of one' {
            $batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:git -Revision $script:revision -Annotation 'manual tag'
            $batch.Tags|Should -Be @($script:git)
            $batch.IsLeader|Should -BeTrue
            $batch.Revision|Should -BeExactly $script:revision
        }

        It 'accepts a <Length>-character revision' -ForEach @(@{Length=40},@{Length=64}) {
            $revision='d'*$Length
            $json=@{SchemaVersion=1;Revision=$revision;Tags=@($script:core)}|ConvertTo-Json -Compress
            $batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $revision -Annotation (& $script:annotation $json)
            $batch.Revision|Should -BeExactly $revision
        }

        It 'refuses a <Length>-character revision' -ForEach @(@{Length=39},@{Length=52},@{Length=65}) {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision ('d'*$Length) -Annotation 'manual tag'}|Should -Throw -ExpectedMessage '*does not match*'
        }

        It 'orders the annotated batch by dependency and names its leader' {
            $json=@{SchemaVersion=1;Revision=$script:revision;Tags=@($script:git,$script:core)}|ConvertTo-Json -Compress
            $batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:git -Revision $script:revision -Annotation (& $script:annotation $json)
            $batch.Tags|Should -Be @($script:core,$script:git)
            $batch.LeaderTag|Should -BeExactly $script:core
            $batch.IsLeader|Should -BeFalse
            $batch.Releases[1].Component|Should -BeExactly 'Git'
        }

        It 'accepts the explicit batch members instead of an annotation' {
            $batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Tags $script:git,$script:core
            $batch.IsLeader|Should -BeTrue
        }

        It 'rejects the annotation <Case>' -ForEach @(
            @{Case='for another revision';Json={@{SchemaVersion=1;Revision='b'*40;Tags=@($script:core)}|ConvertTo-Json -Compress}}
            @{Case='for its revision in upper case';Json={@{SchemaVersion=1;Revision='A'*40;Tags=@($script:core)}|ConvertTo-Json -Compress}}
            @{Case='with a property name in another case';Json={@{SchemaVersion=1;revision=$script:revision;Tags=@($script:core)}|ConvertTo-Json -Compress}}
            @{Case='with another schema';Json={@{SchemaVersion=2;Revision=$script:revision;Tags=@($script:core)}|ConvertTo-Json -Compress}}
            @{Case='with a string schema';Json={'{"SchemaVersion":"1","Revision":"'+$script:revision+'","Tags":["'+$script:core+'"]}'}}
            @{Case='with an extra property';Json={@{SchemaVersion=1;Revision=$script:revision;Tags=@($script:core);Publish=$true}|ConvertTo-Json -Compress}}
            @{Case='with a duplicate property';Json={'{"SchemaVersion":1,"Revision":"'+$script:revision+'","Tags":["'+$script:core+'"],"tags":[]}'}}
            @{Case='with a tags string';Json={'{"SchemaVersion":1,"Revision":"'+$script:revision+'","Tags":"'+$script:core+'"}'}}
            @{Case='without the triggering tag';Json={@{SchemaVersion=1;Revision=$script:revision;Tags=@($script:git)}|ConvertTo-Json -Compress}}
        ) {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Annotation (& $script:annotation (& $Json))}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
        }

        It 'rejects two batch records, an oversized annotation and more than 32 tags' {
            $json=@{SchemaVersion=1;Revision=$script:revision;Tags=@($script:core)}|ConvertTo-Json -Compress
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Annotation ((& $script:annotation $json)+(& $script:annotation $json))}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Annotation ((& $script:annotation $json)+('x'*32768))}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Tags (@($script:core)*33)}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
        }

        It 'accepts an annotation of 32,768 characters and rejects a longer one' {
            $json=@{SchemaVersion=1;Revision=$script:revision;Tags=@($script:core)}|ConvertTo-Json -Compress
            $annotation=(& $script:annotation $json).PadRight(32768,'x')
            (Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Annotation $annotation).LeaderTag|Should -BeExactly $script:core
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Annotation ($annotation+'x')}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
        }

        It 'rejects a triggering tag that differs from the batch by case only' {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Tags $script:core.ToLowerInvariant()}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchInvalid'
        }

        It 'examines 32 tags, the most a batch holds' {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Tags (@($script:core)*32)}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchDuplicateModule'
        }

        It 'rejects two tags of one module' {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision $script:revision -Tags $script:core,$script:core}|Should -Throw -ExpectedMessage 'GalleryReleaseBatchDuplicateModule'
        }

        It 'rejects a revision that is not a full commit id' {
            {Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $root -Tag $script:core -Revision 'abc' -Annotation ''}|Should -Throw
        }
    }
}
