#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Sync-DocsCredits.psm1')) -DisableNameChecking -ErrorAction Stop

function Invoke-QuietScriptSyncScriptsReadme {
<#
.SYNOPSIS
Documentation gate: checks or writes docs/scripts/README.md, the table of contents that links every
script under scripts/ to its documentation file.
.DESCRIPTION
Every script or profile file under scripts/ (*.ps1, *.psm1, *.profile.psd1, recursively) must have a matching Markdown doc
under docs/scripts/, mirroring its subdirectory - scripts/lib/Foo.psm1 is documented at
docs/scripts/lib/Foo.md, scripts/RunProfiles/bar.profile.psd1 at docs/scripts/RunProfiles/bar.profile.md,
and a root scripts/Baz.ps1 at docs/scripts/Baz.md. This script never authors that content itself -
each doc is written by whoever reviews the script - but it is both the gate that fails the moment one
is missing and the generator of docs/scripts/README.md, the navigable index grouping every documented
script by its subdirectory.

Default mode checks documentation coverage, source links and index freshness without writing.
-Apply synchronizes the index and the managed link from each document to its source file.
Both modes reject missing documents. Apply supports -WhatIf and -Confirm.
.PARAMETER ScriptsPath
Directory scanned for *.ps1, *.psm1 and *.profile.psd1 files, recursively. Defaults to this script's own directory
(scripts/). Includes this script, which has its own mirrored documentation.
.PARAMETER DocsPath
Directory the table of contents (README.md) is read from/written to, and under which each script's
mirrored doc is expected. Defaults to docs/scripts under this repository root.
.PARAMETER Apply
Updates docs/scripts/README.md and the source links in existing mirrored documents.
.EXAMPLE
./scripts/Sync-ScriptsReadme.ps1
Reports documentation-coverage gaps and whether docs/scripts/README.md is up to date; writes nothing.
This is what the check workflow runs.
.EXAMPLE
./scripts/Sync-ScriptsReadme.ps1 -Apply -WhatIf
Previews exactly what -Apply would write, without writing it.
.EXAMPLE
./scripts/Sync-ScriptsReadme.ps1 -Apply
Synchronizes docs/scripts/README.md and links from the documents to their source files.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ScriptsPath = ([IO.Path]::GetDirectoryName($PSScriptRoot)),
    [string]$DocsPath = ([IO.Path]::Combine((Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),'docs/scripts')),
    [switch]$Apply
)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $ScriptsPath)) { throw "ScriptsPathMissing: $ScriptsPath" }

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$readmePath = [IO.Path]::Combine($DocsPath,'README.md')

function New-ScriptsDocEntry {
    <#
    .SYNOPSIS
    Builds the doc-coverage entry for one script file: its mirrored doc path and whether it exists.
    .PARAMETER ScriptsRoot
    scripts/ directory the relative paths are computed from.
    .PARAMETER DocsRoot
    docs/scripts directory the mirrored doc is expected under.
    .PARAMETER File
    Script file to evaluate.
    #>
    param(
        [Parameter(Mandatory)][string]$ScriptsRoot,
        [Parameter(Mandatory)][string]$DocsRoot,
        [Parameter(Mandatory)][System.IO.FileInfo]$File
    )
    $scriptRelative = [System.IO.Path]::GetRelativePath($ScriptsRoot, $File.FullName).Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
    $relativeDir = ([System.IO.Path]::GetDirectoryName($scriptRelative)).Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
    if ([string]::IsNullOrEmpty($relativeDir)) { $relativeDir = '.' }
    $docRelative = if ($relativeDir -eq '.') { "$($File.BaseName).md" } else { "$relativeDir/$($File.BaseName).md" }
    $docFullPath = [IO.Path]::Combine($DocsRoot,($docRelative.Replace('/', [IO.Path]::DirectorySeparatorChar)))
    [pscustomobject]@{
        ScriptRelative = $scriptRelative
        Group          = $relativeDir
        DocRelative    = $docRelative
        DocFullPath    = $docFullPath
        DocExists      = Test-Path -LiteralPath $docFullPath -PathType Leaf
        ScriptFullPath = $File.FullName
    }
}

function Set-QuietScriptsDocSourceLink {
    <#
    .SYNOPSIS
    Adds or refreshes the managed source link while preserving authored Markdown.
    .PARAMETER Text
    Current Markdown document with LF line endings.
    .PARAMETER Entry
    Mirrored documentation and script paths.
    #>
    param([AllowEmptyString()][string]$Text,[psobject]$Entry)

    $relative = [IO.Path]::GetRelativePath([IO.Path]::GetDirectoryName($Entry.DocFullPath),$Entry.ScriptFullPath)
    $link = ($relative.Split([IO.Path]::DirectorySeparatorChar) | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $begin = '<!-- script-source:begin -->'
    $end = '<!-- script-source:end -->'
    $block = @($begin,('Source file: [`'+$Entry.ScriptRelative+'`]('+$link+')'),$end) -join "`n"
    $pattern = '(?ms)^<!-- script-source:begin -->\n.*?^<!-- script-source:end -->$'
    $markerCount = [regex]::Matches($Text,'(?m)^<!-- script-source:(begin|end) -->$').Count
    if ($markerCount) {
        $sourceBlock = [regex]::Match($Text,$pattern)
        if ($markerCount -ne 2 -or !$sourceBlock.Success) {
            throw ('ScriptsDocSourceBlockInvalid: '+$Entry.DocRelative)
        }
        return $Text.Remove($sourceBlock.Index,$sourceBlock.Length).Insert($sourceBlock.Index,$block)
    }
    $heading = [regex]::Match($Text,'\A# [^\n]+')
    if ($heading.Success) {
        return $Text.Substring(0,$heading.Length)+"`n`n"+$block+"`n`n"+$Text.Substring($heading.Length).TrimStart("`n")
    }
    $block+"`n`n"+$Text
}

function New-ScriptsReadmeCreditsBlock {
    <#
    .SYNOPSIS
    Builds the same regex-identifiable credits block Sync-DocsCredits.ps1 expects, so the generated
    README never fights that script's own stale-check.
    .PARAMETER DocsRoot
    docs/scripts directory the generated README lives in.
    #>
    param([Parameter(Mandatory)][string]$DocsRoot)
    $moduleRoot = Split-Path (Split-Path $DocsRoot -Parent) -Parent
    $creditsPath = [IO.Path]::Combine($moduleRoot,'CREDITS.md')
    $creditsRelative = [System.IO.Path]::GetRelativePath($DocsRoot, $creditsPath).Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
    Format-QuietDocsCreditsBlock -Link $creditsRelative
}

function New-ScriptsReadmeContent {
    <#
    .SYNOPSIS
    Renders the full docs/scripts/README.md content for a fully-documented set of entries.
    .PARAMETER Entries
    Doc-coverage entries, as produced by New-ScriptsDocEntry; every one must have DocExists = $true.
    .PARAMETER ScriptsRoot
    scripts/ directory the script links are computed relative to.
    .PARAMETER DocsRoot
    docs/scripts directory the generated README lives in.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Entries,
        [Parameter(Mandatory)][string]$ScriptsRoot,
        [Parameter(Mandatory)][string]$DocsRoot
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('# Scripts documentation index')
    [void]$lines.Add('')
    [void]$lines.Add('Generated by [`Sync-ScriptsReadme.ps1`](../../scripts/Sync-ScriptsReadme.ps1): every script under')
    [void]$lines.Add('`scripts/` must have a matching doc here before this index can be regenerated - that')
    [void]$lines.Add('requirement is the gate the same script enforces. See')
    [void]$lines.Add('[README-scripts-have-docs.md](../README-scripts-have-docs.md) for the why/how. Do not edit this')
    [void]$lines.Add('file by hand, run:')
    [void]$lines.Add('')
    [void]$lines.Add('```powershell')
    [void]$lines.Add('./scripts/Sync-ScriptsReadme.ps1 -Apply')
    [void]$lines.Add('```')
    [void]$lines.Add('')

    $groups = @($Entries | Group-Object Group | Sort-Object @{ Expression = { if ($_.Name -eq '.') { '' } else { $_.Name } } })
    foreach ($group in $groups) {
        $heading = if ($group.Name -eq '.') { 'Root scripts' } else { "``scripts/$($group.Name)/``" }
        [void]$lines.Add("## $heading")
        [void]$lines.Add('')
        foreach ($entry in @($group.Group | Sort-Object ScriptRelative)) {
            $scriptFullPath = [IO.Path]::Combine($ScriptsRoot,($entry.ScriptRelative.Replace('/', [IO.Path]::DirectorySeparatorChar)))
            $scriptLink = ([System.IO.Path]::GetRelativePath($DocsRoot, $scriptFullPath)).Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
            [void]$lines.Add("- [``$($entry.ScriptRelative)``]($scriptLink) -> [documentation]($($entry.DocRelative))")
        }
        [void]$lines.Add('')
    }

    [void]$lines.Add((New-ScriptsReadmeCreditsBlock -DocsRoot $DocsRoot))
    # The credits block ends without a line feed: the index ends with one.
    return (($lines -join "`n") + "`n")
}

$scriptFiles = @(
    Get-ChildItem -LiteralPath $ScriptsPath -Recurse -File -Include '*.ps1', '*.psm1', '*.profile.psd1' |
        Sort-Object FullName
)

$entries = @($scriptFiles | ForEach-Object { New-ScriptsDocEntry -ScriptsRoot $ScriptsPath -DocsRoot $DocsPath -File $_ })

$missing = @($entries | Where-Object { -not $_.DocExists })
if ($missing.Count -gt 0) {
    $list = ($missing | ForEach-Object { $_.ScriptRelative }) -join '; '
    throw "ScriptsDocsMissing: $($missing.Count) script(s) have no doc under $DocsPath -> $list"
}

$expectedContent = New-ScriptsReadmeContent -Entries $entries -ScriptsRoot $ScriptsPath -DocsRoot $DocsPath
$currentContent = if (Test-Path -LiteralPath $readmePath) {
    [IO.File]::ReadAllTextAsync($readmePath, $utf8NoBom).GetAwaiter().GetResult()
} else {
    $null
}

$state = if ($null -eq $currentContent) { 'Missing' }
         elseif ($currentContent -ne $expectedContent) { 'Stale' }
         else { 'UpToDate' }

$docUpdates = @(foreach ($entry in $entries) {
    $before = [IO.File]::ReadAllText($entry.DocFullPath,$utf8NoBom)
    $normalized = ConvertTo-QuietLfText $before
    $expected = Set-QuietScriptsDocSourceLink -Text $normalized -Entry $entry
    if ($expected -cne $before) {
        [pscustomobject]@{
            Entry = $entry
            Content = $expected
            LinkChanged = $expected -cne $normalized
            # PSMutant-Equivalent: -cne -> -ne: the two texts differ by carriage returns alone, which have no case.
            LineEndingsChanged = $before -cne $normalized
        }
    }
})
$sourceLinks = @($docUpdates | Where-Object LinkChanged | ForEach-Object { $_.Entry.DocRelative })
$lineEndings = @($docUpdates | Where-Object LineEndingsChanged | ForEach-Object { $_.Entry.DocRelative })
if (!$Apply -and $sourceLinks.Count) {
    throw ('ScriptsDocSourceLinksStale: '+($sourceLinks -join ', '))
}
if (!$Apply -and $lineEndings.Count) {
    throw ('ScriptsDocLineEndingsStale: '+($lineEndings -join ', '))
}
foreach ($update in $docUpdates) {
    if ($PSCmdlet.ShouldProcess($update.Entry.DocFullPath,'Synchronize script source link and LF line endings')) {
        [IO.File]::WriteAllText($update.Entry.DocFullPath,$update.Content,$utf8NoBom)
    }
}

if ($state -ne 'UpToDate' -and $Apply -and $PSCmdlet.ShouldProcess($readmePath, "Write scripts README ($state)")) {
    [void][IO.File]::WriteAllTextAsync($readmePath, $expectedContent, $utf8NoBom).GetAwaiter().GetResult()
    $state = "$state (Applied)"
}

[pscustomobject]@{
    Path = $readmePath
    State = $state
    DocumentedScriptCount = $entries.Count
    SourceLinksToSync = $sourceLinks.Count
    LineEndingsToSync = $lineEndings.Count
}

if (!$Apply -and $state -ne 'UpToDate') {
    throw "ScriptsReadmeNonCompliant: $readmePath ($state)"
}

}
Export-ModuleMember -Function 'Invoke-QuietScriptSyncScriptsReadme'
