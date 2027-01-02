# Workflow tests

Run the suite from the Quietly checkout with `./scripts/Invoke-WorkspaceCi.ps1 -Suite Workflow`. It requires the local Core build.

| Cases | Technique |
| --- | --- |
| module loading from the selected checkout | example |
| a valid description loads into its model; an invalid one is refused before evaluation; a load leaves no keyword in the session | examples |
| every violation code, with its line, and the matching `WorkflowInvalid` refusal | table of 71 faulty descriptions over the 28 codes |
| generated valid descriptions load exactly what they declare | property, 60 descriptions, fixed seed |
| damaged descriptions yield coded violations or a coded refusal only | fuzz, 300 descriptions, fixed seed |
| route, task states and next task; unobserved facts give `Unknown` tasks and refuse a route that reads one; a task resolved into its steps, with defaults, variants and dropped values | examples |
| a resolved `Run` step holds exactly the given parameters, in order | property, 200 parameter sets, fixed seed |
| runtime object, refusals, the native call and its verdict | examples with a double in place of `quiet`, then one real call |

The cases write their descriptions under the run directory. No mutation campaign covers this module yet.
