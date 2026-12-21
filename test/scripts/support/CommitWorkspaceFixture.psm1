#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: A real Git repository that already satisfies the commit checks of Commit-Workspace.ps1, and a child run of that entry point.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop

function New-QuietCommitWorkspaceTemplate {
    <#
    .SYNOPSIS
    Builds one Git repository with a baseline commit that passes every commit check, and returns its path.
    .DESCRIPTION
    The repository holds one business module, one inert Core test catalogue and one documented script. The real
    Sync-*.ps1 scripts generate its solutions, indexes, contracts and credits, so the fixture never copies their
    expected content. Its script-test inventory baselines the two copied libraries as untested. Build it once per
    test file and give each test a copy: the build runs seven entry points.
    .PARAMETER Root
    Owned directory; the repository is created in a new subdirectory.
    #>
    param([Parameter(Mandatory)][string]$Root)
    $scripts=Get-QuietTestScriptsRoot
    $workspace=Get-QuietTestWorkspaceRoot
    Import-Module ([IO.Path]::Combine($scripts,'lib','WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
    $utf8=[Text.UTF8Encoding]::new($false)
    $path=[IO.Path]::Combine($Root,'commit-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $tests=[IO.Path]::Combine($path,'test','scripts')
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($tests,'analyzer'))
    [IO.File]::WriteAllText([IO.Path]::Combine($tests,'ScriptAnalyzer.baseline.json'),'{"SchemaVersion":1,"Analyzer":"PSScriptAnalyzer 1.25.0","Entries":[]}'+"`n",$utf8)
    Write-WorkspaceJson ([IO.Path]::Combine($tests,'coverage.inventory.json')) @{
        SchemaVersion=1
        Untested=@('lib/Sync-ScriptsReadme.psm1::Invoke-QuietScriptSyncScriptsReadme','lib/TextLines.psm1::ConvertTo-QuietLfText')
    }
    [IO.File]::Copy([IO.Path]::Combine($workspace,'test','scripts','ScriptAnalyzerSettings.psd1'),[IO.Path]::Combine($tests,'ScriptAnalyzerSettings.psd1'))
    [IO.File]::Copy([IO.Path]::Combine($workspace,'test','scripts','analyzer','QuietCliRules.psm1'),[IO.Path]::Combine($tests,'analyzer','QuietCliRules.psm1'))
    foreach($arguments in @(
        @('init','--quiet','--initial-branch=main'),
        @('config','user.name','QuietCli fixture'),
        @('config','user.email','fixture@example.invalid'),
        @('config','commit.gpgsign','false'),
        @('config','core.autocrlf','false')
    )){
        $null=& git -C $path @arguments 2>&1
        if($LASTEXITCODE){throw ('CommitWorkspaceFixtureGitFailed: '+($arguments -join ' '))}
    }
    # The shared registry also validates an inert Core catalogue among the exported indexes.
    $catalogue=[IO.Path]::Combine($path,'Quietly.Tests')
    [void][IO.Directory]::CreateDirectory($catalogue)
    [IO.File]::WriteAllText([IO.Path]::Combine($catalogue,'Quietly.Tests.psd1'),"@{ ModuleVersion='1.0.0';RootModule='Quietly.Tests.psm1';PrivateData=@{QuietCli=@{TestCatalogue=@{Runner='Invoke-QuietCoreTests';Sources=@()}}} }`n",$utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($catalogue,'LICENSE_CREDITS.md'),"## Fixture`n`nInert classification fixture ships no dependency.`n",$utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($catalogue,'Quietly.Tests.psm1'),@'
function Invoke-QuietCoreTests {
    <#
    .SYNOPSIS
    Declares one inert classification fixture; commit checks never execute it.
    #>
    $cases=[ordered]@{}
    $cases['fixture']={}
    $caseMetadata=@{'fixture'=@{TestKind='Unit';Dependencies=@()}}
}

'@,$utf8)
    [IO.File]::Copy([IO.Path]::Combine($workspace,'global.json'),[IO.Path]::Combine($path,'global.json'))
    $module=[IO.Path]::Combine($path,'Quietly')
    foreach($directory in @('engine','resources')){[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($module,$directory))}
    [IO.File]::WriteAllText([IO.Path]::Combine($module,'Quietly.psd1'),"@{ ModuleVersion = '1.0.0' }`n",$utf8)
    [IO.File]::Copy([IO.Path]::Combine($workspace,'src','Core','src','Quietly','engine','QuietCli.Engine.csproj'),[IO.Path]::Combine($module,'engine','QuietCli.Engine.csproj'))
    [IO.File]::WriteAllText([IO.Path]::Combine($module,'resources','dependencies.lock.json'),"{`"Files`":[],`"Packages`":[]}`n",$utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($module,'LICENSE_CREDITS.md'),"## Fixture`n`nFixture module ships no third-party native dependency.`n",$utf8)
    $fixtureScripts=[IO.Path]::Combine($path,'scripts')
    $fixtureDocs=[IO.Path]::Combine($path,'docs','scripts')
    foreach($directory in @([IO.Path]::Combine($fixtureScripts,'lib'),[IO.Path]::Combine($fixtureDocs,'lib'))){[void][IO.Directory]::CreateDirectory($directory)}
    [IO.File]::WriteAllText([IO.Path]::Combine($fixtureScripts,'Get-Tracked.ps1'),"# Fixture script, documented below.`n",$utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($fixtureDocs,'Get-Tracked.md'),"# Get-Tracked.ps1`n`nFixture doc.`n",$utf8)
    # The real index generator and its doc belong to the fixture, so the snapshot keeps the generator's own membership.
    [IO.File]::Copy([IO.Path]::Combine($scripts,'Sync-ScriptsReadme.ps1'),[IO.Path]::Combine($fixtureScripts,'Sync-ScriptsReadme.ps1'))
    [IO.File]::Copy([IO.Path]::Combine($workspace,'docs','scripts','Sync-ScriptsReadme.md'),[IO.Path]::Combine($fixtureDocs,'Sync-ScriptsReadme.md'))
    foreach($name in @('Sync-ScriptsReadme','TextLines')){
        [IO.File]::Copy([IO.Path]::Combine($scripts,'lib',$name+'.psm1'),[IO.Path]::Combine($fixtureScripts,'lib',$name+'.psm1'))
        # The contract check refuses a reviewed library without its documentation.
        [IO.File]::Copy([IO.Path]::Combine($workspace,'docs','scripts','lib',$name+'.md'),[IO.Path]::Combine($fixtureDocs,'lib',$name+'.md'))
    }
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($path,'build'))
    Write-WorkspaceJson ([IO.Path]::Combine($path,'build','script-shouldprocess.json')) @{SchemaVersion=1;LegacyPaths=@();ReadOnlyExceptions=@()}
    foreach($name in @('Sync-WorkspaceSolutions','Sync-GitHubWorkflowsReadme','Sync-ResourcesReadme','Sync-ScriptContracts')){
        $null=& ([IO.Path]::Combine($scripts,$name+'.ps1')) -WorkspaceRoot $path -Apply
    }
    # Sync-Credits writes CREDITS.md, which Sync-DocsCredits reads; the scripts index carries its own credits block.
    $credits=[IO.Path]::Combine($path,'CREDITS.md')
    $null=& ([IO.Path]::Combine($scripts,'Sync-Credits.ps1')) -WorkspaceRoot $path -CreditsPath $credits -Apply
    $null=& ([IO.Path]::Combine($scripts,'Sync-ScriptsReadme.ps1')) -ScriptsPath $fixtureScripts -DocsPath $fixtureDocs -Apply
    $null=& ([IO.Path]::Combine($scripts,'Sync-DocsCredits.ps1')) -DocsPath ([IO.Path]::Combine($path,'docs')) -RootPath $path -CreditsPath $credits -Apply
    foreach($arguments in @(@('add','-A'),@('commit','--quiet','--no-verify','-m','fixture baseline'))){
        $null=& git -C $path @arguments 2>&1
        if($LASTEXITCODE){throw ('CommitWorkspaceFixtureGitFailed: '+($arguments -join ' '))}
    }
    $path
}

function Invoke-QuietCommitWorkspaceChild {
    <#
    .SYNOPSIS
    Runs Commit-Workspace.ps1 in a fresh pwsh on a fixture and returns {Results, Warnings, Error, Text}.
    .PARAMETER Fixture
    Repository passed as -WorkspaceRoot.
    .PARAMETER Arguments
    Other parameters of the entry point; a switch is a $true value.
    .PARAMETER Directory
    Owned directory for the driver and the result files.
    #>
    param([Parameter(Mandatory)][string]$Fixture,[hashtable]$Arguments=@{},[Parameter(Mandatory)][string]$Directory)
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Commit-Workspace.ps1')
    Invoke-QuietTestEntryPoint -ScriptPath $entry -Arguments (@{WorkspaceRoot=$Fixture;Confirm=$false}+$Arguments) -Directory $Directory
}

function Get-QuietFixtureGit {
    <#
    .SYNOPSIS
    Runs git in a fixture and returns its trimmed output lines; throws on a non-zero exit.
    .PARAMETER Path
    Fixture repository.
    .PARAMETER Arguments
    Git arguments.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string[]]$Arguments)
    $output=@(& git -C $Path @Arguments 2>$null)
    if($LASTEXITCODE){throw ('FixtureGitFailed: '+($Arguments -join ' '))}
    [string[]]@($output|ForEach-Object {([string]$_).TrimEnd()}|Where-Object {$_})
}

Export-ModuleMember -Function New-QuietCommitWorkspaceTemplate,Invoke-QuietCommitWorkspaceChild,Get-QuietFixtureGit
