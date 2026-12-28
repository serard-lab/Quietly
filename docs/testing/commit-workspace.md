# Commit companion boundaries and PSDrive feasibility

[Hosted qualification](../README-qualification-github.md) maps PR triggers to runners, containers, companion execution and saved GitHub evidence. See [local tests and reports](../README-qualification-local.md) for local report paths.

## Local checkpoint versus CI qualification

Local feature/fix-branch commits and pushes do not require companion execution. Commit-Workspace validates discovered manifests and runs shared source/documentation checks without generating an internal source lock; Push-Workspace only performs the explicitly selected push. Neither script launches companion tests. Full local campaigns require an explicit request or prior agreement. Required qualification belongs to the applicable GitHub workflows and publication gates; a local checkpoint does not claim that qualification passed.

## What the tests actually do

The commit pipeline is automation, so its tests are Pester tests under [test/scripts](../../test/scripts), apart from the product suites of Core and its companions.

| Test or helper | Boundary | Observable effects |
| --- | --- | --- |
| `support/CommitWorkspaceFixture.psm1` | Integration setup | Builds, once per test file, a physical Git repository that passes every commit check: git init/config/add/commit and the real Sync-*.ps1 generators. Each test copies it |
| `integration/entrypoints/Commit-Workspace.Tests.ps1` | Integration | Runs the real entry point in a fresh pwsh: commit-once, no remote, no source lock, source identity, WhatIf, `-NoAll` prepared indexes, staged project, documentation, workflow, preview and resource defects, explicit skips and drift warnings |
| `integration/entrypoints/CommitFileSniffer.Tests.ps1` | Integration, built product | The binary and oversized file warning, which reads git status through the built Core and Git modules, and their silent bootstrap in a fresh process |
| `unit/lib/Commit-Workspace.Tests.ps1` | Unit, with doubles | The decisions of the library; PSMutant judges these tests |
| `unit/lib/ReportStreaming.Tests.ps1` | Filesystem | Fragmented UTF-8, truncation and bounded read-only tails |

The integration tests are real Git integration checks, not pure unit tests. Each test copies the fixture repository, so the runner may run the tests of one file apart. The repositories live in Pester's TestDrive under the run's temporary directory.

Mutation testing runs PSMutant on the unit tests of `scripts/lib/Commit-Workspace.psm1`; it does not run the integration tests, which start child processes from the repository's `scripts/`.
## Would a virtual PSDrive remove Git I/O?

No. A FileSystem PSDrive maps a PowerShell name to a real directory. Temporary PSDrive names are session-local; native tools and .NET file APIs require a physical path. Microsoft's [New-PSDrive documentation](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/new-psdrive?view=powershell-7.6) describes this boundary.

Pester's [TestDrive](https://pester.dev/docs/usage/testdrive) also creates a random temporary directory on the filesystem. Its variable form provides the physical path for .NET/native consumers. It isolates and cleans up file activity; it does not make it memory-only.

A PSDrive could therefore provide a convenient alias around the existing owned temporary root, but would not eliminate git init, index/commit writes or child processes. The current fixtures use System.IO and Git directly, so a custom in-memory PowerShell provider would not substitute for those APIs. Real Git index/HEAD/partial-staging behavior must retain a real filesystem integration test. Automatic TestDrive deletion would also conflict with retaining failed-run diagnostics unless evidence were exported first.

## Feasible separation

~~~mermaid
flowchart TD
    L[Local feature or fix checkpoint] --> C[Source and documentation checks]
    C --> P[Explicit commit and push]
    P --> G[Applicable GitHub workflows]
    G --> U[Pure logic properties and malformed-input cases]
    G --> I[Git and filesystem integration fixtures]
    G --> M[Required mutation and platform campaigns]
    A[Explicit local test request] --> S[Selected development scope]
    S --> U
    S --> I
~~~

Extract pure option mapping, byte-count parsing, warning classification and commit-message construction into cohesive functions with injected boundaries where useful. Keep a small set of real-Git invariants for HEAD/index integrity and publication/remote boundaries. Reuse prepared immutable fixture content where isolation remains independently proved; do not share mutable indexes between cases. Complete metadata is not isolation evidence or a Unit/Integration selection API: Core remains a mixed suite, and its case loop retains ordering dependencies.

This is a source review and classification change. The interrupted All run was explicitly cancelled; it is not a successful qualification. No additional companion campaign was started for the local checkpoint policy change. Existing targeted evidence retains its recorded scope, and the next applicable GitHub workflow must validate the changed runner metadata and remaining contracts.


## PR 2 Linux regressions

Warning override assertions select ScriptDocDrift or CommitFileSniffer explicitly instead of requiring every warning stream to be empty. A dotfile fixture is created before inspection; Get-Item requires Force for hidden Unix files. Existing .gitattributes exemption coverage and generated hidden binary names exercise this boundary. The unit tests of `Commit-Workspace.psm1` must still detect a mutant that ignores the drift override.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
