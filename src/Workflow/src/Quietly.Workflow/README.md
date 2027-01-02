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
| step runner, console board | not yet |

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
| `Show <view>` | task | a view to draw before confirming |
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
$plan.Steps                                       # Keyword (Run or Exec), Target, Arguments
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

A block that fails stops with `WorkflowBlockFailed: <what>: <message>`. Other refusals: `WorkflowTaskUnknown`, `WorkflowParameterUnknown`, `WorkflowVariantUnknown`.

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
