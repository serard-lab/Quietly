---
kind: facet
scopes: **
facets: debugging, testing, reporting
---
# Debugging a failure

A red hosted run: [diagnose-ci](diagnose-ci.md). Where reports live: [reporting](reporting.md).

## Method

1. **Read the report, not the console.** The saved report holds the failing test name, the file, the message and the stack. Console lines wrap and truncate.
2. **Classify before fixing.**

| Class | Sign | Action |
| --- | --- | --- |
| product | the same input fails on a clean build | fix the code, add the regression test |
| test | the assertion or the fixture is wrong | fix the test, and say why the product is right |
| environment | fails on this machine only: path length, antivirus, blocked download, stale binary | fix or report the environment; never weaken the test |
| infrastructure | runner, network, registry, cache | report as Unknown; never infer a product result |
| nondeterministic | passes and fails on the same revision | find the uncontrolled input: seed, time, order, port |

3. **Reproduce the exact run**: the same suite, the same filter, the same seed, in a fresh process.
4. **Reduce** to the smallest input that still fails.
5. **Fix the cause**, then add a deterministic test that names the origin.

```powershell
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/CiImpact.Tests.ps1 -Seed 61207
```

```powershell
It 'ends a link target at a control character (fuzz seed 1735397169, case 14)' { }
```

## Never

- Rerun to learn whether a failure is related to the change. A second run answers nothing about the first.
- Retry a timeout. A timeout is a reported outcome.
- Delete a diagnostic, a report or a failing fixture to get a clean run.
- Mark a test skipped, or widen a tolerance, to make it pass.
- Call a failure flaky without the uncontrolled input that explains it.

## Tools

| Script | Use |
| --- | --- |
| `Watch-Tests.ps1` | read-only monitor of a local run; closes after the saved terminal result |
| `Watch-GitHubRun.ps1` | follows one existing hosted run; never dispatches, retries or cancels |
| `Export-CiFailureDiagnostics.ps1` | bounded, credential-redacted bundle from an allowlist of CI report files |
| `Invoke-ContainerRuntimeDiagnosis.ps1` | diagnoses a prepared Linux image without pulling or rebuilding |
| `Initialize-Profilers.ps1` | checksum-pinned diagnostic tools in an isolated cache, on explicit request |

## Local traps

| Symptom | Cause |
| --- | --- |
| behaviour of an old build | a reused session holds stale assemblies: use a fresh process, rebuild |
| `Filename too long` in a fixture | a deep temporary root on Windows: see [platforms](platforms.md) |
| a downloaded PowerShell host refuses to load | the Internet zone mark: `Unblock-PowerShellHost.ps1` |
| very slow local runs on Windows | antivirus scanning; `Fix-WindowsDefender.ps1` needs an explicit request |
| a diff on every line | CRLF written by a tool: see [coding](coding.md) |

## Reporting

State the class, the evidence and the scope: suite, filter, host, revision. Say what you did not reproduce. A fix without a failing-then-passing test is a hypothesis: see [testing](testing.md).
