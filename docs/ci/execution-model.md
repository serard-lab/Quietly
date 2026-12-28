# CI execution model and local boundaries

[CI map and source dates](README.md) · [Qualification guide](../README-qualification-github.md) · [Workflow contracts](github/README.md)

## Execution paths

One `companions-ci.yml` caller plans the complete diff. Companion paths select dependent suites; Core/shared changes require All and tooling. A changed path that no rule names fails the plan with `CiImpactPathUnclassified` instead of qualifying everything. Reviewed tooling-only paths avoid product replay. Develop omits replay only with verified successful PR evidence for the identical Git tree, and still runs merged-source smoke and cache resolution. Missing proof falls back to All.

The shared `ci.yml` selects four native GA Windows host/mode rows and four Linux targets; run_preview=true explicitly adds two next-version Preview rows. Tooling runs once outside this product matrix. All executes complete Core before bounded independent companions on the same prepared image/build.

When a plan requires compiled outputs, on a pull request, develop or a manual run, a single Windows x64 job ([shared-build.yml](github/script-shared-build.md)) prepares the shared Release build, every variant included, or restores it from the content-addressed cache. A plan that measures the engine coverage adds one Linux job, for the Linux host of that measurement. A release builds the same way, without the cache, and qualifies and packages that one build. Selected consumers download the run's artifact by ID, verify the archive and use the distributions for their configured targets: product rows, smokes, companion campaigns including mutation, native and Alpine script tests, ReadyToRun, and the Git-free copy of `core-independence`, which verifies Core's distributions against its own sources. A manual run of `ci.yml` or of the ReadyToRun benchmark starts with the same Windows build. No other job compiles product code, except the mutants of a mutation campaign. [Companions workflow](github/script-companions-ci.md)

```mermaid
flowchart TD
    LOCAL[Local launcher] --> BUILD[Optional selected build]
    BUILD --> LW[Background shared worker]
    LW --> REPORT[External reports]
    LOCAL --> MON[Visible read-only monitor]
    REPORT --> MON
    PR[Shared build producer] --> PA[Verified build artifact]
    GH[GitHub product job] --> GB[Load shared artifact]
    PA --> GB
    GB --> ENTRY[Invoke-GitHubCi.ps1 with SkipBuild]
    ENTRY --> MODE{Image supplied?}
    MODE -- No --> WORK[Invoke-TestWorker in selected process]
    MODE -- Yes --> TRANS[Invoke-ContainerWorker with Docker]
    TRANS --> OFF[Stage sources, binaries and restored packages]
    OFF --> GUEST[Networkless guest: same GitHub entry]
    GUEST --> WORK
    WORK --> RESULT[Terminal suite, identity and evidence reports]
```

GitHub direct execution has no desktop monitor or extra local supervision process. Direct jobs use step/job deadlines; Docker fallback has an explicit guest deadline. `SkipBuild` reuses verified outputs and still executes tests. GitHub rejects partial/incomplete summaries and passes `SkipTty`; excluded terminal campaigns do not count as passed.

## Linux selection

[Select-GitHubCiMatrix](../scripts/Select-GitHubCiMatrix.md) saves selection atomically, creating missing parents. Its matrices are disjoint and cover four native targets. With `-TargetsOnly` it writes those targets alone, for the image and report jobs. Selection failure/cancellation blocks execution; a skipped PR image producer does not implicitly skip tests.

```mermaid
flowchart TD
    T[Native Debian or Alpine x64 or ARM64 target] --> D[Load verified image on matching Ubuntu CPU]
    D --> H[Stage sources, binaries and restored NuGet dependencies]
    H --> N[Tests in networkless guest]
    N --> R[Require actual guest RID and successful terminal reports]
    R --> G[Aggregate every selected target]
```

Checkout, artifact download and NuGet restore run on Ubuntu. Debian and Alpine test their actual glibc and musl environments on the matching CPU inside networkless Docker guests. [GitHubCi](../scripts/lib/GitHubCi.md) · [Linux images](linux-images.md)

## Qualification and artifacts

```mermaid
flowchart TD
    W[Windows matrix success] --> G[Assert-QualificationGate]
    L[Selected Linux paths succeed] --> G
    P[Complete selected eight- or ten-environment profiles for Core scopes] --> G
    T[Tooling workflow when required] --> G
    S[Two mutation shards] --> U[Verified complete catalogue union]
    U --> T
    G --> R[Receipt: revision, Git tree, run and attempt]
    R --> SHA[qualified_sha only on acceptance]
```

Core evidence requires successful combined performance reporting and Core built and qualified without the Git companion (`core-independence`, a product job of ci.yml). Git/Vagrant-only scopes expect both to be skipped. Required tooling includes the functional script tests and complete PSMutant script mutation work. The gate records TTY exclusion; it does not silently qualify native PTY campaigns.

Product jobs retain functional reports and integrity-checked performance bundles. Failure-only `Export-CiFailureDiagnostics` writes an independently bounded/redacted bundle. Tooling artifacts select reports/logs instead of nested fixture trees; failed functional fixtures have a separate seven-day diagnostic artifact. A cache-only dispatch runs producers but emits no qualification receipt.

## Gallery publication

```mermaid
flowchart TD
    BUMP[Version commit on a release/* branch: Invoke-QuietRelease] --> PR[Pull request into develop]
    PR --> REQ[Quietly required CI]
    REQ --> MERGE[Merge commit on develop]
    MERGE --> CONTAINED[Tag only a commit contained in origin/develop]
    CONTAINED --> TAG
    TAG[Explicit publishable module tag or annotated batch] --> PLAN[Validate owner, version and batch leader]
    PLAN --> Q[Exact-revision All qualification]
    Q --> B[Windows all-RID ReadyToRun packaging build]
    B --> CHECK[Validate packaging outputs]
    CHECK --> PKG[Prepare selected nupkg files and hashes]
    PKG --> VERIFY[Download and verify the same prepared bytes]
    VERIFY --> AUTH{Original repository and matching tag publication intent?}
    AUTH -- Yes --> PUB[Protected PSGallery environment: publish in dependency order]
    AUTH -- No --> ART[Artifacts only]
```

Core packages embed the net11.0 engine for six RIDs; Git packages contain their parser outputs and retain the Core dependency. Manifests declare package eligibility; tests are never public targets and Vagrant remains disabled. The packaging job rebuilds after source qualification, rather than assembling the final package from matrix binaries. Its build validation and package hashes remain distinct evidence.

Tags are prepared upstream by [Invoke-QuietRelease](../scripts/Invoke-QuietRelease.md): the version commit reaches develop only through its pull request and the required check, and tags are pushed only for the merged commit. Develop pushes, PRs, manual generated-preview preparation and image-cache publication do not publish Gallery modules. Publication requires current-run/current-attempt exact-source evidence and validates the tagged checkpoint, never mutable branch HEAD. See [release tags](github/script-release-tags.md) and [publication](github/script-publish-psgallery.md).

## Local execution and maintenance

[Invoke-WorkspaceCi](../scripts/Invoke-WorkspaceCi.md) and [Invoke-ContainerCi](../scripts/Invoke-ContainerCi.md) supervise local tests with the visible monitor and external temporary report roots. Container selection is explicit argument, checkout `.env`, then Podman-first discovery; [GitHub initialization](environment.md) selects Docker. Resolution starts no daemon. Full local campaigns are explicit operations.

[Invoke-LocalWorkflow](../scripts/Invoke-LocalWorkflow.md) wraps pinned wrkflw 0.8.0 with monitoring/deadline/exit reporting. That parser cannot consume the real expression-valued image matrices; replacing them for an emulator would test another definition. Hosted host identities and token permissions require actual GitHub execution. The separate self-hosted `qualification.yml` capability runner remains unimplemented and fails closed. Manual ReadyToRun A/A–A/B is informational and never a qualification dependency.

Every workflow has a reviewed source SHA-256 receipt, generated graph and job/script table. `Sync-GitHubWorkflowsReadme -Apply` regenerates structure but does not author or refresh reviewed source receipts. The [workspace check registry](../scripts/Invoke-WorkspaceChecks.md) also checks case metadata, script docs/safety/contracts, resources and credits. It runs locally, during commit preparation and in the `source-checks` job of `companions-ci.yml`, on every pull request and develop push. These checks establish structural alignment, not a successful hosted matrix.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
