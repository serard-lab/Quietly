# Handoff: make the script mutation gate of PR #7 pass

Written on 2026-12-18 around 22:20 local time, by the previous agent, for the agent that takes over.
This file is untracked scratch: do not stage or commit it.

## Goal

Pull request #7 of the fork `serard-lab/QuietCli.PoSh` (`chore/optimize-container-image-creation` into `develop`)
fails on one thing only: the jobs `Development & Infrastructural scripts / Script mutation (batch-NN)` of
`tooling-ci.yml`. Every other check of hosted run 50339902607 was green.

The gate runs PSMutant 0.9.2 on `scripts/lib/*.psm1` (104 modules listed in `test/scripts/psmutant.config.json`),
judged by `test/scripts/unit/lib/*.Tests.ps1` (Pester 6.3.0) on `ubuntu-26.04`. It requires 100 %: zero surviving
mutant per module. The project decision is "100 % before merging, no accepted-survivor baseline".

The hosted run reported 2 406 survivors in 86 modules (batches 03 to 12; batches 01 and 02 were never downloaded).
The work is to bring every module to zero survivors.

## Read first

- `AGENTS.md` at the root, then the `.agents/*.md` file of every path and activity you touch. At least:
  `scripts.md`, `script-tests.md`, `powershell.md`, `testing.md`, `design.md`, `conduct.md`, `git.md`.
- The rules that shaped this work:
  - `.agents/script-tests.md`: "Kill a surviving mutant with a test. Declare a truly equivalent one under
    `equivalents` with its proof; PSMutant fails a declaration that no longer matches."
  - `.agents/design.md`: "A mutant that no test can kill often marks dead or duplicated code: remove it before
    declaring it equivalent."
  - `.agents/powershell.md` and `.agents/platforms.md`: identifiers, paths and codes compare with `-ceq`, `-cmatch`,
    `-cnotin`. Never replace `-ceq` by `-eq` to dodge a `CaseSensitivity` mutant.

## Hard constraints

- Stay on `chore/optimize-container-image-creation`. Never edit, commit or push on `develop`.
- Nothing has been staged, committed or pushed by this work. The local branch is 2 commits ahead of the remote
  (`2abd6bb`, `c1c034a`), which are the user's and are not pushed either.
- Do not push, comment on the pull request, or follow hosted CI without the user's explicit authorization. Never
  rerun a failed hosted job to see it turn green, never bypass a check, never force push.
- Commit only when asked, only your own paths: stage them, then
  `pwsh -NoProfile -File scripts/Commit-Workspace.ps1 -NoAll -Message '...'`.
- The untracked `plans/` directory and the older files of `.claude_tmp/` are the user's: leave them alone.
- One fresh process per command: `pwsh -NoProfile -File scripts/<Script>.ps1`.
- Scratch files go under `.claude_tmp/` (gitignored), never under the system temp folder. Every `.ps1` you write
  declares `[CmdletBinding(SupportsShouldProcess)]` and guards its effects with `$PSCmdlet.ShouldProcess`.
- Text is UTF-8 without BOM, LF line endings. Secrets and `.env` values stay out of every output.
- `gh` defaults to the upstream repository: pass `-R serard-lab/QuietCli.PoSh` for the fork's runs.
- Never add `-NoDefenderExclusion` to a test or mutation campaign; launch with `-Headless -Offline`.
- Ask the user before a full local mutation campaign. Targeted per-module runs are fine.
- The user works in French; repository content stays in English.
- Report local and hosted evidence separately. The local Linux check below is an Alpine container, not the hosted
  Ubuntu runner.

## How PSMutant behaves here

- `coveredLinesOnly: true`: a line no test runs on Linux is not mutated. Covering a new line creates new mutants,
  so a test that enters a multi-line Windows-only branch can add survivors. Extract such a branch into its own
  private function and mock it.
- A timed-out mutant counts as killed. The baseline suite must be green or the run is `Crash`.
- Module-level statements are mutated too.
- Operators seen: `ConditionForcing` (`X -> $true/$false`), `CaseSensitivity` (explicit `-c*`/`-i*` operators only),
  `NumberBoundary` (`n -> n-1`, `0 -> (-1)`), `NumberLiteral` (`n -> n+1`, `0 -> 1`), `StringLiteral` (`'x' -> ''`),
  `StringOperatorRemoval`, `BinaryOperator` (`-or -> -and`, `+ -> -`), `BooleanLiteral`, `ConditionalBoundary`,
  `ComparisonOperator`, `BitwiseOperator`, `ArithmeticOperator`.
- Equivalent declarations, two forms, never both for one mutant:
  - inline, on its own comment line directly above the mutated line:
    `# PSMutant-Equivalent: <original> -> <mutated>: <reason>`. Several can be stacked. Each must match exactly one
    mutant of that line: two mutants with the same description on one line are ambiguous, so split or rewrite the line.
  - in `test/scripts/psmutant.config.json` under `equivalents`:
    `"scripts/lib/<file>:<function>:<description>": "<proof of at least 20 characters>"`.
  All declarations of batches 06 to 09 are inline. The config file holds those of batches 03 to 05 only.

## Method per surviving mutant

1. Reachable, even through a double or a fabricated object: add a test (a case variant, a boundary value).
2. Redundant or dead code: simplify the code so the mutant no longer exists.
3. Truly equivalent: declare it with its proof.

Patterns that worked:

- `[0]` after a "exactly one" check: assign the pipeline to a scalar (`$x=$list|Where-Object {...}`), then test
  `@($x).Count -ne 1` or `!$x`. An empty pipeline assigned to a variable counts 0.
- `if($x){$x.Dispose()}` in a `finally`: nested `try/finally`, one per resource.
- A literal repeated on several lines (a JSON depth, an encoding): one module-level constant, so one mutant pair.
- `[ref]` placeholders for `TryParse`: `[long]::MinValue` or `[double]::NaN` instead of a numeric literal.
- `Test-Path X -> $true` guarding a cmdlet: call the public function with `-ErrorAction Stop`.
- `$ErrorActionPreference='Stop' -> ''`: `Use-QuietTestNonTerminatingError -Module <m> -Command <command the
  function calls directly> -Action {...}` (expects the message `QuietTestNonTerminatingError`).
- `$IsWindows -> $false` on Linux: `Invoke-QuietTestAsPlatform -Module <m> -Platform Windows -ScriptBlock {...}`.
- BOM mutants: assert the first byte of the written file. `[Text.UTF8Encoding]::new($false,...)` used only to
  decode: `$false -> $true` is equivalent.
- JSON depth: `ConvertFrom-Json -Depth d` accepts d nested containers; `System.Text.Json` accepts 64 and refuses 65
  by default; `ConvertTo-Json -Depth 63` writes a 64-container document whole.
- `-ForEach` data cannot read `BeforeAll` variables, and its keys must not be named like automatic variables.
- A case-insensitive class such as `[A-Za-z]` also matches the Kelvin sign U+212A: check what follows the match
  before calling `-cmatch -> -match` equivalent.

## Tools left under `.claude_tmp/` (throwaway, mine)

- `Show-Survivors.ps1 -Module <Name> [-Local] [-Width n]`: hosted survivors of one module, from
  `.claude_tmp/pr7-mutation/batch-NN/**/report.json`.
- `Test-Units.ps1 -Name A,B`: runs `unit/lib/A.Tests.ps1,...` on this Windows host. Read it through
  `| Select-String '✗|\] Success|\] Failed|Summary|Failure details'`.
- `Invoke-LinuxMutation.ps1 -Target A,B [-RestoreYaml] [-Reset] [-WhatIf]`: runs
  `scripts/Invoke-ScriptsMutation.ps1 -Headless -Offline -Target ... -Workers 4` in the kept Podman container
  `quietcli-mutation-dev`, from a Git snapshot of the working tree (uncommitted edits included). It copies
  `report.md` and `result.json` to `.claude_tmp/linux-mutation/<UTC stamp>/`. One run at a time; a run of nine
  modules can exceed its default deadline of 3 000 seconds (`-TimeoutSeconds`), so start it in the background. The table at the top of `report.md` gives the real
  per-module counts; its "## Survivors" list also includes declared equivalents.
- Batches 01 and 02 of the hosted run:
  `gh run download 50339902607 -R serard-lab/QuietCli.PoSh -n serard-lab-quietcli-script-mutation-f2b8314ae28c701211eb9c68fdfbf9a107edee8a-batch-0N-attempt1 -D .claude_tmp/pr7-mutation/batch-0N`

## The last Linux run timed out: it proves nothing

Started 2026-12-18 20:43 UTC in `quietcli-mutation-dev`, on
`EditorExtensions,ReleaseFlow,BinaryHeaders,Resources,RuntimeTargets,Sync-DocsCredits,GitHubActionReleases,Invoke-ContainerRuntimeDiagnosis,TestCaseScheduling`.
It ended after 3 634 seconds with state `Timeout`, 0 mutants judged and no report
(`.claude_tmp/linux-mutation/20261218-204356/result.json`). The helper's default deadline is 3 000 seconds, which
nine modules exceeded, `ReleaseFlow` alone holding 782 mutants. A timeout is not a result: none of these nine
modules is verified. Run them again in smaller groups or with a larger `-TimeoutSeconds` (for example
`-Target EditorExtensions,ReleaseFlow -TimeoutSeconds 6000`, then the seven modules of batch 06). No run is in
progress now.

## State per batch

"Windows-green" means the unit tests of the module pass on this Windows host. It does not prove zero survivors:
only a Linux mutation run does.

| Batch | Hosted survivors | State |
| --- | --- | --- |
| 03 | 109 | Done. Zero survivors in the local Linux container (1 223 of 1 223 mutants). |
| 04 | 222 | Done. Zero survivors in the local Linux container, all nine modules. |
| 05 | 226 | Seven modules at zero locally. `EditorExtensions` (253 of 257) and `ReleaseFlow` (781 of 782) were fixed afterwards and are not verified again: the run that checked them timed out. |
| 06 | 207 | Written, Windows-green, not verified on Linux: the run of seven of its modules timed out, and `Commit-Workspace` (127) was never run. |
| 07 | 181 | Written, Windows-green, not verified on Linux. |
| 08 | 119 | Written, Windows-green, not verified on Linux. |
| 09 | 427 | In progress, see below. |
| 10 | 245 | Not started. |
| 11 | 272 | Not started. |
| 12 | 397 | Not started. |
| 01, 02 | unknown | Reports not downloaded. |

Modules of each batch, with their hosted survivor count:

- 03: EnvFile 41, ModuleWorkstation 10, New-CorePerformanceReport 19, Remove-QuietTags 4, RunStatistics 6,
  Show-ColdStartReport 1, WorkspaceJson 28.
- 04: CiCompanionWorkers 9, DotNetReadiness 52, Fix-WindowsDefender 5, MutationCaches 11,
  Remove-QuietMergedOriginBranches 32, RunToolCache 32, SqliteDocumentation 37, WorkspaceLayout 20, WslConfiguration 24.
- 05: AgentInstructions 15, EditorExtensions 28, GitHubActionReferences 9, New-QuietCompanion 53, ReleaseFlow 63,
  ResourceDocumentation 15, RuntimeDiagnosis 23, Sync-Credits 2, WorkstationResources 18.
- 06: BinaryHeaders 6, Commit-Workspace 127, GitHubActionReleases 16, Invoke-ContainerRuntimeDiagnosis 10,
  Resources 8, RuntimeTargets 7, Sync-DocsCredits 13, TestCaseScheduling 20.
- 07: ContainerConfiguration 11, ContainerScriptsTests 27, GitHubActionUpdates 10, PerformanceStatistics 1,
  RunColdStart 7, ScriptAnalysis 23, ScriptMutationConfig 41, Sync-ScriptsReadme 41, Update-Packages 20.
- 08: ContainerInputs 19, GitHubCi 29, Probe-ContainerRuntime 6, RunEncoding 2, ScriptMutationReport 9,
  ScriptsImpact 36, Test-WorkspacePackage 18.
- 09: DotNetLocks 73, DotNetProvisioning 40, GitHubWorkflowMap 198, PullRequestCaches 2, ReleaseTags 51,
  RunFormat 13, ScriptsTestShards 40, Test-SdkReadiness 10.
- 10: CampaignReports 29, Gallery 56, Invoke-ColdStartGate 17, New-QuietPreviewTag 8, PowerShellReleases 57,
  PullRequestChecklist 40, RunLog 5, ScriptShouldProcess 30, Unblock-PowerShellHost 3.
- 11: Ci.Process 75, CiCompanions 61, Invoke-ScriptsMutation 13, MergedBranches 3, PerformanceWorkloads 6,
  PullRequestCi 22, RunProfileStore 6, ScriptsInventory 5, ScriptsTests 23, Update-GitHubActions 58.
- 12: CiImages 243, Measure-ColdStart 24, Merge-PullRequest 62, ModuleVersion 19, Podman 19, PullRequestUpdates 8,
  RunProfiler 10, Start-QuietWorkBranch 4, WorkBranch 8.

### Batch 09 in detail

| Module | State |
| --- | --- |
| PullRequestCaches | Tests added, 62 pass on Windows. |
| RunFormat | One inline equivalent, tests added, 65 pass. |
| Test-SdkReadiness | Tests added, 41 pass. |
| ScriptsTestShards | Module and tests edited, 110 pass. |
| DotNetProvisioning | Module and tests edited, 79 pass. |
| ReleaseTags | Module and tests edited, 124 pass. |
| DotNetLocks | **Module edited, new tests not written.** The 87 existing tests pass with the edited module. |
| GitHubWorkflowMap | Not started (198 survivors). Its Linux run needs `-RestoreYaml`. |

## Exact next step: the tests of `DotNetLocks`

`scripts/lib/DotNetLocks.psm1` was edited as follows, and each edit still needs the tests listed after it in
`test/scripts/unit/lib/DotNetLocks.Tests.ps1`. Run `.claude_tmp/Show-Survivors.ps1 -Module DotNetLocks -Width 250`
for the 73 hosted survivors; line numbers there are those of the file before the edit.

Edits made:

- Module-level `$script:LockJsonDepth=64`, used by the three `ConvertFrom-Json` and the six `ConvertTo-Json`.
- Module-level `$script:StrictUtf8=[Text.UTF8Encoding]::new($false,$true)` with one inline equivalent
  (`$false -> $true`), used by the registry body and the two file readers.
- New private `New-DotNetRegistryClient` (20 seconds, 8 MiB). `Send-DotNetRegistryRequest` uses it, with nested
  `try/finally` for the client, the request and the response.
- `Get-DotNetArchiveHash` holds its entry as a scalar, with one inline equivalent on the hash pattern.
- `[IO.File]::Copy($plan.Path,$backup)` without the overwrite flag.
- Inline equivalent on `$Matches.image -cne $image`.
- `$selected=$tfms.Count -eq 1 -and $tfms -ccontains $Framework`.

Tests to write:

- `Invoke-DotNetRegistryHttp`: forward each of the three official hosts (`auth.docker.io`, `registry-1.docker.io`,
  `hub.docker.com`), not only the second.
- `New-DotNetRegistryClient`, called through `& $script:locks {...}`: `Timeout` is exactly 20 seconds and
  `MaxResponseContentBufferSize` exactly 8388608. Dispose the client.
- `Send-DotNetRegistryRequest`, from `$responder.Received` (the head of each request, lines joined with LF):
  the exact `Accept` header; `Authorization: Bearer token` when a bearer is given and no `Authorization` line when
  none is; with two digest headers the first one is returned. For two headers, give the responder a
  `[hashtable]::new([StringComparer]::Ordinal)` holding `Docker-Content-Digest` and `docker-content-digest`, and
  expect the value of `@($headers.Keys)[0]`.
- `Resolve-DotNetBaseImage`, two more refusals: a digest and a body hash both in upper case; a body hash that
  differs from a valid digest by case only. Then the depth: an index of 64 nested containers resolves, one of 65
  is refused (this kills both mutants of `$script:LockJsonDepth`).
- `Read-DotNetLockJson`: a lock saved with a UTF-8 byte order mark is read, and its `Text` starts with `{`;
  a duplicate property of an object held in an array (`{"a":[{"b":1,"b":2}]}`) is refused.
- `Write-DotNetLockPlans`: a plan whose hash differs from the file's by case only is refused with
  `Source changed after planning:*`; in the existing race test, make the second mocked hash also "the same hash in
  lower case", and record the directory listing during the second `Get-FileHash` call to assert one
  `lock.json.writing-<32 hex>` and one `lock.json.bak-<32 hex>` exist at that moment.
- `Update-DotNetCiLock`:
  - in "writes the lock in UTF-8/LF...": add `-ErrorAction Stop`, assert the first byte is `0x7B` and
    `BackupPath` matches `\.bak-[0-9a-f]{32}\z`;
  - refusals: SDK metadata whose version differs from the pin by case only (`11.0.100-rc.1` and `11.0.100-RC.1`);
    `Platform='Debian'`; `Architecture='X64'`; a base-image digest in upper case; an archive URL in upper case;
  - an extra file of the same RID with another name (`dotnet-sdk-linux-x64.zip`) does not disturb the selection;
  - both locks already current except hashes in upper case (`SDK='11.0.100'`, `SDK_SHA512='A'*128`,
    `Runtime_SHA512='b'*128`, `SdkVersion='11.0.100'`, `SHA512='A'*128`): both plans report `Changed`.
- `Get-DotNetRuntimeFrameworkPlan`:
  - in the emulated-Linux test, a `-WorkspaceRoot` in upper case is refused as outside the checkout;
  - run "compares the checkout prefix without case on Windows" through
    `Invoke-QuietTestAsPlatform -Platform Windows` instead of skipping it off Windows;
  - a project saved with a byte order mark is planned and its `Text` starts with `<`;
  - `<TargetFramework>NET11.0</TargetFramework>` is not selected (it throws the "ambiguous" message);
  - a pin `11.0.0-RC.1` moved to `11.0.0-rc.1` with `-Preleases` reports `Changed`.
- `Update-DotNetRuntimeFrameworkVersion`: published metadata whose version differs by case only is refused.

Then `pwsh -NoProfile -File .claude_tmp/Test-Units.ps1 -Name DotNetLocks`.

## After `DotNetLocks`

1. `GitHubWorkflowMap` (198), then batches 10, 11, 12, then 01 and 02 once downloaded.
2. Linux verification, one run at a time: the nine modules of the timed-out run, then `Commit-Workspace`, then batch 07, batch
   08, and the batch 09 modules (`GitHubWorkflowMap` with `-RestoreYaml`). Fix any survivor and any refused
   declaration the reports show.
3. Before any commit: `pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1`, and the full script test suite
   (`pwsh -NoProfile -File scripts/Invoke-ScriptsTests.ps1 -Headless -Offline`). Neither has been run since these
   edits. Other test files load the modules that changed (callers of `Resources`, `GitHubCi`, `ScriptsImpact`,
   `ScriptsTestShards`, `RunFormat`, `ReleaseTags`).
4. Documentation moves with behaviour, none of it done yet:
   - `docs/scripts/lib/` pages of the changed modules, including the new private functions
     `Send-QuietCommitToPullRequest`, `Get-RunModuleFiles`, `Test-QuietContainerScriptsTestsStatusDue`,
     `Resolve-DevelopmentEditorWindowsCli`, `New-DotNetRegistryClient`;
   - `pwsh -NoProfile -File scripts/Sync-ScriptContracts.ps1 -Apply` (generated blocks, never hand-edited; the one
     of `docs/scripts/lib/WorkspaceJson.md` is stale);
   - inline `# PSMutant-Equivalent` declarations, `Use-QuietTestNonTerminatingError` and the responder's
     `-ContentLength` in `docs/scripts/Invoke-ScriptsMutation.md`, `test/scripts/README.md` and
     `.agents/script-tests.md` (read `.agents/agent-instructions.md` before editing `.agents/**`).
5. When a checkpoint is ready, ask the user before pushing. The hosted gate is the only proof that counts.
6. At the very end, remove the container `quietcli-mutation-dev` and the scratch files listed above.

## Side findings, reported and not changed

- A non-string `Tag` in the GitHub action catalog is accepted.
- The proposal loop of `Update-Packages` may not veto an element when the unchecked row comes first.
- In `Get-GitHubCiExecutionMatrix`, `HasFallback` is always true because Alpine ARM64 always falls back.
- The `PullRequestCaches` test "nested deeper than a listing" failed on the cache shape, not on the depth.
- `Get-DotNetRuntimeFrameworkPlan` compares the single target framework with `-ccontains` but then tests
  `$Framework -in $tfms` without case, so `NET11.0` is reported as ambiguous rather than skipped.
- In `DotNetProvisioning`, the temporary-name literals are declared equivalent; they could be killed instead by
  observing the directory during a mocked call, as planned above for `DotNetLocks`.

## Working tree

102 tracked files changed (about 3 600 insertions, 450 deletions), all under `scripts/lib/`, `test/scripts/` and
`docs/scripts/lib/WorkspaceJson.md`, plus `test/scripts/psmutant.config.json` and
`test/scripts/support/TestWorkspace.psm1`. Everything is this work's except the untracked `plans/`.
