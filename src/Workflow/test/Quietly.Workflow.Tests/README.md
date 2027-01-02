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
| a plan is refused before its first step without its authorization, its typed target, its scripts or supported arguments; a preview starts nothing; every value becomes a literal, and the command parses as one call without any expansion | tables, with a counting double in place of `quiet` |
| steps run in order, stop at the first failure, and report outcome, bounded tail, log and events | table of outcome sequences, with a double |
| a `Run` step in a real process: quotes, dashes, `$`, non-ASCII text and lists arrive intact; exit code, error stop, a surviving inner failure, the script's own `-WhatIf` | examples through the session's `quiet` |
| runtime object, refusals, the native call and its verdict | examples with a double in place of `quiet`, then one real call |
| an answer is judged by the engine whatever the console: default, choice, confirmation, retries, refusals; a console that cannot ask; what is not a console | tables, with the `Scripted` console |
| the `Host` console: a choice by number or name, several choices, an empty line, an ended stream, what each request shows | typed lines and shown lines injected in place of the host |
| a task asks what it declares, in order, with defaults, choices, files and variants; what the caller gave is not asked | one description, answers from a list |
| a missing authorization is asked once the plan is checked; only yes or the typed target runs it; a refusal, a preview and a broken plan start nothing | tables, with a counting double in place of `quiet` |
| a console with a `Watch` block surrounds the run once and hears every step and line; a block that skips or repeats the steps is refused | a recording console of the test's own |
| the `Spectre` console answers each kind of request from pressed keys, shows text and never markup, and redraws its panel while lines arrive | the assembly that Core ships, on a console written to a buffer whose keys come from a queue |
| a flow renders as a document: the exact lines of its tasks, lines and routes; title and introduction; a pipe, a line break and a backquote in a cell; an empty route value | two descriptions, compared line by line |

The cases write their descriptions under the run directory. No mutation campaign covers this module yet.
