---
kind: scope
scopes: docs/agents/**, scripts/Sync-SkillDocument.ps1, scripts/lib/AgentDocuments.psm1
facets: documentation, compatibility
---
# Distributed agent documents

`docs/agents/` tells AI agents how to use the product in another project. These are not the repository rules of `AGENTS.md` and `.agents/`: see [agent-instructions](agent-instructions.md). Index: [docs/agents/README.md](../docs/agents/README.md).

## Files

| File | Distributed | Rule |
| --- | --- | --- |
| `AGENTS.md` | yes | single source of the production contract |
| `SKILL.md` | yes | generated: skill front matter, then the `AGENTS.md` text unchanged |
| `openai.yaml` | packaged only | skill metadata |
| `examples.md`, `non-git-example.md`, `troubleshooting.md` | no | tested examples and error codes |
| `claude.md`, `codex.md`, `persistent-shell.md` | no | client and integration guides |

## Editing

```powershell
# edit docs/agents/AGENTS.md only, then:
pwsh -NoProfile -File scripts/Sync-SkillDocument.ps1
```

- Never edit `SKILL.md` by hand. The tests fail when it differs from the generated text.
- `AGENTS.md` stays self-contained, because only it and `SKILL.md` are copied into a user project:
  - at most 150 lines;
  - no relative link;
  - the `Get-Help` and GitHub pointers;
  - every exported Core command named in backticks.
- Both distributed files are non-empty UTF-8 with LF. Staging rejects anything else.
- A repository-only guide may link anywhere in the repository.

## Examples are tests

- `AGENTS.md` holds 4 `quiet-example` blocks and `examples.md` holds 7. The Core test suite runs them in that order against a disposable Git repository.
- Adding, removing or reordering an example is a change to that test. Run the Core suite afterwards.
- An example shows real output shapes. Never invent a field, a count or an error code.

## Distribution

- `scripts/lib/AgentDocuments.psm1` stages `AGENTS.md`, `SKILL.md` and `openai.yaml` byte for byte into the Core package, under `resources/agents`.
- `Add-QuietAgentInstruction` copies `AGENTS.md` and `SKILL.md` into a project, `.skills` by default. Claude Code reads them through an import written into the project's `CLAUDE.md`.
- A published document is part of the product surface. A renamed command or a changed error code there is a breaking change: see [compatibility](compatibility.md).

## Do not

- Put a repository development rule in a distributed document, or a production usage rule in `.agents/`.
- Describe the development checkout. These documents describe the installed product: see [documentation](documentation.md).
