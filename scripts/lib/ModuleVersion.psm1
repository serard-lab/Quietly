#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReleaseTags.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietBumpedModuleVersion {
    <#
    .SYNOPSIS
    Increments a three-part module version or its numeric preview counter.
    .PARAMETER Version
    Numeric version from the manifest's ModuleVersion field.
    .PARAMETER Prerelease
    Current prerelease label from the manifest.
    .PARAMETER Bump
    Component to increment.
    #>
    param([string]$Version,[string]$Prerelease,[string]$Bump)
    $current = $null
    if (![version]::TryParse($Version,[ref]$current) -or $current.Build -lt 0 -or $current.Revision -ge 0) {
        throw "ModuleVersionBumpRequiresThreeParts: $Version"
    }
    if ($Bump -ieq 'preview') {
        $number = 0
        if ($Prerelease -and $Prerelease -ine 'preview') {
            if ($Prerelease -inotmatch '\Apreview([0-9]+)\z') { throw "ModuleVersionExpectedPreview: $Prerelease" }
            if (![int]::TryParse($Matches[1],[ref]$number) -or $number -eq [int]::MaxValue) {
                throw "ModuleVersionBumpOverflow: $Version-$Prerelease"
            }
        }
        return "$current-preview$($number + 1)"
    }
    $parts = @($current.Major,$current.Minor,$current.Build)
    $index = @('major','minor','patch').IndexOf($Bump.ToLowerInvariant())
    if ($parts[$index] -eq [int]::MaxValue) { throw "ModuleVersionBumpOverflow: $Version ($Bump)" }
    $parts[$index]++
    for ($next = $index + 1; $next -lt $parts.Count; $next++) { $parts[$next] = 0 }
    [version]::new($parts[0],$parts[1],$parts[2]).ToString()
}

function Invoke-QuietModuleVersionFileRetry {
    <#
    .SYNOPSIS
    Runs one file operation again, a bounded number of times, while another process briefly holds the file.
    .PARAMETER Operation
    File operation to run; only an IOException or an UnauthorizedAccessException is retried.
    .PARAMETER Attempts
    Maximum number of runs before the last error is raised.
    .PARAMETER DelayMilliseconds
    Wait between runs, multiplied by the number of the failed run.
    #>
    param([scriptblock]$Operation,[ValidateRange(1,20)][int]$Attempts=5,[ValidateRange(0,1000)][int]$DelayMilliseconds=100)
    for ($attempt = 1; ; $attempt++) {
        try { return (& $Operation) }
        catch [IO.IOException],[UnauthorizedAccessException] {
            if ($attempt -ge $Attempts) { throw }
            Start-Sleep -Milliseconds ($DelayMilliseconds * $attempt)
        }
    }
}

function New-QuietModuleVersionStage {
    <#
    .SYNOPSIS
    Names the temporary and recovery files beside one manifest.
    .PARAMETER Change
    A planned manifest replacement.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Change)
    $prefix = $Change.ManifestPath + '.' + [guid]::NewGuid().ToString('N')
    [pscustomobject]@{ Change = $Change; Temporary = $prefix + '.tmp'; Backup = $prefix + '.bak'; Replaced = $false }
}

function Update-QuietModuleVersionFiles {
    <#
    .SYNOPSIS
    Stages all manifest texts and replaces each original atomically, keeping originals for rollback.
    .PARAMETER Changes
    Approved manifest changes with their original and updated text.
    .PARAMETER Encoding
    UTF-8 encoding used to read and stage manifests.
    #>
    param([object[]]$Changes,[Text.Encoding]$Encoding)
    $staged = [Collections.Generic.List[object]]::new()
    try {
        foreach ($change in $Changes) {
            $entry = New-QuietModuleVersionStage -Change $change
            $staged.Add($entry)
            [void][IO.File]::WriteAllTextAsync($entry.Temporary,$change.UpdatedText,$Encoding).GetAwaiter().GetResult()
            if (!$IsWindows) { [IO.File]::SetUnixFileMode($entry.Temporary,[IO.File]::GetUnixFileMode($change.ManifestPath)) }
        }
        foreach ($entry in $staged) {
            $change = $entry.Change
            $path = $change.ManifestPath
            if (([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -or
                [IO.File]::ReadAllText($path,$Encoding) -cne $change.OriginalText) {
                throw "ModuleVersionManifestChanged: $path"
            }
            [IO.File]::Replace($entry.Temporary,$path,$entry.Backup)
            $entry.Replaced = $true
        }
    } catch {
        $failure = $_
        $recovery = foreach ($entry in $staged | Where-Object Replaced) {
            $path = $entry.Change.ManifestPath
            try {
                if (([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -or
                    [IO.File]::ReadAllText($path,$Encoding) -cne $entry.Change.UpdatedText) {
                    throw "ModuleVersionManifestChanged: $path"
                }
                # A file replaced a moment ago can still be held by a scanner or an indexer on Windows.
                $backup = $entry.Backup
                Invoke-QuietModuleVersionFileRetry -Operation { [IO.File]::Replace($backup,$path,[NullString]::Value) }
            } catch {
                $entry.Backup
            }
        }
        if ($recovery) { throw "ModuleVersionRollbackIncomplete: $($failure.Exception.Message) | Original backups: $($recovery -join ', ')" }
        throw $failure
    } finally {
        foreach ($entry in $staged) { [IO.File]::Delete($entry.Temporary) }
    }
    # Rollback rethrows, so only a fully committed batch reaches backup cleanup.
    foreach ($entry in $staged) { [IO.File]::Delete($entry.Backup) }
}

function Invoke-QuietScriptNewVersion {
    <#
    .SYNOPSIS
    Plans and applies local module manifest version changes using the release manifest editor.
    .PARAMETER Version
    Exact stable or Gallery prerelease version.
    .PARAMETER Bump
    Major, minor, patch or preview increment, calculated independently for each manifest.
    .PARAMETER Module
    Business module aliases or manifest names. All selects every business module.
    .PARAMETER WorkspaceRoot
    Checkout whose manifests are discovered.
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName='Version')]
    param(
        [Parameter(Mandatory, ParameterSetName='Version')][string]$Version,
        [Parameter(Mandatory, ParameterSetName='Bump')][ValidateSet('major','minor','patch','preview')][string]$Bump,
        [ValidateNotNullOrEmpty()][string[]]$Module = @('All'),
        [string]$WorkspaceRoot
    )
    $ErrorActionPreference = 'Stop'
    # The default is set here rather than in param(), where coverage cannot observe it.
    if (!$PSBoundParameters.ContainsKey('WorkspaceRoot')) {
        $WorkspaceRoot = if (![string]::IsNullOrWhiteSpace($env:QUIETLY_WORKSPACE_ROOT)) { $env:QUIETLY_WORKSPACE_ROOT } else { [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..')) }
    }
    $projects = @(Get-QuietWorkspaceProjects -WorkspaceRoot $WorkspaceRoot | Where-Object { !$_.IsTest })
    foreach ($name in $Module) {
        if ($name -ine 'All' -and $name -inotin $projects.Suite -and $name -inotin $projects.Name) {
            throw "ModuleVersionUnknownModule: $name"
        }
    }
    $selected = @($projects | Where-Object { 'All' -iin $Module -or $_.Suite -iin $Module -or $_.Name -iin $Module })
    if (!$selected.Count) { throw 'ModuleVersionNoBusinessModules' }

    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $plan = foreach ($project in $selected) {
        $path = $project.ManifestPath
        $original = [IO.File]::ReadAllTextAsync($path,$encoding).GetAwaiter().GetResult()
        $manifest = Import-PowerShellDataFile -LiteralPath $path
        if ([IO.File]::ReadAllText($path,$encoding) -cne $original) { throw "ModuleVersionManifestChanged: $path" }
        $base = [string]$manifest.ModuleVersion
        # A manifest without PrivateData.PSData.Prerelease is a release; strict mode refuses an absent key read as a member.
        $label = [string]$manifest['PrivateData']?['PSData']?['Prerelease']
        $previous = if ($label) { "$base-$label" } else { $base }
        $next = if ($PSCmdlet.ParameterSetName -eq 'Bump') {
            Get-QuietBumpedModuleVersion -Version $base -Prerelease $label -Bump $Bump
        } else { $Version }
        $updated = Get-QuietReleaseManifestText -Text $original -Version $next
        [pscustomobject]@{
            Module = $project.Name
            PreviousVersion = $previous
            Version = $next
            ManifestPath = $path
            OriginalText = $original
            UpdatedText = $updated
            Changed = $original -cne $updated
        }
    }
    $changes = @($plan | Where-Object Changed)
    $applied = $false
    if ($changes.Count) {
        $summary = ($changes | ForEach-Object { "$($_.Module) $($_.PreviousVersion) -> $($_.Version)" }) -join ', '
        if ($PSCmdlet.ShouldProcess($WorkspaceRoot,"Update module versions ($summary)")) {
            Update-QuietModuleVersionFiles -Changes $changes -Encoding $encoding
            $applied = $true
        }
    }
    foreach ($entry in $plan) {
        [pscustomobject]@{
            Module = $entry.Module
            ManifestPath = $entry.ManifestPath
            PreviousVersion = $entry.PreviousVersion
            Version = $entry.Version
            Changed = $entry.Changed
            Updated = $applied -and $entry.Changed
        }
    }
}

function Get-QuietDependencyManifestText {
    <#
    .SYNOPSIS
    Replaces the minimum version of one RequiredModules entry and keeps every other character of the manifest.
    .PARAMETER Text
    Original manifest text.
    .PARAMETER Name
    Required module whose minimum is replaced.
    .PARAMETER Version
    New three-part minimum version.
    #>
    param([string]$Text,[string]$Name,[string]$Version)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    $root = $ast.Find({ param($node) $node -is [Management.Automation.Language.HashtableAst] },$false)
    if ($errors.Count -or !$root) { throw 'CoreDependencyManifestInvalid' }
    $required = $root.KeyValuePairs | Where-Object { $_.Item1.Value -ieq 'RequiredModules' }
    if (!$required) { throw "CoreDependencyNotDeclared: $Name" }
    $values = @(foreach ($entry in $required.Item2.FindAll({ param($node) $node -is [Management.Automation.Language.HashtableAst] },$true)) {
        if ($entry.SafeGetValue()['ModuleName'] -ine $Name) { continue }
        $entry.KeyValuePairs | Where-Object { $_.Item1.Value -ieq 'ModuleVersion' } | ForEach-Object { $_.Item2.Extent }
    })
    # A module required by name alone, with an exact version or twice has no single minimum to move.
    if ($values.Count -ne 1) { throw "CoreDependencyNotDeclared: $Name" }
    $Text.Substring(0,$values[0].StartOffset) + "'$Version'" + $Text.Substring($values[0].EndOffset)
}

function Get-QuietCoreDependencyPlan {
    <#
    .SYNOPSIS
    Plans the manifest edit that declares the minimum Core version of one module; writes nothing.
    .PARAMETER Module
    Business module alias, such as Git, or full module name, a test companion included.
    .PARAMETER CoreVersion
    Three-part minimum version, not above the version of the Core manifest.
    .PARAMETER WorkspaceRoot
    Checkout whose manifests are discovered.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Module,[Parameter(Mandatory)][string]$CoreVersion,[Parameter(Mandatory)][string]$WorkspaceRoot)
    $ErrorActionPreference = 'Stop'
    $minimum = $null
    if ($CoreVersion -cnotmatch '\A(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}\z' -or ![version]::TryParse($CoreVersion,[ref]$minimum)) {
        throw "CoreDependencyVersionInvalid: $CoreVersion"
    }
    $projects = @(Get-QuietWorkspaceProjects -WorkspaceRoot $WorkspaceRoot)
    $core = $projects | Where-Object { $_.Suite -ceq 'Core' }
    if (!$core) { throw 'CoreDependencyCoreMissing' }
    $project = $projects | Where-Object { $_.Name -cne $core.Name -and ($_.Suite -ieq $Module -or $_.Name -ieq $Module) }
    if (!$project) { throw "CoreDependencyUnknownModule: $Module" }
    $available = [string]$core.Manifest['ModuleVersion']
    if ($minimum -gt [version]$available) { throw "CoreDependencyAboveCore: $CoreVersion, $($core.Name) is $available" }

    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $path = $project.ManifestPath
    $original = [IO.File]::ReadAllText($path,$encoding)
    $updated = Get-QuietDependencyManifestText -Text $original -Name $core.Name -Version $CoreVersion
    [pscustomobject]@{ Module = $project.Name; ManifestPath = $path; Requirement = "$($core.Name) $CoreVersion"; Changed = $original -cne $updated; OriginalText = $original; UpdatedText = $updated }
}

function Update-QuietCoreDependency {
    <#
    .SYNOPSIS
    Writes the manifest of one approved plan, unless the file changed after it was planned.
    .PARAMETER Plan
    Result of Get-QuietCoreDependencyPlan.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Plan)
    Update-QuietModuleVersionFiles -Changes @($Plan) -Encoding ([Text.UTF8Encoding]::new($false,$true))
}

Export-ModuleMember -Function 'Invoke-QuietScriptNewVersion','Get-QuietCoreDependencyPlan','Update-QuietCoreDependency'
