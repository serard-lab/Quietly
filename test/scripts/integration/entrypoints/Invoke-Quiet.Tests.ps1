#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# The local launcher in a fresh pwsh: -Companion imports the exact checkout modules after Core, registers their
# handlers for the block, then removes the modules it introduced. An unknown companion is refused.
# Bootstrap describes the imported build on the default context and on a caller context that declares it.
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
if($Mode -ceq 'Dependent'){
    $before=@(Get-Module Quietly,Quietly.* -All).Count
    $observed=& $Launcher -Companion Git,Workflow,DevWorkflow -Code {
        [pscustomobject]@{Flow=(Get-QuietDevWorkflow).Name;Modules=@(Get-Module Quietly,Quietly.* -All|ForEach-Object {$_.Name}|Sort-Object -Unique)}
    }
    $observed|Add-Member NoteProperty Before $before
    $observed|Add-Member NoteProperty After @(Get-Module Quietly,Quietly.* -All).Count
    $observed|ConvertTo-Json -Compress
    return
}
if($Mode -ceq 'Bootstrap'){
    $describe={
        param($runtime)
        $bootstrap=$runtime.PSObject.Properties['Bootstrap']
        if(!$bootstrap -or $null -eq $bootstrap.Value){return [pscustomobject]@{Filled=$false}}
        $value=$bootstrap.Value
        [pscustomobject]@{
            Filled=$true
            WorkspaceRoot=$value.WorkspaceRoot
            Script=$value.Script
            Companion=@($value.Companion)
            Modules=@($value.Modules|ForEach-Object {$_.Name+'|'+$_.Version+'|'+$_.Path+'|'+$_.ManifestPath})
            Quiet=$value.Quiet.Name+'|'+$value.Quiet.Module.Path
            QuietRuns=(& $value.Quiet -AsObject -OnComplete {param($native) 'ran'} -FilePath ([Environment]::ProcessPath) -ArgumentList @('-NoProfile','-Command','exit 0')).Outcome
            ConsoleAssembly=$value.ConsoleAssembly
            Source=$value.Source
        }
    }
    $declared=[pscustomobject]@{Data=@{};State=@{};Bootstrap=$null}
    $undeclared=[pscustomobject]@{Data=@{};State=@{}}
    [pscustomobject]@{
        Default=& $Launcher -Companion Git -Code $describe
        Declared=& $Launcher -Companion @() -Runtime $declared -Code $describe
        DeclaredIsCallerObject=$null -ne $declared.Bootstrap
        Undeclared=& $Launcher -Companion @() -Runtime $undeclared -Code $describe
        UndeclaredProperties=@($undeclared.PSObject.Properties.Name)
    }|ConvertTo-Json -Compress -Depth 5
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

    It 'lets a companion use the commands of another selected companion that it requires, then removes them all' {
        $report=(& $script:run 'Dependent')|ConvertFrom-Json
        $report.Flow|Should -BeExactly 'Quietly'
        # A module may load parts of its own: every listed module is a selected one or one of its parts.
        $selected=@('Quietly','Quietly.DevWorkflow','Quietly.Git','Quietly.Workflow')
        foreach($name in $selected){$report.Modules|Should -Contain $name}
        foreach($name in $report.Modules){@($selected|Where-Object {$name -ceq $_ -or $name.StartsWith($_+'.',[StringComparison]::Ordinal)}).Count|Should -BeGreaterThan 0 -Because $name}
        $report.After|Should -Be $report.Before
    }

    It 'refuses an unknown companion' {
        & $script:run 'Unknown'|Should -BeLike 'Refused: QuietLocalCompanionUnknown: Unknown*'
    }
}

Describe 'Invoke-Quiet.ps1 Bootstrap' {
    BeforeAll {
        $script:bootstrap=(& $script:run 'Bootstrap')|ConvertFrom-Json
        $script:root=Get-QuietTestWorkspaceRoot
        $script:core=[IO.Path]::Combine($script:root,'src','Core','src','Quietly')
    }

    It 'describes the imported build on the default context' {
        $default=$script:bootstrap.Default
        $default.Filled|Should -BeTrue
        $default.WorkspaceRoot|Should -Be $script:root
        $default.Script|Should -Be $script:launcher
        $default.Companion|Should -Be @('Git')
        $default.Source|Should -BeExactly 'Checkout'
        @($default.Modules).Count|Should -Be 2
        $names=@($default.Modules|ForEach-Object {($_ -split '\|')[0]})
        $names|Should -Be @('Quietly','Quietly.Git')
        $coreEntry=$default.Modules[0] -split '\|'
        $coreEntry[1]|Should -Match '^\d+\.\d+\.\d+$'
        $coreEntry[2]|Should -Be ([IO.Path]::Combine($script:core,'Quietly.psm1'))
        $coreEntry[3]|Should -Be ([IO.Path]::Combine($script:core,'Quietly.psd1'))
        foreach($entry in $default.Modules){
            $parts=$entry -split '\|'
            $parts[3]|Should -Be ([IO.Path]::ChangeExtension($parts[2],'.psd1'))
            Test-Path -LiteralPath $parts[3] -PathType Leaf|Should -BeTrue
        }
    }

    It 'hands over the quiet command of the imported Core, and that command runs' {
        $script:bootstrap.Default.Quiet|Should -Be ('Invoke-Quietly|'+[IO.Path]::Combine($script:core,'Quietly.psm1'))
        $script:bootstrap.Default.QuietRuns|Should -BeExactly 'Success'
    }

    It 'names the console assembly that the imported Core ships' {
        $script:bootstrap.Default.ConsoleAssembly|Should -Be ([IO.Path]::Combine($script:core,'lib','engine','Spectre.Console.dll'))
        Test-Path -LiteralPath $script:bootstrap.Default.ConsoleAssembly -PathType Leaf|Should -BeTrue
    }

    It 'fills a caller context that declares Bootstrap, on the caller object' {
        $script:bootstrap.Declared.Filled|Should -BeTrue
        $script:bootstrap.DeclaredIsCallerObject|Should -BeTrue
        @($script:bootstrap.Declared.Companion).Count|Should -Be 0
        @($script:bootstrap.Declared.Modules).Count|Should -Be 1
        $script:bootstrap.Declared.Source|Should -BeExactly 'Checkout'
    }

    It 'leaves a caller context without Bootstrap untouched' {
        $script:bootstrap.Undeclared.Filled|Should -BeFalse
        $script:bootstrap.UndeclaredProperties|Should -Be @('Data','State')
    }
}
