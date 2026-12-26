---
kind: scope
scopes: docs/resources/**, docs/README-resources.md, src/**/resources/**, scripts/Test-Resources.ps1
facets: documentation, rac, dependencies
---
# Resources and their consumers (RAC-RES-001)

Guide: [README-resources](../docs/README-resources.md). Inventory: [docs/resources/README.md](../docs/resources/README.md).

## Rule

A change to a resource, or to a source file that consumes one, requires:

1. a review of `docs/README-resources.md`;
2. a regenerated `docs/resources/README.md`.

```powershell
pwsh -NoProfile -File scripts/Sync-ResourcesReadme.ps1 -Apply   # regenerate the inventory
pwsh -NoProfile -File scripts/Test-Resources.ps1                # gate: read-only comparison
```

## Gate

- The shared registry and `Commit-Workspace.ps1` run `Test-Resources.ps1`.
- `-NoResourcesCheck` reports its omission explicitly; it is never a success.

## Preparation belongs to the consumer

Preparation lives in the resource consumer or its helper, not in a required preceding workflow step.

```powershell
# wrong: a workflow step that must run before the consumer
# - run: ./scripts/Restore-CoreResources.ps1
# - run: ./scripts/Sync-CompanionWorkflows.ps1

# right: the consumer prepares what it needs (scripts/lib/CiCompanions.psm1)
$null = Ensure-QuietResource -WorkspaceRoot $WorkspaceRoot -RelativePath resources/yaml/YamlDotNet.dll -AssemblyType YamlDotNet.Serialization.DeserializerBuilder
```

## Never

- Normalize a binary resource or recorded native business evidence as text.
- Change an external dependency lock for anything but its corresponding reviewed input: see [dependencies](dependencies.md).
