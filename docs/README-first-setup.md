```powershell
if(-not(test-path c:\code)) { mkdir c:\code }
winget install --id Redhat.Podman-Desktop
.\scripts\Install-DevelopmentWorkstation.ps1
.\scripts\Fix-WindowsDefender.ps1
.\scripts\Enable-WindowsLongPaths.ps1
.\scripts\Install-DotNet.ps1 -Channel 10.0
.\scripts\Install-DotNet.ps1 -Channel 11.0 -ActivateSession -ContainerRuntime podman
.\scripts\Test-DotNetReadiness.ps1
.\scripts\Initialize-Workspace.ps1 -Restore
.\scripts\Build-Workspace.ps1
.\scripts\Invoke-Quiet.ps1 -code { quiet git status } -Companion Git
```

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
