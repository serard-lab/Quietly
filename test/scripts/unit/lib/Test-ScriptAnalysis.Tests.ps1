#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $analysisModule = Import-QuietTestLibrary -Name 'Test-ScriptAnalysis'
    # The worker double writes cache documents through the same atomic JSON writer as the real worker.
    Import-Module ([IO.Path]::Combine((Split-Path $analysisModule.Path -Parent), 'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:settingsSource = [IO.File]::ReadAllText([IO.Path]::Combine($PSScriptRoot, '..', '..', 'ScriptAnalyzerSettings.psd1'))
    $script:analyzerVersion = & $analysisModule { (@(Get-RunTestToolPackages -Tool scriptanalyzer)[0]).Version }
    function New-AnalysisWorkspace {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'test', 'scripts', 'ScriptAnalyzerSettings.psd1')) -Text $settingsSource
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) -Text "{`"SchemaVersion`":1,`"Analyzer`":`"PSScriptAnalyzer $analyzerVersion`",`"Entries`":[]}`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'test', 'scripts', 'analyzer', 'QuietlyRules.psm1')) -Text "# rules`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'scripts', 'Get-Thing.ps1')) -Text "Write-Output 1`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'test', 'scripts', 'unit', 'Thing.Tests.ps1')) -Text "Describe 'x' {}`n"
        $root
    }
    function Write-AnalysisBaseline([string]$Root, [object[]]$Entries) {
        $document = [ordered]@{ SchemaVersion = 1; Analyzer = "PSScriptAnalyzer $analyzerVersion"; Entries = @($Entries) }
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($Root, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) -Text (($document | ConvertTo-Json -Depth 5) + "`n")
    }
}

Describe 'Invoke-QuietScriptTestScriptAnalysis' {
    BeforeEach {
        $script:root = New-AnalysisWorkspace
        $script:cache = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'cache')
        $script:findingsByPath = @{}
        $script:analyzed = [Collections.Generic.List[object]]::new()
        Mock Write-Host -ModuleName 'Test-ScriptAnalysis' {}
        Mock Initialize-QuietTestTools -ModuleName 'Test-ScriptAnalysis' { [pscustomobject]@{ ScriptAnalyzerModulePath = 'C:/tools/PSScriptAnalyzer.psd1' } }
        Mock Invoke-QuietScriptAnalysisProcess -ModuleName 'Test-ScriptAnalysis' {
            foreach ($file in $Files) {
                $script:analyzed.Add($file)
                $findings = @($script:findingsByPath[$file.RelativePath] | Where-Object { $null -ne $_ })
                Write-WorkspaceJson $file.CachePath ([ordered]@{ RelativePath = $file.RelativePath; Findings = $findings })
            }
        }
    }

    It 'is not applicable to a flat fixture without test/scripts' {
        $flat = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($flat)
        $result = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $flat -ToolRoot $flat -CacheDirectory $cache
        $result.Applicable | Should -BeFalse
        $result.Check | Should -BeExactly 'ScriptAnalyzer'
        Test-Path -LiteralPath $cache | Should -BeFalse
    }

    It 'requires the custom rules module' {
        Remove-Item -LiteralPath ([IO.Path]::Combine($root, 'test', 'scripts', 'analyzer', 'QuietlyRules.psm1'))
        { Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache } | Should -Throw -ExpectedMessage 'ScriptAnalysisRulesMissing'
    }

    It 'analyzes every file once, then reuses the per-file cache' {
        $first = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache
        $first.Analyzer | Should -BeExactly "PSScriptAnalyzer $analyzerVersion"
        $first.Files | Should -Be 3
        $first.Analyzed | Should -Be 3
        $first.Cached | Should -Be 0
        $first.Findings | Should -Be 0
        $first.Pruned | Should -BeFalse
        @($analyzed | ForEach-Object { "$($_.RelativePath)=$($_.Test)" }) | Should -Be @('scripts/Get-Thing.ps1=False', 'test/scripts/analyzer/QuietlyRules.psm1=False', 'test/scripts/unit/Thing.Tests.ps1=True')
        Should -Invoke Invoke-QuietScriptAnalysisProcess -ModuleName 'Test-ScriptAnalysis' -Times 1 -Exactly -ParameterFilter {
            $AnalyzerModulePath -ceq 'C:/tools/PSScriptAnalyzer.psd1' -and $Version -ceq $script:analyzerVersion -and
            $Settings.ExcludeRules -notcontains 'PSReviewUnusedParameter' -and $TestSettings.ExcludeRules -contains 'PSReviewUnusedParameter' -and
            $RulesPath -like '*QuietlyRules.psm1' -and $CacheDirectory -ceq ([IO.Path]::GetFullPath($script:cache))
        }

        $second = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache -Offline
        $second.Analyzed | Should -Be 0
        $second.Cached | Should -Be 3
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Test-ScriptAnalysis' -Times 1 -Exactly
    }

    It 'analyzes again a file whose content changed' {
        $null = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'scripts', 'Get-Thing.ps1')) -Text "Write-Output 2`n"
        $script:analyzed.Clear()
        $result = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache
        $result.Analyzed | Should -Be 1
        $analyzed.RelativePath | Should -Be @('scripts/Get-Thing.ps1')
    }

    It 'uses the tool root cache by default and passes Offline to the tool cache' {
        $toolRoot = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $toolRoot -Offline
        [IO.Directory]::GetFiles([IO.Path]::Combine($toolRoot, '.cache', 'script-analysis'), '*.json').Count | Should -Be 3
        Should -Invoke Initialize-QuietTestTools -ModuleName 'Test-ScriptAnalysis' -Times 1 -Exactly -ParameterFilter { $Offline -and $WorkspaceRoot -ceq $toolRoot -and $Tool -ceq 'scriptanalyzer' }
    }

    It 'fails on a finding outside the baseline and reports it' {
        $script:findingsByPath['scripts/Get-Thing.ps1'] = @([pscustomobject]@{ Rule = 'PSAvoidUsingCmdletAliases'; Path = 'scripts/Get-Thing.ps1'; Function = ''; ExtentSHA256 = 'A' * 64; Line = 1; Column = 1; Severity = 'Warning'; Message = 'alias' })
        { Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache } | Should -Throw -ExpectedMessage 'ScriptAnalysisNewViolations: 1;*'
        Should -Invoke Write-Host -ModuleName 'Test-ScriptAnalysis' -Times 1 -Exactly -ParameterFilter { $Object -ceq 'New finding: scripts/Get-Thing.ps1:1 PSAvoidUsingCmdletAliases alias' }
    }

    It 'accepts a baselined finding' {
        $script:findingsByPath['scripts/Get-Thing.ps1'] = @([pscustomobject]@{ Rule = 'PSAvoidUsingCmdletAliases'; Path = 'scripts/Get-Thing.ps1'; Function = ''; ExtentSHA256 = 'A' * 64; Line = 1; Column = 1; Severity = 'Warning'; Message = 'alias' })
        Write-AnalysisBaseline $root @([ordered]@{ Rule = 'PSAvoidUsingCmdletAliases'; Path = 'scripts/Get-Thing.ps1'; Function = ''; ExtentSHA256 = 'A' * 64; Count = 1 })
        $result = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache
        $result.Findings | Should -Be 1
        $result.Baselined | Should -Be 1
        $result.New | Should -Be 0
    }

    It 'fails on a stale baseline entry unless asked to prune it, and never adds entries' {
        $baselinePath = [IO.Path]::Combine($root, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')
        Write-AnalysisBaseline $root @([ordered]@{ Rule = 'PSAvoidUsingCmdletAliases'; Path = 'scripts/Get-Thing.ps1'; Function = ''; ExtentSHA256 = 'B' * 64; Count = 2 })
        $before = [IO.File]::ReadAllText($baselinePath)
        { Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache } | Should -Throw -ExpectedMessage 'ScriptAnalysisBaselineStale: 1;*'
        [IO.File]::ReadAllText($baselinePath) | Should -BeExactly $before
        Should -Invoke Write-Host -ModuleName 'Test-ScriptAnalysis' -Times 1 -Exactly -ParameterFilter { $Object -like 'Stale baseline entry: scripts/Get-Thing.ps1 PSAvoidUsingCmdletAliases function= expected=2 actual=0' }

        $result = Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache -UpdateBaseline
        $result.Pruned | Should -BeTrue
        $result.Stale | Should -Be 1
        $pruned = Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json
        @($pruned.Entries).Count | Should -Be 0
        $pruned.Analyzer | Should -BeExactly "PSScriptAnalyzer $analyzerVersion"
    }

    It 'still fails on new findings when pruning the baseline' {
        $script:findingsByPath['scripts/Get-Thing.ps1'] = @([pscustomobject]@{ Rule = 'PSAvoidUsingCmdletAliases'; Path = 'scripts/Get-Thing.ps1'; Function = ''; ExtentSHA256 = 'A' * 64; Line = 1; Column = 1; Severity = 'Warning'; Message = 'alias' })
        { Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache -UpdateBaseline } | Should -Throw -ExpectedMessage 'ScriptAnalysisNewViolations*'
        @((Get-Content -LiteralPath ([IO.Path]::Combine($root, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) -Raw | ConvertFrom-Json).Entries).Count | Should -Be 0
    }

    It 'refuses to trust a worker that left a file without cache document' {
        Mock Invoke-QuietScriptAnalysisProcess -ModuleName 'Test-ScriptAnalysis' {}
        { Invoke-QuietScriptTestScriptAnalysis -WorkspaceRoot $root -ToolRoot $root -CacheDirectory $cache } | Should -Throw -ExpectedMessage 'ScriptAnalysisCacheMissing: scripts/Get-Thing.ps1'
    }
}

Describe 'Analyzer worker process' {
    BeforeAll {
        # A fake pinned analyzer: it reports the applied exclusions so the settings routing is observable.
        $script:fakeRoot = [IO.Path]::Combine($TestDrive, 'fake-analyzer', 'PSScriptAnalyzer')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fakeRoot, 'PSScriptAnalyzer.psd1')) -Text "@{ ModuleVersion = '9.8.7'; RootModule = 'PSScriptAnalyzer.psm1'; FunctionsToExport = @('Invoke-ScriptAnalyzer') }`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($fakeRoot, 'PSScriptAnalyzer.psm1')) -Text @'
function Invoke-ScriptAnalyzer {
    param([string]$Path, [hashtable]$Settings, [string]$CustomRulePath, [switch]$IncludeDefaultRules)
    if ($Path -like '*slow*') { Start-Sleep -Seconds 60 }
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    $extent = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) | Select-Object -First 1
    [pscustomobject]@{ RuleName = 'FakeRule'; Extent = $extent.Extent; Line = 2; Column = 5; Severity = 'Warning'; Message = ('excluded=' + ($Settings.ExcludeRules -join ',') + ';only=' + ($Settings['IncludeRules'] -join ',') + ';rules=' + [IO.Path]::GetFileName($CustomRulePath) + ';defaults=' + [bool]$IncludeDefaultRules) }
}
'@
        $script:manifest = [IO.Path]::Combine($fakeRoot, 'PSScriptAnalyzer.psd1')
        function New-AnalysisRequestFiles([string]$Root, [string[]]$Names) {
            foreach ($name in $Names) {
                $relative = if ($name -like '*.Tests.ps1') { "test/scripts/unit/$name" } else { "scripts/$name" }
                $path = [IO.Path]::Combine($Root, $relative)
                $null = New-QuietTestFile -Path $path -Text "function Get-Inner {`n    Write-Output 1`n}`n"
                [pscustomobject]@{ Path = $path; RelativePath = $relative; Test = ($name -like '*.Tests.ps1'); CachePath = [IO.Path]::Combine($Root, 'cache', "$name.json") }
            }
        }
    }
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:cache = [IO.Path]::Combine($root, 'cache')
        $script:common = @{ AnalyzerModulePath = $manifest; Settings = @{ Severity = @('Warning'); ExcludeRules = @('RuleA') }; TestSettings = @{ Severity = @('Warning'); ExcludeRules = @('RuleA', 'RuleB') }; RulesPath = [IO.Path]::Combine($root, 'QuietlyRules.psm1'); CacheDirectory = $cache }
    }

    It 'analyzes each file in a child process with its own settings and removes the run directory' {
        $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1', 'Thing.Tests.ps1'))
        Invoke-QuietScriptAnalysisProcess @common -Version '9.8.7' -Files $files -TimeoutSeconds 120
        $plain = Get-Content -LiteralPath $files[0].CachePath -Raw | ConvertFrom-Json
        $plain.RelativePath | Should -BeExactly 'scripts/Get-Thing.ps1'
        $plain.Findings[0].Rule | Should -BeExactly 'FakeRule'
        $plain.Findings[0].Function | Should -BeExactly 'Get-Inner'
        $plain.Findings[0].Line | Should -Be 2
        @($plain.Findings | ForEach-Object { $_.Message }) | Should -BeExactly @('excluded=RuleA,PSReservedCmdletChar,PSUseCmdletCorrectly;only=;rules=QuietlyRules.psm1;defaults=True', 'excluded=RuleA;only=PSReservedCmdletChar;rules=;defaults=False', 'excluded=RuleA;only=PSUseCmdletCorrectly;rules=;defaults=False')
        (Get-Content -LiteralPath $files[1].CachePath -Raw | ConvertFrom-Json).Findings[0].Message | Should -BeExactly 'excluded=RuleA,RuleB,PSReservedCmdletChar,PSUseCmdletCorrectly;only=;rules=QuietlyRules.psm1;defaults=True'
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($cache, 'runs'))).Count | Should -Be 0
    }

    It 'fails and keeps the run diagnostics when the analyzer version differs' {
        $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1'))
        { Invoke-QuietScriptAnalysisProcess @common -Version '1.25.0' -Files $files -TimeoutSeconds 120 } |
            Should -Throw -ExpectedMessage 'ScriptAnalysisWorkerFailed: exit 1;*ScriptAnalysisAnalyzerVersionMismatch*'
        Test-Path -LiteralPath $files[0].CachePath | Should -BeFalse
        $run = @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($cache, 'runs')))
        $run.Count | Should -Be 1
        Test-Path -LiteralPath ([IO.Path]::Combine($run[0].FullName, 'request.json')) | Should -BeTrue
    }

    Context 'Invoke-QuietScriptAnalysisWorker in process' {
        BeforeEach {
            Remove-Module PSScriptAnalyzer -Force -ErrorAction SilentlyContinue
            $script:analyzedLines = [Collections.Generic.List[string]]::new()
            Mock Write-Host -ModuleName 'Test-ScriptAnalysis' { $script:analyzedLines.Add([string]$Object) }
        }
        AfterEach {
            Remove-Module PSScriptAnalyzer -Force -ErrorAction SilentlyContinue
        }

        It 'writes one cache document per requested file with its own settings' {
            $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1', 'Thing.Tests.ps1'))
            $request = [IO.Path]::Combine($root, 'request.json')
            Write-WorkspaceJson $request ([ordered]@{ AnalyzerModulePath = $manifest; Version = '9.8.7'; Settings = $common.Settings; TestSettings = $common.TestSettings; RulesPath = $common.RulesPath; Files = $files })
            Invoke-QuietScriptAnalysisWorker -RequestPath $request
            $plain = Get-Content -LiteralPath $files[0].CachePath -Raw | ConvertFrom-Json
            $plain.RelativePath | Should -BeExactly 'scripts/Get-Thing.ps1'
            $plain.Findings[0].Function | Should -BeExactly 'Get-Inner'
            @($plain.Findings | ForEach-Object { $_.Message }) | Should -BeExactly @('excluded=RuleA,PSReservedCmdletChar,PSUseCmdletCorrectly;only=;rules=QuietlyRules.psm1;defaults=True', 'excluded=RuleA;only=PSReservedCmdletChar;rules=;defaults=False', 'excluded=RuleA;only=PSUseCmdletCorrectly;rules=;defaults=False')
            (Get-Content -LiteralPath $files[1].CachePath -Raw | ConvertFrom-Json).Findings[0].Message | Should -BeExactly 'excluded=RuleA,RuleB,PSReservedCmdletChar,PSUseCmdletCorrectly;only=;rules=QuietlyRules.psm1;defaults=True'
            @($analyzedLines) | Should -BeExactly @('Analyzed: scripts/Get-Thing.ps1 findings=3', 'Analyzed: test/scripts/unit/Thing.Tests.ps1 findings=3')
        }

        It 'refuses an analyzer of another version before analyzing' {
            $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1'))
            $request = [IO.Path]::Combine($root, 'request.json')
            Write-WorkspaceJson $request ([ordered]@{ AnalyzerModulePath = $manifest; Version = '9.8.8'; Settings = $common.Settings; TestSettings = $common.TestSettings; RulesPath = $common.RulesPath; Files = $files })
            { Invoke-QuietScriptAnalysisWorker -RequestPath $request } | Should -Throw -ExpectedMessage 'ScriptAnalysisAnalyzerVersionMismatch'
            Test-Path -LiteralPath $files[0].CachePath | Should -BeFalse
            $analyzedLines.Count | Should -Be 0
        }
    }

    Context 'worker process doubles' {
        BeforeEach {
            $script:workerDouble = @{ Exited = $true; ExitCode = 0; KillError = $null; Started = $null }
            Mock Start-Process -ModuleName 'Test-ScriptAnalysis' {
                $script:workerDouble.Started = $PesterBoundParameters.Clone()
                $worker = [pscustomobject]@{ ExitCode = $script:workerDouble.ExitCode }
                $worker | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { if ($args.Count) { $script:workerDouble.Exited } }
                $worker | Add-Member -MemberType ScriptMethod -Name Kill -Value { throw $script:workerDouble.KillError }
                $worker
            }
        }

        It 'starts the analyzer runner of a Unix host without a window style' {
            $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1'))
            Invoke-QuietTestAsPlatform -Module $analysisModule -Platform Linux -ScriptBlock {
                Invoke-QuietScriptAnalysisProcess @common -Version '9.8.7' -Files $files -TimeoutSeconds 120
            }
            $workerDouble.Started.FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh'))
            $workerDouble.Started.ContainsKey('WindowStyle') | Should -BeFalse
        }

        It 'reports the timeout when the late worker cannot be killed' {
            $workerDouble.Exited = $false
            $workerDouble.KillError = 'already stopped'
            $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1'))
            { Invoke-QuietScriptAnalysisProcess @common -Version '9.8.7' -Files $files -TimeoutSeconds 5 } | Should -Throw -ExpectedMessage 'ScriptAnalysisTimeout: 5s; see *'
        }

        It 'reports a failed worker without a standard error log' {
            $workerDouble.ExitCode = 3
            $files = @(New-AnalysisRequestFiles $root @('Get-Thing.ps1'))
            $failure = { Invoke-QuietScriptAnalysisProcess @common -Version '9.8.7' -Files $files -TimeoutSeconds 5 } | Should -Throw -PassThru
            $failure.Exception.Message | Should -BeLike 'ScriptAnalysisWorkerFailed: exit 3; see *; '
        }
    }

    It 'stops a worker that exceeds its deadline' {
        $files = @(New-AnalysisRequestFiles $root @('slow.ps1'))
        $started = [Diagnostics.Stopwatch]::StartNew()
        { Invoke-QuietScriptAnalysisProcess @common -Version '9.8.7' -Files $files -TimeoutSeconds 5 } | Should -Throw -ExpectedMessage 'ScriptAnalysisTimeout: 5s; see *'
        $started.Elapsed.TotalSeconds | Should -BeLessThan 40
        Test-Path -LiteralPath $files[0].CachePath | Should -BeFalse
    }
}
