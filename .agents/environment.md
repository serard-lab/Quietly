---
kind: scope
scopes: scripts/Initialize-CiEnvironment.ps1, scripts/Update-EnvFile.ps1, scripts/lib/EnvFile.psm1, docs/ci/environment.md
facets: security, rac, ci
---
# Environment and container runtime resolution (RAC-ENV-001)

Contract: [environment](../docs/ci/environment.md).

## Resolution order

Local and GitHub configuration resolution lives in one shared function.

1. The explicit invocation option, for example `-ContainerRuntime`.
2. The key in the selected checkout's `.env`.
3. Programmatic discovery, only when the key is absent: Podman before Docker, on Windows and Linux.

- `QUIET_CONTAINER_RUNTIME` accepts exactly `podman` or `docker`.
- An invalid, empty or duplicate assignment fails explicitly.
- Resolution starts no daemon.

## Presets

```powershell
pwsh -NoProfile -File scripts/Initialize-CiEnvironment.ps1 -Target Local -WhatIf   # preview
pwsh -NoProfile -File scripts/Initialize-CiEnvironment.ps1 -Target Local           # writes QUIET_CONTAINER_RUNTIME="podman"
pwsh -NoProfile -File scripts/Initialize-CiEnvironment.ps1 -Target GitHub          # writes QUIET_CONTAINER_RUNTIME="docker"
```

- `Initialize-CiEnvironment.ps1 -Target Local|GitHub` writes the preset deterministically through the shared dotenv editor, with standard `-WhatIf` and `-Confirm`.
- GitHub execution jobs initialize their checkout's Docker preset before running scripts. Native Windows jobs need no container runtime.

## The dotenv file

- Preserve unrelated keys.
- Never evaluate dotenv contents.
- Never print unrelated values.
- Never stage or publish a private `.env` wholesale.

## New environment-dependent automation

- Use the shared resolution and editor contract; do not parse `.env` again.
- Ship tests for local and GitHub precedence, preview and malformed input.
