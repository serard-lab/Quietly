#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunToolCache.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunEncoding.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'EngineMutationTimes.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietEngineCaseModes {
    <#
    .SYNOPSIS
    Returns the four modes of the C# engine case runner and the runner arguments of each, in run order.
    .PARAMETER ModuleRoot
    Core module root (src/Core/src/Quietly) that holds the native SQLite library and YamlDotNet.
    .PARAMETER RuntimeIdentifier
    Runtime identifier of the native directory; the host's by default.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ModuleRoot,[ValidateNotNullOrEmpty()][string]$RuntimeIdentifier=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
    $native=[IO.Path]::Combine($ModuleRoot,'resources','runtime','runtimes',$RuntimeIdentifier,'native')
    $yaml=[IO.Path]::Combine($ModuleRoot,'resources','yaml','YamlDotNet.dll')
    [pscustomobject]@{Name='default';Arguments=[string[]]@($native)}
    [pscustomobject]@{Name='configuration';Arguments=[string[]]@($native,'--configuration-delivery-only',$yaml)}
    [pscustomobject]@{Name='recall';Arguments=[string[]]@('--recall-only')}
    [pscustomobject]@{Name='telemetry';Arguments=[string[]]@($native,'--telemetry-only')}
}

function ConvertTo-QuietEngineCommandLine {
    <#
    .SYNOPSIS
    Joins an argument vector into one command line that the .NET argument parser splits back into the same vector.
    .DESCRIPTION
    coverlet.console passes --targetargs as one string. An argument with a space, a tab or a double quote is quoted;
    backslashes before a quote are doubled, as the Windows and .NET rules require. An empty argument becomes "".
    .PARAMETER Arguments
    Exact argument vector.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)
    $parts=foreach($argument in $Arguments){
        # PSMutant-Equivalent: -cnotmatch -> -notmatch: the class holds white space and a quote, which have no case.
        if($argument.Length -and $argument -cnotmatch '[\s"]'){$argument;continue}
        $builder=[Text.StringBuilder]::new('"')
        $slashes=0
        foreach($character in $argument.ToCharArray()){
            # PSMutant-Equivalent: -ceq -> -eq: a backslash has no case.
            if($character -ceq '\'){$slashes++;continue}
            # PSMutant-Equivalent: -ceq -> -eq: a double quote has no case.
            if($character -ceq '"'){[void]$builder.Append('\',2*$slashes+1)}else{[void]$builder.Append('\',$slashes)}
            $slashes=0
            [void]$builder.Append($character)
        }
        [void]$builder.Append('\',2*$slashes).Append('"')
        $builder.ToString()
    }
    @($parts) -join ' '
}

function ConvertFrom-QuietEngineCaseSummary {
    <#
    .SYNOPSIS
    Reads the runner's one-line JSON summary out of its output lines: the last line that starts with {"Passed":.
    .PARAMETER Lines
    Output lines of the runner, possibly mixed with the lines of a wrapping tool.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)
    $line=$null
    foreach($candidate in $Lines){if($candidate.StartsWith('{"Passed":',[StringComparison]::Ordinal)){$line=$candidate}}
    if($null -eq $line){throw 'EngineCasesSummaryMissing'}
    try{$summary=$line|ConvertFrom-Json -Depth 16}catch{throw 'EngineCasesSummaryMalformed'}
    foreach($name in 'Passed','Failed','Partial','Incomplete','Cases'){if($null -eq $summary.PSObject.Properties[$name]){throw ('EngineCasesSummaryMalformed: '+$name)}}
    if($summary.Passed -isnot [long] -or $summary.Failed -isnot [long] -or $summary.Passed -lt 0 -or $summary.Failed -lt 0){throw 'EngineCasesSummaryMalformed: counts'}
    [pscustomobject]@{Passed=[int]$summary.Passed;Failed=[int]$summary.Failed;Partial=[bool]$summary.Partial;Incomplete=[bool]$summary.Incomplete;FailedCases=@(@($summary.Cases)|Where-Object {$_.State -cne 'Passed'}|ForEach-Object {[string]$_.Name})}
}

function Get-QuietEngineCoverageArguments {
    <#
    .SYNOPSIS
    Builds the coverlet.console argument vector of one runner mode, merged with the previous mode's JSON result.
    .PARAMETER Coverlet
    Pinned coverlet.console.dll.
    .PARAMETER Assembly
    Runner assembly in the scratch copy that coverlet instruments.
    .PARAMETER RunnerArguments
    Runner arguments of the mode, after the assembly.
    .PARAMETER OutputDirectory
    Directory of the mode's coverage.json and coverage.cobertura.xml.
    .PARAMETER MergeWith
    coverage.json of the previous mode; empty for the first.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Coverlet,[Parameter(Mandatory)][string]$Assembly,[Parameter(Mandatory)][AllowEmptyCollection()][string[]]$RunnerArguments,[Parameter(Mandatory)][string]$OutputDirectory,[string]$MergeWith)
    $vector=[Collections.Generic.List[string]]::new()
    $vector.AddRange([string[]]@($Coverlet,$Assembly,'--target','dotnet','--targetargs',(ConvertTo-QuietEngineCommandLine -Arguments (@($Assembly)+$RunnerArguments))))
    # Only the engine is the subject; the regex source generator's output under obj/ is not first-party code.
    $vector.AddRange([string[]]@('--include','[Quietly.Engine]*','--exclude-by-file','**/obj/**','--format','json','--format','cobertura','--output',($OutputDirectory.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar)))
    if($MergeWith){$vector.AddRange([string[]]@('--merge-with',$MergeWith))}
    ,$vector.ToArray()
}

function Add-QuietCoverageHits {
    # Keeps the highest count of one line or branch arm; a key not seen yet reads as zero hits. A count that is not a
    # whole number of zero or more fails with Code: ConvertFrom-Json reads every whole JSON number as a long.
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Table,[Parameter(Mandatory)]$Key,[AllowNull()]$Hits,[Parameter(Mandatory)][string]$Code)
    if($Hits -isnot [long] -or $Hits -lt 0){throw ($Code+': hits of '+$Key)}
    $previous=$null
    [void]$Table.TryGetValue($Key,[ref]$previous)
    $Table[$Key]=[math]::Max([long]$Hits,[long]$previous)
}

function ConvertTo-QuietCoverageLine {
    # Reads a line number written as a JSON name; anything but a positive whole number fails with Code.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$Text,[Parameter(Mandatory)][string]$Code)
    # PSMutant-Equivalent: 0 -> (-1): TryParse always writes its out argument, so the initial value is never read.
    # PSMutant-Equivalent: 0 -> 1: TryParse always writes its out argument, so the initial value is never read.
    $number=0
    if(![int]::TryParse($Text,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$number) -or $number -lt 1){throw ($Code+': line '+$Text)}
    $number
}

function New-QuietCoverageFile {
    # The points of one source file: hits by line number, and by branch arm key.
    [CmdletBinding()]
    param()
    [pscustomobject]@{Lines=[Collections.Generic.SortedDictionary[int,long]]::new();Branches=[Collections.Generic.SortedDictionary[string,long]]::new([StringComparer]::Ordinal)}
}

function ConvertFrom-QuietCoverletReport {
    <#
    .SYNOPSIS
    Reads every line and branch arm of a coverlet JSON report, keyed so that the reports of two hosts can be joined.
    .DESCRIPTION
    Source paths become relative to the workspace, with forward slashes. A line listed by several methods keeps its
    highest count. A branch arm is keyed by its class, method, line, IL offsets, path and ordinal: a deterministic
    build gives every host the same keys, and a key that only one host has only adds an arm to cover. A source outside
    the workspace, a report that is not JSON and a method without its Lines and Branches are rejected with a coded error.
    .PARAMETER Path
    coverage.json written by coverlet.
    .PARAMETER WorkspaceRoot
    Root that the source paths are made relative to.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$WorkspaceRoot)
    try{$report=[IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable -Depth 16}catch{throw ('CoverletReportMalformed: '+$Path)}
    if($report -isnot [Collections.IDictionary]){throw ('CoverletReportMalformed: '+$Path)}
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $files=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($module in $report.Values){
        if($module -isnot [Collections.IDictionary]){throw ('CoverletReportMalformed: '+$Path)}
        foreach($source in $module.Keys){
            $relative=[IO.Path]::GetRelativePath($root,[IO.Path]::GetFullPath($source)).Replace('\','/')
            # PSMutant-Equivalent: -ceq -> -eq: two dots have no case.
            if([IO.Path]::IsPathRooted($relative) -or $relative -ceq '..' -or $relative.StartsWith('../',[StringComparison]::Ordinal)){throw ('CoverletReportOutsideWorkspace: '+$source)}
            if(!$files.ContainsKey($relative)){$files[$relative]=New-QuietCoverageFile}
            $entry=$files[$relative]
            if($module[$source] -isnot [Collections.IDictionary]){throw ('CoverletReportMalformed: '+$source)}
            foreach($class in $module[$source].Keys){
                if($module[$source][$class] -isnot [Collections.IDictionary]){throw ('CoverletReportMalformed: '+$class)}
                foreach($method in $module[$source][$class].Keys){
                    $body=$module[$source][$class][$method]
                    if($body -isnot [Collections.IDictionary] -or $body['Lines'] -isnot [Collections.IDictionary] -or $body['Branches'] -isnot [Collections.IList]){throw ('CoverletReportMalformed: '+$method)}
                    foreach($number in $body['Lines'].Keys){Add-QuietCoverageHits -Table $entry.Lines -Key (ConvertTo-QuietCoverageLine -Text $number -Code 'CoverletReportMalformed') -Hits $body['Lines'][$number] -Code 'CoverletReportMalformed'}
                    foreach($arm in $body['Branches']){
                        if($arm -isnot [Collections.IDictionary]){throw ('CoverletReportMalformed: '+$method)}
                        Add-QuietCoverageHits -Table $entry.Branches -Key (@($class,$method,$arm['Line'],$arm['Offset'],$arm['EndOffset'],$arm['Path'],$arm['Ordinal']) -join '|') -Hits $arm['Hits'] -Code 'CoverletReportMalformed'
                    }
                }
            }
        }
    }
    ,$files
}

function Read-QuietCoveragePoints {
    <#
    .SYNOPSIS
    Reads the points.json that one coverage measurement writes, as ConvertFrom-QuietCoverletReport returns them.
    .PARAMETER Path
    points.json of a measurement.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    try{$document=[IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable -Depth 8}catch{throw ('CoveragePointsMalformed: '+$Path)}
    if($document -isnot [Collections.IDictionary] -or $document['SchemaVersion'] -ne 1 -or $document['Files'] -isnot [Collections.IDictionary]){throw ('CoveragePointsMalformed: '+$Path)}
    $files=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($name in $document['Files'].Keys){
        $source=$document['Files'][$name]
        if($source -isnot [Collections.IDictionary] -or $source['Lines'] -isnot [Collections.IDictionary] -or $source['Branches'] -isnot [Collections.IDictionary]){throw ('CoveragePointsMalformed: '+$name)}
        $entry=New-QuietCoverageFile
        foreach($number in $source['Lines'].Keys){Add-QuietCoverageHits -Table $entry.Lines -Key (ConvertTo-QuietCoverageLine -Text $number -Code 'CoveragePointsMalformed') -Hits $source['Lines'][$number] -Code 'CoveragePointsMalformed'}
        foreach($key in $source['Branches'].Keys){Add-QuietCoverageHits -Table $entry.Branches -Key $key -Hits $source['Branches'][$key] -Code 'CoveragePointsMalformed'}
        $files[$name]=$entry
    }
    ,$files
}

function Merge-QuietCoveragePoints {
    <#
    .SYNOPSIS
    Joins the points of several hosts: a line or a branch arm is covered when one host covered it.
    .PARAMETER Points
    Points of each host, as ConvertFrom-QuietCoverletReport or Read-QuietCoveragePoints return them.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Points)
    $files=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($point in $Points){
        foreach($name in $point.Keys){
            if(!$files.ContainsKey($name)){$files[$name]=New-QuietCoverageFile}
            foreach($line in $point[$name].Lines.GetEnumerator()){Add-QuietCoverageHits -Table $files[$name].Lines -Key $line.Key -Hits $line.Value -Code 'CoveragePointsMalformed'}
            foreach($arm in $point[$name].Branches.GetEnumerator()){Add-QuietCoverageHits -Table $files[$name].Branches -Key $arm.Key -Hits $arm.Value -Code 'CoveragePointsMalformed'}
        }
    }
    ,$files
}

function ConvertTo-QuietCoverageTotals {
    <#
    .SYNOPSIS
    Counts covered lines and branch arms, in total and by file; a line or an arm is covered when its count is above zero.
    .PARAMETER Points
    Points of one host or of a merge.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Points)
    $linesValid=0;$linesCovered=0;$branchesValid=0;$branchesCovered=0
    $perFile=foreach($name in $Points.Keys){
        $entry=$Points[$name]
        $lines=@($entry.Lines.Values|Where-Object {$_ -gt 0}).Count
        $arms=@($entry.Branches.Values|Where-Object {$_ -gt 0}).Count
        $linesValid+=$entry.Lines.Count;$linesCovered+=$lines;$branchesValid+=$entry.Branches.Count;$branchesCovered+=$arms
        [pscustomobject]@{File=$name;Lines=$entry.Lines.Count;LinesMissed=$entry.Lines.Count-$lines;Branches=$entry.Branches.Count;BranchesMissed=$entry.Branches.Count-$arms}
    }
    [pscustomobject]@{
        LinesCovered=$linesCovered;LinesValid=$linesValid;LinePercent=if($linesValid){[math]::Round(100.0*$linesCovered/$linesValid,2)}else{$null}
        BranchesCovered=$branchesCovered;BranchesValid=$branchesValid;BranchPercent=if($branchesValid){[math]::Round(100.0*$branchesCovered/$branchesValid,2)}else{$null}
        Files=@($perFile|Sort-Object -Property @{Expression='LinesMissed';Descending=$true},@{Expression='BranchesMissed';Descending=$true},@{Expression='File';Descending=$false})
    }
}

function Write-QuietCoveragePoints {
    # Writes points as points.json: line numbers and arm keys become JSON names, read back by Read-QuietCoveragePoints.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Points)
    $files=[ordered]@{}
    foreach($name in $Points.Keys){
        $lines=[ordered]@{};foreach($line in $Points[$name].Lines.GetEnumerator()){$lines[[string]$line.Key]=$line.Value}
        $arms=[ordered]@{};foreach($arm in $Points[$name].Branches.GetEnumerator()){$arms[$arm.Key]=$arm.Value}
        $files[$name]=[ordered]@{Lines=$lines;Branches=$arms}
    }
    Write-WorkspaceJson $Path ([ordered]@{SchemaVersion=1;Files=$files})
}

function Merge-QuietEngineCoverage {
    <#
    .SYNOPSIS
    Joins the engine coverage measured on several hosts into one report, the only one that can reach 100 %.
    .DESCRIPTION
    Each host covers its own platform branches only, such as the owner-only Unix file modes or the Windows path rules,
    so no single host reaches every line. The merge reads the points.json of each report, counts a line or a branch arm
    covered when one host covered it, and lists every runner mode of every host. It refuses a host measured twice, a
    report without its points and fewer than two hosts; a host whose runner modes failed fails the merge.
    .PARAMETER WorkspaceRoot
    Checkout of the measured revision.
    .PARAMETER Inputs
    Coverage reports already read and checked by Merge-QuietEngineQualification: Path and Document of each.
    .PARAMETER Revision
    Revision that every report measured.
    .PARAMETER RunDirectory
    New output directory; defaults to artifacts/engine-qualification/<UTC stamp>-merged.
    .PARAMETER Started
    Start of the merge.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Inputs,[Parameter(Mandatory)][string]$Revision,[string]$RunDirectory,[Parameter(Mandatory)][DateTime]$Started)
    $field={param($Object,[string]$Name)if($null -ne $Object -and $Object.PSObject.Properties[$Name]){$Object.$Name}}
    $hosts=[Collections.Generic.List[string]]::new()
    $points=[Collections.Generic.List[object]]::new()
    $modes=[Collections.Generic.List[object]]::new()
    $failed=$false
    foreach($item in $Inputs){
        $name=[string](& $field $item.Document 'Host')
        if($hosts.Contains($name)){throw ('EngineCoverageMergeHostRepeated: '+$name)}
        $hosts.Add($name)
        $coverage=$item.Document.Coverage
        $relative=[string](& $field $coverage 'Points')
        # PSMutant-Equivalent: $relative -> $true: an empty name combines to the report's directory, which is no file, so the next line throws the same EngineCoveragePointsMissing.
        $file=if($relative){[IO.Path]::Combine([IO.Path]::GetDirectoryName($item.Path),$relative)}
        if(!$file -or ![IO.File]::Exists($file)){throw ('EngineCoveragePointsMissing: '+$item.Path)}
        $points.Add((Read-QuietCoveragePoints -Path $file))
        foreach($mode in @(& $field $coverage 'Modes')){$modes.Add([pscustomobject]@{Name=$name+' '+$mode.Name;Outcome=[string]$mode.Outcome;Passed=$mode.Passed;Failed=$mode.Failed;FailedCases=@(& $field $mode 'FailedCases');Summary=[bool]$mode.Summary})}
        if([string](& $field $coverage 'Outcome') -cne 'Success'){$failed=$true}
    }
    # PSMutant-Equivalent: ', ' -> '': Inputs is mandatory, so only one host reaches the throw and the join separates nothing.
    # PSMutant-Equivalent: $hosts -join ', ' -> $hosts: Inputs is mandatory, so only one host reaches the throw, and one name converts to the same text.
    if($hosts.Count -lt 2){throw ('EngineCoverageMergeNeedsTwoHosts: '+($hosts -join ', '))}
    $merged=Merge-QuietCoveragePoints -Points $points.ToArray()
    $result=[ordered]@{
        SchemaVersion=1
        Revision=$Revision
        Dirty=[bool]@($Inputs|Where-Object {& $field $_.Document 'Dirty'}).Count
        Host=$hosts -join ', '
        ReusedHosts=@(foreach($hostReport in $Inputs){
            $source=& $field $hostReport.Document 'Reused'
            if($source){[ordered]@{Host=$hostReport.Document.Host;Revision=$source.Revision;RunId=$source.RunId;RunAttempt=$source.RunAttempt}}
        })
        StartedUtc=$Started.ToString('o')
        Tools=[ordered]@{Coverlet=& $field (& $field $Inputs[0].Document 'Tools') 'Coverlet';Stryker=$null}
        Batch=$null
        Coverage=$null
        Mutation=$null
        Blockers=@()
        RunDirectory=Initialize-QuietEngineRunDirectory -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Started $Started -Suffix '-merged'
    }
    Write-QuietCoveragePoints -Path ([IO.Path]::Combine($result.RunDirectory,'coverage','points.json')) -Points $merged
    $result.Coverage=[pscustomobject]@{Outcome=if($failed){'Failed'}else{'Success'};Modes=$modes.ToArray();Coverage=ConvertTo-QuietCoverageTotals -Points $merged;Cobertura=$null;Json=$null;Points='coverage/points.json'}
    Complete-QuietEngineQualification -Result $result
}

function Invoke-QuietEngineEnvironment {
    <#
    .SYNOPSIS
    Runs a script block with process environment variables set, then restores each one, absent ones included.
    .PARAMETER Values
    Variables to set for the duration of the block.
    .PARAMETER ScriptBlock
    Block to run; its output is returned.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Values,[Parameter(Mandatory)][scriptblock]$ScriptBlock)
    $saved=@{}
    foreach($name in $Values.Keys){$saved[$name]=[Environment]::GetEnvironmentVariable($name)}
    try{
        foreach($name in $Values.Keys){[Environment]::SetEnvironmentVariable($name,[string]$Values[$name])}
        & $ScriptBlock
    }
    # PowerShell passes $null to a .NET string as an empty string: NullString removes a variable that was absent.
    finally{foreach($name in $saved.Keys){[Environment]::SetEnvironmentVariable($name,$(if($null -eq $saved[$name]){[NullString]::Value}else{$saved[$name]}))}}
}

function Invoke-QuietEngineCoverage {
    <#
    .SYNOPSIS
    Runs the four modes of the C# engine case runner under coverlet.console on a scratch copy and merges their coverage.
    .DESCRIPTION
    Copies the built runner (lib/engine-tests) into the run directory so that the checkout's binaries are never
    instrumented, runs each mode with the previous mode's result merged in, and counts the last coverage.json, whose
    points it writes to coverage/points.json for a merge of hosts.
    The runner must be built and current: Build-Workspace.ps1 owns that, this function never builds.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER RunDirectory
    New directory of this measurement.
    .PARAMETER Coverlet
    Pinned coverlet.console.dll.
    .PARAMETER TimeoutSeconds
    Deadline of each mode.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][string]$Coverlet,[ValidateRange(30,7200)][int]$TimeoutSeconds=900)
    $built=[IO.Path]::Combine($WorkspaceRoot,'src','Core','test','Quietly.Tests','lib','engine-tests')
    if(![IO.File]::Exists([IO.Path]::Combine($built,'Quietly.Engine.Tests.dll'))){throw 'EngineCasesNotBuilt: run scripts/Build-Workspace.ps1'}
    $directory=[IO.Path]::Combine($RunDirectory,'coverage')
    $bin=[IO.Path]::Combine($directory,'bin')
    [void][IO.Directory]::CreateDirectory($bin)
    Copy-Item -Path ([IO.Path]::Combine($built,'*')) -Destination $bin -Recurse -Force
    $assembly=[IO.Path]::Combine($bin,'Quietly.Engine.Tests.dll')
    $recallRoot=[IO.Path]::Combine($directory,'recall-root');[void][IO.Directory]::CreateDirectory($recallRoot)
    $modes=[Collections.Generic.List[object]]::new()
    $previous=$null
    foreach($mode in Get-QuietEngineCaseModes -ModuleRoot ([IO.Path]::Combine($WorkspaceRoot,'src','Core','src','Quietly'))){
        $output=[IO.Path]::Combine($directory,$mode.Name)
        $arguments=Get-QuietEngineCoverageArguments -Coverlet $Coverlet -Assembly $assembly -RunnerArguments $mode.Arguments -OutputDirectory $output -MergeWith $previous
        # The block reads locals: the analyzer does not follow a parameter into a script block passed as an argument.
        $state=@{Lines=[Collections.Generic.List[string]]::new();Timeout=$TimeoutSeconds}
        Write-Host ('Coverage: mode '+$mode.Name)
        $execution=Invoke-QuietEngineEnvironment -Values @{QUIETLY_RECALL_TEST_ROOT=$recallRoot} -ScriptBlock {
            # PSMutant-Equivalent: -ceq -> -eq: Invoke-CiProcess names its streams stdout and stderr, in lowercase only.
            Invoke-CiProcess -FilePath dotnet -ArgumentList $arguments -WorkingDirectory $directory -TimeoutSeconds $state.Timeout -State $state -OnOutput {param($e,$s)if($e.Stream -ceq 'stdout'){$s.Lines.Add($e.Text)}}
        }
        $summary=try{ConvertFrom-QuietEngineCaseSummary -Lines $state.Lines.ToArray()}catch{$null}
        $modes.Add([pscustomobject]@{Name=$mode.Name;Outcome=[string]$execution.Outcome;Passed=if($summary){$summary.Passed}else{0};Failed=if($summary){$summary.Failed}else{0};FailedCases=if($summary){$summary.FailedCases}else{@()};Summary=[bool]$summary})
        $previous=[IO.Path]::Combine($output,'coverage.json')
        if(![IO.File]::Exists($previous)){throw ('EngineCoverageReportMissing: '+$mode.Name)}
    }
    $cobertura=[IO.Path]::Combine($directory,$modes[$modes.Count-1].Name,'coverage.cobertura.xml')
    # The counts come from coverlet's JSON, as in a merge of hosts: every branch arm of every method, keyed
    # independently of this host's paths. Cobertura keeps one method per line and cannot say which arm a host covered.
    $points=ConvertFrom-QuietCoverletReport -Path $previous -WorkspaceRoot $WorkspaceRoot
    $coverage=ConvertTo-QuietCoverageTotals -Points $points
    # coverlet skips a module whose symbols name sources this host does not have, such as a build compiled on another
    # host: its report is then empty and measures nothing, which is never a pass.
    if($coverage.LinesValid -lt 1){throw 'EngineCoverageEmpty: coverlet instrumented no line of Quietly.Engine; build the engine on this host'}
    Write-QuietCoveragePoints -Path ([IO.Path]::Combine($directory,'points.json')) -Points $points
    $failed=@($modes|Where-Object {$_.Outcome -cne 'Success' -or !$_.Summary -or $_.Failed -gt 0})
    [pscustomobject]@{
        Outcome=if($failed.Count){'Failed'}else{'Success'}
        Modes=$modes.ToArray()
        Coverage=$coverage
        Cobertura=$cobertura
        Json=$previous
        Points='coverage/points.json'
    }
}

function Copy-QuietEngineMutationSources {
    <#
    .SYNOPSIS
    Copies the source closure of the engine, its case runner and the MSTest adapter into a scratch tree for Stryker.NET.
    .DESCRIPTION
    Copies only the files Git lists (C# sources, projects, JSON and props) so that the checkout is never built or
    mutated by the campaign, and points the copied global.json SDK paths back at the checkout's absolute paths.
    Returns the copied files with their SHA-256, the source identity of the campaign.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Destination
    Empty scratch root.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Destination)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $listed=Get-QuietListedSourcePaths $root
    $directories=@('src/Core/src/Quietly/engine','src/Core/test/Quietly.Tests/engine-tests','src/Core/test/Quietly.Tests/engine-case-tests','src/Core/test/Quietly.Tests/recall-tools')
    $files=@(Get-QuietSourceFiles -Root $root -Directory $directories -Listed $listed|Where-Object {$_.Path -cmatch '\.(cs|csproj|json)\z'})
    foreach($single in 'src/Core/src/Quietly/protocol.json','global.json','Directory.Build.props','Directory.Packages.props','NuGet.config','nuget.config'){
        $path=[IO.Path]::Combine($root,$single)
        if([IO.File]::Exists($path)){$files+=[pscustomobject]@{Path=$single;Bytes=([IO.FileInfo]::new($path)).Length;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}}
    }
    if(!@($files|Where-Object {$_.Path -ceq 'src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj'}).Count){throw 'EngineCaseAdapterMissing'}
    foreach($file in $files){
        $target=[IO.Path]::Combine($Destination,$file.Path)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy([IO.Path]::Combine($root,$file.Path),$target,$true)
    }
    $globalJson=[IO.Path]::Combine($Destination,'global.json')
    if([IO.File]::Exists($globalJson)){
        $json=[IO.File]::ReadAllText($globalJson)|ConvertFrom-Json -AsHashtable
        if($json['sdk'] -and $json['sdk']['paths']){
            $json['sdk']['paths']=@(foreach($entry in $json['sdk']['paths']){if($entry -ceq '$host$' -or [IO.Path]::IsPathRooted($entry)){$entry}else{[IO.Path]::GetFullPath([IO.Path]::Combine($root,$entry))}})
            # The largest depth ConvertTo-Json takes: every other member is written back as it was read.
            Write-RunTextFile -Path $globalJson -Text ((ConvertTo-Json -InputObject $json -Depth 100)+"`n")
        }
    }
    @($files)
}

function New-QuietEngineStrykerConfig {
    <#
    .SYNOPSIS
    Returns the Stryker.NET configuration of an engine mutation campaign, as the stryker-config.json object.
    .PARAMETER Mutate
    Stryker mutate globs; empty means every engine source.
    .PARAMETER Concurrency
    Stryker workers.
    .PARAMETER Verbosity
    Console log level of Stryker: info, the default, or debug and trace to follow each test session.
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][string[]]$Mutate=@(),[ValidateRange(1,64)][int]$Concurrency=2,[ValidateSet('info','debug','trace',IgnoreCase=$false)][string]$Verbosity='info')
    $config=[ordered]@{
        project='Quietly.Engine.csproj'
        'test-projects'=@('Quietly.Engine.CaseTests.csproj')
        configuration='Release'
        'test-runner'='vstest'
        'mutation-level'='Standard'
        'coverage-analysis'='perTest'
        concurrency=$Concurrency
        # Stryker adds this once per test session, not per case, and one session tests several mutants whose cases do not
        # overlap: it covers every case that they stall, up to EngineCaseCatalog.CaseBound (40 s) each. With 180 s, five cases
        # stalled by one mutant used it up, and the next mutant of the session was reported as a timeout in their place.
        'additional-timeout'=600000
        verbosity=$Verbosity
        # The progress reporter shows how many mutants are tested while a long campaign runs.
        reporters=@('progress','json','html','cleartext')
        thresholds=[ordered]@{high=100;low=100;break=0}
    }
    if($Mutate.Count){$config['mutate']=@($Mutate)}
    [ordered]@{'stryker-config'=$config}
}

function ConvertFrom-QuietStrykerReport {
    <#
    .SYNOPSIS
    Counts the mutants of a Stryker.NET mutation-testing-elements JSON report by status and lists the undetected ones.
    .DESCRIPTION
    The Stryker score counts a timeout as detected: (Killed + Timeout) / (Killed + Timeout + Survived + NoCoverage).
    KilledPercent counts only kills over every valid mutant, timeouts and runtime errors included, because the
    qualification blocks on them. Compile errors and ignored mutants are counted apart, never as kills.
    A mutant that the mutate filter removed is outside the selection and counted only as OutOfSelection. Stryker
    reports compile errors in every file, selected or not. -Selected names the selected files exactly, so their
    compile errors count and those of every other file do not. Without it, -Partial counts a file only when Stryker
    selected at least one of its mutants that compiled, so a selected file whose every mutant failed to compile is
    not counted.
    .PARAMETER Path
    mutation-report.json.
    .PARAMETER SourceRoot
    Scratch root whose prefix is removed from file paths so that they read as workspace paths.
    .PARAMETER Partial
    The run had a mutate filter.
    .PARAMETER Selected
    Workspace paths of the selected files, when the selection is known file by file (a batch).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$SourceRoot,[switch]$Partial,[AllowEmptyCollection()][string[]]$Selected)
    try{$report=[IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable -Depth 64}catch{throw ('StrykerReportMalformed: '+$_.Exception.Message)}
    if($report -isnot [hashtable] -or $report['files'] -isnot [hashtable]){throw 'StrykerReportMalformed: files'}
    $known=@('Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending')
    $counts=[ordered]@{};foreach($status in $known){$counts[$status]=0}
    $outOfSelection=0
    $selectedFiles=[Collections.Generic.List[string]]::new()
    $undetected=[Collections.Generic.List[object]]::new()
    # Built outside an if: its output would enumerate the set, to nothing when empty and to a string for one file.
    $chosen=$null
    if($PSBoundParameters.ContainsKey('Selected')){$chosen=[Collections.Generic.HashSet[string]]::new([string[]]@($Selected),[StringComparer]::Ordinal)}
    $root=[IO.Path]::GetFullPath($SourceRoot)
    $projectRoot=if($report['projectRoot'] -is [string]){$report['projectRoot']}else{$root}
    foreach($name in @($report['files'].Keys|Sort-Object)){
        $file=$report['files'][$name]
        if($file -isnot [hashtable] -or $file['mutants'] -isnot [Collections.IList]){throw ('StrykerReportMalformed: '+$name)}
        $kept=[Collections.Generic.List[object]]::new()
        foreach($mutant in @($file['mutants'])){
            if($mutant -isnot [hashtable] -or [string]$mutant['status'] -cnotin $known){throw ('StrykerReportMalformed: status in '+$name)}
            # PSMutant-Equivalent: -ceq -> -eq: the check above refused every status outside the exact-case list, so only Ignored itself matches.
            $ignored=$mutant['status'] -ceq 'Ignored'
            if($ignored -and [string]$mutant['statusReason'] -ceq 'Removed by mutate filter'){$outOfSelection++}else{$kept.Add($mutant)}
        }
        # Combine keeps a rooted name as it is.
        $relative=[IO.Path]::GetRelativePath($root,[IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot,$name))).Replace('\','/')
        # An empty set is false in PowerShell: an empty selection still selects, nothing.
        if($null -ne $chosen){if(!$chosen.Contains($relative)){$outOfSelection+=$kept.Count;continue}}
        # PSMutant-Equivalent: -cne -> -ne: every kept status is one of the exact-case list, so only CompileError itself matches.
        elseif($Partial -and !@($kept|Where-Object {$_['status'] -cne 'CompileError'}).Count){$outOfSelection+=$kept.Count;continue}
        if(!$kept.Count){continue}
        $selectedFiles.Add($relative)
        foreach($mutant in $kept){
            $status=[string]$mutant['status']
            $counts[$status]++
            # PSMutant-Equivalent: -cin -> -in: every kept status is one of the exact-case list, so only these four match.
            if($status -cin 'Survived','NoCoverage','Timeout','RuntimeError'){
                $start=$mutant['location']?['start']
                $undetected.Add([pscustomobject]@{File=$relative;Line=${start}?['line'];Column=${start}?['column'];Status=$status;Mutator=[string]$mutant['mutatorName'];Replacement=[string]$mutant['replacement'];Id=[string]$mutant['id']})
            }
        }
    }
    ConvertTo-QuietMutationTally -Counts $counts -OutOfSelection $outOfSelection -Files $selectedFiles.ToArray() -Undetected $undetected.ToArray()
}

function ConvertTo-QuietMutationTally {
    # Scores one count per status the same way for a Stryker report and for the merge of several batches.
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.Specialized.OrderedDictionary]$Counts,[int]$OutOfSelection,[AllowEmptyCollection()][string[]]$Files=@(),[AllowEmptyCollection()][object[]]$Undetected=@())
    $detected=$Counts['Killed']+$Counts['Timeout']
    $scored=$detected+$Counts['Survived']+$Counts['NoCoverage']
    $valid=$scored+$Counts['RuntimeError']
    $total=0;foreach($value in $Counts.Values){$total+=$value}
    [pscustomobject]@{
        Counts=[pscustomobject]$Counts
        Total=$total
        OutOfSelection=$OutOfSelection
        Files=@($Files)
        StrykerScore=if($scored){[math]::Round(100.0*$detected/$scored,2)}else{$null}
        KilledPercent=if($valid){[math]::Round(100.0*$Counts['Killed']/$valid,2)}else{$null}
        Undetected=@($Undetected|Sort-Object File,Line,Column)
    }
}

function Invoke-QuietEngineMutation {
    <#
    .SYNOPSIS
    Runs Stryker.NET over Quietly.Engine on a scratch copy, through the MSTest adapter of the engine cases.
    .DESCRIPTION
    The cases that start the engine as a process start the module's build for this host, whose mutants would survive
    without it: Build-Workspace.ps1 owns that build, this function never builds the workspace.
    .PARAMETER WorkspaceRoot
    Repository root; never built or mutated.
    .PARAMETER RunDirectory
    New directory of this measurement.
    .PARAMETER Stryker
    Pinned Stryker.CLI.dll.
    .PARAMETER Mutate
    Stryker mutate globs; empty mutates every engine source.
    .PARAMETER Concurrency
    Stryker workers.
    .PARAMETER TimeoutSeconds
    Deadline of the whole campaign.
    .PARAMETER Selected
    Workspace paths of the files the globs select, when known file by file: the report then counts exactly them.
    .PARAMETER Verbosity
    Console log level of Stryker: info, debug or trace.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][string]$Stryker,[AllowEmptyCollection()][string[]]$Mutate=@(),[ValidateRange(1,64)][int]$Concurrency=2,[ValidateRange(60,7200)][int]$TimeoutSeconds=7200,[AllowEmptyCollection()][string[]]$Selected,[ValidateSet('info','debug','trace',IgnoreCase=$false)][string]$Verbosity='info')
    $moduleRoot=[IO.Path]::Combine($WorkspaceRoot,'src','Core','src','Quietly')
    if(![IO.File]::Exists([IO.Path]::Combine($moduleRoot,'lib','engine',[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier,'Quietly.Engine.dll'))){throw 'EngineNotBuilt: run scripts/Build-Workspace.ps1'}
    $directory=[IO.Path]::Combine($RunDirectory,'mutation')
    $sourceRoot=[IO.Path]::Combine($directory,'src')
    $files=Copy-QuietEngineMutationSources -WorkspaceRoot $WorkspaceRoot -Destination $sourceRoot
    $adapter=[IO.Path]::Combine($sourceRoot,'src','Core','test','Quietly.Tests','engine-case-tests')
    Write-WorkspaceJson ([IO.Path]::Combine($adapter,'stryker-config.json')) (New-QuietEngineStrykerConfig -Mutate $Mutate -Concurrency $Concurrency -Verbosity $Verbosity)
    $output=[IO.Path]::Combine($directory,'stryker')
    $recallRoot=[IO.Path]::Combine($directory,'recall-root');[void][IO.Directory]::CreateDirectory($recallRoot)
    $state=@{Tail=[Collections.Generic.Queue[string]]::new();Timeout=$TimeoutSeconds;Tested=$null}
    $arguments=@($Stryker,'--output',$output,'--skip-version-check')
    Write-Host ('Mutation: Stryker.NET in '+$adapter)
    $execution=Invoke-QuietEngineEnvironment -Values @{QUIETLY_RECALL_TEST_ROOT=$recallRoot;QUIETLY_ENGINE_CASES_MODULE_ROOT=$moduleRoot;DOTNET_CLI_TELEMETRY_OPTOUT='1'} -ScriptBlock {
        Invoke-CiProcess -FilePath dotnet -ArgumentList $arguments -WorkingDirectory $adapter -TimeoutSeconds $state.Timeout -State $state -OnOutput {
            param($e,$s)
            # Progress stays visible; only the last lines are kept to explain a failure.
            Write-Host $e.Text
            $s.Tail.Enqueue($e.Text);if($s.Tail.Count -gt 40){[void]$s.Tail.Dequeue()}
            # The builds and the coverage of the cases, the same for every batch, end with this line.
            if($e.Text.Contains('total mutants will be tested')){$s.Tested=[Diagnostics.Stopwatch]::StartNew()}
        }
    }
    $tested=if($state.Tested){[long][math]::Ceiling($state.Tested.Elapsed.TotalSeconds)}else{$null}
    $report=@(Get-ChildItem -LiteralPath $output -Filter 'mutation-report.json' -Recurse -File -ErrorAction SilentlyContinue|Sort-Object LastWriteTimeUtc)
    $reading=@{SourceRoot=$sourceRoot;Partial=[bool]$Mutate.Count}
    if($PSBoundParameters.ContainsKey('Selected')){$reading.Selected=@($Selected)}
    [pscustomobject]@{
        Outcome=if($execution.Outcome -ceq 'Success' -and $report.Count){'Success'}else{'Failed'}
        ExitCode=$execution.ExitCode
        ProcessOutcome=[string]$execution.Outcome
        Mutate=@($Mutate)
        Partial=[bool]$Mutate.Count
        Concurrency=$Concurrency
        TestedSeconds=$tested
        SourceFiles=@($files)
        Mutation=if($report.Count){ConvertFrom-QuietStrykerReport -Path $report[-1].FullName @reading}else{$null}
        Report=if($report.Count){$report[-1].FullName}else{$null}
        Tail=@($state.Tail)
    }
}

function Get-QuietEngineMutationSources {
    <#
    .SYNOPSIS
    Lists the C# sources of the engine that Git lists, with their path, size and hash.
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    foreach($file in @(Get-QuietSourceFiles -Root $root -Directory @('src/Core/src/Quietly/engine') -Listed (Get-QuietListedSourcePaths $root))){if($file.Path -cmatch '\.cs\z'){$file}}
}

function Get-QuietEngineMutationBatches {
    <#
    .SYNOPSIS
    Splits the engine sources Git lists into batches of similar duration, to spread one mutation campaign over several jobs.
    .DESCRIPTION
    Every caller of one revision gets the same batches: the files go, heaviest first and then in ordinal path order,
    to the batch with the least weight so far, then the fewest files, then the lowest index. A file weighs the seconds
    its mutants took, from build/engine-mutation-times.json (Get-QuietEngineMutationWeights). No batch is left empty,
    where no glob would mean the whole engine. Each batch names its files and the Stryker mutate globs that select
    exactly them, anchored at the engine folder. Sizes are those of the checkout, the same on every host because
    .gitattributes checks text out with LF.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Count
    Number of batches; at most the number of engine sources.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][ValidateRange(1,64)][int]$Count)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $engine='src/Core/src/Quietly/engine'
    $files=[Collections.Generic.List[object]]::new()
    foreach($file in @(Get-QuietEngineMutationSources -WorkspaceRoot $root)){$files.Add($file)}
    if($files.Count -lt $Count){throw ('EngineMutationBatchesExceedSources: '+$Count+' batches for '+$files.Count+' sources')}
    $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $root -Sources $files.ToArray()
    $files.Sort([Comparison[object]]{param($left,$right)$order=$weights[$right.Path].CompareTo($weights[$left.Path]);if($order){$order}else{[string]::CompareOrdinal($left.Path,$right.Path)}})
    $bins=@(for($index=1;$index -le $Count;$index++){[pscustomobject]@{Index=$index;Weight=[long]0;Bytes=[long]0;Files=[Collections.Generic.List[string]]::new()}})
    foreach($file in $files){
        $target=$bins[0]
        foreach($bin in $bins){if($bin.Weight -lt $target.Weight -or ($bin.Weight -eq $target.Weight -and $bin.Files.Count -lt $target.Files.Count)){$target=$bin}}
        $target.Weight+=$weights[$file.Path]
        $target.Bytes+=[long]$file.Bytes
        $target.Files.Add($file.Path)
    }
    foreach($bin in $bins){
        $paths=$bin.Files.ToArray();[Array]::Sort($paths,[StringComparer]::Ordinal)
        [pscustomobject]@{Index=$bin.Index;Count=$Count;Weight=$bin.Weight;Bytes=$bin.Bytes;Files=[string[]]$paths;Mutate=[string[]]@($paths|ForEach-Object {'**/engine/'+$_.Substring($engine.Length+1)})}
    }
}

function Get-QuietEngineMutationInputs {
    <#
    .SYNOPSIS
    Returns one SHA-256 over everything that decides the result of a batch of the engine mutation campaign.
    .DESCRIPTION
    Two checkouts with the same value would run the same mutants against the same cases. It covers every file Git lists
    in the Core module, which the cases that start the engine load, and in the case projects; the SDK, package and
    PowerShell host pins; the scripts that build the module and run the campaign; and the Stryker package, the host, the
    number of batches and the workers. A mutant of one source can be killed by a case that reaches it through another,
    so no part of the engine is left out for a batch: any engine change changes the value of every batch. The table of
    times and its library are left out: they only decide which files a batch holds, which a reuse compares itself. So
    are the Markdown files of those folders, in any letter case: no case and no build reads them, and Get-QuietCiImpact
    selects nothing for them either.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER BatchCount
    Number of batches the campaign is split into.
    .PARAMETER Concurrency
    Stryker workers.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][int]$BatchCount,[Parameter(Mandatory)][int]$Concurrency)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $directories=@('src/Core/src/Quietly','src/Core/test/Quietly.Tests/engine-tests','src/Core/test/Quietly.Tests/engine-case-tests','src/Core/test/Quietly.Tests/recall-tools')
    # A README, a performance report or a license text of the module is documentation, whatever the case of its extension.
    $entries=@(Get-QuietSourceFiles -Root $root -Directory $directories -Listed (Get-QuietListedSourcePaths $root)|Where-Object {$_.Path -notmatch '\.md\z'})
    foreach($single in 'global.json','Directory.Build.props','Directory.Build.targets','Directory.Packages.props','NuGet.config','nuget.config','build/powershell-hosts.lock.json','scripts/Build-Workspace.ps1','scripts/lib/Ci.Process.psm1','scripts/lib/EngineQualification.psm1','scripts/lib/SourceIdentity.psm1','scripts/lib/WorkspaceProjects.psm1','scripts/lib/WorkspacePublication.psm1'){
        $path=[IO.Path]::Combine($root,$single)
        if([IO.File]::Exists($path)){$entries+=[pscustomobject]@{Path=$single;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}}
    }
    # The digest joins a name and a value per entry: a setting is one more entry, under a name no path has.
    foreach($package in @(Get-RunEngineQualificationPackages -Tool 'stryker')){$entries+=[pscustomobject]@{Path='package:'+$package.Name;SHA256=$package.SHA256}}
    $entries+=[pscustomobject]@{Path='setting:host';SHA256=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier}
    $entries+=[pscustomobject]@{Path='setting:batches';SHA256=$BatchCount}
    $entries+=[pscustomobject]@{Path='setting:concurrency';SHA256=$Concurrency}
    Get-QuietManifestDigest $entries
}

function Get-QuietEngineMutationOrigin {
    # The revision and the start of the run whose mutants a report counts: its own, or that of the report it reused.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Document)
    $field={param($Object,[string]$Name)if($null -ne $Object -and $Object.PSObject.Properties[$Name]){$Object.$Name}}
    $reused=& $field $Document 'Reused'
    $source=if($reused){$reused}else{$Document}
    [pscustomobject]@{Revision=[string](& $field $source 'Revision');StartedUtc=[string](& $field $source 'StartedUtc')}
}

function Get-QuietEngineMutationReuseRefusal {
    <#
    .SYNOPSIS
    Says why the previous report of a batch cannot stand for this checkout, or returns nothing when it can.
    .DESCRIPTION
    Only a complete batch that killed every mutant is reused: one with a survivor, a timeout or a runtime error always
    runs again. A report is refused 30 days after its mutants ran, however often it was reused since, because the runner
    image, which the inputs do not cover, changes with time.
    .PARAMETER Document
    engine-qualification.json of the previous run, parsed with its dates as text; null when it could not be read.
    .PARAMETER Files
    Sources of the batch in this checkout.
    .PARAMETER Inputs
    Get-QuietEngineMutationInputs of this checkout.
    .PARAMETER Now
    Time that the age of the measurement is counted to.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowNull()]$Document,[Parameter(Mandatory)][string[]]$Files,[Parameter(Mandatory)][string]$Inputs,[Parameter(Mandatory)][DateTimeOffset]$Now)
    $field={param($Object,[string]$Name)if($null -ne $Object -and $Object.PSObject.Properties[$Name]){$Object.$Name}}
    if((& $field $Document 'SchemaVersion') -ne 1){return 'its report is malformed'}
    if([string](& $field $Document 'MutationInputs') -cne $Inputs){return 'an input of the campaign changed'}
    if((@(& $field (& $field $Document 'Batch') 'Files') -join "`n") -cne ($Files -join "`n")){return 'it holds other sources'}
    $mutation=& $field $Document 'Mutation'
    if([string](& $field $mutation 'Outcome') -cne 'Success'){return 'its campaign did not complete'}
    $counts=& $field (& $field $mutation 'Mutation') 'Counts'
    foreach($status in 'Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending'){if((& $field $counts $status) -isnot [long]){return 'its report is malformed'}}
    if(!$counts.Killed -or $counts.Survived -or $counts.NoCoverage -or $counts.Timeout -or $counts.RuntimeError -or $counts.Pending){return 'it did not kill every mutant'}
    $measured=[DateTimeOffset]::MinValue
    if(![DateTimeOffset]::TryParse((Get-QuietEngineMutationOrigin -Document $Document).StartedUtc,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$measured)){return 'its report is malformed'}
    if(($Now-$measured).TotalDays -gt 30){return 'its mutants ran more than 30 days ago'}
}

function Restore-QuietEngineMutationBatch {
    <#
    .SYNOPSIS
    Reuses the previous report of one mutation batch when every input of the campaign is unchanged; runs no mutant.
    .DESCRIPTION
    Writes the report of this revision into the run directory, naming the revision whose mutants really ran, and returns
    the same summary as a measurement. When the previous report cannot be reused it says why, writes nothing and returns
    nothing: the caller then runs the batch. The report says in Planned whether the plan of the matrix restored it
    (Restore-QuietEngineMutationCampaign) or the job of the batch did.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Path
    Directory of the previous report of the batch, as its CI artifact holds it.
    .PARAMETER Batch
    Batch, from 1, of Get-QuietEngineMutationBatches.
    .PARAMETER BatchCount
    Number of batches the campaign is split into.
    .PARAMETER Concurrency
    Stryker workers of the campaign that would run.
    .PARAMETER Campaign
    Invocation-local memo of the checkout and campaign for a single matrix plan.
    .PARAMETER Planned
    The plan of the matrix restores the batch, so that no job runs for it.
    .PARAMETER RunDirectory
    New output directory; defaults to artifacts/engine-qualification/<UTC stamp>.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][int]$Batch,[Parameter(Mandatory)][int]$BatchCount,[Parameter(Mandatory)][int]$Concurrency,[string]$RunDirectory,[hashtable]$Campaign=@{},[switch]$Planned)
    if($Batch -gt $BatchCount){throw ('EngineBatchOutOfRange: '+$Batch+' of '+$BatchCount)}
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    $Path=[IO.Path]::GetFullPath($Path)
    $file=[IO.Path]::Combine($Path,'engine-qualification.json')
    if(![IO.File]::Exists($file)){Write-Host ('Mutation batch '+$Batch+' runs: it has no previous report');return}
    $document=try{[IO.File]::ReadAllText($file)|ConvertFrom-Json -Depth 64 -DateKind String}catch{$null}
    $started=[DateTime]::UtcNow
    if(!$Campaign.ContainsKey('Batches')){
        $Campaign.Batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $WorkspaceRoot -Count $BatchCount)
        $Campaign.Inputs=Get-QuietEngineMutationInputs -WorkspaceRoot $WorkspaceRoot -BatchCount $BatchCount -Concurrency $Concurrency
    }
    $selection=$Campaign.Batches[$Batch-1]
    $inputs=$Campaign.Inputs
    $refusal=Get-QuietEngineMutationReuseRefusal -Document $document -Files $selection.Files -Inputs $inputs -Now $started
    if($refusal){Write-Host ('Mutation batch '+$Batch+' runs: the previous report is not reused, '+$refusal);return}
    $origin=Get-QuietEngineMutationOrigin -Document $document
    $result=[ordered]@{
        SchemaVersion=1
        Revision=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD')
        Dirty=![string]::IsNullOrWhiteSpace((Read-QuietRepositoryValue $WorkspaceRoot @('status','--porcelain=v1')))
        Host=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        StartedUtc=$started.ToString('o')
        Tools=[ordered]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'}
        Batch=[pscustomobject]@{Index=$selection.Index;Count=$selection.Count;Files=$selection.Files}
        MutationInputs=$inputs
        Reused=$origin
        Planned=[bool]$Planned
        Coverage=$null
        Mutation=$document.Mutation
        Blockers=@()
        RunDirectory=Initialize-QuietEngineRunDirectory -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Started $started
    }
    # The Stryker reports follow, so that the artifact of this run still shows every mutant.
    $stryker=[IO.Path]::Combine($Path,'mutation','stryker')
    if([IO.Directory]::Exists($stryker)){
        $target=[IO.Path]::Combine($result.RunDirectory,'mutation')
        [void][IO.Directory]::CreateDirectory($target)
        Copy-Item -LiteralPath $stryker -Destination $target -Recurse
    }
    Write-Host ('Mutation batch '+$Batch+' is reused from revision '+$origin.Revision+', whose mutants ran on '+$origin.StartedUtc)
    Complete-QuietEngineQualification -Result $result
}

function Restore-QuietEngineMutationCampaign {
    <#
    .SYNOPSIS
    Restores, before the matrix of the campaign is expanded, every batch whose report in an earlier campaign still
    stands for this checkout, and returns the batches left to the batch jobs.
    .DESCRIPTION
    Reads every engine-qualification.json below Path, in ordinal path order, and keeps those of this host that split
    the campaign into BatchCount batches. A batch tries its reports in that order (Restore-QuietEngineMutationBatch)
    until one stands: after a rerun, an earlier campaign can hold two reports of one batch. A restored batch gets the
    directory batch-<index> of RunDirectory and a report marked Planned, which Merge-QuietEngineQualification -Pending
    tells from the report of a batch job. A report that cannot be read is ignored: its batch runs.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Path
    Directory of the reports of an earlier campaign; a missing directory holds none.
    .PARAMETER BatchCount
    Number of batches the campaign is split into.
    .PARAMETER Concurrency
    Stryker workers of the campaign that would run.
    .PARAMETER RunDirectory
    Directory that receives one directory per restored batch.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][ValidateRange(1,64)][int]$BatchCount,[Parameter(Mandatory)][int]$Concurrency,[Parameter(Mandatory)][string]$RunDirectory)
    $reports=[Collections.Generic.List[object]]::new()
    if([IO.Directory]::Exists($Path)){
        $files=[string[]]@(Get-ChildItem -LiteralPath $Path -Filter 'engine-qualification.json' -Recurse -File|ForEach-Object {$_.FullName})
        [Array]::Sort($files,[StringComparer]::Ordinal)
        foreach($file in $files){
            try{
                $document=[IO.File]::ReadAllText($file)|ConvertFrom-Json -Depth 64 -DateKind String
                # A report of another split or of another host never stands.
                if($document.Batch.Count -eq $BatchCount -and $document.Host -ceq [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier){
                    $reports.Add([pscustomobject]@{Index=[int]$document.Batch.Index;Directory=[IO.Path]::GetDirectoryName($file)})
                }
            }catch{Write-Host ('Ignoring a batch report that cannot be read: '+$file)}
        }
    }
    $pending=[Collections.Generic.List[int]]::new()
    $reused=[Collections.Generic.List[int]]::new()
    $campaign=@{}
    foreach($index in 1..$BatchCount){
        $restored=$null
        foreach($report in $reports){
            if($report.Index -ne $index){continue}
            $restored=Restore-QuietEngineMutationBatch -WorkspaceRoot $WorkspaceRoot -Path $report.Directory -Batch $index -BatchCount $BatchCount -Concurrency $Concurrency -RunDirectory ([IO.Path]::Combine($RunDirectory,('batch-'+$index))) -Campaign $campaign -Planned
            if($restored){break}
        }
        if($restored){$reused.Add($index)}else{$pending.Add($index)}
    }
    [pscustomobject]@{Pending=$pending.ToArray();Reused=$reused.ToArray()}
}

function Merge-QuietEngineQualification {
    <#
    .SYNOPSIS
    Merges the engine-qualification.json of every batch of one mutation campaign into one report of the whole engine,
    or the coverage reports of several hosts into one coverage report (Merge-QuietEngineCoverage).
    .DESCRIPTION
    Coverage reports are recognised when every input has coverage and neither a batch nor a mutation.
    Refuses a report of another revision, a missing or repeated batch, a batch whose files differ from the batches of
    this checkout, and a file counted by two batches. A failed batch stays a failure: its mutants are not counted,
    the merged mutation is partial and failed. Writes engine-qualification.json and report.md like a measurement.
    .PARAMETER WorkspaceRoot
    Checkout of the measured revision.
    .PARAMETER Path
    engine-qualification.json of each batch, or directories searched for it.
    .PARAMETER RunDirectory
    New output directory; defaults to artifacts/engine-qualification/<UTC stamp>-merged.
    .PARAMETER Pending
    The batches that the plan of this run attempt left to the batch jobs, as Restore-QuietEngineMutationCampaign
    returns them and as JSON, such as [3,7]. A batch that it names is read from the report of its job, any other
    batch from the report that the plan restored (Planned), and a report of the other kind is ignored: an earlier
    attempt of the run left it. An empty text says that no plan ran, so every batch is read from the report of its
    job. Without the parameter every report counts.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string[]]$Path,[string]$RunDirectory,[AllowEmptyString()][string]$Pending)
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    $started=[DateTime]::UtcNow
    # A report is read as written: strict mode refuses a missing member, so every member is read through this.
    $field={param($Object,[string]$Name)if($null -ne $Object -and $Object.PSObject.Properties[$Name]){$Object.$Name}}
    $inputs=[Collections.Generic.List[object]]::new()
    foreach($entry in $Path){
        $full=[IO.Path]::GetFullPath($entry)
        $found=if([IO.Directory]::Exists($full)){@(Get-ChildItem -LiteralPath $full -Filter 'engine-qualification.json' -Recurse -File|ForEach-Object {$_.FullName}|Sort-Object)}elseif([IO.File]::Exists($full)){@($full)}else{throw ('EngineMergeInputMissing: '+$entry)}
        foreach($file in $found){
            try{$document=[IO.File]::ReadAllText($file)|ConvertFrom-Json -Depth 64}catch{throw ('EngineMergeInputMalformed: '+$file)}
            if((& $field $document 'SchemaVersion') -ne 1){throw ('EngineMergeInputMalformed: '+$file)}
            $inputs.Add([pscustomobject]@{Path=$file;Document=$document})
        }
    }
    if(!$inputs.Count){throw 'EngineMergeInputMissing: no engine-qualification.json'}
    $revision=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD')
    foreach($item in $inputs){if([string](& $field $item.Document 'Revision') -cne $revision){throw ('EngineMergeRevisionMismatch: '+$item.Path)}}
    # Coverage reports, one per host, join into one coverage report; anything else must be the batches of a campaign.
    $hostReports=@($inputs|Where-Object {$null -eq (& $field $_.Document 'Batch') -and $null -eq (& $field $_.Document 'Mutation') -and $null -ne (& $field $_.Document 'Coverage')})
    $planned=$PSBoundParameters.ContainsKey('Pending')
    if($hostReports.Count -eq $inputs.Count){
        # Only a mutation campaign has a plan: a list of its batches beside coverage reports names nothing.
        if($planned){throw 'EngineMergePendingWithoutBatches'}
        return Merge-QuietEngineCoverage -WorkspaceRoot $WorkspaceRoot -Inputs $inputs.ToArray() -Revision $revision -RunDirectory $RunDirectory -Started $started
    }
    $batches=foreach($item in $inputs){
        $batch=& $field $item.Document 'Batch'
        if($null -eq (& $field $item.Document 'Mutation')){throw ('EngineMergeInputMalformed: '+$item.Path)}
        if($null -eq $batch -or (& $field $batch 'Index') -isnot [long] -or (& $field $batch 'Count') -isnot [long]){throw ('EngineMergeNotBatch: '+$item.Path)}
        [pscustomobject]@{Path=$item.Path;Document=$item.Document;Index=[int]$batch.Index;Count=[int]$batch.Count;Files=[string[]]@(& $field $batch 'Files');Planned=[bool](& $field $item.Document 'Planned')}
    }
    $inputs=@($batches)
    $count=$inputs[0].Count
    foreach($item in $inputs){if($item.Count -ne $count){throw ('EngineMergeBatchCountMismatch: '+$item.Path)}}
    if($planned){
        # A rerun leaves in the run the reports of its earlier attempts, of this revision too: a batch that a job
        # measured and that the plan now restores, or the reverse. The plan of this attempt says which one stands.
        $every=[string]::IsNullOrWhiteSpace($Pending)
        $left=[Collections.Generic.HashSet[int]]::new()
        if(!$every){
            $numbers=try{ConvertFrom-Json -InputObject $Pending -NoEnumerate}catch{$null}
            if($numbers -isnot [array]){throw ('EngineMergePendingInvalid: '+$Pending)}
            foreach($number in $numbers){
                if($number -isnot [long] -or $number -lt 1 -or $number -gt $count -or !$left.Add([int]$number)){throw ('EngineMergePendingInvalid: '+$Pending)}
            }
        }
        $inputs=@($inputs|Where-Object {$_.Planned -ne ($every -or $left.Contains($_.Index))})
    }
    $byIndex=@{}
    foreach($item in $inputs){
        if($item.Index -lt 1 -or $item.Index -gt $count){throw ('EngineMergeBatchOutOfRange: '+$item.Path)}
        if($byIndex.ContainsKey($item.Index)){throw ('EngineMergeBatchDuplicate: '+$item.Index)}
        $byIndex[$item.Index]=$item
    }
    $expected=@(Get-QuietEngineMutationBatches -WorkspaceRoot $WorkspaceRoot -Count $count)
    foreach($batch in $expected){
        if(!$byIndex.ContainsKey($batch.Index)){throw ('EngineMergeBatchMissing: '+$batch.Index+' of '+$count)}
        if(($byIndex[$batch.Index].Files -join "`n") -cne ($batch.Files -join "`n")){throw ('EngineMergeBatchFilesMismatch: '+$batch.Index)}
    }
    $known=@('Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending')
    $counts=[ordered]@{};foreach($status in $known){$counts[$status]=0}
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $undetected=[Collections.Generic.List[object]]::new()
    $failed=[Collections.Generic.List[int]]::new()
    $rows=[Collections.Generic.List[object]]::new()
    foreach($batch in $expected){
        $item=$byIndex[$batch.Index]
        $mutation=$item.Document.Mutation
        $tally=& $field $mutation 'Mutation'
        $outcome=[string](& $field $mutation 'Outcome')
        $rows.Add([pscustomobject]@{Index=$batch.Index;Outcome=$outcome;Sources=$batch.Files.Count;Total=& $field $tally 'Total';Host=[string](& $field $item.Document 'Host');Reused=& $field (& $field $item.Document 'Reused') 'Revision'})
        if($outcome -cne 'Success' -or $null -eq $tally){$failed.Add($batch.Index);continue}
        $allowed=[Collections.Generic.HashSet[string]]::new([string[]]$batch.Files,[StringComparer]::Ordinal)
        foreach($status in $known){$counts[$status]+=[int](& $field $tally.Counts $status)}
        foreach($file in @(& $field $tally 'Files')){
            if(!$allowed.Contains($file)){throw ('EngineMergeFileOutsideBatch: '+$file)}
            if(!$seen.Add($file)){throw ('EngineMergeFileOverlap: '+$file)}
        }
        foreach($mutant in @(& $field $tally 'Undetected')){$undetected.Add($mutant)}
    }
    $files=[string[]]@($seen);[Array]::Sort($files,[StringComparer]::Ordinal)
    $first=$byIndex[1].Document
    $result=[ordered]@{
        SchemaVersion=1
        Revision=$revision
        Dirty=[bool]@($inputs|Where-Object {& $field $_.Document 'Dirty'}).Count
        Host=(@($rows|ForEach-Object {$_.Host}|Select-Object -Unique) -join ', ')
        StartedUtc=$started.ToString('o')
        Tools=[ordered]@{Coverlet=$null;Stryker=& $field (& $field $first 'Tools') 'Stryker'}
        Batch=$null
        Coverage=$null
        Mutation=[pscustomobject]@{
            Outcome=if($failed.Count){'Failed'}else{'Success'}
            ExitCode=$null
            ProcessOutcome=if($failed.Count){'Failed in batch '+($failed -join ', ')}else{'Success'}
            Mutate=@()
            Partial=[bool]$failed.Count
            Concurrency=& $field $first.Mutation 'Concurrency'
            SourceFiles=@()
            Mutation=ConvertTo-QuietMutationTally -Counts $counts -OutOfSelection 0 -Files $files -Undetected $undetected.ToArray()
            Report=$null
            Tail=@()
            Batches=$rows.ToArray()
        }
        Blockers=@()
        RunDirectory=Initialize-QuietEngineRunDirectory -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Started $started -Suffix '-merged'
    }
    Complete-QuietEngineQualification -Result $result
}

function Initialize-QuietEngineRunDirectory {
    # Creates the new, empty output directory of one measurement; refuses one that already holds files.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$RunDirectory,[Parameter(Mandatory)][DateTime]$Started,[string]$Suffix='')
    if([string]::IsNullOrWhiteSpace($RunDirectory)){$RunDirectory=[IO.Path]::Combine($WorkspaceRoot,'artifacts','engine-qualification',$Started.ToString('yyyyMMdd-HHmmss')+$Suffix)}
    $RunDirectory=[IO.Path]::GetFullPath($RunDirectory)
    if([IO.Directory]::Exists($RunDirectory) -and @([IO.Directory]::EnumerateFileSystemEntries($RunDirectory)).Count){throw ('EngineRunDirectoryNotEmpty: '+$RunDirectory)}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    $RunDirectory
}

function Complete-QuietEngineQualification {
    # Lists the blockers of one result, writes its JSON and Markdown into its run directory and returns its summary.
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Result)
    $Result.Blockers=Get-QuietEngineQualificationBlockers -Result ([pscustomobject]$Result)
    $json=[IO.Path]::Combine($Result.RunDirectory,'engine-qualification.json')
    $markdown=[IO.Path]::Combine($Result.RunDirectory,'report.md')
    Write-WorkspaceJson $json $Result
    Write-RunTextFile -Path $markdown -Text (Format-QuietEngineQualificationMarkdown -Result ([pscustomobject]$Result))
    [pscustomobject]@{
        LinePercent=$Result.Coverage?.Coverage?.LinePercent
        BranchPercent=$Result.Coverage?.Coverage?.BranchPercent
        MutationScore=$Result.Mutation?.Mutation?.StrykerScore
        KilledPercent=$Result.Mutation?.Mutation?.KilledPercent
        Survivors=if($Result.Mutation -and $Result.Mutation.Mutation){$Result.Mutation.Mutation.Counts.Survived+$Result.Mutation.Mutation.Counts.NoCoverage}else{$null}
        Partial=[bool]($Result.Mutation -and $Result.Mutation.Partial)
        Failed=[bool](($Result.Coverage -and $Result.Coverage.Outcome -cne 'Success') -or ($Result.Mutation -and $Result.Mutation.Outcome -cne 'Success'))
        Json=$json
        Markdown=$markdown
    }
}

function Format-QuietEngineQualificationMarkdown {
    <#
    .SYNOPSIS
    Renders one engine measurement as Markdown: scope, line and branch coverage, mutation, and what blocks qualification.
    .PARAMETER Result
    Result of Invoke-QuietEngineQualification.
    .PARAMETER Limit
    Most files and undetected mutants listed.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result,[ValidateRange(1,10000)][int]$Limit=60)
    # Percentages read the same in every locale: a dot, at most two decimals, n/a when nothing was measured.
    $percent={param($value)if($null -eq $value){'n/a'}else{([double]$value).ToString('0.##',[Globalization.CultureInfo]::InvariantCulture)}}
    $lines=[Collections.Generic.List[string]]::new()
    $lines.Add('# Engine coverage and mutation')
    $lines.Add('')
    $lines.Add(('Revision `{0}`{1}, {2}, {3}.' -f $Result.Revision,$(if($Result.Dirty){' with uncommitted changes'}else{''}),$Result.Host,$Result.StartedUtc))
    $lines.Add('')
    $lines.Add('Scope: `Quietly.Engine` as the C# engine case runner exercises it, in its four modes. Not measured here: the PowerShell Core suite, the isolated engine process it starts, native PTY. Excluded: compiler-generated sources under `obj/`.')
    $lines.Add('')
    $coverage=$Result.Coverage
    if($coverage){
        $lines.Add('## Coverage ('+$Result.Tools.Coverlet+')')
        $lines.Add('')
        foreach($previous in $Result.PSObject.Properties['ReusedHosts']?.Value){
            $lines.Add(('Reused {0} from run {1}, attempt {2}, revision `{3}`.' -f $previous.Host,$previous.RunId,$previous.RunAttempt,$previous.Revision))
            $lines.Add('')
        }
        $lines.Add('| Measure | Covered | Valid | Percent |')
        $lines.Add('| --- | ---: | ---: | ---: |')
        $lines.Add(('| Lines | {0} | {1} | {2} % |' -f $coverage.Coverage.LinesCovered,$coverage.Coverage.LinesValid,(& $percent $coverage.Coverage.LinePercent)))
        $lines.Add(('| Branches | {0} | {1} | {2} % |' -f $coverage.Coverage.BranchesCovered,$coverage.Coverage.BranchesValid,(& $percent $coverage.Coverage.BranchPercent)))
        $lines.Add('')
        $lines.Add('| Mode | Outcome | Passed | Failed |')
        $lines.Add('| --- | --- | ---: | ---: |')
        foreach($mode in $coverage.Modes){$lines.Add(('| {0} | {1} | {2} | {3} |' -f $mode.Name,$mode.Outcome,$mode.Passed,$mode.Failed))}
        $lines.Add('')
        $gaps=@($coverage.Coverage.Files|Where-Object {$_.LinesMissed -gt 0 -or $_.BranchesMissed -gt 0})
        $lines.Add(('Files below 100 %: {0} of {1}.' -f $gaps.Count,@($coverage.Coverage.Files).Count))
        if($gaps.Count){
            $lines.Add('')
            $lines.Add('| File | Lines missed | Branches missed |')
            $lines.Add('| --- | ---: | ---: |')
            foreach($file in @($gaps|Select-Object -First $Limit)){$lines.Add(('| `{0}` | {1} of {2} | {3} of {4} |' -f $file.File,$file.LinesMissed,$file.Lines,$file.BranchesMissed,$file.Branches))}
            if($gaps.Count -gt $Limit){$lines.Add(('| {0} more in engine-qualification.json | | |' -f ($gaps.Count-$Limit)))}
        }
        $lines.Add('')
    }
    else{$lines.Add('## Coverage');$lines.Add('');$lines.Add('Not run.');$lines.Add('')}
    $mutation=$Result.Mutation
    if($mutation){
        $lines.Add('## Mutation ('+$Result.Tools.Stryker+', VSTest runner)')
        $lines.Add('')
        # A batch, or a merge of batches, names its selection by count: the globs of a batch list every file.
        $batch=if($Result.PSObject.Properties['Batch']){$Result.Batch}
        $batches=@(if($mutation.PSObject.Properties['Batches']){$mutation.Batches})
        $selection=if($batch){'batch {0} of {1}, {2} engine sources (partial)' -f $batch.Index,$batch.Count,@($batch.Files).Count}
            elseif($batches.Count){'every engine source, merged from {0} batches{1}' -f $batches.Count,$(if($mutation.Partial){' (partial: a batch failed)'}else{''})}
            elseif($mutation.Partial){'`'+(@($mutation.Mutate) -join '`, `')+'` (partial)'}
            else{'every engine source'}
        $lines.Add('Selection: '+$selection+'. Process: '+$mutation.ProcessOutcome+'.')
        if($Result.PSObject.Properties['Reused'] -and $Result.Reused){
            $lines.Add('')
            $lines.Add(('No mutant ran in this run: every input of the campaign is unchanged since revision `{0}`, whose mutants ran on {1}.' -f $Result.Reused.Revision,$Result.Reused.StartedUtc))
        }
        $lines.Add('')
        if($batches.Count){
            $lines.Add('| Batch | Outcome | Sources | Mutants | Host |')
            $lines.Add('| ---: | --- | ---: | ---: | --- |')
            foreach($row in $batches){
                $outcome=$row.Outcome
                if($row.PSObject.Properties['Reused'] -and $row.Reused){$outcome+=', reused from `'+$row.Reused+'`'}
                $lines.Add(('| {0} | {1} | {2} | {3} | {4} |' -f $row.Index,$outcome,$row.Sources,$(if($null -eq $row.Total){'n/a'}else{$row.Total}),$row.Host))
            }
            $lines.Add('')
        }
        if($mutation.Mutation){
            $m=$mutation.Mutation
            $lines.Add(('Files in the selection: {0}. Mutants outside it, not counted: {1}.' -f @($m.Files).Count,$m.OutOfSelection))
            $lines.Add('')
            $lines.Add('| Status | Mutants |')
            $lines.Add('| --- | ---: |')
            foreach($property in $m.Counts.PSObject.Properties){$lines.Add(('| {0} | {1} |' -f $property.Name,$property.Value))}
            $lines.Add(('| Total | {0} |' -f $m.Total))
            $lines.Add('')
            $lines.Add(('Stryker score (timeouts as detected): {0} %. Killed over valid mutants (timeouts and runtime errors not killed): {1} %.' -f (& $percent $m.StrykerScore),(& $percent $m.KilledPercent)))
            if($m.Undetected.Count){
                $lines.Add('')
                $lines.Add('| File | Line | Status | Mutator | Replacement |')
                $lines.Add('| --- | ---: | --- | --- | --- |')
                foreach($item in @($m.Undetected|Select-Object -First $Limit)){$lines.Add(('| `{0}` | {1} | {2} | {3} | `{4}` |' -f $item.File,$item.Line,$item.Status,$item.Mutator,($item.Replacement -replace '\|','\|' -replace '`',"'" -replace '\r?\n',' ')))}
                if($m.Undetected.Count -gt $Limit){$lines.Add(('| {0} more in engine-qualification.json | | | | |' -f ($m.Undetected.Count-$Limit)))}
            }
        }
        else{$lines.Add('No Stryker report was produced.')}
        $lines.Add('')
    }
    else{$lines.Add('## Mutation');$lines.Add('');$lines.Add('Not run: mutation is an explicit campaign (`-Measure Mutation`).');$lines.Add('')}
    $lines.Add('## Qualification')
    $lines.Add('')
    if($Result.Blockers.Count){foreach($blocker in $Result.Blockers){$lines.Add('- '+$blocker)}}else{$lines.Add('- Nothing blocks within the measured scope.')}
    $lines.Add('- A local measurement is a checkpoint, never qualification evidence.')
    ($lines -join "`n")+"`n"
}

function Get-QuietEngineQualificationBlockers {
    <#
    .SYNOPSIS
    Lists what keeps one measurement from the 100 % line, branch and mutation requirements of the qualification.
    .PARAMETER Result
    Result with Coverage and Mutation, either possibly null.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result)
    $blockers=[Collections.Generic.List[string]]::new()
    if(!$Result.Coverage){$blockers.Add('Coverage not measured.')}
    else{
        if($Result.Coverage.Outcome -cne 'Success'){$blockers.Add('A runner mode failed under coverage: '+(@($Result.Coverage.Modes|Where-Object {$_.Outcome -cne 'Success' -or $_.Failed -gt 0 -or !$_.Summary}|ForEach-Object {$_.Name}) -join ', ')+'.')}
        $c=$Result.Coverage.Coverage
        if($c.LinesCovered -lt $c.LinesValid){$blockers.Add(('{0} of {1} lines not covered.' -f ($c.LinesValid-$c.LinesCovered),$c.LinesValid))}
        if($c.BranchesCovered -lt $c.BranchesValid){$blockers.Add(('{0} of {1} branches not covered.' -f ($c.BranchesValid-$c.BranchesCovered),$c.BranchesValid))}
    }
    if(!$Result.Mutation){$blockers.Add('Mutation not measured.')}
    else{
        if($Result.Mutation.Outcome -cne 'Success'){$blockers.Add('Stryker.NET did not complete: '+$Result.Mutation.ProcessOutcome+'.')}
        if($Result.Mutation.Partial){$blockers.Add('Mutation selection is partial.')}
        $m=$Result.Mutation.Mutation
        if($m){
            foreach($status in 'Survived','NoCoverage','Timeout','RuntimeError','CompileError'){if($m.Counts.$status){$blockers.Add(('{0} {1} mutants.' -f $m.Counts.$status,$status))}}
        }
    }
    $blockers.Add('The PowerShell Core suite and native PTY paths are outside this scope.')
    ,$blockers.ToArray()
}

function Invoke-QuietEngineQualification {
    <#
    .SYNOPSIS
    Measures line and branch coverage, and optionally the mutation score, of the C# engine; writes JSON and Markdown.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER Measure
    Coverage, Mutation, or both. Mutation is a campaign and never runs unless named.
    .PARAMETER Mutate
    Stryker mutate globs that bound a mutation run; the result is then partial.
    .PARAMETER Concurrency
    Stryker workers.
    .PARAMETER RunDirectory
    New output directory; defaults to artifacts/engine-qualification/<UTC stamp>.
    .PARAMETER ToolsDirectory
    Pinned tool cache; defaults to .cache/engine-tools.
    .PARAMETER Offline
    Requires the pinned tools in the cache.
    .PARAMETER TimeoutSeconds
    Deadline of each coverage mode and of the mutation campaign.
    .PARAMETER Batch
    Mutates only this batch (from 1) of Get-QuietEngineMutationBatches; requires BatchCount and Mutation, not Mutate.
    .PARAMETER BatchCount
    Number of batches the campaign is split into.
    .PARAMETER StrykerVerbosity
    Console log level of Stryker during a mutation campaign: info, debug or trace.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[ValidateSet('Coverage','Mutation',IgnoreCase=$false)][ValidateCount(1,2)][string[]]$Measure=@('Coverage'),[AllowEmptyCollection()][string[]]$Mutate=@(),[ValidateRange(1,64)][int]$Batch,[ValidateRange(1,64)][int]$BatchCount,[ValidateRange(1,64)][int]$Concurrency=2,[string]$RunDirectory,[string]$ToolsDirectory,[switch]$Offline,[ValidateRange(60,7200)][int]$TimeoutSeconds=7200,[ValidateSet('info','debug','trace',IgnoreCase=$false)][string]$StrykerVerbosity='info')
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    # PSMutant-Equivalent: -ccontains -> -contains: the ValidateSet of Measure refuses a name in another case.
    $withCoverage=$Measure -ccontains 'Coverage'
    # PSMutant-Equivalent: -ccontains -> -contains: the ValidateSet of Measure refuses a name in another case.
    $withMutation=$Measure -ccontains 'Mutation'
    if($Mutate.Count -and !$withMutation){throw 'EngineMutateRequiresMutation'}
    $selection=$null
    if($PSBoundParameters.ContainsKey('Batch') -or $PSBoundParameters.ContainsKey('BatchCount')){
        if(!$PSBoundParameters.ContainsKey('Batch') -or !$PSBoundParameters.ContainsKey('BatchCount')){throw 'EngineBatchIncomplete: name both -Batch and -BatchCount'}
        if(!$withMutation){throw 'EngineBatchRequiresMutation'}
        if($Mutate.Count){throw 'EngineBatchConflictsWithMutate'}
        if($Batch -gt $BatchCount){throw ('EngineBatchOutOfRange: '+$Batch+' of '+$BatchCount)}
        $selection=@(Get-QuietEngineMutationBatches -WorkspaceRoot $WorkspaceRoot -Count $BatchCount)[$Batch-1]
        $Mutate=$selection.Mutate
    }
    $started=[DateTime]::UtcNow
    $RunDirectory=Initialize-QuietEngineRunDirectory -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Started $started
    if([string]::IsNullOrWhiteSpace($ToolsDirectory)){$ToolsDirectory=[IO.Path]::Combine($WorkspaceRoot,'.cache','engine-tools')}
    $tools=@()
    if($withCoverage){$tools+='coverlet'}
    if($withMutation){$tools+='stryker'}
    $packages=@(Get-RunEngineQualificationPackages -Tool $tools)
    $cache=Initialize-RunToolCache -OutputDirectory $ToolsDirectory -Packages $packages -Offline:$Offline
    $result=[ordered]@{
        SchemaVersion=1
        Revision=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD')
        Dirty=![string]::IsNullOrWhiteSpace((Read-QuietRepositoryValue $WorkspaceRoot @('status','--porcelain=v1')))
        Host=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        StartedUtc=$started.ToString('o')
        Tools=[ordered]@{Coverlet=$(if($withCoverage){'coverlet.console 10.1.1'}else{$null});Stryker=$(if($withMutation){'dotnet-stryker 5.2.0'}else{$null})}
        Batch=if($selection){[pscustomobject]@{Index=$selection.Index;Count=$selection.Count;Files=$selection.Files}}else{$null}
        MutationInputs=if($selection){Get-QuietEngineMutationInputs -WorkspaceRoot $WorkspaceRoot -BatchCount $BatchCount -Concurrency $Concurrency}else{$null}
        Coverage=$null
        Mutation=$null
        Blockers=@()
        RunDirectory=$RunDirectory
    }
    if($withCoverage){$result.Coverage=Invoke-QuietEngineCoverage -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Coverlet $cache.Paths['coverlet.console'] -TimeoutSeconds ([math]::Min($TimeoutSeconds,3600))}
    if($withMutation){
        $mutation=@{WorkspaceRoot=$WorkspaceRoot;RunDirectory=$RunDirectory;Stryker=$cache.Paths['dotnet-stryker'];Mutate=$Mutate;Concurrency=$Concurrency;TimeoutSeconds=$TimeoutSeconds;Verbosity=$StrykerVerbosity}
        if($selection){$mutation.Selected=$selection.Files}
        $result.Mutation=Invoke-QuietEngineMutation @mutation
    }
    Complete-QuietEngineQualification -Result $result
}

function Get-QuietEngineQualificationShortfall {
    <#
    .SYNOPSIS
    Lists the measured figures of one engine measurement that are under a target percentage.
    .DESCRIPTION
    Reads LinePercent, BranchPercent and KilledPercent, in that order, and returns '<figure> <value> %' for each one
    under -Target, with an invariant decimal point. KilledPercent is the mutation figure because the qualification
    blocks on a timeout or a runtime error as on a survivor; it is never above the Stryker score, so a run that meets
    the target on it meets it on the score as well. A figure the run did not measure is null and falls short of
    nothing.
    .PARAMETER Outcome
    Summary returned by Invoke-QuietEngineQualification or Merge-QuietEngineQualification.
    .PARAMETER Target
    Percentage, 0 to 100, that every measured figure must reach.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Outcome,[Parameter(Mandatory)][ValidateRange(0,100)][double]$Target)
    foreach($figure in @([pscustomobject]@{Name='lines';Value=$Outcome.LinePercent},[pscustomobject]@{Name='branches';Value=$Outcome.BranchPercent},[pscustomobject]@{Name='killed mutants';Value=$Outcome.KilledPercent})){
        if($null -ne $figure.Value -and [double]$figure.Value -lt $Target){'{0} {1} %' -f $figure.Name,([double]$figure.Value).ToString([Globalization.CultureInfo]::InvariantCulture)}
    }
}
Export-ModuleMember -Function Get-QuietEngineCaseModes, Get-QuietEngineQualificationShortfall, ConvertTo-QuietEngineCommandLine, ConvertFrom-QuietEngineCaseSummary, Get-QuietEngineCoverageArguments, ConvertFrom-QuietCoverletReport, Read-QuietCoveragePoints, Write-QuietCoveragePoints, Merge-QuietCoveragePoints, ConvertTo-QuietCoverageTotals, Invoke-QuietEngineEnvironment, Invoke-QuietEngineCoverage, Copy-QuietEngineMutationSources, New-QuietEngineStrykerConfig, ConvertFrom-QuietStrykerReport, Invoke-QuietEngineMutation, Get-QuietEngineMutationSources, Get-QuietEngineMutationBatches, Get-QuietEngineMutationInputs, Get-QuietEngineMutationReuseRefusal, Restore-QuietEngineMutationBatch, Restore-QuietEngineMutationCampaign, Merge-QuietEngineQualification, Format-QuietEngineQualificationMarkdown, Get-QuietEngineQualificationBlockers, Invoke-QuietEngineQualification
