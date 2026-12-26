#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name CampaignReports
}

Describe 'Write-QuietCampaignReport' {
    It 'renders mutation verdicts while retaining the detailed Markdown and original JSON' {
        $directory=[IO.Path]::Combine($TestDrive,'scripts')
        $json='{"SchemaVersion":1,"State":"Failed","Seed":27,"Modules":["Example"],"Passed":false,"Reasons":["Example 75 %, 1 survived"],"Score":75,"Total":4,"Killed":3,"Survived":1,"TimedOut":1,"Uncovered":2,"Reused":0,"Files":[{"Name":"Example","File":"scripts/lib/Example.psm1","Score":75,"Total":4,"Killed":3,"Survived":1,"TimedOut":1}],"Survivors":[{"File":"scripts/lib/Example.psm1","Line":7,"Function":"Get-Example","Operator":"StringLiteral","Description":"\u0027a\u0027 -> \u0027\u0027"}]}'
        $evidence=New-QuietTestFile ([IO.Path]::Combine($directory,'result.json')) $json
        $summary=[IO.Path]::Combine($directory,'github-summary.md')
        $arguments=@{Directory=$directory;Kind='scriptmutation';Title='Script mutation Example';Outcome='failure';SummaryPath=$summary}
        Write-QuietCampaignReport @arguments
        $markdown=[IO.Path]::Combine($directory,'report.md')
        $text=[IO.File]::ReadAllText($markdown,[Text.Encoding]::UTF8)
        $text|Should -Match '## Example'
        $text|Should -Not -Match '```mermaid|xychart'
        $text|Should -Match '\| Item \| Mutants \|'
        $text|Should -Match '\| Killed by a test \| 2 \|'
        $text|Should -Match '\| Timed out \| 1 \|'
        $text|Should -Match '\| Survived \| 1 \|'
        $text|Should -Match '(?m)^# Script mutation \(PSMutant\)$'
        $text|Should -Match '(?m)^Failed: state Failed, 4 mutants, 3 killed, 1 timed out, 1 survived, 2 not covered by the tests, 0 declared equivalent, 0 verdicts reused from the previous report\.$'
        $text|Should -Match '(?m)^- Example 75 %, 1 survived$'
        $text|Should -Match '\| Example \| 75 % \| 4 \| 3 \| 1 \| 1 \|'
        $text|Should -Match "(?m)^- scripts/lib/Example\.psm1:7 Get-Example StringLiteral: ``'a' -> ''``$"
        [IO.File]::ReadAllText($evidence,[Text.Encoding]::UTF8)|Should -BeExactly $json
        $summaryText=[IO.File]::ReadAllText($summary,[Text.Encoding]::UTF8)
        $text.StartsWith($summaryText+"`n# Script mutation (PSMutant)`n",[StringComparison]::Ordinal)|Should -BeTrue
        $summaryText|Should -Match 'Campaign outcome \*\*failure\*\*'
        $summaryText|Should -Not -Match '```mermaid|xychart'
        $html=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.html'),[Text.Encoding]::UTF8)
        $html|Should -Match '<th scope="row">Killed by a test</th><td>2</td>'
        $html|Should -Not -Match '<meter|<svg'
        Write-QuietCampaignReport @arguments
        [IO.File]::ReadAllText($markdown,[Text.Encoding]::UTF8)|Should -BeExactly $text
    }

    It 'keeps zero, rounds to three decimals and limits labels in UTF-8 reports' {
        $directory=[IO.Path]::Combine($TestDrive,'limits')
        Mock Get-QuietCampaignCharts -ModuleName CampaignReports {
            [pscustomobject]@{Heading='H'*101;Unit='ms';Rows=@(
                @{Label='L'*101;Value=0}
                @{Label='rounded';Value=1.23456}
                @{Label='missing';Value=$null}
                @{Label='invalid';Value=[double]::NaN}
                @{Label='infinite';Value=[double]::PositiveInfinity}
                @{Label='negative';Value=-1}
            )}
        }
        Write-QuietCampaignReport -Directory $directory -Kind Component -Title ('T'*121) -Outcome success
        $title=('T'*119)+'…'
        $heading=('H'*99)+'…'
        $label=('L'*99)+'…'
        $md=[IO.Path]::Combine($directory,'report.md')
        $html=[IO.Path]::Combine($directory,'report.html')
        [IO.File]::ReadAllBytes($md)[0]|Should -Be 0x23
        [IO.File]::ReadAllBytes($html)[0]|Should -Be 0x3c
        [IO.File]::ReadAllText($md)|Should -BeExactly (@(
            "# $title",'','Campaign outcome **success**.','',"## $heading",'',
            '| Item | ms |','| --- | ---: |',"| $label | 0 |",'| rounded | 1.235 |','',''
        ) -join "`n")
        $lines=[IO.File]::ReadAllText($html).Split("`n")
        $lines|Should -HaveCount 10
        $lines[0]|Should -BeExactly '<!doctype html>'
        $lines[1]|Should -BeExactly ('<html lang="en"><meta charset="utf-8"><title>'+$title+'</title>')
        $lines[2]|Should -MatchExactly '\A<style>body\{.*table\{.*</style>\z'
        $lines[3]|Should -BeExactly "<h1>$title</h1><p>Campaign outcome <strong>success</strong>.</p>"
        $lines[4]|Should -BeExactly "<h2>$heading</h2><table><thead><tr><th>Item</th><th>ms</th></tr></thead><tbody>"
        $lines[5]|Should -BeExactly ('<tr><th scope="row">'+('L'*101)+'</th><td>0</td></tr>')
        $lines[6]|Should -BeExactly '<tr><th scope="row">rounded</th><td>1.235</td></tr>'
        $lines[7]|Should -BeExactly '</tbody></table>'
        $lines[8]|Should -BeExactly '</html>'
        $lines[9]|Should -BeExactly ''
    }

    It 'leaves out a chart whose every measurement is negative' {
        $directory=[IO.Path]::Combine($TestDrive,'negative')
        $json='{"SchemaVersion":1,"State":"Failed","Passed":false,"Reasons":[],"Files":[{"Name":"Broken","File":"scripts/lib/Broken.psm1","Score":0,"Total":-1,"Killed":-2,"Survived":-1,"TimedOut":-1},{"Name":"Sound","File":"scripts/lib/Sound.psm1","Score":100,"Total":2,"Killed":2,"Survived":0,"TimedOut":0}],"Survivors":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'result.json')) $json
        Write-QuietCampaignReport -Directory $directory -Kind ScriptMutation -Title 'Negative' -Outcome failure
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)
        $text|Should -Not -Match '## Broken'
        $text|Should -Match '## Sound'
    }

    It 'renders the details of a result without a state' {
        $directory=[IO.Path]::Combine($TestDrive,'stateless')
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'result.json')) '{"SchemaVersion":1,"Passed":false,"Reasons":["no report"],"Files":[],"Survivors":[]}'
        Write-QuietCampaignReport -Directory $directory -Kind ScriptMutation -Title 'Stateless' -Outcome failure
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)
        $text|Should -Match 'No campaign measurements were produced'
        $text|Should -Match '(?m)^Failed: state Unknown, 0 mutants'
        $text|Should -Match '(?m)^- no report$'
    }

    It 'reads no PSMutant report.json for a script mutation campaign' {
        $directory=[IO.Path]::Combine($TestDrive,'raw')
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'report.json')) '{"perFile":[{"file":"scripts/lib/A.psm1","killed":1}]}'
        Write-QuietCampaignReport -Directory $directory -Kind ScriptMutation -Title 'Raw' -Outcome failure
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)
        $text|Should -Match 'No campaign measurements were produced'
        $text|Should -Not -Match 'Script mutation \(PSMutant\)'
    }

    It 'omits a chart for absent evidence, and reads no run-profile mutation report' {
        $directory=[IO.Path]::Combine($TestDrive,'core')
        $module=$script:library
        & $module {param($path) @(Get-QuietCampaignCharts -Directory $path -Kind Component).Count} $directory|Should -Be 0
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'run-profiles-mutation.json')) '{"Partial":false,"Results":[{"Outcome":"Killed"}]}'
        & $module {param($path) @(Get-QuietCampaignCharts -Directory $path -Kind Component).Count} $directory|Should -Be 0
    }

    It 'rejects the retired RunProfilesMutation kind' {
        {Write-QuietCampaignReport -Directory ([IO.Path]::Combine($TestDrive,'retired')) -Kind RunProfilesMutation -Title 'Run profiles' -Outcome failure}|Should -Throw
    }

    It 'renders companion mutation counts and profile metrics in the same report' {
        $directory=[IO.Path]::Combine($TestDrive,'component')
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'mutation-evidence','git-Query.json')) '{"Selected":3,"Completed":2,"Results":[{"State":"Killed"},{"State":"Survived"}]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'mutation-evidence','vagrant-parser.json')) '{"Selected":1,"Completed":1,"Cases":[{"Outcome":"InfrastructureFailure"}]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'mutation-evidence','ignore.log')) 'not JSON'
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'profiling','Git.profile.json')) '{"TopFunctionsBySelfDuration":[{"Function":"<script>example</script>","SelfMs":2.5}],"TopLinesBySelfDuration":[{"Function":"Test-Runner","File":"sample.ps1","Line":10,"SelfMs":0.25}]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'profiling','ignore.json')) 'not profile JSON'
        Write-QuietCampaignReport -Directory $directory -Kind Component -Title 'Git profiled-mutation' -Outcome failure -ErrorAction Stop
        $md=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)
        $md|Should -Match '\| Item \| Mutants \|'
        $md|Should -Match '\| Survived \| 1 \|'
        $md|Should -Match '\| Pending \| 1 \|'
        $md|Should -Not -Match '\| Pending \| 0 \|'
        $md|Should -Match '\| InfrastructureFailure \| 1 \|'
        $md|Should -Match '## Top lines'
        $md|Should -Match 'Self time \(ms\)'
        $md|Should -Match 'sample\.ps1:10'
        $md|Should -Match '\| sample\.ps1:10 \| 0\.25 \|'
        $html=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.html'),[Text.Encoding]::UTF8)
        $html|Should -Match '&lt;script&gt;'
        $html|Should -Not -Match '<script>'
    }

    It 'reports measured companion performance from the unprofiled test run' {
        $directory=[IO.Path]::Combine($TestDrive,'performance')
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'component-performance.json')) '{"Suite":"Git","Workers":4,"TestRunElapsedMs":123.456}'
        Write-QuietCampaignReport -Directory $directory -Kind Component -Title 'Git performance' -Outcome success
        $md=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)
        $md|Should -Match '## Performance'
        $md|Should -Match '\| Item \| Milliseconds \|'
        $md|Should -Match '\| Test run elapsed time \| 123\.456 \|'
    }

    It 'previews without creating files and marks missing evidence on failure' {
        $directory=[IO.Path]::Combine($TestDrive,'missing')
        $transcript=[IO.Path]::Combine($TestDrive,'report-preview.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{Write-QuietCampaignReport -Directory $directory -Kind Component -Title 'Missing evidence' -Outcome cancelled -WhatIf}
        finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)|Should -MatchExactly 'Write campaign reports'
        [IO.Directory]::Exists($directory)|Should -BeFalse
        Write-QuietCampaignReport -Directory $directory -Kind Component -Title 'Missing evidence' -Outcome cancelled
        [IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.md'),[Text.Encoding]::UTF8)|Should -Match 'No campaign measurements were produced'
        [IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.html'),[Text.Encoding]::UTF8)|Should -Match '<strong>cancelled</strong>'
        [IO.File]::ReadAllText([IO.Path]::Combine($directory,'report.html'))|Should -MatchExactly '<p>No campaign measurements were produced\.</p>'
    }

    It 'rejects malformed UTF-8 in evidence before writing either report' {
        $directory=[IO.Path]::Combine($TestDrive,'malformed')
        $evidence=New-QuietTestFile ([IO.Path]::Combine($directory,'result.json')) '{"Files":[],"Note":"~"}'
        $bytes=[IO.File]::ReadAllBytes($evidence)
        $bytes[[Array]::IndexOf($bytes,[byte]126)]=255
        [IO.File]::WriteAllBytes($evidence,$bytes)
        {Write-QuietCampaignReport -Directory $directory -Kind ScriptMutation -Title 'Invalid evidence' -Outcome failure -ErrorAction Stop}|Should -Throw '*Unable to translate bytes*'
        [IO.File]::Exists([IO.Path]::Combine($directory,'report.md'))|Should -BeFalse
        [IO.File]::Exists([IO.Path]::Combine($directory,'report.html'))|Should -BeFalse
    }
}
