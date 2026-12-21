#requires -Version 7.7
function Test-CiConsoleEncodingRequired {
    <#
    .SYNOPSIS
    Checks whether PowerShell starts without either user profile.
    .PARAMETER ProfileInfo
    The host's profile paths, if available.
    .PARAMETER CommandLine
    Arguments of the current PowerShell process.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$ProfileInfo,[string[]]$CommandLine)
    if('-NoProfile' -in $CommandLine -or '-nop' -in $CommandLine){return $true}
    ![IO.File]::Exists(${ProfileInfo}?.CurrentUserAllHosts) -and ![IO.File]::Exists(${ProfileInfo}?.CurrentUserCurrentHost)
}

function Initialize-CiConsoleEncoding {
    <#
    .SYNOPSIS
    Initializes UTF-8 only when the normal profile is absent or explicitly disabled, immediately before process I/O.
    #>
    # A host that sets no $PROFILE yields $null here, where strict mode refuses to read the unset variable.
    if(Test-CiConsoleEncodingRequired -ProfileInfo $ExecutionContext.SessionState.PSVariable.GetValue('PROFILE') -CommandLine ([Environment]::GetCommandLineArgs())){
        $encoding=[Text.UTF8Encoding]::new($false)
        [Console]::InputEncoding=$encoding;[Console]::OutputEncoding=$encoding;$script:OutputEncoding=$encoding
    }
}
function ConvertTo-CiArgument {
    <#
    .SYNOPSIS
    Quotes one value for a Start-Process argument string following the CommandLineToArgvW rules.
    .DESCRIPTION
    Start-Process joins an argument array with spaces and does not quote. This escapes embedded
    quotes, doubles the backslashes that precede a quote (or the closing quote), and wraps the
    value, so a path ending in a backslash or containing a quote cannot alter the argument vector.
    .PARAMETER Value
    Exact argument value.
    #>
    [CmdletBinding()]param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    $builder=[Text.StringBuilder]::new('"')
    $backslashes=0
    foreach($character in $Value.ToCharArray()){
        if($character -eq '\'){$backslashes++;continue}
        if($character -eq '"'){[void]$builder.Append('\',($backslashes*2+1)).Append('"')}
        else{[void]$builder.Append('\',$backslashes).Append($character)}
        $backslashes=0
    }
    [void]$builder.Append('\',($backslashes*2)).Append('"')
    $builder.ToString()
}
function New-CiProcessInstance {
    [Diagnostics.Process]::new()
}
function Start-CiProcessInstance {
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    $Process.Start()
}
function Invoke-DisposeCiProcessInstance {
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    $Process.Dispose()
}
function Stop-CiProcessTree {
    # Best-effort cleanup: a tree that cannot be killed must not hide the outcome or error already being returned.
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    try{$Process.Kill($true)}catch{$null = $_.Exception.Message; Write-Verbose ('Ignored cleanup or optional metadata error: ' + $_.Exception.Message)}
}
function New-CiProcessStartInfo {
    <#
    .SYNOPSIS
    Resolves the first native application and adds every argument verbatim, without a shell.
    .PARAMETER FilePath
    Executable path or application name.
    .PARAMETER ArgumentList
    Exact arguments, including empty strings.
    .PARAMETER WorkingDirectory
    Working directory passed to the child.
    #>
    [CmdletBinding()]
    [OutputType([Diagnostics.ProcessStartInfo])]
    param([Parameter(Mandatory)][string]$FilePath,[string[]]$ArgumentList,[string]$WorkingDirectory)
    $application=Get-Command $FilePath -CommandType Application -ErrorAction Stop|Select-Object -First 1
    $start=[Diagnostics.ProcessStartInfo]::new($application.Source)
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    $start.WorkingDirectory=$WorkingDirectory
    foreach($argument in $ArgumentList){[void]$start.ArgumentList.Add($argument)}
    $start
}

function Get-CiProcessStreamLimits {
    <#
    .SYNOPSIS
    Returns the per-stream buffer size and the time allowed for input and exit after stream closure.
    #>
    [CmdletBinding()]
    param()
    [pscustomobject]@{
        BufferChars=4096
        InputTimeout=[TimeSpan]::FromSeconds(5)
        ExitTimeout=[TimeSpan]::FromSeconds(3)
    }
}

function Start-CiProcess {
    <#
    .SYNOPSIS
    Starts an owned asynchronous process with inherited streams and an exact argument vector.
    .PARAMETER FilePath
    Explicit executable; never resolved through an alias or shell.
    .PARAMETER ArgumentList
    Native argument vector, without shell quoting or interpolation.
    .PARAMETER WorkingDirectory
    Already prepared checkout used by the child.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$FilePath,[string[]]$ArgumentList,[string]$WorkingDirectory)
    if(!$PSCmdlet.ShouldProcess($FilePath,'Start owned process with inherited output streams')){return}
    Initialize-CiConsoleEncoding
    $start=New-CiProcessStartInfo -FilePath $FilePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory
    $process=New-CiProcessInstance;$process.StartInfo=$start
    try{if(!(Start-CiProcessInstance -Process $process)){throw 'CiProcessStartFailed'};$process}catch{Invoke-DisposeCiProcessInstance -Process $process;throw}
}
function Invoke-CiProcess {
    <#
    .SYNOPSIS
    Runs an explicit tool with asynchronous stream draining and an owned-process deadline.
    .DESCRIPTION
    Uses only PowerShell and System.Diagnostics. It never discovers or loads QuietCli modules,
    constructs a shell command, retains a full output capture, or retries a failed operation.
    .PARAMETER FilePath
    Native executable resolved as an application, never as a PowerShell alias or function.
    .PARAMETER ArgumentList
    Exact native argument vector.
    .PARAMETER WorkingDirectory
    Explicit working directory, defaulting to the caller's current location.
    .PARAMETER TimeoutSeconds
    Wall-clock deadline; only the owned process tree is terminated.
    .PARAMETER OnOutput
    Optional observer receiving a line record and State. Otherwise output streams to the CI log.
    .PARAMETER State
    Caller-owned progress or metadata state; it is never serialized by this function.
    .PARAMETER InputText
    Optional bounded stdin payload, excluded from returned metadata and logs.
    .PARAMETER MaxRecordChars
    Maximum unterminated record size, independent of total output volume.
    #>
    [CmdletBinding()]param(
        [Parameter(Mandatory)][string]$FilePath,
        [AllowEmptyCollection()][string[]]$ArgumentList=@(),
        [string]$WorkingDirectory=(Get-Location).Path,
        [ValidateRange(1,7200)][int]$TimeoutSeconds=600,
        [scriptblock]$OnOutput,
        $State,
        [AllowEmptyString()][string]$InputText,
        [ValidateRange(1024,1048576)][int]$MaxRecordChars=131072
    )
    Initialize-CiConsoleEncoding
    $limits=Get-CiProcessStreamLimits
    $start=New-CiProcessStartInfo -FilePath $FilePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory
    $start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
    $start.RedirectStandardInput=$PSBoundParameters.ContainsKey('InputText')
    if($start.RedirectStandardInput){
        if([Text.Encoding]::UTF8.GetByteCount($InputText) -gt 16384){throw 'CiInputTooLarge'}
        $start.StandardInputEncoding=[Text.UTF8Encoding]::new($false)
    }
    $start.StandardOutputEncoding=[Text.Encoding]::UTF8;$start.StandardErrorEncoding=[Text.Encoding]::UTF8
    $emit={param($stream,$line)
        if($OnOutput){$null=& $OnOutput ([pscustomobject]@{Stream=$stream;Text=$line}) $State}
        elseif($stream -eq 'stderr'){[void][Console]::Error.WriteLineAsync($line).GetAwaiter().GetResult()}
        else{[void][Console]::Out.WriteLineAsync($line).GetAwaiter().GetResult()}
    }
    $process=New-CiProcessInstance
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $deadline=[TimeSpan]::FromSeconds($TimeoutSeconds)
    try{
        $process.StartInfo=$start
        if(!(Start-CiProcessInstance -Process $process)){throw 'CiProcessStartFailed'}
        try{
            if($start.RedirectStandardInput){
                [void]$process.StandardInput.WriteAsync($InputText).WaitAsync($limits.InputTimeout).GetAwaiter().GetResult()
                [void]$process.StandardInput.FlushAsync().WaitAsync($limits.InputTimeout).GetAwaiter().GetResult()
                $process.StandardInput.Close()
            }
            $readers=@{stdout=$process.StandardOutput;stderr=$process.StandardError}
            $buffers=@{}
            $pending=@{stdout='';stderr=''}
            $tasks=@{}
            foreach($stream in $readers.Keys){
                $buffer=[char[]]::new($limits.BufferChars)
                $buffers[$stream]=$buffer
                $tasks[$stream]=$readers[$stream].ReadAsync($buffer,0,$buffer.Length)
            }
            $outcome='Success'
            while($tasks.Count){
                # Wait for either stream, then drain both ready readers before waiting again.
                $remaining=$deadline-$watch.Elapsed
                # PSMutant-Equivalent: -le -> -lt: at exactly zero WaitAny waits no time; the next pass finds the deadline negative and reports the same timeout.
                # PSMutant-Equivalent: 0 -> (-1): WaitAny returns -1 only after waiting out the remaining time, so the next pass finds the deadline past and reports the same timeout.
                if($remaining -le [TimeSpan]::Zero -or [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]$tasks.Values,$remaining) -lt 0){
                    $outcome='Timeout'
                    if(!$process.HasExited){Stop-CiProcessTree -Process $process}
                    break
                }
                foreach($stream in @($tasks.Keys)){
                    if(!$tasks[$stream].IsCompleted){continue}
                    $count=$tasks[$stream].GetAwaiter().GetResult()
                    if(!$count){
                        if($pending[$stream].Length){& $emit $stream $pending[$stream]}
                        $tasks.Remove($stream)
                        continue
                    }
                    $buffer=$buffers[$stream]
                    $text=$pending[$stream]+[string]::new($buffer,0,$count)
                    while(($newline=$text.IndexOf("`n",[StringComparison]::Ordinal)) -ge 0){
                        if($newline -gt $MaxRecordChars){throw 'CiRecordTooLarge'}
                        & $emit $stream $text.Substring(0,$newline).TrimEnd("`r")
                        $text=$text.Substring($newline+1)
                    }
                    if($text.Length -gt $MaxRecordChars){throw 'CiRecordTooLarge'}
                    $pending[$stream]=$text
                    $tasks[$stream]=$readers[$stream].ReadAsync($buffer,0,$buffer.Length)
                }
            }
            try{
                [void]$process.WaitForExitAsync().WaitAsync($limits.ExitTimeout).GetAwaiter().GetResult()
                $exitCode=$process.ExitCode
            }catch [TimeoutException]{
                if($outcome -ne 'Timeout'){throw}
                $exitCode=-1
            }
            if($exitCode -ne 0 -and $outcome -eq 'Success'){$outcome='Failed'}
            [pscustomobject]@{FilePath=$start.FileName;Outcome=$outcome;ExitCode=$exitCode;ElapsedMs=$watch.Elapsed.TotalMilliseconds}
        }finally{
            if(!$process.HasExited){Stop-CiProcessTree -Process $process}
        }
    }finally{Invoke-DisposeCiProcessInstance -Process $process}
}

Set-StrictMode -Version Latest
Export-ModuleMember -Function 'Initialize-CiConsoleEncoding','ConvertTo-CiArgument','Start-CiProcess','Invoke-CiProcess'
