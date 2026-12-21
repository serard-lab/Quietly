#requires -Version 7.7
Set-StrictMode -Version Latest
# The GitHub entry point on a copied scripts folder whose test worker is a stub: it runs only in a GitHub Actions
# context, calls the worker in its own process with absolute paths, and refuses partial, incomplete or failed evidence.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $source=Get-QuietTestScriptsRoot
    # The stub records what it was given; FIXTURE_SUMMARY, when set, replaces the summary it writes.
    $worker=@'
param($WorkspaceRoot,$RunDirectory,$Suite,$ExpectedRuntimeIdentifier,[switch]$SkipTty,$MaxConcurrency)
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
if(![IO.Path]::IsPathFullyQualified($WorkspaceRoot) -or ![IO.Path]::IsPathFullyQualified($RunDirectory)){throw 'GitHubWorkerPathsMustBeAbsolute'}
$summary=if($env:FIXTURE_SUMMARY){$env:FIXTURE_SUMMARY|ConvertFrom-Json -AsHashtable}else{@{State=@{State='Success';Passed=3;Failed=0}}}
$summary.WorkerPid=$PID;$summary.Suite=$Suite;$summary.SkipTty=[bool]$SkipTty;$summary.WorkspaceRoot=$WorkspaceRoot
Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) $summary
'@
    # Runs the entry from a chosen location, so relative paths resolve against it.
    $from=@'
param([string]$Location,[string]$Entry,[string]$Arguments)
Set-Location -LiteralPath $Location
$splat=$Arguments|ConvertFrom-Json -AsHashtable
& $Entry @splat
'@
    $newCase={
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $scripts=[IO.Path]::Combine($case,'scripts')
        $checkout=[IO.Path]::Combine($case,'checkout')
        # One inert companion: the Suite parameter is built from the projects of the checkout.
        foreach($project in @(
            @{Path='src/Core/src/Quietly';Text="@{ RootModule='Quietly.psm1';ModuleVersion='0.1.0';PrivateData=@{QuietCli=@{TestsModule='Quietly.Tests'}} }"}
            @{Path='src/Core/test/Quietly.Tests';Text="@{ RootModule='Quietly.Tests.psm1';ModuleVersion='0.1.0';RequiredModules=@('Quietly');FunctionsToExport=@('Invoke-QuietCoreTests') }"}
        )){
            $directory=[IO.Path]::Combine($checkout,$project.Path)
            $null=[IO.Directory]::CreateDirectory($directory)
            [IO.File]::WriteAllText([IO.Path]::Combine($directory,[IO.Path]::GetFileName($project.Path)+'.psd1'),$project.Text,[Text.UTF8Encoding]::new($false))
        }
        $null=Copy-QuietTestDirectory -Source ([IO.Path]::Combine($source,'lib')) -Destination ([IO.Path]::Combine($scripts,'lib'))
        Copy-Item -LiteralPath ([IO.Path]::Combine($source,'Invoke-GitHubCi.ps1')) -Destination $scripts
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'Invoke-TestWorker.ps1'),$worker,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText([IO.Path]::Combine($case,'from.ps1'),$from,[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{Root=$case;Entry=[IO.Path]::Combine($scripts,'Invoke-GitHubCi.ps1');Checkout=$checkout;Run=[IO.Path]::Combine($case,'run')}
    }
    $invoke={
        param($Case,[string[]]$Arguments,[hashtable]$Environment=@{GITHUB_ACTIONS='true'})
        $Environment.NO_COLOR='1'
        Invoke-QuietTestScript -ScriptPath $Case.Entry -ArgumentList $Arguments -Environment $Environment -TimeoutSeconds 120
    }
}

Describe 'Invoke-GitHubCi.ps1' {
    It 'refuses to run when GITHUB_ACTIONS is <Label>, and creates nothing' -ForEach @(
        @{Label='false';Value='false'}
        @{Label='empty';Value=''}
        @{Label='True in another case';Value='True'}
    ) {
        $case=& $newCase
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run) @{GITHUB_ACTIONS=$Value}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHubCiRequiresGitHubActionsContext'
        [IO.Directory]::Exists($case.Run)|Should -BeFalse
        [IO.Directory]::Exists([IO.Path]::Combine($case.Checkout,'artifacts'))|Should -BeFalse
    }

    It 'previews the run with WhatIf without starting the worker' {
        $case=& $newCase
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run,'-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        ($result.Output -replace '\s+',' ')|Should -Match 'Build and run GitHub suite Import'
        [IO.Directory]::Exists($case.Run)|Should -BeFalse
        [IO.Directory]::Exists([IO.Path]::Combine($case.Checkout,'artifacts'))|Should -BeFalse
    }

    It 'runs the test worker in its own process and passes the TTY scope' {
        $case=& $newCase
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-SkipTty','-RunDirectory',$case.Run)
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($case.Run,'summary.json'))|ConvertFrom-Json
        $entry=([regex]::Match($result.Output,'GitHub CI entry: (\{.*\})').Groups[1].Value)|ConvertFrom-Json
        $receipt.WorkerPid|Should -Be $entry.ProcessId -Because 'the worker runs directly, not in a child process'
        $receipt.SkipTty|Should -BeTrue
        $receipt.Suite|Should -BeExactly 'Import'
        $entry.DockerFallback|Should -BeFalse
    }

    It 'resolves a relative checkout and run directory against the current location' {
        $case=& $newCase
        $arguments=@{WorkspaceRoot='./checkout';RunDirectory='./relative-run';Suite='Import';SkipBuild=$true}|ConvertTo-Json -Compress
        $result=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine($case.Root,'from.ps1')) -ArgumentList @($case.Root,$case.Entry,$arguments) -Environment @{GITHUB_ACTIONS='true';NO_COLOR='1'} -TimeoutSeconds 120
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($case.Root,'relative-run','summary.json'))|ConvertFrom-Json
        $receipt.WorkspaceRoot|Should -BeExactly $case.Checkout
        $receipt.SkipTty|Should -BeFalse
    }

    It 'names a fresh run directory under the checkout when none is given' {
        $case=& $newCase
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $runs=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($case.Checkout,'artifacts','tests')) -Directory)
        $runs.Count|Should -Be 1
        $runs[0].Name|Should -Match '\Agithub-[0-9a-f]{8}\z'
        [IO.File]::Exists([IO.Path]::Combine($runs[0].FullName,'summary.json'))|Should -BeTrue
    }

    It 'refuses a run directory that already exists' {
        $case=& $newCase
        $null=[IO.Directory]::CreateDirectory($case.Run)
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run)
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHubCiRunDirectoryExists'
        @(Get-ChildItem -LiteralPath $case.Run -Force).Count|Should -Be 0
    }

    It 'refuses a successful summary with a <Flag> suite' -ForEach @(@{Flag='Partial'},@{Flag='Incomplete'}) {
        $case=& $newCase
        $summary=@{State=@{State='Success';Passed=3;Failed=0};Suites=@(@{Name='Core'},@{Name='Git';$Flag=$true})}|ConvertTo-Json -Depth 4 -Compress
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run) @{GITHUB_ACTIONS='true';FIXTURE_SUMMARY=$summary}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHubCiRequiresCompleteUnfilteredSuites'
    }

    It 'accepts suites whose Partial and Incomplete flags are false' {
        $case=& $newCase
        $summary=@{State=@{State='Success';Passed=3;Failed=0};Suites=@(@{Name='Core';Partial=$false;Incomplete=$false})}|ConvertTo-Json -Depth 4 -Compress
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run) @{GITHUB_ACTIONS='true';FIXTURE_SUMMARY=$summary}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
    }

    It 'fails and names the run directory when the worker reports a failure' {
        $case=& $newCase
        $summary=@{State=@{State='Failed';Passed=2;Failed=1}}|ConvertTo-Json -Depth 4 -Compress
        $result=& $invoke $case @('-WorkspaceRoot',$case.Checkout,'-Suite','Import','-SkipBuild','-RunDirectory',$case.Run) @{GITHUB_ACTIONS='true';FIXTURE_SUMMARY=$summary}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHub companion tests failed'
        ($result.Output+$result.Error)|Should -Match ([regex]::Escape([IO.Path]::GetFileName($case.Run)))
    }
}
