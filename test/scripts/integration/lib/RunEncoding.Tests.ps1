#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
BeforeDiscovery {
    # A UTF-8 OEM code page leaves nothing to tell apart; such a host skips the case and reports it.
    $script:oemIsUtf8 = [Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage -eq 65001
}
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:manifest = [IO.Path]::Combine((Get-QuietTestWorkspaceRoot), 'src/Core/src/Quietly/Quietly.psd1')
    # The run-profile tables print box-drawing characters, and quiet decodes a child's output as strict UTF-8: the
    # console encoding that Set-RunConsoleEncoding selects decides whether a consumer can read them at all.
    $script:driver = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-QuietDecode.ps1')) @'
param([string]$Manifest, [int]$CodePage)
$ErrorActionPreference = 'Stop'
Import-Module $Manifest -ErrorAction Stop
$emit = "[Console]::OutputEncoding = [Text.Encoding]::GetEncoding($CodePage); [Console]::Out.WriteLine([string][char]0x2500 * 3)"
$result = quiet -AsObject -RecordDelimiter "`n" -TimeoutSeconds 60 -Data @{ Lines = 0 } -OnOutput { param($event, $runtime) $runtime.Data.Lines++ } -OnComplete { param($runtime) } pwsh -NoProfile -Command $emit
ConvertTo-Json -Compress -InputObject @{ Outcome = [string]$result.Outcome; Code = $(if ($result.Error) { [string]$result.Error[0]['Code'] } else { '' }) }
'@
}

Describe 'Child output decoding through quiet' {
    It 'reads a UTF-8 child and fails an OEM child with DecodeOrFramingFailed' -Skip:$oemIsUtf8 {
        $oem = [Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
        foreach ($case in @(@{ Page = 65001; Outcome = 'Success'; Code = '' }, @{ Page = $oem; Outcome = 'Failed'; Code = 'DecodeOrFramingFailed' })) {
            $run = Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @($manifest, [string]$case.Page) -TimeoutSeconds 180
            $run.ExitCode | Should -Be 0 -Because $run.Error
            $result = ConvertFrom-Json @($run.Output.Trim() -split '\r?\n')[-1]
            $result.Outcome | Should -BeExactly $case.Outcome -Because "code page $($case.Page)"
            $result.Code | Should -BeExactly $case.Code -Because "code page $($case.Page)"
        }
    }
}
