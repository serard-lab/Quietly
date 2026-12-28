# Scalable companion qualification

[Source-change landmarks](README.md#source-change-landmarks) identify the changes through 12 November 2026. The design reduces repeated preparation while retaining declared suites, targets and acceptance criteria. Elapsed-time and cache-transfer gains require hosted measurements.

## Select only the required work

[New-CiImpactPlan](../scripts/New-CiImpactPlan.md) uses the complete no-rename diff and transitive `build/companions.yaml` requirements. A companion change qualifies its owning group; Core changes qualify Core plus dependent smokes. ProjectReference edges select dependent builds. PackageReference consumers and inherited props/targets select the projects affected by central XML changes. A declared shared input qualifies every group, with its reason. A file that only scripts and their tests read selects every script test and no product. A path that no rule names fails the plan with `CiImpactPathUnclassified`. Several affected groups share one matrix. Reviewed run-profile command/store/definition paths select tooling only; shared profiler, encoding, report and build changes still require All. Mixed paths union requirements.

Core.Tests depends only on Core. Its scaffolding fixture generates a scripted Git-status companion; Git remains an executable tool without importing the real Git module. The `test/scripts` Pester tests own the repository automation and the architecture, installed-package and packaged-Recall checks; they run in the tooling workflow. Existing FrenchExDev application modules are consumers; membership does not qualify their CLI semantics.

[Build-Workspace](../scripts/Build-Workspace.md) compiles the selected dependency closure once, rejects undeclared project references and publishes portable outputs with `--no-build`. Product rows publish their tested RID. The script tests that need binaries reuse the Core and Git build of the tooling workflow. Release packaging retains its separate all-RID ReadyToRun build.

```mermaid
flowchart TD
    S[Selected product scope] --> B[One dependency-closure build per target]
    B --> C{All selected?}
    C -- Yes --> CORE[Complete Core suite]
    CORE --> FAN[Bounded independent companion workers]
    C -- No --> ONE[Selected companion runner]
    TOOL[Separate tooling workflow] --> TB[Script tests and PSMutant]
    IND[Separate Git-absent checkout] --> CT[Core build and full suite]
```

## Bound mutation concurrency

Script mutation runs on tooling runners, apart from product measurements. [tooling-ci.yml](github/script-tooling-ci.md) deals the selected modules of `test/scripts/psmutant.config.json` into sixteen batches balanced by their `_minutes`. The few modules that `_windows` lists there run again in two batches on Windows, for the lines that only Windows runs. Each batch is one PSMutant run with its own green baseline and incremental report cache. Inside a run, PSMutant dispatches every mutant from one scheduler, which stops scaling at about four workers: measured on 572 mutants, 1 worker took 186 s, 4 took 123 s, 8 took 160 s and 11 took 181 s. So parallelism comes from the batches, and each run keeps a small worker count.

```mermaid
flowchart TD
    CFG[psmutant.config.json] --> SEL[Modules the diff reaches]
    SEL --> B1[Batch 1: one PSMutant run]
    SEL --> BN[Batch 16: one PSMutant run]
    SEL --> BW[Windows batches 1 and 2: modules listed under _windows]
    B1 --> R1[result.json]
    BN --> RN[result.json]
    BW --> RW[result.json]
    R1 --> JOIN[Same SHA and attempt artifact download]
    RN --> JOIN
    RW --> JOIN
    JOIN --> V[Every selected module once per host, each batch passing]
    V --> OK[Complete: 100 %, no survivor]
```

[Assert-ScriptMutationShards](../scripts/Assert-ScriptMutationShards.md) rejects missing, duplicate, unknown or stale modules and every batch that did not pass. Batch success alone does not satisfy the tooling workflow.

Git's nine opt-in compiled mutation catalogues use independent processes, capped at two concurrent catalogues. Each owns a build tree, restores dependencies once, resets pristine sources for every mutant and forces compilation with `--no-incremental --no-restore` after its baseline restore. Each mutant executes the full assertion runner. Shared-repository cases and timing samples retain their ordered/exclusive barriers. See [classification and concurrency](../README-test-classification-and-concurrency.md).

## Reuse images and qualification evidence

Docker first probes the verified final GHCR fingerprint. A final-image hit avoids intermediate-cache transfer; a miss restores BuildKit `mode=max` cache by image/RID/fingerprint and prepares required parents in the same producer job. Cache save precedes tests. GitHub uses Docker; local resolution keeps explicit selection, checkout `.env`, then Podman-first discovery. See [Linux images](linux-images.md).

PR and develop events recompute their selective plans from the complete diff. Build reuse verifies source/payload hashes, configuration and RID slots; it never authorizes omitted qualification. Dedicated group YAML files declare their solution/source/test paths and delegate through uses/with. Cache-only manual dispatch emits no qualification receipt. Develop never publishes Gallery modules.

## Artifacts and acceptance

Ordinary tooling artifacts, and those of the Core independence job of the product qualification, contain reports, receipts and diagnostic logs, including isolated case reports. They exclude nested workspaces, binaries and packages. A failed functional tooling run additionally uploads its existing fixture trees in a separate seven-day artifact. Mutation artifacts carry the SHA, shard and attempt; the completion job downloads only the current set.

Core qualification still requires per-environment PowerShell/CLR evidence and a successful combined report. The manual ReadyToRun A/A–A/B workflow remains informational. Configure **Quietly required CI**, documentation checks and branch restrictions separately in repository rules; workflow files do not modify those settings. Release/publication requires its own exact-revision, current-run evidence.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
