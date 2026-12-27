---
kind: facet
scopes: **
facets: reporting
---
# Reports, monitors and summaries

## Where local reports live

Store local test progress, summaries, logs and mutation reports under `.tmp/<category>/<run-id>` at the repository root, which Git ignores. Never under the system temporary directory: see [AGENTS.md](../AGENTS.md) rule 11.

```powershell
Import-Module ./scripts/lib/ReportPaths.psm1 -DisableNameChecking -ErrorAction Stop
Get-QuietReportRoot -WorkspaceRoot . -Category tests    # resolve it; never hard-code a user name or a path
```

- Never recreate local report directories under `artifacts/`.
- Companion reports are under `tests`. Container, Gallery-validation and mutation reports use separate categories.
- Launchers print the exact run path and the command that reopens the monitor.
- Preserve an explicit `-RunDirectory` override. Do not move an active run.
- CI keeps repository `artifacts/` paths for its upload contracts.
- Keep toolchains, package outputs and the protected monorepo-migration archive separate from test reports.
- `.tmp/` is scratch, cleared by hand. Export evidence that needs durable retention before cleanup. Never silently delete failure diagnostics, seeds or mutation results.

## Monitors

- Local test runs require the visible PowerShell monitor, with the normal profile, UTF-8, stable framing and automatic closure after a saved terminal report. Headless mode is for CI.
- A report monitor is read-only. It streams bounded tails of the run's existing diagnostic files.
- It distinguishes observed bytes and lines from test counts.
- It retains project identity and resize-aware framing, and closes after a saved terminal summary.

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git     # opens the monitor, prints the run path
pwsh -NoProfile -File scripts/Watch-GitHubRun.ps1 -RunId <run-id>   # follows a hosted run to its final result
```

## Script output

- Keep purposeful progress lines and terminal summaries, including failures, crashes and timeouts.
- A long run streams its own existing reports.
- Never automatically capture native business output or collect product events for logging.

```text
Progress: Validate workspace contract ScriptLayout.
Summary: ScriptLayout = Success
```

## Agent commands

A native command (`git`, `dotnet`, `gh`) runs through `quiet` from this checkout. `Invoke-Quiet.ps1` imports the local Core manifest, and the Git companion on request, into one fresh process:

```powershell
# Objective: List the pending changes of the checkout.
pwsh -NoProfile -Command "& ./scripts/Invoke-Quiet.ps1 -Companion Git -Code { quiet -AsObject git status }"
```

- A longer analysis goes in a throwaway script under `.claude_tmp/` that calls `Invoke-Quiet.ps1` the same way. Usage of `quiet` itself: [docs/agents/AGENTS.md](../docs/agents/AGENTS.md).
- Analyse the result of a command and deliver a bounded summary. Never dump arbitrary output.
- Report what was observed, with its scope: the suite, the filter, the host, the revision.
- Report local planning and actual hosted check results separately.
- When a step fails, give the failing output. When a step was skipped, say so.

## Evidence in reports

- Summaries carry `Partial`, `Incomplete`, `StoppedAt` and `Skipped`: see [qualification](qualification.md).
- Execution evidence retains the Git revision and tree, the dirty state, the actual source hashes and the build manifests.
- Preserve mutation reports and distinguish killed, survived, invalid, timed-out and infrastructure-failed mutants. Upload reports even when a gate fails.
- Frame-name counts in a profile are not CPU percentages: see [performance](performance.md).
