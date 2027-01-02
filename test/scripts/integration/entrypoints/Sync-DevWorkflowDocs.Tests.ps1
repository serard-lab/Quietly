#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: AllScripts
# The generator of the development flow document in a fresh pwsh: the check refuses a stale document and writes
# nothing, -Apply -WhatIf plans, -Apply writes, and the document that the checkout holds is current.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Sync-DevWorkflowDocs.ps1')
    $script:workspace=Get-QuietTestWorkspaceRoot
    $script:document=[IO.Path]::Combine($TestDrive,'out','flow.md')
    # The error view of pwsh colours, wraps and indents a message: the text is compared without colour or white space.
    $script:flat={param($run) (($run.Output+$run.Error) -creplace '\x1b\[[0-9;]*m','' -creplace '[\s|]','')}
    $script:run={
        param([string[]]$Rest)
        Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList (@('-WorkspaceRoot',$script:workspace,'-Path',$script:document)+$Rest) -TimeoutSeconds 180
    }
}

Describe 'Sync-DevWorkflowDocs.ps1' {
    It 'exits 1 with DevWorkflowDocsStale for a missing document, and writes nothing' {
        $run=& $script:run @()
        $run.ExitCode|Should -Be 1 -Because $run.Output
        (& $script:flat $run)|Should -Match 'DevWorkflowDocsStale:<.*flow\.md>ismissing;runscripts/Sync-DevWorkflowDocs\.ps1-Apply\.'
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($script:document))|Should -BeFalse
    }

    It 'plans the writing under -Apply -WhatIf, and writes nothing' {
        $run=& $script:run @('-Apply','-WhatIf')
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'DevWorkflowDocs\s+Planned'
        $run.Output|Should -Match 'What if: .*Write the document of the development flow'
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($script:document))|Should -BeFalse
    }

    It 'writes the document with -Apply, then finds it current in every mode' {
        $run=& $script:run @('-Apply')
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'DevWorkflowDocs\s+Success'
        $text=[IO.File]::ReadAllText($script:document,[Text.Encoding]::UTF8)
        $text|Should -Match '\A# Quietly development flow\n'
        $text|Should -Not -Match "`r"
        $text|Should -BeExactly ([IO.File]::ReadAllText([IO.Path]::Combine($script:workspace,'docs','README-dev-workflow.md'),[Text.Encoding]::UTF8).Replace("`r`n","`n"))
        $stamp=[IO.File]::GetLastWriteTimeUtc($script:document)
        foreach($rest in @(),@('-WhatIf'),@('-Apply')){
            $again=& $script:run $rest
            $again.ExitCode|Should -Be 0 -Because $again.Error
            $again.Output|Should -Match 'DevWorkflowDocs\s+Success'
        }
        [IO.File]::GetLastWriteTimeUtc($script:document)|Should -Be $stamp
    }

    It 'exits 1 for a document that was edited by hand, and keeps it' {
        $edited=[IO.File]::ReadAllText($script:document,[Text.Encoding]::UTF8)+"edited`n"
        $null=New-QuietTestFile $script:document $edited
        $run=& $script:run @()
        $run.ExitCode|Should -Be 1 -Because $run.Output
        (& $script:flat $run)|Should -Match 'DevWorkflowDocsStale:<.*flow\.md>differsfromthedescription;'
        [IO.File]::ReadAllText($script:document,[Text.Encoding]::UTF8)|Should -BeExactly $edited
    }

    It 'is not applicable in a tree without src, and exits 0' {
        $root=[IO.Path]::Combine($TestDrive,'bare')
        [void][IO.Directory]::CreateDirectory($root)
        $run=Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 0 -Because $run.Error
        $run.Output|Should -Match 'DevWorkflowDocs\s+NotApplicable'
        [IO.Directory]::GetFileSystemEntries($root)|Should -BeNullOrEmpty
    }

    It 'exits 1 with DevWorkflowDocsSourceMissing in a tree that has src but no workflow module' {
        $root=[IO.Path]::Combine($TestDrive,'emptied')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'src'))
        $run=Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList @('-WorkspaceRoot',$root) -TimeoutSeconds 120
        $run.ExitCode|Should -Be 1 -Because $run.Output
        (& $script:flat $run)|Should -Match 'DevWorkflowDocsSourceMissing:<.*Quietly\.Workflow\.psm1>,<.*Quietly\.DevWorkflow\.psm1>'
    }
}
