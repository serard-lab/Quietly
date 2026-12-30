---
kind: scope
scopes: .github/actions/**
facets: ci, security, dependencies
---
# Composite GitHub actions

Shared steps of the workflows. Workflow rules: [workflows](workflows.md).

## Actions

| Action | Does | Never |
| --- | --- | --- |
| `bootstrap` | runs `setup-powershell`, then selects the GitHub container runtime and runs `cache-resources` | takes an input: a job that prepares its own host channel spells its steps out |
| `setup-powershell` | restores the stable host archive on every OS, prepares the exact native host, then on Windows allows symbolic links with `Enable-WindowsSymbolicLinks.ps1` | changes a profile or the installed PowerShell |
| `cache-resources` | reuses downloaded archives; the host archive only for a job that passes `host-channel` | replaces the hash check of each consumer |
| `cache-test-tools` | reuses the pinned Pester, PSScriptAnalyzer and PSMutant archives | skips the SHA-256 check before extraction |
| `cache-nuget` | reuses the NuGet packages folder per runner OS and architecture | replaces a restore; `setup-dotnet` never caches |
| `cache-ci-layers` | restores or saves BuildKit caches | depends on product test success |
| `load-ci-build` | downloads the exact build artifact of the producer | accepts an empty ID, or a build that differs from the checkout revision |
| `load-ci-image-bundle` | resolves the producer handoff and loads the verified image | loads an unverified image |
| `result-cache-use` | restores the result cache of a job context, reuses what no change reaches, uploads the reuse receipt and evidence | runs after `cache-nuget` in the same job |
| `result-cache-save` | records the results that ran green, with those reused, under a key of this run attempt | saves a run that reused everything |

## Rules

- A change to an action qualifies what the workflows that use it run in a pull request: see the local actions of [CiImpact](../docs/scripts/lib/CiImpact.md). `cache-ci-layers` prepares the Linux images and runs the script tests; an action that a product, build or tooling job uses qualifies everything.

- A runner job prepares the pinned host before its first repository PowerShell: `setup-powershell` or `bootstrap` after checkout, or its own `Initialize-PowerShellHost.ps1` step. `WorkflowHygiene.Tests.ps1` checks it.
- Every Windows job runs `Enable-WindowsSymbolicLinks.ps1` right after the pinned host, through `setup-powershell` or its own step. `WorkflowHygiene.Tests.ps1` checks it.
- GitHub execution jobs initialize their Docker preset after checkout: see [environment](environment.md). A job that also needs the resource archives and the stable host uses `./.github/actions/bootstrap` instead of the three steps.
- A cache is an accelerator, never a trust boundary. The consumer verifies the payload again after a restore.
- Every cache key and artifact name starts with `serard-lab-quietly-`: see [caches](caches.md).
- Pin every remote action by commit SHA, with the release in a trailing comment: see [security](security.md).

```yaml
- uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
```

- Declare every input explicitly. A composite action cannot read the `secrets` context: the caller passes what the action needs.
- Keep logic out of YAML: a step calls a script under `scripts/`, which has its doc and its tests.
- An action never commits, pushes, tags or publishes.

## Updating pins

```powershell
pwsh -NoProfile -File scripts/Update-GitHubActions.ps1 # report the latest release of each action
pwsh -NoProfile -File scripts/Update-GitHubActions.ps1 -Apply # write the reviewed pins
```

It reads the workflows and `.github/actions/**/action.yml`. Review each release before applying: see [dependencies](dependencies.md).

Dependabot (`.github/dependabot.yml`) proposes the same pins every week, in one grouped pull request against `develop`: the commit SHA and its `# vX.Y.Z` comment. Nothing else is in its scope. A proposal is not a review:

- read the release notes of each bumped action;
- a bumped workflow changes its source: review its contract document and restamp its receipt, see [workflows](workflows.md);
- regenerate the workflow map, then push those commits to the Dependabot branch or apply the reviewed pins on a work branch with the script above.

## Documentation and tests

- A composite action has no `docs/ci/github/` contract of its own. It appears in the generated workflow map: regenerate it after any change, with the `Export-GitHubWorkflowMap.ps1` command of [workflows](workflows.md).
- A workflow that starts using an action changes that workflow: RAC-WF-001 applies to it.
- The workflow tests under `test/scripts/integration/workflows/` assert the structure. Add an assertion for a new input or a new verification step.
- Hosted results are the only evidence that an action works on a runner: see [ci](ci.md).
