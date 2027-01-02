# Workflow module

`Quietly.Workflow` is a workflow-as-code engine in pure PowerShell. A flow is written once, in a description file, and loaded into a model of tasks, lines and routes. The module knows nothing of Git, GitHub or this repository: [`Quietly.DevWorkflow`](../../../DevWorkflow/src/Quietly.DevWorkflow/README.md) is its first consumer.

It teaches Core no native tool and registers no handler.

## Status

| Part | State |
| --- | --- |
| description keywords, model, `Import-QuietWorkflow` | available |
| static validation, `Test-QuietWorkflow` | available |
| runtime object, `New-QuietWorkflowRuntime`, and the single native call, `Invoke-QuietWorkflowNative` | available |
| route, task states and next task, `Get-QuietWorkflowState` | available |
| a task resolved into its steps without running them, `Resolve-QuietWorkflowTask` | available |
| the steps of a resolved task run one process each, `Invoke-QuietWorkflowPlan` | available |
| the console port, its `Plain`, `Scripted` and `Host` adapters, `Ask` and the authorization asked on it | available |
| the `Spectre` adapter and its live panel of the running steps | available; proven on a captured console, not yet looked at in a terminal |
| a loaded flow rendered as Markdown, `ConvertTo-QuietWorkflowDocument` | available |

## A description

```powershell
#requires -Version 7.7
Set-StrictMode -Version Latest

Flow Demo -Remote origin {
    Task build -When { $Fact.Dirty } -Authorize Push -Help 'Build it.' {
        param([Parameter(Mandatory)][string]$Name)
        Ask Name -Text 'Name'
        Show Pending
        In fast { Run Build-Thing.ps1 -Name $Name }
        Exec tool --flag $Name
    }
    Line main build
    Route -When { $Fact.Kind -ceq 'fix' } -Line main
}
```

| Keyword | Where | Meaning |
| --- | --- | --- |
| `Flow <name> [-<Setting> <value>]... { }` | file | the one flow of the file, and its settings |
| `Task <name> [-When { }] [-Authorize <action>] [-Typed { }] [-From <place>] [-Help <text>] { }` | flow | a named action; the block is kept, never run by the load |
| `Line <name> <task>[, <task>]...` | flow | tasks in order |
| `Route -When { } (-Line <line> \| -OwnedBy <owner>) [-Name <label>] [-Set @{ }]` | flow | the line for a situation; the first route whose condition holds is taken |
| `Run <script.ps1> ...` | task | one script of the flow's script directory |
| `Exec <tool> ...` | task | one native command |
| `Ask <parameter> -Choose { } \| -ChooseMany { } \| -Text <prompt> \| -File <pattern>` | task | how to obtain a parameter; `-Title`, `-Default { }`, `-Example`, `-Optional` |
| `Show <view>` | task | a view that the consumer shows before the task asks |
| `In <variant> { }` | task | steps of one variant |

A block reads `$Fact`, `$Flow`, `$Route` and the parameters of its task, nothing else.

The keywords exist only while a description is evaluated. Importing the module adds no `Task`, `Run` or `Exec` to the session.

## The consumer's part

A consumer passes what its flow may use. Each list is checked only when it is given.

```powershell
$definition = @{
    Path = './My.workflow.ps1'
    Fact = 'Dirty', 'Kind'                 # $Fact.<Name>
    View = 'Pending'                       # Show <view>
    Authorization = 'Push'                 # -Authorize <action>
    ScriptRoot = './scripts'               # Run <script.ps1>, and the parameters passed to it
    VariantName = 'Mode'                   # Ask Mode ...
    Variant = 'fast', 'slow'               # In <variant> { }
    Dialect = @{
        Sh = @{ Level = 'Task'; Expand = { param($arguments) @{ Keyword = 'Exec'; Arguments = @('sh') + @($arguments) } } }
    }
}
$check = Test-QuietWorkflow @definition     # Valid, Violations
$flow = Import-QuietWorkflow @definition    # Name, Settings, Tasks, Lines, Routes
```

A dialect keyword expands into an engine keyword. At `Level='Flow'` its `Expand` block returns `@{Keyword='Route'; Parameters=@{...}}`; at `Level='Task'`, `@{Keyword='Exec'; Arguments=@(...)}`.

## Static validation

`Test-QuietWorkflow` reads the syntax tree and executes nothing. `Import-QuietWorkflow` runs it first and refuses with `WorkflowInvalid: <code> at line <n>, column <n>: ...` before any part of the description is evaluated.

| Code | Refuses |
| --- | --- |
| `WorkflowParseError` | a file that does not parse |
| `WorkflowFlowCount`, `WorkflowFlowInvalid` | no `Flow`, several, or a malformed one |
| `WorkflowStatementNotAllowed`, `WorkflowCommandNotAllowed`, `WorkflowKeywordUnknown` | anything that is not a keyword in its place |
| `WorkflowFunctionNotAllowed`, `WorkflowAssignmentNotAllowed`, `WorkflowExpressionNotAllowed` | a function, an assignment, a method call, a type, a redirection |
| `WorkflowArgumentNotLiteral` | a declaration argument that is not a literal word, list, block or table |
| `WorkflowTaskInvalid`, `WorkflowTaskDuplicate`, `WorkflowAuthorizationUnknown` | a malformed or repeated task, an undeclared authorization |
| `WorkflowStepInvalid`, `WorkflowVariantUnknown`, `WorkflowVariantNested` | a malformed step, an undeclared or nested variant |
| `WorkflowScriptUnknown`, `WorkflowScriptParameterUnknown` | a `Run` target that is not a script of the flow, or a parameter it does not declare |
| `WorkflowAskInvalid`, `WorkflowAskParameterUnknown`, `WorkflowViewUnknown` | a malformed `Ask`, an undeclared parameter or view |
| `WorkflowVariableUnknown`, `WorkflowFactUnknown` | a variable or a fact that the block may not read |
| `WorkflowLineInvalid`, `WorkflowLineDuplicate`, `WorkflowLineTaskUnknown` | a malformed or repeated line, an undeclared task |
| `WorkflowRouteInvalid`, `WorkflowRouteLineUnknown` | a malformed route, an undeclared line |

The parameters of a script that declares `dynamicparam` cannot be judged statically and are accepted.

A fault that only evaluation can see keeps its own code (`WorkflowFlowInvalid`, a dialect's code) or is reported as `WorkflowEvaluationFailed`.

## States and resolved steps

Nothing here starts a process. The facts are an object that the consumer observes and passes in.

```powershell
$state = Get-QuietWorkflowState -Flow $flow -Fact $fact -Place main
$state.Route; $state.Line; $state.Next            # the route taken, its line, the first Ready task
$state.Tasks                                      # Name, State, Reason, Authorize, Help

$route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact
$plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter @{ Name = 'n1' } -Variant fast
$plan.Steps                                       # Keyword (Run or Exec), Target, Arguments, Parameters (Name, HasValue, Value)
```

| State | Meaning |
| --- | --- |
| `NotApplicable` | the `-When` condition does not hold |
| `Blocked` | the task runs `-From` another place than `-Place` |
| `NeedsAuthorization` | ready, but a person authorizes it first; never the next task |
| `Ready` | can run |
| `Unknown` | the `-When` condition reads a fact named in `-UnobservedFact`; never the next task |

The first route whose condition holds is taken. Without one, the state has no route, no task and no next task. A route with `-OwnedBy` has no task either, and names the owner.

`-UnobservedFact <name>[, <name>]...` names the facts that the consumer could not observe. Their value is not read: a task whose condition reads one is `Unknown`, with the reason `not observed: <names>`, whatever the condition would have given. A route is never chosen on one: reaching a route whose condition reads an unobserved fact stops with `WorkflowFactNotObserved: route <name> reads <names>`. Names compare case-sensitively.

`Resolve-QuietWorkflowTask` evaluates the task body with recording keywords:

- A parameter is what is given, else the `-Default { }` of its `Ask`. A default that reads a parameter still missing waits for it.
- A mandatory parameter, or the variant of a task that has `In` blocks, that is neither given nor defaulted stops with `WorkflowParameterMissing` before the body is evaluated. `Get-QuietWorkflowTaskInput` returns the same as data: `Values`, `Variant`, `Asks`, `Missing`.
- `Run`: a parameter whose value is not given is dropped with its name, so an optional parameter needs no condition. Text that starts with a dash stays a value.
- `Exec`: an argument that is not given is dropped. Not given means `$null`, empty text or an empty list.
- `-Typed { }` is evaluated into the text to type; an empty one stops with `WorkflowTypedTargetMissing`.
- `-FlowData` adds values to `$Flow`, beside the settings of the description.

- `-UnobservedFact`: no step is built on a fact that was not observed. A task whose body, in any variant, or whose typed target reads one stops with `WorkflowFactNotObserved: task <name> reads <names>`. What an `Ask` reads is only offered to the person: an unobserved default gives nothing.

A block that fails stops with `WorkflowBlockFailed: <what>: <message>`. Other refusals: `WorkflowTaskUnknown`, `WorkflowParameterUnknown`, `WorkflowVariantUnknown`.

## Running a plan

```powershell
$run = Invoke-QuietWorkflowPlan -Runtime $runtime -Plan $plan -WorkingDirectory $root -ScriptRoot "$root/scripts" `
    -LogDirectory "$root/.tmp/run" -Authorize Push -Typed 42
$run.State                                        # Succeeded, Failed, Planned (-WhatIf) or Declined (-Confirm)
$run.Steps                                        # Index, Keyword, Target, State, Outcome, ErrorCodes, LogFile, TotalLines, Tail
```

Everything is checked before the first step starts: the authorization, the typed target, every script and every argument. The steps then run in order, each in a process of its own started through the `quiet` of the runtime object, in `-WorkingDirectory`. The first step that fails stops the plan: the steps after it are `NotRun`. A failed step does not throw: read `State`, which is `Succeeded` only when every step succeeded by quiet's verdict.

- **Authorization.** A plan with `Authorize` runs only when `-Authorize` lists that action, by its exact name. A plan with `Typed` runs only when `-Typed` is that text in full, case included. Without a console the engine asks nobody: the caller obtains both from a person. With an interactive `-Console`, what is missing is asked there: see [The console](#the-console).
- **Preview.** With `-WhatIf` nothing starts, nothing is written and no authorization is needed. Every step is `Planned` and carries the `FilePath` and `ArgumentList` it would start.
- **`Run`.** A fresh `pwsh -NoProfile -Command` that sets its output to UTF-8, calls the script, and exits as `pwsh -File` would: with the exit code of the script, with 1 when it stops on an error, with 0 otherwise. The encoding is set because quiet decodes strictly and a process started without a window otherwise writes in the code page of the machine. Each value is written as a literal that nothing expands: text single-quoted, `$true`, `$false`, numbers, and lists of them. When the plan has `Authorize` or `Typed`, the command also sets `ConfirmPreference` to `None`: the person already answered, and a script with a high confirm impact could not ask in a process without a console.
- **`Exec`.** The native command with its arguments, as they are.
- **Logs.** With `-LogDirectory`, each step writes everything to `<nn>-<target>.log`; the directory is created when the first step runs. `Tail` keeps the last `-TailLines` lines (20).
- **Progress.** `-OnStep { param($step) }` is called when a step starts and when it ends; `-OnLine { param($stream, $text) }` for each line.

| Refusal | When |
| --- | --- |
| `WorkflowAuthorizationRequired` | the plan needs an action that `-Authorize` does not list, and no console can ask |
| `WorkflowTypedMismatch` | `-Typed` is not the typed target in full, and no console can ask |
| `WorkflowScriptRootMissing`, `WorkflowScriptMissing` | a `Run` step without a script directory, or naming a file that is not a script of it |
| `WorkflowStepArgumentUnsupported` | a value that is not text, a boolean, a number or a flat list of them; a malformed parameter name |
| `WorkflowPlanEmpty`, `WorkflowStepInvalid`, `WorkflowWorkingDirectoryMissing` | a plan without a step, an unknown step keyword, an absent working directory |

## The console

The engine asks a person through a port, never through the host directly. A console is a name, four asking blocks, one showing block and an optional watching block; which one is used is the caller's choice.

```powershell
$console = New-QuietWorkflowHostConsole                       # any PowerShell host: numbered choices, typed lines
$console = New-QuietWorkflowSpectreConsole -Runtime $runtime  # arrow-key menus, a live panel of the running steps
$console = New-QuietWorkflowPlainConsole                      # never asks: a script, an agent, a redirected stream
$console = New-QuietWorkflowScriptedConsole -Answer 'fix', $null, 'dotenv', $true    # answers from a list, for tests
$console = New-QuietWorkflowConsole -Name Mine -Interactive `
    -Select { param($request, $console) ... } -SelectMany { ... } -Text { ... } -Confirm { ... } -Note { param($line, $console) ... } -Watch { param($run, $console, $steps) ... }

$asked = Request-QuietWorkflowTaskInput -Console $console -Flow $flow -Task build -Fact $fact -Route $route -WorkingDirectory $root
$plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter $asked.Values -Variant $asked.Variant
$run = Invoke-QuietWorkflowPlan -Runtime $runtime -Plan $plan -WorkingDirectory $root -ScriptRoot "$root/scripts" -Console $console
```

| Adapter | Asks | Shows |
| --- | --- | --- |
| `Plain` | never: a request is refused with `WorkflowConsoleNotInteractive` | through its `-Note` block, when one is given |
| `Host` | a choice by its number or its name; several, separated by spaces or commas; an empty line takes the default | each line on the host |
| `Spectre` | menus moved with the arrow keys, with a search above eight choices; several choices ticked with the space bar; typed text; `y` or `n` | each line, as text: brackets are never read as markup |
| `Scripted` | the next answer of its list; `WorkflowConsoleAnswerMissing` when the list is empty | `State.Notes`; every request is kept in `State.Requests` |
| your own | your four blocks, which return the answer as the person gave it | your `-Note` block |

### The Spectre console

`Quietly.Workflow` ships no copy of Spectre.Console and compiles nothing. `New-QuietWorkflowSpectreConsole` loads, once per session, the assembly that the Core of the runtime object ships (`Bootstrap.ConsoleAssembly`), so the console comes from the same build as `quiet`.

| Refusal | When |
| --- | --- |
| `WorkflowConsoleUnavailable: the runtime names no Spectre.Console assembly.` | the runtime has no `ConsoleAssembly`, and none is loaded |
| `WorkflowConsoleUnavailable: <path> does not exist.`, `... could not be loaded: ...` | the assembly is absent or unusable |
| `WorkflowConsoleUnavailable: this terminal takes no keys; ...` | a redirected stream: take `Host`, which reads lines, or `Plain` |

Nothing falls back by itself: the caller that asked for Spectre is told, and chooses.

### Watching a run

A console may have a sixth block, `Watch`. `Invoke-QuietWorkflowPlan` then runs its steps inside it:

```powershell
-Watch {
    param($run, $console, $steps)      # $run: Task, Steps (the live step reports), LogDirectory
    & $steps { param($step) <a step changed state> } { param($stream, $text) <a line arrived> }
}
```

- The block calls `$steps` exactly once. Not calling it, or calling it twice, stops with `WorkflowConsoleInvalid`.
- The result of the plan is the plan's own: what `Watch` returns is ignored, and a failed step fails the same way.
- `-OnStep` and `-OnLine` of the caller still hear everything.
- A preview and a declined plan are not watched.

The `Spectre` console draws a table of the steps with their state and their time, and under it the last lines (12, `-TailLines`) with the log directory. It redraws on each change of step, and at most twenty times a second while lines arrive. Colour sequences and control characters written by a step are removed from the lines shown; the logs keep them.

### Requests and answers

A request holds `Kind` (`Select`, `SelectMany`, `Text`, `Confirm`), `Name`, `Title`, `Choices`, `Labels`, `Default`, `Example` and `Optional`. The engine judges the answer, whatever the console:

- No answer takes the default. Without a default it is "not given" when the request is optional, and refused otherwise.
- A choice is matched without case and returned as the request spells it. Anything else is refused.
- A confirmation is `$true`, `$false`, `y`, `yes`, `n` or `no`.
- An answer that is not accepted is explained on the console and asked again, three times in all; then `WorkflowAnswerInvalid: <name>: <why>`.

`Request-QuietWorkflowTaskInput` asks what the `Ask` declarations of a task ask:

- Each declaration is asked once, in the order declared, unless the caller gave its parameter. The declarations of a variant are asked once the variant is known.
- `-Default { }` is offered as the answer that an empty reply takes. A default that reads an earlier answer is worked out after it.
- `-Choose { }` and `-ChooseMany { }` offer what their block returns. When it returns nothing, the value is typed; several values typed for `-ChooseMany` are split on spaces and commas.
- `-File <pattern>` offers the files of `-WorkingDirectory` that match, at most 50, in ordinal order. When none does, the path is typed.
- `-Optional` accepts no answer: the parameter stays absent.

`Invoke-QuietWorkflowPlan -Console` asks for the authorization that the caller did not give, once every step is checked, so nobody is asked to authorize a plan that cannot run:

- The steps are shown first.
- An action is a yes or no question, and no answer is no.
- A typed target is authorized only by typing it in full, case included. It is asked once: any other text declines.
- A refusal reports every step `Declined`, starts nothing and writes no log.
- A preview (`-WhatIf`) asks nothing.

The answer is the authorization: it is given by the person at the console, for that plan, once.

## A flow as a document

`ConvertTo-QuietWorkflowDocument -Flow $flow [-Title <text>] [-Introduction <lines>]` returns the Markdown lines of a loaded flow:

- a table of the tasks: help, condition, what a person must grant or type, parameters, and the steps without `Ask` and `Show`;
- one `mermaid` flowchart per line, where a task that needs an authorization is a rounded box that names the action;
- a table of the routes in the order they are tried, with the values each one sets; an empty value is left out.

The text depends on the flow alone: no date, no path, no machine. A document written from it is therefore current exactly when it equals a fresh rendering. That is how Quietly keeps [its own flow document](../../../../docs/README-dev-workflow.md) in step with its description, through [Sync-DevWorkflowDocs.ps1](../../../../docs/scripts/Sync-DevWorkflowDocs.md). The function reads the model only: it needs no runtime object and starts nothing.

## The build in use

The engine never writes `quiet ...`. It calls the command that the runtime object carries, so whoever bootstraps decides which build runs, and a test injects a double in the same place.

```powershell
# The modules and the quiet of this checkout's build
./scripts/Invoke-Quiet.ps1 -Companion Workflow -Code {
    param($runtime)
    $result = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath git -ArgumentList 'status', '--short'
    if (!$result.Succeeded) { throw 'GitStatusIncomplete' }
    $result.Lines
}

# Whatever Quietly the session has loaded
$runtime = New-QuietWorkflowRuntime
```

`Invoke-QuietWorkflowNative` returns `Succeeded`, `Outcome`, `Complete`, `ErrorCodes`, the last `MaxLines` lines, `TotalLines`, `DroppedLines` and quiet's own `Result`. `Succeeded` needs `Outcome` `Success`, a complete source and analysis, and no error. A runtime without `Bootstrap.Quiet` fails with `WorkflowRuntimeInvalid` before anything runs.

## Tests

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Workflow
```

See the [test companion](../../test/Quietly.Workflow.Tests/README.md).
