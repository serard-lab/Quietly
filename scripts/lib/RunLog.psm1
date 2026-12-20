#Objective: Leveled logging with named counters for the run-profile tooling.
#requires -Version 7.7
<#
.SYNOPSIS
Leveled logging with named counters for the run-profile tooling.

.DESCRIPTION
Separates the event model (RunLogger), the destinations (RunLogSink strategies) and the factory (New-RunLogger).
Every emitted event increments a per-level counter even when the level filter suppresses it, so counters describe
what the code did independently of how verbose the run was.
#>

Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunEncoding.psm1')) -DisableNameChecking -ErrorAction Stop

enum RunLogLevel { Trace = 0; Debug = 1; Info = 2; Warn = 3; Error = 4; Off = 5 }

# Destination of formatted log lines. Subclasses implement Write.
class RunLogSink {
    # Writes one formatted line.
    [void] Write([string]$Line) { throw [NotImplementedException]::new('RunLogSink.Write') }
}

# Writes lines to standard error so that standard output stays reserved for results.
class ConsoleLogSink : RunLogSink {
    [void] Write([string]$Line) { [Console]::Error.WriteLine($Line) }
}

# Appends UTF-8 lines with LF endings to a file.
class FileLogSink : RunLogSink {
    [string]$Path
    FileLogSink([string]$path) { $this.Path = Initialize-RunLogFile -Path $path }
    [void] Write([string]$Line) { Write-RunLogFileLine -Path $this.Path -Line $Line }
}

# Keeps lines in memory; used by tests to assert on emitted events.
class MemoryLogSink : RunLogSink {
    [Collections.Generic.List[string]]$Lines = [Collections.Generic.List[string]]::new()
    [void] Write([string]$Line) { $this.Lines.Add($Line) }
}

# Leveled logger with named counters. Children share sinks and counters with their parent.
# The methods only delegate: the behaviour lives in the functions below, which the script mutation engine can mutate.
class RunLogger {
    [RunLogLevel]$Level
    [string]$Component
    [Collections.Generic.List[RunLogSink]]$Sinks
    [Collections.Generic.Dictionary[string, long]]$Counters

    RunLogger([RunLogLevel]$level, [string]$component, [Collections.Generic.List[RunLogSink]]$sinks, [Collections.Generic.Dictionary[string, long]]$counters) {
        $this.Level = $level
        $this.Component = $component
        $this.Sinks = $sinks
        $this.Counters = $counters
    }

    [RunLogger] Child([string]$component) { return New-RunChildLogger -Parent $this -Component $component }
    [void] Add([string]$name, [long]$amount) { Add-RunLogCount -Counters $this.Counters -Name $name -Amount $amount }
    [void] Increment([string]$name) { Add-RunLogCount -Counters $this.Counters -Name $name -Amount 1 }
    [long] Get([string]$name) { return Get-RunLogCount -Counters $this.Counters -Name $name }
    [void] Write([RunLogLevel]$level, [string]$message) { Write-RunLogEvent -Logger $this -Level $level -Message $message }
    [void] Trace([string]$message) { Write-RunLogEvent -Logger $this -Level ([RunLogLevel]::Trace) -Message $message }
    [void] Debug([string]$message) { Write-RunLogEvent -Logger $this -Level ([RunLogLevel]::Debug) -Message $message }
    [void] Info([string]$message) { Write-RunLogEvent -Logger $this -Level ([RunLogLevel]::Info) -Message $message }
    [void] Warn([string]$message) { Write-RunLogEvent -Logger $this -Level ([RunLogLevel]::Warn) -Message $message }
    [void] Error([string]$message) { Write-RunLogEvent -Logger $this -Level ([RunLogLevel]::Error) -Message $message }
    [object] Time([string]$name, [scriptblock]$body) { return (Invoke-RunLogTimed -Logger $this -Name $name -Body $body).Value }
    [Collections.Specialized.OrderedDictionary] Snapshot() { return Get-RunLogSnapshot -Counters $this.Counters }
}

function Initialize-RunLogFile {
    <#
    .SYNOPSIS
    Returns the full path of a log file and creates its directory.
    .PARAMETER Path
    Log file, relative to the current directory or absolute.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($full))
    $full
}

function Write-RunLogFileLine {
    <#
    .SYNOPSIS
    Appends one log line to a file under the UTF-8 and LF policy of RunEncoding.
    .PARAMETER Path
    Full path of the log file.
    .PARAMETER Line
    Formatted line; its CR characters are normalized by Add-RunTextLine.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyString()][string]$Line)
    Add-RunTextLine -Path $Path -Line $Line
}

function New-RunChildLogger {
    <#
    .SYNOPSIS
    Creates the logger of a sub-component, sharing the level, the sinks and the counters of its parent.
    .PARAMETER Parent
    Logger whose component prefixes the child's.
    .PARAMETER Component
    Name of the sub-component.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][RunLogger]$Parent, [Parameter(Mandatory)][string]$Component)
    [RunLogger]::new($Parent.Level, ($Parent.Component + '.' + $Component), $Parent.Sinks, $Parent.Counters)
}

function Add-RunLogCount {
    <#
    .SYNOPSIS
    Adds an amount to a named counter, creating it when missing.
    .PARAMETER Counters
    Ordinal counter table of a logger.
    .PARAMETER Name
    Counter name.
    .PARAMETER Amount
    Amount to add.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.Generic.Dictionary[string, long]]$Counters, [Parameter(Mandatory)][string]$Name, [long]$Amount)
    $current = [long]::new()
    [void]$Counters.TryGetValue($Name, [ref]$current)
    $Counters[$Name] = $current + $Amount
}

function Get-RunLogCount {
    <#
    .SYNOPSIS
    Returns the value of a counter, or zero when it was never touched.
    .PARAMETER Counters
    Ordinal counter table of a logger.
    .PARAMETER Name
    Counter name.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][Collections.Generic.Dictionary[string, long]]$Counters, [Parameter(Mandatory)][string]$Name)
    $current = [long]::new()
    [void]$Counters.TryGetValue($Name, [ref]$current)
    $current
}

function Write-RunLogEvent {
    <#
    .SYNOPSIS
    Emits one event: counts it, then formats and dispatches it when its level passes the logger's filter.
    .DESCRIPTION
    A sink that fails is counted in log.sinkfailed and never fails the caller; the other sinks still receive the line.
    .PARAMETER Logger
    Logger that owns the level filter, the component, the sinks and the counters.
    .PARAMETER Level
    Level of the event.
    .PARAMETER Message
    Text of the event.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][RunLogger]$Logger, [Parameter(Mandatory)][RunLogLevel]$Level, [AllowEmptyString()][string]$Message)
    Add-RunLogCount -Counters $Logger.Counters -Name ('log.' + $Level.ToString().ToLowerInvariant()) -Amount 1
    if ($Level -lt $Logger.Level) { Add-RunLogCount -Counters $Logger.Counters -Name 'log.suppressed' -Amount 1; return }
    $stamp = [DateTime]::Now.ToString('HH:mm:ss.fff', [Globalization.CultureInfo]::InvariantCulture)
    $line = '{0} [{1}] {2}: {3}' -f $stamp, $Level.ToString().ToUpperInvariant().PadRight(5), $Logger.Component, $Message
    foreach ($sink in $Logger.Sinks) {
        try { $sink.Write($line) } catch { Add-RunLogCount -Counters $Logger.Counters -Name 'log.sinkfailed' -Amount 1 }
    }
}

function Invoke-RunLogTimed {
    <#
    .SYNOPSIS
    Runs a script block while counting calls (name.count), failures (name.failed), successes (name.ok) and elapsed milliseconds (name.ms).
    .DESCRIPTION
    Returns @{ Value = <result> }: the wrapper keeps the result exactly as the block produced it, a one-item array
    included, where the pipeline would unroll it. A failure is counted, then rethrown unchanged.
    .PARAMETER Logger
    Logger whose counters receive the measurements.
    .PARAMETER Name
    Counter prefix.
    .PARAMETER Body
    Block to run.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][RunLogger]$Logger, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Body)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $result = & $Body
        Add-RunLogCount -Counters $Logger.Counters -Name ($Name + '.ok') -Amount 1
        @{ Value = $result }
    }
    catch {
        Add-RunLogCount -Counters $Logger.Counters -Name ($Name + '.failed') -Amount 1
        throw
    }
    finally {
        Add-RunLogCount -Counters $Logger.Counters -Name ($Name + '.count') -Amount 1
        Add-RunLogCount -Counters $Logger.Counters -Name ($Name + '.ms') -Amount ([long]$clock.ElapsedMilliseconds)
    }
}

function Get-RunLogSnapshot {
    <#
    .SYNOPSIS
    Returns an ordinal-sorted copy of a counter table.
    .PARAMETER Counters
    Ordinal counter table of a logger.
    #>
    [CmdletBinding()]
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][Collections.Generic.Dictionary[string, long]]$Counters)
    $copy = [Collections.Specialized.OrderedDictionary]::new()
    foreach ($key in ($Counters.Keys | Sort-Object -CaseSensitive)) { $copy[$key] = $Counters[$key] }
    $copy
}

function New-RunLogger {
    <#
    .SYNOPSIS
    Creates a logger with a console sink and an optional file sink.
    .PARAMETER Level
    Minimum level written to the sinks.
    .PARAMETER Component
    Name shown on every line.
    .PARAMETER LogPath
    Optional file receiving every written line.
    .PARAMETER NoConsole
    Disables the standard-error sink.
    .PARAMETER ExtraSinks
    Additional sinks, for example a MemoryLogSink in tests.
    #>
    [CmdletBinding()]
    param(
        [RunLogLevel]$Level = [RunLogLevel]::Info,
        [string]$Component = 'run',
        [string]$LogPath,
        [switch]$NoConsole,
        [RunLogSink[]]$ExtraSinks = @()
    )
    $sinks = [Collections.Generic.List[RunLogSink]]::new()
    if (-not $NoConsole) { $sinks.Add([ConsoleLogSink]::new()) }
    if ($LogPath) { $sinks.Add([FileLogSink]::new($LogPath)) }
    foreach ($sink in $ExtraSinks) { $sinks.Add($sink) }
    return [RunLogger]::new($Level, $Component, $sinks, [Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal))
}

Export-ModuleMember -Function New-RunLogger
