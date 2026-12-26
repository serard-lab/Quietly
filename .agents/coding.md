---
kind: facet
scopes: **
facets: coding, design
---
# Coding conventions

Structure first: [design](design.md). Per language: [powershell](powershell.md), [csharp](csharp.md), [c](c.md). Script contract: [scripts](scripts.md).

## Every language

- Document PowerShell scripts and functions, and C# types, methods and parameters.
- Prefer async I/O.
- Keep source-reference names out of executable identifiers, comments and test code. Preserve attribution and original license text in notices and provenance.
- Business modules contain no tests: fixtures and assertions live in their companion project.
- Keep effects explicit. Nothing commits, pushes, edits a profile or publishes as a side effect of a build or a test.
- Fail explicitly and bound every buffer, loop and wait: see [errors](errors.md).
- Write for every supported host, not for the one in front of you: see [platforms](platforms.md).

## Text encoding and line endings

- All repository text files use UTF-8 and LF line endings on disk, including generated JSON, native source, notices and lock files.
- Honour `.gitattributes` and `.editorconfig`: see [workstation](workstation.md).
- When normalizing third-party evidence, preserve the text content and attribution, retain the original provenance digests and refresh every affected content lock.
- Never normalize binary resources or recorded native business evidence as text.

```powershell
[IO.File]::WriteAllText($path,$text.Replace("`r`n","`n"),[Text.UTF8Encoding]::new($false))   # UTF-8 without BOM, LF
```

## Comments and names

- A comment says why, or states a constraint the code cannot show. It does not repeat the code or tell the history of a change.
- Name a thing for what it is in the domain: see [design](design.md).
- No dead code, no commented-out block, no `TODO` without an owner and a reason.

## Before you finish

1. The code has its documentation and its tests: see [testing](testing.md).
2. The documented behaviour is updated: see [documentation](documentation.md).
3. You reviewed your own diff: see [review](review.md).
4. The checks pass: `pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1`.
