<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../../../icons/Quietly-midnight.svg" />
    <source media="(prefers-color-scheme: light)" srcset="../../../../icons/Quietly.svg" />
    <img src="../../../../icons/Quietly.svg" alt="Quietly logo" width="150px" />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly Vagrant

The Vagrant companion turns `vagrant up` and `vagrant provision` into structured [Quietly](../../../../README.md) events. Use a PowerShell listener to react to machine events or open a live dashboard with one lane per machine.

**Preview.** Provider and version qualification is partial. [Coverage and limits](#coverage-and-limits)

## Installation

Use PowerShell Core 7.7+, a separate Vagrant installation and the provider required by your `Vagrantfile`. The companion requires Core with the companion command contract. Load both modules from the same [built source checkout](../../../../README.md#from-a-source-checkout) in a fresh PowerShell session at the repository root.

```powershell
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -ErrorAction Stop
Import-Module ./src/Vagrant/src/Quietly.Vagrant/Quietly.Vagrant.psd1 -ErrorAction Stop
```

## Quick start

From the directory containing your `Vagrantfile`, start the project with a live dashboard and keep the parsed events in the result.
On first boot, Vagrant can run the provisioners defined in that file. To start without provisioning, replace the invocation below with `$result = quiet -AsObject -UI -CollectEvents vagrant up --no-provision` and keep the same result checks.

```powershell
$result = quiet -AsObject -UI -CollectEvents vagrant up
[void]$result.OnFailure({
    throw 'Vagrant up failed or its result is incomplete.'
})
$result.Events | Select-Object Type, @{ Name = "Machine"; Expression = { $_.Data.Machine } }
```

The handler adds `--machine-readable`. The dashboard uses one lane per named machine and displays events as `[HH:mm:ss][serviceName] message`, where `serviceName` is the event type (`ui`, `action`, `metadata`, etc.); Vagrant UI messages omit the redundant `==> <machine>:` prefix. The lane marker uses Spectre.Console's animated Braille `Dots` spinner in the live ANSI display. `-MaxLines` with `-UI` controls how many recent events remain visible per lane.
The dashboard's provider label is a hint. It shows `docker via podman` when the PowerShell process's `DOCKER_HOST` contains `podman`, and `docker` otherwise. Use Vagrant's configuration and provider output to confirm which provider ran.

## Event contract

Each event has a `Type` and a `Data` payload. `-Listeners` receives events during execution. `-CollectEvents` retains the same events in `$result.Events` in emission order. The dashboard works independently of both options.

| Event | Payload |
| --- | --- |
| Native Vagrant type, for example `ui` | `Timestamp` as a `DateTimeOffset`, `Machine` as the target name or null, `Type` as the native type and `Fields` as the decoded native values in order. A `ui` message can have `Fields[0] = 'info'` and its text in `Fields[1]`. |
| `ProvisionerStarted` | `Kind`, `Machine`, `Provisioner` and `Timestamp`. This inferred event follows the native `ui` event when its info message matches `Running provisioner: <name>...`, optionally prefixed with the same machine name. |

The inferred event indicates a matching start message. Confirm provisioner outcomes through the execution result and the provider's relevant events. The parser skips malformed stdout records. It does not infer a start from the command arguments.

The separate `$result.Data` summary contains `Command` (`up` or `provision`), `Lines` (the count of parsed native records) and `Machines` (the distinct named machines observed). A synthetic `ProvisionerStarted` event contributes to the event collection only.

```powershell
$starts = [Collections.Generic.List[object]]::new()
$listener = {
    param($event, $runtime)
    if ($event.Type -ceq 'ProvisionerStarted') { $starts.Add($event.Data) }
}.GetNewClosure()

$result = quiet -AsObject -UI -MaxLines 4 -Listeners $listener -CollectEvents vagrant provision web
[void]$result.OnFailure({
    throw 'Vagrant provision or its analysis failed'
})
$starts | Select-Object Machine, Provisioner, Timestamp
$result.Data | Select-Object Command, Lines, Machines
```

The example assumes `web` is defined and already running in the current Vagrant project. See the [handler UI example](../../../../docs/README-create-git-handler.md#show-live-updates-using-the-vagrant-pattern) for the emission and lane-writing callbacks.

## Options of the caller and redaction

The options of `quiet` keep their meaning in front of `vagrant`. Core applies `-Listeners`, `-CollectEvents`, `-Context`, `-LogFile`, `-Redact` and the delivery options, as on any call. The handler passes `-Environment`, `-TimeoutSeconds`, `-DrainTimeoutSeconds`, `-ReadBlockBytes`, `-MaxRecordBytes`, `-Transport`, `-TerminalSize`, `-InputText`, `-InputBytes`, `-InputPath`, `-Interaction`, `-CancellationFile`, `-CancellationToken` and `-SuccessExitCodes` to the Vagrant process. It frames the output in lines itself. `-Recall` and `-SaveRecall` capture nothing of the handler's call. [Caller options on a handler-served call](../../../../docs/README-streaming.md#caller-options-on-a-handler-served-call)

Under `-Redact`, Core masks each line before the handler parses it. A registered value shows as `[REDACTED:<label>]` in `Fields`, in the events a listener receives and in the log. The dashboard of `-UI` keeps working: Core masks what it draws, the heading with the Vagrantfile path and the machine lanes included, and draws nothing before the callback has read the command line.

```powershell
$result = quiet -AsObject -CollectEvents -LogFile ./vagrant.log -Redact {
    param($event, $runtime)
    if ($event.Stream -eq 'command') { $runtime.Redact($env:REGISTRY_TOKEN, 'token') }
} vagrant provision web
$result.Redaction.Replacements
```

A machine-readable line escapes a comma as `%!(VAGRANT_COMMA)` and a line break as `\n`. A value that holds one of them is printed in that form: register the form as well. The module masks nothing itself.

## Coverage and limits

- The registered handlers cover `up` and `provision` with stable Vagrant `>= 2.3.0` and `< 2.5.0`.
- The parser emits events from recognized machine-readable lines. `ProvisionerStarted` is inferred from the matching machine’s `ui`/`info` messages.
- Fixture tests exercise parsing and dispatch. The real-provider audit records the narrower Windows and Podman scenario exercised with Vagrant 2.4.9.

[Vagrant test companion](../../test/Quietly.Vagrant.Tests/README.md) · [Real-provider audit](../../../../docs/audits/2026-11-09-provider-ui-qualification.md) · [Core dashboard and streaming](../../../Core/src/Quietly/README.md#invocation-modes-and-live-dashboard)

## Credits

The Quietly Vagrant module uses the MIT license. The native Vagrant executable comes from the HashiCorp Vagrant project and has release-specific license terms. [Module license](LICENSE) · [Vagrant license credits](LICENSE_CREDITS.md) · [Repository credits](../../../../CREDITS.md#vagrant)
