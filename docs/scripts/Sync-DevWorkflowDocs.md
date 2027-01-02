# Sync-DevWorkflowDocs.ps1

<!-- script-source:begin -->
Source file: [`Sync-DevWorkflowDocs.ps1`](../../scripts/Sync-DevWorkflowDocs.ps1)
<!-- script-source:end -->

## Purpose and usage

Checks or writes [README-dev-workflow.md](../README-dev-workflow.md), the document of the Quietly development flow: its tasks, a diagram of each line, and its routes. The document is generated from [the description](../../src/DevWorkflow/src/Quietly.DevWorkflow/Quietly.workflow.ps1) and is never edited by hand. The entry point passes its parameters and its decision to write to [DevWorkflowDocs.psm1](lib/DevWorkflowDocs.md).

```powershell
pwsh -NoProfile -File scripts/Sync-DevWorkflowDocs.ps1 # check: writes nothing
pwsh -NoProfile -File scripts/Sync-DevWorkflowDocs.ps1 -Apply -WhatIf # says whether it would write
pwsh -NoProfile -File scripts/Sync-DevWorkflowDocs.ps1 -Apply # write after a change of the description
```

| Parameter | Meaning |
| --- | --- |
| `-WorkspaceRoot` | Checkout whose description is rendered. Defaults to the checkout that holds the script. |
| `-Path` | Document to check or write. Defaults to `docs/README-dev-workflow.md` of the checkout. |
| `-Apply` | Writes the document when it differs. Supports `-WhatIf` and `-Confirm`. |

The result has `Check` (`DevWorkflowDocs`), `State`, `Path` and `Updated`.

| State | Meaning |
| --- | --- |
| `Success` | The document is what the description generates, or `-Apply` wrote it. |
| `Planned` | `-Apply -WhatIf`: the document differs and was not written. |
| `NotApplicable` | The tree has no `src/`, such as an isolated fixture. |

| Refusal | Cause |
| --- | --- |
| `DevWorkflowDocsStale: <path> is missing` or `differs from the description` | Check mode found a document that is not the generated one. Run the script with `-Apply`. |
| `DevWorkflowDocsSourceMissing: <path>, ...` | The tree has `src/` but lacks a workflow module. |
| `Workflow...` | The description is not valid: the code is the one of [the validation](../../src/Workflow/src/Quietly.Workflow/README.md). |

It is the check `DevWorkflowDocs` of [Invoke-WorkspaceChecks.ps1](Invoke-WorkspaceChecks.md): a commit that changes the description without its document is refused.

## Dependencies and effects

Imports its library with `-DisableNameChecking -ErrorAction Stop`. Needs no build, no process and no network. Check mode writes nothing. `-Apply` writes one file, UTF-8 without a byte order mark, with LF line endings.

The script decides the write itself, with `ShouldProcess`, and only when `-Apply` is given: a check asks nothing. Started with `-File ... -WhatIf`, it owns the preview preference of the process. It resets it and passes its decision to the library as an explicit `-WhatIf`, so the preview holds back the write and not the loading of the description. Under `-Apply -WhatIf` it announces the write "when it differs"; a second line follows only when the document does differ.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks or writes docs/README-dev-workflow.md, the document generated from the Quietly development flow.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
