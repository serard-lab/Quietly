#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop

function New-QuietTestRunnerFixture {
    <#
    .SYNOPSIS
    Creates a workspace with one unit test, one integration test and one library, and returns its paths.
    .PARAMETER Root
    Owned directory, such as $TestDrive; the workspace is created in a new subdirectory.
    .OUTPUTS
    Root, Tests (test/scripts), Scripts and Run, a run directory that does not exist yet.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    $workspace=[IO.Path]::Combine($Root,[guid]::NewGuid().ToString('N'))
    $tests=[IO.Path]::Combine($workspace,'test','scripts')
    $scripts=[IO.Path]::Combine($workspace,'scripts')
    $null=New-QuietTestFile -Path ([IO.Path]::Combine($tests,'unit','A.Tests.ps1')) -Text "Describe 'a' { It 'passes' { 1 | Should -Be 1 } }`n"
    $null=New-QuietTestFile -Path ([IO.Path]::Combine($tests,'integration','B.Tests.ps1')) -Text "Describe 'b' { It 'passes' { 1 | Should -Be 1 } }`n"
    $null=New-QuietTestFile -Path ([IO.Path]::Combine($scripts,'lib','Target.psm1')) -Text "function Get-Target { 1 }`n"
    [pscustomobject]@{Root=$workspace;Tests=$tests;Scripts=$scripts;Run=[IO.Path]::Combine($workspace,'run')}
}

function Get-QuietTestRunnerSymbols {
    <#
    .SYNOPSIS
    Returns the symbol that the test runner prints for each outcome of a test: Passed, Failed, Skipped and Inconclusive.
    #>
    [CmdletBinding()]
    param()
    @{Passed=[string][char]0x2713;Failed=[string][char]0x2717;Skipped=[string][char]0x221E;Inconclusive='?'}
}

function Invoke-QuietTestRunnerWorker {
    <#
    .SYNOPSIS
    Runs one worker of the ScriptsTestWorkers library in this process, over a new fixture workspace, and returns what it saved.
    .DESCRIPTION
    Pester, the shard runner and the report builders are doubles that the caller gives: the child-process tests run them
    for real, and a second Pester run would disturb the one that executes the test file. Write-Host is a double too,
    unless the caller replaces it: its lines are returned, those of the library that provides
    Write-QuietScriptsTestFailures to this one included. The output rendering and the QUIETLY_TEST_SEED,
    QUIETLY_SCRIPTS_ROOT and QUIETLY_WORKSPACE_ROOT variables, which a worker sets, are restored.
    .PARAMETER Worker
    Name of the worker function, called with -RequestPath.
    .PARAMETER Request
    Keys added to the default request, or that replace its keys.
    .PARAMETER Doubles
    Command name to replacement body, inside the library.
    .PARAMETER Filter
    Name or tag filters added to the plan of the fixture.
    .PARAMETER Module
    Library instance, from Import-QuietTestLibrary -Name 'ScriptsTestWorkers'.
    .PARAMETER Root
    Owned directory, such as $TestDrive, that receives the fixture workspace.
    .OUTPUTS
    Run (the run directory), Plan, Lines (what Write-Host received) and Status, Summary, Report, Commands and Durations:
    the parsed status.json, summary.json, report.json, coverage.commands.json and durations.json, each null when absent.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worker,[hashtable]$Request=@{},[hashtable]$Doubles=@{},[hashtable]$Filter=@{},[Parameter(Mandatory)][psmoduleinfo]$Module,[Parameter(Mandatory)][string]$Root)
    $fixture=New-QuietTestRunnerFixture -Root $Root
    $null=[IO.Directory]::CreateDirectory($fixture.Run)
    $plan=& $Module {param($tests,$filter) Get-QuietScriptsTestPlan -TestsRoot $tests -Kind All @filter} $fixture.Tests $Filter
    $full=[ordered]@{WorkspaceRoot=$fixture.Root;ScriptsRoot=$fixture.Scripts;RunDirectory=$fixture.Run;Seed=77;PesterModulePath='fixture/Pester.psd1';Plan=$plan;CoverageTarget=$null;Workers=2;Configuration=@{Run=@{Path=@($plan.Files)};TestResult=@{Enabled=$true;OutputPath=[IO.Path]::Combine($fixture.Run,'results.junit.xml')}}}
    foreach($key in $Request.Keys){$full[$key]=$Request[$key]}
    $requestPath=[IO.Path]::Combine($fixture.Run,'request.json')
    [IO.File]::WriteAllText($requestPath,($full|ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
    $script:hostLines=[Collections.Generic.List[string]]::new()
    $all=@{'Write-Host'={param($Object) $script:hostLines.Add([string]$Object)}}
    foreach($key in $Doubles.Keys){$all[$key]=$Doubles[$key]}
    $saved=@{Rendering=$PSStyle.OutputRendering;Seed=$env:QUIETLY_TEST_SEED;Scripts=$env:QUIETLY_SCRIPTS_ROOT;Workspace=$env:QUIETLY_WORKSPACE_ROOT}
    $call=@($Worker,$requestPath)
    # The library that lists the failures writes them itself: its Write-Host gets the same double.
    $writer=& $Module {$command=Get-Command -Name Write-QuietScriptsTestFailures -CommandType Function -ErrorAction Ignore;if($command){$command.Module}}
    $nested=$writer -and $writer.Path -cne $Module.Path
    $run={& $Module {param($Name,$Path) & $Name -RequestPath $Path} @call}
    try{
        Use-QuietTestFunctionDouble -Module $Module -Doubles $all -Action {
            if($nested){Use-QuietTestFunctionDouble -Module $writer -Doubles @{'Write-Host'=$all['Write-Host']} -Action $run}else{& $run}
        }
    }finally{
        $PSStyle.OutputRendering=$saved.Rendering;$env:QUIETLY_TEST_SEED=$saved.Seed;$env:QUIETLY_SCRIPTS_ROOT=$saved.Scripts;$env:QUIETLY_WORKSPACE_ROOT=$saved.Workspace
    }
    $read={param($Name) $path=[IO.Path]::Combine($fixture.Run,$Name);if([IO.File]::Exists($path)){Get-Content -LiteralPath $path -Raw|ConvertFrom-Json}}
    [pscustomobject]@{Run=$fixture.Run;Plan=$plan;Lines=@($script:hostLines);Status=& $read 'status.json';Summary=& $read 'summary.json';Report=& $read 'report.json';Commands=& $read 'coverage.commands.json';Durations=& $read 'durations.json'}
}

function Get-QuietTestRunnerRequestError {
    <#
    .SYNOPSIS
    Returns the error id of a worker given a request that does not exist, or 'none' when it does not stop.
    .DESCRIPTION
    The read itself must stop the worker, not a later consequence. The output rendering, which a worker sets, is restored.
    .PARAMETER Worker
    Name of the worker function, called with -RequestPath.
    .PARAMETER Module
    Library instance, from Import-QuietTestLibrary -Name 'ScriptsTestWorkers'.
    .PARAMETER Root
    Owned directory, such as $TestDrive: the request is a path under it whose directory does not exist.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Worker,[Parameter(Mandatory)][psmoduleinfo]$Module,[Parameter(Mandatory)][string]$Root)
    $rendering=$PSStyle.OutputRendering
    $missing=[IO.Path]::Combine($Root,'missing-'+[guid]::NewGuid().ToString('N'),'request.json')
    try{$null=& $Module {param($Name,$Path) & $Name -RequestPath $Path} $Worker $missing;'none'}
    catch{$_.FullyQualifiedErrorId}
    finally{$PSStyle.OutputRendering=$rendering}
}

function Invoke-QuietTestParallelRunnerProcess {
    <#
    .SYNOPSIS
    Runs the parallel worker of the ScriptsTestWorkers library in a process of its own, over a new fixture workspace.
    .DESCRIPTION
    The worker imports Pester globally and starts one process per work item, so it runs outside the test process, as
    under the supervisor. The two test files of the fixture are replaced by Sources.
    .PARAMETER Sources
    Test files of the fixture: path relative to test/scripts => text, where <RUN> stands for the run directory.
    .PARAMETER History
    Earlier duration in seconds of each file, by relative path, recorded in a sibling run.
    .PARAMETER Filter
    Name or tag filters added to the plan.
    .PARAMETER Workers
    Worker count of the request.
    .PARAMETER CoverageTarget
    From 0 to 100: makes it a coverage run over a three-function fixture library. Negative: no coverage.
    .PARAMETER CoveragePlan
    Coverage plan of the request, when given.
    .PARAMETER Module
    Library instance, from Import-QuietTestLibrary -Name 'ScriptsTestWorkers'.
    .PARAMETER PesterModulePath
    Manifest of the pinned Pester that the request names.
    .PARAMETER Root
    Owned directory, such as $TestDrive, that receives the fixture workspace.
    .OUTPUTS
    Run (the run directory), Output (both streams of the process, as one string), Temporary (the temporary directory
    the request names) and Probe (a path prefix beside the run directory, for files the fixture tests write).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.Specialized.OrderedDictionary]$Sources,[hashtable]$History=@{},[hashtable]$Filter=@{},[int]$Workers=2,[double]$CoverageTarget=-1,[hashtable]$CoveragePlan,
        [Parameter(Mandatory)][psmoduleinfo]$Module,[Parameter(Mandatory)][string]$PesterModulePath,[Parameter(Mandatory)][string]$Root)
    $fixture=New-QuietTestRunnerFixture -Root $Root
    $targets=if($CoverageTarget -ge 0){[pscustomobject]@{Paths=@([IO.Path]::Combine($fixture.Scripts,'lib','Target.psm1'));Threshold=$CoverageTarget}}
    if($targets){[IO.File]::WriteAllText($targets.Paths[0],"function Get-One { 1 }`nfunction Get-Two { 2 }`nfunction Get-Three { 3 }`n")}
    [IO.File]::Delete([IO.Path]::Combine($fixture.Tests,'unit','A.Tests.ps1'))
    [IO.File]::Delete([IO.Path]::Combine($fixture.Tests,'integration','B.Tests.ps1'))
    foreach($entry in $Sources.GetEnumerator()){$null=New-QuietTestFile -Path ([IO.Path]::Combine($fixture.Tests,$entry.Key)) -Text ($entry.Value.Replace('<RUN>',$fixture.Run.Replace("'","''")))}
    if($History.Count){
        $previous=[IO.Path]::Combine($fixture.Root,'previous')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($previous,'durations.json')) -Text (@{Files=@(foreach($entry in $History.GetEnumerator()){@{Path=$entry.Key;Seconds=$entry.Value}})}|ConvertTo-Json -Depth 4)
    }
    $plan=& $Module {param($tests,$filter) Get-QuietScriptsTestPlan -TestsRoot $tests -Kind All @filter} $fixture.Tests $Filter
    $null=[IO.Directory]::CreateDirectory($fixture.Run)
    $temporary=[IO.Path]::Combine($fixture.Run,'tmp')
    $configuration=& $Module {param($plan,$run,$targets) New-QuietScriptsPesterConfiguration -Plan $plan -RunDirectory $run -CoverageTargets $targets} $plan $fixture.Run $targets
    $request=[ordered]@{WorkspaceRoot=$fixture.Root;ScriptsRoot=$fixture.Scripts;RunDirectory=$fixture.Run;Seed=4242;PesterModulePath=$PesterModulePath;Plan=$plan;CoverageTarget=$(if($targets){$CoverageTarget});Workers=$Workers;TempDirectory=$temporary;Configuration=$configuration}
    if($CoveragePlan){$request['CoveragePlan']=$CoveragePlan}
    $requestPath=[IO.Path]::Combine($fixture.Run,'request.json')
    [IO.File]::WriteAllText($requestPath,($request|ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
    $command="Import-Module '$($Module.Path.Replace("'","''"))' -DisableNameChecking -ErrorAction Stop; Invoke-QuietScriptsParallelTestWorker -RequestPath '$($requestPath.Replace("'","''"))'"
    $pwsh=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
    $output=& $pwsh -NoProfile -NonInteractive -Command $command 2>&1|Out-String
    [pscustomobject]@{Run=$fixture.Run;Output=$output;Temporary=$temporary;Probe=[IO.Path]::Combine($fixture.Root,'probe')}
}

Export-ModuleMember -Function New-QuietTestRunnerFixture,Get-QuietTestRunnerSymbols,Invoke-QuietTestRunnerWorker,Get-QuietTestRunnerRequestError,Invoke-QuietTestParallelRunnerProcess
