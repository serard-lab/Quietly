#requires -Version 7.7
Set-StrictMode -Version Latest
# Runs Measure-AgentTokens.ps1 in a child pwsh. The fixture workspace pins stand-in libraries, built here, so that the
# hash check and the load are real while nothing is downloaded.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Measure-AgentTokens.ps1')
    $library=[IO.Path]::Combine($TestDrive,'Microsoft.ML.Tokenizers.dll')
    Add-Type -OutputAssembly $library -TypeDefinition @'
namespace Microsoft.ML.Tokenizers {
    public sealed class TiktokenTokenizer {
        public static TiktokenTokenizer CreateForEncoding(string name) { return new TiktokenTokenizer(); }
        public int CountTokens(string text) { return text.Length; }
    }
}
'@
    $newWorkspace={
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $module=[IO.Path]::Combine($root,'src','Core','src','Quietly')
        $files=foreach($name in 'Microsoft.Bcl.Memory','Microsoft.ML.Tokenizers.Data.O200kBase','Microsoft.ML.Tokenizers'){
            $relative='resources/tokenizers/'+$name+'.dll'
            $path=New-QuietTestFile ([IO.Path]::Combine($module,$relative)) $name
            if($name -ceq 'Microsoft.ML.Tokenizers'){[IO.File]::Copy($library,$path,$true)}
            @{Path=$relative;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash;Package='absent-package'}
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($module,'resources','dependencies.lock.json')) (@{Files=@($files);Packages=@()}|ConvertTo-Json -Depth 4)
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.agents','a.md')) 'four'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.agents','b.md')) "two`n"
        $root
    }
    $snapshot={param([string]$Root)
        @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force|Sort-Object FullName|ForEach-Object {$_.FullName+'|'+$_.LastWriteTimeUtc.Ticks+'|'+(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}) -join "`n"
    }
}

Describe 'Measure-AgentTokens.ps1' {
    It 'prints one row per file and the total, without writing' {
        $root=& $newWorkspace
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output.Trim() -split '\r?\n'|Should -BeExactly @(
            '| File         | Tokens (o200k_base) |'
            '| ------------ | ------------------: |'
            '| .agents/a.md |                   4 |'
            '| .agents/b.md |                   4 |'
            '| Total        |                   8 |'
        )
        (& $snapshot $root)|Should -BeExactly $before
    }

    It 'refuses a library whose bytes are not the pinned ones and cannot be restored' {
        $root=& $newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','tokenizers','Microsoft.Bcl.Memory.dll')) 'tampered'
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Not -Be 0
        $run.Error|Should -Match 'ResourcePackageUnknown: absent-package'
        $run.Output|Should -Not -Match '\| Total'
    }

    It 'fails with the typed error when there is nothing to count' {
        $root=[IO.Path]::Combine($TestDrive,'empty-'+[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory($root)
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Not -Be 0
        $run.Error|Should -Match 'AgentFilesMissing'
    }

    It 'previews under -WhatIf without counting or writing' {
        $root=& $newWorkspace
        $before=& $snapshot $root
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$root,'-WhatIf') -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'What if:'
        $run.Output|Should -Not -Match '\| File'
        (& $snapshot $root)|Should -BeExactly $before
    }
}
