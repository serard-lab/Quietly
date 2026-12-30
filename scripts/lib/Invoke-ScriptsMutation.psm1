#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Runs PSMutant over scripts/lib modules: pinned tools, isolated temporary directory, incremental report cache and the 100 % gate.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptMutationConfig.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptMutationReport.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunToolCache.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Fix-WindowsDefender.psm1')) -DisableNameChecking -ErrorAction Stop

function Test-QuietScriptsMutationWindowsHost {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows (adapter replaced by test doubles).
    #>
    $IsWindows
}

function Get-QuietScriptsMutationTemporaryDirectory {
    <#
    .SYNOPSIS
    Returns the temporary directory of a mutation run: <run>/tmp, or a short one under /tmp on Unix when that is too long.
    .DESCRIPTION
    PSMutant talks to its workers over named pipes. On Unix a pipe is a socket file, <temp>/CoreFxPipe_psmut-worker-
    <pid>-<worker>-<random>, at most 46 bytes after the directory, and a socket path holds at most 104 bytes with its
    terminating zero on macOS (108 on Linux). A directory over 57 bytes leaves every worker unreachable, so it is
    replaced by /tmp/quietly-mutation-<16 hex digits of the run directory's SHA-256>.
    .PARAMETER RunDirectory
    Full path of the run directory.
    .PARAMETER Windows
    Whether the host is Windows, where a pipe is no file.
    #>
    param([Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][bool]$Windows)
    $inside=[IO.Path]::Combine($RunDirectory,'tmp')
    if($Windows -or [Text.Encoding]::UTF8.GetByteCount($inside) -le 57){return $inside}
    '/tmp/quietly-mutation-'+[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($RunDirectory))).Substring(0,16).ToLowerInvariant()
}

function Get-QuietScriptsMutationRandom {
    <#
    .SYNOPSIS
    Returns a random integer from Minimum, included, to Maximum, excluded (adapter replaced by test doubles).
    .PARAMETER Minimum
    Smallest value.
    .PARAMETER Maximum
    Value above the largest one.
    #>
    param([Parameter(Mandatory)][int]$Minimum,[Parameter(Mandatory)][int]$Maximum)
    [Random]::Shared.Next($Minimum,$Maximum)
}

function Resolve-QuietScriptsMutationWorkers {
    <#
    .SYNOPSIS
    Resolves the PSMutant worker count of a run.
    .DESCRIPTION
    A positive count is kept. Zero means automatic: the processors less one, at most four. One PSMutant run dispatches
    and collects every mutant from a single scheduler; with fast-killed mutants it stops scaling at about four workers
    and gets slower beyond (measured on this repository: 186 s with 1 worker, 123 s with 4, 160 s with 8, 181 s
    with 11). More parallelism comes from more runs, such as CI batches, not from more workers in one run.
    .PARAMETER Workers
    Requested count; 0 for automatic.
    .PARAMETER ProcessorCount
    Logical processors of the host.
    #>
    [OutputType([int])]
    param([ValidateRange(0,64)][int]$Workers=0,[ValidateRange(1,4096)][int]$ProcessorCount=[Environment]::ProcessorCount)
    if($Workers -gt 0){return $Workers}
    [Math]::Max(1,[Math]::Min(4,$ProcessorCount-1))
}

function Invoke-QuietScriptInvokeScriptsMutation {
    <#
    .SYNOPSIS
    Validates the configuration, prepares the pinned tools, then runs one supervised PSMutant campaign and judges its report.
    .DESCRIPTION
    The run directory receives psmutant.config.json (the configuration of this run), PSMutant's report.json, the judged
    outcome in result.json and report.md, the worker logs, and mutants.jsonl: the verdict of every mutant, one JSON line
    each, written as PSMutant reports it. When PSMutant writes no report, because the worker was stopped at its deadline
    or crashed, result.json and report.md judge those verdicts instead (Get-QuietScriptsMutationJournalOutcome): a
    partial outcome, which never passes, but keeps the survivors found before the stop. PSMutant's sandboxes and the TEMP of every process of the campaign live in <run>/tmp, excluded
    from Defender on Windows until the campaign ends, then deleted. With a cache, PSMutant runs incrementally: it
    records the key of every file (the file, its tests and the scripts they run) and reuses the verdicts of a file whose
    key did not change. Each selection has its own slot in the cache; its previous report is restored into the run,
    unless a file that the _inputs globs name changed. A complete report is saved back to the slot.
    .PARAMETER WorkspaceRoot
    Repository root: PSMutant's source root and QUIETLY_WORKSPACE_ROOT of every test run.
    .PARAMETER ConfigPath
    PSMutant configuration of the repository.
    .PARAMETER Target
    Module base names to mutate (a CI batch); every module of the configuration when empty.
    .PARAMETER Workers
    PSMutant workers, each a pwsh process with its own sandbox; 0 means automatic (Resolve-QuietScriptsMutationWorkers).
    .PARAMETER Seed
    Test seed (QUIETLY_TEST_SEED) of the baseline and of every mutant run; generated when 0.
    .PARAMETER Headless
    Disables the visible monitor and any elevation prompt (CI).
    .PARAMETER RunDirectory
    New run directory; an existing one is rejected.
    .PARAMETER TimeoutSeconds
    Wall-clock limit of the mutant loop; the worker gets ten more minutes for the baseline and the report. PSMutant
    counts its limit from the start of the loop, so a long baseline can let the worker deadline come first: the
    journaled verdicts are then judged.
    .PARAMETER Offline
    Requires the pinned tools to be cached already.
    .PARAMETER CacheDirectory
    Cache of the previous reports, one slot per selection; defaults to <WorkspaceRoot>/.cache/script-mutation.
    .PARAMETER NoCache
    Neither restores nor saves a previous report, and runs PSMutant without -Incremental: every mutant runs.
    .PARAMETER RefreshCache
    Does not restore the previous report, so every mutant runs, but saves the new one. Errors:
    ScriptMutationCacheOptionsConflict with NoCache or Resume.
    .PARAMETER ToolsDirectory
    Cache of the pinned test tools; defaults to <WorkspaceRoot>/.cache/test-tools.
    .PARAMETER NoDefenderExclusion
    Keeps Defender scanning <run>/tmp.
    .PARAMETER AllowElevationPrompt
    Lets an unelevated campaign ask for administrator rights, through one Windows elevation prompt, to exclude <run>/tmp.
    Without it a campaign never asks for elevation, with or without a monitor.
    .PARAMETER Resume
    Earlier run directory whose Partial report.json PSMutant continues (-ResumeFrom); its seed is kept when Seed is 0.
    The cache is not read then. Errors: ScriptMutationResumeInvalid.
    #>
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$ConfigPath,[AllowEmptyCollection()][string[]]$Target=@(),
        [ValidateRange(0,64)][int]$Workers=0,[ValidateRange(0,2147483647)][int]$Seed=0,[switch]$Headless,[string]$RunDirectory,
        [ValidateRange(60,86400)][int]$TimeoutSeconds=3600,[switch]$Offline,[string]$CacheDirectory,[switch]$NoCache,[switch]$RefreshCache,[string]$ToolsDirectory,[switch]$NoDefenderExclusion,[switch]$AllowElevationPrompt,[string]$Resume
    )
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.ProviderPath)
    $ConfigPath=[IO.Path]::GetFullPath($ConfigPath,$PWD.ProviderPath)
    $config=Read-QuietScriptMutationConfig -Path $ConfigPath -WorkspaceRoot $WorkspaceRoot
    $modules=@(Select-QuietScriptMutationModules -Config $config -Name $Target)
    if($RefreshCache -and ($NoCache -or ![string]::IsNullOrWhiteSpace($Resume))){throw 'ScriptMutationCacheOptionsConflict'}
    $resumeFrom=''
    if(![string]::IsNullOrWhiteSpace($Resume)){
        $resumeRoot=[IO.Path]::GetFullPath($Resume,$PWD.ProviderPath)
        $resumeFrom=[IO.Path]::Combine($resumeRoot,'report.json')
        if(![IO.File]::Exists($resumeFrom)){throw "ScriptMutationResumeInvalid: $resumeRoot"}
        $previous=[IO.Path]::Combine($resumeRoot,'request.json')
        if($Seed -eq 0 -and [IO.File]::Exists($previous)){$Seed=[int](Get-Content -LiteralPath $previous -Raw -Encoding utf8|ConvertFrom-Json).Seed}
    }
    if($Seed -eq 0){$Seed=Get-QuietScriptsMutationRandom -Minimum 1 -Maximum ([int]::MaxValue)}
    $Workers=Resolve-QuietScriptsMutationWorkers -Workers $Workers
    $windows=Test-QuietScriptsMutationWindowsHost
    if(!$Headless -and !$windows){throw 'Use the Windows host launcher for a visible local monitor; Headless is reserved for CI.'}
    $toolArguments=@{WorkspaceRoot=$WorkspaceRoot;Tool=@('pester','psmutant');Offline=$Offline}
    if(![string]::IsNullOrWhiteSpace($ToolsDirectory)){$toolArguments.OutputDirectory=[IO.Path]::GetFullPath($ToolsDirectory,$PWD.ProviderPath)}
    $tools=Initialize-QuietTestTools @toolArguments
    if([string]::IsNullOrWhiteSpace($RunDirectory)){$RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'scripts-mutation'),([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString().Remove(6)))}
    # Against the PowerShell location, not the process directory, as Invoke-ScriptsTests.psm1 does and for its reason.
    $RunDirectory=[IO.Path]::GetFullPath($RunDirectory,$PWD.ProviderPath)
    if([IO.Directory]::Exists($RunDirectory) -or [IO.File]::Exists($RunDirectory)){throw 'TestRunDirectoryExists'}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    $temporary=Get-QuietScriptsMutationTemporaryDirectory -RunDirectory $RunDirectory -Windows $windows
    [void][IO.Directory]::CreateDirectory($temporary)
    $reportPath=[IO.Path]::Combine($RunDirectory,'report.json')
    $selection=(@($modules.Path) -join "`n")
    # A resumed run continues its own partial report and never reads the cache.
    $cache=if($NoCache -or $resumeFrom){''}else{
        $root=if([string]::IsNullOrWhiteSpace($CacheDirectory)){[IO.Path]::Combine($WorkspaceRoot,'.cache','script-mutation')}else{[IO.Path]::GetFullPath($CacheDirectory,$PWD.ProviderPath)}
        # One slot per selection, so a run of one module does not evict the report of a batch.
        [IO.Path]::Combine($root,[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($selection))).Substring(0,16).ToLowerInvariant())
    }
    $fingerprints=[ordered]@{Selection=$selection;Inputs=[ordered]@{}}
    foreach($module in $modules){$fingerprints.Inputs[$module.Path]=Get-QuietScriptMutationInputsFingerprint -WorkspaceRoot $WorkspaceRoot -Inputs $module.Inputs}
    # PSMutant records the keys that let a later run reuse a verdict only in an incremental run, so a cached run always is one.
    $incremental=[bool]$cache
    $cacheState=if(!$cache){'off'}elseif($RefreshCache){'refresh'}else{'empty'}
    $restoredHash=''
    if($cache -and !$RefreshCache){
        $cachedReport=[IO.Path]::Combine($cache,'report.json');$cachedInputs=[IO.Path]::Combine($cache,'inputs.json')
        if([IO.File]::Exists($cachedReport) -and [IO.File]::Exists($cachedInputs)){
            # PSMutant's key covers the file, its tests and the scripts they run, not the files that _inputs names:
            # a change there drops the previous report of the selection.
            # Two levels, the default depth of ConvertTo-Json: the selection and the fingerprint of each module.
            $saved=ConvertTo-Json -InputObject (Get-Content -LiteralPath $cachedInputs -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable) -Compress
            if($saved -ceq (ConvertTo-Json -InputObject $fingerprints -Compress)){[IO.File]::Copy($cachedReport,$reportPath);$cacheState='restored';$restoredHash=(Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash}
            else{$cacheState='stale';Write-Host 'Mutation cache: an _inputs file changed since the previous report; every mutant runs'}
        }
    }
    $runConfigPath=[IO.Path]::Combine($RunDirectory,'psmutant.config.json')
    Write-WorkspaceJson $runConfigPath (New-QuietScriptMutationRunConfig -Config $config -Modules $modules -ReportPath $reportPath -Workers $Workers -TimeoutSeconds $TimeoutSeconds)
    $request=[ordered]@{
        WorkspaceRoot=$WorkspaceRoot;RunDirectory=$RunDirectory;TempDirectory=$temporary;Seed=$Seed;ConfigPath=$runConfigPath
        PesterModulePath=$tools.PesterModulePath;PSMutantModulePath=$tools.PSMutantModulePath;Incremental=$incremental;ResumeFrom=$resumeFrom;Modules=[string[]]@($modules.Name)
    }
    $requestPath=[IO.Path]::Combine($RunDirectory,'request.json')
    Write-WorkspaceJson $requestPath $request
    Write-Host ("Scripts mutation: modules=$(@($modules.Name) -join ',') workers=$Workers seed=$Seed cache=$cacheState run=$RunDirectory")
    $exclusion=$null
    if(!$NoDefenderExclusion -and $windows){
        # A campaign asks for elevation only when told to: an unelevated one without the switch goes without the exclusion.
        $reason=if($AllowElevationPrompt){'needs Microsoft Defender and its PowerShell cmdlets'}else{'needs an elevated session, or -AllowElevationPrompt'}
        try{$exclusion=Enter-QuietDefenderTemporaryExclusion -Path $temporary -StaleRoot ([IO.Path]::GetDirectoryName($RunDirectory)) -AllowElevationPrompt:$AllowElevationPrompt -Confirm:$false}
        catch{$reason=$_.Exception.Message}
        Write-Host $(if($exclusion){"Defender exclusion: $temporary until the campaign ends (elevated guardian)"}else{"Defender exclusion: not applied ($reason)"})
    }
    # Whatever the outcome, the temporary directory is deleted while still excluded, then the exclusion is removed.
    # The worker starts with it as its temporary directory: on Unix, .NET reads the directory of its pipe sockets from
    # TMPDIR once, when the process starts, so a TMPDIR changed later sends PSMutant's runspaces to another directory
    # than the one its workers listen in.
    $inherited=[ordered]@{}
    foreach($name in 'TEMP','TMP','TMPDIR'){$inherited[$name]=[Environment]::GetEnvironmentVariable($name);[Environment]::SetEnvironmentVariable($name,$temporary)}
    try{
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsMutation.psm1')) -WorkerFunction Invoke-QuietScriptsMutationWorker -RequestPath $requestPath -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -Headless:$Headless -TimeoutSeconds ($TimeoutSeconds+600)
    }finally{
        # PowerShell passes $null to a string argument as an empty string, which would leave an empty variable behind.
        foreach($name in @($inherited.Keys)){[Environment]::SetEnvironmentVariable($name,$(if($null -eq $inherited[$name]){[NullString]::Value}else{$inherited[$name]}))}
        try{Remove-QuietScriptsTemporaryDirectory -Path $temporary}catch{Write-Host ('Temporary directory: removal failed ('+$_.Exception.Message+'); delete '+$temporary)}
        if($exclusion){
            try{Exit-QuietDefenderTemporaryExclusion -Exclusion $exclusion -Confirm:$false;Write-Host 'Defender exclusion: removed'}
            catch{Write-Host ('Defender exclusion: removal failed ('+$_.Exception.Message+'); the next run removes it')}
        }
    }
    $state=[string]$summary.State.State
    $report=if([IO.File]::Exists($reportPath)){Get-Content -LiteralPath $reportPath -Raw -Encoding utf8|ConvertFrom-Json}else{$null}
    # A run that stops before PSMutant writes its report leaves the restored previous one in place: never judge it.
    if($report -and $restoredHash -and (Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash -ceq $restoredHash){
        $report=$null
        Write-Host 'Mutation report: PSMutant wrote none; the previous report restored from the cache is not judged'
    }
    $journalPath=[IO.Path]::Combine($RunDirectory,'mutants.jsonl')
    $outcome=if($null -eq $report -and [IO.File]::Exists($journalPath)){
        Get-QuietScriptsMutationJournalOutcome -Journal ([IO.File]::ReadAllLines($journalPath)) -Modules $modules -WorkspaceRoot $WorkspaceRoot
    }else{Get-QuietScriptsMutationOutcome -Report $report -Modules $modules -WorkspaceRoot $WorkspaceRoot}
    $markdownPath=[IO.Path]::Combine($RunDirectory,'report.md')
    [IO.File]::WriteAllText($markdownPath,(ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State $state),[Text.UTF8Encoding]::new($false))
    # Only a complete report seeds the next run: a Partial one holds counts without verdicts.
    $complete=$report -and !$report.PSObject.Properties['mode']?.Value -and $state -cin @('Success','Failed')
    if($cache -and $complete){
        [void][IO.Directory]::CreateDirectory($cache)
        [IO.File]::Copy($reportPath,[IO.Path]::Combine($cache,'report.json'),$true)
        Write-WorkspaceJson ([IO.Path]::Combine($cache,'inputs.json')) $fingerprints
    }
    foreach($file in $outcome.Files){Write-Host ('Mutation score: {0} {1} mutants={2} killed={3} timeout={4} survived={5}' -f $file.Name,(Format-QuietScriptsMutationScore $file.Score -Partial:($null -ne $outcome.Expected)),$file.Total,$file.Killed,$file.TimedOut,$file.Survived)}
    foreach($survivor in $outcome.Survivors){Write-Host ('Survivor: {0}:{1} {2} {3}' -f $survivor.File,$survivor.Line,$survivor.Operator,$survivor.Description)}
    if($outcome.Uncovered){Write-Host "Not covered: $($outcome.Uncovered) mutants on lines that the tests of their module never run, or on a param() line alone"}
    if($outcome.Equivalent){Write-Host "Declared equivalent: $($outcome.Equivalent) surviving mutants, each with a written proof, are not counted"}
    if($outcome.Reused){Write-Host "Reused: $($outcome.Reused) verdicts of files whose key did not change"}
    foreach($reason in $outcome.Reasons){Write-Host "Mutation gate: $reason"}
    $passed=$outcome.Passed -and $state -ceq 'Success'
    # The judged outcome of the run: what the CI completeness check and the campaign report read.
    $resultPath=[IO.Path]::Combine($RunDirectory,'result.json')
    $result=[ordered]@{SchemaVersion=1;State=$state;Seed=$Seed;Modules=[string[]]@($modules.Name);Passed=$passed}
    foreach($name in 'Reasons','Score','Total','Killed','Survived','TimedOut','Uncovered','Equivalent','Reused','Files','Survivors','Expected'){$result[$name]=$outcome.$name}
    Write-WorkspaceJson $resultPath $result
    [pscustomobject][ordered]@{
        State=$state;Passed=$passed;Seed=$Seed;RunDirectory=$RunDirectory;Report=$reportPath;Markdown=$markdownPath;Result=$resultPath
        Score=$outcome.Score;Uncovered=$outcome.Uncovered;Reused=$outcome.Reused;Cache=$cacheState;Files=$outcome.Files;ExitCode=$(if($passed){0}else{1})
    }
}

function ConvertFrom-QuietScriptsMutationProgress {
    <#
    .SYNOPSIS
    Reads one PSMutant progress line as the verdict of one mutant, or returns nothing for any other line.
    .DESCRIPTION
    PSMutant prints a line per finished mutant, in candidate order: "[index/total]", then x for a killed mutant (a
    timeout included), . for a survivor, ! for a mutant that does not compile or does not load, then the name of the
    file, the line and the description of the mutation. The record holds Index, Total, Verdict (Killed, Survived or
    Error), File, Line and Description.
    .PARAMETER Text
    One line of PSMutant's output.
    #>
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param([AllowEmptyString()][string]$Text)
    if($Text -cnotmatch '\A\s*\[(?<index>\d+)/(?<total>\d+)\] (?<mark>[x.!]) (?<file>[^:]+):(?<line>\d+) (?<description>.*)\z'){return}
    $verdict=switch -CaseSensitive ($Matches['mark']){'x'{'Killed'}'.'{'Survived'}default{'Error'}}
    [ordered]@{Index=[int]$Matches['index'];Total=[int]$Matches['total'];Verdict=$verdict;File=$Matches['file'];Line=[int]$Matches['line'];Description=$Matches['description']}
}

function Add-QuietScriptsMutationProgress {
    <#
    .SYNOPSIS
    Counts one PSMutant progress line into the run status, journals its verdict and says whether the line was one.
    .DESCRIPTION
    The verdict (ConvertFrom-QuietScriptsMutationProgress) adds one to Killed, Survived or Errors; the total becomes
    the expected count, and Passed and Failed follow Killed and Survived. Its record is appended to the journal as one
    JSON line, written whole as it comes, so a worker stopped at any moment keeps every verdict before it.
    .PARAMETER Status
    Run status, with a Counters dictionary.
    .PARAMETER Text
    One line of PSMutant's output.
    .PARAMETER JournalPath
    The run's mutants.jsonl.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][Collections.IDictionary]$Status,[AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$JournalPath)
    $record=ConvertFrom-QuietScriptsMutationProgress -Text $Text
    if($null -eq $record){return $false}
    [IO.File]::AppendAllText($JournalPath,(ConvertTo-Json -InputObject $record -Compress)+"`n")
    $name=@{Killed='Killed';Survived='Survived';Error='Errors'}[$record.Verdict]
    $Status.Counters[$name]=[int]$Status.Counters[$name]+1
    $Status.Passed=[int]$Status.Counters.Killed;$Status.Failed=[int]$Status.Counters.Survived
    $Status.Expected=$record.Total;$Status.ExpectedPartial=$false
    return $true
}

function Invoke-QuietScriptsMutationWorker {
    <#
    .SYNOPSIS
    Worker body: imports the pinned Pester and PSMutant, runs Invoke-PSMutation, then records its state.
    .DESCRIPTION
    TEMP, TMP and TMPDIR point into the run's temporary directory, so PSMutant's sandboxes, its worker processes and
    every TestDrive stay there. QUIETLY_SCRIPTS_ROOT is cleared, so the tests resolve scripts/ next to themselves, in
    the sandbox; QUIETLY_WORKSPACE_ROOT keeps the repository for the other files they read. State is Success when
    PSMutant's exit code is 0, Failed otherwise, and Crash when it throws (a refused configuration, a red baseline).
    PSMutant's host lines are written again as they come, and each progress line rewrites status.json with the live
    Killed, Survived and Errors counters and appends its verdict to mutants.jsonl (Add-QuietScriptsMutationProgress), so
    the monitor follows the campaign and a stopped run keeps what it judged.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsMutation.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $PSStyle.OutputRendering='PlainText'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $statusPath=[IO.Path]::Combine($request.RunDirectory,'status.json');$summaryPath=[IO.Path]::Combine($request.RunDirectory,'summary.json')
    $journalPath=[IO.Path]::Combine($request.RunDirectory,'mutants.jsonl')
    $status=[ordered]@{
        Project='Quietly.Scripts.Mutation';Task=('Script mutation ('+(@($request.Modules) -join ', ')+')')
        Workspace=$request.WorkspaceRoot;ProjectDirectory=[IO.Path]::Combine($request.WorkspaceRoot,'scripts');Platform=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');ProcessId=$PID;Passed=0;Failed=0;Expected=$null;ExpectedPartial=$true;Counters=[ordered]@{Killed=0;Survived=0;Errors=0};State='Running';Case='PSMutant';Error=$null;FinishedUtc=$null
    }
    Write-WorkspaceJson $statusPath $status
    try{
        [void][IO.Directory]::CreateDirectory([string]$request.TempDirectory)
        foreach($name in 'TEMP','TMP','TMPDIR'){[Environment]::SetEnvironmentVariable($name,[string]$request.TempDirectory)}
        [Environment]::SetEnvironmentVariable('QUIETLY_SCRIPTS_ROOT',$null)
        $env:QUIETLY_WORKSPACE_ROOT=$request.WorkspaceRoot
        $env:QUIETLY_TEST_SEED=[string]$request.Seed
        # PSMutant runs the Pester already loaded, by path, in its workers too.
        Import-Module ([string]$request.PesterModulePath) -Force -Global -DisableNameChecking -ErrorAction Stop
        Import-Module ([string]$request.PSMutantModulePath) -Force -Global -DisableNameChecking -ErrorAction Stop
        $arguments=@{ConfigFile=[string]$request.ConfigPath;SourceRoot=[string]$request.WorkspaceRoot}
        if($request.Incremental){$arguments.Incremental=$true}
        if($request.ResumeFrom){$arguments.ResumeFrom=[string]$request.ResumeFrom}
        # The host lines come through the pipeline to be counted; written again, they still reach the worker log.
        $result=@(Invoke-PSMutation @arguments 6>&1|ForEach-Object {
            if($_ -is [Management.Automation.InformationRecord]){
                if($_.Tags -notcontains 'PSHOST'){Write-Information -MessageData $_.MessageData -Tags $_.Tags;return}
                # PowerShell reserves the PS tags: only Write-Host tags a record PSHOST, always with a HostInformationMessage.
                $message=$_.MessageData.Message
                Write-Host $message -NoNewline:([bool]$_.MessageData.NoNewLine)
                if(Add-QuietScriptsMutationProgress -Status $status -Text $message -JournalPath $journalPath){Write-WorkspaceJson $statusPath $status}
            }elseif($_ -is [pscustomobject] -and $_.PSObject.Properties['ExitCode']){$_}
        })|Select-Object -Last 1
        if($null -eq $result){throw 'ScriptMutationNoResult'}
        $status.Passed=[int]$result.Killed;$status.Failed=[int]$result.Survived
        # PSMutant's totals also hold the verdicts it reused; only the errors come from the live count.
        $status.Counters=[ordered]@{Killed=[int]$result.Killed;Survived=[int]$result.Survived;Errors=[int]$status.Counters.Errors}
        if($status.ExpectedPartial){$status.Expected=[int]$result.Total;$status.ExpectedPartial=$false}
        $status.State=if([int]$result.ExitCode -eq 0){'Success'}else{'Failed'}
        # PSMutant-Equivalent: -ceq -> -eq: The preceding expression assigns only the literals Success or Failed to this status.
        if($status.State -ceq 'Failed'){$status.Error=[string]$result.FailureReason}
    }catch{
        $status.State='Crash';$status.Error=$_.Exception.Message
    }
    $status.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    Write-WorkspaceJson $statusPath $status
    Write-WorkspaceJson $summaryPath @{State=$status}
}

Export-ModuleMember -Function Invoke-QuietScriptInvokeScriptsMutation, Invoke-QuietScriptsMutationWorker, Resolve-QuietScriptsMutationWorkers
