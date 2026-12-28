# GitHub workflows

Quietly uses GitHub Actions for automation and Mermaid to document the workflow YAML. The map shows which events start each workflow, which jobs depend on one another, and where steps call reusable workflows, local actions or repository scripts. [Open the workflow diagrams](README-github-workflows-diagrams.md)

Read each arrow from its source to its target. An event `triggers` a workflow, a workflow `declares` a job, and a job `calls` a reusable workflow or `uses` a local action. The `depends on` arrow points from a job to a prerequisite listed in its `needs`. Flowchart nodes link to their sections in Mermaid viewers that support clicks. The table of contents, event lists and job links provide the same navigation in viewers that restrict diagram interaction. [Mermaid flowchart links](https://mermaid.js.org/syntax/flowchart.html#interaction)

The `diagrams` job in **Quietly Scripts docs check** regenerates the map for pull requests and pushes to `develop` when one of its inputs changes: a workflow or an action definition, the tracked map, a workflow contract (`docs/ci/github/`), a script or its doc (`scripts/`, `docs/scripts/`, which the map links to and which hold the exporter), `CREDITS.md`, the pinned resources of Core or the PowerShell host lock. It is the only job of that workflow, and nothing else checks the map. Each run uploads `github-workflows-diagrams` and checks that its contents match the version in the checkout. The checked-in map keeps its links to YAML and script documentation when browsed on GitHub. [Workflow source](../.github/workflows/scripts-docs-check.yml)

To refresh the tracked map locally, run this from the repository root and include the generated file in the change.

```powershell
./scripts/Export-GitHubWorkflowMap.ps1 -OutputPath ./docs/README-github-workflows-diagrams.md
```

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
