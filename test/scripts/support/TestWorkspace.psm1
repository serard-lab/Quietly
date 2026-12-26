#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Locates the scripts under test and builds isolated fixture workspaces for script tests.

function Get-QuietTestScriptsRoot {
    <#
    .SYNOPSIS
    Returns the scripts root under test: QUIETLY_SCRIPTS_ROOT (a mutated copy) or the repository scripts directory.
    #>
    if(![string]::IsNullOrWhiteSpace($env:QUIETLY_SCRIPTS_ROOT)){return [IO.Path]::GetFullPath($env:QUIETLY_SCRIPTS_ROOT)}
    return [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..','..','scripts'))
}

function Get-QuietTestWorkspaceRoot {
    <#
    .SYNOPSIS
    Returns the repository root (QUIETLY_WORKSPACE_ROOT when set by the runner).
    #>
    if(![string]::IsNullOrWhiteSpace($env:QUIETLY_WORKSPACE_ROOT)){return [IO.Path]::GetFullPath($env:QUIETLY_WORKSPACE_ROOT)}
    return [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..','..'))
}

function Import-QuietTestLibrary {
    <#
    .SYNOPSIS
    Imports scripts/lib/<Name>.psm1 from the scripts root under test, globally, replacing a previous import.
    .DESCRIPTION
    Also removes every other copy of the library from the scope of the caller, wherever it was loaded from, such as one
    that an earlier test file imported into the scope all test files share, or one that a checkout script that a test
    ran from a copy of the workspace imported there from that copy. Doubles bound to the imported library would miss such a
    copy, so the tests could reach the real host. When another module provides some of its functions in that scope,
    such as Common, which re-exports those of Ci.Process from its own copy and which a script that a test runs in
    this process imports there, it imports the library into that scope too, so the library comes first. Throws
    QuietTestLibraryShadowed when a function of the library still resolves elsewhere. When the scripts
    under test are a copy, such as a mutation sandbox, it also unloads the workspace's own copy of the library, which a
    checkout script that a test runs may have imported: Pester refuses to bind a double by module name to two copies.
    .PARAMETER Name
    Library base name, for example CiImpact.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9.-]*$')][string]$Name)
    $path=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib',$Name+'.psm1')
    if(![IO.File]::Exists($path)){throw "QuietTestLibraryMissing: $Name"}
    $workspaceCopy=[IO.Path]::GetFullPath([IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'scripts','lib',$Name+'.psm1'))
    if($workspaceCopy -ne [IO.Path]::GetFullPath($path)){Get-Module -Name $Name -All|Where-Object {$_.Path -eq $workspaceCopy}|Remove-Module -Force}
    # A caller outside any module uses the global scope, where a forced import replaces every other copy by itself.
    $caller=$PSCmdlet.SessionState.Module
    # The runner creates that scope inside the library Invoke-ScriptsTests. When the tests of that library ask for it, the
    # running copy stays: removing it would take the scope, with every function the tests imported, along.
    # A copy from another path counts too: a checkout script that a test runs from a copy of the workspace imports its
    # libraries from that copy, and Pester refuses to bind a double by module name to two modules of that name.
    if($caller){& $caller {param($name,$caller)
        Get-Module|Where-Object {$_.Name -eq $name -and $_.NestedModules -notcontains $caller}|Remove-Module -Force
    } $Name $caller}
    $library=Import-Module $path -Force -DisableNameChecking -Global -ErrorAction Stop -PassThru
    if($caller -and $library.ExportedFunctions.Count){
        # The caller's own lookup decides what its tests run, so it has the last word. A function that the tests
        # define themselves stays theirs; one that another module provides there is stale.
        $find={param($names,$library,$caller)
            Get-Command -Name $names -CommandType Function -ErrorAction Ignore|
                Where-Object {$_.Module -and ![object]::ReferenceEquals($_.Module,$library) -and ![object]::ReferenceEquals($_.Module,$caller)}|ForEach-Object {$_.Name}
        }
        $names=[string[]]$library.ExportedFunctions.Keys
        # A script that a test runs in this process imports its libraries into that scope, and one may re-export
        # functions of this library from its own copy, as Common does for Ci.Process: importing the library there
        # too, for those functions only, puts it first.
        $relayed=@(& $caller $find $names $library $caller)
        if($relayed.Count){& $caller {param($library,$relayed)Import-Module -ModuleInfo $library -Function $relayed -DisableNameChecking -ErrorAction Stop} $library $relayed}
        $stale=@(& $caller $find $names $library $caller)
        if($stale.Count){throw ('QuietTestLibraryShadowed: '+$library.Name+': '+($stale -join ', '))}
    }
    $library
}

function New-QuietTestFile {
    <#
    .SYNOPSIS
    Writes a UTF-8 (no BOM, LF) fixture file, creating its directory.
    .PARAMETER Path
    Destination file.
    .PARAMETER Text
    File content.
    #>
    param([Parameter(Mandatory)][string]$Path,[AllowEmptyString()][string]$Text='')
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)))
    [IO.File]::WriteAllText($Path,$Text.Replace("`r`n","`n"),[Text.UTF8Encoding]::new($false))
    return [IO.Path]::GetFullPath($Path)
}

function Copy-QuietTestDirectory {
    <#
    .SYNOPSIS
    Copies a fixture directory tree, files and empty directories, to a destination that must not exist yet.
    .DESCRIPTION
    Lets a test file build an expensive fixture once, in BeforeAll, and give each test its own copy. Absolute paths
    recorded inside the copy, such as a Git remote URL or a worktree link, still name the source: the caller fixes them.
    .PARAMETER Source
    Directory built once.
    .PARAMETER Destination
    New directory receiving the copy.
    #>
    param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination)
    $from=[IO.Path]::GetFullPath($Source);$to=[IO.Path]::GetFullPath($Destination)
    if(![IO.Directory]::Exists($from)){throw "QuietTestDirectoryMissing: $from"}
    if([IO.Directory]::Exists($to) -or [IO.File]::Exists($to)){throw "QuietTestDirectoryExists: $to"}
    [void][IO.Directory]::CreateDirectory($to)
    foreach($directory in [IO.Directory]::EnumerateDirectories($from,'*',[IO.SearchOption]::AllDirectories)){
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($to,[IO.Path]::GetRelativePath($from,$directory)))
    }
    foreach($file in [IO.Directory]::EnumerateFiles($from,'*',[IO.SearchOption]::AllDirectories)){
        [IO.File]::Copy($file,[IO.Path]::Combine($to,[IO.Path]::GetRelativePath($from,$file)))
    }
    return $to
}

function Get-QuietTestProcessTree {
    # One line per live process of the tree: identifier, parent, age in seconds and the start of its command line.
    param([Parameter(Mandatory)][int]$Id)
    $children=@{}
    foreach($process in Get-Process){$parent=try{$process.Parent.Id}catch{$null};if($parent){$children[$parent]=@($children[$parent])+$process}}
    $pending=[Collections.Generic.Queue[object]]::new()
    $pending.Enqueue((Get-Process -Id $Id -ErrorAction Ignore))
    while($pending.Count){
        $process=$pending.Dequeue()
        if(!$process){continue}
        try{
            $command=[string]$process.CommandLine
            '{0} (parent {1}, {2:0} s) {3}' -f $process.Id,$process.Parent.Id,([datetime]::Now-$process.StartTime).TotalSeconds,$command.Substring(0,[Math]::Min(400,$command.Length))
        }catch{[string]$process.Id+' ended'}
        foreach($child in $children[$process.Id]){$pending.Enqueue($child)}
    }
}

function Invoke-QuietTestScript {
    <#
    .SYNOPSIS
    Runs one entry point in a child pwsh and returns its exit code and captured output.
    .DESCRIPTION
    Processes is empty unless the child timed out: it then lists the command lines of the child tree, read just before
    the tree was killed, one per line and the child first. Its last lines name what the child was waiting for.
    .PARAMETER ScriptPath
    Entry point to run with -File.
    .PARAMETER ArgumentList
    Arguments after the script path.
    .PARAMETER Environment
    Extra environment variables for the child.
    .PARAMETER TimeoutSeconds
    Wall-clock limit; the child tree is killed and TimedOut set on expiry.
    #>
    param([Parameter(Mandatory)][string]$ScriptPath,[string[]]$ArgumentList=@(),[hashtable]$Environment=@{},[int]$TimeoutSeconds=600)
    $runner=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))
    $info=[Diagnostics.ProcessStartInfo]::new($runner)
    foreach($argument in @('-NoProfile','-NonInteractive','-File',$ScriptPath)+$ArgumentList){$info.ArgumentList.Add($argument)}
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true;$info.UseShellExecute=$false
    foreach($entry in $Environment.GetEnumerator()){$info.Environment[[string]$entry.Key]=[string]$entry.Value}
    $process=[Diagnostics.Process]::Start($info)
    try{
        $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
        $timedOut=!$process.WaitForExit($TimeoutSeconds*1000)
        $processes=''
        if($timedOut){$processes=(Get-QuietTestProcessTree -Id $process.Id) -join "`n";$process.Kill($true);$process.WaitForExit()}
        [pscustomobject]@{ExitCode=$process.ExitCode;TimedOut=$timedOut;Processes=$processes;Output=$stdout.GetAwaiter().GetResult();Error=$stderr.GetAwaiter().GetResult()}
    }finally{$process.Dispose()}
}

function Invoke-QuietTestEntryPoint {
    <#
    .SYNOPSIS
    Runs one entry point in a fresh pwsh with named arguments and returns {Results, Warnings, Error, Text}.
    .DESCRIPTION
    The child splats the arguments read from JSON (a switch is a $true value), collects its pipeline output as JSON
    objects, the messages of its warnings and the message of a terminating error. Text holds the standard output and
    error of the child. A child that writes no result file throws QuietTestEntryPointWroteNothing.
    .PARAMETER ScriptPath
    Entry point.
    .PARAMETER Arguments
    Named parameters of the entry point.
    .PARAMETER Directory
    Owned directory for the driver and the result files.
    .PARAMETER TimeoutSeconds
    Wall-clock limit of the child.
    #>
    param([Parameter(Mandatory)][string]$ScriptPath,[hashtable]$Arguments=@{},[Parameter(Mandatory)][string]$Directory,[int]$TimeoutSeconds=600)
    $driver=[IO.Path]::Combine($Directory,'entry-point-driver.ps1')
    if(![IO.File]::Exists($driver)){
        $null=New-QuietTestFile $driver @'
param([string]$Entry,[string]$Arguments,[string]$OutputPath)
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
$splat=$Arguments|ConvertFrom-Json -AsHashtable
$results=[Collections.Generic.List[object]]::new();$warnings=[Collections.Generic.List[string]]::new();$failure=$null
try{& $Entry @splat 3>&1|ForEach-Object {if($_ -is [Management.Automation.WarningRecord]){$warnings.Add($_.Message)}else{$results.Add($_)}}}catch{$failure=$_.Exception.Message}
[IO.File]::WriteAllText($OutputPath,(ConvertTo-Json -InputObject @{Results=$results.ToArray();Warnings=$warnings.ToArray();Error=$failure} -Depth 5),$utf8)

'@
    }
    $output=[IO.Path]::Combine($Directory,'entry-point-'+[guid]::NewGuid().ToString('N')+'.json')
    $child=Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @('-Entry',$ScriptPath,'-Arguments',(ConvertTo-Json -InputObject $Arguments -Compress -Depth 5),'-OutputPath',$output) -TimeoutSeconds $TimeoutSeconds
    if($child.TimedOut){
        $said=($child.Output+$child.Error).Trim()
        throw ('QuietTestEntryPointTimedOut: '+$ScriptPath+"`nProcesses:`n"+$child.Processes+"`nLast output:`n"+$said.Substring([Math]::Max(0,$said.Length-2000)))
    }
    if(![IO.File]::Exists($output)){throw ('QuietTestEntryPointWroteNothing: '+$child.Error)}
    $result=[IO.File]::ReadAllText($output)|ConvertFrom-Json
    [pscustomobject]@{Results=@($result.Results);Warnings=[string[]]@($result.Warnings);Error=$result.Error;Text=$child.Output+$child.Error}
}

function Get-QuietTestCompletion {
    <#
    .SYNOPSIS
    Returns the completion texts of a command line, computed by a child pwsh.
    .DESCRIPTION
    An argument completer imports its library into the scope that completes. In the test process that copy would stay
    and shadow the library of every later test file, so completion never runs there.
    .PARAMETER Line
    Command line completed at its end.
    .PARAMETER Directory
    Existing directory that receives the child's script.
    #>
    param([Parameter(Mandatory)][string]$Line,[Parameter(Mandatory)][string]$Directory)
    $script=New-QuietTestFile -Path ([IO.Path]::Combine($Directory,'complete-'+[guid]::NewGuid().ToString('N')+'.ps1')) -Text (@(
        'param([string]$Line)'
        'ConvertTo-Json -Compress -InputObject @((TabExpansion2 -inputScript $Line -cursorColumn $Line.Length).CompletionMatches.CompletionText)'
    ) -join "`n")
    $result=Invoke-QuietTestScript -ScriptPath $script -ArgumentList @($Line) -TimeoutSeconds 60
    if($result.ExitCode -ne 0){throw ('QuietTestCompletionFailed: '+$result.Error)}
    ConvertFrom-Json $result.Output
}

function Invoke-QuietTestAsPlatform {
    <#
    .SYNOPSIS
    Runs a script block while one imported library sees another platform through $IsWindows, $IsLinux and $IsMacOS.
    .DESCRIPTION
    The three automatic variables are shadowed in the module's script scope only, then restored, even after a failure.
    Other modules, Pester and the test itself keep the real platform. Real platform APIs keep their behaviour: a Unix
    file mode call still fails on Windows, which a test can then observe.
    .PARAMETER Module
    Library module returned by Import-QuietTestLibrary.
    .PARAMETER Platform
    Platform the module sees.
    .PARAMETER ScriptBlock
    Test body; its output is returned.
    #>
    param([Parameter(Mandatory)][Management.Automation.PSModuleInfo]$Module,[Parameter(Mandatory)][ValidateSet('Windows','Linux','MacOS')][string]$Platform,[Parameter(Mandatory)][scriptblock]$ScriptBlock)
    $set={param($Windows,$Linux,$MacOS)
        Set-Variable -Name IsWindows -Value $Windows -Force -Scope Script
        Set-Variable -Name IsLinux -Value $Linux -Force -Scope Script
        Set-Variable -Name IsMacOS -Value $MacOS -Force -Scope Script
    }
    $real=@($IsWindows,$IsLinux,$IsMacOS)
    & $Module $set ($Platform -ceq 'Windows') ($Platform -ceq 'Linux') ($Platform -ceq 'MacOS')
    try{& $ScriptBlock}finally{& $Module $set $real[0] $real[1] $real[2]}
}

function Start-QuietTestHttpResponder {
    <#
    .SYNOPSIS
    Answers a fixed number of HTTP requests on a loopback port with one status and body, so a real HTTP client runs offline.
    .PARAMETER StatusCode
    Status code of every answer.
    .PARAMETER Body
    Bytes of every answer body.
    .PARAMETER Requests
    Requests answered before the responder stops accepting.
    .PARAMETER Headers
    Additional response headers in dictionary order. An ordinal ordered dictionary can repeat a header with different casing.
    .PARAMETER ContentLength
    Length the answer announces when it differs from the body, as the answer to a HEAD does. Defaults to the length of the body.
    .OUTPUTS
    Uri of the responder, and Received: the head of each request it answered, its lines joined with LF, in arrival order.
    #>
    param([int]$StatusCode = 200, [byte[]]$Body = [byte[]]::new(0), [ValidateRange(1, 100)][int]$Requests = 1, [Collections.IDictionary]$Headers = @{}, [ValidateRange(-1, [long]::MaxValue)][long]$ContentLength = -1)
    if ($ContentLength -lt 0) { $ContentLength = $Body.Length }
    $extra = -join @(foreach ($name in $Headers.Keys) { $name + ': ' + $Headers[$name] + "`r`n" })
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $received = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    $shell = [powershell]::Create()
    $null = $shell.AddScript({
        param($Listener, [int]$Status, [byte[]]$Payload, [int]$Count, [string]$Extra, $Received, [long]$Announced)
        for ($index = 0; $index -lt $Count; $index++) {
            $client = $Listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
                $lines = [Collections.Generic.List[string]]::new()
                while ($line = $reader.ReadLine()) { $lines.Add($line) }
                $Received.Enqueue($lines -join "`n")
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $Status Fixture`r`nContent-Length: $Announced`r`nConnection: close`r`n$Extra`r`n")
                $stream.Write($head, 0, $head.Length)
                if ($Payload.Length) { $stream.Write($Payload, 0, $Payload.Length) }
                $stream.Flush()
            }
            finally { $client.Dispose() }
        }
    }).AddArgument($listener).AddArgument($StatusCode).AddArgument($Body).AddArgument($Requests).AddArgument($extra).AddArgument($received).AddArgument($ContentLength)
    $pending = $shell.BeginInvoke()
    [pscustomobject]@{ Uri = 'http://127.0.0.1:' + $listener.LocalEndpoint.Port + '/'; Listener = $listener; Shell = $shell; Pending = $pending; Received = $received }
}

function Stop-QuietTestHttpResponder {
    <#
    .SYNOPSIS
    Stops a responder from Start-QuietTestHttpResponder and releases its port and runspace.
    .PARAMETER Responder
    Object returned by Start-QuietTestHttpResponder.
    #>
    param([Parameter(Mandatory)]$Responder)
    try { $Responder.Listener.Stop() }
    finally {
        try { $null = $Responder.Shell.Stop() } catch { Write-Verbose ('Responder already stopped: ' + $_.Exception.Message) }
        $Responder.Shell.Dispose()
    }
}

function Use-QuietTestFunctionDouble {
    <#
    .SYNOPSIS
    Replaces commands inside one loaded library instance while an action runs, then restores them.
    .DESCRIPTION
    Mock -ModuleName refuses a module name that several loaded instances share, which happens when other libraries load
    their own copy. Each double is a uniquely named global function behind a script-scope alias of the replaced name, so
    that a dynamic module the library calls through, which resolves the alias, still finds its target. An alias
    wins over the library's own functions and over commands it imports, even when it imports them again during the
    action. Both are removed even when the action throws.
    .PARAMETER Module
    Library instance whose commands are replaced, for example the result of Import-QuietTestLibrary.
    .PARAMETER Doubles
    Command name to replacement body.
    .PARAMETER Action
    Runs while the doubles are in place; its output is returned.
    #>
    param([Parameter(Mandatory)][psmoduleinfo]$Module,[Parameter(Mandatory)][hashtable]$Doubles,[Parameter(Mandatory)][scriptblock]$Action)
    $installed=[Collections.Generic.List[string[]]]::new()
    try{
        foreach($name in @($Doubles.Keys)){
            if([string]$name -notmatch '^[A-Za-z][A-Za-z0-9-]*$'){throw "QuietTestDoubleNameInvalid: $name"}
            $target='QuietTestDouble'+[guid]::NewGuid().ToString('N')
            & $Module ([scriptblock]::Create('param($Body) if(Get-Alias -Name '+$name+' -Scope Script -ErrorAction Ignore){throw ''QuietTestDoubleAliasExists: '+$name+'''}; ${function:global:'+$target+'}=$Body; Set-Alias -Name '+$name+' -Value '+$target+' -Scope Script')) $Doubles[$name]
            $installed.Add([string[]]@($name,$target))
        }
        & $Action
    }finally{
        foreach($pair in $installed){& $Module ([scriptblock]::Create('Remove-Alias -Name '+$pair[0]+' -Scope Script -Force; Remove-Item -LiteralPath function:'+$pair[1]))}
    }
}

function Use-QuietTestNonTerminatingError {
    <#
    .SYNOPSIS
    Runs an action while one command that a library calls writes a non-terminating error instead of doing its work.
    .DESCRIPTION
    Shows whether a library function stops at a failed step. The replacement is a function of the library's own script
    scope, behind a script-scope alias of the replaced name, so it meets the error preference of the library function
    that calls it: a function that sets $ErrorActionPreference='Stop' ends with this error, another one goes on to its
    next statement. A terminating error cannot show the difference in a test, because the try block Pester runs every
    test in ends the function in both cases. Alias and function are removed even when the action throws.
    .PARAMETER Module
    Library instance whose command is replaced, for example the result of Import-QuietTestLibrary.
    .PARAMETER Command
    Command the library function calls directly: a function of the library, an imported one or a cmdlet.
    .PARAMETER Message
    Message of the error, which the test expects.
    .PARAMETER Action
    Runs while the replacement is in place; its output is returned.
    #>
    param([Parameter(Mandatory)][psmoduleinfo]$Module,[Parameter(Mandatory)][ValidatePattern('\A[A-Za-z][A-Za-z0-9-]*\z')][string]$Command,[ValidatePattern('\A[A-Za-z0-9]+\z')][string]$Message='QuietTestNonTerminatingError',[Parameter(Mandatory)][scriptblock]$Action)
    $target='QuietTestError'+[guid]::NewGuid().ToString('N')
    # The script block literal is created while the library runs this text, which binds the replacement to the library.
    & $Module ([scriptblock]::Create('if(Get-Alias -Name '+$Command+' -Scope Script -ErrorAction Ignore){throw ''QuietTestDoubleAliasExists: '+$Command+'''}; ${function:script:'+$target+'}={Write-Error -Message '''+$Message+'''}; Set-Alias -Name '+$Command+' -Value '+$target+' -Scope Script'))
    try{& $Action}finally{& $Module ([scriptblock]::Create('Remove-Alias -Name '+$Command+' -Scope Script -Force; Remove-Item -LiteralPath function:'+$target))}
}

Export-ModuleMember -Function Get-QuietTestScriptsRoot,Get-QuietTestWorkspaceRoot,Import-QuietTestLibrary,New-QuietTestFile,Copy-QuietTestDirectory,Invoke-QuietTestScript,Invoke-QuietTestEntryPoint,Get-QuietTestCompletion,Invoke-QuietTestAsPlatform,Start-QuietTestHttpResponder,Stop-QuietTestHttpResponder,Use-QuietTestFunctionDouble,Use-QuietTestNonTerminatingError
