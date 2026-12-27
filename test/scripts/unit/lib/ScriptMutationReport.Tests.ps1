#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:reportModule = Import-QuietTestLibrary -Name 'ScriptMutationReport'
    # A full PSMutant report of the given per-file rows.
    $script:newReport = {
        param([object[]]$Rows, [object[]]$Mutants = @(), [int]$Uncovered = 0, [int]$Reused = 0)
        $sum = { param($Name) [int](($Rows | ForEach-Object { $_[$Name] } | Measure-Object -Sum).Sum) }
        $total = & $sum 'total'
        [ordered]@{
            mutationScore = if ($total) { [Math]::Round(100 * (& $sum 'killed') / $total, 2) } else { 100 }
            total = $total; killed = (& $sum 'killed'); survived = (& $sum 'survived'); timedOut = (& $sum 'timedOut')
            skippedAsUncovered = $Uncovered; reused = $Reused; staleEquivalents = @(); runtimeErrors = 0; perFile = @($Rows); mutants = @($Mutants)
        }
    }
    $script:row = {
        param([string]$File, [int]$Killed, [int]$Survived = 0, [int]$TimedOut = 0)
        [ordered]@{ file = $File; score = [Math]::Round(100 * $Killed / ($Killed + $Survived), 2); killed = $Killed; survived = $Survived; total = $Killed + $Survived; timedOut = $TimedOut }
    }
}

Describe 'Format-QuietScriptsMutationScore' {
    It 'formats <Score> as <Expected>' -ForEach @(
        @{ Score = 100; Expected = '100 %' }
        @{ Score = 87.5; Expected = '87.5 %' }
        @{ Score = 0; Expected = '0 %' }
        @{ Score = '66.67'; Expected = '66.67 %' }
    ) {
        Format-QuietScriptsMutationScore $Score | Should -BeExactly $Expected
    }

    It 'says no mutant for a module without one' {
        Format-QuietScriptsMutationScore $null | Should -BeExactly 'no mutant'
    }

    It 'says partial for the row of a stopped run, whatever its score (<Score>)' -ForEach @(
        @{ Score = 100 }
        @{ Score = $null }
    ) {
        Format-QuietScriptsMutationScore $Score -Partial | Should -BeExactly 'partial'
    }

    It 'writes a dot whatever the culture' {
        $culture = [Globalization.CultureInfo]::CurrentCulture
        try {
            [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            Format-QuietScriptsMutationScore 12.25 | Should -BeExactly '12.25 %'
        } finally { [Globalization.CultureInfo]::CurrentCulture = $culture }
    }
}

Describe 'Get-QuietScriptsMutationOutcome' {
    BeforeAll {
        $script:modules = @(
            [pscustomobject]@{ Name = 'Alpha'; Path = 'scripts/lib/Alpha.psm1'; Equivalents = [ordered]@{ 'scripts/lib/Alpha.psm1:Get-Alpha:2 -> 3' = 'proof' } }
            [pscustomobject]@{ Name = 'Beta'; Path = 'scripts/lib/Beta.psm1'; Equivalents = [ordered]@{} }
        )
        # Alpha declares '1 -> 0' of its line 2 inline, and '2 -> 3' in its configuration.
        $script:outcomeRoot = [IO.Path]::Combine($TestDrive, 'outcome-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($script:outcomeRoot, 'scripts', 'lib', 'Alpha.psm1')) (@(
            '# PSMutant-Equivalent: 1 -> 0: declared inline.'
            '$a = 1'
            '$b = 2'
            '$c = 3'
        ) -join "`n")
    }

    It 'fails without a report' {
        $outcome = Get-QuietScriptsMutationOutcome -Report $null -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeFalse
        $outcome.Reasons | Should -Be @('no report')
        $outcome.Score | Should -BeNullOrEmpty
        $outcome.Total, $outcome.Killed, $outcome.Survived, $outcome.TimedOut, $outcome.Uncovered, $outcome.Equivalent, $outcome.Reused | Should -Be @(0, 0, 0, 0, 0, 0, 0)
        @($outcome.Files).Count | Should -Be 0
        @($outcome.Survivors).Count | Should -Be 0
        $outcome.PSObject.Properties.Name | Should -Contain 'Expected'
        $outcome.Expected | Should -BeNullOrEmpty -Because 'only a partial outcome expects more mutants than it judged'
    }

    It 'passes a full report in which every selected module scores 100 %, a module without mutant included' {
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 5 0 1)) @() 3 2 | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $outcome = Get-QuietScriptsMutationOutcome -Report $report -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeTrue
        @($outcome.Reasons).Count | Should -Be 0
        $outcome.Score | Should -Be 100
        $outcome.Total, $outcome.Killed, $outcome.Survived, $outcome.TimedOut, $outcome.Uncovered, $outcome.Equivalent, $outcome.Reused | Should -Be @(5, 5, 0, 1, 3, 0, 2)
        $outcome.PSObject.Properties.Name | Should -Contain 'Expected'
        $outcome.Expected | Should -BeNullOrEmpty
        $alpha, $beta = $outcome.Files
        $alpha.Name, $alpha.File, $alpha.Score, $alpha.Total, $alpha.Killed, $alpha.Survived, $alpha.TimedOut | Should -Be @('Alpha', 'scripts/lib/Alpha.psm1', 100, 5, 5, 0, 1)
        $beta.Name, $beta.File, $beta.Total, $beta.Killed, $beta.Survived, $beta.TimedOut | Should -Be @('Beta', 'scripts/lib/Beta.psm1', 0, 0, 0, 0)
        $beta.Score | Should -BeNullOrEmpty
    }

    It 'passes a module whose every mutant is declared equivalent, which PSMutant scores 0' {
        $empty = [ordered]@{ file = 'scripts/lib/Beta.psm1'; score = 0; killed = 0; survived = 0; total = 0; timedOut = 0 }
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 2), $empty) | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $outcome = Get-QuietScriptsMutationOutcome -Report $report -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeTrue
        @($outcome.Reasons).Count | Should -Be 0
        $beta = $outcome.Files[1]
        $beta.Name, $beta.Total, $beta.Killed, $beta.Survived, $beta.TimedOut | Should -Be @('Beta', 0, 0, 0, 0)
        $beta.Score | Should -BeNullOrEmpty
    }

    It 'fails <Case>' -ForEach @(
        @{ Case = 'a partial report'; Change = { param($r) $r.mode = 'Partial' }; Expected = @('mode Partial') }
        @{ Case = 'a module below 100 %'; Change = { param($r) $r.perFile = @((& $script:row 'scripts/lib/Alpha.psm1' 7 1)) }; Expected = @('Alpha 87.5 %, 1 survived') }
        @{ Case = 'a survivor that the rounded score hides'; Change = { param($r) $row = & $script:row 'scripts/lib/Alpha.psm1' 1999 1; $row.score = 100; $r.perFile = @($row) }; Expected = @('Alpha 100 %, 1 survived') }
        @{ Case = 'a score below 100 % without a survivor'; Change = { param($r) $row = & $script:row 'scripts/lib/Alpha.psm1' 4; $row.score = 99.9; $r.perFile = @($row) }; Expected = @('Alpha 99.9 %, 0 survived') }
        @{ Case = 'a row of an unselected file'; Change = { param($r) $r.perFile = @($r.perFile) + @((& $script:row 'scripts/lib/Gamma.psm1' 2)) }; Expected = @('unselected file scripts/lib/Gamma.psm1') }
        @{ Case = 'a row whose path differs in case'; Change = { param($r) $r.perFile = @((& $script:row 'scripts/lib/alpha.psm1' 2)) }; Expected = @('unselected file scripts/lib/alpha.psm1') }
        @{ Case = 'stale equivalents'; Change = { param($r) $r.staleEquivalents = @('scripts/lib/Alpha.psm1:Get-Alpha:1 -> 2', 'scripts/lib/Alpha.psm1:Get-Alpha:3 -> 4') }; Expected = @('2 stale equivalents') }
        @{ Case = 'runtime errors'; Change = { param($r) $r.runtimeErrors = 3 }; Expected = @('3 runtime errors') }
        @{ Case = 'every condition at once'; Change = { param($r) $r.mode = 'Changed'; $r.perFile = @((& $script:row 'scripts/lib/Beta.psm1' 1 1), (& $script:row 'scripts/lib/Gamma.psm1' 1)); $r.staleEquivalents = @('x'); $r.runtimeErrors = 1 }; Expected = @('mode Changed', 'Beta 50 %, 1 survived', 'unselected file scripts/lib/Gamma.psm1', '1 stale equivalents', '1 runtime errors') }
    ) {
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 4))
        $report.mode = $null
        & $Change $report
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeFalse
        $outcome.Reasons | Should -Be $Expected
    }

    It 'reads no mutant for a module whose row names its file in another case' {
        $report = & $script:newReport @((& $script:row 'scripts/lib/alpha.psm1' 2))
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $alpha = $outcome.Files[0]
        $alpha.Name, $alpha.Total, $alpha.Killed | Should -Be @('Alpha', 0, 0)
        $alpha.Score | Should -BeNullOrEmpty
    }

    It 'reads the first row of a file reported twice' {
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 4), (& $script:row 'scripts/lib/Alpha.psm1' 9))
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeTrue
        $outcome.Files[0].Total, $outcome.Files[0].Killed | Should -Be @(4, 4)
    }

    It 'ignores an empty stale-equivalent entry' {
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 4))
        $report.staleEquivalents = @('')
        (Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot).Passed | Should -BeTrue
    }

    It 'lists every counted survivor and nothing else' {
        $mutants = @(
            [ordered]@{ Id = 1; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 3; Operator = 'StringLiteral'; Description = "'a' -> ''"; Status = 'Survived'; KilledBy = $null }
            [ordered]@{ Id = 2; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 4; Operator = 'ReturnValue'; Description = 'return $null'; Status = 'Killed'; KilledBy = 'kills' }
            [ordered]@{ Id = 3; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 5; Operator = 'NumberLiteral'; Description = '0 -> 1'; Status = 'survived'; KilledBy = $null }
        )
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 2 1)) $mutants
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        @($outcome.Survivors).Count | Should -Be 1
        $outcome.Total, $outcome.Killed, $outcome.Survived | Should -Be @(3, 2, 1) -Because 'the counts are those of the report'
        $survivor = $outcome.Survivors[0]
        @($survivor.PSObject.Properties.Name) | Should -Be @('File', 'Line', 'Function', 'Operator', 'Description')
        $survivor.File, $survivor.Line, $survivor.Function, $survivor.Operator, $survivor.Description | Should -Be @('scripts/lib/Alpha.psm1', 3, 'Get-Alpha', 'StringLiteral', "'a' -> ''")
    }

    It 'leaves the declared equivalents out of the survivors of a passed report and counts them' {
        # PSMutant lists a declared equivalent with the status Survived, and leaves it out of every count.
        $mutants = @(
            [ordered]@{ Id = 1; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 2; Operator = 'NumberLiteral'; Description = '1 -> 0'; Status = 'Survived'; KilledBy = @() }
            [ordered]@{ Id = 2; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 3; Operator = 'NumberLiteral'; Description = '2 -> 3'; Status = 'Survived'; KilledBy = @() }
            [ordered]@{ Id = 3; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 4; Operator = 'NumberLiteral'; Description = '3 -> 4'; Status = 'Killed'; KilledBy = @('kills') }
        )
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 1)) $mutants
        $report.declaredEquivalent = 2
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeTrue
        $outcome.Survived, $outcome.Equivalent | Should -Be @(0, 2)
        @($outcome.Survivors).Count | Should -Be 0
    }

    It 'still lists a survivor beside a declared equivalent of the same line' {
        $mutants = @(
            [ordered]@{ Id = 1; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 2; Operator = 'NumberLiteral'; Description = '1 -> 0'; Status = 'Survived'; KilledBy = @() }
            [ordered]@{ Id = 2; Function = 'Get-Alpha'; File = 'scripts/lib/Alpha.psm1'; Line = 2; Operator = 'NumberLiteral'; Description = '1 -> 2'; Status = 'Survived'; KilledBy = @() }
        )
        $report = & $script:newReport @((& $script:row 'scripts/lib/Alpha.psm1' 1 1)) $mutants
        $report.declaredEquivalent = 1
        $outcome = Get-QuietScriptsMutationOutcome -Report ($report | ConvertTo-Json -Depth 6 | ConvertFrom-Json) -Modules $script:modules -WorkspaceRoot $script:outcomeRoot
        $outcome.Passed | Should -BeFalse
        $outcome.Survived, $outcome.Equivalent | Should -Be @(1, 1)
        @($outcome.Survivors | ForEach-Object { '{0}:{1} {2}' -f $_.File, $_.Line, $_.Description }) | Should -Be @('scripts/lib/Alpha.psm1:2 1 -> 2')
    }
}

Describe 'Get-QuietScriptsMutationJournalOutcome' {
    BeforeAll {
        $script:journalRoot = [IO.Path]::Combine($TestDrive, 'journal-' + [guid]::NewGuid().ToString('N'))
        # Alpha declares: line 2 from line 1, line 6 from line 3 (a stacked comment and a blank line between), and a
        # description that differs from its survivor by case only on line 8 for line 9.
        $null = New-QuietTestFile ([IO.Path]::Combine($script:journalRoot, 'scripts', 'lib', 'Alpha.psm1')) (@(
            '# PSMutant-Equivalent: 1 -> 0: the first line declares the second.'
            '$a = 1'
            '    # psmutant-equivalent: ''y'' -> '''': PSMutant reads the marker in any case.'
            '#PSMutant-Equivalent : ''w'' -> '''': another mutant of line 6.'
            ''
            '$y = ''y'' + ''w'' + ''v'''
            '$z = ''y'''
            '# PSMutant-Equivalent: $false -> $true: only that description.'
            '$f = $False'
        ) -join "`n")
        # Beta's last line declares a description that no line of Beta follows.
        $null = New-QuietTestFile ([IO.Path]::Combine($script:journalRoot, 'scripts', 'lib', 'Beta.psm1')) (@(
            '$b = ''last'''
            '$c = 2'
            '# PSMutant-Equivalent: ''last'' -> '''': belongs to no line.'
        ) -join "`n")
        $script:journalModules = @(
            [pscustomobject]@{ Name = 'Alpha'; Path = 'scripts/lib/Alpha.psm1'; Equivalents = [ordered]@{ 'scripts/lib/Alpha.psm1:Get-Alpha:2 -> 3' = 'proof'; 'scripts/lib/Alpha.psm1:Get-Alpha:12 -> 4' = 'proof' } }
            [pscustomobject]@{ Name = 'Beta'; Path = 'scripts/lib/Beta.psm1'; Equivalents = [ordered]@{} }
        )
        $script:record = {
            param([int]$Index, [string]$Verdict, [string]$File, [int]$Line, [string]$Description)
            [ordered]@{ Index = $Index; Total = 40; Verdict = $Verdict; File = $File; Line = $Line; Description = $Description } | ConvertTo-Json -Compress
        }
    }

    It 'leaves out a journal survivor whose description a configuration key declares in another case, as PSMutant does' {
        $modules = @([pscustomobject]@{ Name = 'Alpha'; Path = 'scripts/lib/Alpha.psm1'; Equivalents = [ordered]@{ 'scripts/lib/Alpha.psm1:Get-Alpha:$X -> $NULL' = 'proof' } })
        $outcome = Get-QuietScriptsMutationJournalOutcome -Journal @(& $script:record 1 'Survived' 'Alpha.psm1' 2 '$x -> $null') -Modules $modules -WorkspaceRoot $script:journalRoot
        $outcome.Reasons | Should -Not -Contain 'Alpha, 1 survived'
        @($outcome.Survivors).Count | Should -Be 0
    }

    It 'counts the verdicts of each module, leaves out the declared equivalents and never passes' {
        $journal = @(
            & $script:record 1 'Killed' 'Alpha.psm1' 2 '$a -> $null'
            & $script:record 2 'Survived' 'Alpha.psm1' 2 '1 -> 0'
            & $script:record 3 'Survived' 'Alpha.psm1' 2 '2 -> 3'
            & $script:record 4 'Survived' 'Alpha.psm1' 2 '2 -> 4'
            & $script:record 5 'Survived' 'Alpha.psm1' 6 "'y' -> ''"
            & $script:record 6 'Survived' 'Alpha.psm1' 6 "'w' -> ''"
            & $script:record 7 'Survived' 'Alpha.psm1' 6 "'v' -> ''"
            & $script:record 8 'Survived' 'Alpha.psm1' 7 "'y' -> ''"
            & $script:record 9 'Survived' 'Alpha.psm1' 9 '$False -> $true'
            ''
            & $script:record 10 'Error' 'Alpha.psm1' 9 'drops a brace'
            & $script:record 11 'killed' 'Alpha.psm1' 2 'another case'
            & $script:record 12 'survived' 'Alpha.psm1' 2 'another case'
            & $script:record 13 'Killed' 'Beta.psm1' 2 '2 -> 3'
            & $script:record 14 'Survived' 'Beta.psm1' 1 "'last' -> ''"
            & $script:record 15 'Killed' 'Gamma.psm1' 1 'outside'
            & $script:record 16 'Survived' 'Gamma.psm1' 1 'outside'
            & $script:record 17 'Killed' 'alpha.psm1' 1 'another case'
            '{"Index":18,"To'
        )
        $outcome = Get-QuietScriptsMutationJournalOutcome -Journal $journal -Modules $script:journalModules -WorkspaceRoot $script:journalRoot
        $outcome.Passed | Should -BeFalse
        $outcome.Reasons | Should -Be @(
            'no report'
            'stopped after 17 of 40 mutants: their verdicts come from mutants.jsonl, without a score'
            'Alpha, 4 survived'
            'Beta, 1 survived'
            'unselected file Gamma.psm1'
            'unselected file alpha.psm1'
            '3 mutants did not compile or load'
        )
        $outcome.Score | Should -BeNullOrEmpty
        $outcome.Expected | Should -Be 40
        $outcome.Total, $outcome.Killed, $outcome.Survived, $outcome.TimedOut, $outcome.Uncovered, $outcome.Equivalent, $outcome.Reused | Should -Be @(7, 2, 5, 0, 0, 4, 0)
        $alpha, $beta = $outcome.Files
        $alpha.Name, $alpha.File, $alpha.Total, $alpha.Killed, $alpha.Survived, $alpha.TimedOut | Should -Be @('Alpha', 'scripts/lib/Alpha.psm1', 5, 1, 4, 0)
        $alpha.Score | Should -BeNullOrEmpty
        $beta.Name, $beta.File, $beta.Total, $beta.Killed, $beta.Survived, $beta.TimedOut | Should -Be @('Beta', 'scripts/lib/Beta.psm1', 2, 1, 1, 0)
        @($outcome.Survivors | ForEach-Object { '{0}:{1} {2}' -f $_.File, $_.Line, $_.Description }) | Should -Be @(
            'scripts/lib/Alpha.psm1:2 2 -> 4'
            "scripts/lib/Alpha.psm1:6 'v' -> ''"
            "scripts/lib/Alpha.psm1:7 'y' -> ''"
            'scripts/lib/Alpha.psm1:9 $False -> $true'
            "scripts/lib/Beta.psm1:1 'last' -> ''"
        )
        $survivor = $outcome.Survivors[0]
        @($survivor.PSObject.Properties.Name) | Should -Be @('File', 'Line', 'Function', 'Operator', 'Description')
        $survivor.Function, $survivor.Operator | Should -Be @($null, $null)
        $survivor.Line | Should -BeOfType [int]
    }

    It 'reports a stop before any verdict, and no other reason' {
        $outcome = Get-QuietScriptsMutationJournalOutcome -Journal @() -Modules $script:journalModules -WorkspaceRoot $script:journalRoot
        $outcome.Reasons | Should -Be @('no report', 'stopped after 0 of 0 mutants: their verdicts come from mutants.jsonl, without a score')
        $outcome.Expected | Should -Be 0
        $outcome.Total, $outcome.Killed, $outcome.Survived | Should -Be @(0, 0, 0)
        @($outcome.Files.Total) | Should -Be @(0, 0)
        @($outcome.Survivors).Count | Should -Be 0
    }
}

Describe 'ConvertTo-QuietScriptsMutationMarkdown' {
    It 'renders a failed outcome with its reasons, modules and survivors' {
        $outcome = [pscustomobject]@{
            Passed = $false; Reasons = @('Alpha 87.5 %, 1 survived', 'x|y', "two`r`nlines"); Total = 9; Killed = 7; TimedOut = 1; Survived = 1; Uncovered = 2; Equivalent = 4; Reused = 3
            Files = @(
                [pscustomobject]@{ Name = 'Alpha'; Score = 87.5; Total = 8; Killed = 7; TimedOut = 1; Survived = 1 }
                [pscustomobject]@{ Name = 'Beta'; Score = $null; Total = 0; Killed = 0; TimedOut = 0; Survived = 0 }
            )
            Survivors = @([pscustomobject]@{ File = 'scripts/lib/Alpha.psm1'; Line = 4; Function = 'Get-A|B'; Operator = 'StringLiteral'; Description = "'a' -> ``x``" })
        }
        $expected = @(
            '# Script mutation (PSMutant)'
            ''
            'Failed: state Success, 9 mutants, 7 killed, 1 timed out, 1 survived, 2 not covered by the tests, 4 declared equivalent, 3 verdicts reused from the previous report.'
            '- Alpha 87.5 %, 1 survived'
            '- x\|y'
            '- two  lines'
            ''
            '| Module | Score | Mutants | Killed | Timed out | Survived |'
            '| --- | ---: | ---: | ---: | ---: | ---: |'
            '| Alpha | 87.5 % | 8 | 7 | 1 | 1 |'
            '| Beta | no mutant | 0 | 0 | 0 | 0 |'
            ''
            '## Survivors'
            ''
            "- scripts/lib/Alpha.psm1:4 Get-A\|B StringLiteral: ``'a' -> 'x'``"
        ) -join "`n"
        ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State 'Success' | Should -BeExactly ($expected + "`n")
    }

    It 'says <Verdict> for a passed outcome in state <State>, without a survivors section' -ForEach @(
        @{ State = 'Success'; Verdict = 'Passed' }
        @{ State = 'Timeout'; Verdict = 'Failed' }
        @{ State = 'success'; Verdict = 'Failed' }
    ) {
        $outcome = [pscustomobject]@{ Passed = $true; Reasons = @(); Total = 2; Killed = 2; TimedOut = 0; Survived = 0; Uncovered = 0; Reused = 0; Files = @([pscustomobject]@{ Name = 'Alpha'; Score = 100; Total = 2; Killed = 2; TimedOut = 0; Survived = 0 }); Survivors = @() }
        $text = ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State $State
        $text.Split("`n")[2] | Should -BeExactly "${Verdict}: state $State, 2 mutants, 2 killed, 0 timed out, 0 survived, 0 not covered by the tests, 0 declared equivalent, 0 verdicts reused from the previous report."
        $text | Should -Not -Match 'Survivors'
        $text | Should -Match '\| Alpha \| 100 % \| 2 \| 2 \| 0 \| 0 \|'
    }

    It 'renders a partial outcome without a score, and a survivor by its file, line and description' {
        $outcome = [pscustomobject]@{
            Passed = $false; Reasons = @('no report'); Total = 3; Killed = 2; TimedOut = 0; Survived = 1; Uncovered = 0; Reused = 0; Expected = 9
            Files = @([pscustomobject]@{ Name = 'Alpha'; Score = $null; Total = 3; Killed = 2; TimedOut = 0; Survived = 1 })
            Survivors = @([pscustomobject]@{ File = 'scripts/lib/Alpha.psm1'; Line = 4; Function = $null; Operator = $null; Description = "'a' -> ''" })
        }
        $text = ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State 'Timeout'
        $text | Should -Match '\| Alpha \| partial \| 3 \| 2 \| 0 \| 1 \|'
        $text.Split("`n") | Should -Contain "- scripts/lib/Alpha.psm1:4: ``'a' -> ''``"
    }

    It 'counts zero for every count an outcome lacks' {
        $text = ConvertTo-QuietScriptsMutationMarkdown -Outcome ([pscustomobject]@{ Passed = $false; Reasons = @('no report'); Files = @([pscustomobject]@{ Name = 'Alpha'; Score = $null }) }) -State 'Crash'
        $text.Split("`n")[2] | Should -BeExactly 'Failed: state Crash, 0 mutants, 0 killed, 0 timed out, 0 survived, 0 not covered by the tests, 0 declared equivalent, 0 verdicts reused from the previous report.'
        $text | Should -Match '\| Alpha \| no mutant \| 0 \| 0 \| 0 \| 0 \|'
    }

    It 'renders a null module row and a null survivor as empty cells, without an error' {
        $alpha = [pscustomobject]@{ Name = 'Alpha'; Score = 100; Total = 1; Killed = 1; TimedOut = 0; Survived = 0 }
        $survivor = [pscustomobject]@{ File = 'f'; Line = 1; Description = 'd' }
        $outcome = [pscustomobject]@{ Passed = $false; Reasons = @(); Files = @($null, $alpha); Survivors = @($null, $survivor) }
        $output = @(ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State 'Failed' 2>&1)
        @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty
        $lines = ([string]$output[0]).Split("`n")
        $lines | Should -Contain '|  | no mutant | 0 | 0 | 0 | 0 |'
        $lines | Should -Contain '| Alpha | 100 % | 1 | 1 | 0 | 0 |'
        $lines | Should -Contain '- :: ``'
        $lines | Should -Contain '- f:1: `d`'
    }

    It 'formats a fractional score with a dot whatever the culture' {
        $culture = [Globalization.CultureInfo]::CurrentCulture
        try {
            [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $outcome = [pscustomobject]@{ Passed = $false; Reasons = @(); Total = 3; Killed = 2; TimedOut = 0; Survived = 1; Uncovered = 0; Reused = 0; Files = @([pscustomobject]@{ Name = 'Alpha'; Score = 66.67; Total = 3; Killed = 2; TimedOut = 0; Survived = 1 }); Survivors = @() }
            ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State 'Failed' | Should -Match '\| Alpha \| 66\.67 % \|'
        } finally { [Globalization.CultureInfo]::CurrentCulture = $culture }
    }
}

Describe 'Assert-QuietScriptMutationShards' {
    BeforeAll {
        $script:required = @(
            [pscustomobject]@{ Name = 'Alpha'; Path = 'scripts/lib/Alpha.psm1' }
            [pscustomobject]@{ Name = 'Beta'; Path = 'scripts/lib/Beta.psm1' }
            [pscustomobject]@{ Name = 'Gamma'; Path = 'scripts/lib/Gamma.psm1' }
        )
        # The result.json of one batch, as the driver writes it and the check reads it back.
        $script:newResult = {
            param([string[]]$Names, [string]$State = 'Success', [bool]$Passed = $true)
            $files = foreach ($name in $Names) { [ordered]@{ Name = $name; File = "scripts/lib/$name.psm1"; Score = 100; Total = 4; Killed = 4; Survived = 0; TimedOut = 1 } }
            [ordered]@{ SchemaVersion = 1; State = $State; Seed = 7; Modules = @($Names); Passed = $Passed; Reasons = @(); Files = @($files) } | ConvertTo-Json -Depth 5 | ConvertFrom-Json
        }
    }

    It 'returns the receipt of batches that cover every module once, in configuration order' {
        $receipt = Assert-QuietScriptMutationShards -Modules $script:required -Results @((& $script:newResult 'Gamma', 'Alpha'), (& $script:newResult 'Beta'))
        $receipt.SchemaVersion | Should -Be 1
        $receipt.Passed | Should -BeTrue
        @($receipt.Targets.Name) | Should -Be @('Alpha', 'Beta', 'Gamma')
        $alpha = $receipt.Targets[0]
        @($alpha.PSObject.Properties.Name) | Should -Be @('Name', 'File', 'Score', 'Total', 'Killed', 'Survived', 'TimedOut')
        $alpha.File, $alpha.Score, $alpha.Total, $alpha.Killed, $alpha.Survived, $alpha.TimedOut | Should -Be @('scripts/lib/Alpha.psm1', 100, 4, 4, 0, 1)
    }

    It 'accepts a module without mutant, whose score is null' {
        $result = & $script:newResult 'Alpha', 'Beta', 'Gamma'
        $result.Files[1].Score = $null; $result.Files[1].Total = 0
        $receipt = Assert-QuietScriptMutationShards -Modules $script:required -Results @($result)
        $receipt.Targets[1].Score | Should -BeNullOrEmpty
        $receipt.Targets[1].Total | Should -Be 0
    }

    It 'reads the first row of a module that a batch reports twice' {
        $result = & $script:newResult 'Alpha', 'Beta', 'Gamma'
        $second = $result.Files[0] | ConvertTo-Json | ConvertFrom-Json
        $second.Total = 9
        $result.Files = @($result.Files[0], $second, $result.Files[1], $result.Files[2])
        $receipt = Assert-QuietScriptMutationShards -Modules $script:required -Results @($result)
        $receipt.Targets[0].Total | Should -Be 4
    }

    It 'reports a missing module whose name ends or starts the name of a failed one' {
        $modules = @('RunLog', 'Log', 'LogFile' | ForEach-Object { [pscustomobject]@{ Name = $_; Path = "scripts/lib/$_.psm1" } })
        $failed = & $script:newResult 'RunLog', 'LogFile' -State 'Failed' -Passed $false
        { Assert-QuietScriptMutationShards -Modules $modules -Results @($failed) } | Should -Throw -ExpectedMessage 'ScriptMutationShardFailed: RunLog; ScriptMutationShardFailed: LogFile; ScriptMutationShardMissing: Log'
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'no result'; Results = { @() }; Expected = 'ScriptMutationShardReportsMissing; ScriptMutationShardMissing: Alpha; ScriptMutationShardMissing: Beta; ScriptMutationShardMissing: Gamma' }
        @{ Case = 'only null results'; Results = { @($null) }; Expected = 'ScriptMutationShardReportsMissing; ScriptMutationShardMissing: Alpha; ScriptMutationShardMissing: Beta; ScriptMutationShardMissing: Gamma' }
        @{ Case = 'a missing module'; Results = { @((& $script:newResult 'Alpha', 'Beta')) }; Expected = 'ScriptMutationShardMissing: Gamma' }
        @{ Case = 'a module of two batches'; Results = { @((& $script:newResult 'Alpha', 'Beta'), (& $script:newResult 'Beta', 'Gamma')) }; Expected = 'ScriptMutationShardDuplicate: Beta' }
        @{ Case = 'an unknown module'; Results = { @((& $script:newResult 'Alpha', 'Beta', 'Gamma', 'Delta')) }; Expected = 'ScriptMutationShardUnknown: Delta' }
        @{ Case = 'a module name in another case'; Results = { @((& $script:newResult 'Alpha', 'beta', 'Gamma')) }; Expected = 'ScriptMutationShardUnknown: beta; ScriptMutationShardMissing: Beta' }
        @{ Case = 'a failed batch'; Results = { @((& $script:newResult 'Alpha'), (& $script:newResult 'Beta', 'Gamma' -State 'Failed' -Passed $false)) }; Expected = 'ScriptMutationShardFailed: Beta; ScriptMutationShardFailed: Gamma' }
        @{ Case = 'a batch whose gate failed'; Results = { @((& $script:newResult 'Alpha', 'Beta', 'Gamma' -Passed $false)) }; Expected = 'ScriptMutationShardFailed: Alpha; ScriptMutationShardFailed: Beta; ScriptMutationShardFailed: Gamma' }
        @{ Case = 'a batch that timed out'; Results = { @((& $script:newResult 'Alpha', 'Beta', 'Gamma' -State 'Timeout')) }; Expected = 'ScriptMutationShardFailed: Alpha; ScriptMutationShardFailed: Beta; ScriptMutationShardFailed: Gamma' }
        @{ Case = 'a batch in lower-case state'; Results = { @((& $script:newResult 'Alpha', 'Beta', 'Gamma' -State 'success')) }; Expected = 'ScriptMutationShardFailed: Alpha; ScriptMutationShardFailed: Beta; ScriptMutationShardFailed: Gamma' }
        @{ Case = 'a Passed value that is not a boolean'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Passed = 'true'; @($r) }; Expected = 'ScriptMutationShardFailed: Alpha; ScriptMutationShardFailed: Beta; ScriptMutationShardFailed: Gamma' }
        @{ Case = 'a module reported for another file'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Files[0].File = 'scripts/lib/Old.psm1'; @($r) }; Expected = 'ScriptMutationShardStale: Alpha' }
        @{ Case = 'a module reported for its file in another case'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Files[0].File = 'scripts/lib/alpha.psm1'; @($r) }; Expected = 'ScriptMutationShardStale: Alpha' }
        @{ Case = 'a module whose row is named in another case'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Files[0].Name = 'alpha'; @($r) }; Expected = 'ScriptMutationShardStale: Alpha' }
        @{ Case = 'a module without its row'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Files = @($r.Files[1], $r.Files[2]); @($r) }; Expected = 'ScriptMutationShardStale: Alpha' }
        @{ Case = 'another schema version'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.SchemaVersion = 2; @($r) }; Expected = 'ScriptMutationShardReportInvalid; ScriptMutationShardMissing: Alpha; ScriptMutationShardMissing: Beta; ScriptMutationShardMissing: Gamma' }
        @{ Case = 'a result without modules'; Results = { $r = & $script:newResult 'Alpha', 'Beta', 'Gamma'; $r.Modules = @(); @($r) }; Expected = 'ScriptMutationShardReportInvalid; ScriptMutationShardMissing: Alpha; ScriptMutationShardMissing: Beta; ScriptMutationShardMissing: Gamma' }
        @{ Case = 'every issue at once'; Results = { @((& $script:newResult 'Alpha', 'Delta'), (& $script:newResult 'Alpha' -State 'Crash' -Passed $false)) }; Expected = 'ScriptMutationShardUnknown: Delta; ScriptMutationShardDuplicate: Alpha; ScriptMutationShardMissing: Beta; ScriptMutationShardMissing: Gamma' }
    ) {
        { Assert-QuietScriptMutationShards -Modules $script:required -Results (& $Results) } | Should -Throw -ExpectedMessage $Expected
    }
}

Describe 'Read-QuietScriptMutationResults' {
    BeforeEach { $script:resultsRoot = [IO.Path]::Combine($TestDrive, 'results-' + [guid]::NewGuid().ToString('N')) }

    It 'reads every result.json below the root, sorted by path, and ignores the other files' {
        $null = New-QuietTestFile ([IO.Path]::Combine($resultsRoot, 'batch-02', 'result.json')) '{"Batch":2}'
        $null = New-QuietTestFile ([IO.Path]::Combine($resultsRoot, 'batch-01', 'nested', 'result.json')) '{"Batch":1}'
        $null = New-QuietTestFile ([IO.Path]::Combine($resultsRoot, 'batch-01', 'report.json')) 'not json'
        $results = @(Read-QuietScriptMutationResults -ReportRoot $resultsRoot)
        (@($results.Batch) -join ',') | Should -BeExactly '1,2'
    }

    It 'reads nothing from a missing root, without an error' {
        # Stop turns the error of a listing of the missing root into a failure: the root is checked before it is listed.
        @(Read-QuietScriptMutationResults -ReportRoot ([IO.Path]::Combine($resultsRoot, 'missing')) -ErrorAction Stop).Count | Should -Be 0
    }

    It 'reads a result of exactly 4 MiB and refuses one byte more' {
        $path = [IO.Path]::Combine($resultsRoot, 'batch-01', 'result.json')
        $null = New-QuietTestFile $path ('{"Batch":1}' + (' ' * (4194304 - 11)))
        (Read-QuietScriptMutationResults -ReportRoot $resultsRoot).Batch | Should -Be 1
        [IO.File]::AppendAllText($path, ' ')
        { Read-QuietScriptMutationResults -ReportRoot $resultsRoot } | Should -Throw -ExpectedMessage 'ScriptMutationShardReportInvalid'
    }

    It 'refuses a result that is <Case>' -ForEach @(
        @{ Case = 'not JSON'; Bytes = [byte[]][char[]]'{' }
        @{ Case = 'not UTF-8'; Bytes = [byte[]](0x22, 0xFF, 0x22) }
    ) {
        $path = [IO.Path]::Combine($resultsRoot, 'batch-01', 'result.json')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::WriteAllBytes($path, $Bytes)
        { Read-QuietScriptMutationResults -ReportRoot $resultsRoot } | Should -Throw -ExpectedMessage 'ScriptMutationShardReportInvalid'
    }

    It 'refuses a result that is a link' {
        $target = New-QuietTestFile ([IO.Path]::Combine($resultsRoot, 'elsewhere', 'target.json')) '{"Batch":1}'
        $link = [IO.Path]::Combine($resultsRoot, 'batch-01', 'result.json')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($link))
        try { $null = New-Item -ItemType SymbolicLink -Path $link -Target $target -ErrorAction Stop }
        catch { Set-ItResult -Skipped -Because 'this session may not create a file link (Windows without the privilege)'; return }
        { Read-QuietScriptMutationResults -ReportRoot $resultsRoot } | Should -Throw -ExpectedMessage 'ScriptMutationShardReportInvalid'
    }
}

Describe 'Get-QuietScriptMutationSurvivors' {
    BeforeAll {
        $script:survivorRoot = [IO.Path]::Combine($TestDrive, 'survivors-' + [guid]::NewGuid().ToString('N'))
        # Alpha declares its line 2 inline; its configuration declares '2 -> 3' in any function.
        $null = New-QuietTestFile ([IO.Path]::Combine($survivorRoot, 'scripts', 'lib', 'Alpha.psm1')) (@(
            '# PSMutant-Equivalent: 1 -> 0: declared inline.'
            '$a = 1'
            '$b = 2'
        ) -join "`n")
        $script:survivorModules = @([pscustomobject]@{ Name = 'Alpha'; Path = 'scripts/lib/Alpha.psm1'; Equivalents = [ordered]@{ 'scripts/lib/Alpha.psm1:Get-Alpha:2 -> 3' = 'proof' } })
        $script:survivor = { param([string]$File, [int]$Line, [string]$Description) [pscustomobject]@{ File = $File; Line = $Line; Function = 'Get-Alpha'; Operator = 'NumberLiteral'; Description = $Description } }
    }

    It 'keeps the survivors not declared equivalent, those of an unconfigured file included, sorted by file and line' {
        $results = @(
            [pscustomobject]@{ Survivors = @(
                    (& $survivor 'scripts/lib/Zeta.psm1' 4 '1 -> 0')
                    (& $survivor 'scripts/lib/Alpha.psm1' 3 '2 -> 1')
                ) }
            [pscustomobject]@{ Survivors = @(
                    (& $survivor 'scripts/lib/Alpha.psm1' 2 '1 -> 0')
                    (& $survivor 'scripts/lib/Alpha.psm1' 3 '2 -> 3')
                    (& $survivor 'scripts/lib/Alpha.psm1' 2 '1 -> 2')
                ) }
        )
        $counted = @(Get-QuietScriptMutationSurvivors -Modules $survivorModules -Results $results -WorkspaceRoot $survivorRoot)
        @($counted | ForEach-Object { '{0}:{1}:{2}' -f $_.File, $_.Line, $_.Description }) | Should -Be @(
            'scripts/lib/Alpha.psm1:2:1 -> 2'
            'scripts/lib/Alpha.psm1:3:2 -> 1'
            'scripts/lib/Zeta.psm1:4:1 -> 0'
        )
        $counted[0].Line | Should -BeOfType [int]
        $counted[0].Function | Should -BeExactly 'Get-Alpha'
        $counted[0].Operator | Should -BeExactly 'NumberLiteral'
    }

    It 'counts a survivor of another function whose description a configuration key of the module declares' {
        $other = & $survivor 'scripts/lib/Alpha.psm1' 3 '2 -> 3'
        $other.Function = 'Get-Beta'
        $declared = & $survivor 'scripts/lib/Alpha.psm1' 3 '2 -> 3'
        $counted = @(Get-QuietScriptMutationSurvivors -Modules $survivorModules -Results @([pscustomobject]@{ Survivors = @($other, $declared) }) -WorkspaceRoot $survivorRoot)
        @($counted | ForEach-Object { '{0}:{1}' -f $_.Function, $_.Description }) | Should -Be @('Get-Beta:2 -> 3')
    }

    It 'leaves out a survivor whose key the configuration declares in another case, as PSMutant does' {
        $cased = & $survivor 'scripts/lib/Alpha.psm1' 3 '2 -> 3'
        $cased.Function = 'GET-ALPHA'
        @(Get-QuietScriptMutationSurvivors -Modules $survivorModules -Results @([pscustomobject]@{ Survivors = @($cased) }) -WorkspaceRoot $survivorRoot).Count | Should -Be 0
    }

    It 'counts a survivor past the end of its source, and reads a declaration down to the last line' {
        $null = New-QuietTestFile ([IO.Path]::Combine($survivorRoot, 'scripts', 'lib', 'Omega.psm1')) (@(
            '# PSMutant-Equivalent: 1 -> 0: declares the last line.'
            '$a = 1'
        ) -join "`n")
        $null = New-QuietTestFile ([IO.Path]::Combine($survivorRoot, 'scripts', 'lib', 'Sigma.psm1')) '# PSMutant-Equivalent: 1 -> 0: declares no line.'
        $modules = @('Omega', 'Sigma' | ForEach-Object { [pscustomobject]@{ Name = $_; Path = "scripts/lib/$_.psm1"; Equivalents = [ordered]@{} } })
        $listed = @((& $survivor 'scripts/lib/Omega.psm1' 2 '1 -> 0'), (& $survivor 'scripts/lib/Omega.psm1' 9 '1 -> 0'), (& $survivor 'scripts/lib/Sigma.psm1' 2 '1 -> 0'))
        $counted = @(Get-QuietScriptMutationSurvivors -Modules $modules -Results @([pscustomobject]@{ Survivors = $listed }) -WorkspaceRoot $survivorRoot)
        @($counted | ForEach-Object { '{0}:{1}' -f $_.File, $_.Line }) | Should -Be @('scripts/lib/Omega.psm1:9', 'scripts/lib/Sigma.psm1:2')
    }

    It 'answers false, not nothing, for a line past the end of its source' {
        $null = New-QuietTestFile ([IO.Path]::Combine($survivorRoot, 'scripts', 'lib', 'Short.psm1')) '$a = 1'
        $short = [pscustomobject]@{ Name = 'Short'; Path = 'scripts/lib/Short.psm1'; Equivalents = [ordered]@{} }
        $answer = & $reportModule { param($Module, $Record, $Root) Test-QuietScriptsMutationEquivalent -Module $Module -Record $Record -WorkspaceRoot $Root } $short (& $survivor 'scripts/lib/Short.psm1' 9 '1 -> 0') $survivorRoot
        $answer | Should -BeOfType [bool]
        $answer | Should -BeFalse
    }

    It 'reads no member of a null result, a result without survivors or a null survivor' {
        $results = @($null, [pscustomobject]@{ State = 'Success' }, [pscustomobject]@{ Survivors = @($null) })
        @(Get-QuietScriptMutationSurvivors -Modules $survivorModules -Results $results -WorkspaceRoot $survivorRoot -ErrorAction Stop).Count | Should -Be 0
    }

    It 'lists nothing without results' {
        @(Get-QuietScriptMutationSurvivors -Modules $survivorModules -WorkspaceRoot $survivorRoot).Count | Should -Be 0
    }
}