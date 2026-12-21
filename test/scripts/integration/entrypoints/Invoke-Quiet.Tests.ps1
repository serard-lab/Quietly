#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# The local launcher in a fresh pwsh: -Companion imports the exact checkout modules after Core, registers their
# handlers for the block, then removes the modules it introduced. An unknown companion is refused.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:launcher=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-Quiet.ps1')
    $script:driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'launcher-driver.ps1')) @'
param([string]$Launcher,[string]$Mode)
$ErrorActionPreference='Stop'
if($Mode -ceq 'Unknown'){
    try{& $Launcher -Companion Unknown -Code {};'UnknownAccepted'}catch{'Refused: '+$_.Exception.Message}
    return
}
$before=@(Get-Module Quietly,Quietly.* -All).Count
$observed=& $Launcher -Companion Git,Vagrant -Code {
    param($runtime)
    $handlers=@(Get-QuietHandler)
    [pscustomobject]@{
        Git=@($handlers|Where-Object Id -CEQ 'Quietly.Git').Count
        Vagrant=@($handlers|Where-Object Id -Like 'Quietly.Vagrant.*').Count
        Paths=@('Quietly','Quietly.Git','Quietly.Vagrant'|ForEach-Object {(Get-Module $_ -ErrorAction Stop).Path})
    }
}
$observed|Add-Member NoteProperty Before $before
$observed|Add-Member NoteProperty After @(Get-Module Quietly,Quietly.* -All).Count
$observed|ConvertTo-Json -Compress
'@
    $script:run={
        param([string]$Mode)
        $run=Invoke-QuietTestScript -ScriptPath $script:driver -ArgumentList @('-Launcher',$script:launcher,'-Mode',$Mode) -TimeoutSeconds 300
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        @($run.Output -split "`r?`n"|Where-Object {$_})[-1]
    }
}

Describe 'Invoke-Quiet.ps1 -Companion' {
    It 'imports the checkout companions after Core, registers their handlers, then removes them' {
        $report=(& $script:run 'Companions')|ConvertFrom-Json
        $report.Git|Should -Be 1
        $report.Vagrant|Should -Be 2
        $root=Get-QuietTestWorkspaceRoot
        foreach($path in $report.Paths){$path|Should -BeLike ([IO.Path]::Combine($root,'src','*'))}
        $report.After|Should -Be $report.Before
    }

    It 'refuses an unknown companion' {
        & $script:run 'Unknown'|Should -BeLike 'Refused: QuietLocalCompanionUnknown: Unknown*'
    }
}
