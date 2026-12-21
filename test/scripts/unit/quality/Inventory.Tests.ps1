#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: AllScripts
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name ScriptsInventory
    $testsRoot=[IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..'))
    $inventory=@(Get-QuietScriptsTestInventory -ScriptsRoot (Get-QuietTestScriptsRoot) -TestsRoot $testsRoot)
    $baseline=Read-QuietScriptsTestInventoryBaseline -Path ([IO.Path]::Combine($testsRoot,'coverage.inventory.json'))
}

Describe 'Script test inventory' {
    It 'references every new scripts/lib export from a test' {
        (Compare-QuietScriptsTestInventory -Inventory $inventory -Baseline $baseline).New | Should -BeNullOrEmpty -Because 'a new export needs a test under test/scripts, not an inventory entry'
    }

    It 'keeps the legacy list free of tested or removed exports' {
        (Compare-QuietScriptsTestInventory -Inventory $inventory -Baseline $baseline).Stale | Should -BeNullOrEmpty -Because 'run ./scripts/Test-ScriptsInventory.ps1 -UpdateBaseline'
    }

    It 'covers every library listed in coverage.targets.psd1' {
        $targets=Import-PowerShellDataFile ([IO.Path]::Combine($testsRoot,'coverage.targets.psd1'))
        # Every target is checked before asserting, so one run lists all the gaps instead of the first one only.
        $gaps=foreach($path in @($targets.Paths)){
            $library='lib/'+[IO.Path]::GetFileName($path)
            $untested=@($baseline.Untested|Where-Object {$_.StartsWith($library+'::',[StringComparison]::Ordinal)}|ForEach-Object {$_.Substring($library.Length+2)})
            if($untested.Count -gt 0){'{0} ({1}): {2}' -f $library,$untested.Count,($untested -join ', ')}
        }
        (@($gaps) -join [Environment]::NewLine) | Should -BeNullOrEmpty -Because "$(@($gaps).Count) coverage targets of coverage.targets.psd1 still have untested exports"
    }
}
