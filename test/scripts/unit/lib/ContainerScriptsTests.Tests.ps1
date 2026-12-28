#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name 'ContainerScriptsTests'
    $script:imageId = 'sha256:' + ('b' * 64)
    $script:runner = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))

    function New-GitFixture {
        param([switch]$NoTools)
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'tracked.txt')) -Text "one`ntwo`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.gitignore')) -Text ".cache/`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.gitattributes')) -Text "* text=auto eol=lf`n"
        if (!$NoTools) {
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.cache', 'test-tools', 'Pester', 'Pester.6.3.0.nupkg')) -Text 'archive'
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.cache', 'test-tools', 'Pester', 'Pester.psd1')) -Text 'extracted'
        }
        foreach ($arguments in @(@('init', '-q'), @('add', '-A'), @('-c', 'user.name=Fixture', '-c', 'user.email=fixture@quietly.invalid', '-c', 'core.autocrlf=false', 'commit', '-qm', 'fixture'))) {
            & git -C $root @arguments
            if ($LASTEXITCODE) { throw 'GitFixtureFailed' }
        }
        $root
    }

    function Read-TarText([string]$Archive, [string]$Entry) {
        $target = [IO.Path]::Combine($TestDrive, 'tar-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        & tar -xf $Archive -C $target
        if ($LASTEXITCODE) { throw 'TarFailed' }
        $path = [IO.Path]::Combine($target, $Entry)
        if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } else { $null }
    }

    # Records every engine call; a step whose name or verb is listed in $script:fail returns Failed.
    function New-EngineDouble {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:hostLines = [Collections.Generic.List[string]]::new()
        $script:stageConfirm = $null
        $script:stageBuild = $null
        $script:fail = @()
        # The guest status a test step reads while it runs, the status file at each engine call, the monitors opened.
        $script:guestStatus = '{"Passed":2,"Failed":0,"Expected":9,"ExpectedPartial":false,"Case":"2/9 test(s) run","Counters":{"Passed":2,"Failed":0,"Skipped":0,"Inconclusive":1,"Items":"0/5"}}'
        # Lines the engine prints before the status, such as its warnings: the status is the last line.
        $script:guestLines = @('time="2026-12-16T18:00:00Z" level=warning msg="first"', 'time="2026-12-16T18:00:00Z" level=warning msg="second"')
        $script:statuses = [Collections.Generic.List[object]]::new()
        $script:monitors = [Collections.Generic.List[object]]::new()
        $script:statusPath = $null
        # The files of the stage as the engine copies them into the guest: their path below the stage, and their text.
        $script:staged = @{}
        $script:report = '{"State":"Success","Passed":3,"Failed":0,"Skipped":1,"Partial":false,"Seed":7,"Coverage":{"Percent":100,"Target":100,"Met":true,"Commands":5}}'
        @{
            'Resolve-QuietVirtEngine' = { param($ContainerRuntime, $WorkspaceRoot) 'podman' }
            'Get-QuietContainerScriptsTestsImageIdentity' = { param($Engine, $Image, $WorkingDirectory, [switch]$Pull)
                $script:calls.Add('identity ' + $Image + ' ' + [bool]$Pull)
                & $script:snapshot
                if ('identity' -in $script:fail) { throw 'ContainerScriptsTestsImageMissing: ' + $Image }
                [pscustomobject]@{ Reference = $Image; Id = $script:imageId; Os = 'linux'; Architecture = 'amd64' } }
            'New-QuietContainerScriptsTestsStage' = { param($WorkspaceRoot, $Destination, $BuildArtifactDirectory, [switch]$Confirm)
                $script:calls.Add('stage')
                & $script:snapshot
                $script:stageConfirm = $PSBoundParameters.ContainsKey('Confirm') -and !$Confirm.ToBool()
                $script:stageBuild = if ($PSBoundParameters.ContainsKey('BuildArtifactDirectory')) { $BuildArtifactDirectory } else { 'unbound' }
                [void][IO.Directory]::CreateDirectory($Destination)
                [pscustomobject]@{ Head = 'h'; Snapshot = 's'; Dirty = $true; ToolArchives = 2; Revision = $(if ($BuildArtifactDirectory) { 'c' * 40 }) } }
            'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds, [switch]$Stream, [scriptblock]$OnLine)
                $verb = $Arguments[0]
                $label = if ($verb -eq 'exec') { $Arguments[$Arguments.Count - 1] } else { $verb }
                $script:calls.Add($FilePath + ' ' + ($Arguments -join ' ') + ' timeout=' + $TimeoutSeconds + ' stream=' + [bool]$Stream)
                & $script:snapshot
                if ($label -like 'tr -d*') { return [pscustomobject]@{ Command = $label; Outcome = $(if ('status' -in $script:fail) { 'Failed' } else { 'Success' }); ExitCode = 0; ElapsedMs = 1; Lines = @($script:guestLines + $script:guestStatus) } }
                # A streamed step prints two lines, which reach the callback as they arrive.
                if ($OnLine) { foreach ($line in 'first', 'second') { $null = & $OnLine $line }; $script:streamed = if ($script:statusPath) { Get-Content -LiteralPath $script:statusPath -Raw | ConvertFrom-Json -DateKind String } }
                if ($verb -eq 'cp' -and $Arguments[1] -like '*/stage/.') {
                    $stageRoot = [IO.Path]::GetFullPath($Arguments[1].Substring(0, $Arguments[1].Length - 2))
                    foreach ($file in Get-ChildItem -LiteralPath $stageRoot -Recurse -File) { $script:staged[[IO.Path]::GetRelativePath($stageRoot, $file.FullName).Replace('\', '/')] = [IO.File]::ReadAllText($file.FullName) }
                }
                $fromGuest = $verb -eq 'cp' -and $Arguments[1] -like 'quietly-scripts-*:*'
                $export = $verb -eq 'exec' -and $Arguments[$Arguments.Count - 1] -like '*container-scripts-export*'
                $failed = $verb -in $script:fail -or @($Arguments | Where-Object { $_ -in $script:fail }).Count -or ($fromGuest -and 'report' -in $script:fail) -or ($export -and 'export' -in $script:fail)
                if ($fromGuest -and !$failed -and $null -ne $script:report) {
                    $null = New-QuietTestFile -Path ([IO.Path]::Combine($Arguments[2], 'report.json')) -Text $script:report
                }
                [pscustomobject]@{ Command = $label; Outcome = $(if ($failed) { 'Failed' } else { 'Success' }); ExitCode = $(if ($failed) { 1 } else { 0 }); ElapsedMs = 1; Lines = @('line') } }
            'Write-Host' = { param($Object) $script:hostLines.Add([string]$Object) }
            'Start-QuietScriptsMonitor' = { param($RunDirectory)
                $script:monitors.Add([pscustomobject]@{ RunDirectory = $RunDirectory; Status = (Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory, 'status.json')) -Raw | ConvertFrom-Json) })
                [pscustomobject]@{ Id = 1 } }
        }
    }

    # The status.json of the run a test names ($script:statusPath) as the engine call being recorded finds it.
    $script:snapshot = { $script:statuses.Add($(if ($script:statusPath -and (Test-Path -LiteralPath $script:statusPath)) { Get-Content -LiteralPath $script:statusPath -Raw | ConvertFrom-Json -DateKind String })) }

    function Invoke-Run {
        param([hashtable]$Options = @{})
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:statusPath = [IO.Path]::Combine($run, 'status.json')
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false @Options
        }
        [pscustomobject]@{ Result = $result; Run = $run; Calls = @($script:calls); Statuses = @($script:statuses); Status = (Get-Content -LiteralPath $script:statusPath -Raw | ConvertFrom-Json -DateKind String) }
    }
}

Describe 'Get-QuietContainerScriptsTestsImage' {
    It 'names the SDK Alpine image of the global.json SDK' {
        $root = [IO.Path]::Combine($TestDrive, 'image')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text '{"sdk":{"version":"11.0.100","rollForward":"latestFeature"}}'
        Get-QuietContainerScriptsTestsImage -WorkspaceRoot $root | Should -BeExactly 'mcr.microsoft.com/dotnet/sdk:11.0.100-alpine3.24'
        Get-QuietContainerScriptsTestsImage -WorkspaceRoot $root -AlpineVersion '3.25' | Should -BeExactly 'mcr.microsoft.com/dotnet/sdk:11.0.100-alpine3.25'
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a missing sdk'; Json = '{"tools":{}}' }
        @{ Name = 'an sdk that is not an object'; Json = '{"sdk":"11.0.100"}' }
        @{ Name = 'a version range'; Json = '{"sdk":{"version":"11.0"}}' }
        @{ Name = 'a prerelease'; Json = '{"sdk":{"version":"11.0.100-rc.1"}}' }
        @{ Name = 'a document that is not an object'; Json = '[1]' }
    ) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text $Json
        { Get-QuietContainerScriptsTestsImage -WorkspaceRoot $root } | Should -Throw 'ContainerScriptsTestsSdkVersionInvalid'
    }

    It 'refuses an Alpine version that is not major.minor' {
        { Get-QuietContainerScriptsTestsImage -WorkspaceRoot $TestDrive -AlpineVersion '3' } | Should -Throw '*AlpineVersion*'
    }

    It 'is the image the hosted Alpine row of tooling-ci pins by its index digest' {
        $workspace = Get-QuietTestWorkspaceRoot
        $workflow = [IO.File]::ReadAllText([IO.Path]::Combine($workspace, '.github', 'workflows', 'tooling-ci.yml'))
        $pins = @([regex]::Matches($workflow, '(?m)^\s*SCRIPTS_TESTS_IMAGE:\s*(?<tag>\S+?)@sha256:(?<digest>\S+)\s*$'))
        $pins.Count | Should -Be 1 -Because 'one job variable names the image of the Alpine row'
        $pins[0].Groups['tag'].Value | Should -BeExactly (Get-QuietContainerScriptsTestsImage -WorkspaceRoot $workspace) -Because 'a new global.json SDK needs the new tag and its index digest in tooling-ci.yml'
        $pins[0].Groups['digest'].Value | Should -Match '\A[0-9a-f]{64}\z'
    }
}

Describe 'Get-QuietContainerScriptsTestsArguments' {
    It 'runs every test headless with offline tools by default' {
        (Get-QuietContainerScriptsTestsArguments -GuestRunDirectory '/run') -join ' ' |
            Should -BeExactly "-NoProfile -Command & '/workspace/scripts/Invoke-ScriptsTests.ps1' -Headless -Offline -Location host -Kind All -RunDirectory '/run' -TimeoutSeconds 1800"
    }

    It 'forwards a selection, a seed, coverage and a deadline' {
        $arguments = Get-QuietContainerScriptsTestsArguments -Kind Unit -Path @('unit/lib/A.Tests.ps1', 'unit') -Seed 42 -Coverage -TimeoutSeconds 60 -GuestRunDirectory '/run' -ThrottleLimit 1
        $arguments.Count | Should -Be 3
        $arguments[2] | Should -BeExactly "& '/workspace/scripts/Invoke-ScriptsTests.ps1' -Headless -Offline -Location host -Kind Unit -RunDirectory '/run' -TimeoutSeconds 60 -Path 'unit/lib/A.Tests.ps1','unit' -Seed 42 -Coverage -ThrottleLimit 1"
        , $arguments | Should -BeOfType [string[]]
    }

    It 'refuses a guest run directory that is not a plain absolute path' {
        { Get-QuietContainerScriptsTestsArguments -GuestRunDirectory "/run'x" } | Should -Throw '*GuestRunDirectory*'
        { Get-QuietContainerScriptsTestsArguments -GuestRunDirectory 'run' } | Should -Throw '*GuestRunDirectory*'
    }

    It 'refuses the path <Item>' -ForEach @(
        @{ Item = '../outside' }, @{ Item = 'unit/../../x' }, @{ Item = '/abs/path' }, @{ Item = 'unit\lib' }, @{ Item = 'a b' }, @{ Item = '' }, @{ Item = 'unit/' }
    ) {
        { Get-QuietContainerScriptsTestsArguments -Path @($Item) -GuestRunDirectory '/run' } | Should -Throw 'ContainerScriptsTestsPathInvalid'
    }

    It 'accepts generated relative paths and refuses generated traversals' {
        $random = [Random]::new(([int]$env:QUIETLY_TEST_SEED) -bxor 0x5C17)
        $alphabet = 'abcXYZ019_.-'
        for ($index = 0; $index -lt 50; $index++) {
            $segments = @(for ($part = 0; $part -lt $random.Next(1, 4); $part++) { -join @(for ($char = 0; $char -lt $random.Next(1, 6); $char++) { $alphabet[$random.Next($alphabet.Length)] }) })
            $path = $segments -join '/'
            if ($segments -contains '..') { { Get-QuietContainerScriptsTestsArguments -Path @($path) -GuestRunDirectory '/r' } | Should -Throw 'ContainerScriptsTestsPathInvalid' }
            else { (Get-QuietContainerScriptsTestsArguments -Path @($path) -GuestRunDirectory '/r')[2] | Should -BeLike "* -Path '$path'" }
            { Get-QuietContainerScriptsTestsArguments -Path @($path + '/../x') -GuestRunDirectory '/r' } | Should -Throw 'ContainerScriptsTestsPathInvalid'
        }
    }
}

Describe 'Get-QuietContainerScriptsTestsPrepareCommand' {
    It 'unpacks the snapshot into a Git checkout that tracks every snapshot file and repairs the PowerShell launcher, stopping at the first error' {
        $command = Get-QuietContainerScriptsTestsPrepareCommand
        $command | Should -BeLike 'set -eu; apk add --no-cache sqlite-libs >/dev/null; adduser -D -u 1001 runner; cd /workspace; export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/workspace; tar -xf source.tar; tar -tf source.tar | grep -v "/$" > /tmp/snapshot-files; rm source.tar; git init -q; git --literal-pathspecs add -f --pathspec-from-file=/tmp/snapshot-files; rm /tmp/snapshot-files; git -c gc.auto=0 -c maintenance.auto=false *commit -qm*'
        $command | Should -BeLike '*"$home/pwsh" -Version >/dev/null 2>&1 || ln -sf "$(readlink -f "$(command -v pwsh)")" "$home/pwsh"; "$home/pwsh" -Version; chown -R runner:runner /workspace'
        $command | Should -BeLike '*user.email=container@quietly.invalid*'
    }
}

Describe 'Invoke-QuietContainerScriptsTestsProcess' {
    It 'keeps the outcome and only the last 40 lines' {
        $record = Invoke-QuietContainerScriptsTestsProcess -FilePath $script:runner -Arguments @('-NoProfile', '-Command', '1..45') -WorkingDirectory $TestDrive -TimeoutSeconds 60
        $record.Outcome | Should -BeExactly 'Success'
        $record.ExitCode | Should -Be 0
        $record.Lines.Count | Should -Be 40
        $record.Lines[0] | Should -BeExactly '6'
        $record.Lines[39] | Should -BeExactly '45'
        $record.Command | Should -BeExactly ($script:runner + ' -NoProfile -Command 1..45')
        $record.ElapsedMs | Should -BeGreaterOrEqual 0
    }

    It 'streams each line to the host only on request' {
        $script:written = [Collections.Generic.List[string]]::new()
        Use-QuietTestFunctionDouble -Module $script:library -Doubles @{ 'Write-Host' = { param($Object) $script:written.Add([string]$Object) } } -Action {
            $null = Invoke-QuietContainerScriptsTestsProcess -FilePath $script:runner -Arguments @('-NoProfile', '-Command', "'quiet'") -WorkingDirectory $TestDrive
            $script:written.Count | Should -Be 0
            $null = Invoke-QuietContainerScriptsTestsProcess -FilePath $script:runner -Arguments @('-NoProfile', '-Command', "'loud'") -WorkingDirectory $TestDrive -Stream
        }
        @($script:written) | Should -Be @('loud')
    }

    It 'hands each line to a callback as it arrives, and keeps it' {
        $script:handed = [Collections.Generic.List[string]]::new()
        $record = Invoke-QuietContainerScriptsTestsProcess -FilePath $script:runner -Arguments @('-NoProfile', '-Command', "'one';'two'") -WorkingDirectory $TestDrive -OnLine { param($Text) $script:handed.Add($Text); 'ignored output' }
        @($script:handed) | Should -BeExactly @('one', 'two')
        @($record.Lines) | Should -BeExactly @('one', 'two') -Because 'the callback output is not a line of the command'
    }

    It 'reports a failed command' {
        $record = Invoke-QuietContainerScriptsTestsProcess -FilePath $script:runner -Arguments @('-NoProfile', '-Command', 'exit 3') -WorkingDirectory $TestDrive
        $record.Outcome | Should -Not -BeExactly 'Success'
        $record.ExitCode | Should -Be 3
    }
}

Describe 'Get-QuietContainerScriptsTestsImageIdentity' {
    BeforeAll {
        $script:identity = { param([switch]$Pull)
            $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                    $script:engineCalls.Add(($Arguments -join ' ') + ' ' + $TimeoutSeconds)
                    $answer = $script:answers.Dequeue()
                    [pscustomobject]@{ Outcome = $answer.Outcome; Lines = @($answer.Lines) } } }
            Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
                Get-QuietContainerScriptsTestsImageIdentity -Engine podman -Image 'repo/image:tag' -WorkingDirectory $TestDrive -Pull:$Pull
            }
        }
        # The engine may print blank lines around the identity, and break it.
        $script:found = @{ Outcome = 'Success'; Lines = @('', ('  ' + $script:imageId + ' linux'), 'amd64 ', '') }
        $script:missing = @{ Outcome = 'Failed'; Lines = @() }
        $script:inspectCall = 'image inspect --format {{.Id}} {{.Os}} {{.Architecture}} repo/image:tag 30'
    }
    BeforeEach {
        $script:engineCalls = [Collections.Generic.List[string]]::new()
        $script:answers = [Collections.Generic.Queue[object]]::new()
    }

    It 'resolves a local image without pulling it' {
        $script:answers.Enqueue($script:found)
        $result = & $script:identity
        $result.Id | Should -BeExactly $script:imageId
        $result.Os | Should -BeExactly 'linux'
        $result.Architecture | Should -BeExactly 'amd64'
        $result.Reference | Should -BeExactly 'repo/image:tag'
        @($script:engineCalls) | Should -Be @($script:inspectCall)
    }

    It 'refuses a missing image unless asked to pull it' {
        $script:answers.Enqueue($script:missing)
        { & $script:identity } | Should -Throw 'ContainerScriptsTestsImageMissing: repo/image:tag'
        @($script:engineCalls) | Should -Be @($script:inspectCall)
    }

    It 'pulls a missing image on request' {
        foreach ($answer in @($script:missing, @{ Outcome = 'Success'; Lines = @() }, $script:found)) { $script:answers.Enqueue($answer) }
        (& $script:identity -Pull).Id | Should -BeExactly $script:imageId
        @($script:engineCalls) | Should -Be @($script:inspectCall, 'pull repo/image:tag 1800', $script:inspectCall)
    }

    It 'pulls nothing when the image is already there' {
        $script:answers.Enqueue($script:found)
        $null = & $script:identity -Pull
        @($script:engineCalls) | Should -Be @($script:inspectCall)
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a failed pull'; Answers = @(@{ Outcome = 'Failed'; Lines = @() }, @{ Outcome = 'Failed'; Lines = @() }); Expected = 'ContainerScriptsTestsImagePullFailed: repo/image:tag' }
        @{ Name = 'an image still missing after the pull'; Answers = @(@{ Outcome = 'Failed'; Lines = @() }, @{ Outcome = 'Success'; Lines = @() }, @{ Outcome = 'Failed'; Lines = @() }); Expected = 'ContainerScriptsTestsImageMissing: repo/image:tag' }
        @{ Name = 'a short identity'; Answers = @(@{ Outcome = 'Success'; Lines = @('abc linux amd64') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
        @{ Name = 'a Windows image'; Answers = @(@{ Outcome = 'Success'; Lines = @(('b' * 64) + ' windows amd64') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
        @{ Name = 'an operating system in another case'; Answers = @(@{ Outcome = 'Success'; Lines = @(('b' * 64) + ' Linux amd64') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
        @{ Name = 'a missing field'; Answers = @(@{ Outcome = 'Success'; Lines = @(('b' * 64) + ' linux') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
        @{ Name = 'an extra field'; Answers = @(@{ Outcome = 'Success'; Lines = @(('b' * 64) + ' linux amd64 v8') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
        @{ Name = 'an uppercase digest'; Answers = @(@{ Outcome = 'Success'; Lines = @(('B' * 64) + ' linux amd64') }); Expected = 'ContainerScriptsTestsImageIdentityInvalid' }
    ) {
        foreach ($answer in $Answers) { $script:answers.Enqueue($answer) }
        { & $script:identity -Pull } | Should -Throw $Expected
    }
}

Describe 'New-QuietContainerScriptsTestsStage' {
    It 'snapshots the HEAD tree of a clean checkout with the pinned tool archives only' {
        $root = New-GitFixture
        $stage = [IO.Path]::Combine($TestDrive, 'stage-clean')
        $result = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -Confirm:$false
        $headTree = (& git -C $root rev-parse 'HEAD^{tree}').Trim()
        $result.HeadTree | Should -BeExactly $headTree
        $result.Snapshot | Should -BeExactly $headTree
        $result.Dirty | Should -BeFalse
        $result.ToolArchives | Should -Be 1
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, '.cache', 'test-tools', 'Pester', 'Pester.6.3.0.nupkg')) | Should -BeExactly 'archive'
        Test-Path -LiteralPath ([IO.Path]::Combine($stage, '.cache', 'test-tools', 'Pester', 'Pester.psd1')) | Should -BeFalse
        Test-Path -LiteralPath ([IO.Path]::Combine($stage, 'snapshot.index')) | Should -BeFalse
        Read-TarText ([IO.Path]::Combine($stage, 'source.tar')) 'tracked.txt' | Should -BeExactly "one`ntwo`n"
    }

    It 'stages a shared build archive beside the snapshot and names the HEAD commit it must match' {
        $root = New-GitFixture
        $builds = [IO.Path]::Combine($TestDrive, 'ci-build-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, 'build.zip')) -Text 'zip'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, 'receipt.json')) -Text '{"Revision":"r"}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, 'other.txt')) -Text 'left out'
        $stage = [IO.Path]::Combine($TestDrive, 'stage-build')
        $result = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -BuildArtifactDirectory $builds -Confirm:$false
        $result.Revision | Should -BeExactly (& git -C $root rev-parse HEAD).Trim()
        $result.Snapshot | Should -BeExactly (& git -C $root rev-parse 'HEAD^{tree}').Trim() -Because 'the archive is not part of the snapshot'
        $staged = [IO.Path]::Combine($stage, 'artifacts', 'ci-build')
        @(Get-ChildItem -LiteralPath $staged -File -Name | Sort-Object) -join ',' | Should -BeExactly 'build.zip,receipt.json'
        [IO.File]::ReadAllText([IO.Path]::Combine($staged, 'build.zip')) | Should -BeExactly 'zip'
        [IO.File]::ReadAllText([IO.Path]::Combine($staged, 'receipt.json')) | Should -BeExactly '{"Revision":"r"}'
        $plain = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'stage-plain')) -Confirm:$false
        $plain.Revision | Should -BeNullOrEmpty
        Test-Path -LiteralPath ([IO.Path]::Combine($TestDrive, 'stage-plain', 'artifacts')) | Should -BeFalse
    }

    It 'refuses a shared build without its <Missing> before writing the stage' -ForEach @(
        @{ Missing = 'build.zip'; Present = 'receipt.json' }
        @{ Missing = 'receipt.json'; Present = 'build.zip' }
    ) {
        $root = New-GitFixture
        $builds = [IO.Path]::Combine($TestDrive, 'partial-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, $Present)) -Text 'present'
        $stage = [IO.Path]::Combine($TestDrive, 'stage-partial-' + [guid]::NewGuid().ToString('N'))
        { New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -BuildArtifactDirectory $builds -Confirm:$false } | Should -Throw ('ContainerScriptsTestsBuildArtifactMissing: ' + $Missing)
        Test-Path -LiteralPath $stage | Should -BeFalse
    }

    It 'refuses a shared build when the HEAD commit cannot be read' {
        $root = New-GitFixture
        $builds = [IO.Path]::Combine($TestDrive, 'head-' + [guid]::NewGuid().ToString('N'))
        foreach ($name in 'build.zip', 'receipt.json') { $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, $name)) -Text $name }
        $script:realProcess = & $script:library { Get-Command Invoke-QuietContainerScriptsTestsProcess -CommandType Function }
        $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                if ($Arguments -ceq 'HEAD') { return [pscustomobject]@{ Outcome = 'Failed'; Lines = @() } }
                & $script:realProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds } }
        Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            { New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'stage-head')) -BuildArtifactDirectory $builds -Confirm:$false } | Should -Throw 'ContainerScriptsTestsSnapshotFailed'
        }
    }

    It 'keeps a tracked file that an ignore rule also matches, and builds the snapshot without a checkout index' {
        $root = New-GitFixture
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.cache', 'kept.lock')) -Text "kept`n"
        & git -C $root add -f -- .cache/kept.lock
        & git -C $root -c user.name=Fixture -c user.email=fixture@quietly.invalid commit -qm kept
        $withIndex = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'stage-kept')) -Confirm:$false
        Read-TarText ([IO.Path]::Combine($TestDrive, 'stage-kept', 'source.tar')) '.cache/kept.lock' | Should -BeExactly "kept`n"
        $withIndex.Dirty | Should -BeFalse
        Remove-Item -LiteralPath ([IO.Path]::Combine($root, '.git', 'index'))
        # Stop turns any error record into a failure: a missing index is no error.
        $withoutIndex = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'stage-no-index')) -Confirm:$false -ErrorAction Stop
        Read-TarText ([IO.Path]::Combine($TestDrive, 'stage-no-index', 'source.tar')) 'tracked.txt' | Should -BeExactly "one`ntwo`n"
        Read-TarText ([IO.Path]::Combine($TestDrive, 'stage-no-index', 'source.tar')) '.cache/kept.lock' | Should -BeNullOrEmpty
        $withoutIndex.Dirty | Should -BeTrue
    }

    It 'snapshots changed and new files with LF endings, leaves ignored files out and the checkout untouched' {
        $root = New-GitFixture
        [IO.File]::WriteAllText([IO.Path]::Combine($root, 'tracked.txt'), "changed`r`nline`r`n")
        [IO.File]::WriteAllText([IO.Path]::Combine($root, 'new.txt'), "fresh`r`n")
        $statusBefore = @(& git -C $root status --porcelain) -join '|'
        $previousIndex = $env:GIT_INDEX_FILE
        $stage = [IO.Path]::Combine($TestDrive, 'stage-dirty')
        $result = New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -Confirm:$false
        $result.Dirty | Should -BeTrue
        $result.Snapshot | Should -Not -BeExactly $result.HeadTree
        $archive = [IO.Path]::Combine($stage, 'source.tar')
        Read-TarText $archive 'tracked.txt' | Should -BeExactly "changed`nline`n"
        Read-TarText $archive 'new.txt' | Should -BeExactly "fresh`n"
        Read-TarText $archive '.cache/test-tools/Pester/Pester.6.3.0.nupkg' | Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($root, 'tracked.txt')) | Should -BeExactly "changed`r`nline`r`n"
        @(& git -C $root status --porcelain) -join '|' | Should -BeExactly $statusBefore
        @(& git -C $root diff --cached --name-only).Count | Should -Be 0
        @(& git -C $root stash list).Count | Should -Be 0
        $env:GIT_INDEX_FILE | Should -Be $previousIndex
    }

    It 'keeps the object ID that Git prints next to a warning' {
        $root = New-GitFixture
        $script:realProcess = & $script:library { Get-Command Invoke-QuietContainerScriptsTestsProcess -CommandType Function }
        $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                $record = & $script:realProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds
                if ($Arguments -contains 'write-tree') { $record.Lines = @("warning: in the working copy of 'tracked.txt', CRLF will be replaced by LF") + $record.Lines }
                $record } }
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'stage-warning')) -Confirm:$false
        }
        $result.Snapshot | Should -BeExactly $result.HeadTree
    }

    It 'reads the index path that Git prints after a warning' {
        $root = New-GitFixture
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.cache', 'kept.lock')) -Text "kept`n"
        & git -C $root add -f -- .cache/kept.lock
        & git -C $root -c user.name=Fixture -c user.email=fixture@quietly.invalid commit -qm kept
        $script:realProcess = & $script:library { Get-Command Invoke-QuietContainerScriptsTestsProcess -CommandType Function }
        $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                $record = & $script:realProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds
                if ($Arguments -contains '--git-path') { $record.Lines = @('warning: unusual configuration') + $record.Lines }
                $record } }
        $stage = [IO.Path]::Combine($TestDrive, 'stage-index-warning')
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -Confirm:$false
        }
        Read-TarText ([IO.Path]::Combine($stage, 'source.tar')) '.cache/kept.lock' | Should -BeExactly "kept`n" -Because 'the snapshot starts from the checkout index'
        $result.Dirty | Should -BeFalse
    }

    It 'bounds every Git command of the snapshot' {
        $root = New-GitFixture
        $builds = [IO.Path]::Combine($TestDrive, 'bounded-' + [guid]::NewGuid().ToString('N'))
        foreach ($name in 'build.zip', 'receipt.json') { $null = New-QuietTestFile -Path ([IO.Path]::Combine($builds, $name)) -Text $name }
        $script:gitCalls = [Collections.Generic.List[string]]::new()
        $script:realProcess = & $script:library { Get-Command Invoke-QuietContainerScriptsTestsProcess -CommandType Function }
        $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                $script:gitCalls.Add($FilePath + ' ' + ($Arguments -join ' ') + ' timeout=' + $TimeoutSeconds)
                & $script:realProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds } }
        $stage = [IO.Path]::Combine($TestDrive, 'stage-bounded')
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -BuildArtifactDirectory $builds -Confirm:$false
        }
        @($script:gitCalls) | Should -BeExactly @(
            'git rev-parse HEAD^{tree} timeout=30'
            'git rev-parse HEAD timeout=30'
            'git rev-parse --path-format=absolute --git-path index timeout=30'
            'git add -A timeout=300'
            'git write-tree timeout=60'
            ('git -c core.autocrlf=false archive --format=tar -o ' + [IO.Path]::Combine($stage, 'source.tar') + ' ' + $result.Snapshot + ' timeout=300')
        )
    }

    It 'refuses a checkout without pinned test tools' {
        $root = New-GitFixture -NoTools
        # Stop turns any error record into a failure: a checkout without the tools directory raises this refusal alone.
        { New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'no-tools')) -Confirm:$false -ErrorAction Stop } | Should -Throw 'ContainerScriptsTestToolsMissing'
    }

    It 'refuses a directory that is not a Git checkout' {
        $root = [IO.Path]::Combine($TestDrive, 'plain')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.cache', 'test-tools', 'Pester', 'Pester.nupkg')) -Text 'archive'
        # The test drive can sit inside a checkout: stop Git from finding it above the fixture.
        $ceiling = $env:GIT_CEILING_DIRECTORIES
        $env:GIT_CEILING_DIRECTORIES = $TestDrive
        try {
            { New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination ([IO.Path]::Combine($TestDrive, 'plain-stage')) -Confirm:$false } | Should -Throw 'ContainerScriptsTestsSnapshotFailed'
        } finally { $env:GIT_CEILING_DIRECTORIES = $ceiling }
    }

    It 'refuses <Name> and restores the index variable' -ForEach @(
        @{ Name = 'an unreadable HEAD tree'; Case = 'HEAD^{tree}' }
        @{ Name = 'a HEAD tree in upper case'; Case = 'uppercase' }
        @{ Name = 'an unknown index path'; Case = '--git-path' }
        @{ Name = 'an empty index path'; Case = 'empty-path' }
        @{ Name = 'a failed add'; Case = 'add' }
        @{ Name = 'a failed write-tree'; Case = 'write-tree' }
        @{ Name = 'a malformed tree'; Case = 'malformed' }
        @{ Name = 'two trees'; Case = 'twice' }
        @{ Name = 'a failed archive'; Case = 'archive' }
    ) {
        $root = New-GitFixture
        $script:gitCase = $Case
        $script:realProcess = & $script:library { Get-Command Invoke-QuietContainerScriptsTestsProcess -CommandType Function }
        $doubles = @{ 'Invoke-QuietContainerScriptsTestsProcess' = { param($FilePath, [string[]]$Arguments, $WorkingDirectory, $TimeoutSeconds)
                $verb = @($Arguments | Where-Object { $_ -in @('HEAD^{tree}', '--git-path', 'add', 'write-tree', 'archive') })[0]
                if ($verb -eq '--git-path' -and $script:gitCase -eq 'empty-path') { return [pscustomobject]@{ Outcome = 'Success'; Lines = @() } }
                if ($verb -eq $script:gitCase) { return [pscustomobject]@{ Outcome = 'Failed'; Lines = @() } }
                if ($verb -eq 'HEAD^{tree}' -and $script:gitCase -eq 'uppercase') { return [pscustomobject]@{ Outcome = 'Success'; Lines = @('A' * 40) } }
                if ($verb -eq 'write-tree' -and $script:gitCase -eq 'malformed') { return [pscustomobject]@{ Outcome = 'Success'; Lines = @('not-a-tree') } }
                if ($verb -eq 'write-tree' -and $script:gitCase -eq 'twice') { return [pscustomobject]@{ Outcome = 'Success'; Lines = @(('c' * 40), ('d' * 40)) } }
                & $script:realProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $WorkingDirectory -TimeoutSeconds $TimeoutSeconds } }
        $previousIndex = $env:GIT_INDEX_FILE
        $stage = [IO.Path]::Combine($TestDrive, 'failed-' + $Case)
        Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            { New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -Confirm:$false } | Should -Throw 'ContainerScriptsTestsSnapshotFailed'
        }
        $env:GIT_INDEX_FILE | Should -Be $previousIndex
        Test-Path -LiteralPath ([IO.Path]::Combine($stage, 'snapshot.index')) | Should -BeFalse
    }

    It 'writes nothing under -WhatIf' {
        $root = New-GitFixture
        $stage = [IO.Path]::Combine($TestDrive, 'stage-whatif')
        New-QuietContainerScriptsTestsStage -WorkspaceRoot $root -Destination $stage -WhatIf | Should -BeNullOrEmpty
        Test-Path -LiteralPath $stage | Should -BeFalse
    }
}

Describe 'Read-QuietContainerScriptsTestsReport' {
    It 'reads the state, counters and coverage of a guest report' {
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'report', 'report.json')) -Text '{"State":"Failed","Passed":5,"Failed":1,"Skipped":2,"Partial":true,"Seed":9,"Coverage":{"Percent":98.5,"Target":100,"Met":false,"Missed":["x"]}}'
        $report = Read-QuietContainerScriptsTestsReport -Path $path
        $report.State | Should -BeExactly 'Failed'
        $report.Error | Should -BeNullOrEmpty
        $report.Passed | Should -Be 5
        $report.Failed | Should -Be 1
        $report.Skipped | Should -Be 2
        $report.Partial | Should -BeTrue
        $report.Seed | Should -Be 9
        $report.Coverage.Percent | Should -Be 98.5
        $report.Coverage.Target | Should -Be 100
        $report.Coverage.Met | Should -BeFalse
        $report.Coverage.PSObject.Properties.Name | Should -Not -Contain 'Missed'
    }

    It 'reads a report without coverage' {
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'plain-report', 'report.json')) -Text '{"State":"Success","Passed":1,"Failed":0,"Coverage":null}'
        $report = Read-QuietContainerScriptsTestsReport -Path $path
        $report.State | Should -BeExactly 'Success'
        $report.Coverage | Should -BeNullOrEmpty
    }

    It 'reads a null report as empty, without an error' {
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'null-report', 'report.json')) -Text 'null'
        $output = @(Read-QuietContainerScriptsTestsReport -Path $path 2>&1)
        @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty
        $output[0].State | Should -BeNullOrEmpty
        $output[0].Passed | Should -BeNullOrEmpty
        $output[0].Coverage | Should -BeNullOrEmpty
    }

    It 'turns a missing report into a crash' {
        $report = Read-QuietContainerScriptsTestsReport -Path ([IO.Path]::Combine($TestDrive, 'absent', 'report.json'))
        $report.State | Should -BeExactly 'Crash'
        $report.Error | Should -BeExactly 'ContainerScriptsTestsReportMissing'
        $report.Passed | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-QuietContainerScriptsTests' {
    It 'runs every step in one owned container, returns the guest report and removes the container' {
        $outcome = Invoke-Run -Options @{ Coverage = $true; Seed = 5 }
        $result = $outcome.Result
        $result.State | Should -BeExactly 'Success'
        $result.Error | Should -BeNullOrEmpty
        $result.Engine | Should -BeExactly 'podman'
        $result.Image.Id | Should -BeExactly $script:imageId
        $result.Source.Dirty | Should -BeTrue
        $result.Report.Passed | Should -Be 3
        $result.Report.Coverage.Met | Should -BeTrue
        $result.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
        $result.Partial | Should -BeFalse
        $result.Coverage | Should -BeTrue
        $result.SharedBuild | Should -BeFalse
        $script:stageBuild | Should -BeExactly 'unbound' -Because 'without a shared build the stage holds no build archive'
        $result.Container | Should -Match '\Aquietly-scripts-[a-f0-9]{12}\z'
        @($result.Steps.Name) -join ',' | Should -BeExactly 'Create,Copy source,Start,Prepare,Test tools,Resources,Build,Tests,Export report,Copy report'
        $name = $result.Container
        $calls = $outcome.Calls
        $owner = [regex]::Match($calls[2], 'quietly\.owner=([a-f0-9]{32}) ').Groups[1].Value
        $name | Should -BeExactly ('quietly-scripts-' + $owner.Substring(0, 12)) -Because 'the name starts the owner label'
        $calls[0] | Should -BeExactly 'identity mcr.microsoft.com/dotnet/sdk:11.0.100-alpine3.24 False'
        $calls[1] | Should -BeExactly 'stage'
        $calls[2] | Should -BeLike ('podman create --pull=never --name ' + $name + ' --label org.frenchexdev.quietly.owner=* --init --entrypoint sleep ' + $script:imageId + ' infinity timeout=60 stream=False')
        $calls[3] | Should -BeExactly ('podman cp ' + ([IO.Path]::Combine($outcome.Run, 'stage')).Replace('\', '/') + '/. ' + $name + ':/workspace timeout=600 stream=False')
        $calls[4] | Should -BeExactly ('podman start ' + $name + ' timeout=60 stream=False')
        $calls[5] | Should -BeExactly ('podman exec ' + $name + ' sh -c ' + (Get-QuietContainerScriptsTestsPrepareCommand) + ' timeout=300 stream=False')
        $calls[6] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -File scripts/Initialize-TestTools.ps1 -Offline timeout=300 stream=False')
        $calls[7] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -File scripts/Initialize-Workspace.ps1 -Restore timeout=900 stream=False')
        $calls[8] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -File scripts/Build-Workspace.ps1 -Suite Git timeout=1800 stream=True')
        $calls[9] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -Command & ''/workspace/scripts/Invoke-ScriptsTests.ps1'' -Headless -Offline -Location host -Kind All -RunDirectory ''/workspace/artifacts/container-scripts-tests'' -TimeoutSeconds 3600 -Seed 5 -Coverage timeout=4200 stream=True')
        $calls[10] | Should -BeExactly ('podman exec ' + $name + ' sh -c tr -d ''' + '\n' + ''' < /workspace/artifacts/container-scripts-tests/status.json timeout=30 stream=False') -Because 'the first line the tests stream reads the guest status'
        $calls[11] | Should -BeExactly ('podman exec ' + $name + ' sh -c set -eu; mkdir -p /workspace/artifacts/container-scripts-export; cd /workspace/artifacts/container-scripts-tests; find . -path ./tmp -prune -o -type f -print | tar -cf - -T - | tar -C /workspace/artifacts/container-scripts-export -xf - timeout=120 stream=False')
        $calls[12] | Should -BeExactly ('podman cp ' + $name + ':/workspace/artifacts/container-scripts-export ' + [IO.Path]::Combine($outcome.Run, 'guest') + ' timeout=600 stream=False')
        $calls[13] | Should -BeExactly ('podman rm --force ' + $name + ' timeout=60 stream=False')
        $calls.Count | Should -Be 14 -Because 'the second streamed line comes within two seconds of the first, so the guest status is read once'
        Test-Path -LiteralPath ([IO.Path]::Combine($outcome.Run, 'stage')) | Should -BeFalse
        Test-Path -LiteralPath ([IO.Path]::Combine($outcome.Run, 'guest', 'report.json')) | Should -BeTrue
        $script:stageConfirm | Should -BeTrue
        @($script:hostLines)[0] | Should -BeExactly 'Container step: Create'
        $result.StartedUtc | Should -Match '\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}\+00:00\z'
        $result.FinishedUtc | Should -Match '\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}\+00:00\z'
        $saved = Get-Content -LiteralPath ([IO.Path]::Combine($outcome.Run, 'summary.json')) -Raw | ConvertFrom-Json
        $saved.State | Should -BeExactly 'Success'
        $saved.Image.Id | Should -BeExactly $script:imageId
        $saved.Report.Coverage.Percent | Should -Be 100
        $saved.FinishedUtc | Should -Not -BeNullOrEmpty
        @($saved.Steps).Count | Should -Be 10
        # The monitor's status: each step, then the guest's counts while the tests run, then the run's end.
        $seen = $outcome.Statuses
        $seen[0].Case | Should -BeExactly 'Container step: Image'
        $seen[0].State | Should -BeExactly 'Running'
        $seen[0].Project | Should -BeExactly 'Quietly.Scripts.Tests'
        $seen[0].Task | Should -BeExactly 'Script tests (All) in a container'
        $seen[0].Workspace | Should -BeExactly ([IO.Path]::Combine($TestDrive, 'workspace'))
        $seen[0].ProjectDirectory | Should -BeExactly '/workspace/artifacts/container-scripts-tests'
        $seen[0].Platform | Should -BeExactly 'linux container (podman)'
        $seen[0].StartedUtc | Should -BeExactly $result.StartedUtc
        $seen[0].ProcessId | Should -Be $PID
        $seen[0].ContainerId | Should -BeExactly $name
        $seen[0].Passed, $seen[0].Failed, $seen[0].Expected, $seen[0].Error, $seen[0].FinishedUtc | Should -Be @($null, $null, $null, $null, $null)
        $seen[0].ExpectedPartial | Should -BeTrue
        $seen[2].Case | Should -BeExactly 'Container step: Create'
        $seen[9].Case | Should -BeExactly 'Container step: Tests'
        $seen[10].Case | Should -BeExactly 'Container step: Tests' -Because 'the guest status is read once the first line arrived'
        $seen[11].Case, $seen[11].Passed, $seen[11].Failed, $seen[11].Expected, $seen[11].ExpectedPartial | Should -Be @('Container step: Export report', 2, 0, 9, $false) -Because 'the next step keeps the guest counts'
        $script:streamed.Case | Should -BeExactly '2/9 test(s) run' -Because 'while the tests run, the status shows the guest''s own Case'
        $final = $outcome.Status
        $final.State, $final.Case, $final.Passed, $final.Failed, $final.Expected | Should -Be @('Success', 'Container: Success', 3, 0, 9) -Because 'the end takes the counts of the guest report'
        $final.FinishedUtc | Should -BeExactly $result.FinishedUtc
        $seen[0].Counters | Should -BeNullOrEmpty -Because 'the columns come from the guest'
        @($script:streamed.Counters.PSObject.Properties.Value) | Should -Be @(2, 0, 0, 1, '0/5')
        @($final.Counters.PSObject.Properties.Value) | Should -Be @(3, 0, 1, 1, '0/5') -Because 'the guest columns end with its report counts'
        $final.Error | Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($outcome.Run, 'worker.stdout.log')) | Should -BeExactly "first`nsecond`nfirst`nsecond`n" -Because 'the build and the tests append each streamed line'
        $script:monitors.Count | Should -Be 0 -Because 'only -Monitor opens the monitor'
    }

    It 'opens the monitor on its run directory once the status exists, with -Monitor' {
        $outcome = Invoke-Run -Options @{ Monitor = $true }
        $script:monitors.Count | Should -Be 1
        $script:monitors[0].RunDirectory | Should -BeExactly $outcome.Run
        $script:monitors[0].Status.State | Should -BeExactly 'Running'
        $outcome.Result.State | Should -BeExactly 'Success'
    }

    It 'keeps the step in the status when the guest status <Name>' -ForEach @(
        @{ Name = 'cannot be read'; Fail = @('status'); Status = '{"Case":"read"}' }
        @{ Name = 'is being rewritten'; Fail = @(); Status = '{"Passed":' }
        @{ Name = 'is still empty'; Fail = @(); Status = '' }
    ) {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:fail = $Fail; $script:guestStatus = $Status; $script:statusPath = [IO.Path]::Combine($run, 'status.json')
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action { Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false }
        $result.State | Should -BeExactly 'Success'
        $script:streamed.Case | Should -BeExactly 'Container step: Tests' -Because 'a status that cannot be read, or holds nothing, changes no field'
        $script:streamed.Counters | Should -BeNullOrEmpty
        $exported = @($script:statuses)[11]
        $exported.Case, $exported.Passed, $exported.Expected | Should -Be @('Container step: Export report', $null, $null)
    }

    It 'reads the guest status again once it is due' {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:sinceRead = [Collections.Generic.List[double]]::new()
        $doubles['Test-QuietContainerScriptsTestsStatusDue'] = { param($SecondsSinceRead) $script:sinceRead.Add($SecondsSinceRead); $true }
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action { Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false }
        $result.State | Should -BeExactly 'Success'
        @($script:calls | Where-Object { $_ -like '*tr -d*' }).Count | Should -Be 2 -Because 'each of the two streamed lines finds the status due'
        $script:sinceRead.Count | Should -Be 2
        $script:sinceRead[0] | Should -Be ([double]::PositiveInfinity) -Because 'nothing was read before the first line'
        $script:sinceRead[1] | Should -BeLessThan 60
        $script:sinceRead[1] | Should -BeGreaterOrEqual 0
    }

    It 'reads the guest status again after <Seconds> second(s): <Expected>' -ForEach @(
        @{ Seconds = 0; Expected = $false }
        @{ Seconds = 1.999; Expected = $false }
        @{ Seconds = 2; Expected = $true }
        @{ Seconds = [double]::PositiveInfinity; Expected = $true }
    ) {
        & $script:library { param($Value) Test-QuietContainerScriptsTestsStatusDue -SecondsSinceRead $Value } $Seconds | Should -BeExactly $Expected
    }

    It 'stages coverage groups in the guest and forwards only the guest path' {
        $plan = [IO.Path]::Combine($TestDrive, 'local-coverage.json')
        $null = New-QuietTestFile -Path $plan -Text '{"Groups":[]}'
        $run = Invoke-Run -Options @{ Coverage = $true; CoveragePlan = $plan }
        $run.Result.State | Should -BeExactly 'Success'
        ($run.Calls -join ' ') | Should -Match "-Coverage -CoveragePlan '/workspace/artifacts/coverage-plan.json'"
        ($run.Calls -join ' ') | Should -Not -Match 'local-coverage'
        # The stage is copied to /workspace, so the guest finds the plan at the path it was given.
        @($script:staged.Keys) | Should -BeExactly @('artifacts/coverage-plan.json')
        $script:staged['artifacts/coverage-plan.json'] | Should -BeExactly ([IO.File]::ReadAllText($plan))
    }

    It 'stages no coverage plan when the run has none' {
        $run = Invoke-Run -Options @{ Coverage = $true }
        $run.Result.State | Should -BeExactly 'Success'
        $script:staged.Count | Should -Be 0
        ($run.Calls -join ' ') | Should -Not -Match 'CoveragePlan'
    }

    It 'forwards an image, a pull, a partial selection and skips the build on request' {
        $outcome = Invoke-Run -Options @{ Image = 'local/sdk:x'; Pull = $true; Kind = 'Unit'; Path = @('unit/lib/A.Tests.ps1'); SkipBuild = $true; TimeoutSeconds = 100 }
        $outcome.Result.State | Should -BeExactly 'Success'
        $outcome.Result.Partial | Should -BeTrue
        $outcome.Result.Kind | Should -BeExactly 'Unit'
        $outcome.Calls[0] | Should -BeExactly 'identity local/sdk:x True'
        @($outcome.Result.Steps.Name) | Should -Not -Contain 'Build'
        @($outcome.Result.Steps.Name) | Should -Not -Contain 'Resources'
        @($outcome.Calls | Where-Object { $_ -like '*Invoke-ScriptsTests.ps1*' }) | Should -BeLike "*-Kind Unit * -TimeoutSeconds 100 -Path 'unit/lib/A.Tests.ps1' timeout=700 stream=True"
    }

    It 'installs and verifies a shared build in the guest instead of compiling it' {
        $builds = [IO.Path]::Combine($TestDrive, 'shared-build')
        Push-Location -LiteralPath $TestDrive
        try { $outcome = Invoke-Run -Options @{ BuildArtifactDirectory = 'shared-build' } } finally { Pop-Location }
        $result = $outcome.Result
        $result.State | Should -BeExactly 'Success'
        $result.SharedBuild | Should -BeTrue
        $script:stageBuild | Should -BeExactly $builds -Because 'the stage receives the archive directory resolved from the current location'
        @($result.Steps.Name) -join ',' | Should -BeExactly 'Create,Copy source,Start,Prepare,Test tools,Resources,Install build,Verify build,Tests,Export report,Copy report'
        $name = $result.Container
        $outcome.Calls[8] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -File scripts/Sync-CiBuildArtifact.ps1 -Mode Import -Revision ' + ('c' * 40) + ' timeout=600 stream=False')
        $outcome.Calls[9] | Should -BeExactly ('podman exec --user runner --env HOME=/home/runner -w /workspace ' + $name + ' pwsh -NoProfile -File scripts/Build-Workspace.ps1 -Suite Git -RequireVerifiedBuild timeout=1800 stream=True')
        @($outcome.Calls | Where-Object { $_ -like '*Build-Workspace.ps1 -Suite Git timeout=*' }).Count | Should -Be 0 -Because 'the guest compiles nothing'
        (Get-Content -LiteralPath ([IO.Path]::Combine($outcome.Run, 'summary.json')) -Raw | ConvertFrom-Json).SharedBuild | Should -BeTrue
    }

    It 'stops at <Name> of a shared build with <Expected> and still removes the container' -ForEach @(
        @{ Name = 'the installation'; Fail = 'Import'; Expected = 'ContainerScriptsTestsBuildInstallFailed'; Steps = 'Create,Copy source,Start,Prepare,Test tools,Resources,Install build' }
        @{ Name = 'the verification'; Fail = '-RequireVerifiedBuild'; Expected = 'ContainerScriptsTestsBuildFailed'; Steps = 'Create,Copy source,Start,Prepare,Test tools,Resources,Install build,Verify build' }
    ) {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:fail = @($Fail)
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -BuildArtifactDirectory ([IO.Path]::Combine($TestDrive, 'shared-build')) -Confirm:$false
        }
        $result.State | Should -BeExactly 'Crash'
        $result.Error | Should -BeExactly $Expected
        @($result.Steps.Name) -join ',' | Should -BeExactly $Steps
        $result.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
    }

    It 'refuses a shared build with -SkipBuild before creating anything' {
        $run = [IO.Path]::Combine($TestDrive, 'conflict-run')
        $doubles = New-EngineDouble
        Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            { Invoke-QuietContainerScriptsTests -WorkspaceRoot $TestDrive -Image 'x' -RunDirectory $run -SkipBuild -BuildArtifactDirectory $TestDrive -Confirm:$false } | Should -Throw 'ContainerScriptsTestsSkipBuildWithSharedBuild'
        }
        Test-Path -LiteralPath $run | Should -BeFalse
        $script:calls.Count | Should -Be 0
    }

    It 'stops at <Name> with <Expected> and still removes the container' -ForEach @(
        @{ Name = 'the copy of the source'; Fail = 'cp'; Expected = 'ContainerScriptsTestsCopyFailed'; Steps = 'Create,Copy source' }
        @{ Name = 'the start'; Fail = 'start'; Expected = 'ContainerScriptsTestsStartFailed'; Steps = 'Create,Copy source,Start' }
        @{ Name = 'the preparation'; Fail = 'sh'; Expected = 'ContainerScriptsTestsPrepareFailed'; Steps = 'Create,Copy source,Start,Prepare' }
        @{ Name = 'the test tools'; Fail = '-Offline'; Expected = 'ContainerScriptsTestsToolsFailed'; Steps = 'Create,Copy source,Start,Prepare,Test tools' }
        @{ Name = 'the resources'; Fail = '-Restore'; Expected = 'ContainerScriptsTestsResourcesFailed'; Steps = 'Create,Copy source,Start,Prepare,Test tools,Resources' }
        @{ Name = 'the build'; Fail = 'Git'; Expected = 'ContainerScriptsTestsBuildFailed'; Steps = 'Create,Copy source,Start,Prepare,Test tools,Resources,Build' }
    ) {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:fail = @($Fail)
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false
        }
        $result.State | Should -BeExactly 'Crash'
        $result.Error | Should -BeExactly $Expected
        @($result.Steps.Name) -join ',' | Should -BeExactly $Steps
        $result.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
        @($script:calls)[-1] | Should -BeLike 'podman rm --force *'
        Test-Path -LiteralPath ([IO.Path]::Combine($run, 'stage')) | Should -BeFalse
    }

    It 'crashes without a container when <Name>' -ForEach @(
        @{ Name = 'the image is missing'; Fail = 'identity'; Expected = 'ContainerScriptsTestsImageMissing: *'; Stage = $false }
        @{ Name = 'the container cannot be created'; Fail = 'create'; Expected = 'ContainerScriptsTestsCreateFailed'; Stage = $true }
    ) {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:fail = @($Fail)
        # Stop turns any error record into a failure: without a stage there is nothing to remove, and no error.
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false -ErrorAction Stop
        }
        $result.State | Should -BeExactly 'Crash'
        $result.Error | Should -BeLike $Expected
        $result.Cleanup | Should -BeExactly 'NotCreated'
        @($script:calls | Where-Object { $_ -like 'podman rm*' }).Count | Should -Be 0
        @($script:calls) -contains 'stage' | Should -Be $Stage
        Test-Path -LiteralPath ([IO.Path]::Combine($run, 'summary.json')) | Should -BeTrue
    }

    It 'reports failed tests as Failed and a missing guest report as a crash' {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        foreach ($case in @(@{ Report = '{"State":"Failed","Passed":1,"Failed":2}'; State = 'Failed'; Error = $null; Counts = @(1, 2) }, @{ Report = $null; State = 'Crash'; Error = 'ContainerScriptsTestsReportMissing'; Counts = @(2, 0) })) {
            $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
            $doubles = New-EngineDouble
            $script:report = $case.Report
            $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
                Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false
            }
            $result.State | Should -BeExactly $case.State
            $result.Error | Should -Be $case.Error
            $result.Cleanup | Should -BeExactly 'RemovedOwnedContainer'
            # The end keeps the guest's last counts when no report gives them.
            $final = Get-Content -LiteralPath ([IO.Path]::Combine($run, 'status.json')) -Raw | ConvertFrom-Json
            $final.State, $final.Error, $final.Case | Should -Be @($case.State, $case.Error, ('Container: ' + $case.State))
            $final.Passed, $final.Failed | Should -Be $case.Counts
        }
    }

    It 'crashes when the guest report cannot be <Name>' -ForEach @(
        @{ Name = 'exported'; Fail = 'export'; Steps = 'Tests,Export report' }
        @{ Name = 'copied back'; Fail = 'report'; Steps = 'Tests,Export report,Copy report' }
    ) {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $doubles = New-EngineDouble
        $script:fail = @($Fail)
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false
        }
        $result.State | Should -BeExactly 'Crash'
        $result.Error | Should -BeExactly 'ContainerScriptsTestsReportCopyFailed'
        @($result.Steps.Name)[7..(@($result.Steps).Count - 1)] -join ',' | Should -BeExactly $Steps
    }

    It 'fails a successful run whose container removal is unconfirmed, and keeps a crash a crash' {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        foreach ($case in @(@{ Fail = @('rm'); State = 'Failed'; Error = 'ContainerScriptsTestsCleanupFailed' }, @{ Fail = @('rm', 'start'); State = 'Crash'; Error = 'ContainerScriptsTestsStartFailed' })) {
            $run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
            $doubles = New-EngineDouble
            $script:fail = $case.Fail
            $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
                Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false
            }
            $result.State | Should -BeExactly $case.State
            $result.Error | Should -BeExactly $case.Error
            $result.Cleanup | Should -BeExactly ('Unconfirmed: ' + $result.Container)
        }
    }

    It 'creates its run directory under the report root by default' {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $doubles = New-EngineDouble
        $doubles['Get-QuietReportRoot'] = { param($WorkspaceRoot, $Category) $script:category = $Category; [IO.Path]::Combine($TestDrive, 'reports') }
        $result = Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -Confirm:$false
        }
        $script:category | Should -BeExactly 'container-scripts-tests'
        $result.RunDirectory | Should -Match ('\A' + [regex]::Escape([IO.Path]::Combine($TestDrive, 'reports')) + '[\\/]\d{8}-\d{6}-[a-f0-9]{8}\z')
        Test-Path -LiteralPath ([IO.Path]::Combine($result.RunDirectory, 'summary.json')) | Should -BeTrue
    }

    It 'refuses an existing run directory before any container effect' {
        $run = [IO.Path]::Combine($TestDrive, 'existing-run')
        [void][IO.Directory]::CreateDirectory($run)
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $doubles = New-EngineDouble
        Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            { Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -Confirm:$false } | Should -Throw 'ContainerScriptsTestsRunExists'
        }
        $script:calls.Count | Should -Be 0
    }

    It 'refuses an invalid selection before creating anything' {
        $run = [IO.Path]::Combine($TestDrive, 'invalid-run')
        { Invoke-QuietContainerScriptsTests -WorkspaceRoot $TestDrive -Image 'x' -RunDirectory $run -Path @('../x') -Confirm:$false } | Should -Throw 'ContainerScriptsTestsPathInvalid'
        Test-Path -LiteralPath $run | Should -BeFalse
    }

    It 'does nothing under -WhatIf' {
        $workspace = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'global.json')) -Text '{"sdk":{"version":"11.0.100"}}'
        $run = [IO.Path]::Combine($TestDrive, 'whatif-run')
        $doubles = New-EngineDouble
        Use-QuietTestFunctionDouble -Module $script:library -Doubles $doubles -Action {
            Invoke-QuietContainerScriptsTests -WorkspaceRoot $workspace -RunDirectory $run -WhatIf | Should -BeNullOrEmpty
        }
        Test-Path -LiteralPath $run | Should -BeFalse
        $script:calls.Count | Should -Be 0
    }
}
