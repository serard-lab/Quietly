# Pull requests and CI options

Use [Publish-WorkspacePullRequest.ps1](scripts/Publish-WorkspacePullRequest.md) to commit, push, publish the PR and monitor its CI from `develop`. Use [New-PullRequest.ps1](scripts/New-PullRequest.md) when the branch is already pushed. Both compose the standard checklist and optional Markdown footer. The GitHub PR form supplies the same checklist. The planner accepts the raw description as `-PullRequestBody`, including for [local working-tree previews](scripts/New-CiImpactPlanFile.md).

Click a checkbox in the PR description to request or clear an effect for its named target. The checklist groups the available effects by companion and includes repository scripts under **Scripts**. The final sequential option applies to every mutation target.

## Repository script mutation

Run PSMutant on every module of `test/scripts/psmutant.config.json`. PSMutant changes one operator, literal or condition of a module at a time in a sandbox copy, and checks that the module's unit tests detect the change. Every module must score 100 % with no survivor. The jobs run on Linux; the few modules whose code depends on Windows also run on Windows.

## Refresh the script mutation cache

Run every mutant of the selected modules again, without the verdicts of the previous report, and upload the new report as the seed of the next run. This applies to the modules the diff selects, or to every module when repository script mutation is checked.

## Script test workers

Run every script test again with 1, 3, 5, 8 or 11 workers. Each checked count starts one job on Windows, on Ubuntu and on Alpine, in parallel, and a failure blocks the pull request. Without a checked count, the script tests that the diff selects run with the processors of the runner minus one, at least one.

Use it to find a test file that leaves state behind for another one. A run with coverage starts one process per worker, and each process runs a group of test files in a fixed order, so the worker count decides which files share a process:

- **1 worker** runs every file in the same process. It exposes nearly every leak from one file to a later one, and takes the longest: more than half an hour on a hosted runner.
- **3, 5, 8 and 11 workers** give other groupings. They show a leak that a file in between hides, and failures that depend on load.

Checking a count runs every test, even when the diff selects a few: a partial run gives each file its own process and cannot show such a leak. To reproduce a run locally, pass the same count, for example `./scripts/Invoke-ScriptsTests.ps1 -Coverage -ThrottleLimit 1 -TimeoutSeconds 5400`.

## Renew images caches

Check **Renew images caches** to rebuild the selected Linux image chains. The run skips the existing Actions archive, BuildKit cache and GHCR images. It saves the new archive under a key for this PR run and attempt when the workflow has cache write access. Later runs prefer the newest renewed cache for the same recipe fingerprint when it is visible to them. A renewal-only PR prepares all declared Linux image chains without adding product suites. PRs have no GHCR publication path. Clear the checkbox to resume normal cache reuse. The publish script also accepts `-RenewImageCaches`.

## Engine mutation

Every pull request that qualifies Core runs the Stryker.NET campaign of the C# engine, as develop does, and `Quietly required CI` waits for it: the pull request merges only when every mutant is killed. One exception: when a changed workflow alone qualifies Core, the engine coverage is measured and the campaign does not start, because a workflow holds no code of the engine. The campaign runs in twenty-four `windows-2025` batches of similar size, then merges their reports into one report of the whole engine. The batches start only once the line and branch coverage of the engine, joined from Windows and Linux, reached 100 %: that check is required too, takes minutes, and finds untested code before hours of mutation. Each batch installs the Windows build of the run, because some tests start the engine as a process, then compiles only its own mutants. A batch and the merged report fail when the killed mutants are under 100 %. Expect the required check to take hours: a batch may run for 150 minutes once it has a runner. A push that changes nothing the campaign reads (the Core module without its Markdown files, its engine cases, the build and package pins, the campaign scripts) reuses the reports of the previous run instead: each batch that killed every mutant there, within 30 days, can be removed from the matrix by the Windows coverage job. The merge names the source revision. A rerun of the run merges one report per batch, the one that the plan of that attempt names, whatever its earlier attempts left. A campaign without coverage looks up previous reports in each batch. A batch that failed always runs again. Check **Engine mutation testing** on a **Core** row to run the campaign on a pull request that does not qualify Core, or that only changes a workflow; it is then required too, and starts without a coverage measurement. The publish script also accepts `-EngineMutation`. Details: [Measure-EngineQualification](scripts/Measure-EngineQualification.md).

## Companion mutation

Run the selected companion's mutation campaign as declared in `build/companions.yaml`. The campaign checks whether the tests detect changes to the companion's behavior. The **Scripts** mutation checkbox selects all repository script mutation targets.

## Companion performance

Measure one unprofiled test run for the selected companion. The elapsed time starts after the build and includes the test harness and process startup. Each job publishes the duration, runtime identifier and worker count with the campaign reports. Use the ReadyToRun checkbox for the separate Core cold-start comparison.

## Companion profiling

Measure the selected companion's PowerShell test pass with PSProfiler. When mutation is checked for the same companion, the profiler runs during that mutation pass.

## Sequential mutation workers

Run companion checks and shards one at a time, with one worker per shard. Use this to diagnose failures that depend on concurrency.

## ReadyToRun performance

Run a paired cold-start comparison of the same revision on each existing target: the default ReadyToRun build is the
baseline and an IL build the candidate, so a `slower` verdict means that ReadyToRun helps. Manual ReadyToRun
dispatches can enable an A/A control for calibration.

## PowerShell Preview

Qualify Core with the locked Windows Preview hosts alongside the production matrix.

## Draft pull requests

A draft runs nothing: no workflow starts a job for it, so you can check the CI options of its description first. Its companions run reports `Quietly draft CI`, skipped, never the required check. Marking the pull request **Ready for review** plans it, starts the selected campaigns on the same revision and reports `Quietly required CI`; the workflow map check starts then too, when the pull request changes one of its inputs. Converting a pull request back to a draft starts nothing, and its next updates run nothing until it is ready again. The scripted merge refuses a draft and a draft receipt.

## Reused results

A pull request reuses a green result of an earlier run of the same job when no change since that run reaches it, by
the rules that select the jobs of the pull request. It covers the Windows and Linux product rows, Core independence,
engine coverage, the script tests and the script mutation batches.

- a product row is reused until a change reaches its suite. The Core rows are too: the performance report then reads
  the measurements of the run that produced them and says that they were not taken on this revision;
- a script test file of a selection is reused until a change reaches it;
- Automatic script rows rerun the coverage groups that a test edit reaches and the groups that executed a changed
  library. The merge checks every file exactly once and enforces 100% over the command set measured in this run.
  Only a change of a measured library, of a script test, of a file under `docs/` or of a Markdown file keeps a
  group: a change of an entry script, of a shared test helper, of the inventory, of the runner context or of any
  other path requires a full measurement. Such a row deals its files into at least eight groups, so that a later
  change reaches few of them; a run that reuses nothing pays about two to three minutes more for it, by an estimate
  from run 52214614579 ([ScriptsTestShards](scripts/lib/ScriptsTestShards.md)). A row with a checked worker count
  keeps one group per worker, and is reused as a whole or not at all.
- Native script hosts check mutation reports before expanding the matrix. Only missing or affected batches need
  runners. The final check still requires every selected module on each applicable platform.
- Windows and Linux can reuse their own engine coverage points. The report still merges the two hosts and
  enforces both thresholds. The report identifies the origin of each reused measurement.

The job summary lists what was reused, with the run that produced it. The qualification gate of such a run withholds `qualified_sha`, and develop
qualifies everything again after the merge: a reused result never qualifies a delivery.
[Invoke-CiResultCache](scripts/Invoke-CiResultCache.md)

## CI results

The diff controls obligatory qualification, and every changed path falls under a rule of the planner:

| The pull request changes | It runs |
| --- | --- |
| only `docs/**`, `icons/**` or Markdown files | the source checks and the plan, no campaign |
| repository scripts or their tests | the script tests and mutation targets they reach |
| a file that only scripts and their tests read, such as a workflow that no pull request run executes | every script test, no product |
| a product module | its companion, and smokes of its dependents |
| `companions-ci.yml` or a workflow that it calls | every companion and every script test; the script mutation targets that the same diff reaches; no engine mutation |
| a shared input: an action, an image recipe, a pin | every companion and the full tooling |
| a module removed or renamed below `src/<Companion>/` | that companion, and smokes of its dependents |
| a directory removed below `src/`, outside every companion | every companion and the full tooling |
| a path that no rule names | nothing: the plan fails with `CiImpactPathUnclassified`, and the required check with it |

The last row is deliberate. The planner used to qualify everything for an unknown path, which hid the missing rule behind a long run. It now names the path, and the fix is a rule in `scripts/lib/CiImpact.psm1`: see [CiImpact](scripts/lib/CiImpact.md#every-path-falls-under-a-rule).

The shared check registry runs once, in the `source-checks` job, on every pull request. The workflow map has its own path-filtered check, which starts when a workflow, an action, a script or one of their docs changes. A change limited to a companion's test project runs that companion without dependent runtime smokes. Checked options add work, and a change to the description starts a fresh PR run. A title-only edit starts nothing: its run skips every job, cancels no run in progress and leaves the required check of the revision as it is. The standard Core profiling follows Core qualification. ReadyToRun requires complete measurements when selected. Either direction of the performance result is valid. A manual ReadyToRun run remains informational.

For mutation or companion profiling results, open the GitHub Actions run summary and download the campaign artifact. Open `report.html` in a browser or view the measurement tables in `report.md`. Both reports show the original campaign outcome. The artifact also contains the available JSON evidence. [Campaign report evidence](scripts/lib/CampaignReports.md)

The required check records the PR, source SHA, tested merge SHA, normalized choices and attempt. Use [Merge-PullRequest.ps1](scripts/Merge-PullRequest.md) or the scripted commit or release flow to require fresh evidence. A green check for a different selection cannot authorize scripted merge. For existing PRs, rerun on the updated workflow to obtain the receipt. The GitHub merge button can still display the previous conclusion while the new run starts. GitHub's merge API pins the source SHA.

To qualify product suites manually, dispatch `companions-ci.yml` with `suites`. For a smoke or build, dispatch `ci.yml` with the suite, mode and optional tooling disabled.

```powershell
gh workflow run companions-ci.yml -f suites=Core,Git
gh workflow run ci.yml -f suite=Git -f qualification_mode=smoke -f run_tooling=false
```

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
