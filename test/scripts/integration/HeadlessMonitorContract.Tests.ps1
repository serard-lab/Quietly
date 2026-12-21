#requires -Version 7.7
Set-StrictMode -Version Latest
# Static contract: the visible monitor of each local launcher, and its reopening instruction, stay outside headless runs.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'support', 'Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:scriptsRoot = Get-QuietTestScriptsRoot

    # True when the source parses, has exactly one visible Start-Process and one 'Monitor: pwsh' instruction, and
    # both sit inside the body of an `if (!$Headless)` or `if (-not $Headless)` clause.
    function Test-HeadlessMonitorGuard {
        param([string]$Source)
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { return $false }
        $surfaces = @($ast.FindAll({
            param($node)
            (($node -is [Management.Automation.Language.ExpandableStringExpressionAst] -or $node -is [Management.Automation.Language.StringConstantExpressionAst]) -and $node.Value.StartsWith('Monitor: pwsh')) -or
            ($node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Start-Process' -and $node.Extent.Text -match '-WindowStyle\s+Normal')
        }, $true))
        if ($surfaces.Count -ne 2) { return $false }
        foreach ($surface in $surfaces) {
            $guarded = $false
            for ($parent = $surface.Parent; $parent; $parent = $parent.Parent) {
                if ($parent -isnot [Management.Automation.Language.IfStatementAst]) { continue }
                foreach ($clause in $parent.Clauses) {
                    $condition = $clause.Item1.Extent.Text -replace '\s', ''
                    if ($condition -notin @('!$Headless', '-not$Headless')) { continue }
                    if ($surface.Extent.StartOffset -ge $clause.Item2.Extent.StartOffset -and $surface.Extent.EndOffset -le $clause.Item2.Extent.EndOffset) { $guarded = $true }
                }
            }
            if (!$guarded) { return $false }
        }
        return $true
    }
}

Describe 'Headless monitor guard of <Name>' -ForEach @(
    @{ Name = 'Invoke-WorkspaceCi' }
    @{ Name = 'Invoke-ContainerCi' }
    @{ Name = 'Invoke-ContainerColdStart' }
    @{ Name = 'Invoke-PublishedGallery' }
) {
    BeforeAll {
        $script:source = [IO.File]::ReadAllText([IO.Path]::Combine($scriptsRoot, $Name + '.ps1'), [Text.Encoding]::UTF8)
    }

    It 'guards the visible monitor and its reopening instruction with -not Headless' {
        Test-HeadlessMonitorGuard $source | Should -BeTrue
    }

    It 'accepts any whitespace in the -not form of the guard' {
        $random = [Random]::new((Get-QuietTestSeed))
        foreach ($index in 1..16) {
            $variant = $source.Replace('!$Headless', '-not' + (' ' * $random.Next(1, 9)) + '$Headless')
            Test-HeadlessMonitorGuard $variant | Should -BeTrue
        }
    }

    It 'rejects the guard replaced by <_>' -ForEach @('$Headless', '$true', '$null') {
        $mutant = $source.Replace('!$Headless', $_)
        $mutant | Should -Not -BeExactly $source
        Test-HeadlessMonitorGuard $mutant | Should -BeFalse
    }

    It 'rejects an unguarded monitor instruction and a malformed source' {
        Test-HeadlessMonitorGuard ($source + "`n`"Monitor: pwsh unguarded`"") | Should -BeFalse
        Test-HeadlessMonitorGuard ($source + "`nif (") | Should -BeFalse
    }
}
