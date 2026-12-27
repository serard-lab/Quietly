---
kind: facet
scopes: **
facets: platforms, qualification
---
# Platforms and portability

Hosting: [README-hosting](../docs/README-hosting.md). Host matrix of the engine: [engine](engine.md). Images: [ci-images](ci-images.md).

## Targets

| Axis | Supported |
| --- | --- |
| operating system and architecture | Windows x64 and ARM64; Linux glibc x64 and ARM64; Linux musl x64 and ARM64 |
| PowerShell | 7.7 or later |
| CLR | 11 or later, with the `net11.0` build |
| CI images | Debian and Alpine bases |

- The facade selects the actual host RID and verifies the packaged resources for it.
- A result on one RID, one CLR or one host says nothing about another. A missing requested target is never a success: see [qualification](qualification.md).
- Hosted CI excludes native TTY and PTY execution: see [native-pty](native-pty.md).

## Paths

- Compose with `System.IO.Path`. Never concatenate with a literal separator.
- A relative path written to a report, a lock or a doc uses `/`. Convert by splitting on the platform separator, not by replacing `\`: on Linux a backslash is a legal file-name character.

```powershell
[IO.Path]::GetRelativePath($root,$path).Split([IO.Path]::DirectorySeparatorChar) -join '/'
```

- Resolve a path and check that it stays inside the selected checkout before writing. Reject links and parent segments.
- Never hard-code a drive, a home directory or a temporary root. Resolve them at run time: see [reporting](reporting.md).

## Case and order

- Linux file systems are case-sensitive; Windows is not. Name a file exactly as it is referenced.
- Compare identifiers, codes and paths with the case-sensitive operators, and sort with an ordinal comparer when the order is written to a file.

## Long paths

- Windows limits a path to 260 characters unless long paths are enabled, and Git needs `core.longpaths` as well.
- A fixture that copies the tree under a deep temporary root can exceed the limit: keep fixture roots short, and set `core.longpaths` in a fixture repository that holds the whole tree.
- `Enable-WindowsLongPaths.ps1` turns the Windows setting on. It changes the machine: run it on explicit request only, after its `-WhatIf`.

## Text

- UTF-8 without BOM and LF everywhere, on every host: see [coding](coding.md).
- A child process that prints structured output initializes UTF-8 before it writes.
- Do not parse localized tool messages. Use a machine-readable form or an exit code.

## Files and processes

- An executable bit, a symbolic link and a file lock behave differently per host. A test that depends on one states the host it covers.
- Pipes keep stdout and stderr apart; a PTY merges them. Do not assert on the interleaving.
- A script that needs a host capability checks for it and fails with a coded error: see [errors](errors.md).

## Containers

- `Invoke-ContainerCi.ps1` runs prepared images only: no pull, no host installation, no implicit download.
- The container runtime comes from the shared configuration resolution (RAC-ENV-001): see [environment](environment.md).

## Claims

Name the platform in every claim: "passes on Windows x64, CLR 11, PowerShell 7.7". Do not write "works on Linux" from a Debian run.
