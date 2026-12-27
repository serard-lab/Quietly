---
kind: facet
scopes: **
facets: qualification, testing
---
# Qualification: what counts as proof

Guides: [qualification](../docs/README-qualification.md), [local](../docs/README-qualification-local.md), [GitHub](../docs/README-qualification-github.md).

## Full qualification

Full qualification covers all first-party Quietly executable code: the engine, native bridges, companions and repository tooling, across every required platform and host.

| Requirement | Blocks qualification |
| --- | --- |
| 100% coverage of executable code and 100% branch coverage, reported separately per implementation scope | an instrumentation gap or a missing scope |
| 100% of non-equivalent mutants killed; evidence for every excluded equivalent mutant | a survivor, invalid mutant, crash, timeout or infrastructure error |
| 100% of each declared fuzzing campaign: targets, seed corpora, execution budgets, sanitizer configurations | an unresolved crash, sanitizer finding, timeout or missing evidence |

- Retain the exact corpus, seed and execution count.
- Record the source revision, the measured scope and each outcome in the qualification evidence.

## What never qualifies

| Evidence | Status |
| --- | --- |
| a filtered run (`-Case`, `-Path`, a tag) | partial |
| a stopped or cancelled run (`-StopOnFirstFailure`) | incomplete |
| a hosted matrix with explicit exclusions | partial |
| a skipped scenario | never successful |
| a local checkpoint | not qualification evidence |
| a targeted development run | does not replace release qualification |
| a previous revision's success | never qualifies a new delivery |
| missing tooling or an unexecuted required campaign | an explicit gap, never an implicit pass or an automatic waiver |

Missing or incomplete version or platform qualification stays explicit.

## Who owns what

- Local commits and pushes on work branches (`feature/*`, `fix/*` and the others) neither require nor start companion suites. They keep the shared manifest, source and documentation checks and the external dependency integrity contracts.
- GitHub workflows own the required PR, develop and release qualification. Full, unfiltered evidence is required for the scope those workflows and the publication gates claim.
- Remote branch protection is a separate repository configuration.
- Before release or publication, execute the full required qualification matrix for the delivered revision.

## Hosted scope

- GitHub CI excludes native TTY/PTY execution and the standalone native properties, fuzzing and mutation: see [native-pty](native-pty.md). TTY is recorded as excluded.
- The GitHub gate waits for Windows, Linux and performance evidence. The local default gate still requires native mutation for Core and All.
- `qualified_sha` is exposed only after the gate passes: see [workflows](workflows.md).

## Focused suites

Focused suites give development evidence for one component. They keep the shared visible monitor and external report directories.

| Suite | Scope |
| --- | --- |
| `Recall`, `RecallMutation`, `ConfigurationDelivery` | see [engine](engine.md) |
| `DotNet` | see [dotnet](dotnet.md) |
| `Integration -Profiler` | see [performance](performance.md) |
| `Measure-EngineQualification.ps1` | C# engine line, branch and mutation figures: see [engine](engine.md) |

- The run-profile tooling is a set of `scripts/` modules: the script tests and the PSMutant campaign qualify it, see [script-tests](script-tests.md).
- Benchmark properties and malformed samples, native-boundary fixtures, profiler and cache unit cases, and actual-process smoke tests are four kinds of evidence. Report each one apart; never let one stand for another.

## Wording a claim

```text
wrong: "tests pass"
right: "Core suite, <n> cases, unfiltered, local Windows x64, revision <sha>: passed. Hosted matrix: not run."
```
