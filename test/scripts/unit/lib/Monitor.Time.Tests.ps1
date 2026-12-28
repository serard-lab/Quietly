#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'Monitor.Time'
    $script:start=[DateTimeOffset]::new(2026,12,12,10,0,0,[TimeSpan]::Zero)
}

Describe 'ConvertTo-QuietMonitorTimestamp' {
    It 'keeps a DateTimeOffset and converts a DateTime' {
        ConvertTo-QuietMonitorTimestamp $script:start|Should -Be $script:start
        $utc=[DateTime]::SpecifyKind([DateTime]'2026-12-12T10:00:00',[DateTimeKind]::Utc)
        (ConvertTo-QuietMonitorTimestamp $utc)|Should -Be $script:start
    }

    It 'parses a persisted ISO timestamp independently of the current culture' {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            (ConvertTo-QuietMonitorTimestamp '2026-12-12T10:00:00.0000000+00:00')|Should -Be $script:start
            (ConvertTo-QuietMonitorTimestamp '2026-12-12T11:00:00+01:00')|Should -Be $script:start
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
    }

    It 'keeps the offset that a persisted timestamp was written with' {
        # No host runs at this offset, so a conversion through the local time cannot give it back.
        $written=ConvertTo-QuietMonitorTimestamp '2026-12-12T11:23:00+01:23'
        $written.Offset|Should -Be ([TimeSpan]::new(1,23,0))
        $written|Should -Be $script:start
    }

    It 'keeps the fractions of a second of a typed value' {
        $precise=$script:start.AddTicks(1234567)
        (ConvertTo-QuietMonitorTimestamp $precise).Ticks|Should -Be $precise.Ticks
        (ConvertTo-QuietMonitorTimestamp $precise.UtcDateTime).UtcTicks|Should -Be $precise.UtcTicks
    }

    It 'rejects a value that is not a timestamp' {
        {ConvertTo-QuietMonitorTimestamp 'yesterday'}|Should -Throw
    }
}

Describe 'Get-QuietMonitorDuration' {
    It 'formats <Seconds> seconds as <Expected>' -ForEach @(
        @{Seconds=0;Expected='0s'},@{Seconds=59.9;Expected='59s'},@{Seconds=60;Expected='1m0s'},@{Seconds=3599;Expected='59m59s'}
        @{Seconds=3600;Expected='1h0m'},@{Seconds=7322;Expected='2h2m'},@{Seconds=-5;Expected='0s'}
        @{Seconds=3660;Expected='1h1m'},@{Seconds=7199;Expected='1h59m'}
    ) {
        Get-QuietMonitorDuration -StartedUtc $script:start -Now $script:start.AddSeconds($Seconds)|Should -BeExactly $Expected
    }

    It 'stops the clock at the saved terminal timestamp' {
        Get-QuietMonitorDuration -StartedUtc '2026-12-12T10:00:00Z' -FinishedUtc '2026-12-12T10:01:30Z' -Now $script:start.AddHours(5)|Should -BeExactly '1m30s'
    }

    It 'measures a November run identically under <Culture> for every persisted timestamp form' -ForEach @(@{Culture='fr-FR'},@{Culture='en-US'}) {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo($Culture)
            $start=[DateTimeOffset]::Parse('2026-11-04T20:00:00Z',[Globalization.CultureInfo]::InvariantCulture)
            $end=$start.AddSeconds(125)
            foreach($value in @($start,$start.UtcDateTime,'2026-11-04T20:00:00Z')){
                Get-QuietMonitorDuration -StartedUtc $value -Now $end|Should -BeExactly '2m5s' -Because "$value"
                Get-QuietMonitorDuration -StartedUtc $value -FinishedUtc $end -Now $end.AddDays(207)|Should -BeExactly '2m5s' -Because "$value"
            }
            $decoded='{"StartedUtc":"2026-11-04T20:00:00Z","FinishedUtc":"2026-11-04T20:02:05Z"}'|ConvertFrom-Json
            Get-QuietMonitorDuration -StartedUtc $decoded.StartedUtc -FinishedUtc $decoded.FinishedUtc|Should -BeExactly '2m5s'
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
    }

    It 'uses the current time while the run is active' {
        Get-QuietMonitorDuration -StartedUtc $script:start -FinishedUtc '' -Now $script:start.AddSeconds(12)|Should -BeExactly '12s'
        Get-QuietMonitorDuration -StartedUtc $script:start -FinishedUtc $null -Now $script:start.AddSeconds(13)|Should -BeExactly '13s'
    }
}
