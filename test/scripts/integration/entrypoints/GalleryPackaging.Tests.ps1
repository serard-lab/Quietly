#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# Gallery packaging against the built checkout: a Core preview is prepared offline without touching the source
# manifests, each package installs and runs outside the checkout, and publication sends only validated archives, in
# dependency order, to PSGallery. Every remote command is a double: no credential or network request is used.
# Gallery.Tests.ps1 and GalleryRelease.Tests.ps1 cover the library rules; this file covers the entry points.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'Common'
    $null=Import-QuietTestLibrary -Name 'Gallery'
    $null=Import-QuietTestLibrary -Name 'GalleryRelease'
    $script:root=Get-QuietTestWorkspaceRoot
    $script:scripts=Get-QuietTestScriptsRoot
    $script:probe=[IO.Path]::Combine($script:root,'src','Core','test','Quietly.Tests','audit','Probe-GalleryInstall.ps1')
    $script:sourceManifests=@(foreach($name in @('Core','Git')){$module=if($name -ceq 'Core'){'Quietly'}else{"Quietly.$name"};[IO.Path]::Combine($script:root,'src',$name,'src',$module,"$module.psd1")})
    $script:sourceHashes=@($script:sourceManifests|ForEach-Object {(Get-FileHash -LiteralPath $_).Hash})
    $core=Import-PowerShellDataFile -LiteralPath $script:sourceManifests[0]
    $script:baseVersion=[string]$core.ModuleVersion
    $script:sourceVersion=$script:baseVersion
    if($core.PrivateData.PSData.ContainsKey('Prerelease') -and $core.PrivateData.PSData.Prerelease){$script:sourceVersion+='-'+$core.PrivateData.PSData.Prerelease}
    # Prepared once; every test that changes a package set works on its own copy.
    $script:previewTemplate=[IO.Path]::Combine($TestDrive,'preview-template')
    $script:prepared=& ([IO.Path]::Combine($script:scripts,'New-QuietPreviewPackage.ps1')) -WorkspaceRoot $script:root -OutputDirectory $script:previewTemplate -BuildNumber 42 -Attempt 3 -Confirm:$false
    $script:gitTemplate=[IO.Path]::Combine($TestDrive,'git-template')
    $script:gitPrepared=& ([IO.Path]::Combine($script:scripts,'New-QuietGalleryPackage.ps1')) -WorkspaceRoot $script:root -Module Git -OutputDirectory $script:gitTemplate -Confirm:$false
    $script:targets=@(Select-QuietGalleryReleaseTargets $script:root -Module Core,Git)
    $script:tags=@($script:targets|ForEach-Object {$_.Module+'/v'+$_.Version})
    $script:release=@{WorkspaceRoot=$script:root;ReleaseTagsJson=($script:tags|ConvertTo-Json -Compress -AsArray);TriggerTag=$script:tags[0];Revision=('a'*40)}
    $script:batchTemplate=[IO.Path]::Combine($TestDrive,'batch-template')
    $null=& ([IO.Path]::Combine($script:scripts,'Invoke-QuietGalleryRelease.ps1')) @script:release -PackageDirectory $script:batchTemplate -Operation Prepare -Confirm:$false
    $script:newCopy={
        param([string]$Template)
        $directory=[IO.Path]::Combine($TestDrive,'copy-'+[guid]::NewGuid().ToString('N'))
        $null=Copy-QuietTestDirectory -Source $Template -Destination $directory
        $directory
    }
    $script:install={
        param([string]$PackageDirectory,[string]$CompanionPackageDirectory)
        $arguments=@('-PackageDirectory',$PackageDirectory,'-InstallationDirectory',[IO.Path]::Combine($TestDrive,'installed-'+[guid]::NewGuid().ToString('N')))
        if($CompanionPackageDirectory){$arguments+=@('-CompanionPackageDirectory',$CompanionPackageDirectory)}
        $run=Invoke-QuietTestScript -ScriptPath $script:probe -ArgumentList $arguments -TimeoutSeconds 300
        $line=@($run.Output -split "`r?`n"|Where-Object {$_.StartsWith('{')})|Select-Object -Last 1
        [pscustomobject]@{Run=$run;Report=$(if($line){$line|ConvertFrom-Json})}
    }
    # The publication double appends each archive name to the file this variable names, in call order.
    $script:readPublications={@(if([IO.File]::Exists($env:QUIETLY_TEST_PUBLICATIONS)){[IO.File]::ReadAllLines($env:QUIETLY_TEST_PUBLICATIONS)})}
}

AfterAll {
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'New-QuietPreviewPackage.ps1' {
    It 'refuses <Case> before creating any package' -ForEach @(
        @{Case='a zero build counter';Output=@('invalid-counter');Options=@{BuildNumber='0'}}
        @{Case='an output inside a source module';Output=$null;Options=@{BuildNumber='1'}}
        @{Case='a revision that is not HEAD';Output=@('invalid-revision');Options=@{BuildNumber='1';QualifiedRevision=('0'*40)}}
    ) {
        $output=if($Output){[IO.Path]::Combine($TestDrive,$Output[0]+'-'+[guid]::NewGuid().ToString('N'))}else{[IO.Path]::Combine($script:root,'src','Core','src','Quietly','unexpected-preview-'+[guid]::NewGuid().ToString('N'))}
        {& ([IO.Path]::Combine($script:scripts,'New-QuietPreviewPackage.ps1')) -WorkspaceRoot $script:root -OutputDirectory $output @Options -Confirm:$false}|Should -Throw
        Test-Path -LiteralPath $output|Should -BeFalse
    }

    It 'prepares an unpublished Core preview and leaves both source manifests unchanged' {
        $script:prepared.Version|Should -BeExactly ($script:baseVersion+'-preview00000042a0003')
        $script:prepared.Published|Should -BeFalse
        @($script:sourceManifests|ForEach-Object {(Get-FileHash -LiteralPath $_).Hash})|Should -Be $script:sourceHashes
        $plan=Test-QuietGalleryPackageSet $script:previewTemplate -Version $script:prepared.Version
        $plan.SourceVersion|Should -BeExactly $script:sourceVersion
        @($plan.Packages.Module)|Should -Be @('Quietly')
        $preview=Get-Content -LiteralPath ([IO.Path]::Combine($script:previewTemplate,'preview.json')) -Raw -Encoding utf8|ConvertFrom-Json
        $preview.Published|Should -BeFalse
        $preview.SourceRevision|Should -MatchExactly '^[a-f0-9]{40}\z'
    }

    It 'embeds the preview version in every packaged manifest' {
        $plan=Test-QuietGalleryPackageSet $script:previewTemplate -Version $script:prepared.Version
        foreach($package in $plan.Packages){
            $zip=[IO.Compression.ZipFile]::OpenRead([IO.Path]::Combine($script:previewTemplate,$package.File))
            try{Get-QuietGalleryModuleVersion (Read-QuietGalleryManifest $zip.GetEntry($package.Module+'.psd1'))|Should -BeExactly $script:prepared.Version}finally{$zip.Dispose()}
        }
    }

    It 'installs the preview outside the checkout and runs its engine without Git' {
        $installed=& $script:install $script:previewTemplate
        $installed.Run.ExitCode|Should -Be 0 -Because ($installed.Run.Output+$installed.Run.Error)
        $installed.Report.Installed|Should -BeTrue
        $installed.Report.ModuleName|Should -BeExactly 'Quietly'
        $installed.Report.PackageVersion|Should -BeExactly $script:prepared.Version
        $installed.Report.GeneratedScript|Should -BeTrue
        $installed.Report.ScaffoldDependency|Should -BeExactly 'Quietly'
        $installed.Report.GitModuleLoaded|Should -BeFalse
        $installed.Report.NativeExecution|Should -BeExactly 'Success'
    }
}

Describe 'New-QuietGalleryPackage.ps1 -Module Git' {
    It 'packages Git alone, and installs it beside its Core dependency with working handlers' {
        @($script:gitPrepared.Packages).Count|Should -Be 1
        $script:gitPrepared.Packages[0].Module|Should -BeExactly 'Quietly.Git'
        $installed=& $script:install $script:previewTemplate $script:gitTemplate
        $installed.Run.ExitCode|Should -Be 0 -Because ($installed.Run.Output+$installed.Run.Error)
        $installed.Report.GitModuleLoaded|Should -BeTrue
        $installed.Report.GitNativeExecution|Should -BeExactly 'Success'
    }

    It 'searches the stage and the Core source folder for dependencies, never the whole checkout' {
        # The double stops the packaging and hands the search path over as its message.
        Mock Compress-PSResource {throw $env:PSModulePath}
        $before=$env:PSModulePath
        $directory=[IO.Path]::Combine($TestDrive,'search-path-'+[guid]::NewGuid().ToString('N'))
        $stopped={& ([IO.Path]::Combine($script:scripts,'New-QuietGalleryPackage.ps1')) -WorkspaceRoot $script:root -Module Git -OutputDirectory $directory -Confirm:$false}|Should -Throw -PassThru
        $stopped.Exception.Message|Should -BeExactly (@([IO.Path]::Combine($directory,'public-modules');[IO.Path]::Combine($script:root,'src','Core','src');$before) -join [IO.Path]::PathSeparator)
        $env:PSModulePath|Should -BeExactly $before
    }
}

Describe 'New-QuietGalleryPackage.ps1 -Module Core' {
    BeforeAll {
        $script:releaseVersion=& ([IO.Path]::Combine($script:scripts,'Get-ModulePackageName.ps1')) -Path ([IO.Path]::Combine($script:root,'src','Core','src','Quietly','Quietly.psm1')) -AsObject -RequireManifest|ForEach-Object {$_.Version}
        $script:releaseTemplate=[IO.Path]::Combine($TestDrive,'release-template')
        $script:released=& ([IO.Path]::Combine($script:scripts,'New-QuietGalleryPackage.ps1')) -WorkspaceRoot $script:root -OutputDirectory $script:releaseTemplate -Version $script:releaseVersion -Confirm:$false
    }

    It 'packages Core alone at its source version and refuses any other version' {
        $script:released.Version|Should -BeExactly $script:releaseVersion
        $plan=Test-QuietGalleryPackageSet $script:releaseTemplate -Version $script:releaseVersion
        @($plan.Packages.Module)|Should -Be @('Quietly')
        foreach($wrong in @('0.0.0-invalid','999.999.999-invalid','0.0.0')|Where-Object {$_ -cne $script:releaseVersion}){
            {Test-QuietGalleryPackageSet $script:releaseTemplate -Version $wrong}|Should -Throw -ExpectedMessage 'GalleryReleaseVersionMismatch'
        }
    }

    It 'validates and previews publication without a receipt' {
        (& ([IO.Path]::Combine($script:scripts,'Publish-QuietGallery.ps1')) -PackageDirectory $script:releaseTemplate -Version $script:releaseVersion -ValidateOnly).State|Should -BeExactly 'Validated'
        & ([IO.Path]::Combine($script:scripts,'Publish-QuietGallery.ps1')) -PackageDirectory $script:releaseTemplate -Version $script:releaseVersion -WhatIf|Should -BeNullOrEmpty
        Test-Path -LiteralPath ([IO.Path]::Combine($script:releaseTemplate,'publication.json'))|Should -BeFalse
    }

    It 'installs outside the checkout and runs its engine without Git' {
        $installed=& $script:install $script:releaseTemplate
        $installed.Run.ExitCode|Should -Be 0 -Because ($installed.Run.Output+$installed.Run.Error)
        $installed.Report.Installed|Should -BeTrue
        $installed.Report.CoreLoadedFromPackage|Should -BeTrue
        $installed.Report.GitModuleLoaded|Should -BeFalse
        $installed.Report.NativeExecution|Should -BeExactly 'Success'
        $installed.Report.PackageVersion|Should -BeExactly $script:releaseVersion
    }
}

Describe 'Publish-QuietGallery.ps1' {
    BeforeEach {
        $env:QUIETLY_TEST_PUBLICATIONS=[IO.Path]::Combine($TestDrive,'publications-'+[guid]::NewGuid().ToString('N')+'.txt')
        Mock Get-PSResourceRepository {[pscustomobject]@{Uri=[uri]'https://www.powershellgallery.com/api/v2'}}
        Mock Get-QuietGalleryRemoteIdentity {$false}
        Mock Publish-PSResource {
            if($Repository -cne 'PSGallery' -or $SkipDependenciesCheck){throw 'PublicationBoundaryChanged'}
            [IO.File]::AppendAllText($env:QUIETLY_TEST_PUBLICATIONS,[IO.Path]::GetFileName($NupkgPath)+"`n")
        }
    }
    AfterEach {$env:QUIETLY_TEST_PUBLICATIONS=$null}

    It 'publishes the validated Core package once, to PSGallery' {
        $directory=& $script:newCopy $script:previewTemplate
        $saved=$env:PSGALLERY_API_KEY
        try{
            $env:PSGALLERY_API_KEY='non-secret-fixture'
            $publication=& ([IO.Path]::Combine($script:scripts,'Publish-QuietGallery.ps1')) -PackageDirectory $directory -Version $script:prepared.Version -Confirm:$false
        }finally{$env:PSGALLERY_API_KEY=$saved}
        $publication.State|Should -BeExactly 'Published'
        $publications=@(& $script:readPublications)
        $publications|Should -HaveCount 1
        $publications[0]|Should -BeLike 'Quietly.*.nupkg'
    }

    It 'refuses <Variant> during validation, before any credential or request' -ForEach @(
        @{Variant='an extra archive'}
        @{Variant='a Git identity'}
        @{Variant='a source identity'}
        @{Variant='an extra plan entry'}
    ) {
        $directory=& $script:newCopy $script:previewTemplate
        $path=[IO.Path]::Combine($directory,'package-set.json')
        $plan=Get-Content -LiteralPath $path -Raw -Encoding utf8|ConvertFrom-Json
        switch($Variant){
            'an extra archive'{$null=New-QuietTestFile ([IO.Path]::Combine($directory,'Quietly.Git.fixture.nupkg')) 'x'}
            'a Git identity'{$plan.Packages[0].Module='Quietly.Git'}
            'a source identity'{$plan.Packages[0].Module='QuietCli'}
            'an extra plan entry'{$plan.Packages+=@{Module='Quietly.Git';File='forbidden.nupkg'}}
        }
        Write-WorkspaceJson $path $plan
        $message=$null
        try{$null=& ([IO.Path]::Combine($script:scripts,'Publish-QuietGallery.ps1')) -PackageDirectory $directory -Version $plan.Version -ValidateOnly}catch{$message=$_.Exception.Message}
        $message|Should -BeIn @('GalleryPackageSetInvalid','GalleryPackageIdentityInvalid')
        Should -Invoke Get-PSResourceRepository -Times 0 -Exactly
        Should -Invoke Publish-PSResource -Times 0 -Exactly
    }
}

Describe 'Invoke-QuietGalleryRelease.ps1' {
    BeforeEach {
        $env:QUIETLY_TEST_PUBLICATIONS=[IO.Path]::Combine($TestDrive,'publications-'+[guid]::NewGuid().ToString('N')+'.txt')
        Mock Get-PSResourceRepository {[pscustomobject]@{Uri=[uri]'https://www.powershellgallery.com/api/v2'}}
        Mock Get-QuietGalleryRemoteIdentity {$false}
        Mock Publish-PSResource {
            if($Repository -cne 'PSGallery' -or $SkipDependenciesCheck){throw 'PublicationBoundaryChanged'}
            [IO.File]::AppendAllText($env:QUIETLY_TEST_PUBLICATIONS,[IO.Path]::GetFileName($NupkgPath)+"`n")
        }
    }
    AfterEach {$env:QUIETLY_TEST_PUBLICATIONS=$null}

    It 'writes nothing under WhatIf' {
        $directory=[IO.Path]::Combine($TestDrive,'batch-whatif-'+[guid]::NewGuid().ToString('N'))
        $null=& ([IO.Path]::Combine($script:scripts,'Invoke-QuietGalleryRelease.ps1')) @script:release -PackageDirectory $directory -Operation Prepare -WhatIf
        Test-Path -LiteralPath $directory|Should -BeFalse
    }

    It 'validates the batch, then publishes it in dependency order' {
        $directory=& $script:newCopy $script:batchTemplate
        $validated=& ([IO.Path]::Combine($script:scripts,'Invoke-QuietGalleryRelease.ps1')) @script:release -PackageDirectory $directory -Operation Validate -Confirm:$false
        $validated.Published|Should -BeFalse
        $saved=$env:PSGALLERY_API_KEY
        try{
            $env:PSGALLERY_API_KEY='non-secret-fixture'
            $published=& ([IO.Path]::Combine($script:scripts,'Invoke-QuietGalleryRelease.ps1')) @script:release -PackageDirectory $directory -Operation Publish -Confirm:$false
        }finally{$env:PSGALLERY_API_KEY=$saved}
        $published.Published|Should -BeTrue
        @(& $script:readPublications|ForEach-Object {($_ -split '\.(?=\d)',2)[0]})|Should -Be @($script:targets.Module)
    }

    It 'refuses a damaged package of the batch before publishing any module' {
        $directory=& $script:newCopy $script:batchTemplate
        $archive=Get-ChildItem -LiteralPath ([IO.Path]::Combine($directory,$script:targets[-1].Module)) -Filter '*.nupkg'|Select-Object -First 1
        [IO.File]::WriteAllBytes($archive.FullName,[byte[]]@(1,2,3))
        $saved=$env:PSGALLERY_API_KEY
        try{
            $env:PSGALLERY_API_KEY='non-secret-fixture'
            {& ([IO.Path]::Combine($script:scripts,'Invoke-QuietGalleryRelease.ps1')) @script:release -PackageDirectory $directory -Operation Publish -Confirm:$false}|Should -Throw
        }finally{$env:PSGALLERY_API_KEY=$saved}
        Should -Invoke Publish-PSResource -Times 0 -Exactly
    }
}
