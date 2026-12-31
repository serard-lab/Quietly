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
- Every Linux image runs the locked GA PowerShell on CLR 11. Alpine ARM64 builds it from source.
- `build/powershell-hosts.lock.json` pins exact archive hashes.
- Workers verify the actual host version, CLR, RID, engine target framework and PID. A missing requested target never counts as success.

## Native output

- Never capture or spool native output automatically.
- Count bytes, dispatch bounded transient blocks and release them.
- Business handlers retain only their explicit business data.
- Input has no budget, output has: what a tool writes is read whole (`RequestLimits.NoRecordLimit`, a record guard only when the caller sets one), and only a delivery is bounded. A new output budget is lifted by `-NoBudget` (`DeliveryCmdlet.Deliver`) and told to handlers through `QuietRuntime.NoBudget`. Never add a default limit on what is read.
- Redaction is Core's: `QuietRuntime` masks each native block before a callback, the log or a companion reads it. A new reader of native output takes the block after `MaskBlock`, as `ReadEvent` does. A capture of a redacted call retains records after the `-Redact` callbacks (`Keep`), never a native block.
- Output handlers (`Register-QuietOutputHandler`) run in `Rewrite`, on each framed record, before the `-Redact` callbacks; what one returns is masked before anything else reads it. `RunDirect` selects them once per call that runs a tool, never for a probe made while selecting. Core knows no tool: a decoder of a tool's format lives in its companion.

## Objects and Recall

- `-AsObject` never enumerates or serializes business `Data`, even for metrics, and never transfers `Data` to the engine. Unknown delivery sizes stay null.
- `-Recall -AsObject` and `-SaveRecall -AsObject` are the explicit opt-in exceptions. They retain bounded caller-local evidence or a durable streaming journal, never in SQLite or in ordinary deliveries.
- Offline identity-based replay and optional ZIP64 transport follow [the Recall contract](../docs/README-recall.md).

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Recall # focused regressions
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite RecallMutation # focused mutations
```

Core includes the Recall regressions. Both suites are monitored development runs, not release qualification.

Coverage and mutation of the C# engine, and how to write a case that mutation can judge: [engine-qualification](engine-qualification.md).

## Configuration

- `QUIETLY_CONFIG_DIRECTORY` is the only product configuration environment override.
- Other `QUIETLY_*` variables are test-worker controls and do not configure the product.
- Do not restore the old database, hosting or tracking environment overrides.
- The tokens that `quiet` counts are what a delivery costs in the context of a model. It counts a text delivery, `-AsYaml` or `-AsJson`, and none with `-AsObject`.
- Recall settings capture nothing without an explicit `-Recall` or `-SaveRecall`.
- The settings and their cmdlets: [the configuration contract](../docs/README-configuration.md).

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite ConfigurationDelivery
```

That suite runs the focused properties, the malformed YAML corpus, the historical SQLite fixtures and the targeted PowerShell and C# mutations with the shared visible monitor. Core and All also include its functional baseline. It does not replace the release matrix: see [qualification](qualification.md).

## Agent-facing commands

`quiet` runs from this checkout: rule 4 of [AGENTS.md](../AGENTS.md). Existing matching binaries need no compilation. After a rebuild, start a fresh process. The command to copy: [reporting](reporting.md).
