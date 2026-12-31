---
kind: scope
scopes: AGENTS.md, .agents/**, scripts/lib/AgentInstructions.psm1
facets: documentation, learnings
---
# Maintaining AGENTS.md and .agents

The repository instructions for agents. The instructions shipped with the product are elsewhere: see [agent-docs](agent-docs.md).

## Three kinds

| Kind | Answers | Example |
| --- | --- | --- |
| `scope` | where you work: rules for a set of paths | [scripts](scripts.md) |
| `facet` | what you do: rules for one activity, whatever the path | [testing](testing.md) |
| `procedure` | how to perform one task that touches many places | [add-script](add-script.md) |

A rule is always true. A procedure is a numbered sequence with an end condition, read only when performing that task.

## Front matter

```markdown
---
kind: procedure
scopes: scripts/**, docs/scripts/**
facets: testing, documentation
---
```

- `scopes`: every path the file governs or touches; `**` means everywhere. The path before the first wildcard must exist.
- A facet applies whatever the path: its `scopes` is `**`.
- `facets`: the facet files that apply. A facet file lists its own name.
- A procedure has numbered steps and a `## Done when` section.

## Routes

`AGENTS.md` holds one route per file: a list item that is one link, whose text is the label.

- A file is routed under the heading of its kind, and under no other: `## Scopes`, `## Facets` or `## Procedures`.
- A Scopes route names, between backticks, the main scopes of its file, spelled as in the front matter. A description may follow.
- The front matter is the complete list of scopes: a route does not have to name them all.
- A facet or a procedure route is the activity or the task, in a few words.

## Limits

- 120 lines and about 1500 tokens per file, `AGENTS.md` included. One token is estimated as four characters.
- 400 characters per line. A longer bullet packs several rules into one: give each rule its own bullet.
- A file over the limit holds too many concepts. Split it along a concept boundary; do not compress it.
- `AGENTS.md` is the only file loaded in every session. It keeps the rules that apply to every task, and one route per file.

```powershell
pwsh -NoProfile -File scripts/Get-AgentInstructions.ps1 # table: file, kind, scopes, facets, lines, bytes, tokens, budget
pwsh -NoProfile -File scripts/Measure-AgentTokens.ps1 # tokens of each .agents file, counted by the o200k_base tokenizer
pwsh -NoProfile -File scripts/Test-AgentInstructions.ps1 # the gate, also run as check AgentInstructions
```

## Writing

- State the rule, then show one real example, and no second one. Give a reason only when it tells where the rule stops. Leave to its doc what a script does internally. Cite a script, a parameter or a path only after checking that it exists.
- The gate rejects a cited `.ps1`, `.psm1` or `.yml` file that does not exist.
  - Cite a file of `scripts/`, `test/scripts/` or `.github/` by its name or by the end of its path: `Test-AgentInstructions.ps1`.
  - Cite any other file by its path from the root: `src/Core/test/Quietly.Tests/Recall.Mutation.ps1`.
  - Write a name that stands for many files with a placeholder or a wildcard: `scripts/<Verb>-<Noun>.ps1`, `scripts/Test-*.ps1`.
- Write each rule once, in the file that owns it. Elsewhere, link to it.
- Every word costs tokens in each session that reads the file. Do not restate an `AGENTS.md` rule. A section that only points elsewhere becomes a link in the first lines.
- Do not copy a version, a count or a hash that a lock or a test already holds. Name the file that holds it.
- A command in an example runs as written. `pwsh -File` passes `a,b` as one string: show `pwsh -Command` for a list.
- Link with Markdown. A line that starts with an `@` import is rejected.
- Cite a requirement as `RAC-<AREA>-<NNN>`. Its row lives in [rac](rac.md).
- English, UTF-8, LF. Flat `lower-kebab-case.md` names.
- Describe the current behaviour. History belongs in Git and in [audits](audits.md).

## Adding a file

1. Choose the kind. A path owns it: scope. An activity owns it: facet. A task with an end owns it: procedure.
2. Write the front matter and the content.
3. Add its route under the matching heading of `AGENTS.md`: see Routes above.
4. Run the gate above.

## When to change these files

- A behaviour, a script or a path changed: update the owning file in the same change.
- An agent repeated a mistake: see [learnings](learnings.md).
- A path has no owner, or an activity has no file: add one.
- A workflow file was added: give it a row in [workflows](workflows.md). The gate rejects a workflow that this file does not name.

## Do not

- Copy a README into a file. Link to it and keep only the rules.
- Keep a rule that no check, test or review can verify without saying so.
