#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'MutationShards'
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Assert-RunProfileMutationShards.ps1')
    # The checkout itself is the workspace, so a renamed input or catalogue fails here.
    $workspace=[IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot))
    $catalogue=@((Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($workspace,'test/scripts/RunProfiles.Mutation.Catalogue.psd1'))).Mutants)
    $identity=Get-QuietRunProfileMutationIdentity -WorkspaceRoot $workspace
    $revision='b'*40
    # Writes the two shard reports a complete campaign would upload; -Change edits them before they are saved.
    $download={param([scriptblock]$Change={param($r) $r})
        $root=[IO.Path]::Combine($TestDrive,'download-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        $reports=@(foreach($index in 0,1){
            [pscustomobject]@{
                ShardIndex=$index;ShardCount=2;TotalCatalogue=$catalogue.Count;SourceSHA256=$identity;Revision=$revision
                BaselinePassed=$true;Seed=61207;Iterations=120;Partial=$true
                Results=@(Get-QuietMutationShard -Catalogue $catalogue -Index $index -Count 2|ForEach-Object {[pscustomobject]@{Name=$_.Name;Outcome='Killed'}})
            }
        })
        $number=0
        foreach($report in @(& $Change $reports)){
            $null=New-QuietTestFile ([IO.Path]::Combine($root,"shard$number",'run-profiles-mutation.json')) (ConvertTo-Json -InputObject $report -Depth 5)
            $number++
        }
        $root
    }
    $assert={param([string]$ReportRoot,[string]$OutputPath,[string[]]$Extra=@())
        Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReportRoot',$ReportRoot,'-Revision',$revision,'-OutputPath',$OutputPath)+$Extra) -TimeoutSeconds 120
    }
}

Describe 'Assert-RunProfileMutationShards.ps1' {
    It 'writes a completion receipt when both shards kill the whole catalogue' {
        $output=[IO.Path]::Combine($TestDrive,'complete','receipt.json')
        $run=& $assert (& $download) $output
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        $receipt=[IO.File]::ReadAllText($output)|ConvertFrom-Json
        $receipt.Complete|Should -BeTrue
        $receipt.Shards|Should -Be 2
        $receipt.Killed|Should -Be $catalogue.Count
        $receipt.Revision|Should -BeExactly $revision
        $receipt.SourceSHA256|Should -BeExactly $identity
    }

    It 'fails without a receipt when <Case>' -ForEach @(
        @{Case='a shard is missing';Change={param($r) $r[0]};Issue='MutationShardEvidenceMissing'}
        @{Case='a mutant survived';Change={param($r) $r[0].Results[0].Outcome='Survived';$r};Issue='MutationShardOutcomeOrCoverageInvalid'}
        @{Case='a mutant was not run';Change={param($r) $r[1].Results=@($r[1].Results|Select-Object -Skip 1);$r};Issue='MutationShardCoverageIncomplete'}
        @{Case='a shard tested other sources';Change={param($r) $r[0].SourceSHA256='c'*64;$r};Issue='MutationShardIdentityMismatch'}
        @{Case='a shard tested another revision';Change={param($r) $r[0].Revision='c'*40;$r};Issue='MutationShardIdentityMismatch'}
    ) {
        $output=[IO.Path]::Combine($TestDrive,'failed-'+[guid]::NewGuid().ToString('N'),'receipt.json')
        $run=& $assert (& $download $Change) $output
        $run.ExitCode|Should -Not -Be 0 -Because $Case
        ($run.Output+$run.Error)|Should -Match ([regex]::Escape($Issue))
        [IO.File]::Exists($output)|Should -BeFalse
    }

    It 'rejects a report over 2 MiB' {
        $root=& $download
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'shard1','run-profiles-mutation.json')) (' '*2097153)
        $output=[IO.Path]::Combine($TestDrive,'large','receipt.json')
        $run=& $assert $root $output
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'MutationShardReportInvalid'
        [IO.File]::Exists($output)|Should -BeFalse
    }

    It 'refuses to overwrite an existing receipt' {
        $output=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'existing','receipt.json')) 'previous'
        $run=& $assert (& $download) $output
        $run.ExitCode|Should -Not -Be 0
        ($run.Output+$run.Error)|Should -Match 'MutationCompletionReceiptExists'
        [IO.File]::ReadAllText($output)|Should -BeExactly 'previous'
    }

    It 'reads nothing and writes nothing under -WhatIf' {
        $output=[IO.Path]::Combine($TestDrive,'whatif','receipt.json')
        $run=& $assert ([IO.Path]::Combine($TestDrive,'absent')) $output @('-WhatIf')
        $run.ExitCode|Should -Be 0 -Because ($run.Output+$run.Error)
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($output))|Should -BeFalse
    }
}
