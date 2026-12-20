#requires -Version 7.7
# Failure diagnostics leave CI only as a bounded, redacted bundle, and the local workflow launcher previews and
# validates without running anything. Every run uses an owned fixture checkout and synthetic credentials.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:scriptsRoot=Get-QuietTestScriptsRoot
    $script:exporter=[IO.Path]::Combine($scriptsRoot,'Export-CiFailureDiagnostics.ps1')
    $script:launcher=[IO.Path]::Combine($scriptsRoot,'Invoke-LocalWorkflow.ps1')
    $script:utf8=[Text.UTF8Encoding]::new($false)
    # Runs one entry point in a child pwsh and returns its JSON-serialized pipeline output or its error message.
    $script:harness=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Invoke-EntryPoint.ps1')) @'
param([string]$EntryPoint,[string]$ArgumentsJson)
$ErrorActionPreference='Stop'
$arguments=@{}
foreach($property in (ConvertFrom-Json $ArgumentsJson).PSObject.Properties){$arguments[$property.Name]=$property.Value}
try{$result=& $EntryPoint @arguments}catch{'ERROR:'+$_.Exception.Message;exit 3}
ConvertTo-Json -InputObject @($result) -Compress -Depth 4
'@
    function Invoke-EntryPoint([string]$Path,[hashtable]$Arguments,[hashtable]$Environment=@{}){
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($Path,(ConvertTo-Json $Arguments -Compress)) -Environment $Environment -TimeoutSeconds 120
        $last=@($run.Output.Trim() -split '\r?\n')[-1]
        if($run.ExitCode -eq 3){return [pscustomobject]@{Error=$last.Substring(6);Output=$run.Output}}
        $run.ExitCode|Should -Be 0 -Because $run.Error
        [pscustomobject]@{Error=$null;Output=$run.Output;Result=@(ConvertFrom-Json $last)}
    }
    function New-ReportCheckout{
        $workspace=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $reports=[IO.Path]::Combine($workspace,'artifacts','tests','run')
        [void][IO.Directory]::CreateDirectory($reports)
        [pscustomobject]@{Root=$workspace;Reports=$reports}
    }
    function Get-BundleText([string]$Directory){
        @(Get-ChildItem -LiteralPath $Directory -Recurse -File|ForEach-Object {[IO.File]::ReadAllText($_.FullName,$utf8)}) -join "`n"
    }
}

Describe 'Export-CiFailureDiagnostics.ps1' {
    BeforeAll {
        $script:token='ghs_syntheticExportCredential0123456789'
        $script:encoded=[Convert]::ToBase64String($utf8.GetBytes($token))
        $script:basic=[Convert]::ToBase64String($utf8.GetBytes('fixture-actor:'+$token))
        $script:environment=@{QUIETCLI_DIAGNOSTIC_TEST_TOKEN=$token;GITHUB_ACTOR='fixture-actor'}
    }

    It 'redacts known credentials, credential patterns and private keys while keeping the diagnostic' {
        $checkout=New-ReportCheckout
        $lines=@('expected é漢 diagnostic',$token,$encoded,$basic,'Authorization: Bearer unknown-credential','password=unknown-password',
            'ghp_unknownPersonalToken1234','-----BEGIN RSA PRIVATE KEY-----','private-key-body','-----END RSA PRIVATE KEY-----',([char]0x1B+'[31mcoloured'+[char]0x1B+'[0m'))
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,'worker.stderr.log'),($lines -join "`r`n"),$utf8)
        $run=Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root} $environment
        $run.Error|Should -BeNullOrEmpty
        $run.Result[0].RawFilesCopied|Should -BeFalse
        $all=Get-BundleText $run.Result[0].Directory
        foreach($secret in $token,$encoded,$basic,'unknown-credential','unknown-password','ghp_unknownPersonalToken1234','private-key-body'){$all.Contains($secret)|Should -BeFalse -Because $secret}
        $log=[IO.File]::ReadAllText([IO.Path]::Combine($run.Result[0].Directory,'tests','run','worker.stderr.log.redacted.log'),$utf8)
        $log|Should -BeLike 'expected é漢 diagnostic*'
        $log.Contains("`r")|Should -BeFalse
        $log.Contains([string][char]0x1B)|Should -BeFalse
        $log|Should -BeLike "*`ncoloured`n"
        $log|Should -BeLike '*[[]REDACTED PRIVATE KEY]*'
    }

    It 'copies only allowlisted report names and records oversized files without reading them' {
        $checkout=New-ReportCheckout
        foreach($name in '.env','auth.json','notes.txt'){[IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,$name),'private-file-sentinel',$utf8)}
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,'worker.stdout.log'),('x'*2048),$utf8)
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,'status.json'),'{"State":"Failed"}',$utf8)
        $run=Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root;MaxFileBytes=1024} $environment
        $directory=$run.Result[0].Directory
        (Get-BundleText $directory).Contains('private-file-sentinel')|Should -BeFalse
        $manifest=Get-Content -LiteralPath ([IO.Path]::Combine($directory,'manifest.json')) -Raw|ConvertFrom-Json
        @($manifest.Records|ForEach-Object {$_.Source+'='+$_.State}|Sort-Object)|Should -Be @('tests/run/status.json=Redacted','tests/run/worker.stdout.log=ExcludedOversized')
        $manifest.CredentialFilesIncluded|Should -BeFalse
        Test-Path -LiteralPath ([IO.Path]::Combine($directory,'tests','run','worker.stdout.log.redacted.log'))|Should -BeFalse
    }

    It 'reduces a suite report to its state and first eight failing cases' {
        $checkout=New-ReportCheckout
        $cases=@(1..12|ForEach-Object {@{Name="failing-$_";State='Failed';Error="assertion $_"}})+@(@{Name='passing';State='Passed';Error=$null})
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,'core-suite.json'),(ConvertTo-Json @{State=@{Project='P';State='Failed';Failed=12;Secret='dropped'};Cases=$cases;Performance=@(1..256)} -Depth 5),$utf8)
        $run=Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root} $environment
        $report=[IO.File]::ReadAllText([IO.Path]::Combine($run.Result[0].Directory,'tests','run','core-suite.json.redacted.log'),$utf8)|ConvertFrom-Json
        @($report.FailedCases.Name)|Should -Be @(1..8|ForEach-Object {"failing-$_"})
        $report.State.Project|Should -BeExactly 'P'
        $report.State.PSObject.Properties['Secret']|Should -BeNullOrEmpty
        $report.PSObject.Properties['Performance']|Should -BeNullOrEmpty
    }

    It 'keeps the last 120 lines and bounds each line' {
        $checkout=New-ReportCheckout
        $lines=@(1..200|ForEach-Object {"line $_"})+@('y'*3000)
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout.Reports,'worker.stderr.log'),($lines -join "`n"),$utf8)
        $run=Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root} $environment
        $kept=@([IO.File]::ReadAllText([IO.Path]::Combine($run.Result[0].Directory,'tests','run','worker.stderr.log.redacted.log'),$utf8).TrimEnd("`n") -split "`n")
        $kept|Should -HaveCount 120
        $kept[0]|Should -BeExactly 'line 82'
        $kept[-1]|Should -BeExactly (('y'*2048)+'…')
        (Get-Content -LiteralPath ([IO.Path]::Combine($run.Result[0].Directory,'manifest.json')) -Raw|ConvertFrom-Json).Records[0].Truncated|Should -BeTrue
    }

    It 'refuses an existing bundle directory and writes nothing under WhatIf' {
        $checkout=New-ReportCheckout
        $existing=[IO.Path]::Combine($checkout.Root,'existing')
        [void][IO.Directory]::CreateDirectory($existing)
        (Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root;OutputDirectory=$existing}).Error|Should -BeExactly 'FailureDiagnosticDestinationExists'
        $preview=[IO.Path]::Combine($checkout.Root,'preview')
        (Invoke-EntryPoint $exporter @{WorkspaceRoot=$checkout.Root;OutputDirectory=$preview;WhatIf=$true}).Error|Should -BeNullOrEmpty
        Test-Path -LiteralPath $preview|Should -BeFalse
    }
}

Describe 'Invoke-LocalWorkflow.ps1' {
    It 'previews a run without creating its report directory' {
        $unused=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $run=Invoke-EntryPoint $launcher @{WorkspaceRoot=(Get-QuietTestWorkspaceRoot);WrkflwPath='absent-wrkflw';Mode='Run';Job='core';RunDirectory=$unused;WhatIf=$true}
        $run.Error|Should -BeNullOrEmpty
        $run.Output|Should -BeLike '*wrkflw run --runtime podman --job core .github/workflows/companions-ci.yml*'
        Test-Path -LiteralPath $unused|Should -BeFalse
    }

    It 'rejects the workflow path <Workflow>' -ForEach @(
        @{Workflow='../escape.yml'}
        @{Workflow='.github/workflows/../release.yml'}
        @{Workflow="bad`nworkflow.yml"}
        @{Workflow='.github/workflows/ci.txt'}
    ) {
        (Invoke-EntryPoint $launcher @{WorkspaceRoot=(Get-QuietTestWorkspaceRoot);WrkflwPath='absent';Workflow=$Workflow;WhatIf=$true}).Error|Should -BeLike '*Workflow*'
    }

    It 'requires an explicit job to run and an existing workflow definition' {
        (Invoke-EntryPoint $launcher @{WorkspaceRoot=(Get-QuietTestWorkspaceRoot);WrkflwPath='absent';Mode='Run';WhatIf=$true}).Error|Should -BeExactly 'LocalWorkflowExplicitJobRequired'
        (Invoke-EntryPoint $launcher @{WorkspaceRoot=(Get-QuietTestWorkspaceRoot);WrkflwPath='absent';Workflow='.github/workflows/absent.yml';WhatIf=$true}).Error|Should -BeExactly 'LocalWorkflowDefinitionMissing'
    }
}

Describe 'Failure diagnostics wiring in <Workflow>' -ForEach @(
    @{Workflow='ci.yml'}
    @{Workflow='publish-psgallery.yml'}
) {
    It 'exports the redacted bundle and uploads only that directory' {
        $text=[IO.File]::ReadAllText([IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'.github','workflows',$Workflow),[Text.Encoding]::UTF8)
        $text.Contains('run: ./scripts/Export-CiFailureDiagnostics.ps1')|Should -BeTrue
        $text.Contains('path: artifacts/failure-diagnostics')|Should -BeTrue
    }
}
