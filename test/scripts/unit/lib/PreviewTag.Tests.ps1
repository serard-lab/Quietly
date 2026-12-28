#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'PreviewTag'
}

Describe 'New-QuietPreviewTagName' {
    It 'stamps the version with the UTC instant to seven fractional digits' {
        $instant=[DateTimeOffset]::new(2026,12,12,11,22,33,[TimeSpan]::FromHours(2)).AddTicks(1234567)
        New-QuietPreviewTagName -Version '1.4.0' -Timestamp $instant|Should -BeExactly 'v1.4.0-preview20261212T0922331234567Z'
    }

    It 'orders tags chronologically as strings' {
        $first=New-QuietPreviewTagName -Version '1.4.0' -Timestamp ([DateTimeOffset]'2026-12-12T09:59:59.9999999Z')
        $second=New-QuietPreviewTagName -Version '1.4.0' -Timestamp ([DateTimeOffset]'2026-12-12T10:00:00Z')
        [string]::CompareOrdinal($first,$second)|Should -BeLessThan 0
    }

    It 'does not depend on the current culture' {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('ar-SA')
            New-QuietPreviewTagName -Version '0.0.1' -Timestamp ([DateTimeOffset]'2026-01-02T03:04:05Z')|Should -BeExactly 'v0.0.1-preview20260102T0304050000000Z'
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
    }

    It 'rejects the version <Version>' -ForEach @(@{Version='1.4'},@{Version='01.4.0'},@{Version='1.4.0-rc'},@{Version='v1.4.0'},@{Version='1.4.0.1'},@{Version="1.4.0`n"}) {
        {New-QuietPreviewTagName -Version $Version -Timestamp ([DateTimeOffset]::UtcNow)}|Should -Throw -ExpectedMessage 'PreviewTagInvalidVersion'
    }
}
