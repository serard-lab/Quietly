#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-Quietly {
    <#
.SYNOPSIS
Executes a streaming command or registered handler; options precede the binary.
    .DESCRIPTION
    quiet [-Mode Agent|User|Script] [-AsObject|-AsJson|-AsYaml] executable arguments.
    User defaults to a dashboard and YAML, Script to a local object, Agent to JSON.
    Direct interactive prompt calls default to User. Other calls default to Script.
    -UI and -UI:$false override dashboard defaults.
    -OnOutput receives every stream event. -OnStdOut and -OnStdErr run afterward for their stream.
    With -OnStdOut or -OnStdErr and no -RecordDelimiter, text arrives one line per event.
    -Encoding Utf8, Utf16 or Bytes sets how both streams are read; -StdOutEncoding and -StdErrEncoding
    set one stream and win. With Bytes, an event holds Bytes and ByteCount and no Text.
    -OnComplete receives the runtime after streaming. Callbacks can read Mode and ArgvString.
    Each of these four options takes one block or several, run in order until one fails.
    A value returned by an -OnComplete block replaces Data for the next block.
    -HandlerArguments supplies one value to handlers, callbacks and listeners as
    $runtime.HandlerArguments. It stays local and defaults to $null.
    AsObject never serializes Data. Nested calls inherit their parent's context.
    Native arguments follow the executable verbatim; put Quietly options first.
    New-QuietCall takes the same options as properties, over several statements, and runs with Start().
    -Script path.ps1 writes a reusable definition without executing the command.
    -DataFactory and -StateFactory initialize fresh business values once per real call.
    -Timer 200ms or -Timer 1s repeats the call after each completed execution.
    -KeyPress runs again on a console key and can be combined with -Timer.
    -Watch path runs again when a file changes under a path; a directory includes its subdirectories.
    -OnWatch receives the changes first, as Trigger, Changes (Kind, Path, OldPath, Time) and Overflow,
    and returns nothing. Callbacks read the same value as $runtime.Watch.
    -WatchSkip and -WatchOnly take patterns written as in a .gitignore; -WatchSkipFromFile and
    -WatchOnlyFromFile read them from a file. -WatchSettle 500ms sets the quiet period before a run.
    A repeated call defaults to a live dashboard in an attached console, including from a script.
    Selecting a delivery format streams one result per execution.
    Press Ctrl+C to stop, or supply -CancellationToken or -CancellationFile.
    .EXAMPLE
    $result = quiet -AsObject -Data @{Bytes=0L} -OnOutput {param($e,$r) $r.Data.Bytes+=$e.ByteCount} pwsh -Command '"hello"'
    .EXAMPLE
    quiet -Timer 200ms -KeyPress git status
    With the Git companion imported, refreshes the working-tree dashboard every 200 ms or on a keypress.
    .EXAMPLE
    quiet -Watch . -WatchSkipFromFile .gitignore -WatchSkip .git/ -OnWatch {param($watch) $watch.Changes | Out-Host} git status
    Refreshes the dashboard when a file that Git does not ignore changes, after listing the changes.
    #>
    $interactivePrompt = $Host.Name -eq 'ConsoleHost' -and !$MyInvocation.ScriptName -and
        ![Console]::IsInputRedirected -and ![Console]::IsOutputRedirected -and
        @(Get-PSCallStack).Count -le 2
    $request = Read-QuietArguments $args -InteractivePrompt:$interactivePrompt
    if ($request.ContainsKey('Script')) { return Export-QuietCallScript $request }
    Invoke-QuietCall $request
}
