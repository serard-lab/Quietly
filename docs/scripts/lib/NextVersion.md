# NextVersion.psm1

<!-- script-source:begin -->
Source file: [`lib/NextVersion.psm1`](../../../scripts/lib/NextVersion.psm1)
<!-- script-source:end -->

## Purpose and usage

Implements [Test-NextVersion.ps1](../Test-NextVersion.md).

- `Get-QuietNextVersionPlan` finds the business modules that require the selected module, and the minimum of each. It writes nothing. A requirement without a minimum fails with `NextVersionMinimumMissing`.
- `Test-QuietNextVersion` packs the stand-ins, installs each dependent from a local folder and loads the installed set.
- `Assert-QuietNextVersion` fails with `NextVersionRefused` and names each dependent that did not load.

## Dependencies and effects

[WorkspaceProjects](WorkspaceProjects.md) discovers the manifests and [Gallery](Gallery.md) validates the versions. The import only declares functions. The test uses the PSResourceGet of the host. It changes `PSModulePath` during each load only, then restores it, unloads the stand-ins and removes its repository.

## Findings

- The stand-ins carry the prefix `NextVersion.`, so a real module that is loaded or installed on the host never answers for them.
- The manifest of a dependent is not validated when it is published: validation would refuse the package before the client could resolve it.

## Verdict

Use it through the entry point. The unit tests replace the client, and the integration tests run the real one.

<!-- script-contract:begin -->
## Execution contract

Purpose: Finds the business modules that require one module and the minimum each would declare at its next version; writes nothing.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
