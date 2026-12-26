#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'RunStatistics'
    $script:sample={param($r) [double[]]@(1..$r.Next(1,40)|ForEach-Object {$r.Next(-1000,1000)/10})}
}

Describe 'Get-RunQuantile' {
    It 'interpolates linearly: <Probability> of <Values> is <Expected>' -ForEach @(
        @{Values=@(4,1,3,2);Probability=0.5;Expected=2.5}
        @{Values=@(4,1,3,2);Probability=0;Expected=1}
        @{Values=@(4,1,3,2);Probability=1;Expected=4}
        @{Values=@(10,20);Probability=0.25;Expected=12.5}
        @{Values=@(7);Probability=0.9;Expected=7}
    ) {
        Get-RunQuantile -Values $Values -Probability $Probability|Should -Be $Expected
    }

    It 'rejects an empty sample and a probability outside 0..1' {
        {Get-RunQuantile -Values @() -Probability 0.5}|Should -Throw -ExpectedMessage 'RunStatisticsEmptySample'
        foreach($probability in 1.5,1.4,1.0000001,-0.1,-0.4){
            {Get-RunQuantile -Values @(1,2) -Probability $probability}|Should -Throw -ExpectedMessage "*'Probability'*"
        }
    }

    It 'leaves the caller sample unsorted' {
        $values=[double[]]@(3,1,2)
        $null=Get-RunQuantile -Values $values -Probability 0.5
        $values|Should -Be @(3,1,2)
    }

    It 'is monotonic in the probability and bounded by the sample' {
        $null=Invoke-QuietProperty -Name 'quantile monotonic' -Seed (Get-QuietTestSeed) -Count 150 -Generator {
            param($r) [pscustomobject]@{Values=& $script:sample $r;Low=$r.NextDouble();High=$r.NextDouble()}
        } -Property {
            param($case)
            $low=[Math]::Min($case.Low,$case.High);$high=[Math]::Max($case.Low,$case.High)
            $a=Get-RunQuantile $case.Values $low;$b=Get-RunQuantile $case.Values $high
            $minimum=($case.Values|Measure-Object -Minimum).Minimum;$maximum=($case.Values|Measure-Object -Maximum).Maximum
            $a -le $b -and $a -ge $minimum -and $b -le $maximum
        }
    }
}

Describe 'Get-RunSummary' {
    It 'summarizes count, extremes and quartiles' {
        $summary=Get-RunSummary -Values @(5,1,3)
        $summary.N|Should -Be 3
        $summary.Min|Should -Be 1
        $summary.Q1|Should -Be 2
        $summary.Median|Should -Be 3
        $summary.Q3|Should -Be 4
        $summary.Max|Should -Be 5
    }

    It 'rejects an empty sample' {
        {Get-RunSummary -Values @()}|Should -Throw -ExpectedMessage 'RunStatisticsEmptySample'
    }

    It 'orders its statistics for generated samples' {
        $null=Invoke-QuietProperty -Name 'summary ordered' -Seed (Get-QuietTestSeed) -Count 150 -Generator $script:sample -Property {
            param($values)
            $s=Get-RunSummary -Values $values
            $s.N -eq $values.Count -and $s.Min -le $s.Q1 -and $s.Q1 -le $s.Median -and $s.Median -le $s.Q3 -and $s.Q3 -le $s.Max
        }
    }
}

Describe 'Get-PairedBootstrapInterval' {
    It 'is reproducible for one seed and reports its parameters' {
        $differences=[double[]]@(1,-2,3,5,8,-1,2,4)
        $first=Get-PairedBootstrapInterval -Differences $differences -Resamples 500 -Seed 7 -Confidence 0.9
        $second=Get-PairedBootstrapInterval -Differences $differences -Resamples 500 -Seed 7 -Confidence 0.9
        $first.Low|Should -Be $second.Low
        $first.High|Should -Be $second.High
        $first.Pairs|Should -Be 8
        $first.Median|Should -Be 2.5
        $first.Confidence|Should -Be 0.9
        $first.Resamples|Should -Be 500
    }

    It 'resamples with its seed' {
        $differences=[double[]]@(1,-2,3,5,8,-1,2,4,13,-6,7,0)
        # Seeded System.Random sequences are stable: these two seeds give different 80 % intervals for this sample.
        $first=Get-PairedBootstrapInterval -Differences $differences -Resamples 200 -Seed 1 -Confidence 0.8
        $second=Get-PairedBootstrapInterval -Differences $differences -Resamples 200 -Seed 2 -Confidence 0.8
        @($first.Low,$first.High)|Should -Not -Be @($second.Low,$second.High)
    }

    It 'draws exactly one resample of the sample size per requested resample' {
        # Seeded System.Random sequences are stable. With seed 8, the first of 100 resamples of these nine values has the
        # largest median, 8, and every other one has 5 at most: one more or one fewer draw anywhere loses that resample.
        $differences=[double[]]@(1,-2,3,5,8,-1,2,4,13)
        $wide=Get-PairedBootstrapInterval -Differences $differences -Resamples 100 -Seed 8 -Confidence 0.9999
        $wide.Low|Should -Be -1
        # The upper bound interpolates between the two largest medians, 5 and 8, at 99.995 % of the 99 intervals.
        [Math]::Abs($wide.High-7.98515)|Should -BeLessThan 1e-9
        $narrow=Get-PairedBootstrapInterval -Differences $differences -Resamples 100 -Seed 8 -Confidence 0.5
        $narrow.Low|Should -Be 2 -Because 'half of the excluded probability lies below the interval'
        $narrow.High|Should -Be 4
    }

    It 'fills every resample, so no median is left at zero' {
        $interval=Get-PairedBootstrapInterval -Differences @(1000,1001,1002) -Resamples 100 -Seed 4 -Confidence 0.9999
        $interval.Low|Should -BeGreaterOrEqual 1000
        $interval.High|Should -BeLessOrEqual 1002
    }

    It 'draws with replacement, so two values spread over both of them' {
        # Resample medians of (0, 10): 0 a quarter of the time, 5 half, 10 a quarter. Without resampling, only 5.
        $interval=Get-PairedBootstrapInterval -Differences @(0,10) -Resamples 2000 -Seed 3 -Confidence 0.9
        $interval.Low|Should -Be 0
        $interval.High|Should -Be 10
    }

    It 'collapses to the constant difference' {
        $interval=Get-PairedBootstrapInterval -Differences @(4,4,4) -Resamples 100
        $interval.Low|Should -Be 4
        $interval.High|Should -Be 4
    }

    It 'uses the mean of the two middle values for an even resample' {
        $interval=Get-PairedBootstrapInterval -Differences @(2,2) -Resamples 100
        $interval.Median|Should -Be 2
        $interval.Low|Should -Be 2
    }

    It 'rejects an empty sample and out-of-range settings' {
        {Get-PairedBootstrapInterval -Differences @()}|Should -Throw -ExpectedMessage 'RunStatisticsEmptySample'
        {Get-PairedBootstrapInterval -Differences @(1) -Resamples 99}|Should -Throw
        {Get-PairedBootstrapInterval -Differences @(1) -Confidence 1}|Should -Throw
    }

    It 'centres the resampled medians of <Count> values on the sample median' -ForEach @(
        @{Count='two';Values=@(0,10);Expected=5}
        @{Count='three';Values=@(0,10,20);Expected=10}
    ) {
        # A two-value resample has median 5 half of the time (0 and 10 a quarter each); a three-value resample has
        # median 10 more often than any other value. A narrow interval therefore sits on that value.
        $interval=Get-PairedBootstrapInterval -Differences $Values -Resamples 2000 -Seed 3 -Confidence 0.01
        $interval.Low|Should -Be $Expected
        $interval.High|Should -Be $Expected
    }

    It 'returns an ordered interval inside the sample range' {
        $null=Invoke-QuietProperty -Name 'bootstrap interval bounded' -Seed (Get-QuietTestSeed) -Count 40 -Generator {
            param($r) [pscustomobject]@{Values=& $script:sample $r;Seed=$r.Next()}
        } -Property {
            param($case)
            $interval=Get-PairedBootstrapInterval -Differences $case.Values -Resamples 100 -Seed $case.Seed
            $minimum=($case.Values|Measure-Object -Minimum).Minimum;$maximum=($case.Values|Measure-Object -Maximum).Maximum
            $interval.Low -le $interval.High -and $interval.Low -ge $minimum -and $interval.High -le $maximum
        }
    }
}

Describe 'Get-RunVerdict' {
    It 'classifies <Pairs> pairs in [<Low>, <High>] as <Expected>' -ForEach @(
        @{Pairs=19;Low=5;High=9;Expected='too-few-pairs'}
        @{Pairs=20;Low=0.1;High=9;Expected='slower'}
        @{Pairs=20;Low=-9;High=-0.1;Expected='faster'}
        @{Pairs=20;Low=0;High=1;Expected='inconclusive'}
        @{Pairs=20;Low=-1;High=0;Expected='inconclusive'}
    ) {
        Get-RunVerdict -Interval ([pscustomobject]@{Pairs=$Pairs;Low=$Low;High=$High})|Should -BeExactly $Expected
    }

    It 'honours a custom minimum' {
        Get-RunVerdict -Interval ([pscustomobject]@{Pairs=3;Low=1;High=2}) -MinPairs 3|Should -BeExactly 'slower'
    }
}
