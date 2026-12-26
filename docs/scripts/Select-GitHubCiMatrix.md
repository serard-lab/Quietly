# Select-GitHubCiMatrix.ps1

<!-- script-source:begin -->
Source file: [`Select-GitHubCiMatrix.ps1`](../../scripts/Select-GitHubCiMatrix.ps1)
<!-- script-source:end -->

Resolves the YAML-declared suite image through New-CiSuiteImage.ps1 for all four Linux targets, looks up each fingerprint
in GHCR and verifies its configuration digest, architecture, Linux OS, source and fingerprint labels.
No image is built or published. Missing/inaccessible images select the approved local Docker fallback;
unexpected HTTP errors and invalid identities remain explicit failures.

Standard WhatIf/Confirm guards resolution and output writes. WhatIf returns before registry calls,
selection.json creation or GITHUB_OUTPUT append; the no-effect regression uses an owned absent path.

```powershell
./scripts/Select-GitHubCiMatrix.ps1 -Suite Core -OutputPath $env:GITHUB_OUTPUT
```

Outputs: `container_matrix`, `docker_matrix`, `has_container`, `has_docker_container_runtime`. The matrices are
disjoint and cover every target exactly once. An immutable GHCR reference is required for each native
job container. The full decision is saved in `artifacts/github-matrix/selection.json`.
The shared JSON writer creates the receipt's parent directories on a clean checkout; no preceding
workflow preparation step is required. Publication uses a sibling temporary file and atomic rename.
An optional ephemeral registry credential is held only in memory and is never written to the receipt.

`test/scripts/integration/entrypoints/Select-GitHubCiMatrix.Tests.ps1` runs a copy of the selector
for Core, Git, Vagrant and All with a stubbed image planner and registry lookup. It checks the suite
forwarded to the planner, the credential and actor given to the lookup, receipt creation from absent
directories, GitHub output append, native and fallback rows, and WhatIf, without GHCR access. This is
filesystem integration evidence, not a hosted-runner or registry qualification.

`-TargetsOnly` writes one output, `matrix`: the four native Linux targets (`platform`, `rid`, `runner`) from
`Get-GitHubCiLinuxMatrix`. It reads no image declaration, calls no registry and saves no selection. It refuses
`-Suite` (`GitHubMatrixTargetsOnlyTakesNoSuite`). The image workflow and the Linux jobs fan out over that output,
so no workflow repeats the rows. `test/scripts/integration/entrypoints/Select-GitHubCiMatrix.Tests.ps1` covers it.

```powershell
./scripts/Select-GitHubCiMatrix.ps1 -TargetsOnly -OutputPath $env:GITHUB_OUTPUT
```

`-WorkspaceRoot` defaults to the repository. `-Suite` accepts a suite declared in
`build/companions.yaml` or `All`, including every declared suite. `-OutputPath` defaults to
`GITHUB_OUTPUT`; a missing output path is an error. Core's Git test requirement belongs in
the YAML, so image selection has no companion-specific branch.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [CiImages.psm1](lib/CiImages.md), [Common.psm1](lib/Common.md), [GitHubCi.psm1](lib/GitHubCi.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Resolves verified digests and emits disjoint GitHub container and non-publishing Docker matrices.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
