#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'MutationShards'
    $script:catalogue={param([int]$Count) @(1..$Count|ForEach-Object {[pscustomobject]@{Name="m$_"}})}
    $script:sha='a'*64
    $script:revision='b'*40
    $script:report={
        param([object[]]$Catalogue,[int]$Index,[int]$Count)
        $selected=@(Get-QuietMutationShard -Catalogue $Catalogue -Index $Index -Count $Count)
        [pscustomobject]@{
            ShardIndex=$Index;ShardCount=$Count;TotalCatalogue=$Catalogue.Count;SourceSHA256=$script:sha;Revision=$script:revision
            BaselinePassed=$true;Seed=61207;Iterations=120;Partial=($Count -gt 1)
            Results=@($selected|ForEach-Object {[pscustomobject]@{Name=$_.Name;Outcome='Killed'}})
        }
    }
}

Describe 'Get-QuietMutationShard' {
    It 'deals the catalogue round-robin' {
        $catalogue=& $script:catalogue 5
        (Get-QuietMutationShard -Catalogue $catalogue -Index 0 -Count 2).Name|Should -Be @('m1','m3','m5')
        (Get-QuietMutationShard -Catalogue $catalogue -Index 1 -Count 2).Name|Should -Be @('m2','m4')
        (Get-QuietMutationShard -Catalogue $catalogue).Name|Should -Be @('m1','m2','m3','m4','m5')
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='an empty catalogue';Size=0;Index=0;Count=1;Error='MutationShardRangeInvalid'}
        @{Label='zero shards';Size=3;Index=0;Count=0;Error='MutationShardRangeInvalid'}
        @{Label='more shards than mutants';Size=3;Index=0;Count=4;Error='MutationShardRangeInvalid'}
        @{Label='a negative index';Size=3;Index=-1;Count=2;Error='MutationShardRangeInvalid'}
        @{Label='an index past the count';Size=3;Index=2;Count=2;Error='MutationShardRangeInvalid'}
    ) {
        if($Size){$catalogue=@(& $script:catalogue $Size)}else{$catalogue=[object[]]@()}
        {Get-QuietMutationShard -Catalogue $catalogue -Index $Index -Count $Count}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects duplicate or empty mutant names' {
        {Get-QuietMutationShard -Catalogue @([pscustomobject]@{Name='a'},[pscustomobject]@{Name='a'})}|Should -Throw -ExpectedMessage 'MutationCatalogueNamesInvalid'
        {Get-QuietMutationShard -Catalogue @([pscustomobject]@{Name='a'},[pscustomobject]@{Name=''})}|Should -Throw -ExpectedMessage 'MutationCatalogueNamesInvalid'
    }

    It 'partitions every generated catalogue exactly once' {
        $null=Invoke-QuietProperty -Name 'shards partition the catalogue' -Seed (Get-QuietTestSeed) -Count 100 -Generator {
            param($r) $size=$r.Next(1,40);[pscustomobject]@{Size=$size;Count=$r.Next(1,$size+1)}
        } -Property {
            param($case)
            $catalogue=@(& $script:catalogue $case.Size)
            $all=[Collections.Generic.List[string]]::new()
            foreach($index in 0..($case.Count-1)){
                $shard=@(Get-QuietMutationShard -Catalogue $catalogue -Index $index -Count $case.Count)
                if(!$shard.Count){throw 'empty shard'}
                # Each shard keeps catalogue order and holds the mutants whose ordinal is congruent to its index.
                for($k=0;$k -lt $shard.Count;$k++){if($shard[$k].Name -cne ('m'+($index+$k*$case.Count+1))){throw "shard $index position $k"}}
                foreach($item in $shard){$all.Add($item.Name)}
            }
            $all.Count -eq $case.Size -and @($all|Sort-Object -Unique).Count -eq $case.Size
        }
    }
}

Describe 'Assert-QuietMutationShard' {
    BeforeEach {
        $catalogue=& $script:catalogue 5
    }

    It 'accepts a complete, killed shard and reports its partial status' {
        $result=Assert-QuietMutationShard -Report (& $script:report $catalogue 1 2) -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Index 1 -Count 2
        $result.Partial|Should -BeTrue
        $result.Selected|Should -Be 2
        $result.Killed|Should -Be 2
        (Assert-QuietMutationShard -Report (& $script:report $catalogue 0 1) -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Index 0 -Count 1).Partial|Should -BeFalse
    }

    It 'requires evidence identities before reading the report' {
        {Assert-QuietMutationShard -Report $null -Catalogue $catalogue -SourceSHA256 ('A'*64) -Revision $script:revision -Index 0 -Count 1}|Should -Throw -ExpectedMessage 'MutationShardEvidenceMissing'
        {Assert-QuietMutationShard -Report $null -Catalogue $catalogue -SourceSHA256 $script:sha -Revision 'develop' -Index 0 -Count 1}|Should -Throw -ExpectedMessage 'MutationShardEvidenceMissing'
    }

    It 'rejects a report whose <Field> is <Value>' -ForEach @(
        @{Field='ShardIndex';Value='0';Error='MutationShardIndexInvalid'}
        @{Field='ShardCount';Value=$null;Error='MutationShardIndexInvalid'}
        @{Field='ShardIndex';Value=1;Error='MutationShardIdentityMismatch'}
        @{Field='ShardCount';Value=3;Error='MutationShardIdentityMismatch'}
        @{Field='TotalCatalogue';Value=4;Error='MutationShardIdentityMismatch'}
        @{Field='SourceSHA256';Value=('c'*64);Error='MutationShardIdentityMismatch'}
        @{Field='Revision';Value=('c'*40);Error='MutationShardIdentityMismatch'}
        @{Field='BaselinePassed';Value=$false;Error='MutationShardIdentityMismatch'}
        @{Field='BaselinePassed';Value='true';Error='MutationShardIdentityMismatch'}
        @{Field='Seed';Value=1;Error='MutationShardIdentityMismatch'}
        @{Field='Iterations';Value=119;Error='MutationShardIdentityMismatch'}
        @{Field='Partial';Value=$false;Error='MutationShardIdentityMismatch'}
        @{Field='Partial';Value='True';Error='MutationShardIdentityMismatch'}
    ) {
        $report=& $script:report $catalogue 0 2
        $report.$Field=$Value
        {Assert-QuietMutationShard -Report $report -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Index 0 -Count 2}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts long shard numbers from parsed JSON' {
        $report=& $script:report $catalogue 0 2
        $report.ShardIndex=[long]0;$report.ShardCount=[long]2
        {Assert-QuietMutationShard -Report $report -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Index 0 -Count 2}|Should -Not -Throw
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a missing result';Change={param($r) $r.Results=@($r.Results|Select-Object -Skip 1);$r};Error='MutationShardCoverageIncomplete'}
        @{Label='a surviving mutant';Change={param($r) $r.Results[0].Outcome='Survived';$r};Error='MutationShardOutcomeOrCoverageInvalid'}
        @{Label='an outcome in another case';Change={param($r) $r.Results[0].Outcome='killed';$r};Error='MutationShardOutcomeOrCoverageInvalid'}
        @{Label='a mutant of another shard';Change={param($r) $r.Results[0].Name='m2';$r};Error='MutationShardOutcomeOrCoverageInvalid'}
        @{Label='a repeated mutant';Change={param($r) $r.Results[1].Name=$r.Results[0].Name;$r};Error='MutationShardOutcomeOrCoverageInvalid'}
    ) {
        $report=& $Change (& $script:report $catalogue 0 2)
        {Assert-QuietMutationShard -Report $report -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Index 0 -Count 2}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Assert-QuietMutationShards' {
    BeforeEach {
        $catalogue=& $script:catalogue 5
        $reports=@((& $script:report $catalogue 1 2),(& $script:report $catalogue 0 2))
    }

    It 'requires every shard of the same revision, in any order' {
        $result=Assert-QuietMutationShards -Reports $reports -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision
        $result.Complete|Should -BeTrue
        $result.Shards|Should -Be 2
        $result.Killed|Should -Be 5
        $result.Revision|Should -BeExactly $script:revision
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a missing shard';Change={param($r) ,@($r[0])};Error='MutationShardEvidenceMissing'}
        @{Label='a repeated shard';Change={param($r) ,@($r[0],$r[0])};Error='MutationShardIdentityMismatch'}
        @{Label='a textual shard index';Change={param($r) $r[0].ShardIndex='1';,$r};Error='MutationShardIndexInvalid'}
        @{Label='a shard with a survivor';Change={param($r) $r[1].Results[0].Outcome='Survived';,$r};Error='MutationShardOutcomeOrCoverageInvalid'}
    ) {
        $selected=& $Change $reports
        {Assert-QuietMutationShards -Reports $selected -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects an invalid count or identity' {
        {Assert-QuietMutationShards -Reports $reports -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Count 0}|Should -Throw -ExpectedMessage 'MutationShardEvidenceMissing'
        {Assert-QuietMutationShards -Reports $reports -Catalogue $catalogue -SourceSHA256 'x' -Revision $script:revision}|Should -Throw -ExpectedMessage 'MutationShardEvidenceMissing'
        {Assert-QuietMutationShards -Reports $reports -Catalogue $catalogue -SourceSHA256 $script:sha -Revision 'HEAD'}|Should -Throw -ExpectedMessage 'MutationShardEvidenceMissing'
    }

    It 'rejects <Label> even when each shard passes on its own' -ForEach @(
        @{Label='a mutant reported by two shards';Change={param($r) $r[1].Results[0].Name=$r[0].Results[0].Name;,$r};Error='MutationShardOutcomeOrCoverageInvalid'}
        @{Label='shards that miss part of the catalogue';Change={param($r) $r[1].Results=@($r[1].Results|Select-Object -Skip 1);,$r};Error='MutationCatalogueCoverageIncomplete'}
    ) {
        # The set-wide checks are a second line behind the per-shard assertion, which this double accepts.
        Mock Assert-QuietMutationShard -ModuleName MutationShards {}
        $selected=& $Change $reports
        {Assert-QuietMutationShards -Reports $selected -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts a single unsharded report' {
        (Assert-QuietMutationShards -Reports @(& $script:report $catalogue 0 1) -Catalogue $catalogue -SourceSHA256 $script:sha -Revision $script:revision -Count 1).Selected|Should -Be 5
    }
}

Describe 'Get-QuietRunProfileMutationIdentity' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $inputs=@('scripts/New-RunProfile.ps1','scripts/Invoke-RunProfile.ps1','scripts/Measure-ColdStart.ps1','scripts/Initialize-Profilers.ps1','scripts/lib/Ci.Process.psm1','scripts/lib/RunLog.psm1','scripts/lib/nested/Deep.psm1')
        $inputs+=@('unit/lib/Measure-ColdStart','unit/lib/RunColdStart','unit/lib/RunEncoding','unit/lib/RunFormat','unit/lib/RunLog','unit/lib/RunProfileStore','unit/lib/RunProfiler','unit/lib/RunStatistics','unit/lib/RunToolCache','integration/entrypoints/Measure-ColdStart','integration/entrypoints/RunProfileEntryPoints','integration/lib/RunColdStart','integration/lib/RunEncoding')|ForEach-Object {'test/scripts/'+$_+'.Tests.ps1'}
        $inputs+='test/scripts/RunProfiles.Mutation.Catalogue.psd1'
        foreach($path in $inputs){$null=New-QuietTestFile ([IO.Path]::Combine($root,$path)) $path}
    }

    It 'hashes the sorted path and content list' {
        $lines=@($inputs|Sort-Object -Unique|ForEach-Object {$_+' '+[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($_)))})
        $expected=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($lines -join "`n")))).ToLowerInvariant()
        Get-QuietRunProfileMutationIdentity -WorkspaceRoot $root|Should -BeExactly $expected
    }

    It 'changes when a byte of any input changes' {
        $previous=Get-QuietRunProfileMutationIdentity -WorkspaceRoot $root
        foreach($path in $inputs){
            [IO.File]::AppendAllText([IO.Path]::Combine($root,$path),' ')
            $current=Get-QuietRunProfileMutationIdentity -WorkspaceRoot $root
            $current|Should -Not -Be $previous -Because $path
            $previous=$current
        }
    }

    It 'fails when a required input is missing' {
        Remove-Item -LiteralPath ([IO.Path]::Combine($root,'scripts/Measure-ColdStart.ps1'))
        {Get-QuietRunProfileMutationIdentity -WorkspaceRoot $root}|Should -Throw
    }
}
