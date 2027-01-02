# DevWorkflow.psm1

<!-- script-source:begin -->
Source file: [`lib/DevWorkflow.psm1`](../../../scripts/lib/DevWorkflow.psm1)
<!-- script-source:end -->

Implements the three pieces of [Invoke-DevWorkflow.ps1](../Invoke-DevWorkflow.md) that are not the flow itself: reading the words of its command line, turning the result of a task into a verdict, and choosing its console. Importing it defines the commands without running anything. The flow, its facts and its runner belong to the [DevWorkflow module](../../../src/DevWorkflow/src/Quietly.DevWorkflow/README.md).

## Purpose and usage

| Export | Behavior |
| --- | --- |
| `ConvertTo-QuietDevWorkflowArgument -Argument <words>` | Returns an ordered table of the `Name=Value` words. Throws `DevWorkflowArgumentInvalid: <word> is not Name=Value.` for anything else. |
| `Assert-QuietDevWorkflowRun -Result <result>` | Returns nothing when the result has no run, or a run whose state is `Succeeded` or `Planned`. Throws `DevWorkflowTaskDeclined: <task>` for a declined run, and `DevWorkflowTaskFailed: <task>: ...` for any other state. |
| `Resolve-QuietDevWorkflowConsole [-Console Auto\|Host\|Spectre\|Plain] [-Interactive <bool>] [-TaskGiven <bool>]` | Returns `Name` (`Host`, `Spectre` or `Plain`) and `Board`. `Auto` is `Host` only when `-Interactive` is true, and never `Spectre`. `Board` is true only on a console that asks, when no task was named. |

A word:

- A name is a letter followed by letters and digits. The value is everything after the first `=`, kept as it is: spaces, further `=`, quotes, a leading dash and line feeds included. `Name=` gives empty text.
- A name given several times becomes a list, in the order given. Names compare without case and keep their first spelling.
- No words, or `$null`, give an empty table.
- A refusal shows at most 60 characters of the word.

A verdict:

- The state is compared with its exact case. An absent or empty state is a failure.
- `DevWorkflowTaskFailed` names the first step whose state is not `Succeeded`: `step 2, Initialize-TestTools.ps1, is Failed.` Without such a step it gives the state of the run.

## Dependencies and side effects

Uses nothing but the language: no other library, file, process or network. It reads its arguments and writes nothing.

## Critical review and verdict

- **The value is not unquoted.** `Message='x'` typed in a shell arrives without its quotes because the shell removed them; the function itself removes nothing.
- **A list needs two words.** `Module=a,b` is the single text `a,b`, since a comma is a legal character of a value.
- **The verdict trusts the shape of the result.** It reads `Task`, `Run.State` and `Run.Steps` and treats what is absent as a failure, never as a success.

Tests: `test/scripts/unit/lib/DevWorkflow.Tests.ps1`: tables of words and refusals, a seeded property that gives back every generated value, a fuzz that accepts or refuses under the code, a table of verdicts, a seeded property over states, and every combination of console, keyboard and named task. Mutation target `DevWorkflow` (`Break = 100`, judged by the hosted run only), coverage target `lib/DevWorkflow.psm1`.

Verdict: fit for purpose.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the Name=Value words of the development flow entry point into the parameters of a task.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
