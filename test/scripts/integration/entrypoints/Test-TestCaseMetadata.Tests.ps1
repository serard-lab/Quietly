#requires -Version 7.7
Set-StrictMode -Version Latest
# Runs the real entry point in a child pwsh, on this checkout and on a fixture catalogue whose module throws when
# loaded: the check reads the classifications statically, propagates every catalogue failure, under WhatIf too,
# and never rewrites or executes what it checks.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'TestCaseMetadata'
    $script:root=Get-QuietTestWorkspaceRoot
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Test-TestCaseMetadata.ps1')
    # Runs the entry point with named arguments, WhatIf inherited when asked, and returns its result or its error.
    $probe=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'probe.ps1')) @'
param([string]$Script,[string]$Arguments,[string]$OutputPath,[switch]$Preview)
$ErrorActionPreference='Stop'
$bound=$Arguments|ConvertFrom-Json -AsHashtable
if($Preview){$WhatIfPreference=$true}
try{$out=@{Result=@(& $Script @bound)}}catch{$out=@{Error=$_.Exception.Message}}
[IO.File]::WriteAllText($OutputPath,(ConvertTo-Json -InputObject $out -Depth 6),[Text.UTF8Encoding]::new($false))
'@
    $script:check={
        param([hashtable]$Arguments,[switch]$Preview)
        $output=[IO.Path]::Combine($TestDrive,'probe-'+[guid]::NewGuid().ToString('N')+'.json')
        $list=@('-Script',$script:entry,'-Arguments',(ConvertTo-Json -InputObject $Arguments -Compress),'-OutputPath',$output)
        if($Preview){$list+='-Preview'}
        $child=Invoke-QuietTestScript -ScriptPath $probe -ArgumentList $list -TimeoutSeconds 300
        $child.TimedOut|Should -BeFalse
        if(![IO.File]::Exists($output)){throw ('TestCaseMetadataProbeWroteNothing: '+$child.Error)}
        [IO.File]::ReadAllText($output)|ConvertFrom-Json
    }
    # A one-case Core catalogue; loading its module would throw.
    $script:source=@'
throw 'The checker must never execute this module'
function Invoke-QuietCoreTests {
    $cases=[ordered]@{}
    $cases['a']={throw 'The checker must never execute this case'}
    $caseMetadata=@{'a'=@{TestKind='Unit';Dependencies=@()}}
}
'@
    $script:fixture={
        param([string]$Source)
        $workspace=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $project=[IO.Path]::Combine($workspace,'Quietly.Tests')
        $null=New-QuietTestFile ([IO.Path]::Combine($project,'Quietly.Tests.psd1')) "@{RootModule='Quietly.Tests.psm1';ModuleVersion='1.0.0';PrivateData=@{Quietly=@{TestCatalogue=@{Runner='Invoke-QuietCoreTests';Sources=@()}}}}`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($project,'Quietly.Tests.psm1')) $Source
        $workspace
    }
}

Describe 'Test-TestCaseMetadata.ps1 on this checkout' {
    It 'reports every test companion with complete classifications and leaves its runner unchanged' {
        $manifests=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:root,'src')) -Recurse -Filter 'Quietly*.Tests.psd1' -File)
        $runners=@($manifests|ForEach-Object {[IO.Path]::ChangeExtension($_.FullName,'.psm1')})
        $before=@($runners|ForEach-Object {(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash})
        $reports=@((& $script:check @{WorkspaceRoot=$script:root}).Result)
        $reports.Count|Should -Be $manifests.Count
        foreach($manifest in $manifests){
            $inventory=Get-QuietCompanionTestInventory -ManifestPath $manifest.FullName
            $suite=$inventory.RunnerName.Substring('Invoke-Quiet'.Length,$inventory.RunnerName.Length-'Invoke-QuietTests'.Length)
            $report=@($reports|Where-Object Suite -CEQ $suite)
            $report.Count|Should -Be 1 -Because $suite
            $report[0].Check|Should -BeExactly 'TestCaseMetadata'
            $report[0].Cases|Should -Be $inventory.Count -Because $suite
            ($report[0].Unit+$report[0].Integration)|Should -Be $report[0].Cases -Because $suite
        }
        @($runners|ForEach-Object {(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash})|Should -BeExactly $before
    }

    It 'runs the same read-only check under an inherited WhatIf' {
        $suite=(& $script:check @{WorkspaceRoot=$script:root;Suite='Core'}).Result
        $preview=(& $script:check @{WorkspaceRoot=$script:root;Suite='Core'} -Preview).Result
        @($preview).Count|Should -Be 1
        $preview.Cases|Should -Be $suite.Cases
    }

    It 'refuses a suite that no companion declares' {
        (& $script:check @{WorkspaceRoot=$script:root;Suite='Missing'}).Error|Should -BeExactly 'TestCaseMetadataSuiteNotFound: Missing'
    }

    It 'stays a read-only script that the review never guards' {
        $null=Import-QuietTestLibrary -Name 'ScriptReview'
        $review=@(Get-QuietScriptReview -WorkspaceRoot $script:root|Where-Object Path -CEQ 'scripts/Test-TestCaseMetadata.ps1')
        $review.Count|Should -Be 1
        $review[0].Mode|Should -BeExactly 'ReadOnly'
        $review[0].NeedsGuard|Should -BeFalse
    }

    It 'checks the Core classifications before its runner filters the cases' {
        $body=[IO.File]::ReadAllText([IO.Path]::Combine($script:root,'src','Core','test','Quietly.Tests','Quietly.Tests.psm1'),[Text.Encoding]::UTF8)
        $assert=$body.IndexOf('Assert-QuietTestCaseMetadata -CaseNames @($cases.Keys)',[StringComparison]::Ordinal)
        $assert|Should -BeGreaterOrEqual 0
        $assert|Should -BeLessThan $body.IndexOf('$casePattern=$env:QUIETLY_TEST_CASE',[StringComparison]::Ordinal)
    }

    It 'runs in the workspace checks of every pull request, whatever it changes' {
        $workflow=[IO.File]::ReadAllText([IO.Path]::Combine($script:root,'.github','workflows','companions-ci.yml'),[Text.Encoding]::UTF8)
        $workflow|Should -BeLike '*run: ./scripts/Invoke-WorkspaceChecks.ps1*'
        $workflow|Should -Not -Match '(?m)^\s+paths(?:-ignore)?:' -Because 'a path filter would let a change to a test companion skip the check'
    }
}

Describe 'Test-TestCaseMetadata.ps1 on a damaged catalogue' {
    It 'counts a sound catalogue without loading its module' {
        $result=(& $script:check @{WorkspaceRoot=(& $script:fixture $script:source)}).Result
        $result.Suite|Should -BeExactly 'Core'
        $result.Cases|Should -Be 1
    }

    It 'propagates <Label>, also under WhatIf' -ForEach @(
        @{Label='an unknown kind';From="TestKind='Unit'";To="TestKind='Unclassified'"}
        @{Label='metadata for another case';From="'a'=@{TestKind";To="'renamed'=@{TestKind"}
        @{Label='a case registered twice';From="`$cases['a']={";To="`$cases['a']={};`$cases['a']={"}
        @{Label='a dynamic case name';From="`$cases['a']={";To="`$cases[`$dynamic]={"}
        @{Label='metadata that is not a literal';From="`$caseMetadata=@{";To="`$caseMetadata=Get-Item;`$ignored=@{"}
        @{Label='metadata assigned twice';From="`$caseMetadata=@{";To="`$caseMetadata=@{};`$caseMetadata=@{"}
    ) {
        $workspace=& $script:fixture ($script:source.Replace($From,$To))
        foreach($outcome in @((& $script:check @{WorkspaceRoot=$workspace}),(& $script:check @{WorkspaceRoot=$workspace} -Preview))){
            $outcome.Error|Should -BeLike 'TestCaseMetadata*'
            # The sound fixture passes, so the failure is the damage, not a catalogue the check cannot find.
            $outcome.Error|Should -Not -BeLike 'TestCaseMetadataSuiteNotFound*'
            $outcome.Error|Should -Not -BeLike 'TestCaseMetadataCatalogueDeclarationInvalid*'
        }
    }
}
