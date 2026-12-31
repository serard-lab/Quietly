#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'AgentTokens'
    # Stands for the pinned library: one token per character, for the one encoding that the script asks for.
    if(!('Microsoft.ML.Tokenizers.TiktokenTokenizer' -as [type])){
        Add-Type -TypeDefinition @'
namespace Microsoft.ML.Tokenizers {
    public sealed class TiktokenTokenizer {
        public static TiktokenTokenizer CreateForEncoding(string name) {
            if (name != "o200k_base") throw new System.ArgumentException("Unexpected encoding: " + name);
            return new TiktokenTokenizer();
        }
        public int CountTokens(string text) { return text.Length; }
    }
}
'@
    }
    $newRoot={[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))}
    $write={param([string]$Root,[string]$Path,[string]$Text)$null=New-QuietTestFile ([IO.Path]::Combine($Root,$Path)) $Text}
}

Describe 'Get-QuietAgentTokenCounts' {
    BeforeEach {
        $script:resources=[Collections.Generic.List[string]]::new()
        Mock -ModuleName AgentTokens Ensure-QuietResource {$script:resources.Add($WorkspaceRoot+'|'+$RelativePath+'|'+$AssemblyType)}
    }

    It 'counts every Markdown file under .agents in ordinal order, and nothing else' {
        $root=& $newRoot
        & $write $root '.agents/b.md' 'four'
        & $write $root '.agents/a.md' ''
        & $write $root '.agents/Z.md' ("x`n"+[char]0xE9)
        & $write $root '.agents/sub/c.md' 'ab'
        & $write $root '.agents/notes.txt' 'ignored'
        & $write $root 'AGENTS.md' 'ignored'
        $files=@(Get-QuietAgentTokenCounts -WorkspaceRoot $root)
        $files.Path|Should -BeExactly @('.agents/Z.md','.agents/a.md','.agents/b.md','.agents/sub/c.md')
        $files.Tokens|Should -Be @(3,0,4,2)
    }

    It 'verifies the libraries the tokenizer depends on before it loads the tokenizer' {
        $root=& $newRoot
        & $write $root '.agents/a.md' 'a'
        $null=Get-QuietAgentTokenCounts -WorkspaceRoot $root
        $script:resources|Should -BeExactly @(
            $root+'|resources/tokenizers/Microsoft.Bcl.Memory.dll|'
            $root+'|resources/tokenizers/Microsoft.ML.Tokenizers.Data.O200kBase.dll|'
            $root+'|resources/tokenizers/Microsoft.ML.Tokenizers.dll|Microsoft.ML.Tokenizers.TiktokenTokenizer'
        )
    }

    It 'rejects a workspace with <Label> before it prepares any library' -ForEach @(
        @{Label='no .agents directory';File='AGENTS.md'}
        @{Label='no Markdown file in .agents';File='.agents/notes.txt'}
    ) {
        $root=& $newRoot
        & $write $root $File 'a'
        {Get-QuietAgentTokenCounts -WorkspaceRoot $root}|Should -Throw -ExpectedMessage ('AgentFilesMissing: '+[IO.Path]::Combine($root,'.agents'))
        $script:resources.Count|Should -Be 0
    }
}

Describe 'Format-QuietAgentTokenTable' {
    It 'aligns the files under a header and ends with the total' {
        Format-QuietAgentTokenTable -File @([pscustomobject]@{Path='.agents/a.md';Tokens=12},[pscustomobject]@{Path='.agents/long.md';Tokens=3})|Should -BeExactly @(
            '| File            | Tokens (o200k_base) |'
            '| --------------- | ------------------: |'
            '| .agents/a.md    |                  12 |'
            '| .agents/long.md |                   3 |'
            '| Total           |                  15 |'
        )
    }

    It 'keeps every row, one width and the exact total for any counts' {
        $null=Invoke-QuietProperty -Name 'token table' -Seed (Get-QuietTestSeed) -Count 100 -Generator {
            param($random)
            [pscustomobject]@{Files=@(1..$random.Next(1,20)|ForEach-Object {[pscustomobject]@{Path='x'*$random.Next(1,60);Tokens=$random.Next(0,100000)}})}
        } -Property {
            param($case)
            $lines=@(Format-QuietAgentTokenTable -File $case.Files)
            $counts=@($lines|Select-Object -Skip 2|ForEach-Object {[int]$_.Split('|')[2]})
            $counts.Count -eq $case.Files.Count+1 -and
                $counts[-1] -eq ($counts|Select-Object -SkipLast 1|Measure-Object -Sum).Sum -and
                @($lines|ForEach-Object {$_.Length}|Sort-Object -Unique).Count -eq 1
        }
    }
}
