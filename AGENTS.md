# Quietly monorepo: agent instructions

Rules for developing this repository. To use the product elsewhere, read [docs/agents/AGENTS.md](docs/agents/AGENTS.md).
Start with [README.md](README.md), then the README of the module you touch. Preserve the original modules outside this root.

## Always

1. **Stay on the current branch.** Never switch branches automatically. Ask for the user's explicit approval before running any script or command that could switch branches. Never edit, commit or push on `develop`. See [Git](.agents/git.md).
2. **Script first.** A repeatable operation runs through `scripts/` ([index](docs/scripts/README.md)). Extend a script before adding one. A one-off goes in a temporary `.ps1` under `.claude_tmp/` (rules 11 and 12).
3. **One fresh process per command**: `pwsh -NoProfile -File scripts/<Script>.ps1`. Never nest it or reuse a session.
4. **Native commands go through `quiet`.** Import the local Core manifest once per process (and Git's for Git commands). Rebuild stale binaries first. Automation scripts are the exception. Example: [reporting](.agents/reporting.md).
5. **Nothing is implicit.** A build or a test never commits, pushes or publishes. A commit never pushes; a push never tags.
6. **Honest evidence.** Skipped, filtered, partial or timed-out is never success. Report local and hosted results separately.
7. **Bounded output.** Deliver a summary, not a dump. Never spool native output.
8. **Secrets stay out.** Never print, stage, commit or pass a `.env` value or a token.
9. **Text is UTF-8 with LF.** Never normalize binaries or recorded evidence.
10. **Docs move with behaviour**, in the same change.
11. **Temporary files stay in the workspace.** Write scratch files, intermediate outputs and throwaway scripts under `.claude_tmp/` or `.tmp/` at the repository root (both gitignored), never under `%TMP%`, `%TEMP%`, the system temp folder or `%LOCALAPPDATA%/Temp/claude/`, even when a harness offers a scratchpad there.
12. **Every script previews.** Each `.ps1` you write, even a throwaway such as `.claude_tmp/list-survivor-candidates.ps1`, declares `[CmdletBinding(SupportsShouldProcess)]` and guards its effects with `$PSCmdlet.ShouldProcess`, so `-WhatIf` runs it without changing anything.

## Scopes: read the file of every path you touch

| Paths | Read |
| --- | --- |
| `scripts/**` | [scripts](.agents/scripts.md) |
| `docs/scripts/**` | [script-docs](.agents/script-docs.md) |
| `test/scripts/**` | [script-tests](.agents/script-tests.md) |
| `scripts/RunProfiles/**` | [run-profiles](.agents/run-profiles.md) |
| `*.ps1`, `*.psm1`, `*.psd1` | [powershell](.agents/powershell.md) |
| `*.cs` | [csharp](.agents/csharp.md) |
| `*.c`, `*.h` | [c](.agents/c.md) |
| `src/Core/**` | [engine](.agents/engine.md), [engine-qualification](.agents/engine-qualification.md) |
| `src/Git/**`, `src/Vagrant/**` | [companions](.agents/companions.md) |
| modules, solutions, build | [workspace](.agents/workspace.md) |
| native PTY sources and tests | [native-pty](.agents/native-pty.md) |
| `src/**/third_party/**` | [third-party](.agents/third-party.md) |
| `src/**/resources/**` | [resources](.agents/resources.md) |
| `.github/workflows/**` | [workflows](.agents/workflows.md) |
| `.github/actions/**` | [actions](.agents/actions.md) |
| CI images | [ci-images](.agents/ci-images.md) |
| `build/**` | [build-locks](.agents/build-locks.md) |
| `.env`, runtime resolution | [environment](.agents/environment.md) |
| `global.json`, `*.csproj` | [dotnet](.agents/dotnet.md) |
| credits documents and blocks | [credits](.agents/credits.md) |
| `docs/audits/**` | [audits](.agents/audits.md) |
| `docs/agents/**` | [agent-docs](.agents/agent-docs.md) |
| `AGENTS.md`, `.agents/**` | [agent-instructions](.agents/agent-instructions.md) |
| editor settings, setup, daily loop | [workstation](.agents/workstation.md) |

## Facets: read the file of every activity involved

| Activity | Read |
| --- | --- |
| trace a rule to its `RAC-*` requirement | [rac](.agents/rac.md) |
| draw a boundary, choose a pattern | [architecture](.agents/architecture.md) |
| shape a class, a module, a function | [design](.agents/design.md) |
| write code | [coding](.agents/coding.md) |
| raise, report or bound an error | [errors](.agents/errors.md) |
| depend on a host, a path, an OS | [platforms](.agents/platforms.md) |
| change a public surface | [compatibility](.agents/compatibility.md) |
| write, select or run tests | [testing](.agents/testing.md) |
| investigate a failure | [debugging](.agents/debugging.md) |
| claim coverage or qualification | [qualification](.agents/qualification.md) |
| read or produce reports | [reporting](.agents/reporting.md) |
| measure or claim performance | [performance](.agents/performance.md) |
| handle secrets, pins, rights | [security](.agents/security.md) |
| add or bump a dependency | [dependencies](.agents/dependencies.md) |
| write or move documentation | [documentation](.agents/documentation.md) |
| review a change | [review](.agents/review.md) |
| branch, commit, push, merge | [git](.agents/git.md) |
| plan or follow CI | [ci](.agents/ci.md) |
| name a cache or an artifact, mind the 10 GiB | [caches](.agents/caches.md) |
| version, tag, release | [release](.agents/release.md) |
| package or publish | [publication](.agents/publication.md) |
| undo or report an incident | [incident](.agents/incident.md) |
| decide what needs permission | [conduct](.agents/conduct.md) |
| turn a mistake into a rule | [learnings](.agents/learnings.md) |

## Procedures: follow the steps of the task

| Task | Read |
| --- | --- |
| add an automation script | [add-script](.agents/add-script.md) |
| add a workspace check | [add-check](.agents/add-check.md) |
| add a companion module | [add-companion](.agents/add-companion.md) |
| move to another .NET SDK | [bump-dotnet](.agents/bump-dotnet.md) |
| diagnose a red hosted run | [diagnose-ci](.agents/diagnose-ci.md) |
