#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # The library calls the product facade by its alias; a typed stand-in lets the module-scoped double bind the same parameters.
    function global:quiet {
        param([switch]$AsObject, [string]$C, [string]$WorkingDirectory, [string]$RecordDelimiter, [object]$Data, [scriptblock]$OnOutput, [scriptblock]$OnComplete, [string]$FilePath, [string[]]$ArgumentList)
        throw 'QuietStandInCalled'
    }
    $script:gitModule = Import-QuietTestLibrary -Name 'ReleaseGit'

    function Invoke-Git([string[]]$Arguments, [string]$FailureCode = 'CallerGitFailed') {
        Invoke-QuietReleaseGitOperation -WorkspaceRoot 'C:\repo' -Label 'caller-label' -FailureCode $FailureCode -Arguments $Arguments
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\quiet' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietReleaseGitOperation' {
    BeforeEach {
        $script:replies = @{}
        $script:calls = [Collections.Generic.List[object]]::new()
        $script:quietResult = @{ Outcome = 'Success'; ExitCode = 0; Source = $true; Analysis = $true; Error = @() }
        Mock quiet -ModuleName 'ReleaseGit' {
            $arguments = @($ArgumentList)
            $script:calls.Add([pscustomobject]@{ Arguments = $arguments; C = $C; WorkingDirectory = $WorkingDirectory; RecordDelimiter = $RecordDelimiter; AsObject = [bool]$AsObject; FilePath = $FilePath })
            $runtime = [pscustomobject]@{ Data = $Data }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'diagnostic' }) $runtime
            foreach ($line in @($script:replies[$arguments[0]])) { if ($null -ne $line) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $runtime } }
            [pscustomobject]@{
                Outcome = $script:quietResult.Outcome; Execution = [pscustomobject]@{ Native = [pscustomobject]@{ ExitCode = $script:quietResult.ExitCode } }
                Completeness = [pscustomobject]@{ Source = $script:quietResult.Source; Analysis = $script:quietResult.Analysis }
                Error = $script:quietResult.Error; Data = (& $OnComplete $runtime)
            }
        }
    }

    It 'runs git once through the facade with the caller label, directory and exact arguments' {
        $null = Invoke-Git @('rev-parse', '--show-toplevel')
        $calls.Count | Should -Be 1
        $calls[0].C | Should -BeExactly 'caller-label'
        $calls[0].WorkingDirectory | Should -BeExactly 'C:\repo'
        $calls[0].RecordDelimiter | Should -BeExactly "`n"
        $calls[0].AsObject | Should -BeTrue
        $calls[0].FilePath | Should -BeExactly 'git'
        @($calls[0].Arguments) | Should -BeExactly @('rev-parse', '--show-toplevel')
    }

    It 'keeps the first non-empty standard output line as the value' {
        $script:replies['log'] = @('', "first`r", "second`n")
        $data = Invoke-Git @('log')
        $data.Value | Should -BeExactly 'first'
        $data.HasOutput | Should -BeTrue
        @($data.Lines) | Should -BeExactly @('first', 'second')
        $data.Bytes | Should -Be 11
    }

    It 'trims only CR and LF, keeping trailing spaces and tabs of a line' {
        $script:replies['log'] = @("value `t`r`n")
        $data = Invoke-Git @('log')
        $data.Value | Should -BeExactly "value `t"
        @($data.Lines) | Should -BeExactly @("value `t")
    }

    It 'reports no output for silent Git and ignores standard error' {
        $data = Invoke-Git @('status')
        $data.Value | Should -BeExactly ''
        $data.HasOutput | Should -BeFalse
        $data.Lines.Count | Should -Be 0
        $data.Bytes | Should -Be 0
    }

    It 'counts UTF-8 bytes of the retained lines' {
        $script:replies['log'] = @('é')
        (Invoke-Git @('log')).Bytes | Should -Be 2
    }

    It 'bounds a first value to 4096 characters but not later lines' {
        $script:replies['show'] = @(('v' * 4096), ('w' * 5000))
        $data = Invoke-Git @('show')
        $data.Value.Length | Should -Be 4096
        $data.Lines[1].Length | Should -Be 5000
        $script:replies['show'] = @('v' * 4097)
        { Invoke-Git @('show') } | Should -Throw -ExpectedMessage 'ReleaseGitValueTooLong'
    }

    It 'bounds the retained metadata to <Case>' -ForEach @(
        @{ Case = '50000 lines'; Lines = { @(1..50001 | ForEach-Object { 'l' }) } }
        @{ Case = '4 MiB'; Lines = { @('x') + @(1..4 | ForEach-Object { 'm' * 1048576 }) } }
    ) {
        $script:replies['ls-files'] = & $Lines
        { Invoke-Git @('ls-files') } | Should -Throw -ExpectedMessage 'ReleaseGitMetadataLimitExceeded'
    }

    It 'accepts exactly 50000 lines' {
        $script:replies['ls-files'] = @(1..50000 | ForEach-Object { 'l' })
        (Invoke-Git @('ls-files')).Lines.Count | Should -Be 50000
    }

    It 'accepts exactly 4 MiB of metadata' {
        $script:replies['ls-files'] = @('x') + @(1..3 | ForEach-Object { 'm' * 1048576 }) + @('m' * 1048575)
        (Invoke-Git @('ls-files')).Bytes | Should -Be 4194304
    }

    It 'throws the caller failure code without retry when Git reports <Case>' -ForEach @(
        @{ Case = 'a failed outcome'; Result = @{ Outcome = 'Failed' } }
        @{ Case = 'a non-zero exit'; Result = @{ ExitCode = 1 } }
        @{ Case = 'an incomplete source'; Result = @{ Source = $false } }
        @{ Case = 'an incomplete analysis'; Result = @{ Analysis = $false } }
        @{ Case = 'an error'; Result = @{ Error = @('boom') } }
    ) {
        foreach ($key in $Result.Keys) { $script:quietResult[$key] = $Result[$key] }
        $outcome = $script:quietResult.Outcome
        { Invoke-Git @('push', 'origin') -FailureCode 'SomeCallerGitFailed' } | Should -Throw -ExpectedMessage "SomeCallerGitFailed: push; $outcome. No retry was attempted."
        $calls.Count | Should -Be 1
    }

    It 'requires every parameter' {
        foreach ($name in @('WorkspaceRoot', 'Label', 'FailureCode', 'Arguments')) {
            (Get-Command Invoke-QuietReleaseGitOperation).Parameters[$name].Attributes.Mandatory | Should -Contain $true
        }
    }
}

Describe 'Add-QuietReleaseCommitPaths' {
    BeforeEach {
        $script:gitCalls = [Collections.Generic.List[object]]::new()
        $script:changed = @()
        $script:git = {
            param($arguments)
            $script:gitCalls.Add(@($arguments))
            [pscustomobject]@{ Lines = $(if ($arguments[0] -ceq 'diff') { $script:changed } else { @('unexpected') }) }
        }
    }

    It 'stages exactly the allowed paths when only they changed' {
        $script:changed = @('a/One.psd1')
        Add-QuietReleaseCommitPaths -GitCommand $git -Paths @('a/One.psd1', 'b/Two.psd1') | Should -BeNullOrEmpty
        $gitCalls.Count | Should -Be 2
        @($gitCalls[0]) | Should -BeExactly @('diff', '--name-only', 'HEAD')
        @($gitCalls[1]) | Should -BeExactly @('add', '--', 'a/One.psd1', 'b/Two.psd1')
    }

    It 'stages the paths when nothing changed yet' {
        Add-QuietReleaseCommitPaths -GitCommand $git -Paths @('a/One.psd1')
        @($gitCalls[1]) | Should -BeExactly @('add', '--', 'a/One.psd1')
    }

    It 'refuses <Case> before staging anything' -ForEach @(
        @{ Case = 'an unrelated change'; Changed = @('a/One.psd1', 'README.md') }
        @{ Case = 'a case variant of an allowed path'; Changed = @('A/One.psd1') }
    ) {
        $script:changed = $Changed
        { Add-QuietReleaseCommitPaths -GitCommand $git -Paths @('a/One.psd1') } | Should -Throw -ExpectedMessage 'ReleaseUnrelatedChangesBeforeCommit'
        $gitCalls.Count | Should -Be 1
    }
}
