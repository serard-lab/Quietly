---
kind: scope
scopes: docs/audits/**
facets: documentation, qualification
---
# Dated audits and evidence

`docs/audits/` records what was examined at one revision, on one day. Index: the "Dated audits and evidence" section of [docs/README.md](../docs/README.md).

## Naming

```text
docs/audits/2026-11-09-alpine-image-recipe.md      the report
docs/audits/2026-11-09-alpine-image-recipe.json    its curated evidence, same stem
```

- `YYYY-MM-DD-<topic>.md`, lower-kebab-case, with the day the work was done.
- The JSON file is optional. It keeps results and input identities: revisions, digests, versions, hosts.

## An audit is immutable

- Never rewrite the scope, the findings or the outcomes of an existing audit.
- A correction or a follow-up is a new dated file. Its first sentence links to the earlier one, as the Alpine image recipe report links to the runtime diagnosis of the same day.

- Never normalize recorded evidence: no reformatting, no re-sorting, no line-ending change of a committed JSON.
- A moved path does not justify an edit: tooling that rewrites literal paths skips `docs/audits/`.

## What an audit states

1. The revision, the environment and the executed scope.
2. What was observed, separately from what was inferred.
3. What was not run, as not run: see [qualification](qualification.md).
4. The evidence file, when one exists.

## What an audit never is

- A qualification of a later revision. The current requirements are in [qualification](qualification.md).
- User documentation. Product behaviour belongs in the READMEs: see [documentation](documentation.md).
- A place for secrets, tokens, user names or home paths: see [security](security.md).

## Adding one

1. Write the report and its evidence under the dated name.
2. Add its line to the index in `docs/README.md`, in date order.
3. Run `pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -Apply` for the credits block.
