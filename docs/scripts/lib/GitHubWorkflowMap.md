# GitHubWorkflowMap.psm1

<!-- script-source:begin -->
Source file: [`lib/GitHubWorkflowMap.psm1`](../../../scripts/lib/GitHubWorkflowMap.psm1)
<!-- script-source:end -->

## Usage

`New-QuietGitHubWorkflowMap -WorkspaceRoot <path> -OutputPath <path>` composes the Markdown and returns the text and counts. `-OutputPath` determines relative links. The map uses English headings and navigation and displays step names from the source YAML. The caller owns filesystem writes.

## Dependencies and effects

Uses GitHubActionReferences to discover workflows and local actions and WorkflowDocumentation to obtain the verified parser and identify literal script paths. Reads YAML and checks whether link targets exist. When the checkout contains `CREDITS.md`, the map includes a standard credits block with a link relative to the output. [GitHubActionReferences](GitHubActionReferences.md) · [WorkflowDocumentation](WorkflowDocumentation.md) · [Sync-DocsCredits](Sync-DocsCredits.md)

## Findings

- `scripts/lib/GitHubWorkflowMap.psm1:21` encodes each segment of a relative link in `ConvertTo-QuietWorkflowMapUri`. A backslash in a Linux filename becomes `%5C`. On Windows it separates directories. A target on another volume uses an absolute file URI.
- `scripts/lib/GitHubWorkflowMap.psm1:156` builds a case-sensitive catalogue for local `uses` links. External reusable workflow nodes link to the calling job's section. The map does not inspect external implementations.
- Flowcharts use `triggers` from an event to a workflow, `declares` from a workflow to a job, `calls` for reusable workflows and `uses` for local actions. A `depends on` arrow points from a job to a prerequisite in its `needs`. Mermaid node links use generated local fragments, with parallel Markdown navigation. Sequences label steps as `runs` or `uses` in declaration order. Conditions and matrices render as inline code.
- The fixture compares the complete Markdown for two workflows and one composite action, including repeated links and step order. Filter and matrix objects use JSON depth 30. Deeper values can be truncated with a warning. The map does not run workflows.

## Verdict

The map represents the structure declared in the checkout and links readers to the underlying sources.

<!-- script-contract:begin -->
## Execution contract

Purpose: Resolves a source or documentation path relative to the generated report.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
