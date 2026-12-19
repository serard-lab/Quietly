---
kind: facet
scopes: **
facets: architecture, design
---
# Architecture: boundaries and patterns

Use a named pattern when it removes a real coupling. Name it in the review, and point to the existing instance below before creating a new one. Principles at class level: [design](design.md).

## Boundaries and dependency direction

```text
agent or user -> PowerShell facade (Core .psm1, cmdlets) -> engine (EngineSession) -> native bridge (PTY, pipes)
business modules (Git, Vagrant) -> Core          tests -> their module          scripts/ -> scripts/lib
```

- Dependencies point inwards: Git and Vagrant depend on Core, never the reverse. Core tests never load the real Git module.
- Separate parsing, business policy, orchestration and infrastructure.
- Depend on a stable contract (a manifest declaration, a protocol message, an interface), not on a concrete neighbour.
- Preserve module boundaries. Extend behaviour without scattering command-specific branches across unrelated components.
- No extra IPC and no business-object serialization to satisfy a pattern: see [engine](engine.md).

## Patterns in use

| Pattern | Where | What it buys |
| --- | --- | --- |
| Layers | facade, engine, native bridge; entry point `.ps1` over `scripts/lib` | each layer is tested alone |
| Facade | Core module and `QuietCmdlet` over the engine | one stable public surface |
| Microkernel / plug-in | Core plus `Register-QuietHandler` and `HandlerRegistry`; Git and Vagrant are plug-ins | a new tool adds no branch to Core |
| Strategy | `Process` or `InProcess` hosting over one `EngineSession` | same behaviour in both hosts |
| Adapter | `IProcessChannel` implemented by `PipeChannel` and `ConPtyChannel`; `Ci.Process.psm1` over native tools | callers ignore the transport |
| Pipes and filters | byte blocks, `ByteRecordFramer`, text decoding, handler | bounded memory, no spooling |
| Registry | `Invoke-WorkspaceChecks.ps1`; `psmutant.config.json` | one place to add a check or a target |
| Declarative catalogue | manifests read as inert data by `WorkspaceProjects.psm1`; `PrivateData.QuietCli.BuildProjects` | no launcher list to edit |
| Functional core, imperative shell | pure library functions, effects behind `ShouldProcess` in the entry point | previewable, mutation-testable |
| Receipt / journal | release flow, image receipts, source SHA-256 receipts | resumable and auditable effects |

## Choosing

| You need | Use | Not |
| --- | --- | --- |
| a new native tool or command family | a handler registered by a business module | a `switch` on the tool name in Core |
| a new repository check | one registry entry and its library | a step copied into each workflow |
| a new compiled consumer | a `BuildProjects` declaration | an edit of the build launcher |
| the same rule in PowerShell and C# | one definition, a thin wrapper on the other side | two implementations kept in sync by hand |
| a variant of an operation | a parameter of the existing library function | a copied script |

## Example

```powershell
# Plug-in: the business module registers; Core resolves, without knowing Git
Register-QuietHandler -Id 'Quietly.Git' -Definition $definition

# Registry: one line adds a check everywhere it must run
@{Name='AgentInstructions';Script='Test-AgentInstructions.ps1';Arguments=@{WorkspaceRoot=$WorkspaceRoot}}
```

## Do not

- Introduce a speculative framework, a catch-all utility class or an interface with one implementation and no test double.
- Force genuinely different semantics into one abstraction.
- Add a layer that only forwards calls.
- Move code across a boundary for line count alone: require a measured cost or a duplicated rule.

Record a boundary change in the matching guide, for example [PowerShell and C# boundaries](../docs/README-powershell-csharp-boundaries.md) or [modules](../docs/README-modules.md).
