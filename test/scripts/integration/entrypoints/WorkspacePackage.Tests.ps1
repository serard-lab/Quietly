#requires -Version 7.7
#ScriptsImpact: RequiresBuild
# Workspace packaging end to end, on the built checkout: New-WorkspacePackage.ps1 records the source evidence of every
# catalogued project, and Verify-Distribution.ps1 imports only the extracted business modules, in a fresh pwsh, outside
# the checkout. Test-WorkspacePackage.Tests.ps1 covers the verification rules on synthetic packages.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'Common'
    $script:root=Get-QuietTestWorkspaceRoot
    $script:scripts=Get-QuietTestScriptsRoot
    $script:source=Get-QuietWorkspaceIdentity $script:root
    # A relative output resolves against the current location, as from a terminal.
    Push-Location -LiteralPath $TestDrive
    try{$script:packaged=@(& ([IO.Path]::Combine($script:scripts,'New-WorkspacePackage.ps1')) -WorkspaceRoot $script:root -OutputDirectory 'packages' -Confirm:$false)}finally{Pop-Location}
    $script:packages=[IO.Path]::Combine($TestDrive,'packages')
}

Describe 'New-WorkspacePackage.ps1' {
    It 'packages every catalogued project, unpublished, with the evidence of its source' {
        @($script:packaged.Module)|Should -Be @($script:source.Projects.Name)
        @($script:packaged|Where-Object Published)|Should -BeNullOrEmpty
        foreach($project in $script:source.Projects){
            $manifest=Get-Content -LiteralPath ([IO.Path]::Combine($script:packages,$project.Name+'.manifest.json')) -Raw -Encoding utf8|ConvertFrom-Json
            $manifest.Revision|Should -BeExactly $script:source.Repository.Revision
            $manifest.Tree|Should -BeExactly $script:source.Repository.Tree
            $manifest.Dirty|Should -Be $script:source.Repository.Dirty
            $manifest.SourceSHA256|Should -BeExactly $project.SourceSHA256 -Because $project.Name
        }
    }

    It 'writes no internal source lock into the checkout' {
        Test-Path -LiteralPath ([IO.Path]::Combine($script:root,'repositories.lock.json'))|Should -BeFalse
    }

    It 'refuses an existing output directory' {
        {& ([IO.Path]::Combine($script:scripts,'New-WorkspacePackage.ps1')) -WorkspaceRoot $script:root -OutputDirectory $script:packages -Confirm:$false}|Should -Throw -ExpectedMessage 'PackageOutputAlreadyExists'
    }
}

Describe 'Verify-Distribution.ps1' {
    It 'verifies the set and imports exactly the business modules, with their handlers, outside the checkout' {
        $extraction=[IO.Path]::Combine($TestDrive,'extracted-'+[guid]::NewGuid().ToString('N'))
        $run=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine($script:scripts,'Verify-Distribution.ps1')) -ArgumentList @('-PackageDirectory',$script:packages,'-ExtractionDirectory',$extraction,'-TestImport') -TimeoutSeconds 600
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $report=@($run.Output -split "`r?`n"|Where-Object {$_.StartsWith('{')})[-1]|ConvertFrom-Json
        $report.Verified|Should -BeTrue
        @($report.ImportedModules)|Should -Be @(Get-QuietWorkspaceProjects $script:root|Where-Object {!$_.IsTest}|ForEach-Object Name)
        $report.Handlers|Should -BeGreaterOrEqual 1
    }
}

Describe 'Packaged Core test companion' {
    BeforeAll {
        # A source lookalike at the hosted artifact depth: its helpers throw if a packaged module imports them.
        $script:shadow=[IO.Path]::Combine($TestDrive,'source-lookalike-é漢')
        foreach($name in @('Common','TestCaseMetadata','TestCaseScheduling')){
            $null=New-QuietTestFile ([IO.Path]::Combine($script:shadow,'scripts','lib',$name+'.psm1')) "throw 'PackagedRecallImportedSourceHelpers'`n"
        }
        $script:worker=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'package-recall.ps1')) @'
param([string]$PackageRoot)
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::InputEncoding=$utf8;[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
try{
    Import-Module ([IO.Path]::Combine($PackageRoot,'Quietly/Quietly.psd1'))
    Import-Module ([IO.Path]::Combine($PackageRoot,'Quietly.Tests/Quietly.Tests.psd1')) -DisableNameChecking
    $r=quiet -AsObject -Recall -Output {} -FilePath ([Environment]::ProcessPath) -ArgumentList @('-NoProfile','-Command',"'fixture'")
    if($r.Outcome -ne 'Success'){throw 'PackagedCaptureFailed'}
    $comparison=Compare-QuietRecallAnalysis $r -First @{Complete={1}} -Second @{Complete={1}}
    $reduction=Reduce-QuietRecall $r -FailurePredicate {param($c)$c.RetainedBytes -gt 0} -MaxAttempts 5
    if(!$comparison.Equal -or $reduction.Capture.RetainedBytes -lt 1){throw 'PackagedToolsFailed'}
    [pscustomobject]@{State='Success';Equal=$comparison.Equal;RuntimeMajor=[Environment]::Version.Major;OutputEncoding=[Console]::OutputEncoding.WebName}|ConvertTo-Json -Compress
}catch{
    [pscustomobject]@{State='Failed';ErrorMessage=$_.Exception.Message;RuntimeMajor=[Environment]::Version.Major;OutputEncoding=[Console]::OutputEncoding.WebName}|ConvertTo-Json -Compress
    exit 1
}
'@
        $script:newPackageRoot={
            $root=[IO.Path]::Combine($script:shadow,'artifacts','component','recall-'+[guid]::NewGuid().ToString('N'))
            foreach($name in @('Quietly','Quietly.Tests')){
                $null=Copy-QuietTestDirectory -Source ([IO.Path]::Combine($script:packages,$name)) -Destination ([IO.Path]::Combine($root,$name))
            }
            $root
        }
        $script:runWorker={
            param([string]$PackageRoot)
            $run=Invoke-QuietTestScript -ScriptPath $script:worker -ArgumentList @('-PackageRoot',$PackageRoot) -TimeoutSeconds 180
            [pscustomobject]@{Run=$run;Report=(@($run.Output -split "`r?`n"|Where-Object {$_.StartsWith('{')})[-1]|ConvertFrom-Json)}
        }
        $script:framework=if([Environment]::Version.Major -ge 11){'net11.0'}else{'net10.0'}
    }

    It 'leaves the Recall tool sources out of the package' {
        Test-Path -LiteralPath ([IO.Path]::Combine($script:packages,'Quietly.Tests','recall-tools'))|Should -BeFalse
    }

    It 'runs its Recall tools from the package, without source helpers, in UTF-8' {
        $result=& $script:runWorker (& $script:newPackageRoot)
        $result.Run.ExitCode|Should -Be 0 -Because ($result.Run.Output+$result.Run.Error)
        $result.Report.State|Should -BeExactly 'Success'
        $result.Report.Equal|Should -BeTrue
        $result.Report.OutputEncoding|Should -BeExactly 'utf-8'
        $result.Report.RuntimeMajor|Should -Be ([Environment]::Version.Major)
    }

    It 'refuses a damaged Recall tools binary with its exact error' {
        $root=& $script:newPackageRoot
        $binary=[IO.Path]::Combine($root,'Quietly.Tests','lib','recall-tools',$script:framework,'QuietCli.Recall.Tools.dll')
        $bytes=[IO.File]::ReadAllBytes($binary);$bytes[-1]=$bytes[-1] -bxor 1
        [IO.File]::WriteAllBytes($binary,$bytes)
        $result=& $script:runWorker $root
        $result.Run.ExitCode|Should -Be 1
        $result.Report.State|Should -BeExactly 'Failed'
        $result.Report.ErrorMessage|Should -BeExactly 'RecallToolsBinaryIntegrityFailed'
        $result.Report.OutputEncoding|Should -BeExactly 'utf-8'
    }
}
