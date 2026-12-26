#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'RunColdStart'
    # A disposable module whose leaf directory names it; PayloadBytes of seeded random bytes defeat the compression.
    $script:newModule = {
        param([string]$Name, [int]$PayloadBytes)
        $root = [IO.Path]::Combine($TestDrive, $Name)
        [void][IO.Directory]::CreateDirectory($root)
        $manifest = [IO.Path]::Combine($root, $Name + '.psd1')
        New-ModuleManifest -Path $manifest -ModuleVersion '1.0.0' -Guid ([guid]::NewGuid()) -Author 'fixture' -Description 'fixture'
        if ($PayloadBytes -gt 0) {
            $buffer = [byte[]]::new($PayloadBytes)
            [Random]::new(61221).NextBytes($buffer)
            [IO.File]::WriteAllBytes([IO.Path]::Combine($root, 'payload.bin'), $buffer)
        }
        $manifest
    }
}

Describe 'Get-RunModulePackageBytes with the real Compress-PSResource' {
    It 'reports a positive .nupkg size that grows with the payload, without writing into the module' {
        $small = & $newModule 'pkgsmall' 0
        $big = & $newModule 'pkgbig' 500000
        $smallBytes = Get-RunModulePackageBytes -ManifestPath $small
        $bigBytes = Get-RunModulePackageBytes -ManifestPath $big
        $smallBytes | Should -BeGreaterThan 0
        $bigBytes | Should -BeGreaterThan ($smallBytes + 400000)
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($big)) -Name) | Should -BeExactly @('payload.bin', 'pkgbig.psd1')
    }
}
