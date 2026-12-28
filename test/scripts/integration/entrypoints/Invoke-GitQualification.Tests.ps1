#requires -Version 7.7
Set-StrictMode -Version Latest
# The gate runs against a fixture workspace: its Git module reports the coverage that a test asks for, with the module
# search path and the Core module it was loaded with.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-GitQualification.ps1')
    $script:newWorkspace={
        $root=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $core=[IO.Path]::Combine($root,'src','Core','src','Quietly')
        $git=[IO.Path]::Combine($root,'src','Git','src','Quietly.Git')
        $null=New-QuietTestFile ([IO.Path]::Combine($core,'Quietly.psm1')) ''
        $null=New-QuietTestFile ([IO.Path]::Combine($core,'Quietly.psd1')) "@{RootModule='Quietly.psm1';ModuleVersion='0.2.0'}"
        $null=New-QuietTestFile ([IO.Path]::Combine($git,'Quietly.Git.psd1')) "@{RootModule='Quietly.Git.psm1';ModuleVersion='0.2.0';RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'});FunctionsToExport=@('Get-QuietGitCoverage')}"
        $null=New-QuietTestFile ([IO.Path]::Combine($git,'Quietly.Git.psm1')) @'
function Get-QuietGitCoverage {
    foreach($qualification in $env:QUIETLY_TEST_COVERAGE.Split(',')){
        [pscustomobject]@{Qualification=$qualification;SearchPath=$env:PSModulePath;Core=(Get-Module Quietly).ModuleBase}
    }
}
'@
        $root
    }
    $script:invoke={
        param([string]$Root,[string]$Coverage,[string[]]$ArgumentList=@())
        Invoke-QuietTestScript -ScriptPath $script:entryPoint -ArgumentList (@('-WorkspaceRoot',$Root)+$ArgumentList) -Environment @{CI='';GITHUB_ACTIONS='';QUIETLY_TEST_COVERAGE=$Coverage} -TimeoutSeconds 60
    }
    $script:readReport={
        param([string]$Root)
        $reports=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($Root,'.tmp','qualification')) -Filter 'qualification.json' -File -Recurse)
        $reports|Should -HaveCount 1
        [IO.File]::ReadAllText($reports[0].FullName)|ConvertFrom-Json
    }
}

Describe 'Invoke-GitQualification.ps1' {
    It 'finds Core in its source folder and never searches the whole checkout' {
        $root=& $script:newWorkspace
        $result=& $script:invoke $root 'Smoke'
        $result.TimedOut|Should -BeFalse
        $command=@((& $script:readReport $root).Missing)[0]
        $command.Core|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src','Quietly'))
        $searched=$command.SearchPath.Split([IO.Path]::PathSeparator)
        $searched[0]|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src'))
        $searched|Should -Not -Contain $root
    }

    It 'fails with <Code> and reports <Unqualified> unqualified commands' -ForEach @(
        @{Coverage='Smoke,Qualified,Inventory';Configured=$false;Code='QualificationConfigurationMissing';Unqualified=2}
        @{Coverage='Smoke,Qualified,Inventory';Configured=$true;Code='QualificationIncomplete: 2 ';Unqualified=2}
        @{Coverage='Qualified,Qualified,Qualified';Configured=$true;Code='QualificationRunnerNotImplemented';Unqualified=0}
    ) {
        $root=& $script:newWorkspace
        $arguments=if($Configured){@('-ConfigurationPath',(New-QuietTestFile ([IO.Path]::Combine($root,'qualification.json')) '{}'))}else{@()}
        $result=& $script:invoke $root $Coverage $arguments
        $result.ExitCode|Should -Be 1
        ($result.Output+$result.Error)|Should -Match $Code
        $report=& $script:readReport $root
        $report.Commands|Should -Be 3
        $report.Unqualified|Should -Be $Unqualified
        $report.ConfigurationAvailable|Should -Be $Configured
        $report.EntireInventoryQualified|Should -BeFalse
    }

    It 'writes nothing under WhatIf' {
        $root=& $script:newWorkspace
        $result=& $script:invoke $root 'Smoke' @('-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        Test-Path -LiteralPath ([IO.Path]::Combine($root,'.tmp'))|Should -BeFalse
    }
}
