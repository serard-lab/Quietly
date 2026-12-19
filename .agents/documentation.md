---
kind: facet
scopes: **
facets: documentation
---
# Documentation

Index: [docs/README.md](../docs/README.md). Script docs: [script-docs](script-docs.md). Credits blocks: [credits](credits.md).

## Keep it current

Update documentation in the same change whenever that change affects:

- documented behaviour or public commands;
- configuration or installation;
- workflows or qualification scope.

Update the affected READMEs, guides, contracts and examples. Maintain the documentation index when a document is added, renamed or removed.

## Describe production

- QuietCli is the product name.
- User-facing documentation describes the product as installed and used in production, not the development checkout or an editorial history of local changes.
- Do not add unreleased-version annotations, and do not rewrite documentation around development work, unless explicitly requested as part of an upward version change.
- Consumer guides link to the distributed production instructions and use the public installation and instruction-generation commands. These agent files govern repository development only.

```powershell
Install-PSResource -Name Quietly
Import-Module Quietly
```

## History

- Preserve dated audits as historical evidence.
- Record new results separately; never rewrite an audit's original scope or outcomes.

## Which document

| You changed | Update |
| --- | --- |
| a script or a library under `scripts/` | its mirrored doc: [script-docs](script-docs.md) |
| a workflow | its `docs/ci/github/script-<basename>.md` and receipt: [workflows](workflows.md) |
| a resource or its consumer | the resource inventory: [resources](resources.md) |
| a module's native dependency | its `LICENSE_CREDITS.md`: [credits](credits.md) |
| a public command or option | the module README and the distributed `docs/agents/AGENTS.md` |
| a rule for agents working here | the matching `.agents` file, within its size limit |

## Distributed agent instructions

- `docs/agents/AGENTS.md` is the single source of the production instructions, and `SKILL.md` is generated from it: see [agent-docs](agent-docs.md).
- They are not these repository instructions: see [agent-instructions](agent-instructions.md).

## Generated documents

Never hand-edit a generated document or block. Regenerate it.

| Document or block | Generator |
| --- | --- |
| `docs/scripts/README.md` | `Sync-ScriptsReadme.ps1 -Apply` |
| `script-contract` blocks, `docs/scripts/preview-support.md` | `Sync-ScriptContracts.ps1 -Apply` |
| `docs/ci/github/README.md`, workflow graphs | `Sync-GitHubWorkflowsReadme.ps1 -Apply` |
| `docs/resources/README.md` | `Sync-ResourcesReadme.ps1 -Apply` |
| `CREDITS.md` | `Sync-Credits.ps1 -Apply` |
| `credits` blocks | `Sync-DocsCredits.ps1 -Apply` |

## Writing

- English, in the repository.
- State the rule, then show the command.
- Link to the document that owns a detail instead of restating it.
- A command inventory is not semantic support: document what was qualified, and keep missing version or platform qualification explicit.
- Text files are UTF-8 with LF: see [coding](coding.md).
