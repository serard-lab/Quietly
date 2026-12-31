---
kind: scope
scopes: src/Git/**, src/Vagrant/**
facets: architecture, testing, compatibility
---
# Companion modules: Git and Vagrant

A companion teaches Core one native tool. Structure and build: [workspace](workspace.md). Guides: [create a Git handler](../docs/README-create-git-handler.md), [add a companion](../docs/README-add-companion.md). Creating one: [add-companion](add-companion.md).

## Layout of a companion

```text
src/<Group>/src/<Module>/<Module>.psm1     registers the handlers at import
src/<Group>/src/<Module>/src/*.ps1         parsers and executors, dot-sourced by the module
src/<Group>/src/<Module>/metadata/*.json   inert catalogues and contracts (Git)
src/<Group>/src/<Module>/engine/           optional C# parser, built for net11.0 (Git)
src/<Group>/src/<Module>/ci/               CI image arguments of the companion
src/<Group>/test/<Tests module>/           every fixture and assertion
```

## Registering a handler

```powershell
Register-QuietHandler -Id 'Quietly.Vagrant.Up' -Definition @{
    Binary = 'vagrant'; ModuleVersion = $script:VagrantModuleVersion
    VersionRange = 'stable >=2.3.0 <2.5.0'; Qualification = 'Partial'
    SupportedForms = @('up'); Documentation = @('https://developer.hashicorp.com/vagrant/docs/cli/up')
    ProbeFactory = $script:VagrantProbeFactory; TestVersion = $script:VagrantTestVersion
    Match = { param($request, $version) $request.ArgumentList.Count -gt 0 -and $request.ArgumentList[0] -ceq 'up' }
    CallbackFactory = { param($runtime) New-QuietVagrantMachineReadablePlan $runtime 'up' }
}
```

- The module fails at import when Core lacks the contract it needs, with a coded message such as `QuietCompanionCommandContractRequired`. Never degrade silently.
- `Match` decides on the argument list and the probed version only. It starts no process and reads no file.
- The version probe is bounded and strict: one expected line, a size limit, a coded error otherwise.
- `VersionRange` states what was tested. Widen it only with evidence for the new versions: see [compatibility](compatibility.md).
- `Qualification` is honest: `Partial` until the complete campaign of [qualification](qualification.md) passes.
- A form without a matching handler is not guessed: it requires explicit callbacks.

## Caller options and redaction

- The caller keeps its options on a handler-served call. The table is in [streaming](../docs/README-streaming.md#caller-options-on-a-handler-served-call), and `src/Core/test/Quietly.Tests/HandlerOptions.Tests.ps1` checks it.
- A handler passes on from `$Runtime.Request` the options that suit its tool, and its README names them.
- A plan declares its framing: `RecordDelimiter` for lines, or `RecordByte` with `Bytes` streams. Core cuts the records and hands one per event. Never cut native blocks in a handler: `-Redact` would not read those records.
- A companion never redacts. Core masks every native block before a parser reads it, on each call made through `InvokeCompanionCommand`. A handler never starts the tool another way.
- A parser never decodes a quoted or escaped form of a value: decoded after the mask, it would show what the caller redacted. The module registers an output handler (`Register-QuietOutputHandler`, `git.v1` in Git) that decodes the record before Core masks it.
- An output handler decodes only where the format is certain. It matches redacted calls only, unless every caller wants the decoded form. `OnRemove` unregisters it.
- A form that copies native bytes where Core does not read them (an artifact file) is refused when `$Runtime.IsRedacted`, with a coded message such as `BlobArtifactRefusedUnderRedact`.
- A parser that meets a marker where it expects an identifier or a number fails with its own code. Never accept a marker as a valid value.
- A probe complete callback returns what the tool said. Core masks a kept version for a redacted call and does not keep a version that a redaction masked.

## Input and output budgets

- What the tool writes is input. A companion reads it whole and sets no size limit on a record or on an observation. The version probe is the one exception.
- `-MaxRecordBytes` is the caller's guard. A handler passes it to the command the caller asked for, never to its own observations.
- What a handler hands back is output. A summary it builds (a digest, a capped list) lists everything when `$Runtime.NoBudget` is true: see [output budgets](../docs/README-streaming.md#output-budgets).
- A handler never bounds `Data` to fit a delivery. Core bounds the delivery, and `-NoBudget` lifts that.

## Git specifics

- `metadata/Git.HandlerCatalogue.json` maps each command to its executor. `Git.Contracts.json` names the contract, the output schema (`git.ls-files.v1`) and the qualification of each query. They are read as inert data.
- An output schema name carries its version. A changed shape is a new version, never an edit of the published one.
- `Get-QuietGitCoverage` reports inventory, implemented handlers and qualification separately. An inventory entry is not semantic support.
- Mutation handlers observe local state around one native operation and report only what they can observe.
- The command reference `docs/README-git-command-reference.md` is generated by `src/Git/scripts/Export-GitCommandReference.ps1`. Rerun it after editing `src/Git/src/`. Never edit it by hand.

## Vagrant specifics

- Pure PowerShell consumer: no compiled project, no build declaration.
- `--machine-readable` lines are parsed token-first.
- `-Suite Vagrant` runs on fixtures and never requires an installed Vagrant.

## Tests

- Parsers get examples, properties, fuzzing and mutation in the test companion: see [testing](testing.md).

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git # or Vagrant
```

## Do not

- Put tool-specific knowledge in Core, or Core internals in a companion: see [architecture](architecture.md).
- Claim support for a native form from the inventory alone.
