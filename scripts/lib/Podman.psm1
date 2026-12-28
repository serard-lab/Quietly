#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietPodmanWslDistributionName {
    <#
    .SYNOPSIS
    Returns the WSL distribution that holds a Podman machine: the machine name, prefixed with 'podman-' unless it
    already starts with 'podman'.
    .PARAMETER Name
    Podman machine name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    if($Name.StartsWith('podman',[StringComparison]::Ordinal)){return $Name}
    'podman-'+$Name
}

function Invoke-QuietPodmanCommand {
    <#
    .SYNOPSIS
    Runs podman and returns {Outcome, ExitCode, Output, Error}: its standard output lines and the first line of its
    standard error.
    .PARAMETER Podman
    Podman executable.
    .PARAMETER ArgumentList
    Exact podman argument vector.
    .PARAMETER TimeoutSeconds
    Deadline of the command.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Podman,[Parameter(Mandatory)][string[]]$ArgumentList,[ValidateRange(1,7200)][int]$TimeoutSeconds=120)
    $state=[pscustomobject]@{Output=[Collections.Generic.List[string]]::new();Error=$null}
    try{
        $result=Invoke-CiProcess -FilePath $Podman -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds -State $state -OnOutput {param($record,$state)
            if($record.Stream -ceq 'stdout'){$state.Output.Add($record.Text)}elseif($null -eq $state.Error -and $record.Text.Trim().Length){$state.Error=$record.Text.Trim()}
        }
    }
    catch [Management.Automation.CommandNotFoundException]{throw ('PodmanUnavailable: '+$Podman+' was not found.')}
    [pscustomobject]@{Outcome=$result.Outcome;ExitCode=$result.ExitCode;Output=[string[]]$state.Output.ToArray();Error=$state.Error}
}

function Get-QuietPodmanMachineName {
    <#
    .SYNOPSIS
    Returns the names of the Podman machines, in the order of 'podman machine list'.
    .PARAMETER Podman
    Podman executable.
    .PARAMETER TimeoutSeconds
    Deadline of the listing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Podman,[ValidateRange(1,7200)][int]$TimeoutSeconds=120)
    $list=Invoke-QuietPodmanCommand -Podman $Podman -ArgumentList @('machine','list','--format','json') -TimeoutSeconds $TimeoutSeconds
    if($list.Outcome -cne 'Success'){throw ('PodmanMachineListFailed: exit '+$list.ExitCode+': '+$list.Error)}
    # ConvertFrom-Json joins the piped lines into one document.
    @($list.Output | ConvertFrom-Json -NoEnumerate | ForEach-Object {$_}) | ForEach-Object {[string]$_.Name}
}

function Get-QuietPodmanMachineCompletion {
    <#
    .SYNOPSIS
    Returns the Podman machines whose name starts with a typed word, ignoring case, for the Tab completion of a
    machine name.
    .DESCRIPTION
    Lists the machines with a deadline of 15 seconds, since completion waits for it. Returns nothing when podman is
    missing or fails, and writes the reason to the verbose stream.
    .PARAMETER Argument
    $PSBoundParameters of the completer block. wordToComplete is the text typed so far; empty completes every machine.
    fakeBoundParameters holds the parameters typed so far: its Podman entry is the executable, podman without one.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Argument)
    $podman=[string]($Argument['fakeBoundParameters']['Podman'] ?? 'podman')
    $names=@(try{Get-QuietPodmanMachineName -Podman $podman -TimeoutSeconds 15}catch{Write-Verbose ('No Podman machine completion: '+$_.Exception.Message)})
    $names | Where-Object {$_.StartsWith($Argument['wordToComplete'],[StringComparison]::OrdinalIgnoreCase)}
}

function Get-QuietPodmanMachine {
    <#
    .SYNOPSIS
    Returns the Podman machine of a name, {Name, Running, Rootful}, or $null when there is none.
    .DESCRIPTION
    Reads 'podman machine inspect' when 'podman machine list' names the machine; the name is compared exactly.
    .PARAMETER Podman
    Podman executable.
    .PARAMETER Name
    Podman machine name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Podman,[Parameter(Mandatory)][string]$Name)
    if(@(Get-QuietPodmanMachineName -Podman $Podman) -cnotcontains $Name){return}
    $inspect=Invoke-QuietPodmanCommand -Podman $Podman -ArgumentList @('machine','inspect',$Name)
    if($inspect.Outcome -cne 'Success'){throw ('PodmanMachineInspectFailed: '+$Name+': exit '+$inspect.ExitCode+': '+$inspect.Error)}
    $machine=@($inspect.Output | ConvertFrom-Json -NoEnumerate | ForEach-Object {$_})[0]
    [pscustomobject]@{Name=$Name;Running=($machine.State -ceq 'running');Rootful=($machine.Rootful -eq $true)}
}

function Invoke-QuietPodmanStep {
    <#
    .SYNOPSIS
    Runs one podman command that changes a machine and fails with a code, the machine and the first error line.
    .PARAMETER Podman
    Podman executable.
    .PARAMETER ArgumentList
    Exact podman argument vector.
    .PARAMETER Code
    Error code raised when the command fails.
    .PARAMETER Name
    Podman machine name used in the error.
    .PARAMETER TimeoutSeconds
    Deadline of the command.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Podman,[Parameter(Mandatory)][string[]]$ArgumentList,[Parameter(Mandatory)][string]$Code,[Parameter(Mandatory)][string]$Name,[ValidateRange(1,7200)][int]$TimeoutSeconds=600)
    $result=Invoke-QuietPodmanCommand -Podman $Podman -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds
    if($result.Outcome -cne 'Success'){throw ($Code+': '+$Name+': exit '+$result.ExitCode+': '+$result.Error)}
}

function Invoke-QuietScriptNewPodmanMachine {
    <#
    .SYNOPSIS
    Creates a Podman machine on WSL, copies its WSL template to /etc/wsl.conf, and can make it the default.
    .DESCRIPTION
    An existing machine is kept, never resized: a sizing parameter then fails with PodmanMachineExists. A new machine
    is created by 'podman machine init' without starting it, and its WSL distribution must then be registered.
    The template is .wsl/<WslTemplate>.wsl.conf, or .wsl/local/<WslTemplate>.wsl.conf which replaces it: by default
    the one of the machine's distribution when it exists, otherwise podman-machine-default. It is copied whole, as Set-WslConfiguration.ps1 does, after a backup of a
    different file. Reading the distribution starts it: when the machine was not running, the distribution is then
    terminated, so that Podman starts it with its own services. A running machine is left running; a change then
    reports the restart that applies it, which Restart-PodmanMachine.ps1 performs. The machine is never started or
    stopped here: Start-PodmanMachine.ps1 and Stop-PodmanMachine.ps1 do. -Default makes the machine's connection, or
    its '-root' connection when it is rootful, the default connection. Each change asks ShouldProcess; declining the
    creation returns nothing. Returns {Name, Distribution, Machine, Template, WslConfiguration, Connection, Default,
    Restart}: Machine is Created or Existing, WslConfiguration Created, Updated or Unchanged.
    .PARAMETER Name
    Podman machine name; defaults to podman-machine-default.
    .PARAMETER Cpus
    CPUs of a new machine; Podman's default when 0.
    .PARAMETER MemoryMB
    Memory of a new machine in MiB; Podman's default when 0.
    .PARAMETER DiskSizeGB
    Disk size of a new machine in GiB; Podman's default when 0.
    .PARAMETER Rootful
    Makes a new machine prefer rootful containers.
    .PARAMETER Default
    Makes the machine the default Podman connection.
    .PARAMETER WslTemplate
    Name of the .wsl/<name>.wsl.conf template to copy.
    .PARAMETER WorkspaceRoot
    Checkout holding the .wsl directory; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name='podman-machine-default',
        [ValidateRange(0,1024)][int]$Cpus,
        [ValidateRange(0,1048576)][int]$MemoryMB,
        [ValidateRange(0,65536)][int]$DiskSizeGB,
        [switch]$Rootful,
        [switch]$Default,
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$WslTemplate,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $distribution=Get-QuietPodmanWslDistributionName -Name $Name
    $templates=@(if([IO.Directory]::Exists([IO.Path]::Combine($WorkspaceRoot,'.wsl'))){Get-QuietWslTemplate -WorkspaceRoot $WorkspaceRoot | Where-Object {$_.Kind -ceq 'Distribution'}})
    if(!$WslTemplate){
        $WslTemplate=if(@($templates | Where-Object {$_.Name -ceq $distribution}).Count){$distribution}else{'podman-machine-default'}
    }
    $found=@($templates | Where-Object {$_.Name -ceq $WslTemplate})
    if(!$found.Count){throw ('WslTemplateMissing: '+$WslTemplate+'.wsl.conf')}
    $template=$found[0].Path
    # Validated before any machine is created.
    $text=Get-QuietWslTemplateText -Path $template
    $report=[pscustomobject]@{Name=$Name;Distribution=$distribution;Machine='Existing';Template=$template;WslConfiguration=$null;Connection=$null;Default=$false;Restart=$null}
    $machine=Get-QuietPodmanMachine -Podman $Podman -Name $Name
    if($null -ne $machine){
        $sizing=@('Cpus','MemoryMB','DiskSizeGB','Rootful') | Where-Object {$PSBoundParameters.ContainsKey($_)}
        if(@($sizing).Count){throw ('PodmanMachineExists: '+$Name+': '+(@($sizing) -join ', ')+' only apply to a new machine')}
    }else{
        $arguments=[Collections.Generic.List[string]]::new()
        $arguments.AddRange([string[]]@('machine','init'))
        if($Cpus){$arguments.AddRange([string[]]@('--cpus',[string]$Cpus))}
        if($MemoryMB){$arguments.AddRange([string[]]@('--memory',[string]$MemoryMB))}
        if($DiskSizeGB){$arguments.AddRange([string[]]@('--disk-size',[string]$DiskSizeGB))}
        if($Rootful){$arguments.Add('--rootful')}
        $arguments.Add($Name)
        if(!$PSCmdlet.ShouldProcess($Name,'Create the Podman machine: podman '+($arguments -join ' '))){return}
        # Creating a machine downloads and imports its image.
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList $arguments.ToArray() -Code 'PodmanMachineInitFailed' -Name $Name -TimeoutSeconds 3600
        if(@(Get-QuietWslDistribution) -cnotcontains $distribution){throw ('PodmanMachineDistributionMissing: '+$distribution)}
        $report.Machine='Created'
        $machine=[pscustomobject]@{Name=$Name;Running=$false;Rootful=$Rootful.IsPresent}
    }
    $path='/etc/wsl.conf'
    $current=Read-QuietWslDistributionFile -Distribution $distribution -Path $path
    if($null -ne $current -and $text -ceq $current){$report.WslConfiguration='Unchanged'}
    else{
        $backup=$path+'.'+[DateTime]::UtcNow.ToString('yyyyMMdd\THHmmss\Z',[Globalization.CultureInfo]::InvariantCulture)+'.bak'
        if($PSCmdlet.ShouldProcess($distribution+':'+$path,'Replace with '+$template+' after a backup to '+$backup)){
            Write-QuietWslDistributionFile -Distribution $distribution -Path $path -Text $text -Backup $backup
            $report.WslConfiguration=if($null -eq $current){'Created'}else{'Updated'}
            if($machine.Running){$report.Restart='podman machine stop '+$Name+'; podman machine start '+$Name}
        }
    }
    # The read started a stopped distribution: Podman must start it itself, with its gvproxy and its API forwarding.
    if(!$machine.Running){Stop-QuietWslDistribution -Distribution $distribution}
    $report.Connection=if($machine.Rootful){$Name+'-root'}else{$Name}
    if($Default -and $PSCmdlet.ShouldProcess($report.Connection,'Make the default Podman connection')){
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList @('system','connection','default',$report.Connection) -Code 'PodmanConnectionDefaultFailed' -Name $Name -TimeoutSeconds 60
        $report.Default=$true
    }
    $report
}

function Invoke-QuietScriptSetPodmanMachine {
    <#
    .SYNOPSIS
    Applies the WSL template of an existing Podman machine and can make it the default connection.
    .DESCRIPTION
    The machine must exist (PodmanMachineMissing). Its distribution gets .wsl/<distribution>.wsl.conf through
    Invoke-QuietScriptSetWslConfiguration, with the rules of Set-WslConfiguration.ps1: the template must exist, it is
    copied whole after a backup, and an unchanged file is not written. Reading the distribution starts it: when the
    machine was not running, the distribution is then terminated, so that Podman starts it with its own services.
    A change to a running machine reports the Podman restart that applies it; a stopped machine applies it at its next
    start. -Default makes the machine's connection, or its '-root' connection when it is rootful, the default
    connection. Returns the {Kind, Name, Target, Outcome, Restart} rows of Set-WslConfiguration.ps1, then a row of
    Kind Connection and Outcome Default; a change declined by -WhatIf or -Confirm returns no row.
    .PARAMETER Name
    Podman machine name; defaults to podman-machine-default.
    .PARAMETER Default
    Makes the machine the default Podman connection.
    .PARAMETER WorkspaceRoot
    Checkout holding the .wsl directory; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name='podman-machine-default',
        [switch]$Default,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $machine=Get-QuietPodmanMachine -Podman $Podman -Name $Name
    if($null -eq $machine){throw ('PodmanMachineMissing: '+$Name)}
    $distribution=Get-QuietPodmanWslDistributionName -Name $Name
    # Preferences do not cross module boundaries: the preview mode is passed on explicitly.
    $preview=@{WhatIf=[bool]$WhatIfPreference}
    if($ConfirmPreference -eq 'Low'){$preview.Confirm=$true}
    try{
        foreach($row in @(Invoke-QuietScriptSetWslConfiguration -WorkspaceRoot $WorkspaceRoot -Scope Distributions -Distribution $distribution @preview)){
            if($row.Outcome -cin @('Created','Updated')){$row.Restart=if($machine.Running){'podman machine stop '+$Name+'; podman machine start '+$Name}}
            $row
        }
    }finally{
        # The read started a stopped distribution: Podman must start it itself, with its gvproxy and its API forwarding.
        if(!$machine.Running){Stop-QuietWslDistribution -Distribution $distribution}
    }
    $connection=if($machine.Rootful){$Name+'-root'}else{$Name}
    if($Default -and $PSCmdlet.ShouldProcess($connection,'Make the default Podman connection')){
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList @('system','connection','default',$connection) -Code 'PodmanConnectionDefaultFailed' -Name $Name -TimeoutSeconds 60
        [pscustomobject]@{Kind='Connection';Name=$connection;Target='podman system connection default';Outcome='Default';Restart=$null}
    }
}

function Resolve-QuietPodmanMachineName {
    <#
    .SYNOPSIS
    Returns the Podman machine to act on: the name given, else the 'machine' of the checkout configuration, else
    podman-machine-default.
    .PARAMETER Name
    Podman machine name; empty reads the configuration.
    .PARAMETER WorkspaceRoot
    Checkout holding .container.yaml and .container.local.yaml.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name,[Parameter(Mandatory)][string]$WorkspaceRoot)
    if($Name){return $Name}
    $configured=[string](Get-QuietContainerConfiguration -WorkspaceRoot $WorkspaceRoot).Machine
    if($configured){return $configured}
    'podman-machine-default'
}

function Get-QuietPodmanMachineLifecyclePlan {
    <#
    .SYNOPSIS
    Plans the start, stop or restart of an existing Podman machine, without changing it.
    .DESCRIPTION
    The machine must exist (PodmanMachineMissing). Start starts a stopped machine, Stop stops a running one, and
    Restart stops a running machine and starts it again, or starts a stopped one: a restart applies a changed WSL
    configuration. Returns {Name, Connection, Running, Steps, Outcome, Operation}: Steps are the 'podman machine'
    verbs to run, none for a machine already in the asked state, whose Outcome is Unchanged; otherwise Outcome is
    Started, Stopped or Restarted, and Operation the one ShouldProcess text of the plan.
    .PARAMETER Action
    Start, Stop or Restart, compared case-sensitively.
    .PARAMETER Name
    Podman machine name; empty for the configured machine, else podman-machine-default.
    .PARAMETER WorkspaceRoot
    Checkout holding the container configuration.
    .PARAMETER Podman
    Podman executable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Start','Stop','Restart',IgnoreCase=$false)][string]$Action,
        [AllowEmptyString()][string]$Name,
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [Parameter(Mandatory)][string]$Podman
    )
    $Name=Resolve-QuietPodmanMachineName -Name $Name -WorkspaceRoot $WorkspaceRoot
    $machine=Get-QuietPodmanMachine -Podman $Podman -Name $Name
    if($null -eq $machine){throw ('PodmanMachineMissing: '+$Name)}
    $steps=[string[]]@(switch -CaseSensitive ($Action){
        'Start'{if(!$machine.Running){'start'}}
        'Stop'{if($machine.Running){'stop'}}
        'Restart'{if($machine.Running){'stop'};'start'}
    })
    $outcome,$operation=if(!$steps.Count){'Unchanged',$null}
    elseif($steps.Count -eq 2){'Restarted','Restart the Podman machine'}
    # PSMutant-Equivalent: -ccontains -> -contains: The lifecycle switch emits only the lowercase literals start and stop.
    elseif($steps -ccontains 'start'){'Started','Start the Podman machine'}
    else{'Stopped','Stop the Podman machine'}
    [pscustomobject]@{Name=$Name;Connection=$(if($machine.Rootful){$Name+'-root'}else{$Name});Running=$machine.Running;Steps=$steps;Outcome=$outcome;Operation=$operation}
}

function Invoke-QuietPodmanMachinePlan {
    <#
    .SYNOPSIS
    Runs the steps of a lifecycle plan in order and returns {Name, Connection, Outcome, Running}.
    .DESCRIPTION
    The caller decides with ShouldProcess before. A failed step raises PodmanMachineStartFailed or
    PodmanMachineStopFailed and skips the steps after it.
    .PARAMETER Plan
    A plan of Get-QuietPodmanMachineLifecyclePlan.
    .PARAMETER Podman
    Podman executable.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Plan,[Parameter(Mandatory)][string]$Podman)
    $running=$Plan.Running
    $operations=@(foreach($step in $Plan.Steps){
        switch -CaseSensitive ($step){
            'start'{[pscustomobject]@{Step=$step;Code='PodmanMachineStartFailed';Running=$true}}
            'stop'{[pscustomobject]@{Step=$step;Code='PodmanMachineStopFailed';Running=$false}}
            default{throw 'PodmanMachineStepInvalid'}
        }
    })
    foreach($operation in $operations){
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList @('machine',$operation.Step,$Plan.Name) -Code $operation.Code -Name $Plan.Name
        $running=$operation.Running
    }
    [pscustomobject]@{Name=$Plan.Name;Connection=$Plan.Connection;Outcome=$Plan.Outcome;Running=$running}
}

function Invoke-QuietScriptStartPodmanMachine {
    <#
    .SYNOPSIS
    Starts an existing Podman machine when it is stopped.
    .DESCRIPTION
    Runs the Start plan of Get-QuietPodmanMachineLifecyclePlan after one ShouldProcess decision; a machine already in
    the asked state needs none. Returns {Name, Connection, Outcome, Running}; a declined or previewed change returns
    nothing.
    .PARAMETER Name
    Podman machine name; defaults to the configured machine, else podman-machine-default.
    .PARAMETER WorkspaceRoot
    Checkout holding the container configuration; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $plan=Get-QuietPodmanMachineLifecyclePlan -Action Start -Name $Name -WorkspaceRoot $WorkspaceRoot -Podman $Podman
    if($plan.Steps.Count -and !$PSCmdlet.ShouldProcess($plan.Name,$plan.Operation)){return}
    Invoke-QuietPodmanMachinePlan -Plan $plan -Podman $Podman
}

function Invoke-QuietScriptStopPodmanMachine {
    <#
    .SYNOPSIS
    Stops an existing Podman machine when it is running.
    .DESCRIPTION
    Runs the Stop plan of Get-QuietPodmanMachineLifecyclePlan after one ShouldProcess decision; a machine already in
    the asked state needs none. Returns {Name, Connection, Outcome, Running}; a declined or previewed change returns
    nothing.
    .PARAMETER Name
    Podman machine name; defaults to the configured machine, else podman-machine-default.
    .PARAMETER WorkspaceRoot
    Checkout holding the container configuration; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $plan=Get-QuietPodmanMachineLifecyclePlan -Action Stop -Name $Name -WorkspaceRoot $WorkspaceRoot -Podman $Podman
    if($plan.Steps.Count -and !$PSCmdlet.ShouldProcess($plan.Name,$plan.Operation)){return}
    Invoke-QuietPodmanMachinePlan -Plan $plan -Podman $Podman
}

function Invoke-QuietScriptRestartPodmanMachine {
    <#
    .SYNOPSIS
    Restarts a running Podman machine, or starts a stopped one, which applies a changed WSL configuration.
    .DESCRIPTION
    Runs the Restart plan of Get-QuietPodmanMachineLifecyclePlan after one ShouldProcess decision; a machine already in
    the asked state needs none. Returns {Name, Connection, Outcome, Running}; a declined or previewed change returns
    nothing.
    .PARAMETER Name
    Podman machine name; defaults to the configured machine, else podman-machine-default.
    .PARAMETER WorkspaceRoot
    Checkout holding the container configuration; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $plan=Get-QuietPodmanMachineLifecyclePlan -Action Restart -Name $Name -WorkspaceRoot $WorkspaceRoot -Podman $Podman
    if($plan.Steps.Count -and !$PSCmdlet.ShouldProcess($plan.Name,$plan.Operation)){return}
    Invoke-QuietPodmanMachinePlan -Plan $plan -Podman $Podman
}

function Invoke-QuietScriptSwitchPodman {
    <#
    .SYNOPSIS
    Makes an existing Podman machine the one the scripts of a checkout use, by writing its name to
    .container.local.yaml; can start it and make it the default Podman connection.
    .DESCRIPTION
    .container.local.yaml is validated first: an invalid file fails and is never rewritten. The machine must exist
    (PodmanMachineMissing). -Start starts it when it is stopped; the scripts refuse a stopped machine. The file gets a
    top-level 'machine: <Name>' line: a missing file is created with 'schema: 1', an existing 'machine' line is
    replaced and the rest of the file is kept, otherwise the line is appended. -Default makes the machine's connection,
    or its '-root' connection when it is rootful, the default connection of Podman itself. A CONTAINER_CONNECTION set
    in the environment still wins over the file. Each change asks ShouldProcess. Returns {Name, Connection,
    Configuration, Outcome, Running, Started, Default}: Outcome is Created, Updated or Unchanged, or null when the
    write was declined.
    .PARAMETER Name
    Podman machine name.
    .PARAMETER Start
    Starts the machine when it is stopped.
    .PARAMETER Default
    Makes the machine the default Podman connection.
    .PARAMETER WorkspaceRoot
    Checkout holding .container.local.yaml; defaults to this checkout.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Name,
        [switch]$Start,
        [switch]$Default,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [string]$Podman='podman'
    )
    $path=[IO.Path]::Combine($WorkspaceRoot,'.container.local.yaml')
    # Validated before podman is called: an invalid file is never rewritten.
    $null=Read-QuietContainerConfigurationFile -WorkspaceRoot $WorkspaceRoot -Path $path
    $current=if([IO.File]::Exists($path)){[IO.File]::ReadAllText($path)}
    $machine=Get-QuietPodmanMachine -Podman $Podman -Name $Name
    if($null -eq $machine){throw ('PodmanMachineMissing: '+$Name)}
    $connection=if($machine.Rootful){$Name+'-root'}else{$Name}
    $report=[pscustomobject]@{Name=$Name;Connection=$connection;Configuration=$path;Outcome=$null;Running=$machine.Running;Started=$false;Default=$false}
    if($Start -and !$machine.Running -and $PSCmdlet.ShouldProcess($Name,'Start the Podman machine')){
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList @('machine','start',$Name) -Code 'PodmanMachineStartFailed' -Name $Name
        $report.Started=$true
        $report.Running=$true
    }
    $text=Format-QuietContainerMachineText -Text $current -Machine $Name
    if($text -ceq $current){$report.Outcome='Unchanged'}
    elseif($PSCmdlet.ShouldProcess($path,'Set machine: '+$Name)){
        [IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))
        $report.Outcome=if($null -eq $current){'Created'}else{'Updated'}
    }
    if($Default -and $PSCmdlet.ShouldProcess($connection,'Make the default Podman connection')){
        Invoke-QuietPodmanStep -Podman $Podman -ArgumentList @('system','connection','default',$connection) -Code 'PodmanConnectionDefaultFailed' -Name $Name -TimeoutSeconds 60
        $report.Default=$true
    }
    $report
}

Export-ModuleMember -Function Get-QuietPodmanWslDistributionName,Invoke-QuietPodmanCommand,Get-QuietPodmanMachineName,Get-QuietPodmanMachineCompletion,Get-QuietPodmanMachine,Invoke-QuietPodmanStep,Invoke-QuietScriptNewPodmanMachine,Invoke-QuietScriptSetPodmanMachine,Resolve-QuietPodmanMachineName,Get-QuietPodmanMachineLifecyclePlan,Invoke-QuietPodmanMachinePlan,Invoke-QuietScriptStartPodmanMachine,Invoke-QuietScriptStopPodmanMachine,Invoke-QuietScriptRestartPodmanMachine,Invoke-QuietScriptSwitchPodman
