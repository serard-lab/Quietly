---
kind: procedure
scopes: .github/workflows/**, scripts/Watch-GitHubRun.ps1, scripts/Export-CiFailureDiagnostics.ps1
facets: ci, debugging, git
---
# Procedure: diagnose a red hosted run

Method and classes of failure: [debugging](debugging.md). Planning and required check: [ci](ci.md). Following a run after a push needs an authorization, unless the user asked to follow the pull request: see [conduct](conduct.md).

## Steps

1. Identify the run of the exact pushed revision, and follow it to its final result. The script never dispatches, retries or cancels.

```powershell
pwsh -NoProfile -File scripts/Watch-GitHubRun.ps1 -RunId <run-id>
```

2. Read the CI plan of that revision (`artifacts/plan.md` locally, the `serard-lab-quietly-ci-plan` artifact of the run): it says which suites were selected and why. A job that the plan did not select did not fail, it did not run.
3. List the failed jobs and read each failure bundle. The workflows produce it with `Export-CiFailureDiagnostics.ps1`: bounded, redacted, from an allowlist of report files. Read the report before the raw log.
4. Classify each failure: product, test, environment, infrastructure or nondeterministic. Write the class and its evidence down before changing anything.
5. Reproduce a product or test failure locally with the same suite, in a fresh process:

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite <Suite>          # Windows host
pwsh -File scripts/Invoke-ContainerCi.ps1                                    # prepared Linux images only: no pull
pwsh -File scripts/Invoke-LocalWorkflow.ps1 -WrkflwPath <wrkflw> -Mode Validate   # one explicit local workflow operation
```

   A failure that exists on one RID only is reproduced on that RID or reported as not reproduced: see [platforms](platforms.md).
6. Fix the cause and add the test that fails without the fix: see [testing](testing.md).
7. Commit the checkpoint. Push only when authorized, with one checkpoint comment (RAC-PR-001): see [git](git.md).
8. Follow the new run of the new revision to its final result.

## Infrastructure failures

- A runner, a network, a registry or a cache failure is reported as Unknown, with the job and the message.
- Never conclude that the change is fine because the failure looks unrelated. Show the evidence that it is.
- A stale cache is renewed through the pull request option for it, not by disabling a verification.

## Never

- Rerun a job, or close and reopen the pull request, to see whether it turns green.
- Use a CI-skip directive, bypass the required check or merge with `--admin`.
- Push a speculative fix to let CI find out whether it builds. Validate locally first.
- Report local results as hosted results, or the reverse.

## Done when

- `Quietly required CI` passes on the exact revision that would be merged; or
- every remaining failure is reported with its class, its evidence and what was not reproduced, and the decision is with the user.
