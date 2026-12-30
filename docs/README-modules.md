# Companion modules

[Back to the Quietly overview](../README.md)

Quietly Core runs native commands and streams their output. A companion registers reusable business handlers for an executable so callers get structured results without writing a parser. See [handler selection](../docs/README-companion-handler-selection.md) for the effect of explicit callbacks and version constraints.

| Module | Role | Status | Docs |
| --- | --- | --- | --- |
| `Quietly` | The `quiet` engine facade: execution, callbacks, delivery, Recall, gains, configuration, agent instructions | See [installation and runtime requirements](../docs/README-PSGallery.md) | [Core README](../src/Core/src/Quietly/README.md) |
| `Quietly.Git` | Git business handlers (for example `git status`) | **Partial qualification** | [Git README](../src/Git/src/Quietly.Git/README.md), [command reference](../docs/README-git-command-reference.md) |
| `Quietly.Vagrant` | `up` and `provision` machine-readable events and per-machine UI lanes | **Partial**; real Vagrant/provider qualification remains open | [Vagrant README](../src/Vagrant/src/Quietly.Vagrant/README.md) |

## Load a companion and check a result

After [installing the Git companion and Git](../src/Git/src/Quietly.Git/README.md#installation), run this in a Git working tree.

```powershell
Import-Module Quietly.Git -ErrorAction Stop
Get-QuietHandler -Binary git | Select-Object Id, VersionRange, Qualification

$result = quiet -AsObject -WorkingDirectory $PWD.Path git status
$result.OnFailure({
    throw 'Git status failed or its result is incomplete.'
}).Data | Select-Object Branch, Counts
```

`Get-QuietHandler` reads registered metadata without starting a probe. Use the companion's command reference for accepted argument forms and its qualification limits. Inspect [the result envelope](README-streaming.md#anatomy-of-a-result) before using the business data.

## Write your own module

| Where the companion will live | Entry point | Starting point |
| --- | --- | --- |
| Your own project | `New-QuietModule` from installed Core | A business module with `src/Handler.ps1` and a separate `Invoke-ModuleTests` runner that fails until you add assertions. Follow [the standalone Git example](../docs/README-create-git-handler.md#load-the-handler-from-a-standalone-module). |
| The Quietly monorepo | `./scripts/New-QuietCompanion.ps1` | A group with source and test projects, solution and CI declarations, and a test that checks module loading. Follow [the integration guide](README-add-companion.md). |

- Keep unsupported variants and version/platform gaps explicit; a missing contract must fail instead of falling back to a guess.
- Keep a handler's parsers caller-local: retain only the business values the result needs.
- Read whole, answer small. A handler sets no limit on what its tool writes. It may summarize what it hands back, and lists everything when `$runtime.NoBudget` says that the caller lifted the [output budgets](README-streaming.md#output-budgets).
- Leave the caller its options. Core applies `-Listeners`, `-LogFile`, `-Redact` and the delivery options to a call a handler serves, and a handler never masks or logs anything itself: see [caller options on a handler-served call](README-streaming.md#caller-options-on-a-handler-served-call).
- Register an output handler when the tool writes values in a form of its own, such as quoted or escaped names. `Register-QuietOutputHandler` gives Core the blocks that decode each record before a redaction masks it and before any parser reads it. A parser that decodes after Core masked the record would show a value the caller redacted: see [decode output before it is read](README-streaming.md#decode-output-before-it-is-read).
- Put independent assertions, generated properties, malformed-input fuzzing and mutation catalogues in the companion test project. See [the test authoring example](../docs/README-add-companion-tests.md) and [qualification](README-qualification.md).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
