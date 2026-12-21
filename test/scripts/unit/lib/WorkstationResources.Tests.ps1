#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name WorkstationResources
    function New-WorkstationRunFixture([string]$Name = 'run-1') {
        $workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'workspace')
        $run = [IO.Path]::Combine([IO.Path]::GetDirectoryName($workspace), 'reports', $Name)
        $null = [IO.Directory]::CreateDirectory($workspace)
        $null = [IO.Directory]::CreateDirectory($run)
        [pscustomobject]@{ Workspace = $workspace; Run = $run; Receipt = [IO.Path]::Combine($run, 'ownership.json') }
    }
    function Read-WorkstationReceipt([string]$Path) {
        Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -DateKind String
    }
    function Write-WorkstationReceiptFixture([string]$Path, $Receipt) {
        [IO.File]::WriteAllText($Path, ($Receipt | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    }
    $script:missingProcessId = [int]::MaxValue
}

Describe 'Workstation run receipts' {
    It 'registers the current worker and writes an LF receipt atomically' {
        $fixture = New-WorkstationRunFixture
        $identity = [pscustomobject]@{ Hostname = 'podman-host'; GraphRoot = '/var/lib/containers' }
        $receipt = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity $identity
        $receipt.RunId | Should -BeExactly 'run-1'
        $receipt.State | Should -BeExactly 'Running'
        $receipt.Owner.ProcessId | Should -Be $PID
        $receipt.Owner.Host | Should -BeExactly ([Environment]::MachineName)
        $bytes = [IO.File]::ReadAllBytes($fixture.Receipt)
        $bytes[0] | Should -Be ([byte][char]'{')
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        $text | Should -Not -Match "`r"
        $text | Should -Match '\A\{\n  "'
        $text | Should -Match '\n\}\n\z'
        $receipt.CreatedUtc | Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        $receipt.Owner.ProcessStartedUtc | Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z\z'
        @(Get-ChildItem -LiteralPath $fixture.Run | Where-Object Name -cne 'ownership.json').Count | Should -Be 0
        $saved = Read-WorkstationReceipt $fixture.Receipt
        $saved.Directory | Should -BeExactly ([IO.Path]::GetFullPath($fixture.Run))
        $saved.PodmanIdentity.GraphRoot | Should -BeExactly '/var/lib/containers'
        $saved.Resources.Count | Should -Be 0
    }

    It 'declares labelled resources in order' {
        $fixture = New-WorkstationRunFixture
        $null = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity $null
        Add-WorkstationResource -RunDirectory $fixture.Run -Kind Image -Name 'localhost/quietcli-workstation-image-1'
        Add-WorkstationResource -RunDirectory $fixture.Run -Kind Container -Name 'quietcli-workstation-box-1'
        $resources = @((Read-WorkstationReceipt $fixture.Receipt).Resources)
        $resources.Name | Should -Be @('localhost/quietcli-workstation-image-1', 'quietcli-workstation-box-1')
        $resources.Label | Should -Be @('run-1', 'run-1')
        $resources.State | Should -Be @('Registered', 'Registered')
    }

    It 'rejects the resource name <Name>' -ForEach @(
        @{ Name = 'quietcli-workstation-' }
        @{ Name = 'quietcli-workstation-Upper' }
        @{ Name = 'docker.io/quietcli-workstation-x' }
        @{ Name = 'other-workstation-x' }
        @{ Name = 'quietcli-workstation-x;rm' }
        @{ Name = "quietcli-workstation-x`n" }
    ) {
        $fixture = New-WorkstationRunFixture
        $null = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity $null
        { Add-WorkstationResource -RunDirectory $fixture.Run -Kind Image -Name $Name } | Should -Throw -ExpectedMessage 'WorkstationResourceNameInvalid'
        (Read-WorkstationReceipt $fixture.Receipt).Resources.Count | Should -Be 0
    }

    It 'rejects an unknown resource kind' {
        $fixture = New-WorkstationRunFixture
        $null = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity $null
        { Add-WorkstationResource -RunDirectory $fixture.Run -Kind Volume -Name 'quietcli-workstation-v' } | Should -Throw
    }
}

Describe 'Test-WorkstationOwnerActive' {
    BeforeAll {
        $script:started = (Get-Process -Id $PID).StartTime.ToUniversalTime()
    }

    It 'treats <Case> as active' -ForEach @(
        @{ Case = 'a missing owner'; Owner = $null }
        @{ Case = 'another host'; Owner = @{ Host = 'another-host'; ProcessId = 1; ProcessStartedUtc = '2020-01-01T00:00:00Z' } }
        @{ Case = 'a missing process id'; Owner = @{ Host = [Environment]::MachineName; ProcessStartedUtc = '2020-01-01T00:00:00Z' } }
        @{ Case = 'a missing start time'; Owner = @{ Host = [Environment]::MachineName; ProcessId = $PID } }
        @{ Case = 'an owner that is text, not an object'; Owner = 'worker' }
    ) {
        Test-WorkstationOwnerActive -Owner $Owner | Should -BeTrue
    }

    It 'treats a host named in another case as another host' {
        Mock Get-WorkstationHostName -ModuleName WorkstationResources { 'HostA' }
        $owner = @{ Host = 'hosta'; ProcessId = $missingProcessId; ProcessStartedUtc = $started.ToString('o') }
        Test-WorkstationOwnerActive -Owner $owner | Should -BeTrue
        $owner.Host = 'HostA'
        Test-WorkstationOwnerActive -Owner $owner | Should -Be $false
    }

    It 'keeps a start time that is not a date (<Value>) of a live process protected' -ForEach @(@{ Value = 864000000000L }, @{ Value = 123 }, @{ Value = $true }) {
        Test-WorkstationOwnerActive -Owner @{ Host = [Environment]::MachineName; ProcessId = $PID; ProcessStartedUtc = $Value } | Should -BeTrue
    }

    It 'keeps an unparseable start time of a live process protected' {
        Test-WorkstationOwnerActive -Owner @{ Host = [Environment]::MachineName; ProcessId = $PID; ProcessStartedUtc = 'not a date' } | Should -BeTrue
    }

    It 'matches the live process by its start time given as <Kind>' -ForEach @(
        @{ Kind = 'an ISO string' }
        @{ Kind = 'a DateTimeOffset' }
        @{ Kind = 'a UTC DateTime' }
    ) {
        $value = switch ($Kind) {
            'an ISO string' { $started.ToString('o') }
            'a DateTimeOffset' { [DateTimeOffset]::new($started) }
            'a UTC DateTime' { $started }
        }
        Test-WorkstationOwnerActive -Owner @{ Host = [Environment]::MachineName; ProcessId = $PID; ProcessStartedUtc = $value } | Should -BeTrue
    }

    It 'reports a reused process id or an exited process as inactive' {
        Test-WorkstationOwnerActive -Owner @{ Host = [Environment]::MachineName; ProcessId = $PID; ProcessStartedUtc = $started.AddSeconds(-1).ToString('o') } | Should -Be $false
        Test-WorkstationOwnerActive -Owner @{ Host = [Environment]::MachineName; ProcessId = $missingProcessId; ProcessStartedUtc = $started.ToString('o') } | Should -Be $false
    }

    It 'reads an owner given as an object as it reads a dictionary' {
        Test-WorkstationOwnerActive -Owner ([pscustomobject]@{ Host = [Environment]::MachineName; ProcessId = $PID; ProcessStartedUtc = $started.ToString('o') }) | Should -BeTrue
        Test-WorkstationOwnerActive -Owner ([pscustomobject]@{ Host = [Environment]::MachineName; ProcessId = $missingProcessId; ProcessStartedUtc = $started.ToString('o') }) | Should -Be $false
    }
}

Describe 'Test-WorkstationDirectoryBoundary' {
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'), 'reports')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($root, 'run-1', 'nested'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'run-1', 'nested', 'log.txt')) -Text "log`n"
    }

    It 'accepts an ordinary run directory below the root' {
        Test-WorkstationDirectoryBoundary -Root $root -Path ([IO.Path]::Combine($root, 'run-1')) | Should -BeTrue
        Test-WorkstationDirectoryBoundary -Root ($root + [IO.Path]::DirectorySeparatorChar) -Path ([IO.Path]::Combine($root, 'run-1')) | Should -BeTrue
    }

    It 'compares the root with the file system case rules' {
        $variant = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root), 'REPORTS')
        Test-WorkstationDirectoryBoundary -Root $variant -Path ([IO.Path]::Combine($root, 'run-1')) | Should -Be ([bool]$IsWindows)
    }

    It 'compares the root without case on a Windows host' {
        $variant = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root), 'REPORTS')
        Invoke-QuietTestAsPlatform -Module (Get-Module WorkstationResources) -Platform Windows -ScriptBlock {
            Test-WorkstationDirectoryBoundary -Root $variant -Path ([IO.Path]::Combine($root, 'run-1')) | Should -BeTrue
        }
    }

    It 'compares the root ordinally on a Unix host' {
        $variant = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root), 'REPORTS')
        Invoke-QuietTestAsPlatform -Module (Get-Module WorkstationResources) -Platform Linux -ScriptBlock {
            Test-WorkstationDirectoryBoundary -Root $variant -Path ([IO.Path]::Combine($root, 'run-1')) | Should -BeFalse
        }
    }

    It 'accepts a root that itself lives below a link' {
        $real = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($real, 'reports', 'run-1'))
        $link = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $link -Target $real
        Test-WorkstationDirectoryBoundary -Root ([IO.Path]::Combine($link, 'reports')) -Path ([IO.Path]::Combine($link, 'reports', 'run-1')) | Should -Be $true
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'the root itself'; Relative = '.' }
        @{ Case = 'a sibling sharing the root prefix'; Relative = '../reports-other/run-1' }
        @{ Case = 'a parent traversal'; Relative = 'run-1/../../outside' }
        @{ Case = 'a missing directory'; Relative = 'run-2' }
    ) {
        $sibling = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root), 'reports-other', 'run-1')
        $null = [IO.Directory]::CreateDirectory($sibling)
        Test-WorkstationDirectoryBoundary -Root $root -Path ([IO.Path]::Combine($root, $Relative)) | Should -Be $false
    }

    It 'rejects generated siblings that share the root prefix' {
        Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        $random = [Random]::new((Get-QuietTestSeed))
        foreach ($index in 1..256) {
            $sibling = $root + '-escape-' + $random.Next()
            if ($index -le 8) { $null = [IO.Directory]::CreateDirectory($sibling) }
            Test-WorkstationDirectoryBoundary -Root $root -Path $sibling | Should -Be $false -Because $sibling
        }
    }

    It 'rejects a link <Where> the run directory' -ForEach @(
        @{ Where = 'inside' }
        @{ Where = 'above' }
    ) {
        $target = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root), 'elsewhere')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($target, 'run-3'))
        $type = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        if ($Where -eq 'inside') {
            $null = New-Item -ItemType $type -Path ([IO.Path]::Combine($root, 'run-1', 'nested', 'link')) -Target $target
            Test-WorkstationDirectoryBoundary -Root $root -Path ([IO.Path]::Combine($root, 'run-1')) | Should -Be $false
        } else {
            $null = New-Item -ItemType $type -Path ([IO.Path]::Combine($root, 'linked')) -Target $target
            Test-WorkstationDirectoryBoundary -Root $root -Path ([IO.Path]::Combine($root, 'linked', 'run-3')) | Should -Be $false
        }
        Test-Path -LiteralPath ([IO.Path]::Combine($target, 'run-3')) | Should -BeTrue
    }
}

Describe 'Get-WorkstationCleanupDecision' {
    BeforeEach {
        $script:fixture = New-WorkstationRunFixture
        $script:valid = @{
            SchemaVersion = 1; Kind = 'QuietCli.DevelopmentWorkstation'; RunId = 'run-1'
            Workspace = [IO.Path]::GetFullPath($fixture.Workspace); Directory = [IO.Path]::GetFullPath($fixture.Run)
            Owner = @{ Host = [Environment]::MachineName; ProcessId = $missingProcessId; ProcessStartedUtc = '2020-01-01T00:00:00.0000000+00:00' }
            State = 'Running'; CreatedUtc = '2020-01-01T00:00:00Z'; FinishedUtc = $null
            Resources = @(@{ Kind = 'Image'; Name = 'quietcli-workstation-i'; Label = 'run-1'; State = 'Registered' })
        }
    }

    It 'preserves a directory without receipt as unmanaged' {
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Unmanaged'
        $decision.Reason | Should -BeExactly 'No ownership receipt; preserved'
        $decision.Receipt | Should -BeNullOrEmpty
    }

    It 'protects <Case>' -ForEach @(
        @{ Case = 'unreadable JSON'; Text = '{ broken'; Reason = 'Unreadable ownership receipt' }
        @{ Case = 'a scalar receipt'; Text = '"text"'; Reason = 'Ownership receipt must be an object' }
        @{ Case = 'an incomplete receipt'; Text = '{"SchemaVersion":1}'; Reason = 'Incomplete ownership receipt' }
        @{ Case = 'an empty receipt'; Text = ''; Reason = $null }
        @{ Case = 'an array receipt'; Text = '[]'; Reason = $null }
        @{ Case = 'a null receipt'; Text = 'null'; Reason = $null }
        @{ Case = 'an oversized garbage receipt'; Text = ('x' * 4096); Reason = $null }
    ) {
        $null = New-QuietTestFile -Path $fixture.Receipt -Text $Text
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Protected'
        if ($null -ne $Reason) { $decision.Reason | Should -BeExactly $Reason }
    }

    It 'protects a receipt whose <Field> does not match the run' -ForEach @(
        @{ Field = 'SchemaVersion'; Value = 2 }
        @{ Field = 'Kind'; Value = 'quietcli.developmentworkstation' }
        @{ Field = 'Directory'; Value = 'elsewhere' }
        @{ Field = 'Workspace'; Value = 'elsewhere' }
        @{ Field = 'RunId'; Value = 'RUN-1' }
    ) {
        $valid[$Field] = $Value
        Write-WorkstationReceiptFixture $fixture.Receipt $valid
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Protected'
        $decision.Reason | Should -BeExactly 'Ownership identity mismatch'
    }

    It 'protects a run declaring a resource of another run' {
        $valid.Resources[0].Label = 'run-2'
        Write-WorkstationReceiptFixture $fixture.Receipt $valid
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Protected'
        $decision.Reason | Should -BeExactly 'Resource belongs to another run'
    }

    It 'protects a run declaring a resource labelled with its run in another case' {
        $valid.Resources[0].Label = 'RUN-1'
        Write-WorkstationReceiptFixture $fixture.Receipt $valid
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Protected'
        $decision.Reason | Should -BeExactly 'Resource belongs to another run'
    }

    It 'reports a registered live worker as active' {
        $null = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity $null
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Active'
        $decision.Reason | Should -BeExactly "Worker $PID is active or cannot be verified"
    }

    It 'classifies an exited worker as inactive with <State>' -ForEach @(
        @{ State = 'Running'; Reason = 'Abandoned worker; retained until the age policy expires' }
        @{ State = 'running'; Reason = 'running' }
        @{ State = 'Succeeded'; Reason = 'Succeeded' }
    ) {
        $valid.State = $State
        Write-WorkstationReceiptFixture $fixture.Receipt $valid
        $decision = Get-WorkstationCleanupDecision -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace
        $decision.State | Should -BeExactly 'Inactive'
        $decision.Reason | Should -BeExactly $Reason
        $decision.Receipt.RunId | Should -BeExactly 'run-1'
    }
}

Describe 'Podman owned resources' {
    BeforeAll {
        $script:label = 'io.frenchexdev.quietcli.workstation.run'
        function Set-PodmanResponse([string]$Key, [string]$Text = '', [string]$Outcome = 'Success', [int]$ExitCode = 0) {
            $script:responses[$Key] = [pscustomobject]@{ Outcome = $Outcome; ExitCode = $ExitCode; Text = $Text }
        }
    }
    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:responses = @{}
        Mock Invoke-WorkstationResourceCommand -ModuleName WorkstationResources {
            $key = $Arguments -join ' '
            $script:calls.Add($key)
            $response = $script:responses[$key]
            if ($response -is [scriptblock]) { return & $response }
            if ($null -eq $response) { return [pscustomobject]@{ Outcome = 'Failure'; ExitCode = 125; Text = '' } }
            $response
        }
    }

    Context 'Engine identity' {
        It 'reads the host name and graph root' {
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"},"store":{"graphRoot":"/store"}}'
            $identity = Get-WorkstationPodmanIdentity
            $identity.Hostname | Should -BeExactly 'box'
            $identity.GraphRoot | Should -BeExactly '/store'
        }

        It 'fails when the engine is unavailable or incomplete' {
            { Get-WorkstationPodmanIdentity } | Should -Throw -ExpectedMessage 'WorkstationPodmanIdentityUnavailable'
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"},"store":{}}'
            { Get-WorkstationPodmanIdentity } | Should -Throw -ExpectedMessage 'WorkstationPodmanIdentityIncomplete'
        }

        It 'fails as incomplete without reading a member of a missing section' {
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"}}'
            # Stop makes a strict-mode read of a member of null terminating, so only the completeness check may fail.
            { & (Get-Module WorkstationResources) { $ErrorActionPreference = 'Stop'; Get-WorkstationPodmanIdentity } } | Should -Throw -ExpectedMessage 'WorkstationPodmanIdentityIncomplete'
        }

        It 'verifies an identity only on an exact match' {
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"},"store":{"graphRoot":"/store"}}'
            Test-WorkstationPodmanIdentity -Expected @{ Hostname = 'box'; GraphRoot = '/store' } | Should -BeTrue
            Test-WorkstationPodmanIdentity -Expected @{ Hostname = 'BOX'; GraphRoot = '/store' } | Should -Be $false
            Test-WorkstationPodmanIdentity -Expected @{ Hostname = 'box'; GraphRoot = '/other' } | Should -Be $false
            Test-WorkstationPodmanIdentity -Expected @{ Hostname = 'box'; GraphRoot = '/STORE' } | Should -Be $false
            $calls.Clear()
            Test-WorkstationPodmanIdentity -Expected $null | Should -Be $false
            $calls.Count | Should -Be 0
        }

        It 'does not verify an identity when the engine cannot be queried' {
            Test-WorkstationPodmanIdentity -Expected @{ Hostname = 'box'; GraphRoot = '/store' } | Should -Be $false
        }
    }

    Context 'Remove-WorkstationOwnedResource' {
        It 'refuses an unverifiable declaration (<Case>) without calling Podman' -ForEach @(
            @{ Case = 'unknown kind'; Resource = @{ Kind = 'Volume'; Name = 'quietcli-workstation-v'; Label = 'run-1' } }
            @{ Case = 'lower-case kind'; Resource = @{ Kind = 'image'; Name = 'quietcli-workstation-v'; Label = 'run-1' } }
            @{ Case = 'upper-case name'; Resource = @{ Kind = 'Image'; Name = 'QuietCli-Workstation-v'; Label = 'run-1' } }
            @{ Case = 'foreign name'; Resource = @{ Kind = 'Image'; Name = 'alpine'; Label = 'run-1' } }
            @{ Case = 'missing label'; Resource = @{ Kind = 'Image'; Name = 'quietcli-workstation-v'; Label = '' } }
            @{ Case = 'trailing line break'; Resource = @{ Kind = 'Image'; Name = "quietcli-workstation-v`n"; Label = 'run-1' } }
        ) {
            Remove-WorkstationOwnedResource -Resource $Resource | Should -BeExactly 'Unverified'
            $calls.Count | Should -Be 0
        }

        It 'reports an absent resource' {
            Set-PodmanResponse 'image exists quietcli-workstation-i' -Outcome Failure -ExitCode 1
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Image'; Name = 'quietcli-workstation-i'; Label = 'run-1' } | Should -BeExactly 'Absent'
        }

        It 'stays unverified when <Step> fails' -ForEach @(
            @{ Step = 'the existence query' }
            @{ Step = 'the inspection' }
            @{ Step = 'the inspection parsing' }
            @{ Step = 'the consumer query' }
        ) {
            Set-PodmanResponse 'image exists quietcli-workstation-i'
            Set-PodmanResponse 'image inspect quietcli-workstation-i' ('[{"Labels":{"' + $label + '":"run-1"}}]')
            Set-PodmanResponse 'ps --all --filter ancestor=quietcli-workstation-i --format {{.ID}}' ''
            Set-PodmanResponse 'image rm quietcli-workstation-i'
            switch ($Step) {
                'the existence query' { Set-PodmanResponse 'image exists quietcli-workstation-i' -Outcome Failure -ExitCode 125 }
                'the inspection' { Set-PodmanResponse 'image inspect quietcli-workstation-i' -Outcome Failure -ExitCode 125 }
                'the inspection parsing' { Set-PodmanResponse 'image inspect quietcli-workstation-i' '{ broken' }
                'the consumer query' { Set-PodmanResponse 'ps --all --filter ancestor=quietcli-workstation-i --format {{.ID}}' -Outcome Failure -ExitCode 125 }
            }
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Image'; Name = 'quietcli-workstation-i'; Label = 'run-1' } | Should -BeExactly 'Unverified'
            @($calls | Where-Object { $_ -like '* rm *' }).Count | Should -Be 0
        }

        It 'never removes a resource labelled for <Case>' -ForEach @(
            @{ Case = 'another run'; Labels = '{"io.frenchexdev.quietcli.workstation.run":"run-2"}' }
            @{ Case = 'a differently cased run'; Labels = '{"io.frenchexdev.quietcli.workstation.run":"RUN-1"}' }
            @{ Case = 'no run'; Labels = 'null' }
        ) {
            Set-PodmanResponse 'container exists quietcli-workstation-c'
            Set-PodmanResponse 'container inspect quietcli-workstation-c' ('[{"Config":{"Labels":' + $Labels + '},"State":{"Running":false}}]')
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Container'; Name = 'quietcli-workstation-c'; Label = 'run-1' } | Should -BeExactly 'Foreign'
            @($calls | Where-Object { $_ -like '* rm *' }).Count | Should -Be 0
        }

        It 'reads the labels of the first inspected record' {
            Set-PodmanResponse 'container exists quietcli-workstation-c'
            Set-PodmanResponse 'container inspect quietcli-workstation-c' ('[{"Config":{"Labels":{"' + $label + '":"run-1"}},"State":{"Running":true}},{"Config":{"Labels":{"' + $label + '":"run-2"}},"State":{"Running":false}}]')
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Container'; Name = 'quietcli-workstation-c'; Label = 'run-1' } | Should -BeExactly 'InUse'
        }

        It 'keeps a running container' {
            Set-PodmanResponse 'container exists quietcli-workstation-c'
            Set-PodmanResponse 'container inspect quietcli-workstation-c' ('[{"Config":{"Labels":{"' + $label + '":"run-1"}},"State":{"Running":true}}]')
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Container'; Name = 'quietcli-workstation-c'; Label = 'run-1' } | Should -BeExactly 'InUse'
        }

        It 'keeps an image with consumers and records them' {
            Set-PodmanResponse 'image exists localhost/quietcli-workstation-i'
            Set-PodmanResponse 'image inspect localhost/quietcli-workstation-i' ('[{"Labels":{"' + $label + '":"run-1"}}]')
            Set-PodmanResponse 'ps --all --filter ancestor=localhost/quietcli-workstation-i --format {{.ID}}' "abc`r`ndef`n"
            $resource = @{ Kind = 'Image'; Name = 'localhost/quietcli-workstation-i'; Label = 'run-1' }
            Remove-WorkstationOwnedResource -Resource $resource | Should -BeExactly 'InUse'
            $resource.Consumers | Should -Be @('abc', 'def')
        }

        It 'previews an eligible <Kind> without removing it' -ForEach @(
            @{ Kind = 'Container' }
            @{ Kind = 'Image' }
        ) {
            $name = 'quietcli-workstation-x'
            $lower = $Kind.ToLowerInvariant()
            Set-PodmanResponse "$lower exists $name"
            Set-PodmanResponse "$lower inspect $name" $(if ($Kind -eq 'Image') { '[{"Labels":{"' + $label + '":"run-1"}}]' } else { '[{"Config":{"Labels":{"' + $label + '":"run-1"}},"State":{"Running":false}}]' })
            Set-PodmanResponse "ps --all --filter ancestor=$name --format {{.ID}}" ''
            Remove-WorkstationOwnedResource -Resource @{ Kind = $Kind; Name = $name; Label = 'run-1' } -Preview | Should -BeExactly 'Eligible'
            @($calls | Where-Object { $_ -like '* rm *' }).Count | Should -Be 0
        }

        It 'removes an owned idle resource without force and reports a failed removal' {
            Set-PodmanResponse 'container exists quietcli-workstation-c'
            Set-PodmanResponse 'container inspect quietcli-workstation-c' ('[{"Config":{"Labels":{"' + $label + '":"run-1"}},"State":{"Running":false}}]')
            Set-PodmanResponse 'container rm quietcli-workstation-c'
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Container'; Name = 'quietcli-workstation-c'; Label = 'run-1' } | Should -BeExactly 'Removed'
            $calls[-1] | Should -BeExactly 'container rm quietcli-workstation-c'
            Set-PodmanResponse 'container rm quietcli-workstation-c' -Outcome Failure -ExitCode 2
            Remove-WorkstationOwnedResource -Resource @{ Kind = 'Container'; Name = 'quietcli-workstation-c'; Label = 'run-1' } | Should -BeExactly 'InUseOrFailed'
            @($calls | Where-Object { $_ -match 'prune|--force|-f\b' }).Count | Should -Be 0
        }
    }

    Context 'Complete-WorkstationRun' {
        BeforeEach {
            $script:fixture = New-WorkstationRunFixture
            $null = Register-WorkstationRun -RunDirectory $fixture.Run -WorkspaceRoot $fixture.Workspace -PodmanIdentity @{ Hostname = 'box'; GraphRoot = '/store' }
        }

        It 'finishes a run without resources without querying the engine' {
            $receipt = Complete-WorkstationRun -RunDirectory $fixture.Run -State Succeeded
            $receipt.State | Should -BeExactly 'Succeeded'
            $receipt.FinishedUtc | Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
            $calls.Count | Should -Be 0
            [IO.File]::ReadAllText($fixture.Receipt) | Should -Not -Match "`r"
        }

        It 'removes containers before images on the recorded engine' {
            Add-WorkstationResource -RunDirectory $fixture.Run -Kind Image -Name 'quietcli-workstation-i'
            Add-WorkstationResource -RunDirectory $fixture.Run -Kind Container -Name 'quietcli-workstation-c'
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"},"store":{"graphRoot":"/store"}}'
            foreach ($kind in 'container', 'image') {
                $name = "quietcli-workstation-$($kind[0])"
                Set-PodmanResponse "$kind exists $name"
                Set-PodmanResponse "$kind rm $name"
            }
            Set-PodmanResponse 'container inspect quietcli-workstation-c' ('[{"Config":{"Labels":{"' + $label + '":"run-1"}},"State":{"Running":false}}]')
            Set-PodmanResponse 'image inspect quietcli-workstation-i' ('[{"Labels":{"' + $label + '":"run-1"}}]')
            Set-PodmanResponse 'ps --all --filter ancestor=quietcli-workstation-i --format {{.ID}}' ''
            $receipt = Complete-WorkstationRun -RunDirectory $fixture.Run -State Failed
            @($calls | Where-Object { $_ -like '* rm *' }) | Should -Be @('container rm quietcli-workstation-c', 'image rm quietcli-workstation-i')
            $saved = Read-WorkstationReceipt $fixture.Receipt
            $saved.State | Should -BeExactly 'Failed'
            @($saved.Resources | ForEach-Object { $_.State }) | Should -Be @('Removed', 'Removed')
            $receipt.State | Should -BeExactly 'Failed'
        }

        It 'keeps every resource when the engine identity changed' {
            Add-WorkstationResource -RunDirectory $fixture.Run -Kind Image -Name 'quietcli-workstation-i'
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"other"},"store":{"graphRoot":"/store"}}'
            $null = Complete-WorkstationRun -RunDirectory $fixture.Run -State Succeeded
            (Read-WorkstationReceipt $fixture.Receipt).Resources[0].State | Should -BeExactly 'UnverifiedEngine'
            @($calls | Where-Object { $_ -notlike 'info *' }).Count | Should -Be 0
        }

        It 'records a removal crash as unverified and still saves the terminal receipt' {
            Add-WorkstationResource -RunDirectory $fixture.Run -Kind Image -Name 'quietcli-workstation-i'
            Set-PodmanResponse 'info --format json' '{"host":{"hostname":"box"},"store":{"graphRoot":"/store"}}'
            $script:responses['image exists quietcli-workstation-i'] = { throw 'WorkstationResourceMetadataTooLarge' }
            $null = Complete-WorkstationRun -RunDirectory $fixture.Run -State Succeeded
            $saved = Read-WorkstationReceipt $fixture.Receipt
            $saved.State | Should -BeExactly 'Succeeded'
            $saved.Resources[0].State | Should -BeExactly 'Unverified'
            $saved.Resources[0].Error | Should -BeExactly 'WorkstationResourceMetadataTooLarge'
        }
    }
}

Describe 'Invoke-WorkstationResourceCommand' {
    BeforeEach {
        $script:podmanRecords = @()
        Mock Invoke-CiProcess -ModuleName WorkstationResources {
            $script:podmanCall = [pscustomobject]@{ FilePath = $FilePath; Arguments = @($ArgumentList); TimeoutSeconds = $TimeoutSeconds }
            foreach ($record in $script:podmanRecords) { & $OnOutput $record $State }
            [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0 }
        }
        $script:invokePodman = { & (Get-Module WorkstationResources) { Invoke-WorkstationResourceCommand -Arguments @('info', '--format', 'json') } }
    }

    It 'runs Podman for 30 seconds and keeps only its standard output' {
        $script:podmanRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = '{' }, [pscustomobject]@{ Stream = 'stderr'; Text = 'warning' }, [pscustomobject]@{ Stream = 'stdout'; Text = '}' })
        $result = & $invokePodman
        $result.Outcome | Should -BeExactly 'Success'
        $result.ExitCode | Should -Be 0
        ($result.Text -replace "`r", '') | Should -BeExactly "{`n}`n"
        $podmanCall.FilePath | Should -BeExactly 'podman'
        $podmanCall.Arguments | Should -BeExactly @('info', '--format', 'json')
        $podmanCall.TimeoutSeconds | Should -Be 30
    }

    It 'accepts exactly 1 MiB of metadata and refuses one character more' {
        $script:podmanRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048576) })
        (& $invokePodman).Text.TrimEnd("`r", "`n").Length | Should -Be 1048576
        $script:podmanRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048577) })
        { & $invokePodman } | Should -Throw -ExpectedMessage 'WorkstationResourceMetadataTooLarge'
    }

    It 'stops reading metadata past 1 MiB' {
        $script:podmanRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048000) }, [pscustomobject]@{ Stream = 'stdout'; Text = ('y' * 600) })
        { & $invokePodman } | Should -Throw -ExpectedMessage 'WorkstationResourceMetadataTooLarge'
    }
}
