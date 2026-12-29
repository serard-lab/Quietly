#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name CiPlanReport
    $newPlan={
        [pscustomobject]@{
            FullSuites=@('Core','Git')
            SmokeSuites=@('Vagrant','Docs')
            ToolingScope='scripts'
            PullRequestOptions=@('mutation','performance')
            ScriptTests=@('one','two')
            ScriptTestsRequireBuild=$true
            ScriptMutationTargets=@('TargetA','TargetB')
            Reasons=@([pscustomobject]@{
                Input='scripts/example.ps1'
                Package='Pkg'
                Project='Project'
                Companion='Scripts'
                Action='script-test'
                Reason="First | second`ncontinued"
            })
        }
    }
}

Describe 'Write-QuietCiPlanReport' {
    BeforeEach { Push-Location -LiteralPath $TestDrive }
    AfterEach { Pop-Location }

    It 'replaces a standalone report with complete UTF-8 Markdown and no sidecars' {
        $directory=[IO.Path]::Combine($TestDrive,'standalone')
        $target=New-QuietTestFile ([IO.Path]::Combine($directory,'prévision.md')) 'older plan'
        Write-QuietCiPlanReport -Plan (& $newPlan) -Base base -Revision head -MarkdownPath $target -Confirm:$false

        $expected=@'
# Quietly selective CI

Base: base; candidate: head.

Full suites: Core, Git.
Smoke suites: Vagrant, Docs.
Tooling: scripts.
Requested PR options: mutation, performance.
Script test files: 2.
Script tests require a Core/Git build: True.
Script mutation targets: TargetA, TargetB.

| Changed input | Package | Consumer project | Companion | Action | Reason |
|---|---|---|---|---|---|
| scripts/example.ps1 | Pkg | Project | Scripts | script-test | First \| second continued |

Unselected scopes were not tested. Build/cache preparation is separate from qualification.
'@
        (Get-Content -LiteralPath $target -Raw -Encoding utf8) | Should -BeExactly ($expected.Replace("`r`n","`n")+"`n")
        [Convert]::ToHexString([IO.File]::ReadAllBytes($target)).StartsWith('2320') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $directory -Force).Name | Should -BeExactly @('prévision.md')
        [IO.File]::Exists([IO.Path]::Combine($TestDrive,'plan.json')) | Should -BeFalse
    }

    It 'keeps the standard bundle and appends its Markdown to the GitHub summary' {
        $directory=[IO.Path]::Combine($TestDrive,'bundle')
        $summary=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'summary.md')) "previous`n"
        $plan=[pscustomobject]@{FullSuites=@();SmokeSuites=@();Reasons=@()}
        Write-QuietCiPlanReport -Plan $plan -Base base -Revision head -Directory $directory -SummaryPath $summary -Confirm:$false

        $json=Get-Content -LiteralPath ([IO.Path]::Combine($directory,'plan.json')) -Raw -Encoding utf8 | ConvertFrom-Json
        $json.Base | Should -BeExactly 'base'
        $json.Revision | Should -BeExactly 'head'
        $json.Plan.FullSuites.Count | Should -Be 0
        $markdown=Get-Content -LiteralPath ([IO.Path]::Combine($directory,'impact.md')) -Raw -Encoding utf8
        $markdown | Should -Not -Match 'Tooling:|Script test files:|Requested PR options:'
        (Get-Content -LiteralPath $summary -Raw -Encoding utf8) | Should -BeExactly ("previous`n"+$markdown)
    }

    It 'says that a draft starts no campaign, right after the revisions, and says nothing for a ready pull request' {
        $draft=[pscustomobject]@{FullSuites=@('Git');SmokeSuites=@();Reasons=@();Draft=$true}
        $target=[IO.Path]::Combine($TestDrive,'draft','plan.md')
        Write-QuietCiPlanReport -Plan $draft -Base base -Revision head -MarkdownPath $target -Confirm:$false
        (Get-Content -LiteralPath $target -Raw -Encoding utf8).Replace("`r`n","`n") | Should -BeLike "# Quietly selective CI`n`nBase: base; candidate: head.`n`nDraft pull request: no campaign below starts until it is ready for review. This run qualifies nothing.`n`nFull suites: Git.`n*"
        $ready=[pscustomobject]@{FullSuites=@('Git');SmokeSuites=@();Reasons=@();Draft=$false}
        $other=[IO.Path]::Combine($TestDrive,'ready','plan.md')
        Write-QuietCiPlanReport -Plan $ready -Base base -Revision head -MarkdownPath $other -Confirm:$false
        (Get-Content -LiteralPath $other -Raw -Encoding utf8).Replace("`r`n","`n") | Should -BeLike "# Quietly selective CI`n`nBase: base; candidate: head.`n`nFull suites: Git.`n*"
    }

    It 'lists no requested options and creates the summary without a byte order mark' {
        $directory=[IO.Path]::Combine($TestDrive,'empty-options')
        $summary=[IO.Path]::Combine($TestDrive,'new-summary.md')
        $plan=[pscustomobject]@{FullSuites=@();SmokeSuites=@();Reasons=@();PullRequestOptions=@()}

        Write-QuietCiPlanReport -Plan $plan -Directory $directory -SummaryPath $summary -Confirm:$false

        $lines=[IO.File]::ReadAllLines($summary,[Text.Encoding]::UTF8)
        @($lines | Where-Object {$_ -like 'Requested PR options:*'}) | Should -BeExactly @('Requested PR options: none.')
        [Convert]::ToHexString([IO.File]::ReadAllBytes($summary)).StartsWith('2320') | Should -BeTrue
    }

    It 'preserves an existing report and does not create a destination directory in preview' {
        $target=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'previous.md')) 'older plan'
        $missing=[IO.Path]::Combine($TestDrive,'missing','plan.md')
        $transcript=[IO.Path]::Combine($TestDrive,'plan-preview.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try {
            Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $target -WhatIf
            Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $missing -WhatIf
        } finally {$null=Stop-Transcript}

        [IO.File]::ReadAllText($transcript,[Text.Encoding]::UTF8) | Should -Match 'Save CI impact explanation'
        (Get-Content -LiteralPath $target -Raw -Encoding utf8) | Should -BeExactly 'older plan'
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($missing)) | Should -BeFalse
    }

    It 'writes a bundle by default, and refuses a summary or a directory with a standalone report' {
        (Get-Command Write-QuietCiPlanReport).DefaultParameterSet | Should -BeExactly 'Bundle'
        $target=[IO.Path]::Combine($TestDrive,'ambiguous','plan.md')
        { Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $target -SummaryPath ([IO.Path]::Combine($TestDrive,'ambiguous.md')) -Confirm:$false } | Should -Throw -ErrorId 'AmbiguousParameterSet,Write-QuietCiPlanReport'
        { Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $target -Directory $TestDrive -Confirm:$false } | Should -Throw -ErrorId 'AmbiguousParameterSet,Write-QuietCiPlanReport'
        [IO.File]::Exists($target) | Should -BeFalse
    }

    It 'removes the temporary file when a directory occupies the destination' {
        $directory=[IO.Path]::Combine($TestDrive,'occupied')
        $target=[IO.Path]::Combine($directory,'plan.md')
        [void][IO.Directory]::CreateDirectory($target)

        { Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $target -Confirm:$false } | Should -Throw
        @(Get-ChildItem -LiteralPath $directory -Force).Name | Should -BeExactly @('plan.md')
        [IO.Directory]::Exists($target) | Should -BeTrue
    }

    It 'refuses a step summary without the bundle directory it belongs to, and writes nothing' {
        $target=[IO.Path]::Combine($TestDrive,'alone','plan.md')
        $summary=[IO.Path]::Combine($TestDrive,'alone','summary.md')
        { Write-QuietCiPlanReport -Plan (& $newPlan) -MarkdownPath $target -SummaryPath $summary -Confirm:$false } | Should -Throw -ErrorId 'AmbiguousParameterSet,Write-QuietCiPlanReport'
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($target)) | Should -BeFalse
    }

    It 'asks for the bundle directory when neither a directory nor a Markdown path is given' {
        { Write-QuietCiPlanReport -Plan (& $newPlan) -Confirm:$false } | Should -Throw -ErrorId 'MissingMandatoryParameter,Write-QuietCiPlanReport'
    }
}
