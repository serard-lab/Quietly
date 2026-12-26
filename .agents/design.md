---
kind: facet
scopes: **
facets: design
---
# Design: SOLID, DRY and modular

Classes and modules follow SOLID, DRY and modular design in every implementation language. Apply the principles when you create, change or review code. Larger structures: [architecture](architecture.md).

## SOLID, by example

| Principle | Here it means | Example |
| --- | --- | --- |
| Single responsibility | one cohesive responsibility, and a name that states it | `ScriptLayout.psm1` checks layout; `ScriptShouldProcess.psm1` checks previews |
| Open/closed | extend through a declaration or a registration | a new check is one registry entry; a new tool is one handler |
| Liskov substitution | every implementation honours the whole contract | `PipeChannel` and `ConPtyChannel` are interchangeable behind `IProcessChannel` |
| Interface segregation | small, focused interfaces | `IProcessChannel` and `ITerminalChannel` are separate |
| Dependency inversion | depend on a stable contract, pass dependencies explicitly | a library takes `-WorkspaceRoot`; it never reads the caller's variables |

```powershell
# single responsibility and explicit dependencies
function Get-QuietReportPath { param([Parameter(Mandatory)][string]$WorkspaceRoot) [IO.Path]::Combine($WorkspaceRoot,'report.json') }

# not: reads a global, formats and writes in the same function
function Do-Report { $text = Format-Everything $global:root; Set-Content report.json $text }
```

## DRY

- One business rule, one validation and one protocol rule have one definition.
- Reuse shared behaviour through small composable components.
- Keep genuinely different semantics separate. Two pieces of code that look alike but change for different reasons are not duplication.
- Limits, error codes and schemas shared by PowerShell and C# have one definition and thin wrappers.

```powershell
# one source for a limit, used by the check and by the report
$limits = Get-QuietAgentInstructionLimits
```

## Modular

- A module has explicit exports, explicit dependencies and no effect at import.
- Separate parsing, business policy, orchestration and infrastructure into different functions or types.
- A function either computes or performs an effect. Keep effects at the edge, behind `ShouldProcess`.
- Data that only describes (manifests, profiles, policies) stays inert: `.psd1`, `.json`, never executed.

## Naming

- A name describes the responsibility: `Test-` returns a verdict, `Get-` reads, `Sync-` checks or regenerates, `Invoke-` runs, `Assert-` fails when a condition is false.
- Typed error codes are stable identifiers: `ScriptLayoutInvalid: <detail>`. Tests assert the code, never a localized message.

## Tests follow the design

- Test observable contracts and invariants, independently of implementation details.
- A unit that needs many doubles has too many responsibilities: split it.
- A mutant that no test can kill often marks dead or duplicated code: remove it before declaring it equivalent.

## Do not

- Add an interface, a base class or a parameter for a need that does not exist yet.
- Create a catch-all utility module.
- Copy a function to change one branch: add a parameter or extract the shared part.
- Scatter command-specific branches across unrelated components.

## Review questions

1. Can the responsibility be stated in one sentence without "and"?
2. Which contract does it depend on, and is that contract stable?
3. Where else does this rule already exist?
4. Can it be tested without a process, a network or a clock?
