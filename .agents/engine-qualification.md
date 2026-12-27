---
kind: scope
scopes: src/Core/**, scripts/Measure-EngineQualification.ps1, build/engine-mutation-times.json
facets: testing, qualification, ci
---
# Engine coverage and mutation

One script measures the C# engine: [Measure-EngineQualification.ps1](../docs/scripts/Measure-EngineQualification.md). Engine rules: [engine](engine.md). What counts as proof: [qualification](qualification.md).

```powershell
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1                                          # line and branch coverage
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'   # bounded, partial
```

## What is measured

- Coverage runs coverlet over the four modes of the built C# runner.
- Mutation runs Stryker.NET through `engine-case-tests`, an MSTest adapter that runs one runner case per test: the runner stays the only definition of the cases.
- The scope is the C# runner. The PowerShell paths of the Core suite and the native PTY are outside it, and reported so.
- Keep `src/Core/test/Quietly.Tests/Recall.Mutation.ps1` and `src/Core/test/Quietly.Tests/ConfigurationDelivery.Mutation.ps1`: Stryker.NET has no numeric literal mutator, so it does not yet cover their mutants.

## A case that mutation can judge

- Every case passes alone (`--case`). A case never relies on a fixture that an earlier case created.
- Engine code runs inside a case, never in the setup around it: wrap a group's setup in `CaseSetup`.
- Prefer a computed property to a static list of constants.
- Why: Stryker runs every case, about a minute, against each mutant reached outside a case or in a static initializer.

## The campaign

- CI runs it. On the workstation, run it only when the user asks: about 9,400 mutants, hours. See [testing](testing.md).
- `companions-ci.yml` measures coverage and runs the campaign in batches (`-Batch`, `-BatchCount`, merged with `-Merge`) whenever it qualifies Core.
- Checking **Engine mutation testing** adds the campaign to a pull request without Core.
- Both are part of `Quietly required CI`, at 100 %. The batches start only once the merged coverage passed.

## Batches

- A batch reuses its previous report when nothing the campaign reads has changed. Where it finds that report: [caches](caches.md).
- Add a new input of the campaign to `Get-QuietEngineMutationInputs`, or a change to it would reuse stale verdicts.
- The batches are balanced by `build/engine-mutation-times.json`. Refresh it from a full CI campaign with [Update-EngineMutationTimes.ps1](../docs/scripts/Update-EngineMutationTimes.md) when `Get-EngineMutationDrift.ps1` shows them drift apart.
- A source slower than an average batch needs a split.
