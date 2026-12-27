#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'Podman'

    function New-PodmanWorkspace([hashtable]$Templates = @{ 'podman-machine-default.wsl.conf' = "[boot]`nsystemd=true`n" }) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root, '.wsl'))
        foreach ($name in $Templates.Keys) { $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.wsl', $name)) -Text $Templates[$name] }
        $root
    }
    # A machine list and inspection as podman prints them.
    function ConvertTo-MachineList([object[]]$Machines) { , [string[]]@((ConvertTo-Json -InputObject @($Machines | ForEach-Object { @{ Name = $_.Name; Running = $_.Running } }) -Depth 4) -split "`n") }
    function ConvertTo-MachineInspect($Machine) { , [string[]]@((ConvertTo-Json -InputObject @(@{ Name = $Machine.Name; State = $(if ($Machine.Running) { 'running' } else { 'stopped' }); Rootful = $Machine.Rootful }) -Depth 4) -split "`n") }
    function Get-Transcript([scriptblock]$Action) {
        $transcript = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { $null = & $Action } finally { $null = Stop-Transcript }
        ([IO.File]::ReadAllText($transcript)) -replace '\s+', ' '
    }
}

Describe 'Get-QuietPodmanWslDistributionName' {
    It 'maps <Name> to <Expected>' -ForEach @(
        @{ Name = 'podman-machine-default'; Expected = 'podman-machine-default' }
        @{ Name = 'podmanx'; Expected = 'podmanx' }
        @{ Name = 'dev'; Expected = 'podman-dev' }
        @{ Name = 'Podman-dev'; Expected = 'podman-Podman-dev' }
        @{ Name = 'my-podman'; Expected = 'podman-my-podman' }
    ) {
        Get-QuietPodmanWslDistributionName -Name $Name | Should -BeExactly $Expected
    }
}

Describe 'Invoke-QuietPodmanCommand' {
    BeforeEach {
        $script:records = @()
        $script:result = [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0 }
        Mock Invoke-CiProcess -ModuleName Podman {
            foreach ($record in $script:records) { $null = & $OnOutput $record $State }
            $script:result
        }
    }

    It 'returns standard output and the first non-blank error line' {
        $script:records = @(
            [pscustomobject]@{ Stream = 'stdout'; Text = 'one' }
            [pscustomobject]@{ Stream = 'stderr'; Text = '  ' }
            [pscustomobject]@{ Stream = 'stderr'; Text = ' first ' }
            [pscustomobject]@{ Stream = 'stdout'; Text = '' }
            [pscustomobject]@{ Stream = 'stderr'; Text = 'second' }
            [pscustomobject]@{ Stream = 'STDOUT'; Text = 'different stream' }
        )
        $result = Invoke-QuietPodmanCommand -Podman p -ArgumentList @('machine', 'list') -TimeoutSeconds 7
        $result.Outcome, $result.ExitCode, $result.Error | Should -Be @('Success', 0, 'first')
        $result.Output | Should -Be @('one', '')
        Should -Invoke Invoke-CiProcess -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $FilePath -ceq 'p' -and ($ArgumentList -join '|') -ceq 'machine|list' -and $TimeoutSeconds -eq 7 }
    }

    It 'waits 120 seconds by default' {
        $null = Invoke-QuietPodmanCommand -Podman p -ArgumentList @('version')
        Should -Invoke Invoke-CiProcess -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 120 }
    }

    It 'returns an empty output and no error for a silent command' {
        $result = Invoke-QuietPodmanCommand -Podman p -ArgumentList @('version')
        $result.Output.Count | Should -Be 0
        $result.Error | Should -BeNullOrEmpty
    }

    It 'reports podman missing' {
        Mock Invoke-CiProcess -ModuleName Podman { throw [Management.Automation.CommandNotFoundException]::new('p') }
        { Invoke-QuietPodmanCommand -Podman p -ArgumentList @('version') } | Should -Throw -ExpectedMessage 'PodmanUnavailable: p was not found.'
    }
}

Describe 'Get-QuietPodmanMachineName' {
    BeforeEach {
        $script:list = [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0; Output = (ConvertTo-MachineList @([pscustomobject]@{ Name = 'podman-machine-default'; Running = $true }, [pscustomobject]@{ Name = 'dev'; Running = $false })); Error = $null }
        Mock Invoke-QuietPodmanCommand -ModuleName Podman { $script:list }
    }

    It 'returns the names in the order of the list' {
        Get-QuietPodmanMachineName -Podman p -TimeoutSeconds 9 | Should -Be @('podman-machine-default', 'dev')
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and ($ArgumentList -join ' ') -ceq 'machine list --format json' -and $TimeoutSeconds -eq 9 }
    }

    It 'waits 120 seconds by default' {
        $null = Get-QuietPodmanMachineName -Podman p
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 120 }
    }

    It 'returns nothing without machines' {
        $script:list.Output = ConvertTo-MachineList @()
        @(Get-QuietPodmanMachineName -Podman p).Count | Should -Be 0
    }

    It 'requires the exact success outcome for a machine list' {
        $script:list.Outcome = 'success'
        { Get-QuietPodmanMachineName -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineListFailed:*'
    }

    It 'fails with its code' {
        $script:list = [pscustomobject]@{ Outcome = 'Failed'; ExitCode = 125; Output = [string[]]@(); Error = 'broken' }
        { Get-QuietPodmanMachineName -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineListFailed: exit 125: broken'
    }
}

Describe 'Get-QuietPodmanMachineCompletion' {
    BeforeEach {
        $script:fails = $false
        Mock Get-QuietPodmanMachineName -ModuleName Podman { if ($script:fails) { throw 'PodmanUnavailable: p was not found.' }; @('podman-machine-default', 'serard-lab', 'Podman-dev') }
    }

    It 'completes <Word> with <Expected>' -ForEach @(
        @{ Word = ''; Expected = @('podman-machine-default', 'serard-lab', 'Podman-dev') }
        @{ Word = 'podman'; Expected = @('podman-machine-default', 'Podman-dev') }
        @{ Word = 'SER'; Expected = @('serard-lab') }
        @{ Word = 'zz'; Expected = @() }
    ) {
        @(Get-QuietPodmanMachineCompletion -Argument @{ wordToComplete = $Word; fakeBoundParameters = @{ Podman = 'p' } }) | Should -Be $Expected
        Should -Invoke Get-QuietPodmanMachineName -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $TimeoutSeconds -eq 15 }
    }

    It 'lists the machines of podman on PATH when the command line names no -Podman' {
        @(Get-QuietPodmanMachineCompletion -Argument @{ wordToComplete = ''; fakeBoundParameters = @{ WorkspaceRoot = 'x' } }).Count | Should -Be 3
        Should -Invoke Get-QuietPodmanMachineName -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'podman' }
    }

    It 'completes nothing for an empty -Podman, without running podman' {
        @(Get-QuietPodmanMachineCompletion -Argument @{ wordToComplete = ''; fakeBoundParameters = @{ Podman = '' } }).Count | Should -Be 0
        Should -Invoke Get-QuietPodmanMachineName -ModuleName Podman -Times 0 -Exactly
    }

    It 'completes nothing when podman fails and says why on the verbose stream' {
        $script:fails = $true
        $records = @(Get-QuietPodmanMachineCompletion -Argument @{ wordToComplete = ''; fakeBoundParameters = @{ Podman = 'p' } } -Verbose 4>&1)
        $records.Count | Should -Be 1
        $records[0] | Should -BeOfType ([Management.Automation.VerboseRecord])
        $records[0].Message | Should -BeExactly 'No Podman machine completion: PodmanUnavailable: p was not found.'
    }
}

Describe 'Get-QuietPodmanMachine' {
    BeforeEach {
        $script:machines = @([pscustomobject]@{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }, [pscustomobject]@{ Name = 'dev'; Running = $false; Rootful = $true })
        $script:failure = $null
        Mock Invoke-QuietPodmanCommand -ModuleName Podman {
            $call = $ArgumentList -join ' '
            if ($script:failure -and $call.StartsWith($script:failure)) { return [pscustomobject]@{ Outcome = 'Failed'; ExitCode = 125; Output = [string[]]@(); Error = 'broken' } }
            $output = switch -Regex ($call) {
                '\Amachine list --format json\z' { ConvertTo-MachineList $script:machines }
                '\Amachine inspect (.+)\z' { ConvertTo-MachineInspect @($script:machines | Where-Object Name -CEQ $Matches[1])[0] }
                default { throw "unexpected podman call: $call" }
            }
            [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0; Output = $output; Error = $null }
        }
    }

    It 'reads <Name>' -ForEach @(
        @{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }
        @{ Name = 'dev'; Running = $false; Rootful = $true }
    ) {
        $machine = Get-QuietPodmanMachine -Podman p -Name $Name
        $machine.Name, $machine.Running, $machine.Rootful | Should -Be @($Name, $Running, $Rootful)
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and ($ArgumentList -join ' ') -ceq "machine inspect $Name" }
    }

    It 'reads the first inspection result and requires a lowercase running state' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman -ParameterFilter { $ArgumentList[1] -ceq 'inspect' } {
            [pscustomobject]@{ Outcome = 'Success'; Output = '[{"State":"Running","Rootful":true},{"State":"running","Rootful":false}]' }
        }
        $machine = Get-QuietPodmanMachine -Podman p -Name dev
        $machine.Running | Should -BeFalse
        $machine.Rootful | Should -BeTrue
    }

    It 'requires the exact success outcome for a machine inspection' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman -ParameterFilter { $ArgumentList[1] -ceq 'inspect' } {
            [pscustomobject]@{ Outcome = 'success'; ExitCode = 0; Output = '[]'; Error = 'bad state' }
        }
        { Get-QuietPodmanMachine -Podman p -Name dev } | Should -Throw -ExpectedMessage 'PodmanMachineInspectFailed:*'
    }

    It 'reads the only machine of a list' {
        $script:machines = @([pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false })
        (Get-QuietPodmanMachine -Podman p -Name dev).Running | Should -BeTrue
    }

    It 'returns nothing for <Case>' -ForEach @(
        @{ Case = 'an unknown machine'; Name = 'other' }
        @{ Case = 'a name in another case'; Name = 'DEV' }
    ) {
        $null -eq (Get-QuietPodmanMachine -Podman p -Name $Name) | Should -BeTrue
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 0 -Exactly -ParameterFilter { $ArgumentList[1] -ceq 'inspect' }
    }

    It 'returns nothing without machines' {
        $script:machines = @()
        $null -eq (Get-QuietPodmanMachine -Podman p -Name dev) | Should -BeTrue
    }

    It 'fails a <Command> with its code' -ForEach @(
        @{ Command = 'machine list'; Expected = 'PodmanMachineListFailed: exit 125: broken' }
        @{ Command = 'machine inspect'; Expected = 'PodmanMachineInspectFailed: dev: exit 125: broken' }
    ) {
        $script:failure = $Command
        { Get-QuietPodmanMachine -Podman p -Name dev } | Should -Throw -ExpectedMessage $Expected
    }
}

Describe 'Invoke-QuietPodmanStep' {
    It 'runs the command with its deadline' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman { [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0; Output = [string[]]@(); Error = $null } }
        Invoke-QuietPodmanStep -Podman p -ArgumentList @('machine', 'start', 'dev') -Code C -Name dev -TimeoutSeconds 9 | Should -BeNullOrEmpty
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and ($ArgumentList -join ' ') -ceq 'machine start dev' -and $TimeoutSeconds -eq 9 }
    }

    It 'waits 600 seconds by default' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman { [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0; Output = [string[]]@(); Error = $null } }
        Invoke-QuietPodmanStep -Podman p -ArgumentList @('x') -Code C -Name dev
        Should -Invoke Invoke-QuietPodmanCommand -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $TimeoutSeconds -eq 600 }
    }

    It 'requires the exact success outcome for a machine step' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman { [pscustomobject]@{ Outcome = 'success'; ExitCode = 0; Error = 'bad state' } }
        { Invoke-QuietPodmanStep -Podman p -ArgumentList @('x') -Code C -Name dev } | Should -Throw -ExpectedMessage 'C: dev: exit 0: bad state'
    }

    It 'fails with the code, the machine, the exit code and the error' {
        Mock Invoke-QuietPodmanCommand -ModuleName Podman { [pscustomobject]@{ Outcome = 'TimedOut'; ExitCode = -1; Output = [string[]]@(); Error = 'late' } }
        { Invoke-QuietPodmanStep -Podman p -ArgumentList @('x') -Code PodmanMachineStartFailed -Name dev } | Should -Throw -ExpectedMessage 'PodmanMachineStartFailed: dev: exit -1: late'
    }
}

Describe 'Invoke-QuietScriptNewPodmanMachine' {
    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:machine = $null
        $script:registered = @('podman-machine-default', 'podman-dev')
        $script:current = "[boot]`nsystemd=true`n"
        Mock Get-QuietPodmanMachine -ModuleName Podman { $script:machine }
        Mock Invoke-QuietPodmanStep -ModuleName Podman { $script:calls.Add(($ArgumentList -join ' ')) }
        Mock Get-QuietWslDistribution -ModuleName Podman { [string[]]$script:registered }
        Mock Read-QuietWslDistributionFile -ModuleName Podman { $script:current }
        Mock Write-QuietWslDistributionFile -ModuleName Podman { }
        Mock Stop-QuietWslDistribution -ModuleName Podman { }
        $script:root = New-PodmanWorkspace @{ 'podman-machine-default.wsl.conf' = "# shared`n[boot]`nsystemd=true`n"; 'podman-own.wsl.conf' = "[boot]`nsystemd=false`n" }
    }

    Context 'a new machine' {
        It 'uses the first exact distribution template even when another name differs only in case' {
            $shared = [IO.Path]::Combine($root, '.wsl', 'podman-machine-default.wsl.conf')
            $other = [IO.Path]::Combine($root, '.wsl', 'podman-own.wsl.conf')
            Mock Get-QuietWslTemplate -ModuleName Podman {
                [pscustomobject]@{ Kind='distribution'; Name='podman-dev'; Path=$other }
                [pscustomobject]@{ Kind='Distribution'; Name='Podman-dev'; Path=$other }
                [pscustomobject]@{ Kind='Distribution'; Name='podman-machine-default'; Path=$shared }
                [pscustomobject]@{ Kind='Distribution'; Name='podman-machine-default'; Path=$other }
            }
            (Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $root -Podman p).Template | Should -BeExactly $shared
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WslTemplate podman-dev -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateMissing:*'
        }

        It 'requires the exact distribution name after initialization' {
            $script:registered = @('PODMAN-DEV')
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineDistributionMissing: podman-dev'
        }

        It 'writes a case-only change in the WSL configuration' {
            $script:current = "# SHARED`n[boot]`nsystemd=true`n"
            (Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $root -Podman p).WslConfiguration | Should -BeExactly 'Updated'
        }

        It 'creates it without starting it, copies its configuration and leaves its distribution stopped' {
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -Cpus 4 -MemoryMB 8192 -DiskSizeGB 60 -WorkspaceRoot $root -Podman p
            $report.Name, $report.Distribution, $report.Machine, $report.WslConfiguration | Should -Be @('dev', 'podman-dev', 'Created', 'Updated')
            $report.Template | Should -BeExactly ([IO.Path]::Combine($root, '.wsl', 'podman-machine-default.wsl.conf'))
            $report.Default | Should -BeFalse
            $report.PSObject.Properties.Name | Should -Be @('Name', 'Distribution', 'Machine', 'Template', 'WslConfiguration', 'Connection', 'Default', 'Restart')
            $report.Connection | Should -BeExactly 'dev'
            $report.Restart | Should -BeNullOrEmpty
            @($script:calls) | Should -Be @('machine init --cpus 4 --memory 8192 --disk-size 60 dev')
            Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Code -ceq 'PodmanMachineInitFailed' -and $Name -ceq 'dev' -and $TimeoutSeconds -eq 3600 }
            Should -Invoke Read-QuietWslDistributionFile -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Distribution -ceq 'podman-dev' -and $Path -ceq '/etc/wsl.conf' }
            Should -Invoke Write-QuietWslDistributionFile -ModuleName Podman -Times 1 -Exactly -ParameterFilter {
                $Distribution -ceq 'podman-dev' -and $Path -ceq '/etc/wsl.conf' -and $Text -ceq "# shared`n[boot]`nsystemd=true`n" -and $Backup -cmatch '\A/etc/wsl\.conf\.\d{8}T\d{6}Z\.bak\z'
            }
            Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Distribution -ceq 'podman-dev' }
        }

        It 'creates it with Podman defaults and reports a created configuration' {
            $script:current = $null
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $root -Podman p
            @($script:calls) | Should -Be @('machine init dev')
            $report.WslConfiguration | Should -BeExactly 'Created'
        }

        It 'creates a rootful machine without starting it and makes its root connection the default' {
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -Rootful -Default -WorkspaceRoot $root -Podman p
            @($script:calls) | Should -Be @('machine init --rootful dev', 'system connection default dev-root')
            Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Code -ceq 'PodmanConnectionDefaultFailed' -and $Name -ceq 'dev' -and $TimeoutSeconds -eq 60 }
            $report.Default, $report.Connection | Should -Be @($true, 'dev-root')
        }

        It 'fails when the machine has no WSL distribution after its creation' {
            $script:registered = @('podman-machine-default')
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineDistributionMissing: podman-dev'
            Should -Invoke Write-QuietWslDistributionFile -ModuleName Podman -Times 0 -Exactly
        }

        It 'previews the creation and does nothing else' {
            $transcript = Get-Transcript { & (Get-Module Podman) { param($Root) $OFS='|'; Invoke-QuietScriptNewPodmanMachine -Name dev -Cpus 2 -WorkspaceRoot $root -Podman p -WhatIf } $root }
            $transcript | Should -BeLike '*What if: Performing the operation "Create the Podman machine: podman machine init --cpus 2 dev" on target "dev"*'
            @($script:calls).Count | Should -Be 0
            Should -Invoke Read-QuietWslDistributionFile -ModuleName Podman -Times 0 -Exactly
            Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 0 -Exactly
        }
    }

    Context 'an existing machine' {
        It 'keeps a running machine running and reports the restart of a changed configuration' {
            $script:machine = [pscustomobject]@{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }
            $report = Invoke-QuietScriptNewPodmanMachine -WorkspaceRoot $root -Podman p -Default
            $report.Name, $report.Machine, $report.WslConfiguration, $report.Default | Should -Be @('podman-machine-default', 'Existing', 'Updated', $true)
            $report.Restart | Should -BeExactly 'podman machine stop podman-machine-default; podman machine start podman-machine-default'
            @($script:calls) | Should -Be @('system connection default podman-machine-default')
            Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 0 -Exactly
        }

        It 'leaves an unchanged configuration alone' {
            $script:machine = [pscustomobject]@{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }
            $script:current = "# shared`n[boot]`nsystemd=true`n"
            $report = Invoke-QuietScriptNewPodmanMachine -WorkspaceRoot $root -Podman p
            $report.WslConfiguration | Should -BeExactly 'Unchanged'
            $report.Restart | Should -BeNullOrEmpty
            Should -Invoke Write-QuietWslDistributionFile -ModuleName Podman -Times 0 -Exactly
        }

        It 'stops the distribution of a stopped machine after reading it and leaves the machine stopped' {
            $script:machine = [pscustomobject]@{ Name = 'own'; Running = $false; Rootful = $true }
            $report = Invoke-QuietScriptNewPodmanMachine -Name own -Default -WorkspaceRoot $root -Podman p
            $report.Distribution | Should -BeExactly 'podman-own'
            $report.Template | Should -BeExactly ([IO.Path]::Combine($root, '.wsl', 'podman-own.wsl.conf')) -Because 'the distribution has its own template'
            $report.Restart | Should -BeNullOrEmpty -Because 'the machine starts with the new configuration'
            @($script:calls) | Should -Be @('system connection default own-root')
            Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Distribution -ceq 'podman-own' }
            Should -Invoke Write-QuietWslDistributionFile -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Text -ceq "[boot]`nsystemd=false`n" }
        }

        It 'fails for <Parameter>, which only applies to a new machine' -ForEach @(
            @{ Parameter = 'Cpus'; Value = 2 }
            @{ Parameter = 'MemoryMB'; Value = 1024 }
            @{ Parameter = 'DiskSizeGB'; Value = 10 }
            @{ Parameter = 'Rootful'; Value = [switch]$true }
        ) {
            $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $false; Rootful = $false }
            $parameters = @{ Name = 'dev'; WorkspaceRoot = $root; Podman = 'p'; $Parameter = $Value }
            { Invoke-QuietScriptNewPodmanMachine @parameters } | Should -Throw -ExpectedMessage "PodmanMachineExists: dev: $Parameter only apply to a new machine"
            Should -Invoke Read-QuietWslDistributionFile -ModuleName Podman -Times 0 -Exactly
        }

        It 'names every sizing parameter given' {
            $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $false; Rootful = $false }
            { Invoke-QuietScriptNewPodmanMachine -Name dev -Cpus 0 -Rootful:$false -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineExists: dev: Cpus, Rootful only apply to a new machine'
        }

        It 'previews the configuration and the default without changing them' {
            $script:machine = [pscustomobject]@{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }
            $transcript = Get-Transcript { Invoke-QuietScriptNewPodmanMachine -WorkspaceRoot $root -Podman p -Default -WhatIf }
            $transcript | Should -BeLike ('*What if: Performing the operation "Replace with ' + [IO.Path]::Combine($root, '.wsl', 'podman-machine-default.wsl.conf') + ' after a backup to /etc/wsl.conf.*.bak" on target "podman-machine-default:/etc/wsl.conf"*')
            $transcript | Should -BeLike '*What if: Performing the operation "Make the default Podman connection" on target "podman-machine-default"*'
            @($script:calls).Count | Should -Be 0
            Should -Invoke Write-QuietWslDistributionFile -ModuleName Podman -Times 0 -Exactly
        }

    }

    Context 'templates' {
        It 'copies the named template' {
            $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -WslTemplate podman-own -WorkspaceRoot $root -Podman p
            $report.Template | Should -BeExactly ([IO.Path]::Combine($root, '.wsl', 'podman-own.wsl.conf'))
        }

        It 'fails for a missing template before calling podman' {
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WslTemplate nope -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateMissing: nope.wsl.conf'
            Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
        }

        It 'fails for an invalid template before calling podman' {
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, '.wsl', 'bad.wsl.conf')) -Text "systemd=true`n"
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WslTemplate bad -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateInvalid: bad.wsl.conf: line 1'
            Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
        }

        It 'fails without the shared template' {
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot (New-PodmanWorkspace @{}) -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateMissing: podman-machine-default.wsl.conf'
        }

        It 'fails with WslTemplateMissing without a .wsl directory' {
            $bare = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($bare)
            { Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $bare -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateMissing: podman-machine-default.wsl.conf'
            Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
        }

        It 'prefers the local template of the distribution' {
            $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
            $local = New-PodmanWorkspace @{ 'podman-machine-default.wsl.conf' = "[boot]`nsystemd=true`n"; 'local/podman-dev.wsl.conf' = "[boot]`nsystemd=true`n" }
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -WorkspaceRoot $local -Podman p
            $report.Template | Should -BeExactly ([IO.Path]::Combine($local, '.wsl', 'local', 'podman-dev.wsl.conf'))
        }

        It 'takes the local template that replaces a named shared one' {
            $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
            $local = New-PodmanWorkspace @{ 'podman-machine-default.wsl.conf' = "[boot]`nsystemd=true`n"; 'local/podman-machine-default.wsl.conf' = "[boot]`nsystemd=true`n" }
            $report = Invoke-QuietScriptNewPodmanMachine -Name dev -WslTemplate podman-machine-default -WorkspaceRoot $local -Podman p
            $report.Template | Should -BeExactly ([IO.Path]::Combine($local, '.wsl', 'local', 'podman-machine-default.wsl.conf'))
        }

        It 'reads the templates of this checkout and podman on PATH by default' {
            $script:machine = [pscustomobject]@{ Name = 'podman-machine-default'; Running = $true; Rootful = $false }
            $report = Invoke-QuietScriptNewPodmanMachine
            $report.Template | Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot)), '.wsl', 'podman-machine-default.wsl.conf'))
            Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'podman' -and $Name -ceq 'podman-machine-default' }
        }

        It 'rejects the name <Name>' -ForEach @(@{ Name = '-x' }, @{ Name = 'a b' }, @{ Name = 'a/b' }) {
            { Invoke-QuietScriptNewPodmanMachine -Name $Name -WorkspaceRoot $root -Podman p } | Should -Throw
            Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
        }
    }
}

Describe 'Invoke-QuietScriptSetPodmanMachine' {
    BeforeEach {
        $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
        $script:rows = @([pscustomobject]@{ Kind = 'Distribution'; Name = 'podman-dev'; Target = 'podman-dev:/etc/wsl.conf'; Outcome = 'Updated'; Restart = 'wsl.exe --terminate podman-dev' })
        Mock Get-QuietPodmanMachine -ModuleName Podman { $script:machine }
        Mock Invoke-QuietScriptSetWslConfiguration -ModuleName Podman { $script:rows }
        Mock Stop-QuietWslDistribution -ModuleName Podman { }
        Mock Invoke-QuietPodmanStep -ModuleName Podman { }
    }

    It 'applies the template of the distribution and reports the podman restart of a running machine' {
        $report = @(Invoke-QuietScriptSetPodmanMachine -Name dev -WorkspaceRoot w -Podman p)
        $report.Count | Should -Be 1
        $report[0].Outcome, $report[0].Restart | Should -Be @('Updated', 'podman machine stop dev; podman machine start dev')
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Name -ceq 'dev' }
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter {
            $WorkspaceRoot -ceq 'w' -and $Scope -ceq 'Distributions' -and ($Distribution -join ',') -ceq 'podman-dev' -and !$WhatIf -and !$Confirm
        }
        Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 0 -Exactly
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 0 -Exactly
    }

    It 'reports no restart for a <Outcome> distribution' -ForEach @(@{ Outcome = 'Unchanged' }, @{ Outcome = 'Missing' }, @{ Outcome = 'updated' }) {
        $script:rows[0].Outcome = $Outcome
        $script:rows[0].Restart = $null
        (Invoke-QuietScriptSetPodmanMachine -Name dev -Podman p).Restart | Should -BeNullOrEmpty
    }

    It 'stops the distribution of a stopped machine after reading it and reports no restart' {
        $script:machine.Running = $false
        $script:rows[0].Outcome = 'Created'
        (Invoke-QuietScriptSetPodmanMachine -Name dev -Podman p).Restart | Should -BeNullOrEmpty
        Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Distribution -ceq 'podman-dev' }
    }

    It 'stops the distribution of a stopped machine when the configuration fails' {
        $script:machine.Running = $false
        Mock Invoke-QuietScriptSetWslConfiguration -ModuleName Podman { throw 'WslTemplateMissing: podman-dev.wsl.conf' }
        { Invoke-QuietScriptSetPodmanMachine -Name dev -Podman p } | Should -Throw -ExpectedMessage 'WslTemplateMissing: podman-dev.wsl.conf'
        Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 1 -Exactly
    }

    It 'maps <Name> to its distribution <Distribution>' -ForEach @(@{ Name = 'podman-machine-default'; Distribution = 'podman-machine-default' }, @{ Name = 'serard-lab'; Distribution = 'podman-serard-lab' }) {
        $script:machine.Name = $Name
        $null = Invoke-QuietScriptSetPodmanMachine -Name $Name -Podman p
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { ($Distribution -join ',') -ceq $Distribution }
    }

    It 'uses podman-machine-default, this checkout and podman on PATH by default' {
        $null = Invoke-QuietScriptSetPodmanMachine
        $expected = [IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot))
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'podman' -and $Name -ceq 'podman-machine-default' }
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $expected }
    }

    It 'fails for a machine Podman does not know, before reading anything' {
        $script:machine = $null
        { Invoke-QuietScriptSetPodmanMachine -Name dev -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineMissing: dev'
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 0 -Exactly
        Should -Invoke Stop-QuietWslDistribution -ModuleName Podman -Times 0 -Exactly
    }

    It 'makes the <Case> connection the default after the configuration' -ForEach @(
        @{ Case = 'rootless'; Rootful = $false; Connection = 'dev' }
        @{ Case = 'rootful'; Rootful = $true; Connection = 'dev-root' }
    ) {
        $script:machine.Rootful = $Rootful
        $report = @(Invoke-QuietScriptSetPodmanMachine -Name dev -Default -Podman p)
        $report.Kind | Should -Be @('Distribution', 'Connection')
        $report[1].Name, $report[1].Target, $report[1].Outcome | Should -Be @($Connection, 'podman system connection default', 'Default')
        $report[1].Restart | Should -BeNullOrEmpty
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly -ParameterFilter {
            $Podman -ceq 'p' -and ($ArgumentList -join ' ') -ceq "system connection default $Connection" -and $Code -ceq 'PodmanConnectionDefaultFailed' -and $Name -ceq 'dev' -and $TimeoutSeconds -eq 60
        }
    }

    It 'previews the configuration and the default without changing them' {
        $transcript = Get-Transcript { Invoke-QuietScriptSetPodmanMachine -Name dev -Default -Podman p -WhatIf }
        $transcript | Should -BeLike '*What if: Performing the operation "Make the default Podman connection" on target "dev"*'
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WhatIf -eq $true -and !$Confirm }
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 0 -Exactly
    }

    It 'passes -Confirm on to the configuration' {
        $null = Invoke-QuietScriptSetPodmanMachine -Name dev -Podman p -Confirm:$true -WhatIf
        Should -Invoke Invoke-QuietScriptSetWslConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Confirm -eq $true }
    }

    It 'rejects the name <Name>' -ForEach @(@{ Name = '-x' }, @{ Name = 'a b' }, @{ Name = 'a/b' }) {
        { Invoke-QuietScriptSetPodmanMachine -Name $Name -Podman p } | Should -Throw
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
    }
}

Describe 'Resolve-QuietPodmanMachineName' {
    BeforeEach {
        $script:configured = 'serard-lab'
        Mock Get-QuietContainerConfiguration -ModuleName Podman { [pscustomobject]@{ Machine = $script:configured } }
    }

    It 'keeps a name given, without reading the configuration' {
        Resolve-QuietPodmanMachineName -Name dev -WorkspaceRoot w | Should -BeExactly 'dev'
        Should -Invoke Get-QuietContainerConfiguration -ModuleName Podman -Times 0 -Exactly
    }

    It 'reads the configured machine of the checkout' {
        Resolve-QuietPodmanMachineName -Name '' -WorkspaceRoot w | Should -BeExactly 'serard-lab'
        Should -Invoke Get-QuietContainerConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq 'w' }
    }

    It 'falls back on podman-machine-default' {
        $script:configured = ''
        Resolve-QuietPodmanMachineName -WorkspaceRoot w | Should -BeExactly 'podman-machine-default'
    }
}

Describe 'Get-QuietPodmanMachineLifecyclePlan' {
    BeforeEach {
        $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
        Mock Get-QuietContainerConfiguration -ModuleName Podman { [pscustomobject]@{ Machine = 'serard-lab' } }
        Mock Get-QuietPodmanMachine -ModuleName Podman { $script:machine }
        Mock Invoke-QuietPodmanStep -ModuleName Podman { }
    }

    It 'plans <Verb> on a running=<Running> machine' -ForEach @(
        @{ Verb = 'Start'; Running = $false; Steps = @('start'); Outcome = 'Started'; Operation = 'Start the Podman machine' }
        @{ Verb = 'Start'; Running = $true; Steps = @(); Outcome = 'Unchanged'; Operation = $null }
        @{ Verb = 'Stop'; Running = $true; Steps = @('stop'); Outcome = 'Stopped'; Operation = 'Stop the Podman machine' }
        @{ Verb = 'Stop'; Running = $false; Steps = @(); Outcome = 'Unchanged'; Operation = $null }
        @{ Verb = 'Restart'; Running = $true; Steps = @('stop', 'start'); Outcome = 'Restarted'; Operation = 'Restart the Podman machine' }
        @{ Verb = 'Restart'; Running = $false; Steps = @('start'); Outcome = 'Started'; Operation = 'Start the Podman machine' }
    ) {
        $script:machine.Running = $Running
        $plan = Get-QuietPodmanMachineLifecyclePlan -Action $Verb -Name dev -WorkspaceRoot w -Podman p
        $plan.Name, $plan.Connection, $plan.Running, $plan.Outcome, $plan.Operation | Should -Be @('dev', 'dev', $Running, $Outcome, $Operation)
        @($plan.Steps) | Should -Be $Steps
        $plan.Steps.GetType() | Should -Be ([string[]])
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Name -ceq 'dev' }
        Should -Invoke Get-QuietContainerConfiguration -ModuleName Podman -Times 0 -Exactly
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 0 -Exactly
    }

    It 'names the root connection of a rootful machine' {
        $script:machine.Rootful = $true
        (Get-QuietPodmanMachineLifecyclePlan -Action Stop -Name dev -WorkspaceRoot w -Podman p).Connection | Should -BeExactly 'dev-root'
    }

    It 'plans for the configured machine without a name' {
        $null = Get-QuietPodmanMachineLifecyclePlan -Action Stop -Name '' -WorkspaceRoot w -Podman p
        Should -Invoke Get-QuietContainerConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq 'w' }
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Name -ceq 'serard-lab' }
    }

    It 'fails for a machine Podman does not know' {
        $script:machine = $null
        { Get-QuietPodmanMachineLifecyclePlan -Action Start -Name dev -WorkspaceRoot w -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineMissing: dev'
    }

    It 'rejects the action <Verb>' -ForEach @(@{ Verb = 'Reboot' }, @{ Verb = 'start' }) {
        { Get-QuietPodmanMachineLifecyclePlan -Action $Verb -Name dev -WorkspaceRoot w -Podman p } | Should -Throw
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
    }
}

Describe 'Invoke-QuietPodmanMachinePlan' {
    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        Mock Invoke-QuietPodmanStep -ModuleName Podman { $script:calls.Add(($ArgumentList -join ' ')) }
    }

    It 'runs <Steps> and reports running=<After>' -ForEach @(
        @{ Steps = @('stop', 'start'); Running = $true; After = $true }
        @{ Steps = @('stop'); Running = $true; After = $false }
        @{ Steps = @('start'); Running = $false; After = $true }
        @{ Steps = @(); Running = $false; After = $false }
    ) {
        $plan = [pscustomobject]@{ Name = 'dev'; Connection = 'dev-root'; Running = $Running; Steps = [string[]]$Steps; Outcome = 'O' }
        $report = Invoke-QuietPodmanMachinePlan -Plan $plan -Podman p
        $report.Name, $report.Connection, $report.Outcome, $report.Running | Should -Be @('dev', 'dev-root', 'O', $After)
        @($script:calls) | Should -Be @($Steps | ForEach-Object { "machine $_ dev" })
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times $Steps.Count -Exactly -ParameterFilter {
            $Podman -ceq 'p' -and $Name -ceq 'dev' -and $Code -ceq $(if ($ArgumentList[1] -ceq 'start') { 'PodmanMachineStartFailed' } else { 'PodmanMachineStopFailed' })
        }
    }

    It 'rejects a malformed restart before executing its valid first step' {
        $plan = [pscustomobject]@{ Name='dev'; Connection='dev'; Running=$true; Steps=@('stop','Start'); Outcome='Restarted' }
        { Invoke-QuietPodmanMachinePlan -Plan $plan -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineStepInvalid'
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 0 -Exactly
    }

    It 'skips the start of a restart whose stop fails' {
        Mock Invoke-QuietPodmanStep -ModuleName Podman { throw "$Code`: $Name`: exit 125: broken" }
        $plan = [pscustomobject]@{ Name = 'dev'; Connection = 'dev'; Running = $true; Steps = [string[]]@('stop', 'start'); Outcome = 'Restarted' }
        { Invoke-QuietPodmanMachinePlan -Plan $plan -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineStopFailed: dev: exit 125: broken'
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly
    }
}

Describe '<Command>' -ForEach @(
    @{ Command = 'Invoke-QuietScriptStartPodmanMachine'; Verb = 'Start'; Running = $false; Steps = @('machine start dev'); Outcome = 'Started'; Operation = 'Start the Podman machine' }
    @{ Command = 'Invoke-QuietScriptStopPodmanMachine'; Verb = 'Stop'; Running = $true; Steps = @('machine stop dev'); Outcome = 'Stopped'; Operation = 'Stop the Podman machine' }
    @{ Command = 'Invoke-QuietScriptRestartPodmanMachine'; Verb = 'Restart'; Running = $true; Steps = @('machine stop dev', 'machine start dev'); Outcome = 'Restarted'; Operation = 'Restart the Podman machine' }
) {
    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $Running; Rootful = $false }
        Mock Get-QuietContainerConfiguration -ModuleName Podman { [pscustomobject]@{ Machine = 'serard-lab' } }
        Mock Get-QuietPodmanMachine -ModuleName Podman { $script:machine }
        Mock Invoke-QuietPodmanStep -ModuleName Podman { $script:calls.Add(($ArgumentList -join ' ')) }
    }

    It 'runs the <Verb> steps' {
        $report = & $Command -Name dev -WorkspaceRoot w -Podman p
        @($script:calls) | Should -Be $Steps
        $report.Outcome | Should -BeExactly $Outcome
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Name -ceq 'dev' }
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times $Steps.Count -Exactly -ParameterFilter { $Podman -ceq 'p' }
    }

    It 'previews <Verb> as one operation and returns nothing' {
        $transcript = Get-Transcript { & $Command -Name dev -Podman p -WhatIf }
        $transcript | Should -BeLike "*What if: Performing the operation `"$Operation`" on target `"dev`"*"
        $transcript | Should -Not -BeLike '*What if:*What if:*'
        & $Command -Name dev -Podman p -WhatIf | Should -BeNullOrEmpty
        @($script:calls).Count | Should -Be 0
    }

    It 'asks nothing and reports Unchanged when the machine is already there' {
        $script:machine.Running = !$Running
        if ($Verb -ceq 'Restart') { $script:machine.Running = $false; $expected = 'Started' } else { $expected = 'Unchanged' }
        $report = & $Command -Name dev -Podman p -Confirm:$false
        $report.Outcome | Should -BeExactly $expected
        if ($expected -ceq 'Unchanged') {
            @($script:calls).Count | Should -Be 0
            (Get-Transcript { & $Command -Name dev -Podman p -WhatIf }) | Should -Not -BeLike '*What if:*'
        }
    }

    It 'acts on the configured machine of this checkout with podman on PATH by default' {
        $null = & $Command -WhatIf
        $expected = [IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot))
        Should -Invoke Get-QuietContainerConfiguration -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $expected }
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'podman' -and $Name -ceq 'serard-lab' }
    }

    It 'fails for a machine Podman does not know' {
        $script:machine = $null
        { & $Command -Name dev -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineMissing: dev'
        @($script:calls).Count | Should -Be 0
    }

    It 'rejects the name <Name>' -ForEach @(@{ Name = '-x' }, @{ Name = 'a b' }) {
        { & $Command -Name $Name -Podman p } | Should -Throw
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
    }
}

Describe 'Invoke-QuietScriptSwitchPodman' {
    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $true; Rootful = $false }
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        $script:local = [IO.Path]::Combine($root, '.container.local.yaml')
        Mock Read-QuietContainerConfigurationFile -ModuleName Podman { [ordered]@{} }
        Mock Get-QuietPodmanMachine -ModuleName Podman { $script:machine }
        Mock Invoke-QuietPodmanStep -ModuleName Podman { $script:calls.Add(($ArgumentList -join ' ')) }
    }

    It 'creates .container.local.yaml for a running machine' {
        $report = Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p
        $report.Name, $report.Connection, $report.Configuration, $report.Outcome | Should -Be @('dev', 'dev', $local, 'Created')
        $report.Running, $report.Started, $report.Default | Should -Be @($true, $false, $false)
        [IO.File]::ReadAllBytes($local) | Should -Be ([Text.Encoding]::UTF8.GetBytes("# This machine's overrides of .container.yaml, key by key. Ignored by Git.`nschema: 1`n`nmachine: dev`n")) -Because 'the file is UTF-8 without a BOM, with LF'
        @($script:calls).Count | Should -Be 0
        Should -Invoke Read-QuietContainerConfigurationFile -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $root -and $Path -ceq $local }
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'p' -and $Name -ceq 'dev' }
    }

    It 'replaces the machine of an existing file' {
        $null = New-QuietTestFile -Path $local -Text "schema: 1`nmachine: old`n"
        (Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p).Outcome | Should -BeExactly 'Updated'
        [IO.File]::ReadAllText($local) | Should -BeExactly "schema: 1`nmachine: dev`n"
    }

    It 'replaces a name that differs only in case' {
        $null = New-QuietTestFile -Path $local -Text "schema: 1`nmachine: DEV`n"
        (Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p).Outcome | Should -BeExactly 'Updated'
        [IO.File]::ReadAllText($local) | Should -BeExactly "schema: 1`nmachine: dev`n"
    }

    It 'leaves a file that already names the machine unchanged' {
        $null = New-QuietTestFile -Path $local -Text "schema: 1`nmachine: dev`n"
        $before = [IO.File]::GetLastWriteTimeUtc($local)
        (Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p).Outcome | Should -BeExactly 'Unchanged'
        [IO.File]::GetLastWriteTimeUtc($local) | Should -Be $before
    }

    It 'starts a stopped machine for -Start, then makes its <Case> connection the default' -ForEach @(
        @{ Case = 'rootless'; Rootful = $false; Connection = 'dev' }
        @{ Case = 'rootful'; Rootful = $true; Connection = 'dev-root' }
    ) {
        $script:machine = [pscustomobject]@{ Name = 'dev'; Running = $false; Rootful = $Rootful }
        $report = Invoke-QuietScriptSwitchPodman -Name dev -Start -Default -WorkspaceRoot $root -Podman p
        @($script:calls) | Should -Be @('machine start dev', "system connection default $Connection")
        $report.Connection, $report.Running, $report.Started, $report.Default | Should -Be @($Connection, $true, $true, $true)
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Code -ceq 'PodmanMachineStartFailed' -and $Name -ceq 'dev' -and $Podman -ceq 'p' }
        Should -Invoke Invoke-QuietPodmanStep -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Code -ceq 'PodmanConnectionDefaultFailed' -and $Name -ceq 'dev' -and $TimeoutSeconds -eq 60 }
    }

    It 'switches to a stopped machine without starting it, and says so' {
        $script:machine.Running = $false
        $report = Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p
        $report.Outcome, $report.Running, $report.Started | Should -Be @('Created', $false, $false)
        @($script:calls).Count | Should -Be 0
    }

    It 'does not start a running machine for -Start' {
        $null = Invoke-QuietScriptSwitchPodman -Name dev -Start -WorkspaceRoot $root -Podman p
        @($script:calls).Count | Should -Be 0
    }

    It 'fails for a machine Podman does not know, writing nothing' {
        $script:machine = $null
        { Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'PodmanMachineMissing: dev'
        [IO.File]::Exists($local) | Should -BeFalse
    }

    It 'fails for an invalid configuration before calling podman, and keeps it' {
        $null = New-QuietTestFile -Path $local -Text "schema: 2`n"
        Mock Read-QuietContainerConfigurationFile -ModuleName Podman { throw 'ContainerConfigurationSchemaInvalid: .container.local.yaml' }
        { Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p } | Should -Throw -ExpectedMessage 'ContainerConfigurationSchemaInvalid: .container.local.yaml'
        [IO.File]::ReadAllText($local) | Should -BeExactly "schema: 2`n"
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
    }

    It 'previews every change and writes nothing' {
        $script:machine.Running = $false
        $transcript = Get-Transcript { Invoke-QuietScriptSwitchPodman -Name dev -Start -Default -WorkspaceRoot $root -Podman p -WhatIf }
        $transcript | Should -BeLike '*What if: Performing the operation "Start the Podman machine" on target "dev"*'
        $transcript | Should -BeLike ('*What if: Performing the operation "Set machine: dev" on target "' + $local + '"*')
        $transcript | Should -BeLike '*What if: Performing the operation "Make the default Podman connection" on target "dev"*'
        (Invoke-QuietScriptSwitchPodman -Name dev -WorkspaceRoot $root -Podman p -WhatIf).Outcome | Should -BeNullOrEmpty
        [IO.File]::Exists($local) | Should -BeFalse
        @($script:calls).Count | Should -Be 0
    }

    It 'uses this checkout and podman on PATH by default' {
        Mock Get-QuietPodmanMachine -ModuleName Podman { }
        { Invoke-QuietScriptSwitchPodman -Name dev } | Should -Throw -ExpectedMessage 'PodmanMachineMissing: dev'
        $expected = [IO.Path]::GetDirectoryName((Get-QuietTestScriptsRoot))
        Should -Invoke Read-QuietContainerConfigurationFile -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $expected -and $Path -ceq [IO.Path]::Combine($expected, '.container.local.yaml') }
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 1 -Exactly -ParameterFilter { $Podman -ceq 'podman' }
    }

    It 'rejects the name <Name>' -ForEach @(@{ Name = '-x' }, @{ Name = 'a b' }, @{ Name = '' }) {
        { Invoke-QuietScriptSwitchPodman -Name $Name -WorkspaceRoot $root -Podman p } | Should -Throw
        Should -Invoke Get-QuietPodmanMachine -ModuleName Podman -Times 0 -Exactly
    }
}
