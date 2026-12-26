---
kind: scope
scopes: src/Core/**
facets: architecture, performance, qualification
---
# Core engine, hosting, Recall and configuration

Background: [hosting](../docs/README-hosting.md), [streaming](../docs/README-streaming.md), [PowerShell and C# boundaries](../docs/README-powershell-csharp-boundaries.md).

## Hosting

| Host CLR | Engine build | Selected by |
| --- | --- | --- |
| CLR 11+, PowerShell Preview included | portable `net11.0` under `lib/engine` | Auto hosting |
| any | isolated process | YAML `engine.hosting=Process` |
| any | direct hosting | YAML `engine.hosting=InProcess` |

- The .NET 11 engine runs isolated or inside a .NET 11+ host. No `net10.0` engine is built; a CLR below 11 fails with `ManagedEngineRequiresNet11OrLater`.
- Both hosts share `EngineSession`.
- Never add a business-object serialization step to the direct read path.

## Production host matrix

- Windows requires locked GA PowerShell in `Process` and `InProcess` hosting on native x64 and ARM64.
- Production has four Windows and four Linux targets. A selected Preview adds two Windows rows.
- `run_preview=false` by default. An explicit next-version Preview opt-in requires published archives and complete results.
- Every Linux image runs the locked GA PowerShell on CLR 11. Alpine ARM64 builds it from source: Microsoft publishes no musl ARM64 archive.
- `build/powershell-hosts.lock.json` pins exact archive hashes.
- Workers verify the actual host version, CLR, RID, engine target framework and PID. A missing requested target never counts as success.

## Native output

- Never capture or spool native output automatically.
- Count bytes, dispatch bounded transient blocks and release them.
- Business handlers retain only their explicit business data.

## Objects and Recall

- `-AsObject` never enumerates or serializes business `Data`, even for metrics, and never transfers `Data` to the engine. Unknown delivery sizes stay null.
- `-Recall -AsObject` and `-SaveRecall -AsObject` are the explicit opt-in exceptions. They retain bounded caller-local evidence or a durable streaming journal, never in SQLite or in ordinary deliveries.
- Offline identity-based replay and optional ZIP64 transport follow [the Recall contract](../docs/README-recall.md).

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Recall           # focused regressions
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite RecallMutation   # focused mutations
```

Core includes the Recall regressions. Both suites are monitored development runs, not release qualification.

## Measured coverage and mutation

```powershell
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1                                          # line and branch coverage
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'   # bounded, partial
```

- Coverage runs coverlet over the four modes of the built C# runner. Mutation runs Stryker.NET through `engine-case-tests`, an MSTest adapter that runs one runner case per test: the runner stays the only definition of the cases.
- Every case passes alone (`--case`). A case never relies on a fixture that an earlier case created.
- Engine code runs inside a case, never in the setup around it: wrap a group's setup in `CaseSetup`. Prefer a computed property to a static list of constants. Stryker runs every case, about a minute, against each mutant reached outside a case or in a static initializer.
- The scope is the C# runner: the Core suite's PowerShell paths and native PTY are outside it, and reported so. See [the script](../docs/scripts/Measure-EngineQualification.md).
- Ask before a full mutation campaign: about 9,400 mutants, hours. CI runs it: `companions-ci.yml` measures coverage and runs the mutation campaign in twenty-four batches (`-Batch`, `-BatchCount`, merged with `-Merge`) whenever it qualifies Core; checking **Engine mutation testing** adds the campaign to a pull request without Core. Both are part of `Quietly required CI`, at 100 %, and the batches start only once the merged coverage passed.
- A batch reuses its previous report when nothing the campaign reads has changed. Add a new input of the campaign to `Get-QuietEngineMutationInputs`, or a change to it would reuse stale verdicts.
- The batches are balanced by `build/engine-mutation-times.json`. Refresh it from a full CI campaign with [Update-EngineMutationTimes.ps1](../docs/scripts/Update-EngineMutationTimes.md) when `Get-EngineMutationDrift.ps1` shows them drift apart; a source slower than an average batch needs a split.
- Keep `Recall.Mutation.ps1` and `ConfigurationDelivery.Mutation.ps1`: Stryker.NET has no numeric literal mutator, so it does not yet cover their mutants.

## Configuration

- `QUIETLY_CONFIG_DIRECTORY` is the only product configuration environment override.
- Other `QUIETLY_*` variables are test-worker controls and do not configure the product.
- Do not restore the old database, hosting or tracking environment overrides.
- The lazy YAML snapshot, the configuration cmdlets, the unique representation receipts and the per-encoding token measurements follow [the configuration contract](../docs/README-configuration.md). No automatic native tokenization or Recall capture is implied.

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite ConfigurationDelivery
```

That suite runs the focused properties, the malformed YAML corpus, the historical SQLite fixtures and the targeted PowerShell and C# mutations with the shared visible monitor. Core and All also include its functional baseline. Preserve the full release matrix requirements.

## Agent-facing commands

Interactive command analysis uses `quiet` from this checkout: import the local Core manifest once per process, and the local Git manifest for Git commands. Existing matching binaries need no compilation. Rebuild missing or stale binaries, then start a fresh process.
