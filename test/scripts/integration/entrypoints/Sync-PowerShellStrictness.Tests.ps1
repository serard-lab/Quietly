#requires -Version 7.7
Set-StrictMode -Version Latest
# Runs the real entry point in a child pwsh on fixture workspaces: a preview fails with the coded error and writes
# nothing, Apply rewrites, Apply under WhatIf writes nothing, and an excluded path is left as it is.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Sync-PowerShellStrictness.ps1')
    $script:header="#requires -Version 7.7`nSet-StrictMode -Version Latest`n"
    $script:lax="`$value=1`n"
    $script:newWorkspace={
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) '{"SchemaVersion":1,"StableVersion":"7.7.0","Hosts":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','M.psm1')) ($script:header+$script:lax)
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Lax.ps1')) $script:lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Old.ps1')) ("#requires -Version 7.6`n"+$script:lax)
        $root
    }
    # Every file of a tree with its hash, to prove that a run wrote nothing.
    $script:snapshot={
        param([string]$Root)
        @([IO.Directory]::EnumerateFiles($Root,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object {$_+' '+(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash}) -join "`n"
    }
    $script:read={
        param([string]$Root,[string]$Path)
        [IO.File]::ReadAllText([IO.Path]::Combine($Root,$Path))
    }
    $script:run={
        param([hashtable]$Arguments)
        Invoke-QuietTestEntryPoint -ScriptPath $script:entry -Arguments $Arguments -Directory $TestDrive -TimeoutSeconds 300
    }
}

Describe 'Sync-PowerShellStrictness.ps1' {
    It 'fails without Apply with the coded error that lists every source to rewrite, and writes nothing' {
        $root=& $script:newWorkspace
        $before=& $script:snapshot $root
        $outcome=& $script:run @{WorkspaceRoot=$root}
        $outcome.Results.Count|Should -Be 0
        $outcome.Error|Should -BeExactly 'PowerShellStrictnessNonCompliant: scripts/Get-Lax.ps1; scripts/Get-Old.ps1'
        & $script:snapshot $root|Should -BeExactly $before
    }

    It 'rewrites every non-compliant source with Apply' {
        $root=& $script:newWorkspace
        $outcome=& $script:run @{WorkspaceRoot=$root;Apply=$true}
        $outcome.Error|Should -BeNullOrEmpty -Because $outcome.Text
        $outcome.Results.Count|Should -Be 1
        $outcome.Results[0].Check|Should -BeExactly 'PowerShellStrictness'
        $outcome.Results[0].Files|Should -Be 3
        ($outcome.Results[0].Updated -join ',')|Should -BeExactly 'scripts/Get-Lax.ps1,scripts/Get-Old.ps1'
        @($outcome.Results[0].Remaining).Count|Should -Be 0
        $outcome.Results[0].State|Should -BeExactly 'Updated'
        & $script:read $root 'scripts/Get-Lax.ps1'|Should -BeExactly ($script:header+$script:lax)
        & $script:read $root 'scripts/Get-Old.ps1'|Should -BeExactly ($script:header+$script:lax)
        & $script:read $root 'src/M/M.psm1'|Should -BeExactly ($script:header+$script:lax)
    }

    It 'previews every rewrite under Apply and WhatIf, and writes nothing' {
        $root=& $script:newWorkspace
        $before=& $script:snapshot $root
        $outcome=& $script:run @{WorkspaceRoot=$root;Apply=$true;WhatIf=$true}
        $outcome.Error|Should -BeNullOrEmpty -Because $outcome.Text
        ($outcome.Results[0].Pending -join ',')|Should -BeExactly 'scripts/Get-Lax.ps1,scripts/Get-Old.ps1'
        $outcome.Results[0].State|Should -BeExactly 'Preview'
        & $script:snapshot $root|Should -BeExactly $before
    }

    It 'leaves an excluded source as it is' {
        $root=& $script:newWorkspace
        $outcome=& $script:run @{WorkspaceRoot=$root;Apply=$true;Exclude=@('scripts/Get-Old.ps1')}
        $outcome.Error|Should -BeNullOrEmpty -Because $outcome.Text
        ($outcome.Results[0].Updated -join ',')|Should -BeExactly 'scripts/Get-Lax.ps1'
        ($outcome.Results[0].Excluded -join ',')|Should -BeExactly 'scripts/Get-Old.ps1'
        & $script:read $root 'scripts/Get-Old.ps1'|Should -BeExactly ("#requires -Version 7.6`n"+$script:lax)
    }

    It 'fails with the coded error when the lock is missing' {
        $root=& $script:newWorkspace
        [IO.File]::Delete([IO.Path]::Combine($root,'build','powershell-hosts.lock.json'))
        (& $script:run @{WorkspaceRoot=$root;Apply=$true}).Error|Should -BeExactly 'PowerShellStrictnessLockMissing'
    }
}
