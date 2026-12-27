---
kind: scope
scopes: **/*.cs
facets: coding, errors, performance
---
# C# sources

Every-language rules: [coding](coding.md). SDK, pins and project files: [dotnet](dotnet.md). Engine boundaries: [engine](engine.md).

## Project settings in force

| Setting | Value | Where |
| --- | --- | --- |
| warnings | errors | `Directory.Build.props` |
| target framework | `net11.0` | each engine project |
| nullable reference types | enabled | each engine project |
| XML documentation file | generated | each engine project |
| package versions | central, no `Version=` in a project | `Directory.Packages.props` |

A missing XML comment on a public member is therefore a build error, not a style remark.

## Rules

```csharp
/// <summary>Completes when the native process has exited.</summary>
/// <param name="token">Cancels the wait, not the process.</param>
Task WaitAsync(CancellationToken token);
```

- Document types, methods and parameters. Say what a cancellation or a timeout does and does not do.
- Prefer async I/O and pass a `CancellationToken` through. Never block on a task in the engine.
- Honour nullability: no `!` to silence a warning that reports a real null.
- Bound every buffer, loop and wait: see [errors](errors.md).
- Dispose what you open. A process handle, a stream and a pipe each have one owner.
- Keep allocation, and any serialization of business objects, out of the protected paths: see [engine](engine.md) and [performance](performance.md).

## PowerShell boundary

- Compile against `System.Management.Automation` without shipping it: the host supplies it at run time.
- Load the .NET 11 engine assembly only into a CLR 11+ PowerShell process. Auto hosting selects the build: see [engine](engine.md).
- A second target framework needs a build and a test on each target, and puts each framework-specific API behind a conditional block: see [compatibility](compatibility.md).

## Build and tests

```powershell
pwsh -NoProfile -File scripts/Build-Workspace.ps1
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Core                        # the suite that runs the C# engine cases
dotnet Quietly.Engine.Tests.dll <nativeDir> --case "*framer*"                          # C# cases by name, through quiet: partial
```

- `-Case` of the launcher never selects a C# case: see [testing](testing.md). Coverage and mutation of the engine: [engine-qualification](engine-qualification.md).

- Build through `Build-Workspace.ps1` (RAC-BUILD-001), not an ad hoc `dotnet build` of one project.
- A new compiled project is declared in its module manifest and joins the solution: see [workspace](workspace.md).
- Parsers of native output get examples, properties, fuzzing and mutation: see [testing](testing.md).

## Do not

- Pin a package version in a project file.
- Catch `Exception` to continue. Catch the specific failure, or let it surface with its code.
