#requires -Version 7.7
Set-StrictMode -Version Latest
function ConvertFrom-QuietVagrantMachineReadableLine {
    <#
    .SYNOPSIS
    Parses one --machine-readable line into its timestamp/target/type/data envelope.
    .DESCRIPTION
    Vagrant's escaped-comma token contains a literal comma, so data fields must be scanned
    token-first rather than split on every comma. Escaped newline and carriage-return
    sequences are decoded only after field boundaries have been identified.
    #>
    param([Parameter(Mandatory)][AllowNull()][AllowEmptyString()][string]$Line)
    try {
        $first = $Line.IndexOf(',')
        if ($first -lt 1) { return $null }
        $second = $Line.IndexOf(',', $first + 1)
        if ($second -lt 0) { return $null }
        $third = $Line.IndexOf(',', $second + 1)
        if ($third -lt 0) { return $null }

        $timestampText = $Line.Substring(0, $first)
        $machineText = $Line.Substring($first + 1, $second - $first - 1)
        $type = $Line.Substring($second + 1, $third - $second - 1)
        if ([string]::IsNullOrEmpty($type)) { return $null }

        $fields = [Collections.Generic.List[string]]::new()
        $field = [Text.StringBuilder]::new()
        $data = $Line.Substring($third + 1)
        $escapedComma = '%!(VAGRANT_COMMA)'
        for ($index = 0; $index -lt $data.Length;) {
            if ($data.IndexOf($escapedComma, $index, [StringComparison]::Ordinal) -eq $index) {
                [void]$field.Append(',')
                $index += $escapedComma.Length
                continue
            }
            $character = $data[$index]
            if ($character -ceq ',') {
                $fields.Add($field.ToString())
                [void]$field.Clear()
            } else {
                [void]$field.Append($character)
            }
            $index++
        }
        if ($data.Length -gt 0) { $fields.Add($field.ToString()) }

        for ($index = 0; $index -lt $fields.Count; $index++) {
            $fields[$index] = $fields[$index].Replace('\n', "`n").Replace('\r', "`r")
        }
        [pscustomobject]@{
            Timestamp = [DateTimeOffset]::FromUnixTimeSeconds([long]$timestampText)
            Machine   = if ($machineText) { $machineText } else { $null }
            Type      = $type
            Fields    = @($fields.ToArray())
        }
    } catch {
        return $null
    }
}

function Get-QuietVagrantProvisionerName {
    <#
    .SYNOPSIS
    Infers a provisioner name from an info event, accepting Vagrant's exact machine display prefix.
    .DESCRIPTION
    Real Vagrant 2.4.9 emits "==> web: Running provisioner: shell..." in machine-readable info data.
    A prefix is stripped only when it names the envelope's machine. Unknown channels, foreign machine
    prefixes and incomplete messages do not establish that a provisioner started.
    .PARAMETER MachineEvent
    Parsed machine-readable event.
    .OUTPUTS
    Provisioner name, or null when the event does not establish a provisioner start.
    #>
    param($MachineEvent)
    if($null -eq $MachineEvent -or $MachineEvent.Type -cne 'ui' -or $MachineEvent.Fields.Count -lt 2 -or $MachineEvent.Fields[0] -cne 'info'){return $null}
    $text=[string]$MachineEvent.Fields[1]
    $prefix="==> $($MachineEvent.Machine): "
    if($text.StartsWith($prefix,[StringComparison]::Ordinal)){$text=$text.Substring($prefix.Length)}
    if($text -cmatch '\ARunning provisioner: (?<Provisioner>.+)\.\.\.\z'){return $Matches['Provisioner']}
    return $null
}

function Get-QuietVagrantProviderLabel {
    <#
    .SYNOPSIS
    Returns a short human label for the Vagrant provider actually in effect ('docker' or 'docker via podman'),
    for the -UI header.
    .DESCRIPTION
    Heuristic only, not authoritative: looks at $env:DOCKER_HOST for a path containing 'podman' (the documented
    "sans plugin" wiring points DOCKER_HOST at podman.socket). Does not detect the community `podman` gem path --
    that one still presents itself as the ordinary docker provider to this process. Never throws; falls back to 'docker'.
    .OUTPUTS
    'docker' or 'docker via podman'.
    #>
    if ($env:DOCKER_HOST -and $env:DOCKER_HOST -match 'podman') { return 'docker via podman' }
    return 'docker'
}

function New-QuietVagrantMachineReadablePlan {
    <#
    .SYNOPSIS
    Prepares --machine-readable arguments and callbacks for up and provision. The callbacks emit structured
    events and update the caller's live dashboard lane for each machine. Vagrant controls which provisioners run.
    .DESCRIPTION
    Private, not exported. $Runtime.Emit(...)/$Runtime.Ui below always refer to the OUTER runtime (the one
    created for the caller's own `quiet vagrant up`/`quiet vagrant provision`, whose Listeners/Ui come from their
    own -Listeners/-UI), never $r (the runtime of the prepared native `--machine-readable` command this function
    prepares, whose Ui is always null since -UI is never passed to it). This is what lets
    -Listeners/-UI work on a plain `quiet vagrant up -Listeners {...}` / `quiet -UI vagrant provision` without the
    caller propagating anything explicitly.
    .PARAMETER Runtime
    The outer QuietRuntime for this invocation (its Request carries the caller's own FilePath/ArgumentList/WorkingDirectory).
    .PARAMETER Command
    The business command name to report back ('up' or 'provision'); purely cosmetic, does not affect parsing.
    #>
    param($Runtime, [string]$Command)
    if ($Runtime.Ui) {
        $vagrantfile = [IO.Path]::Combine($Runtime.Request.WorkingDirectory,'Vagrantfile')
        $Runtime.Ui.SetHeader([string[]]@("Project: Quietly Vagrant | Task: $Command", $Runtime.Request.WorkingDirectory, "Vagrantfile path: $vagrantfile", "Mode: $(Get-QuietVagrantProviderLabel)"))
    }
    $lines = [Collections.Generic.List[object]]::new()
    $forward=@{}
    foreach($key in @('Environment','TimeoutSeconds','DrainTimeoutSeconds','ReadBlockBytes','MaxRecordBytes','Transport','TerminalSize','InputText','InputBytes','InputPath','Interaction','CancellationFile','CancellationToken','SuccessExitCodes')) {
        if($Runtime.Request.ContainsKey($key)){$forward[$key]=$Runtime.Request[$key]}
    }
    $arguments = @($Runtime.Request.ArgumentList) + '--machine-readable'
    $parseLine = Get-Command ConvertFrom-QuietVagrantMachineReadableLine -CommandType Function
    $getProvisioner = Get-Command Get-QuietVagrantProvisionerName -CommandType Function
    # Capture the caller runtime under a distinct local name before creating the callback's closure.
    # The callback's second parameter is the nested runtime; keeping the outer instance explicit
    # ensures UI writes always target the caller's dashboard rather than the child invocation.
    $outerRuntime = $Runtime
    $output = {
            param($e, $r)
            if ($e.Stream -ne 'stdout') { return }
            $parsed = & $parseLine $e.Text.TrimEnd("`r")
            if ($null -eq $parsed) { return }   # malformed/unrecognized line -- forward-compatible: never throw on an unknown shape
            [void]$r.Data.Add($parsed)
            $outerRuntime.Emit($parsed.Type,$parsed)   # outer runtime captured by closure, not $r (the nested call's own runtime)

            # Lane model: each machine gets its own lane, keyed by name. Writing to a lane never disturbs any
            # other machine's lane, so interleaved output from several machines never blends onto one line.
            if ($outerRuntime.Ui -and $parsed.Machine) {
                $displayFields = @($parsed.Fields)
                if ($parsed.Type -ceq 'ui' -and $parsed.Fields.Count -ge 2) {
                    $message = [string]$parsed.Fields[1]
                    $machinePrefix = "==> $($parsed.Machine): "
                    if ($message.StartsWith($machinePrefix, [StringComparison]::Ordinal)) {
                        $message = $message.Substring($machinePrefix.Length)
                    }
                    $displayFields = @($message)
                }
                $displayEvent = [pscustomobject]@{
                    Timestamp = $parsed.Timestamp
                    Machine = $parsed.Machine
                    Type = $parsed.Type
                    Fields = $displayFields
                }
                $outerRuntime.Ui.Write($displayEvent, $parsed.Machine)
                $outerRuntime.Ui.NewLine($parsed.Machine)
            }

            $provisionerName=& $getProvisioner $parsed
            if ($null -ne $provisionerName) {
                # --no-provision handling: this branch only ever runs because Vagrant itself emitted this exact
                # line. A caller that passed --no-provision never sees it -- Vagrant simply never writes it -- so
                # there is no `if (-not $noProvision)` here: the absence of this event IS how --no-provision
                # shows up, with zero branching in this handler.
                $provisioner = [pscustomobject]@{ Kind = 'ProvisionerStarted'; Machine = $parsed.Machine; Provisioner = $provisionerName; Timestamp = $parsed.Timestamp }
                $outerRuntime.Emit('ProvisionerStarted',$provisioner)
                if ($outerRuntime.Ui -and $parsed.Machine) {
                    $outerRuntime.Ui.Write([pscustomobject]@{
                        Timestamp = $parsed.Timestamp
                        Machine = $parsed.Machine
                        Type = 'provision'
                        Fields = @("Running provisioner: $provisionerName")
                    }, $parsed.Machine)
                    $outerRuntime.Ui.NewLine($parsed.Machine)
                }
            }
    }.GetNewClosure()
    $forward.Role = 'Business'
    $forward.WorkingDirectory = $Runtime.Request.WorkingDirectory
    $forward.RecordDelimiter = "`n"
    $forward.Data = $lines
    $forward.OnOutput = $output
    $forward.OnComplete = { param($r) ,$r.Data.ToArray() }
    $finish = {
        param($result)
        if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis) {
            throw "VagrantRunIncomplete: $($result.Outcome); $(($result.Error | ForEach-Object {$_.Message}) -join '; ')"
        }
        [ordered]@{ Command = $Command; Lines = $result.Data.Count; Machines = @($result.Data.Machine | Where-Object { $_ } | Select-Object -Unique) }
    }.GetNewClosure()
    return @{ Arguments = $arguments; Options = $forward; Finish = $finish }
}
