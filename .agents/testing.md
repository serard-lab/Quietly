---
kind: facet
scopes: **
facets: testing, qualification
---
# Testing strategy

Property-based testing, fuzzing and mutation testing are mandatory in every implementation language. Example tests alone are not enough. What counts as proof: [qualification](qualification.md).

## Three techniques, always considered

| Technique | Write | Asserts |
| --- | --- | --- |
| Property | independent business properties and invariants over varied valid inputs | the rule, not the implementation |
| Fuzzing | malformed inputs, boundary values, state and stream sequences | only typed errors can occur |
| Mutation | meaningful behaviour changes | assertions detect them |

- Reuse and extend the existing companion test projects, generators, corpora, mutation catalogues and runners.
- Assertions must not merely duplicate the implementation.
- Keep each language's coverage and remaining gaps explicit.

```powershell
$seed = Get-QuietTestSeed
Invoke-QuietProperty -Name 'order invariance' -Seed $seed -Count 200 `
    -Generator { param($random) <# build one case from $random only #> } `
    -Property  { param($case) <# return $false or throw on violation #> }
```

## When to run a campaign

Run the relevant campaigns for:

- new or changed behaviour, parsers or serializers, protocols or input validation;
- state, lifecycle or concurrency logic;
- a bug that exposes a missing invariant;
- a change to assertions, generators, corpora or mutation tooling;
- a dependency or runtime change that affects those guarantees.

Do not rerun every campaign after every edit, read-only operation or documentation-only change.

- Scope a run to the affected component and its dependent behaviour.
- Reuse successful evidence only while its source, tests, dependencies, runtime and configuration remain applicable. Explain the selected scope, and why existing evidence is sufficient when no new campaign is needed.
- Run a deterministic regression for each discovered defect. Retain its minimized reproducer or seed.
- Bound campaign duration and resources. Retain seeds, corpora and source identity.

## Running

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git # one companion
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Core -Case '*framer*' # partial
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Core -StopOnFirstFailure # incomplete
dotnet Quietly.Engine.Tests.dll <nativeDir> --case "*framer*" --stop-on-first-failure # C# tests, direct
```

- Use the shared test launcher. A local run opens the visible monitor; headless mode is for CI: see [reporting](reporting.md).
- `-Case <wildcard>` runs only matching cases; the report is flagged partial.
- `-StopOnFirstFailure` stops at the first failing case; the report states "stopped at case N of M" and is flagged incomplete. Both options combine.
- `-Case` and `-StopOnFirstFailure` reach the Core, Git or Vagrant runner through `QUIETLY_TEST_CASE` and `QUIETLY_TEST_STOP_ON_FIRST_FAILURE`. Summaries carry `Partial`, `Incomplete`, `StoppedAt` and `Skipped`.
- `-Case` selects the PowerShell cases of a suite, never the C# cases inside the compiled runner: select those with the runner's own `--case`. A wildcard that matches no case reports `Success` with 0 passed, which is no evidence.
- The default mode of that runner omits the configuration, delivery and cmdlet cases. Select those with `<nativeDir> --configuration-delivery-only <YamlDotNet.dll> --case "*watch*"`.
- Git cases share one repository and run in order: a filter that drops an earlier case makes a later one fail.
- `--progress`, on `Quietly.Engine.Tests.dll` only, writes `Case: <name>` to standard error as each case starts. After a timeout, the last name is the case that was running.
- Ask before launching a full local companion campaign, unless the user explicitly requested that run.
- The loop around a run, and what a workstation or a worktree needs for it: [how-to-develop](how-to-develop.md).
- Mutation runs in CI. Never run `Invoke-ScriptsMutation.ps1` on the workstation, not even with `-Target`, and run the engine campaign of [engine-qualification](engine-qualification.md) there only when the user asks.
- Kill a survivor from the report of its hosted batch, prove the new test with the unit tests, and say that the mutation proof is still to come.

## Fixtures

- Tests live in the test companion, never in the business module: see [workspace](workspace.md).
- Never reset, clean or discard uncommitted workspace changes as part of a test.
- Mutating Git fixtures are owned, disposable repositories.
- Non-repository tests use an external temporary directory with parent-repository discovery explicitly blocked.
- Publication fixtures use aliases and a non-secret placeholder: see [security](security.md).

## Classification

- The Core suite is mixed, not unit-only. Real Git repositories, filesystem changes, package installation and child-process checks are integration effects.
- Identify known integration cases in report metadata. Do not label unreviewed cases as unit tests. See [commit-suite boundaries](../docs/testing/commit-workspace.md).

## Reporting outcomes

Report property and fuzz executions and mutation outcomes separately. Investigate surviving mutants. Distinguish equivalent mutants, with evidence, from missing assertions, invalid mutants, crashes, timeouts and infrastructure failures. Preserve failures.
