# DevWorkflow tests

Run the suite from the Quietly checkout with `./scripts/Invoke-WorkspaceCi.ps1 -Suite DevWorkflow`. It requires the local Core build.

| Cases | Technique |
| --- | --- |
| module loading from the selected checkout | example |
| the description is valid against the real `scripts/`: every `Run` target and parameter exists | example |
| tasks, lines and authorizations; nothing listed under "Ask first" runs unauthorized; the delivery and observe lines hold no editing task | examples and invariants |
| each kind of `Get-QuietWorkBranchKinds` reaches one line and one workspace; at most one route claims any situation | examples, then a property over 200 generated situations, fixed seed |
| every task resolves into the expected script and `git` calls for a sample branch; missing input is reported, not guessed | table of 17 resolutions |
| a well-formed `Ref` becomes one route, a malformed one is refused with `DevWorkflowRefInvalid` | table, then a fuzz of 150 word sequences, fixed seed |

The cases write their descriptions under the run directory and change nothing in the repository. No mutation campaign covers this module yet.
