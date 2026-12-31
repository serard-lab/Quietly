# Quietly monorepo: agent instructions

Rules for developing this repository. To use the product elsewhere, read [docs/agents/AGENTS.md](docs/agents/AGENTS.md).
Start with [README.md](README.md), then the README of the module you touch.
What needs permission: [conduct](.agents/conduct.md). Daily loop: [how-to-develop](.agents/how-to-develop.md).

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

- [`scripts/**`](.agents/scripts.md)
- [`docs/scripts/**`](.agents/script-docs.md)
- [`test/scripts/**`](.agents/script-tests.md)
- [`scripts/RunProfiles/**`](.agents/run-profiles.md)
- [`**/*.ps1`, `**/*.psm1`, `**/*.psd1`](.agents/powershell.md)
- [`**/*.ps1`, `**/*.psm1`: script blocks that PowerShell calls](.agents/powershell-blocks.md)
- [`**/*.cs`](.agents/csharp.md)
- [`**/*.c`, `**/*.h`](.agents/c.md)
- [`src/Core/**`](.agents/engine.md)
- [`src/Core/**`: coverage and mutation](.agents/engine-qualification.md)
- [`src/Git/**`, `src/Vagrant/**`](.agents/companions.md)
- [`src/**`, `Quietly.slnx`: modules, solutions, build](.agents/workspace.md)
- [`src/Core/src/Quietly/native/**`: native PTY and its tests](.agents/native-pty.md)
- [`src/**/third_party/**`](.agents/third-party.md)
- [`src/**/resources/**`](.agents/resources.md)
- [`.github/workflows/**`](.agents/workflows.md)
- [`.github/actions/**`](.agents/actions.md)
- [`.github/containers/**`: CI images](.agents/ci-images.md)
- [`build/**`](.agents/build-locks.md)
- [`scripts/lib/EnvFile.psm1`: the .env file, runtime resolution](.agents/environment.md)
- [`global.json`, `src/**/*.csproj`](.agents/dotnet.md)
- [`CREDITS.md`: credits documents and blocks](.agents/credits.md)
- [`docs/audits/**`](.agents/audits.md)
- [`docs/agents/**`](.agents/agent-docs.md)
- [`AGENTS.md`, `.agents/**`](.agents/agent-instructions.md)
- [`.vscode/**`, `.wsl/**`: editor settings, setup](.agents/workstation.md)

## Facets: read the file of every activity involved

- [trace a rule to its `RAC-*` requirement](.agents/rac.md)
- [draw a boundary, choose a pattern](.agents/architecture.md)
- [shape a class, a module, a function](.agents/design.md)
- [write code](.agents/coding.md)
- [raise, report or bound an error](.agents/errors.md)
- [depend on a host, a path, an OS](.agents/platforms.md)
- [change a public surface](.agents/compatibility.md)
- [write, select or run tests](.agents/testing.md)
- [investigate a failure](.agents/debugging.md)
- [claim coverage or qualification](.agents/qualification.md)
- [read or produce reports](.agents/reporting.md)
- [measure or claim performance](.agents/performance.md)
- [handle secrets, pins, rights](.agents/security.md)
- [add or bump a dependency](.agents/dependencies.md)
- [write or move documentation](.agents/documentation.md)
- [review a change](.agents/review.md)
- [branch, commit, push, merge](.agents/git.md)
- [plan or follow CI](.agents/ci.md)
- [name a cache or an artifact, mind the 10 GiB](.agents/caches.md)
- [version, tag, release](.agents/release.md)
- [package or publish](.agents/publication.md)
- [undo or report an incident](.agents/incident.md)
- [decide what needs permission](.agents/conduct.md)
- [turn a mistake into a rule](.agents/learnings.md)

## Procedures: follow the steps of the task

- [develop a change locally, in a checkout or a worktree](.agents/how-to-develop.md)
- [add an automation script](.agents/add-script.md)
- [add a workspace check](.agents/add-check.md)
- [add a companion module](.agents/add-companion.md)
- [move to another .NET SDK](.agents/bump-dotnet.md)
- [diagnose a red hosted run](.agents/diagnose-ci.md)
