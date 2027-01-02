# Quietly documentation

Quietly turns CLI output into PowerShell objects and real-time events. Start with [installation](../README.md#how-to-install) or [run the 10,000-test example](../README.md#try-the-10000-test-example) to see how a listener can report the first failure while the remaining tests run.

## Choose a starting point

| Audience | First task | Guides |
| --- | --- | --- |
| Developers | Read named fields from a command and check that the result is complete. | [Quick start](../README.md#quick-start) · [Result fields](README-streaming.md#anatomy-of-a-result) |
| Teams | Share a parser across local scripts, CI pipelines and coding agents. | [Write a handler](README-create-git-handler.md) · [Test a companion](README-add-companion-tests.md) · [Configure an agent](README-agents.md) |
| Enterprises | Assess delivery costs, retention and coverage for the platforms you use. | [Measurements and privacy](README-measurements.md) · [Configuration](README-configuration.md) · [Qualification](README-qualification.md) |

## The three pillars

- **Token Efficiency** · [Select the fields an agent needs](agents/examples.md#projection) and [measure the delivered text](README-measurements-delivery-identity.md).
- **Structured Output** · [Turn stdout and stderr into objects](README-streaming.md) and [reuse the parser in a companion](README-modules.md#write-your-own-module).
- **Event-Driven Automation** · [Emit events and register listeners](README-streaming.md#callback-pitfalls) or [lint files as they change](../README.md#automate-a-code-review-task).

## Usage guides

- [First-time Windows bootstrap](./README-first-setup.md)
- [.NET SDK installation and global.json updates](README-dotnet-and-global-dot-json.md): release checks, verified portable SDKs, optional images and backed-up SDK pins.
- [Streaming, callbacks and results](README-streaming.md): build business projections and interpret outcome, execution and completeness.
- [Recall](README-recall.md): capture native evidence explicitly and analyze it again without rerunning the command.
- [Hosting and native transports](README-hosting.md): choose engine hosting and understand pipes and PTY.
- [Configuration](README-configuration.md): create a minimal YAML file, validate it, reload it and inspect active settings.
- [Measurements and privacy](README-measurements.md): interpret measured volumes, delivery budgets and retention boundaries.
- [Quietly with AI agents](README-agents.md): install production instructions for an agent.
- [PowerShell Gallery installation](README-PSGallery.md): install packages and check runtime and platform requirements.

## How to

- [Support multiple versions of a native executable](README-how-to-multi-versions.md) · choose an installation, register version-specific handlers and verify routing.

## Companions

- [Use a companion](README-modules.md) · import a module, inspect its handlers and check a first result.
- [Write a handler](README-create-git-handler.md) · try a Git handler, load it from a standalone module and verify its output. See [handler selection and diagnostics](README-companion-handler-selection.md) for the runtime contract.
- [Integrate and test a companion](README-add-companion.md) · create a monorepo group and connect it to CI. Follow [the Vagrant test example](README-add-companion-tests.md) to register and verify a business case.

### Products and test suites

- [Core](../src/Core/src/Quietly/README.md) and [Core tests](../src/Core/test/Quietly.Tests/README.md), including [security audit regression tests](../src/Core/test/Quietly.Tests/audit/README.md).
- [Git](../src/Git/src/Quietly.Git/README.md) and [Git tests](../src/Git/test/Quietly.Git.Tests/README.md).
- [Git command reference](README-git-command-reference.md): command forms grouped by their returned data, shared results and implementation links.
- [Vagrant](../src/Vagrant/src/Quietly.Vagrant/README.md), [Vagrant tests](../src/Vagrant/test/Quietly.Vagrant.Tests/README.md) and the [shared Vagrant fixture](../src/Vagrant/test/Quietly.Vagrant.Tests/fixture/README.md).
- [Repository script tests](../test/scripts/README.md) cover the automation, the release gates and six-RID packaging outside the native matrix.

## Agent instructions and examples

The [agent documentation index](agents/README.md) identifies distributed instructions, generated files and repository-only guides, including their editing rules.

- [Production instructions](agents/AGENTS.md) and [generated skill form](agents/SKILL.md).
- [Codex](agents/codex.md) and [Claude Code](agents/claude.md) integration guides.
- [Extended examples](agents/examples.md): projections, measured gains, Recall and evidence transfer.
- [Non-Git example](agents/non-git-example.md): analyze installed .NET SDKs with explicit callbacks.
- [Persistent PowerShell process](agents/persistent-shell.md): retain a session across agent tool calls.
- [Troubleshooting](agents/troubleshooting.md): investigate loading errors, failed results and incomplete evidence.

## Technical contracts and boundaries

- [Configuration reference](README-configuration.md): YAML schema, precedence, validation and reload behavior.
- [Delivery identity and token measurements](README-measurements-delivery-identity.md): representation receipts, token encodings and SQLite accounting.
- [SQLite schema and queries](README-sqlite-schema-and-queries.md) with a Mermaid diagram, catalog definitions and source links.
- [Recall contract](README-recall.md): memory capture, durable journals, recovery, offline analysis and optional ZIP64 transport.
- [Compiled framing and direct engine hosting](README-performance-and-hosting.md): compatible hosts, framing boundaries and measurement reproduction.
- [PowerShell and C# boundaries](README-powershell-csharp-boundaries.md): responsibilities retained in PowerShell and moved into compiled components.
- [Allocation costs and actual delivery gains](README-allocation-and-delivery-metrics.md): allocation intervals, serialization measurements and unknown values.
- [Privacy and integrity internals](README-privacy-and-integrity-internals.md): what timeouts, closed-DTO projection, the explicit scrub and resource verification concretely do, and how a companion module could plug into them.
- [Native PTY bridge and LLVM fuzzing findings](README-native-pty-and-llvm-fuzzing.md): resize protocol, qualification layers and recorded sanitizer findings.
- [Static Unix transport bridge notices](../src/Core/src/Quietly/third_party/quietly-pty/README.md) cover the statically linked Linux bridge.
- [Why `quiet` stays a PowerShell module, not a native binary](README-why-not-native.md): ScriptBlock callbacks, native tab-completion glue and the `InProcess` zero-serialization contract.

## Development, CI and distribution

- [GitHub workflows](README-github-workflows.md) and the [generated Mermaid diagrams](README-github-workflows-diagrams.md).
- [Pull requests and CI options](README-pull-request-ci.md) · create a PR with the standard checklist and optional footer.
- [CI map and source-change landmarks](ci/README.md): workflow routing, dates/commits, script responsibilities and evidence boundaries.
- [Companion layout and selective CI](README-companion-layout-and-ci.md): grouped sources, local solutions, generated workflow profiles and dependency smokes.
- [Test classification and concurrency](README-test-classification-and-concurrency.md): explicit case metadata, fail-closed checks and process isolation.

- [Scalable companion qualification](ci/scalable-companions.md): consumer boundaries, Core independence, affected suites, intermediate caches, bounded mutation and verified develop reuse.

- [CI companions and independent integration suites](scripts/lib/CiCompanions.md): YAML declarations,
  dependency expansion, image composition and shared script entry points.

Repository development follows the root [AGENTS.md](../AGENTS.md), which routes to one file per scope and per facet under `.agents/`; [Get-AgentInstructions](scripts/Get-AgentInstructions.md) lists them with their sizes and [Test-AgentInstructions](scripts/Test-AgentInstructions.md) checks them. Consumer-project agent instructions are documented separately in the [agent index](agents/README.md).

- [Development](README-development.md): source checkout, prerequisites and builds.
- [Internal sources and external dependency locks](README-source-identity.md): Git identity, dirty-content evidence, external pins and separate commit/test commands.
- [Local scriptblock launcher](scripts/Invoke-Quiet.md): load checkout Core and run `-Code { param($runtime) ... }` in the current process.
- [Resources](README-resources.md): pinned payload preparation, optional archive caches and the [generated inventory and code dependencies](resources/README.md).
- [Development flow](README-dev-workflow.md): the tasks, lines and routes of the flow, generated from its description; run it with [Invoke-DevWorkflow.ps1](scripts/Invoke-DevWorkflow.md).
- [Automation requirements as code](README-automation-contracts.md): workflow receipts, shared commit checks, script logging policy and the [complete preview review](scripts/preview-support.md).
- [Projects, suites and package eligibility](README-workspace-projects.md): reusable manifest discovery, dynamic suite parameters and explicit public-package policy.
- [Development workstation](README-development-workstation.md): platform-specific installations and the host-aware prerequisite installer, including VS Code Stable/Insiders.
  - [Workstation maintenance](README-development-workstation-maintenance.md): disposable installation smoke tests, diagnostics and ownership-based cleanup.
- [.NET provisioning and SDK pins](README-dotnet-provisioning.md) covers portable SDK installation and pin updates. [.NET release readiness](README-dotnet-readiness.md) covers archive, image and runtime checks. The [SDK and Crossgen2 readiness guide](README-agents-sdk-readiness.md) covers ReadyToRun feasibility for the pinned SDK.
- [Local workflows with wrkflw](scripts/README-wrkflw-plan.md): pinned workstation integration, released capabilities and the explicit backlog of PowerShell usage helpers.
- [CI execution model](ci/execution-model.md): shared workers, GitHub/local boundaries, Linux routing, qualification gates and Gallery publication.
- [Deterministic local/GitHub environment](ci/environment.md): dotenv editing, runtime precedence, generated presets and the RAC-ENV-001 contract.
- [Editor extensions](README-development-editor-extensions.md): export the installed inventory and install/update the saved set in Stable or Insiders with `-WhatIf` and `-Update`.
- [Tests and qualification](README-qualification.md) links to two paths.
  - [Local tests and reports](README-qualification-local.md): suite selection, visible monitoring, opt-in campaigns and saved results.
  - [Hosted qualification on GitHub](README-qualification-github.md): workflow triggers, selected matrices, required reports and exclusions.
- [Commit-suite boundaries and PSDrive feasibility](testing/commit-workspace.md): optional local campaigns, integration labels, physical Git fixtures and pure logic separation.
- [Repository and distribution](README-distribution.md): monorepo layout, packaging and publication gates.
- [Credits and syncing](README-credits-and-syncing.md): why `CREDITS.md` is generated, the two sync scripts, their check/apply workflows and how to run the sync locally.
- [Every script has a doc](README-scripts-have-docs.md): the `docs/scripts/` documentation gate, the generated [index](scripts/README.md), and its check/apply workflows.
- [Script tests](../test/scripts/README.md): Pester 6 unit and integration tests of `scripts/`, run by [Invoke-ScriptsTests](scripts/Invoke-ScriptsTests.md), with property/fuzz helpers, coverage inventory, PSScriptAnalyzer and [PSMutant mutation](scripts/Invoke-ScriptsMutation.md).
- [Linux CI images](ci/linux-images.md): native architecture builds, GHCR cache, toolchain integrity and permissions.
- [Container runtime diagnosis](README-container-runtime-diagnosis.md): distinguish image startup configuration from raw-RID native-resource selection using isolated, monitored controls.
- [Module-specific CI containers](README-module-specific-ci-container.md): the reusable contract a Core-consumer module (for example Git) uses to build its own derived CI image on top of Core's.
- [Windows ARM64 CI](ci/windows-arm64.md): runner identity, engine publications and architecture checks.
- [Preview versions and GitHub publication](README-preview-releases.md): version identities, local tags, artifact preparation and publication receipts.

## Performance and profiling

- [Core performance evidence](../src/Core/src/Quietly/PERFORMANCES.md): measurement definitions, controlled workloads and reproduction.
- [Run profiles](README-run-profiles.md): named measurement campaigns, profiling tools and tooling qualification.
- [Cold-start A/B testing](README-ab_testing.md): paired measurements, A/A controls and interpretation of statistical verdicts.
- [ReadyToRun cold-start profiling](README-readytorun_profiling.md): prepare a separate candidate and compare it with the baseline.

## Dated audits and evidence

These reports describe their recorded revisions, environments and executed scopes. They do not qualify a later revision or replace the current qualification requirements.

- 4 November 2026: [security and software design audit](audits/2026-11-04-securite-logiciel.md), [remediation report](audits/2026-11-04-remediation.md) and [evidence JSON](audits/2026-11-04-evidence.json).
- 5 November 2026, Core: [extraction before Git](audits/2026-11-05-core-before-git.md), [Core then Git with PTY](audits/2026-11-05-core-then-git.md), [second C# pass](audits/2026-11-05-csharp-second-pass.md), [integrated hosting](audits/2026-11-05-integrated-hosting.md), [typed controls](audits/2026-11-05-typed-controls.md), [PTY streams](audits/2026-11-05-pty-streams.md) and [remediation evidence JSON](audits/2026-11-05-remediation-evidence.json).
- 5 November 2026, Git: [principal commands](audits/2026-11-05-git-principal-commands.md), [object, ref and file queries](audits/2026-11-05-git-queries.md), [revision queries](audits/2026-11-05-git-revisions.md), [path queries](audits/2026-11-05-git-path-queries.md), [reflog, blame and annotate](audits/2026-11-05-git-attribution.md), and [push extraction and apphost staging](audits/2026-11-05-git-push-csharp.md).
- 7 November 2026: [run-profile tests and mutation audit](audits/2026-11-07-run-profiles.md).
- 8 November 2026: [Core frame codec](audits/2026-11-08-core-frame-codec.md), [ecosystem usage and gap review](audits/2026-11-08-ecosystem-usage-review.md), and [run-profile tooling qualification](audits/2026-11-08-run-profile-qualification.md).
- 8 November 2026: [Vagrant companion and live dashboard authoring notes](audits/2026-11-08-emit-listeners-ui-vagrant.md) and the [execution follow-up on Emit, listeners, Vagrant and dynamic workspace catalogues](audits/2026-11-08-emit-listeners-and-vagrant.md).
- 9 November 2026: [real Vagrant provider, interactive UI and stable/preview qualification](audits/2026-11-09-provider-ui-qualification.md) and its [evidence JSON](audits/2026-11-09-provider-ui-evidence.json).
- 9 November 2026: [container runtime/bootstrap and RID resource diagnosis](audits/2026-11-09-container-runtime-diagnosis.md) and its [evidence JSON](audits/2026-11-09-container-runtime-diagnosis.json).
- 9 November 2026: [Alpine recipe correction, rebuilt image and default-host/SDK smoke](audits/2026-11-09-alpine-image-recipe.md) and its [evidence JSON](audits/2026-11-09-alpine-image-recipe.json).
- 14 November 2026: [Git status repository states, classified errors, profiles and hot-path view](audits/2026-11-14-git-status-states-profiles.md).

- [Archived Core README proposal](README-proposal.md): historical draft. Use the [maintained Core README](../src/Core/src/Quietly/README.md) for current instructions.

## Automation contracts

- [Workflow documentation and preview-safety requirements](README-automation-contracts.md)
- [GitHub workflow index and generated Mermaid graphs](ci/github/README.md)

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
