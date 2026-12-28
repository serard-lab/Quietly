#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietContainerScriptsTestsImage {
    <#
    .SYNOPSIS
    Names the official .NET SDK Alpine image whose SDK is the exact version pinned by global.json.
    .PARAMETER WorkspaceRoot
    Checkout whose global.json pins the SDK.
    .PARAMETER AlpineVersion
    Alpine release of the image tag, such as 3.24.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[ValidatePattern('\A\d+\.\d+\z')][string]$AlpineVersion='3.24')
    $globalJson=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'global.json')) -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $version=[string]$(if($globalJson -is [Collections.IDictionary] -and $globalJson['sdk'] -is [Collections.IDictionary]){$globalJson['sdk']['version']})
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern holds digits and dots only, which have no case.
    if($version -cnotmatch '\A\d+\.\d+\.\d+\z'){throw 'ContainerScriptsTestsSdkVersionInvalid'}
    'mcr.microsoft.com/dotnet/sdk:'+$version+'-alpine'+$AlpineVersion
}

function Get-QuietContainerScriptsTestsArguments {
    <#
    .SYNOPSIS
    Builds the guest Invoke-ScriptsTests argument vector: headless, offline tools, one guest run directory.
    .PARAMETER Kind
    Unit, Integration or All.
    .PARAMETER Path
    Test files or directories relative to test/scripts; any selection makes the run partial.
    .PARAMETER Seed
    Property and fuzz seed; 0 lets the guest generate and record one.
    .PARAMETER CoveragePlan
    Optional CI plan of previously measured coverage groups. Requires a coverage run.
    .PARAMETER Coverage
    Measures coverage against test/scripts/coverage.targets.psd1 and enforces its threshold.
    .PARAMETER ThrottleLimit
    Guest worker processes run at once; 0 uses every guest processor but two.
    .PARAMETER TimeoutSeconds
    Guest worker deadline.
    .PARAMETER GuestRunDirectory
    Absolute guest path of the new run directory.
    #>
    param([ValidateSet('Unit','Integration','All')][string]$Kind='All',[AllowEmptyCollection()][string[]]$Path=@(),[ValidateRange(0,2147483647)][int]$Seed=0,[string]$CoveragePlan,[switch]$Coverage,[ValidateRange(1,7200)][int]$TimeoutSeconds=1800,[Parameter(Mandatory)][ValidatePattern('\A/[A-Za-z0-9_./-]+\z')][string]$GuestRunDirectory,[ValidateRange(0,64)][int]$ThrottleLimit=0)
    foreach($item in $Path){
        # PSMutant-Equivalent: -cnotmatch -> -notmatch: the classes list both cases of every letter, so ignoring case accepts the same paths.
        if($item -cnotmatch '\A[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*\z' -or $item.Split('/') -contains '..'){throw 'ContainerScriptsTestsPathInvalid'}
    }
    # pwsh -File cannot bind several values to one array parameter: the guest runs a command, whose literals the path
    # pattern above keeps free of quotes. The guest runs where it is: .container.yaml never sends it to a nested container.
    $command="& '/workspace/scripts/Invoke-ScriptsTests.ps1' -Headless -Offline -Location host -Kind $Kind -RunDirectory '$GuestRunDirectory' -TimeoutSeconds $TimeoutSeconds"
    if($Path.Count){$command+=' -Path '+(@($Path|ForEach-Object {"'$_'"}) -join ',')}
    if($Seed){$command+=' -Seed '+$Seed}
    if($Coverage){$command+=' -Coverage'}
    if($CoveragePlan){$command+=" -CoveragePlan '/workspace/artifacts/coverage-plan.json'"}
    if($ThrottleLimit){$command+=' -ThrottleLimit '+$ThrottleLimit}
    ,[string[]]@('-NoProfile','-Command',$command)
}

function Get-QuietContainerScriptsTestsPrepareCommand {
    <#
    .SYNOPSIS
    Returns the root guest step that brings the image near the hosted runner and unpacks the snapshot for user runner.
    .DESCRIPTION
    It installs the system SQLite library that the product needs and the hosted runner provides, and creates the
    non-root user runner (uid 1001, as on GitHub). It makes the snapshot a Git checkout owned by runner. The copy
    leaves /workspace owned by the host user, so Git, run as root here, would refuse it as dubious ownership: the
    shell's environment trusts /workspace for these root commands only, without writing any Git configuration. The SDK image
    ships PowerShell as a .NET tool whose $PSHOME/pwsh launcher is built for glibc; on Alpine it cannot start, while the
    repository starts workers through $PSHOME/pwsh, so the step links it to the image's musl launcher. Every file of the
    snapshot is added by name with force, so a file the checkout tracks despite an ignore rule stays tracked.
    #>
    'set -eu; apk add --no-cache sqlite-libs >/dev/null; adduser -D -u 1001 runner; cd /workspace; export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/workspace; tar -xf source.tar; tar -tf source.tar | grep -v "/$" > /tmp/snapshot-files; rm source.tar; git init -q; git --literal-pathspecs add -f --pathspec-from-file=/tmp/snapshot-files; rm /tmp/snapshot-files; git -c gc.auto=0 -c maintenance.auto=false -c user.name=Quietly -c user.email=container@quietly.invalid commit -qm "Container source snapshot"; home=$(pwsh -NoProfile -Command ''$PSHOME''); "$home/pwsh" -Version >/dev/null 2>&1 || ln -sf "$(readlink -f "$(command -v pwsh)")" "$home/pwsh"; "$home/pwsh" -Version; chown -R runner:runner /workspace'
}

function Invoke-QuietContainerScriptsTestsProcess {
    <#
    .SYNOPSIS
    Runs one native command and keeps its outcome, exit code, duration and its last output lines.
    .PARAMETER FilePath
    Native executable: the container engine or git.
    .PARAMETER Arguments
    Exact argument vector.
    .PARAMETER WorkingDirectory
    Directory the command runs in.
    .PARAMETER TimeoutSeconds
    Deadline of the command.
    .PARAMETER Stream
    Writes each output line to the host as it arrives, for the guest steps' own progress reports.
    .PARAMETER OnLine
    Called with each output line as it arrives, after the host write.
    #>
    param([Parameter(Mandatory)][string]$FilePath,[Parameter(Mandatory)][string[]]$Arguments,[Parameter(Mandatory)][string]$WorkingDirectory,[ValidateRange(1,7200)][int]$TimeoutSeconds=120,[switch]$Stream,[scriptblock]$OnLine)
    $buffer=@{Lines=[Collections.Generic.Queue[string]]::new();Stream=[bool]$Stream;OnLine=$OnLine}
    $result=Invoke-CiProcess -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds -State $buffer -OnOutput {param($processEvent,$data)
        if($data.Stream){Write-Host $processEvent.Text}
        if($data.OnLine){$null=& $data.OnLine $processEvent.Text}
        if($data.Lines.Count -ge 40){$null=$data.Lines.Dequeue()}
        $data.Lines.Enqueue($processEvent.Text)}
    [pscustomobject]@{Command=(@($FilePath)+$Arguments)-join ' ';Outcome=$result.Outcome;ExitCode=$result.ExitCode;ElapsedMs=$result.ElapsedMs;Lines=$buffer.Lines.ToArray()}
}

function Get-QuietContainerScriptsTestsImageIdentity {
    <#
    .SYNOPSIS
    Resolves a local image to its immutable ID, operating system and architecture, pulling it only on request.
    .PARAMETER Engine
    Container engine: podman or docker.
    .PARAMETER Image
    Image reference.
    .PARAMETER WorkingDirectory
    Directory the engine runs in.
    .PARAMETER Pull
    Pulls a missing image instead of failing with ContainerScriptsTestsImageMissing.
    #>
    param([Parameter(Mandatory)][string]$Engine,[Parameter(Mandatory)][string]$Image,[Parameter(Mandatory)][string]$WorkingDirectory,[switch]$Pull)
    $inspect={Invoke-QuietContainerScriptsTestsProcess -FilePath $Engine -Arguments @('image','inspect','--format','{{.Id}} {{.Os}} {{.Architecture}}',$Image) -WorkingDirectory $WorkingDirectory -TimeoutSeconds 30}
    $found=& $inspect
    if($found.Outcome -ne 'Success'){
        if(!$Pull){throw ('ContainerScriptsTestsImageMissing: '+$Image)}
        $pulled=Invoke-QuietContainerScriptsTestsProcess -FilePath $Engine -Arguments @('pull',$Image) -WorkingDirectory $WorkingDirectory -TimeoutSeconds 1800
        if($pulled.Outcome -ne 'Success'){throw ('ContainerScriptsTestsImagePullFailed: '+$Image)}
        $found=& $inspect
        if($found.Outcome -ne 'Success'){throw ('ContainerScriptsTestsImageMissing: '+$Image)}
    }
    $fields=(($found.Lines -join ' ').Trim()) -split '\s+'
    if($fields.Count -ne 3 -or $fields[0] -cnotmatch '\A(sha256:)?[a-f0-9]{64}\z' -or $fields[1] -cne 'linux'){throw 'ContainerScriptsTestsImageIdentityInvalid'}
    [pscustomobject]@{Reference=$Image;Id=$fields[0];Os=$fields[1];Architecture=$fields[2]}
}

function New-QuietContainerScriptsTestsStage {
    <#
    .SYNOPSIS
    Writes a Git snapshot of the working tree, new and changed files included, and the pinned test tool archives.
    .DESCRIPTION
    A private copy of the checkout's index receives git add -A, and git write-tree records it as a tree: the checkout's
    own index, stash list and history are untouched. The snapshot holds every tracked file and every new file that is
    not ignored, so .env and caches stay out. The archive keeps the line endings Git stores (core.autocrlf=false), as on a Linux checkout.
    .PARAMETER WorkspaceRoot
    Source checkout.
    .PARAMETER Destination
    New staging directory.
    .PARAMETER BuildArtifactDirectory
    Directory of a shared CI build archive (build.zip and receipt.json). Both files go to artifacts/ci-build of the
    stage, and the result names the checkout's HEAD commit, the revision the guest requires of that archive.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Destination,[string]$BuildArtifactDirectory)
    if(!$PSCmdlet.ShouldProcess($Destination)){return}
    $toolsRoot=[IO.Path]::Combine($WorkspaceRoot,'.cache','test-tools')
    $archives=@(if(Test-Path -LiteralPath $toolsRoot -PathType Container){Get-ChildItem -LiteralPath $toolsRoot -Recurse -File -Filter '*.nupkg'})
    if(!$archives.Count){throw 'ContainerScriptsTestToolsMissing'}
    $buildFiles=@(if($BuildArtifactDirectory){foreach($name in 'build.zip','receipt.json'){
        $file=[IO.Path]::Combine($BuildArtifactDirectory,$name)
        if(![IO.File]::Exists($file)){throw ('ContainerScriptsTestsBuildArtifactMissing: '+$name)}
        $file
    }})
    [void][IO.Directory]::CreateDirectory($Destination)
    # Git also reports line-ending conversions on the same streams: only a line that is an object ID counts.
    $objectId={param($Record)
        $ids=@($Record.Lines|ForEach-Object {$_.Trim()}|Where-Object {$_ -cmatch '\A[a-f0-9]{40}([a-f0-9]{24})?\z'})
        if($Record.Outcome -ne 'Success' -or $ids.Count -ne 1){throw 'ContainerScriptsTestsSnapshotFailed'}
        # One ID exactly: the list unrolls to it.
        $ids}
    $headTree=& $objectId (Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('rev-parse','HEAD^{tree}') -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 30)
    $revision=if($buildFiles.Count){& $objectId (Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('rev-parse','HEAD') -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 30)}
    $index=[IO.Path]::Combine([IO.Path]::GetFullPath($Destination,$PWD.Path),'snapshot.index')
    # Start from a copy of the checkout's index: a tracked file that an ignore rule also matches stays in the snapshot.
    $indexPath=Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('rev-parse','--path-format=absolute','--git-path','index') -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 30
    $checkoutIndex="$($indexPath.Lines|Select-Object -Last 1)".Trim()
    if($indexPath.Outcome -ne 'Success' -or !$checkoutIndex){throw 'ContainerScriptsTestsSnapshotFailed'}
    if(Test-Path -LiteralPath $checkoutIndex -PathType Leaf){Copy-Item -LiteralPath $checkoutIndex -Destination $index}
    $previousIndex=$env:GIT_INDEX_FILE
    try{
        $env:GIT_INDEX_FILE=$index
        $added=Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('add','-A') -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 300
        if($added.Outcome -ne 'Success'){throw 'ContainerScriptsTestsSnapshotFailed'}
        $tree=& $objectId (Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('write-tree') -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 60)
    }finally{
        $env:GIT_INDEX_FILE=$previousIndex
        [IO.File]::Delete($index)
    }
    $archive=[IO.Path]::Combine($Destination,'source.tar')
    $written=Invoke-QuietContainerScriptsTestsProcess -FilePath git -Arguments @('-c','core.autocrlf=false','archive','--format=tar','-o',$archive,$tree) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 300
    if($written.Outcome -ne 'Success'){throw 'ContainerScriptsTestsSnapshotFailed'}
    foreach($file in $archives){
        $target=[IO.Path]::Combine($Destination,'.cache','test-tools',[IO.Path]::GetRelativePath($toolsRoot,$file.FullName))
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath $file.FullName -Destination $target
    }
    if($buildFiles.Count){
        $builds=[IO.Path]::Combine($Destination,'artifacts','ci-build')
        [void][IO.Directory]::CreateDirectory($builds)
        foreach($file in $buildFiles){Copy-Item -LiteralPath $file -Destination $builds}
    }
    # PSMutant-Equivalent: -cne -> -ne: both IDs passed the lower-case hexadecimal check above, so they never differ by case alone.
    [pscustomobject]@{HeadTree=$headTree;Snapshot=$tree;Dirty=($tree -cne $headTree);ToolArchives=$archives.Count;Revision=$revision}
}

function Read-QuietContainerScriptsTestsReport {
    <#
    .SYNOPSIS
    Reads the guest Invoke-ScriptsTests report; a missing or unreadable report is a Crash, never a success.
    .PARAMETER Path
    Host copy of the guest report.json.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if(!(Test-Path -LiteralPath $Path -PathType Leaf)){return [pscustomobject]@{State='Crash';Error='ContainerScriptsTestsReportMissing';Passed=$null;Failed=$null;Skipped=$null;Partial=$null;Seed=$null;Coverage=$null}}
    $report=Get-Content -LiteralPath $Path -Raw -Encoding utf8|ConvertFrom-Json
    # A report may omit any field: strict mode refuses an absent member, so fields are read by name.
    $field={param($Value,[string]$Name) if($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    $measured=& $field $report 'Coverage'
    $coverage=if($measured){[pscustomobject]@{Percent=(& $field $measured 'Percent');Target=(& $field $measured 'Target');Met=(& $field $measured 'Met')}}
    [pscustomobject]@{State=[string](& $field $report 'State');Error=$null;Passed=(& $field $report 'Passed');Failed=(& $field $report 'Failed');Skipped=(& $field $report 'Skipped');Partial=(& $field $report 'Partial');Seed=(& $field $report 'Seed');Coverage=$coverage}
}

function Test-QuietContainerScriptsTestsStatusDue {
    <#
    .SYNOPSIS
    Tells whether the guest status is read again: two seconds at least after its last read.
    .PARAMETER SecondsSinceRead
    Seconds elapsed since the last read; infinity before the first one.
    #>
    param([Parameter(Mandatory)][double]$SecondsSinceRead)
    $SecondsSinceRead -ge 2
}

function Invoke-QuietContainerScriptsTests {
    <#
    .SYNOPSIS
    Runs the script tests of a Git snapshot of the checkout in a disposable Alpine .NET SDK container.
    .DESCRIPTION
    Stages the snapshot and the pinned test tool archives, creates one owned container, then runs one guest process
    per step: prepare, Initialize-TestTools -Offline, Build-Workspace -Suite Git, Invoke-ScriptsTests -Headless.
    With a shared CI build, the guest installs that archive (Sync-CiBuildArtifact -Mode Import) and verifies it
    (Build-Workspace -Suite Git -RequireVerifiedBuild) instead of compiling. The guest has network access for the
    NuGet restore of the build. The guest run directory is copied back and the
    container is removed in every case. Success requires the guest report to say Success.
    The run directory holds a status.json that Watch-Tests.ps1 reads: Case names the running step, then, while the
    tests run, the guest status (Passed, Failed, Expected, ExpectedPartial, Case, Counters) read again at most every two seconds
    as lines arrive; it ends in the run's state before summary.json is saved. Each line the build and test steps
    stream is appended to worker.stdout.log.
    .PARAMETER WorkspaceRoot
    Source checkout.
    .PARAMETER RunDirectory
    New host run directory; defaults under the container-scripts-tests report root.
    .PARAMETER Image
    Image reference; defaults to the SDK Alpine image of global.json.
    .PARAMETER ContainerRuntime
    podman or docker; empty reads the checkout .env, then prefers Podman.
    .PARAMETER Pull
    Pulls a missing image instead of failing.
    .PARAMETER Kind
    Unit, Integration or All.
    .PARAMETER Path
    Test files or directories relative to test/scripts; the run becomes partial.
    .PARAMETER Seed
    Property and fuzz seed; 0 lets the guest generate one.
    .PARAMETER CoveragePlan
    Optional CI plan of previously measured coverage groups. Requires a coverage run.
    .PARAMETER Coverage
    Measures and enforces the coverage threshold.
    .PARAMETER SkipBuild
    Skips the resource restore and Build-Workspace; tests that drive the built engine then fail.
    .PARAMETER BuildArtifactDirectory
    Directory of the shared CI build archive of the checkout's HEAD commit (build.zip and receipt.json), staged for
    the guest to install instead of compiling. Refused with SkipBuild.
    .PARAMETER TimeoutSeconds
    Deadline of the guest test worker; the test step gets ten more minutes.
    .PARAMETER ThrottleLimit
    Guest worker processes run at once; 0 uses every guest processor but two.
    .PARAMETER Monitor
    Opens the visible Watch-Tests.ps1 monitor on the run directory once its status exists.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$RunDirectory,[string]$Image,[AllowEmptyString()][ValidateSet('','podman','docker')][string]$ContainerRuntime,[switch]$Pull,[ValidateSet('Unit','Integration','All')][string]$Kind='All',[AllowEmptyCollection()][string[]]$Path=@(),[ValidateRange(0,2147483647)][int]$Seed=0,[string]$CoveragePlan,[switch]$Coverage,[switch]$SkipBuild,[string]$BuildArtifactDirectory,[ValidateRange(1,6600)][int]$TimeoutSeconds=3600,[switch]$Monitor,[ValidateRange(0,64)][int]$ThrottleLimit=0)
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path)
    if($BuildArtifactDirectory -and $SkipBuild){throw 'ContainerScriptsTestsSkipBuildWithSharedBuild'}
    $sharedBuild=if($BuildArtifactDirectory){[IO.Path]::GetFullPath($BuildArtifactDirectory,$PWD.Path)}
    if(!$Image){$Image=Get-QuietContainerScriptsTestsImage -WorkspaceRoot $WorkspaceRoot}
    $guestRun='/workspace/artifacts/container-scripts-tests'
    $guestExport='/workspace/artifacts/container-scripts-export'
    $testArguments=Get-QuietContainerScriptsTestsArguments -Kind $Kind -Path $Path -Seed $Seed -CoveragePlan $CoveragePlan -Coverage:$Coverage -TimeoutSeconds $TimeoutSeconds -GuestRunDirectory $guestRun -ThrottleLimit $ThrottleLimit
    if(!$RunDirectory){$RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'container-scripts-tests'),[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString().Substring(0,8))}
    $RunDirectory=[IO.Path]::GetFullPath($RunDirectory,$PWD.Path)
    if(!$PSCmdlet.ShouldProcess($RunDirectory)){return}
    if(Test-Path -LiteralPath $RunDirectory){throw 'ContainerScriptsTestsRunExists'}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    $engine=Resolve-QuietVirtEngine -ContainerRuntime $ContainerRuntime -WorkspaceRoot $WorkspaceRoot
    $owner=[guid]::NewGuid().ToString('N');$name='quietly-scripts-'+$owner.Substring(0,12)
    $steps=[Collections.Generic.List[object]]::new()
    $summary=[ordered]@{State=$null;Error=$null;Engine=$engine;Container=$name;Image=$null;Source=$null;Kind=$Kind;Path=$Path;Partial=($Path.Count -gt 0);Coverage=[bool]$Coverage;SharedBuild=[bool]$sharedBuild;Report=$null;Steps=$steps;Cleanup='NotCreated';StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;RunDirectory=$RunDirectory}
    # The monitor's status: the container's steps, then the guest's counts; the streamed lines go to its log.
    $statusPath=[IO.Path]::Combine($RunDirectory,'status.json');$logPath=[IO.Path]::Combine($RunDirectory,'worker.stdout.log')
    $status=[ordered]@{
        Project='Quietly.Scripts.Tests';Task=('Script tests ('+$Kind+') in a container');Workspace=$WorkspaceRoot;ProjectDirectory=$guestRun
        Platform=('linux container ('+$engine+')');StartedUtc=$summary.StartedUtc;ProcessId=$PID;ContainerId=$name
        Passed=$null;Failed=$null;Expected=$null;ExpectedPartial=$true;State='Running';Case='Container step: Image';Error=$null;FinishedUtc=$null;Counters=$null
    }
    Write-WorkspaceJson $statusPath $status
    if($Monitor){$null=Start-QuietScriptsMonitor -RunDirectory $RunDirectory}
    $append={param([string]$Text)[IO.File]::AppendAllText($logPath,$Text+"`n")}
    # While the tests run, each line also reads the guest status again, at most every two seconds. The callback runs
    # under the step, whose $Name parameter hides the container name: it names the container through the summary.
    $clock=@{Read=$null}
    $follow={param([string]$Text)
        & $append $Text
        $sinceRead=if($clock.Read){$clock.Read.Elapsed.TotalSeconds}else{[double]::PositiveInfinity}
        if(!(Test-QuietContainerScriptsTestsStatusDue -SecondsSinceRead $sinceRead)){return}
        $clock.Read=[Diagnostics.Stopwatch]::StartNew()
        $read=Invoke-QuietContainerScriptsTestsProcess -FilePath $engine -Arguments @('exec',$summary.Container,'sh','-c',("tr -d '\n' < "+$guestRun+'/status.json')) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 30
        if($read.Outcome -ne 'Success'){return}
        # The status is printed on one line, the last one: a warning of the engine may come before it. A status the
        # guest is rewriting reads as damaged JSON, an empty one as nothing: the next line reads it again.
        # Under strict mode an empty read has no last line to index, and a field the guest has not written yet is no member.
        $text=[string]($read.Lines|Select-Object -Last 1)
        if(!($text|Test-Json -ErrorAction Ignore)){return}
        $guestStatus=$text|ConvertFrom-Json
        foreach($field in 'Passed','Failed','Expected','ExpectedPartial','Case','Counters'){$status[$field]=$guestStatus.PSObject.Properties[$field]?.Value}
        Write-WorkspaceJson $statusPath $status
    }
    $step={param([string]$Name,[string[]]$Arguments,[int]$Timeout,[switch]$Stream,[scriptblock]$OnLine)
        Write-Host ('Container step: '+$Name)
        $status.Case='Container step: '+$Name;Write-WorkspaceJson $statusPath $status
        $record=Invoke-QuietContainerScriptsTestsProcess -FilePath $engine -Arguments $Arguments -WorkingDirectory $WorkspaceRoot -TimeoutSeconds $Timeout -Stream:$Stream -OnLine $OnLine
        $steps.Add([pscustomobject]@{Name=$Name;Outcome=$record.Outcome;ExitCode=$record.ExitCode;ElapsedMs=$record.ElapsedMs;Lines=$record.Lines})
        $record}
    $created=$false
    try{
        $summary.Image=Get-QuietContainerScriptsTestsImageIdentity -Engine $engine -Image $Image -WorkingDirectory $WorkspaceRoot -Pull:$Pull
        $stage=[IO.Path]::Combine($RunDirectory,'stage')
        $stageOptions=@{WorkspaceRoot=$WorkspaceRoot;Destination=$stage}
        if($sharedBuild){$stageOptions.BuildArtifactDirectory=$sharedBuild}
        $summary.Source=New-QuietContainerScriptsTestsStage @stageOptions -Confirm:$false
        if($CoveragePlan){
            $inputRoot=[IO.Directory]::CreateDirectory([IO.Path]::Combine($stage,'artifacts'))
            Copy-Item -LiteralPath $CoveragePlan -Destination ([IO.Path]::Combine($inputRoot.FullName,'coverage-plan.json'))
        }
        if((& $step 'Create' @('create','--pull=never','--name',$name,'--label',('org.frenchexdev.quietly.owner='+$owner),'--init','--entrypoint','sleep',$summary.Image.Id,'infinity') 60).Outcome -ne 'Success'){throw 'ContainerScriptsTestsCreateFailed'}
        $created=$true
        if((& $step 'Copy source' @('cp',($stage.Replace([string][IO.Path]::DirectorySeparatorChar,'/')+'/.'),($name+':/workspace')) 600).Outcome -ne 'Success'){throw 'ContainerScriptsTestsCopyFailed'}
        if((& $step 'Start' @('start',$name) 60).Outcome -ne 'Success'){throw 'ContainerScriptsTestsStartFailed'}
        if((& $step 'Prepare' @('exec',$name,'sh','-c',(Get-QuietContainerScriptsTestsPrepareCommand)) 300).Outcome -ne 'Success'){throw 'ContainerScriptsTestsPrepareFailed'}
        if((& $step 'Test tools' @('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh','-NoProfile','-File','scripts/Initialize-TestTools.ps1','-Offline') 300).Outcome -ne 'Success'){throw 'ContainerScriptsTestsToolsFailed'}
        # As the hosted job, restore Core's pinned resources (native SQLite, tokenizers), which Git does not track, before the build.
        if(!$SkipBuild -and (& $step 'Resources' @('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh','-NoProfile','-File','scripts/Initialize-Workspace.ps1','-Restore') 900).Outcome -ne 'Success'){throw 'ContainerScriptsTestsResourcesFailed'}
        # A shared CI build is installed against the checkout revision, then verified against the snapshot's sources.
        if($sharedBuild -and (& $step 'Install build' @('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh','-NoProfile','-File','scripts/Sync-CiBuildArtifact.ps1','-Mode','Import','-Revision',$summary.Source.Revision) 600).Outcome -ne 'Success'){throw 'ContainerScriptsTestsBuildInstallFailed'}
        if($sharedBuild -and (& $step 'Verify build' @('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh','-NoProfile','-File','scripts/Build-Workspace.ps1','-Suite','Git','-RequireVerifiedBuild') 1800 -Stream -OnLine $append).Outcome -ne 'Success'){throw 'ContainerScriptsTestsBuildFailed'}
        if(!$SkipBuild -and !$sharedBuild -and (& $step 'Build' @('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh','-NoProfile','-File','scripts/Build-Workspace.ps1','-Suite','Git') 1800 -Stream -OnLine $append).Outcome -ne 'Success'){throw 'ContainerScriptsTestsBuildFailed'}
        $null=& $step 'Tests' (@('exec','--user','runner','--env','HOME=/home/runner','-w','/workspace',$name,'pwsh')+$testArguments) ($TimeoutSeconds+600) -Stream -OnLine $follow
        # The run directory's tmp holds runtime pipes that an engine copy cannot create on the host: export regular files only.
        if((& $step 'Export report' @('exec',$name,'sh','-c',('set -eu; mkdir -p '+$guestExport+'; cd '+$guestRun+'; find . -path ./tmp -prune -o -type f -print | tar -cf - -T - | tar -C '+$guestExport+' -xf -')) 120).Outcome -ne 'Success'){throw 'ContainerScriptsTestsReportCopyFailed'}
        if((& $step 'Copy report' @('cp',($name+':'+$guestExport),([IO.Path]::Combine($RunDirectory,'guest'))) 600).Outcome -ne 'Success'){throw 'ContainerScriptsTestsReportCopyFailed'}
        $summary.Report=Read-QuietContainerScriptsTestsReport -Path ([IO.Path]::Combine($RunDirectory,'guest','report.json'))
        $summary.State=$summary.Report.State
        $summary.Error=$summary.Report.Error
    }catch{
        $summary.State='Crash';$summary.Error=$_.ToString()
    }finally{
        if($created){
            $removed=Invoke-QuietContainerScriptsTestsProcess -FilePath $engine -Arguments @('rm','--force',$name) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 60
            $summary.Cleanup=if($removed.Outcome -eq 'Success'){'RemovedOwnedContainer'}else{'Unconfirmed: '+$name}
            if($removed.Outcome -ne 'Success' -and $summary.State -eq 'Success'){$summary.State='Failed';$summary.Error='ContainerScriptsTestsCleanupFailed'}
        }
        $stagePath=[IO.Path]::Combine($RunDirectory,'stage')
        if(Test-Path -LiteralPath $stagePath){Remove-Item -LiteralPath $stagePath -Recurse -Force}
        $summary.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
        # The terminal status comes before the summary: the monitor stops once both say the run ended.
        $status.State=$summary.State;$status.Error=$summary.Error;$status.FinishedUtc=$summary.FinishedUtc;$status.Case='Container: '+$summary.State
        if($null -ne $summary.Report -and $null -ne $summary.Report.Passed){
            $status.Passed=$summary.Report.Passed;$status.Failed=$summary.Report.Failed
            # The guest's columns, when it sent some, end with its report's counts.
            if($null -ne $status.Counters){$status.Counters.Passed=$summary.Report.Passed;$status.Counters.Failed=$summary.Report.Failed;$status.Counters.Skipped=$summary.Report.Skipped}
        }
        Write-WorkspaceJson $statusPath $status
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) $summary
    }
    [pscustomobject]$summary
}

Export-ModuleMember -Function 'Get-QuietContainerScriptsTestsImage','Get-QuietContainerScriptsTestsArguments','Get-QuietContainerScriptsTestsPrepareCommand','Invoke-QuietContainerScriptsTestsProcess','Get-QuietContainerScriptsTestsImageIdentity','New-QuietContainerScriptsTestsStage','Read-QuietContainerScriptsTestsReport','Invoke-QuietContainerScriptsTests'
