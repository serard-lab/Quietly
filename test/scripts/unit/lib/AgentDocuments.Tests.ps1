#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name AgentDocuments
}

Describe 'Copy-QuietProductionAgentDocuments' {
    It 'copies the three canonical UTF-8 documents byte-for-byte into the production resources directory' {
        $workspace=[IO.Path]::Combine($TestDrive,'workspace')
        $module=[IO.Path]::Combine($TestDrive,'module')
        $source=[IO.Path]::Combine($workspace,'docs','agents')
        [void][IO.Directory]::CreateDirectory($source)
        [void][IO.Directory]::CreateDirectory($module)
        foreach($name in 'AGENTS.md','SKILL.md','openai.yaml') {
            $text="canonical $name`nsecond line`n"
            [IO.File]::WriteAllText([IO.Path]::Combine($source,$name),$text,[Text.UTF8Encoding]::new($false))
        }

        Copy-QuietProductionAgentDocuments -WorkspaceRoot $workspace -ModuleDirectory $module

        foreach($name in 'AGENTS.md','SKILL.md','openai.yaml') {
            $actual=[IO.File]::ReadAllBytes([IO.Path]::Combine($module,'resources','agents',$name))
            $expected=[Text.UTF8Encoding]::new($false).GetBytes("canonical $name`nsecond line`n")
            $actual | Should -BeExactly $expected
        }
    }

    It 'rejects empty documents and CR-containing documents before creating the target directory' -ForEach @(
        @{Case='empty';Text=''}
        @{Case='CR line endings';Text="first`r`nsecond`n"}
    ) {
        $workspace=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $module=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $source=[IO.Path]::Combine($workspace,'docs','agents')
        [void][IO.Directory]::CreateDirectory($source)
        foreach($name in 'AGENTS.md','SKILL.md','openai.yaml') {
            [IO.File]::WriteAllText([IO.Path]::Combine($source,$name),"valid`n",[Text.UTF8Encoding]::new($false))
        }
        [IO.File]::WriteAllText([IO.Path]::Combine($source,'SKILL.md'),$Text,[Text.UTF8Encoding]::new($false))

        { Copy-QuietProductionAgentDocuments -WorkspaceRoot $workspace -ModuleDirectory $module } |
            Should -Throw -ExpectedMessage 'AgentDocumentMustBeNonemptyUtf8Lf'
        Test-Path -LiteralPath ([IO.Path]::Combine($module,'resources','agents')) | Should -BeFalse
    }
}

Describe 'Copy-QuietProductionAgentDocuments encoding' {
    It 'rejects a document that is not valid UTF-8 before creating the target directory' {
        $workspace=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $module=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        foreach($name in 'AGENTS.md','SKILL.md','openai.yaml') {
            $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'docs','agents',$name)) "valid`n"
        }
        [IO.File]::WriteAllBytes([IO.Path]::Combine($workspace,'docs','agents','SKILL.md'),[byte[]](0x61,0xE9,0x0A))

        $failure=try{Copy-QuietProductionAgentDocuments -WorkspaceRoot $workspace -ModuleDirectory $module;$null}catch{$_}
        $failure|Should -Not -BeNullOrEmpty
        $failure.Exception.GetBaseException()|Should -BeOfType [Text.DecoderFallbackException]
        [IO.Directory]::Exists([IO.Path]::Combine($module,'resources','agents'))|Should -BeExactly $false
    }
}

Describe 'New-QuietSkillDocumentText' {
    It 'builds the canonical skill front matter followed by the unchanged agent instructions' {
        $agents="# Agent instructions`n`nKeep this body unchanged.`n"
        $actual=New-QuietSkillDocumentText -AgentsText $agents
        $actual | Should -MatchExactly ([regex]::Escape("---`nname: quiet-cli`ndescription: ") + '.+' + [regex]::Escape("`n---`n$agents"))
        $actual.EndsWith($agents,[StringComparison]::Ordinal) | Should -BeTrue
    }
}
