---
kind: scope
scopes: scripts/RunProfiles/**, scripts/Invoke-RunProfile.ps1, scripts/New-RunProfile.ps1
facets: performance, testing, security, compatibility
---
# Run profiles

A run profile binds one measurement script to named default arguments. Guide: [run profiles](../docs/README-run-profiles.md). Claims drawn from a run: [performance](performance.md).

```powershell
pwsh -File scripts/Invoke-RunProfile.ps1 -List
pwsh -File scripts/Invoke-RunProfile.ps1 coldstart-100 -WhatIf -Arguments @{ CandidateModule = '<candidate.psd1>' }
pwsh -File scripts/New-RunProfile.ps1 -Name coldstart-500 -Script Measure-ColdStart.ps1 -Parameters @{ Runs = 500; Warmup = 5 }
```

## File format

`scripts/RunProfiles/<name>.profile.psd1` holds exactly one hashtable literal:

```powershell
@{
    SchemaVersion = 1
    Name          = 'coldstart-100'
    Description   = 'Cold start A/B: 100 interleaved pairs, 95% bootstrap interval'
    Script        = 'Measure-ColdStart.ps1'
    Parameters    = @{ Runs = 100; Seed = 20261107; Warmup = 5 }
}
```

| Rule | Detail |
| --- | --- |
| data only | parsed in restricted language with no allowed command: a command, a variable or a subexpression is rejected before anything runs |
| value types | strings, integers, longs, doubles, booleans and flat arrays of them; no `NaN`, infinity or nested array |
| name | lower-case letters, digits and hyphens, 64 characters at most; the file name equals `Name` |
| target script | a bare `.ps1` file name, resolved inside the script directory only |
| rendering | sorted parameters, UTF-8 without BOM, LF: the same profile always gives the same bytes |
| unknown key | a coded error, at every level |

## Rules

- Create a profile with `New-RunProfile.ps1`. Do not hand-write one: the generator guarantees the deterministic rendering.
- A profile never executes code and never names a path outside the script directory: see [security](security.md).
- A profile file has its doc under `docs/scripts/RunProfiles/`: see [script-docs](script-docs.md).
- A changed default (runs, seed, confidence) changes what earlier results can be compared with. Say so in the change.
- A changed file shape is a new `SchemaVersion`: see [compatibility](compatibility.md).

## Tests

```powershell
pwsh -Command "& ./scripts/Invoke-ScriptsTests.ps1 -Kind All -Path 'unit/lib/RunProfileStore.Tests.ps1','integration/entrypoints/RunProfileEntryPoints.Tests.ps1'"
```

- The run-profile tooling is tested like every other script: see [script-tests](script-tests.md).
- CI mutates the `RunProfileStore`, `RunProfiler` and `RunToolCache` targets; no mutation runs on the workstation: see [testing](testing.md).
- A `-Path` filter gives partial evidence: see [qualification](qualification.md).
