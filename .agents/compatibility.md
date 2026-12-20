---
kind: facet
scopes: **
facets: compatibility, release
---
# Compatibility and breaking changes

Version numbers and tags: [release](release.md). Supported versions: [SECURITY.md](../SECURITY.md).

## What is a public surface

| Surface | Example | A change is breaking when |
| --- | --- | --- |
| exported commands and parameters | `Register-QuietHandler -Id -Definition` | a name, a type or a default changes, or one is removed |
| result objects and output schemas | `git.ls-files.v1` | a field is renamed, removed or changes meaning |
| error codes | `RecallToolsBinaryIntegrityFailed` | a code is renamed or a condition gets another code |
| handler contract between Core and a companion | `QuietCompanionCommandContractRequired` at import | a companion built for the old contract stops loading |
| manifest keys | `PrivateData.QuietCli.BuildProjects` | a key is renamed or its shape changes |
| data file formats | `SchemaVersion = 1` in a run profile | an existing file is read differently |
| configuration | `QUIETCLI_CONFIG_DIRECTORY`, the only environment override | a location or a precedence changes |
| distributed agent documents | `docs/agents/AGENTS.md` | a documented command or example stops working |

An internal function of `scripts/lib` is not a public surface, but its doc and its tests still move with it.

## Rules

- A changed shape gets a new schema version. The published version keeps its meaning forever.

```text
git.ls-files.v1   stays as published
git.ls-files.v2   carries the new field
```

- A reader rejects an unknown version or an unknown key with a coded error. It never half-reads a file.
- Preview versions may break, but never silently. Say it in the change, in the module `ReleaseNotes` and in the affected docs.
- Do not restore a removed override or an old format as a silent fallback. A migration is explicit and has a `-WhatIf`.
- A companion declares the Core contract it needs and fails at import when it is missing: see [companions](companions.md).

## Supported ranges are evidence

| Range | Declared in | Widen only with |
| --- | --- | --- |
| native tool versions of a handler | `VersionRange`, the Git inventory | a campaign on the new versions |
| PowerShell | `#requires -Version 7.7`, the `StableVersion` of `build/powershell-hosts.lock.json` | the host matrix |
| CLR and target frameworks | the engine projects | both builds tested: see [platforms](platforms.md) |
| security support | `SECURITY.md` | a decision of the owner |

- A version outside the declared range is Unknown, not supported and not broken.
- Never widen a range to make a probe pass on your machine.

## Before changing a surface

1. Find every consumer: companions, tests, docs, distributed agent documents, examples.
2. Decide: additive, or breaking with a new version.
3. Update the contract tests first, then the code.
4. Update the docs that describe the surface, including [agent-docs](agent-docs.md).

## Do not

- Change the meaning of a field while keeping its name.
- Reuse a removed name for something else.
- Describe a preview behaviour as stable.
