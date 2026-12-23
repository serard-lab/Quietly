---
kind: scope
scopes: src/**/third_party/**
facets: dependencies, security, documentation
---
# Third-party license evidence

Each `third_party/<package>/` directory holds the license evidence of one redistributed dependency. The binaries themselves live under `resources/`: see [resources](resources.md). Credits documents: [credits](credits.md).

## Content

```text
third_party/yamldotnet/                 license text and package manifest of a NuGet dependency
third_party/microsoft.ml.tokenizers/    license, third-party notices, .nuspec
third_party/quietly-pty/               notices of the statically linked Linux bridge
```

- The directory name is the lower-case package identity.
- The files are the upstream originals: license text, third-party notices and the `.nuspec` that proves version and origin.

## Rules

- Never edit, reformat, re-wrap or translate a file here. `.gitattributes` turns whitespace checks off for `third_party`, `licenses` and `provenance` for that reason.
- Never add a dependency without its license evidence, and never keep evidence of a dependency that is no longer shipped.
- The evidence, the resource lock and the credits move together, in the same change.
- Preserve attribution and the original license text when normalizing line endings: see [coding](coding.md).

## Who writes these files

| Writer | Writes |
| --- | --- |
| `scripts/Update-QuietDependencies.ps1` | the package directories, from an explicitly supplied inspected source manifest, with the resource lock |
| `scripts/Build-PtyBridge.ps1` | `quietly-pty`, the notices of the toolchain linked into the bridge |

Run the writer. Do not copy files in by hand.

## When a dependency changes

1. Bump the pin in its dedicated lock: see [dependencies](dependencies.md).
2. Regenerate the evidence with the writer above.
3. Update the module `LICENSE_CREDITS.md` if the license or the origin changed.
4. Run the gates:

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check Resources
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check Credits
```

## Long paths

Some evidence paths are long. A test fixture that copies the tree under a deep temporary root fails on Windows without `core.longpaths`: see [platforms](platforms.md).
