#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietScriptTests {
    <#
    .SYNOPSIS
    Qualifies script generation, live factories, property corpora and targeted mutations.
    .PARAMETER WorkspaceRoot
    Selected Quietly checkout.
    .PARAMETER RunDirectory
    Owned monitored report directory.
    .PARAMETER OnProgress
    Existing launcher progress callback.
    #>
    param([string]$WorkspaceRoot, [string]$RunDirectory, [scriptblock]$OnProgress)
    $core = Get-Module Quietly
    $root = [IO.Path]::Combine($RunDirectory,'scripts'); [void][IO.Directory]::CreateDirectory($root)
    $cases = [ordered]@{}; $results = [Collections.Generic.List[object]]::new(); $mutations = [Collections.Generic.List[object]]::new()
    $launcher = [IO.Path]::Combine($WorkspaceRoot,'scripts/Invoke-Quiet.ps1')
    $cases['local launcher preserves context identity, caller variables and fresh defaults'] = {
        $marker = [pscustomobject]@{ Text = 'é漢'; Calls = 0 }
        $context = [pscustomobject]@{ Data = $marker; State = @{} }
        $returned = & $launcher -Runtime $context -Code {
            param($runtime)
            if (![object]::ReferenceEquals($runtime.Data, $marker)) { throw 'LauncherLostCallerVariable' }
            $runtime.Data.Calls++
            $runtime
        }
        if (![object]::ReferenceEquals($returned, $context) -or $marker.Calls -ne 1) { throw 'LauncherLostIdentity' }
        $first = & $launcher -Code { param($runtime) $runtime.Data.Value = 1; $runtime }
        $second = & $launcher -Code { param($runtime) $runtime }
        if ($second.Data.Count -or $second.State.Count -or
            [object]::ReferenceEquals($first.Data, $second.Data) -or
            [object]::ReferenceEquals($first.State, $second.State)) { throw 'LauncherSharedDefaultContext' }
        $caught = $false
        try { & $launcher -Code { throw 'LauncherExpectedFailure' } }
        catch { $caught = $_.Exception.Message -ceq 'LauncherExpectedFailure' }
        if (!$caught) { throw 'LauncherSwallowedError' }
    }
    $cases['local launcher previews without running code and rejects invalid context inputs'] = {
        $signal = @{ Calls = 0 }
        $before = [Quietly.QuietSession]::Engine
        $values = @(& $launcher -WhatIf -Code { $signal.Calls++; throw 'PreviewExecuted' })
        if ($signal.Calls -or $values.Count -or ![object]::ReferenceEquals($before, [Quietly.QuietSession]::Engine)) {
            throw 'LauncherPreviewHadEffects'
        }
        foreach ($arguments in @(@{ Code = $null }, @{ Code = {}; Runtime = $null })) {
            $caught = $false
            try { & $launcher @arguments } catch { $caught = $true }
            if (!$caught) { throw 'LauncherInvalidInputAccepted' }
        }
    }
    $cases['local launcher forwards generated Unicode and malformed-looking data as objects'] = {
        $random = [Random]::new(71026)
        $corpus = @('', 'é漢🙂', "a`n'b`"c", '; throw ''must remain data''', '$() {} # //', ('a' * 4096))
        for ($i = 0; $i -lt 24; $i++) {
            $corpus += -join (1..($random.Next(1, 32)) | ForEach-Object { [char]$random.Next(32, 255) })
        }
        foreach ($value in $corpus) {
            $context = @{ Value = $value }
            $actual = & $launcher -Runtime $context -Code { param($runtime) $runtime }
            if (![object]::ReferenceEquals($actual, $context) -or $actual.Value -cne $value) { throw 'LauncherDataChanged' }
        }
    }
    $cases['local launcher imports its exact module and runs quiet from another working directory'] = {
        $bootstrap = [IO.Path]::Combine($root,'launcher-bootstrap.ps1')
        $source = @'
param([string]$LauncherPath)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$before = @(Get-Module Quietly -All).Count
& $LauncherPath -WhatIf -Code { throw 'PreviewExecuted' }
if (@(Get-Module Quietly -All).Count -ne $before) { throw 'PreviewImportedCore' }
$result = & $LauncherPath -Code {
    param($runtime)
    $module = Get-Module Quietly
    $expected = [IO.Path]::Combine((Split-Path (Split-Path $LauncherPath -Parent) -Parent),'src/Core/src/Quietly/Quietly.psm1')
    if ($module.Path -ne [IO.Path]::GetFullPath($expected) -or (Get-Alias quiet).Source -ne $module.Name) { throw 'LauncherWrongCore' }
    $runtime.Data.Native = quiet -AsObject -StdOutEncoding Bytes -Data @{ Bytes = 0L } -OnOutput {
        param($event, $native)
        if ($event.Stream -eq 'stdout') { $native.Data.Bytes += $event.ByteCount }
    } -OnComplete { param($native) $native.Data } -FilePath ([IO.Path]::Combine($PSHOME,$(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))) -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); [Console]::Out.Write("é漢")')
    $runtime.Data.Native
}
if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count -or $result.Data.Bytes -ne 5) { throw 'LauncherNativeCallFailed' }
$names=@('Quietly')
$null=& $LauncherPath -ForceReload -Code {
    # Force a first import before testing already-loaded modules in this isolated child.
    foreach($name in $names){if(!(Get-Module $name)){throw 'LauncherForcedImportMissing'}}
}
$workspace=Split-Path (Split-Path $LauncherPath -Parent) -Parent
Import-Module ([IO.Path]::Combine($workspace,'src/Core/src/Quietly/Quietly.psd1')) -Scope Global -DisableNameChecking -ErrorAction Stop
$before=@{}
foreach($name in $names){$before[$name]=Get-Module $name;& $before[$name] {$script:LauncherReloadProbe=$true}}
foreach($options in @(@{},@{ForceReload=$false},@{ForceReload=$true;WhatIf=$true})){
    $signal=@{Calls=0}
    $null=& $LauncherPath @options -Code {$signal.Calls++}
    if($options.WhatIf -and $signal.Calls){throw 'LauncherForcePreviewExecuted'}
    foreach($name in $names){if(![object]::ReferenceEquals($before[$name],(Get-Module $name))){throw 'LauncherUnexpectedReload'}}
}
foreach($attempt in 1..2){
    $result=& $LauncherPath -ForceReload -Code {
        foreach($name in $names){
            $module=Get-Module $name
            if(!$module -or [object]::ReferenceEquals($before[$name],$module) -or (& $module {Get-Variable LauncherReloadProbe -Scope Script -ErrorAction SilentlyContinue})){throw 'LauncherForceDidNotReload'}
        }
        quiet -AsObject -StdOutEncoding Bytes -Data @{Bytes=0L} -OnOutput {
            param($event,$native)
            if($event.Stream -eq 'stdout'){$native.Data.Bytes+=$event.ByteCount}
        } -OnComplete {param($native) $native.Data} -FilePath ([IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'}))) -ArgumentList @('-NoProfile','-NonInteractive','-Command','[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); [Console]::Out.Write("é漢")')
    }
    if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count -or $result.Data.Bytes -ne 5){throw 'LauncherForcedNativeCallFailed'}
    foreach($name in $names){if(!(Get-Module $name)){throw 'LauncherRemovedPreviouslyLoadedModule'};$before[$name]=Get-Module $name}
}
$conflict = New-Module -Name Quietly -ScriptBlock {} | Import-Module -Scope Local -PassThru
try {
    foreach($force in @($false,$true)){
        $rejected = $false
        try { & $LauncherPath -ForceReload:$force -Code { throw 'ConflictingCodeExecuted' } }
        catch { $rejected = $_.Exception.Message.StartsWith('QuietLocalModuleConflict:') }
        if (!$rejected) { throw 'LauncherConflictingModuleAccepted' }
    }
} finally { Remove-Module -ModuleInfo $conflict }
[Console]::Out.Write('LauncherNativeSuccess')
'@
        [void][IO.File]::WriteAllTextAsync($bootstrap, $source.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        $result = quiet -AsObject -WorkingDirectory $root -RecordDelimiter "`n" -Data @{ Text = ''; Diagnostic = '' } -OnOutput {
            param($event, $runtime)
            if ($event.Stream -eq 'stdout') { $runtime.Data.Text += $event.Text }
            elseif ($runtime.Data.Diagnostic.Length -lt 4096) { $runtime.Data.Diagnostic += $event.Text }
        } -OnComplete { param($runtime) $runtime.Data } -FilePath ([IO.Path]::Combine($PSHOME,$(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))) -ArgumentList @('-NoProfile', '-NonInteractive', '-File', $bootstrap, '-LauncherPath', $launcher)
        # ShouldProcess preview text is host output and can precede the final success marker.
        if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count -or !$result.Data.Text.EndsWith('LauncherNativeSuccess')) {
            throw ('LauncherBootstrapFailed: ' + (ConvertTo-QuietJson $result -MaxOutputBytes 16000))
        }
    }
    $cases['local launcher mutations are detected by preview and identity oracles'] = {
        $source = [IO.File]::ReadAllTextAsync($launcher, [Text.Encoding]::UTF8).GetAwaiter().GetResult()
        $scriptsLiteral = "'" + [IO.Path]::Combine($WorkspaceRoot,'scripts').Replace("'", "''") + "'"
        $source = $source.Replace('$PSScriptRoot', $scriptsLiteral)
        $specs = @(
            @{ Name = 'launcher preview guard'; Before = 'if (!$PSCmdlet.ShouldProcess('; After = 'if ($false -and !$PSCmdlet.ShouldProcess('; Preview = $true },
            @{ Name = 'launcher context forwarding'; Before = '& $Code $Runtime'; After = '& $Code $null'; Preview = $false }
        )
        foreach ($spec in $specs) {
            if (!$source.Contains($spec.Before)) { throw ('LauncherInvalidMutant: ' + $spec.Name) }
            $mutant = [scriptblock]::Create($source.Replace($spec.Before, $spec.After))
            $signal = @{ Calls = 0 }; $context = @{}
            $arguments = @{ Runtime = $context; Code = { param($runtime) $signal.Calls++; $runtime } }
            if ($spec.Preview) { $arguments.WhatIf = $true }
            $actual = & $mutant @arguments
            $detected = if ($spec.Preview) { $signal.Calls -ne 0 } else { ![object]::ReferenceEquals($actual, $context) }
            if (!$detected) { throw ('LauncherMutantSurvived: ' + $spec.Name) }
            $mutations.Add(@{ Name = $spec.Name; State = 'Killed' })
        }
    }
    $cases['generation is inert with an absent executable and throwing callbacks'] = {
        $before = [Quietly.QuietSession]::Engine
        $database = & $core { [string](Get-QuietConfigurationSnapshot).Values['telemetry.database'] }
        # The persistent SQLite writer remains open; hash without denying its existing write access.
        $hashDatabase = {
            param($path)
            if ($path -and [IO.File]::Exists($path)) {
                $stream = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                try { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) }
                finally { $stream.Dispose() }
            }
        }
        $dbBefore = & $hashDatabase $database
        $file = quiet -Script ([IO.Path]::Combine($root,'inert.ps1')) -AsObject -DataFactory { throw 'factory ran' } -OnOutput { throw 'output ran' } missing-quiet-script-executable
        if ($file -isnot [IO.FileInfo] -or ![object]::ReferenceEquals($before, ([Quietly.QuietSession]::Engine))) { throw 'ScriptGenerationNotInert' }
        $bytes = [IO.File]::ReadAllBytesAsync($file.FullName).GetAwaiter().GetResult()
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        if ($text.Contains("`r") -or $bytes[0] -eq 0xef -or $text.Contains("Add('-Script')") -or $text.Contains("Add('-TimeoutSeconds')")) { throw 'ScriptSourceContractChanged' }
        $dbAfter = & $hashDatabase $database
        if ($dbBefore -cne $dbAfter) { throw 'ScriptGenerationWroteMeasurements' }
    }
    $cases['CI argument quoting round-trips hostile values through a child process'] = {
        Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
        $echo = [IO.Path]::Combine($root,'echo-args.ps1')
        [IO.File]::WriteAllText($echo, '[Console]::Out.Write(($args | ConvertTo-Json -Compress))', [Text.UTF8Encoding]::new($false))
        $pwsh = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
        foreach ($value in @('C:\a b\', 'x"y', 'a\"b', '', 'plain', 'trail\\', '\\srv\sh are\', 'q"', '"', 'a b\\"c', "tab`there", 'a" -Injected "b')) {
            $line = '-NoProfile -File ' + (ConvertTo-CiArgument $echo) + ' ' + (ConvertTo-CiArgument $value)
            $null = Start-Process -FilePath $pwsh -ArgumentList $line -NoNewWindow -Wait -RedirectStandardOutput "$echo.out"
            $received = @([IO.File]::ReadAllText("$echo.out") | ConvertFrom-Json -NoEnumerate)
            if ($received.Count -ne 1 -or $received[0] -cne $value) { throw 'CiArgumentQuotingChanged' }
        }
    }
    $cases['invalid exports fail without creating or replacing files'] = {
        $target = [IO.Path]::Combine($root,'invalid.ps1')
        $variants = @(
            @('-Recall', $false), @('-CancellationToken', [Threading.CancellationToken]::None),
            @('-Data', [version]'1.2'), @('-Data', @{}, '-DataFactory', { @{} }),
            @('-State', @{}, '-StateFactory', { @{} }), @('-OnOutput', 'not a callback'),
            @('-TimeoutSeconds', -1), @('-Transport', 'bad'), @('-AsJson:True'),
            @('-InputText', 'a', '-InputBytes', [byte[]]@(1))
        )
        foreach ($variant in $variants) {
            $arguments = @('-Script', $target, '-AsObject', '-OnComplete', { param($r) $r.Data }) + $variant + @('-FilePath','absent')
            $rejected = $false; try { $null = quiet @arguments } catch { $rejected = $true }
            if (!$rejected -or [IO.File]::Exists($target)) { throw 'InvalidScriptCreated' }
        }
        foreach ($path in @(([IO.Path]::Combine($root,'bad.txt')), ([IO.Path]::Combine($root,'missing/child.ps1')))) {
            $rejected = $false; try { $null = quiet -Script $path -OnComplete { } absent } catch { $rejected = $true }
            if (!$rejected -or [IO.File]::Exists($path)) { throw 'InvalidScriptPathAccepted' }
        }
        $rejected = $false; try { $null = quiet -Script $target absent } catch { $rejected = $true }
        if (!$rejected) { throw 'ScriptMissingCallbackAccepted' }
        $file = quiet -Script $target -OnComplete { } absent
        $hash = (Get-FileHash -LiteralPath $target).Hash
        $rejected = $false; try { $null = quiet -Script $target -OnComplete { throw 'replacement' } absent } catch { $rejected = $true }
        if (!$rejected -or (Get-FileHash -LiteralPath $target).Hash -cne $hash) { throw 'ScriptExistingFileChanged' }
    }
    $cases['factories are isolated and reject missing, multiple and invalid state returns'] = {
        foreach ($factory in @({}, { 1; 2 }, { throw 'factory error' })) {
            $rejected = $false; try { $null = quiet -AsObject -DataFactory $factory -OnComplete {} absent } catch { $rejected = $true }
            if (!$rejected) { throw 'ScriptInvalidDataFactoryAccepted' }
        }
        $rejected = $false; try { $null = quiet -AsObject -StateFactory { 'invalid' } -OnComplete {} absent } catch { $rejected = $true }
        if (!$rejected) { throw 'ScriptInvalidStateFactoryAccepted' }
    }
    $cases['quiet modes select delivery and stream callbacks survive script export'] = {
        $fixture = [IO.Path]::Combine($PSScriptRoot, 'lib/fixture/Quietly.Fixture.dll')
        $arguments = @($fixture, 'mixed', '19', '7')
        $data = { @{ stdout = 0L; stderr = 0L; Argv = $null } }
        $stdout = { param($e, $r) $r.Data.stdout += $e.ByteCount; $r.Data.Argv = $r.ArgvString }
        $stderr = { param($e, $r) $r.Data.stderr += $e.ByteCount }
        $complete = {
            param($r)
            if ($r.Data.Argv -cne $r.ArgvString -or $null -ne $r.Ui) { throw 'UnexpectedInvocationContext' }
            @{ Out = $r.Data.stdout; Err = $r.Data.stderr; Mode = $r.Mode; Argv = $r.ArgvString }
        }
        $analysis = @{
            DataFactory = $data; OnStdOut = $stdout; OnStdErr = $stderr; OnComplete = $complete
            StdOutEncoding = 'Bytes'; StdErrEncoding = 'Bytes'; FilePath = 'dotnet'; ArgumentList = $arguments
        }
        # The facade consumes an exact option vector rather than PowerShell's named splat.
        $options = @($analysis.GetEnumerator() | ForEach-Object { "-$($_.Key)"; ,$_.Value })
        $script = quiet @options
        Assert-QuietEqual $script.Outcome Success
        Assert-QuietEqual $script.Data.Mode Script
        Assert-QuietEqual $script.Data.Out 19
        Assert-QuietEqual $script.Data.Err 7
        $agent = quiet -Mode Agent @options | ConvertFrom-Json
        Assert-QuietEqual $agent.Data.Mode Agent
        Assert-QuietEqual $agent.Data.Err 7
        $yaml = quiet -Mode User -UI:$false @options
        if ($yaml -isnot [string] -or $yaml -notmatch '\bMode:\s*User\b') { throw 'UserDidNotDeliverYaml' }
        $user = quiet -Mode User -AsObject -UI:$false @options
        Assert-QuietEqual $user.Data.Mode User
        $generated = quiet -Script ([IO.Path]::Combine($root, 'stream-callbacks.ps1')) -Mode User -AsObject -UI:$false @options
        $replayed = & $generated.FullName
        Assert-QuietEqual $replayed.Outcome Success
        Assert-QuietEqual $replayed.Data.Mode User
        Assert-QuietEqual $replayed.Data.Argv $user.Data.Argv
        Assert-QuietEqual $replayed.Data.Out 19
        Assert-QuietEqual $replayed.Data.Err 7

        $nested = quiet -Mode User -AsObject -UI:$false -OnComplete {
            param($r)
            $child = quiet -OnComplete { param($c) $c.Mode } dotnet --version
            $child.Data
        } dotnet --version
        Assert-QuietEqual $nested.Data Script

        foreach ($invalid in @(@('-Mode','Agent','-AsObject'), @('-Mode','Other'), @('-OnStdOut','not a scriptblock'))) {
            $rejected = $false
            try { $null = quiet @invalid dotnet --version } catch { $rejected = $true }
            Assert-QuietEqual $rejected $true
        }
    }
    $cases['generated script matches direct execution, supports overrides and recreates state'] = {
        $runner = [IO.Path]::Combine($PSHOME,$(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $nativeArguments = @('-NoProfile','-NoLogo','-NonInteractive','-Command', '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); [Console]::Error.WriteLine((ConvertTo-Json -Compress -InputObject @{PowerShell=$PSVersionTable.PSVersion.ToString();Runtime=[Environment]::Version.ToString();OutputCodePage=[Console]::OutputEncoding.CodePage;InputCodePage=[Console]::InputEncoding.CodePage;FixtureHex=[Convert]::ToHexString([Console]::OutputEncoding.GetBytes("é漢"))})); [Console]::Out.Write("é漢")')
        $factory = { @{ Bytes = 0L; StateCount = 0; Completions = 0; Hex = ''; Diagnostic = '' } }
        $stateFactory = { @{ Events = 0 } }
        $output = { param($event, $runtime)
            if ($event.Stream -eq 'stdout') {
                $runtime.Data.Bytes += $event.ByteCount; $runtime.State.Events++
                if ($runtime.Data.Hex.Length -lt 64) { $runtime.Data.Hex += [Convert]::ToHexString($event.Bytes) }
            } elseif ($runtime.Data.Diagnostic.Length -lt 1024) { $runtime.Data.Diagnostic += $event.Text }
        }
        $complete = { param($runtime) $runtime.Data.StateCount = $runtime.State.Events; $runtime.Data.Completions++; $runtime.Data }
        $file = quiet -Script ([IO.Path]::Combine($root,'live.ps1')) -AsObject -StdOutEncoding Bytes -DataFactory $factory -StateFactory $stateFactory -OnOutput $output -OnComplete $complete -FilePath $runner -ArgumentList $nativeArguments
        $direct = quiet -AsObject -StdOutEncoding Bytes -DataFactory $factory -StateFactory $stateFactory -OnOutput $output -OnComplete $complete -FilePath $runner -ArgumentList $nativeArguments
        $first = & $file.FullName; $second = & $file.FullName
        $diagnostics=@(foreach ($entry in @(@{Name='Direct';Result=$direct},@{Name='GeneratedFirst';Result=$first},@{Name='GeneratedSecond';Result=$second})) {
            $result=$entry.Result
            [pscustomobject]@{Name=$entry.Name;Outcome=$result.Outcome;Completeness=$result.Completeness;Data=$result.Data;Errors=@($result.Error)}
        })
        Write-WorkspaceJson ([IO.Path]::Combine($root,'live-diagnostics.json')) @{Runner=$runner;ParentPowerShell=$PSVersionTable.PSVersion.ToString();ParentOutputCodePage=[Console]::OutputEncoding.CodePage;ExpectedBytes=5;ExpectedHex='C3A9E6BCA2';Results=$diagnostics}
        foreach ($entry in $diagnostics) {
            $result=$entry
            if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Data.Bytes -ne 5 -or $result.Data.StateCount -lt 1 -or $result.Data.Completions -ne 1) { throw ('ScriptLiveResultMismatch: ' + ($entry | ConvertTo-Json -Depth 6 -Compress)) }
        }
        if ([object]::ReferenceEquals($first.Data, $second.Data)) { throw 'ScriptLiveDataShared' }
        $overridden = & $file.FullName -ArgumentList @('-NoProfile','-NoLogo','-NonInteractive','-Command','[Console]::Out.Write("a")') -WorkingDirectory $root
        if ($overridden.Data.Bytes -ne 1 -or $overridden.Outcome -ne 'Success') { throw 'ScriptOverridesIgnored' }
    }
    $cases['external dependencies remain explicit and nested calls initialize independently'] = {
        $runner = [IO.Path]::Combine($PSHOME,$(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $file = quiet -Script ([IO.Path]::Combine($root,'external.ps1')) -AsObject -DataFactory { @{ Value = $scriptExternalValue } } -OnComplete { param($r) $r.Data } -FilePath $runner -ArgumentList @('-NoProfile','-NoLogo','-NonInteractive','-Command','exit 0')
        $scriptExternalValue = 'provided by caller'
        $result = & $file.FullName
        if ($result.Data.Value -cne $scriptExternalValue) { throw 'ScriptDependencyNotExplicit' }
        $outer = quiet -AsObject -DataFactory { @{ Child = $null } } -OnComplete {
            param($r)
            $r.Data.Child = quiet -AsObject -DataFactory { @{ Value = 7 } } -OnComplete { param($child) $child.Data } -FilePath $runner -ArgumentList @('-NoProfile','-NoLogo','-NonInteractive','-Command','exit 0')
        } -FilePath $runner -ArgumentList @('-NoProfile','-NoLogo','-NonInteractive','-Command','exit 0')
        if ($outer.Outcome -ne 'Success' -or $outer.Data.Child.Data.Value -ne 7) { throw 'ScriptNestedFactoryFailed' }
    }
    $cases['literal initialization is fresh and dynamic callback source remains valid'] = {
        $runner = [IO.Path]::Combine($PSHOME,$(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $complete = [scriptblock]::Create('param($r) $r.Data.Count++; $r.Data.State = $r.State.Name; $r.Data # trailing comment')
        $file = quiet -Script ([IO.Path]::Combine($root,'literal.ps1')) -AsObject -Data @{ Count = 0; Text = "é'`r`n" } -State @{ Name = 'fresh' } -OnComplete $complete -FilePath $runner -ArgumentList @('-NoProfile','-NoLogo','-NonInteractive','-Command','exit 0')
        foreach ($iteration in 1..2) {
            $result = & $file.FullName
            if ($result.Outcome -ne 'Success' -or $result.Data.Count -ne 1 -or $result.Data.State -cne 'fresh' -or $result.Data.Text -cne "é'`r`n") { throw 'ScriptLiteralInitializationShared' }
        }
    }
    $cases['targeted mutations are rejected by behavioral oracles'] = {
        $specs = @(
            @{ Name='inert generation'; Function='Invoke-Quietly'; Before='return Export-QuietCallScript $request'; After='Export-QuietCallScript $request'; Kind='inert' }
        )
        foreach ($spec in $specs) {
            $source = & $core { param($name) (Get-Command $name).ScriptBlock.ToString() } $spec.Function
            if (!$source.Contains($spec.Before)) { throw ('ScriptInvalidMutant: ' + $spec.Name) }
            $mutant = $core.NewBoundScriptBlock([scriptblock]::Create($source.Replace($spec.Before, $spec.After)))
            $detected = $false
            try {
                # The compiled encoder and exporter are mutated by the C# catalogue; this oracle covers the PowerShell facade only.
                $signal = @{ Count = 0 }
                $values = @(& $mutant -Script ([IO.Path]::Combine($root,'mutant-inert.ps1')) -DataFactory { $signal.Count++; @{} } -OnComplete {} absent)
                if ($signal.Count -or $values.Count -ne 1 -or $values[0] -isnot [IO.FileInfo]) { throw 'OracleDetectedExecution' }
            } catch { $detected = $true }
            if (!$detected) { throw ('ScriptMutantSurvived: ' + $spec.Name) }
            $mutations.Add(@{ Name=$spec.Name; State='Killed' })
        }
    }
    $passed = 0; $failed = 0
    foreach ($entry in $cases.GetEnumerator()) {
        if ($OnProgress) { & $OnProgress $entry.Key Running $passed $failed }
        try { & $entry.Value; $passed++; $results.Add(@{Name=$entry.Key;State='Passed';Error=$null}) }
        catch { $failed++; $results.Add(@{Name=$entry.Key;State='Failed';Error=$_.Exception.ToString();Stack=$_.ScriptStackTrace}) }
        if ($OnProgress) { & $OnProgress $entry.Key $(if ($results[-1].State -eq 'Passed') {'Passed'} else {'Failed'}) $passed $failed }
    }
    [pscustomobject]@{ Project='Quietly'; Passed=$passed; Failed=$failed; Cases=$results.ToArray(); Mutations=$mutations.ToArray(); Limits='Focused PowerShell script-generation qualification; no C# or native behavior changes and no release matrix.' }
}
