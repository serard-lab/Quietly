#requires -Version 7.7
# Restore-CoreResources.ps1 in a fresh pwsh, offline: the package is already in the workspace's NuGet cache, so no
# source is contacted. It previews without writing, refuses an unknown package before any effect, restores only the
# selected package (its id case-insensitively) and verifies the bytes against the lock. Ensure-QuietResource then
# reuses a verified resource and repairs a damaged one from that cache, after a preview that writes nothing.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'WorkspaceJson'
    $null=Import-QuietTestLibrary -Name 'Resources'
    Add-Type -AssemblyName System.IO.Compression,System.IO.Compression.FileSystem
    $script:restore=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Restore-CoreResources.ps1')
    $script:payload=[byte[]]@(11,23,47)
    $script:digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:payload))
    $script:module='src/Core/src/Quietly'
    # Returns the root of a workspace whose lock pins yamldotnet (cached) and an unselected package (never restored).
    $script:newCase={
        $root=[IO.Path]::Combine($TestDrive,'case-'+[guid]::NewGuid().ToString('N').Substring(0,8))
        Write-WorkspaceJson ([IO.Path]::Combine($root,$script:module,'resources','dependencies.lock.json')) @{
            Packages=@(@{Id='yamldotnet';Version='1.0.0';Source='https://example.invalid/not-called'},@{Id='unselected';Version='1.0.0';Source=$null})
            Files=@(@{Package='yamldotnet';Path='resources/yaml/YamlDotNet.dll';SHA256=$script:digest;Bytes=3},@{Package='unselected';Path='resources/forbidden.dll';SHA256=('0'*64);Bytes=1})
        }
        $cache=[IO.Path]::Combine($root,'.cache','nuget-resources')
        [void][IO.Directory]::CreateDirectory($cache)
        $zip=[IO.Compression.ZipFile]::Open([IO.Path]::Combine($cache,'yamldotnet.1.0.0.nupkg'),[IO.Compression.ZipArchiveMode]::Create)
        try{$stream=$zip.CreateEntry('lib/YamlDotNet.dll').Open();try{$stream.Write($script:payload,0,$script:payload.Length)}finally{$stream.Dispose()}}finally{$zip.Dispose()}
        $root
    }
    $script:resource={param([string]$Root,[string]$Name) [IO.Path]::Combine($Root,$script:module,'resources',$Name)}
}

Describe 'Restore-CoreResources.ps1' {
    It 'previews a selected package without writing anything' {
        $root=& $script:newCase
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:restore -Arguments @{WorkspaceRoot=$root;IncludePackage=@('YamlDotNet');WhatIf=$true} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        [IO.File]::Exists((& $script:resource $root 'yaml/YamlDotNet.dll'))|Should -BeFalse
    }

    It 'refuses an unknown package before any effect' {
        $root=& $script:newCase
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:restore -Arguments @{WorkspaceRoot=$root;IncludePackage=@('unknown')} -Directory $TestDrive
        $run.Error|Should -BeLike 'ResourcePackageUnknown*'
        [IO.Directory]::Exists((& $script:resource $root 'yaml'))|Should -BeFalse
    }

    It 'restores only the selected package from the cache, whatever the case of its id, and verifies its bytes' {
        $root=& $script:newCase
        $run=Invoke-QuietTestEntryPoint -ScriptPath $script:restore -Arguments @{WorkspaceRoot=$root;IncludePackage=@('YAMLDOTNET');Confirm=$false} -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $run.Results[-1].Restored|Should -Be 1
        $run.Results[-1].Total|Should -Be 1
        (Get-FileHash -LiteralPath (& $script:resource $root 'yaml/YamlDotNet.dll')).Hash|Should -BeExactly $script:digest
        [IO.File]::Exists((& $script:resource $root 'forbidden.dll'))|Should -BeFalse
    }
}

Describe 'Ensure-QuietResource on a restored workspace' {
    It 'reuses a verified resource, previews the repair of a damaged one, then repairs it offline' {
        $root=& $script:newCase
        $null=Invoke-QuietTestEntryPoint -ScriptPath $script:restore -Arguments @{WorkspaceRoot=$root;IncludePackage=@('yamldotnet');Confirm=$false} -Directory $TestDrive
        $ready=Ensure-QuietResource -WorkspaceRoot $root -RelativePath resources/yaml/YamlDotNet.dll
        $ready.State|Should -BeExactly 'Ready'
        $ready.Restored|Should -BeFalse
        [IO.File]::WriteAllBytes($ready.Path,[byte[]]@(0))
        $planned=Ensure-QuietResource -WorkspaceRoot $root -RelativePath resources/yaml/YamlDotNet.dll -WhatIf
        $planned.State|Should -BeExactly 'Planned'
        (Get-FileHash -LiteralPath $ready.Path).Hash|Should -Not -Be $script:digest
        $repaired=Ensure-QuietResource -WorkspaceRoot $root -RelativePath resources/yaml/YamlDotNet.dll -Confirm:$false
        $repaired.Restored|Should -BeTrue
        (Get-FileHash -LiteralPath $repaired.Path).Hash|Should -BeExactly $script:digest
    }
}
