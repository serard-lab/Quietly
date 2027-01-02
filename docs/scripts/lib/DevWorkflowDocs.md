# DevWorkflowDocs.psm1

<!-- script-source:begin -->
Source file: [`lib/DevWorkflowDocs.psm1`](../../../scripts/lib/DevWorkflowDocs.psm1)
<!-- script-source:end -->

Implements [Sync-DevWorkflowDocs.ps1](../Sync-DevWorkflowDocs.md): it renders the document of the Quietly development flow from the description of a checkout, and checks or writes [README-dev-workflow.md](../../README-dev-workflow.md). Importing it defines the commands without running anything.

## Purpose and usage

| Export | Behavior |
| --- | --- |
| `Get-QuietDevWorkflowDocumentText -WorkspaceRoot <checkout>` | Returns the whole document as one text with LF line endings: title, two lines of introduction, the rendering of the flow, the credits block. Throws `DevWorkflowDocsSourceMissing: <path>, ...` when a workflow module file is missing. |
| `Sync-QuietDevWorkflowDocument -WorkspaceRoot <checkout> [-Path <file>] [-Apply]` | Compares the document with the text. Returns `Check`, `State`, `Path` and `Updated`. Without `-Apply`, throws `DevWorkflowDocsStale` when they differ. With `-Apply`, writes the file after `ShouldProcess`. |

Rendering:

- The two modules are imported from their source files, `src/Workflow/src/Quietly.Workflow/Quietly.Workflow.psm1` and `src/DevWorkflow/src/Quietly.DevWorkflow/Quietly.DevWorkflow.psm1`. No build is needed: the document needs the description, not `quiet`.
- `Get-QuietDevWorkflow` loads and validates the description against the scripts of the checkout. A description that is not valid stops with the code of the validation.
- `ConvertTo-QuietWorkflowDocument` renders the flow. The text depends on the flow alone: no date, no path, no machine.
- A module that the function imported is removed again, also after a failure. A module that the session already held from the same file is used and left in place.

Comparing:

- The document is read as UTF-8 and its line endings are brought to LF first, so a checkout with CRLF is not stale.
- The comparison is exact, case included. A missing document and an empty one are both stale.
- `State` is `Success` when the document is current or was written, `Planned` when `-Apply -WhatIf` held the write back, `NotApplicable` when the tree has no `src/`.
- A tree that has `src/` but lacks a module file throws: deleting the input never turns the check off.

## Dependencies and side effects

Uses [TextLines.psm1](TextLines.md) for the line endings and [Sync-DocsCredits.psm1](Sync-DocsCredits.md) for the credits block. Starts no process and uses no network. Imports two modules into the global session state for the time of one rendering. Writes one file, only with `-Apply`: UTF-8 without a byte order mark, its directory created when missing.

## Critical review and verdict

- **The rendering ignores the preview of the caller.** It sets its own `$WhatIfPreference` to false, since importing and removing a module are not effects that a preview should hold back. Only the write is guarded.
- **The modules are global for a moment.** A command of the same name that the session defines elsewhere is shadowed during the rendering. The function runs in its own process when the script starts it.
- **A held module is trusted.** When the session already holds a module from the same file, its loaded state is used, even when the file changed since.
- **The introduction is text of the library.** Its two links are relative to `docs/`, so a document written elsewhere with `-Path` has links that do not resolve.

Tests: `test/scripts/unit/lib/DevWorkflowDocs.Tests.ps1` renders the description of the checkout and checks the structure, the determinism, the modules left behind, each refusal with its exact text, each state, and that no mode but `-Apply` writes. `test/scripts/integration/entrypoints/Sync-DevWorkflowDocs.Tests.ps1` runs the entry point in a child process. Mutation target `DevWorkflowDocs` (`Break = 100`, judged by the hosted run only), coverage target `lib/DevWorkflowDocs.psm1`.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Renders the document of the Quietly development flow from the description of a checkout.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
