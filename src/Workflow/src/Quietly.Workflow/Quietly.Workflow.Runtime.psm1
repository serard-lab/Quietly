#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietWorkflowMember {
    <#
    .SYNOPSIS
    Reads one member of an object or one key of a dictionary; an absent member is $null, never an error.
    .PARAMETER InputObject
    Object, dictionary or $null.
    .PARAMETER Name
    Member or key.
    #>
    [CmdletBinding()]
    param([Parameter(Position = 0)][AllowNull()][object]$InputObject, [Parameter(Mandatory, Position = 1)][string]$Name)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [Collections.IDictionary]) {
        # Keys, not Contains: a read-only dictionary implements the latter explicitly.
        if (@($InputObject.Keys) -ccontains $Name) { return $InputObject[$Name] }
        return $null
    }
    $InputObject.PSObject.Properties[$Name]?.Value
}

function Get-QuietWorkflowRuntimeQuiet {
    <#
    .SYNOPSIS
    Returns the quiet command that a runtime object carries, or refuses the runtime.
    .PARAMETER Runtime
    Runtime object whose Bootstrap.Quiet is a command or a script block.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Runtime)
    $bootstrap = if ($null -ne $Runtime) { $Runtime.PSObject.Properties['Bootstrap']?.Value } else { $null }
    $quiet = if ($null -ne $bootstrap) { $bootstrap.PSObject.Properties['Quiet']?.Value } else { $null }
    if ($quiet -isnot [Management.Automation.CommandInfo] -and $quiet -isnot [scriptblock]) {
        throw 'WorkflowRuntimeInvalid: the runtime carries no Bootstrap.Quiet command.'
    }
    $quiet
}

function New-QuietWorkflowRuntime {
    <#
    .SYNOPSIS
    Builds the runtime object that the workflow engine reads: the caller's Data and State, and the build to use.
    .DESCRIPTION
    Without Quiet, the build is the Quietly module that the session has loaded (Source 'Session').
    With Quiet, the given command or script block is used as is (Source 'Explicit'), which is how a test
    injects a double. scripts/Invoke-Quiet.ps1 fills the same Bootstrap shape with Source 'Checkout'.
    .PARAMETER Quiet
    Command or script block called in place of the session's Invoke-Quietly.
    .PARAMETER WorkspaceRoot
    Checkout that the flow works on. Optional.
    .PARAMETER ConsoleAssembly
    Full path of the Spectre.Console assembly to draw with. Defaults to the one the session's Core ships.
    .PARAMETER Data
    Caller-owned data table.
    .PARAMETER State
    Caller-owned state table.
    #>
    [CmdletBinding()]
    param(
        [ValidateNotNull()][object]$Quiet,
        [string]$WorkspaceRoot,
        [string]$ConsoleAssembly,
        [ValidateNotNull()][hashtable]$Data = @{},
        [ValidateNotNull()][hashtable]$State = @{}
    )
    $source = 'Explicit'
    $modules = @()
    if (!$PSBoundParameters.ContainsKey('Quiet')) {
        $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $core = @(Get-Module -Name Quietly -All | Where-Object { $paths.Add($_.Path) })
        if ($core.Count -ne 1) { throw 'WorkflowRuntimeInvalid: the session must hold exactly one Quietly module, or pass -Quiet.' }
        $Quiet = $core[0].ExportedFunctions['Invoke-Quietly']
        $source = 'Session'
        $modules = @([pscustomobject]@{
            Name = $core[0].Name; Version = $core[0].Version; Path = $core[0].Path
            ManifestPath = [IO.Path]::Combine($core[0].ModuleBase, 'Quietly.psd1')
        })
        if (!$ConsoleAssembly) {
            $candidate = [IO.Path]::Combine($core[0].ModuleBase, 'lib', 'engine', 'Spectre.Console.dll')
            if ([IO.File]::Exists($candidate)) { $ConsoleAssembly = $candidate }
        }
    }
    $runtime = [pscustomobject]@{
        Data = $Data
        State = $State
        Bootstrap = [pscustomobject]@{
            WorkspaceRoot = $(if ($WorkspaceRoot) { [IO.Path]::GetFullPath($WorkspaceRoot) } else { $null })
            Script = $null
            Companion = @()
            Modules = $modules
            Quiet = $Quiet
            ConsoleAssembly = $(if ($ConsoleAssembly) { $ConsoleAssembly } else { $null })
            Source = $source
        }
    }
    $null = Get-QuietWorkflowRuntimeQuiet -Runtime $runtime
    $runtime
}

function Invoke-QuietWorkflowNative {
    <#
    .SYNOPSIS
    Runs one native command through the quiet of the runtime object, and returns its verdict and a bounded tail.
    .DESCRIPTION
    The only place where the engine starts a process. The verdict is quiet's: Outcome 'Success', a complete
    source and analysis, and no error. Text is read one line per record; the last MaxLines lines are kept and
    the number of dropped ones is reported, so a truncated tail is never presented as the whole output.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet.
    .PARAMETER FilePath
    Native executable.
    .PARAMETER ArgumentList
    Arguments, one per element.
    .PARAMETER WorkingDirectory
    Directory in which the command runs.
    .PARAMETER LogFile
    File receiving everything the command wrote.
    .PARAMETER OnLine
    Block called with the stream name and the text of each line as it arrives.
    .PARAMETER MaxLines
    Number of lines kept in the result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$FilePath,
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$ArgumentList = @(),
        [string]$WorkingDirectory,
        [string]$LogFile,
        [scriptblock]$OnLine,
        [ValidateRange(0, 100000)][int]$MaxLines = 2000
    )
    $quiet = Get-QuietWorkflowRuntimeQuiet -Runtime $Runtime
    $data = @{ Lines = [Collections.Generic.Queue[object]]::new(); Dropped = 0; Total = 0; MaxLines = $MaxLines; OnLine = $OnLine }
    $arguments = [Collections.Generic.List[object]]::new()
    $arguments.AddRange([object[]]@('-AsObject', '-RecordDelimiter', 'LF', '-Data', $data))
    if ($WorkingDirectory) { $arguments.AddRange([object[]]@('-WorkingDirectory', $WorkingDirectory)) }
    if ($LogFile) { $arguments.AddRange([object[]]@('-LogFile', $LogFile)) }
    $arguments.AddRange([object[]]@('-OnOutput', {
        param($record, $native)
        $text = ([string]$record.Text).TrimEnd([char[]]@([char]13, [char]10))
        $native.Data.Total++
        if ($native.Data.MaxLines -gt 0) {
            $native.Data.Lines.Enqueue([pscustomobject]@{ Stream = [string]$record.Stream; Text = $text })
            if ($native.Data.Lines.Count -gt $native.Data.MaxLines) { $null = $native.Data.Lines.Dequeue(); $native.Data.Dropped++ }
        } else { $native.Data.Dropped++ }
        if ($native.Data.OnLine) { $null = & $native.Data.OnLine ([string]$record.Stream) $text }
    }, '-OnComplete', { param($native) $native.Data.Total }, '-FilePath', $FilePath, '-ArgumentList', $ArgumentList))
    $result = & $quiet @arguments
    # A result that is absent, or that lacks a member, is an incomplete call: absence is never read as success.
    $outcome = [string](Get-QuietWorkflowMember $result 'Outcome')
    $completeness = Get-QuietWorkflowMember $result 'Completeness'
    $complete = [bool](Get-QuietWorkflowMember $completeness 'Source') -and [bool](Get-QuietWorkflowMember $completeness 'Analysis')
    $errors = @(Get-QuietWorkflowMember $result 'Error' | Where-Object { $null -ne $_ })
    [pscustomobject]@{
        Succeeded = $outcome -ceq 'Success' -and $complete -and !$errors.Count
        Outcome = $outcome
        Complete = $complete
        ErrorCodes = @($errors | ForEach-Object { [string](Get-QuietWorkflowMember $_ 'Code') })
        Lines = @($data.Lines)
        TotalLines = $data.Total
        DroppedLines = $data.Dropped
        Result = $result
    }
}

Export-ModuleMember -Function 'Get-QuietWorkflowMember','Get-QuietWorkflowRuntimeQuiet','New-QuietWorkflowRuntime','Invoke-QuietWorkflowNative'
