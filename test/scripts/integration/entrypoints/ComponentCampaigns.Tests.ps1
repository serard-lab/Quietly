#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $source=Get-QuietTestWorkspaceRoot
    $entry=[IO.Path]::Combine($TestDrive,'scripts','Invoke-ComponentCheck.ps1')
    $scripts=[IO.Path]::GetDirectoryName($entry)
    $null=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','CompanionWorkflows.psm1')) @'
function Assert-QuietCompanionProfile {
    param($WorkspaceRoot,$Suite,$SolutionPath,$SourcePath,$TestPath)
    if($Suite -cne 'Box'){throw 'Unexpected suite'}
}
'@
    $null=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','CiCompanions.psm1')) @'
function Read-QuietCiCompanions {
    @{Companions=@{Box=@{Name='Box';Mutation=@{environment=@{QUIETLY_BOX_MUTATION='1'}}}}}
}
function Get-QuietCompanions {
    param($Configuration,$Name,$Capability)
    if($Name -notin $Configuration.Companions.Keys){throw 'Unexpected suite'}
    if($Capability -eq 'Mutation' -and !$Configuration.Companions[$Name].Mutation){throw 'Mutation missing'}
    $Configuration.Companions[$Name].Name
}
'@
    $null=New-QuietTestFile ([IO.Path]::Combine($scripts,'Build-Workspace.ps1')) @'
param($WorkspaceRoot,$Suite,[switch]$ReuseVerifiedBuild,[switch]$RequireVerifiedBuild,$RuntimeIdentifier)
if($Suite -cne 'Box' -or $ReuseVerifiedBuild -eq $RequireVerifiedBuild){throw 'Unexpected build selection'}
if($env:QUIETLY_BOX_REPORT_BUILD){@{Reuse=[bool]$ReuseVerifiedBuild;Require=[bool]$RequireVerifiedBuild;Rid=$RuntimeIdentifier}|ConvertTo-Json -Compress}
'@
    $worker=@'
param($WorkspaceRoot,$Suite,[switch]$SkipBuild,[switch]$SkipTty,$MaxConcurrency,$RunDirectory)
@{
    Suite=$Suite; Mutation=$env:QUIETLY_BOX_MUTATION; Profile=$env:QUIETLY_PROFILE_COMPANION
    Workers=$MaxConcurrency; SkipBuild=[bool]$SkipBuild; EvidenceRoot=$env:QUIETLY_CAMPAIGN_REPORT_ROOT
} | ConvertTo-Json -Compress
'@
    foreach($runner in 'Invoke-GitHubCi.ps1','Invoke-WorkspaceCi.ps1'){
        $null=New-QuietTestFile ([IO.Path]::Combine($scripts,$runner)) $worker
    }
    Copy-Item -LiteralPath ([IO.Path]::Combine($source,'scripts','Invoke-ComponentCheck.ps1')) -Destination $entry
}

Describe 'Component build with and without a supplied build' {
    It '<Case>' -ForEach @(
        @{Case='compiles or reuses in a build check without one';Mode='build';Skip=$false;Calls=1;Require=$false}
        @{Case='only verifies the supplied build in a build check';Mode='build';Skip=$true;Calls=1;Require=$true}
        @{Case='leaves the supplied build to the test worker in a full check';Mode='full';Skip=$true;Calls=0;Require=$false}
    ) {
        $arguments=@('-Suite','Box','-QualificationMode',$Mode)+@(if($Skip){'-SkipBuild'})
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList $arguments -Environment @{QUIETLY_BOX_REPORT_BUILD='1'} -TimeoutSeconds 30
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $builds=@($run.Output -split '\r?\n'|Where-Object {$_ -clike '*"Require":*'}|ConvertFrom-Json)
        $builds.Count|Should -Be $Calls
        foreach($build in $builds){
            $build.Require|Should -Be $Require
            $build.Reuse|Should -Be (!$Require)
            @($build.Rid)|Should -BeExactly @([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
        }
    }
}

Describe 'Component mutation and profiling campaigns' {
    It 'sets the declared mutation flags with one worker in sequential mode' {
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-Suite','Box','-Campaign','mutation','-Parallel:$false') -TimeoutSeconds 30
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $actual=$run.Output|ConvertFrom-Json
        $actual.Suite|Should -BeExactly 'Box'
        $actual.Mutation|Should -BeExactly '1'
        $actual.Profile|Should -BeNullOrEmpty
        $actual.Workers|Should -Be 1
        $actual.SkipBuild|Should -BeTrue
    }

    It 'selects the PowerShell profiling lane independently of the mutation flags' {
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-Suite','Box','-Campaign','profiling','-RunDirectory',$TestDrive) -TimeoutSeconds 30
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $actual=$run.Output|ConvertFrom-Json
        $actual.Profile|Should -BeExactly 'Box'
        $actual.Mutation|Should -BeNullOrEmpty
        $actual.EvidenceRoot|Should -BeNullOrEmpty
        $actual.Workers|Should -BeGreaterOrEqual 1
    }

    It 'passes profiling and mutation settings to the same test runner' {
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-Suite','box','-Campaign','profiled-mutation','-RunDirectory',$TestDrive) -TimeoutSeconds 30
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $actual=$run.Output|ConvertFrom-Json
        $actual.Profile|Should -BeExactly 'Box'
        $actual.Mutation|Should -BeExactly '1'
        $actual.EvidenceRoot|Should -BeExactly ([IO.Path]::Combine($TestDrive,'mutation-evidence'))
    }
}
