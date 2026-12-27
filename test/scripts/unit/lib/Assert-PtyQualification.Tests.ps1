#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: AllScripts
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name Assert-PtyQualification
    $validSummary=[pscustomobject]@{
        State=[pscustomobject]@{State='Success'}
        Baseline=[pscustomobject]@{State='Success';Assertions=43;PropertyGroups=6;Failed=0}
        Fuzz=[pscustomobject]@{State='Success';RequestedRuns=20000;ExecutedRuns=20000}
        Mutation=[pscustomobject]@{Selected=31;Killed=31;Survived=0;Invalid=0;Timeout=0;Error=0}
    }
}

Describe 'Assert-PtyQualification' {
    It 'accepts a complete native qualification' {
        { Assert-PtyQualification -Summary $validSummary } | Should -Not -Throw
    }

    It 'rejects an incomplete <Case> qualification' -ForEach @(
        @{Case='overall state';Edit={param($s)$s.State.State='Failed'}}
        @{Case='baseline state';Edit={param($s)$s.Baseline.State='Failed'}}
        @{Case='too few assertions';Edit={param($s)$s.Baseline.Assertions=42}}
        @{Case='too few property groups';Edit={param($s)$s.Baseline.PropertyGroups=5}}
        @{Case='failed baseline assertions';Edit={param($s)$s.Baseline.Failed=1}}
        @{Case='fuzz state';Edit={param($s)$s.Fuzz.State='Failed'}}
        @{Case='too few fuzz runs requested';Edit={param($s)$s.Fuzz.RequestedRuns=19999}}
        @{Case='incomplete fuzz execution';Edit={param($s)$s.Fuzz.ExecutedRuns=19999}}
        @{Case='too few selected mutants';Edit={param($s)$s.Mutation.Selected=30}}
        @{Case='a mutant not killed';Edit={param($s)$s.Mutation.Killed=30}}
        @{Case='a surviving mutant';Edit={param($s)$s.Mutation.Survived=1}}
        @{Case='an invalid mutant';Edit={param($s)$s.Mutation.Invalid=1}}
        @{Case='a timed-out mutant';Edit={param($s)$s.Mutation.Timeout=1}}
        @{Case='a mutation error';Edit={param($s)$s.Mutation.Error=1}}
        @{Case='baseline not run';Edit={param($s)$s.Baseline.State='NotRun'}}
        @{Case='fuzz not requested';Edit={param($s)$s.Fuzz.State='NotRequested'}}
        @{Case='fuzz timeout';Edit={param($s)$s.Fuzz.State='Timeout'}}
        @{Case='no fuzz execution count';Edit={param($s)$s.Fuzz.ExecutedRuns=$null}}
        @{Case='a complete but reduced fuzz budget';Edit={param($s)$s.Fuzz.RequestedRuns=1000;$s.Fuzz.ExecutedRuns=1000}}
        @{Case='no selected mutant';Edit={param($s)$s.Mutation.Selected=0;$s.Mutation.Killed=0}}
        @{Case='a complete but reduced mutation catalogue';Edit={param($s)$s.Mutation.Selected=30;$s.Mutation.Killed=30}}
        @{Case='a survivor counted in place of a kill';Edit={param($s)$s.Mutation.Killed=30;$s.Mutation.Survived=1}}
        @{Case='overall state in another case';Edit={param($s)$s.State.State='success'}}
        @{Case='baseline state in another case';Edit={param($s)$s.Baseline.State='success'}}
        @{Case='fuzz state in another case';Edit={param($s)$s.Fuzz.State='success'}}
    ) {
        $summary=ConvertFrom-Json -AsHashtable -InputObject (ConvertTo-Json -InputObject $validSummary -Depth 8)
        & $Edit $summary
        { Assert-PtyQualification -Summary $summary } | Should -Throw -ExpectedMessage 'NativeQualificationIncomplete*' -Because $Case
    }
}
