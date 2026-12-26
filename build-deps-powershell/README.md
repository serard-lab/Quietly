# Corrected PowerShell lock generators

This version fixes the tab-delimited output validation in the previous ZIP.
PowerShell regexes now use `\t` (a regex tab) instead of a literal backtick-t
sequence. Alpine policy output also has a trailing colon removed from versions.

Run from PowerShell:

```powershell
.\Update-AlpineLock.ps1
.\Update-DebianLock.ps1
# or both:
.\Update-ToolsLock.ps1
```

Default images:
- Debian: `docker.io/library/debian@sha256:734a72b3d6142a71993b4bc580ca01d8ca687f77a2c422d96a961d3376b179bc`
- Alpine: `alpine:3.24`

The scripts resolve versions inside the selected container image through Podman.
They generate lock files; they do not install packages on the Windows host.
