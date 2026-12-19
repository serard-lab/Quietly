---
kind: procedure
scopes: src/**, build/companions.yaml, scripts/New-QuietCompanion.ps1
facets: architecture, testing, ci, documentation
---
# Procedure: add a companion module

Full guide: [add a companion](../docs/README-add-companion.md). Rules for the code: [companions](companions.md). Projects and build: [workspace](workspace.md).

## Before

- Define the boundary first: the supported commands, argument forms and tool versions, the business objects returned, and how native failures, incomplete streams and unsupported forms are reported.
- Prepare the reviewed license references of the native tool as a UTF-8 Markdown file.

## Steps

1. Preview, then generate the group. The script creates a `companion/<name>` branch from updated `develop`.

```powershell
pwsh -NoProfile -File scripts/New-QuietCompanion.ps1 -Name Packer -LicenseCreditsPath ./packer-credits.md -WhatIf
pwsh -NoProfile -File scripts/New-QuietCompanion.ps1 -Name Packer -LicenseCreditsPath ./packer-credits.md
```

   Add `-WithCSharp` for a parser project that targets .NET 10 and 11.

2. Check the generated layout: a product module without tests, a test companion, a group solution.

```text
src/Packer/Packer.slnx
src/Packer/src/Quietly.Packer/
src/Packer/test/Quietly.Packer.Tests/
```

3. Declare the product in its manifest: `RequiredModules`, and `PrivateData.QuietCli` with the binary, the test module and the publication eligibility. Publication starts disabled.
4. Implement the handlers and their parsers: see [companions](companions.md). An import must not rebuild, download or run a native tool.
5. Write the tests in the companion: examples, properties, fuzzing and mutation of each parser: see [testing](testing.md).
6. For compiled code, declare `PrivateData.QuietCli.BuildProjects` and regenerate the solutions (RAC-BUILD-001).
7. Register the companion in `build/companions.yaml`: `requires` orders the CI image composition; image participation is explicit: see [ci-images](ci-images.md).
8. Regenerate what derives from the catalogue:

```powershell
pwsh -NoProfile -File scripts/Sync-WorkspaceSolutions.ps1 -Apply
pwsh -NoProfile -File scripts/Sync-CompanionWorkflows.ps1 -Apply
```

9. Ship `LICENSE_CREDITS.md` in the module and update the credits: see [credits](credits.md).
10. Write the module README and refresh the generated documents:

```powershell
pwsh -NoProfile -File scripts/Sync-ScriptsReadme.ps1 -Apply
pwsh -NoProfile -File scripts/Sync-ScriptContracts.ps1 -Apply
pwsh -NoProfile -File scripts/Sync-ResourcesReadme.ps1 -Apply
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -Apply
```

11. Build and run the suite of the companion, then the gates:

```powershell
pwsh -NoProfile -File scripts/Build-Workspace.ps1
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Packer
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
```

12. Add the new module paths to the `scopes` of [companions](companions.md).

## Do not

- Create a child repository or an independent module history.
- Edit a launcher list: the suite is discovered from the declared test companion.
- Mark the module publishable, or `Qualification` complete, before the full campaign: see [qualification](qualification.md).

## Done when

- The companion suite and every workspace check pass locally, and the report says which suites ran.
- The solutions and companion workflows are regenerated and committed with the module.
- The hosted required check passes on the pushed revision. Local evidence does not replace it: see [ci](ci.md).
