# Template of the Windows WSL 2 configuration, %UserProfile%\.wslconfig (applies to every distribution).
# Copied whole by scripts/Set-WslConfiguration.ps1: it replaces .wslconfig. A key not set here takes the WSL default.
# Changes take effect after: wsl --shutdown
# Reference: https://learn.microsoft.com/windows/wsl/wsl-config#wslconfig

[wsl2]
memory=10GB
processors=6
swap=4GB
localhostForwarding=true
networkingMode=mirrored
dnsTunneling=true
autoProxy=true
guiApplications=true

[experimental]
autoMemoryReclaim=gradual
sparseVhd=true
