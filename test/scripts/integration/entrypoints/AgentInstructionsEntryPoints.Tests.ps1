#requires -Version 7.7
Set-StrictMode -Version Latest
# Runs Test-AgentInstructions.ps1, Get-AgentInstructions.ps1 and the Invoke-WorkspaceChecks.ps1 registry entry in a
# child pwsh against fixture workspaces, and proves that none of them writes to the inspected workspace.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $scriptsRoot=Get-QuietTestScriptsRoot
    $check=[IO.Path]::Combine($scriptsRoot,'Test-AgentInstructions.ps1')
    $report=[IO.Path]::Combine($scriptsRoot,'Get-AgentInstructions.ps1')
    $registry=[IO.Path]::Combine($scriptsRoot,'Invoke-WorkspaceChecks.ps1')
    # Serializes the pipeline output of one entry point, or its error message with exit code 1, as one JSON line.
    $harness=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Invoke-EntryPoint.ps1')) @'
param([string]$EntryPoint,[string]$WorkspaceRoot,[switch]$AsObject)
$ErrorActionPreference='Stop'
$arguments=@{WorkspaceRoot=$WorkspaceRoot}
if($AsObject){$arguments.AsObject=$true}
try{ConvertTo-Json -InputObject @(& $EntryPoint @arguments) -Compress -Depth 4}catch{ConvertTo-Json -InputObject @{Error=$_.Exception.Message} -Compress;exit 1}
'@
    $newWorkspace={param([string]$ScopePath='scripts/**')
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'AGENTS.md')) "# Root`n`n## Scopes`n`n- [``$ScopePath``](.agents/scripts.md)`n`n## Facets`n`n- [testing](.agents/testing.md)`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.agents','scripts.md')) "---`nkind: scope`nscopes: $ScopePath`nfacets: testing`n---`n# Scripts`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.agents','testing.md')) "---`nkind: facet`nscopes: **`nfacets: testing`n---`n# Testing`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Thing.ps1')) '1'
        $root
    }
    $snapshot={param([string]$Root)
        @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force|Sort-Object FullName|ForEach-Object {$_.FullName+'|'+$_.Length+'|'+$_.LastWriteTimeUtc.Ticks+'|'+(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}) -join "`n"
    }
}

Describe 'Test-AgentInstructions.ps1' {
    It 'succeeds on a valid decomposition without writing' {
        $root=& $newWorkspace
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($check,$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $result=@(ConvertFrom-Json $run.Output.Trim())[0]
        $result.Check|Should -BeExactly 'AgentInstructions'
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 3
        (& $snapshot $root)|Should -BeExactly $before
    }

    It 'fails with every violation and leaves the workspace untouched' {
        $root=& $newWorkspace 'missing/**'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.agents','extra.md')) "---`nkind: scope`nscopes: **`nfacets:`n---`n"
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($check,$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 1
        (ConvertFrom-Json $run.Output.Trim()).Error|Should -BeExactly 'AgentInstructionsInvalid: .agents/extra.md: AGENTS.md does not link to it; .agents/scripts.md: scope matches nothing in the workspace: missing/**'
        (Invoke-QuietTestScript -ScriptPath $check -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120).ExitCode|Should -Not -Be 0
        (& $snapshot $root)|Should -BeExactly $before
    }

    It 'reports an isolated fixture as not applicable' {
        $root=[IO.Path]::Combine($TestDrive,'flat-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Thing.ps1')) '1'
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($check,$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        @(ConvertFrom-Json $run.Output.Trim())[0].State|Should -BeExactly 'NotApplicable'
    }
}

Describe 'Get-AgentInstructions.ps1' {
    It 'prints one aligned Markdown row per file and a total, without writing' {
        $root=& $newWorkspace
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $report -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $lines=@($run.Output.Trim() -split '\r?\n')
        $lines.Count|Should -Be 6
        $lines[0]|Should -Match '^\| File +\| Kind +\| Scopes +\| Facets +\| Lines \| Bytes \| Tokens \| Budget \|$'
        $lines[2]|Should -Match '^\| AGENTS\.md +\| root +\|'
        $lines[3]|Should -Match '^\| \.agents/scripts\.md \| scope \| `scripts/\*\*` \| testing +\|'
        $lines[5]|Should -Match '^\| Total +\|'
        @($lines|ForEach-Object {$_.Length}|Sort-Object -Unique).Count|Should -Be 1
        (& $snapshot $root)|Should -BeExactly $before
    }

    It 'returns the measured records with -AsObject' {
        $root=& $newWorkspace
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($report,$root,'-AsObject') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $records=@(ConvertFrom-Json $run.Output.Trim())
        $records.Path|Should -Be @('AGENTS.md','.agents/scripts.md','.agents/testing.md')
        $records.Kind|Should -Be @('root','scope','facet')
        $records[1].Scopes|Should -Be @('scripts/**')
        $records[1].Facets|Should -Be @('testing')
        $records[0].Tokens|Should -BeGreaterThan 0
    }

    It 'fails with the typed error when AGENTS.md is missing' {
        $root=[IO.Path]::Combine($TestDrive,'empty-'+[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory($root)
        $run=Invoke-QuietTestScript -ScriptPath $report -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Not -Be 0
        $run.Error|Should -Match 'AgentInstructionsRootMissing'
    }
}

Describe 'Invoke-WorkspaceChecks.ps1 -Check AgentInstructions' {
    It 'runs the registered check and reports its success' {
        $root=& $newWorkspace
        $run=Invoke-QuietTestScript -ScriptPath $registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','AgentInstructions') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'Summary: AgentInstructions = Success'
    }

    It 'fails the registry on a violation' {
        $root=& $newWorkspace 'missing/**'
        $run=Invoke-QuietTestScript -ScriptPath $registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','AgentInstructions') -TimeoutSeconds 120
        $run.ExitCode|Should -Not -Be 0
        $run.Output|Should -Match 'Workspace check failed: AgentInstructions; AgentInstructionsInvalid: '
    }

    It 'reports an explicit skip instead of a success' {
        $root=& $newWorkspace 'missing/**'
        $run=Invoke-QuietTestScript -ScriptPath $registry -ArgumentList @('-WorkspaceRoot',$root,'-Check','AgentInstructions','-SkipCheck','AgentInstructions') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'Skipped'
        $run.Output|Should -Not -Match 'AgentInstructions = Success'
    }
}

Describe 'Agent instruction entry points under -WhatIf' {
    It 'Test-AgentInstructions.ps1 previews without checking or writing' {
        $root=& $newWorkspace 'missing/**'
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $check -ArgumentList @('-WorkspaceRoot',$root,'-WhatIf') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'What if:'
        ($run.Output+$run.Error)|Should -Not -Match 'AgentInstructionsInvalid|Success'
        (& $snapshot $root)|Should -BeExactly $before
    }

    It 'Get-AgentInstructions.ps1 previews without reading the workspace' {
        $root=[IO.Path]::Combine($TestDrive,'absent-'+[guid]::NewGuid().ToString('N'))
        $run=Invoke-QuietTestScript -ScriptPath $report -ArgumentList @('-WorkspaceRoot',$root,'-WhatIf') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'What if:'
        ($run.Output+$run.Error)|Should -Not -Match 'AgentInstructionsRootMissing|\| File'
        Test-Path -LiteralPath $root|Should -BeFalse
    }
}
