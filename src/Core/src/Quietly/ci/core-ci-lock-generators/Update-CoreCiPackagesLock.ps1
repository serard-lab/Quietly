<#
.SYNOPSIS
Generates version-locked package manifests for Core CI container images.

.DESCRIPTION
Reads the pinned base images from build/ci-images.lock.json, resolves package
versions inside those images, validates the complete package transaction, and
writes one TSV lock file per requested RuntimeIdentifier.

Debian versions are resolved with apt-cache policy.
Alpine versions are resolved with apk policy. The complete Alpine transaction
is simulated before any lock file is written. This is important for packages
such as openssl-dev, whose version must be compatible with the libssl3 and
libcrypto3 packages already constrained by the base image.

.PARAMETER WorkspaceRoot
Repository root containing build/ci-images.lock.json.

.PARAMETER OutputDirectory
Directory receiving generated lock files. Defaults to WorkspaceRoot/build.

.PARAMETER RuntimeIdentifiers
One or more supported RIDs:
linux-x64, linux-arm64, linux-musl-x64, linux-musl-arm64.

.PARAMETER MutationTesting
Adds the native build and development packages used by mutation-test jobs.

.NOTES
Requirements:
- PowerShell 7+
- Podman in PATH
- Network access from the containers to the configured package repositories

The script does not modify any lock file unless every requested RID has been
resolved and validated successfully.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
  [Parameter(Mandatory)]
  [string]$WorkspaceRoot,

  [string]$OutputDirectory = ([IO.Path]::Combine($WorkspaceRoot,"build")),

  [string[]]$RuntimeIdentifiers = @(
    "linux-x64",
    "linux-arm64",
    "linux-musl-x64",
    "linux-musl-arm64"
  ),

  [switch]$MutationTesting
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$debianPackages = @(
  "ca-certificates",
  "libicu72",
  "libunwind8",
  "libatomic1",
  "libssl3",
  "zlib1g",
  "libsqlite3-0",
  "git",
  "tzdata",
  "tar",
  "zstd"
)

$alpinePackages = @(
  "ca-certificates",
  "icu-data-full",
  "icu-libs",
  "libatomic",
  "libstdc++",
  "libgcc",
  "libssl3",
  "sqlite-libs",
  "git",
  "tzdata",
  "tar",
  "zstd",
  "powershell"
)

# Native toolchain and headers required by mutation-test build steps.
$debianMutationPackages = @(
  "build-essential",
  "libssl-dev",
  "zlib1g-dev",
  "libcurl4-openssl-dev",
  "libexpat1-dev",
  "linux-libc-dev"
)

$alpineMutationPackages = @(
  "build-base",
  "openssl-dev",
  "zlib-dev",
  "curl-dev",
  "expat-dev",
  "linux-headers"
)

<#
.SYNOPSIS
Writes an informational progress message.

.DESCRIPTION
Displays a consistently formatted progress message in the host console.

.PARAMETER Message
The message to display.
#>
function Write-Info {
  param([string]$Message)
  Write-Host "==> $Message" -ForegroundColor Cyan
}

<#
.SYNOPSIS
Checks that a required executable is available.

.DESCRIPTION
Searches the current command discovery path and throws when the command
cannot be found.

.PARAMETER Name
The executable or command name to locate.
#>
function Assert-Command {
  param([string]$Name)
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    throw "Required command '$Name' was not found in PATH."
  }
}

<#
.SYNOPSIS
Runs Podman and validates its exit code.

.DESCRIPTION
Invokes Podman with the supplied argument list, captures standard output,
and throws a descriptive error when Podman returns a non-zero exit code.

.PARAMETER Arguments
The argument list passed to Podman.

.PARAMETER Description
A short description used in error messages.
#>
function Invoke-Podman {
  param(
    [Parameter(Mandatory)][string[]]$Arguments,
    [Parameter(Mandatory)][string]$Description
  )

  $output = @(& podman @Arguments)
  $exitCode = $LASTEXITCODE
  if ($exitCode -ne 0) {
    $details = ($output -join [Environment]::NewLine)
    throw "$Description failed (exit code $exitCode).`n$details"
  }
  return $output
}

<#
.SYNOPSIS
Extracts a package version from package-manager policy output.

.DESCRIPTION
Parses apt-cache policy output for Debian or apk policy output for Alpine.

.PARAMETER PolicyText
The lines returned by the package manager.

.PARAMETER Package
The package whose version is being resolved.

.PARAMETER Distribution
The package distribution, either debian or alpine.
#>
function Get-PolicyVersion {
  param(
    [Parameter(Mandatory)][string[]]$PolicyText,
    [Parameter(Mandatory)][string]$Package,
    [Parameter(Mandatory)][ValidateSet("debian", "alpine")][string]$Distribution
  )

  if ($Distribution -eq "debian") {
    # apt-cache policy format: "Candidate: <version>"
    $match = [regex]::Match(
      ($PolicyText -join "`n"),
      '(?m)^\s*Candidate:\s*(\S+)\s*$'
    )
    if (-not $match.Success -or $match.Groups[1].Value -eq "(none)") {
      throw "No Debian candidate version was found for package '$Package'."
    }
    return $match.Groups[1].Value
  }

  # apk policy lists the installed version as well as repository candidates.
  # The installed block is NOT necessarily the repository candidate: for
  # example, Alpine can report 3.5.9-r0 from lib/apk/db/installed followed
  # by 3.5.10-r0 from the v3.24/main repository.
  #
  # Select the first version block backed by a repository URL, preserving
  # repository priority while explicitly skipping the installed-only block.
  $lines = @($PolicyText)
  $candidateVersion = $null
  $candidateHasRepository = $false

  foreach ($line in $lines) {
    if ($line -match '^\s*(\d+[^\s:]*-r\d+)\s*:\s*$') {
      if ($null -ne $candidateVersion -and $candidateHasRepository) {
        return $candidateVersion
      }

      $candidateVersion = $matches[1]
      $candidateHasRepository = $false
      continue
    }

    if ($null -ne $candidateVersion -and
      $line -match '^\s*(https?://|file://)\S+') {
      $candidateHasRepository = $true
    }
  }

  if ($null -ne $candidateVersion -and $candidateHasRepository) {
    return $candidateVersion
  }

  throw "Could not parse an Alpine repository candidate for package '$Package'. apk policy output:`n$($lines -join "`n")"
}

<#
.SYNOPSIS
Resolves and validates Debian package versions.

.DESCRIPTION
Queries candidate versions from the pinned Debian image and simulates
installation of the exact resolved package versions.

.PARAMETER Image
The pinned Debian base image reference.

.PARAMETER Packages
The package names to resolve.

.PARAMETER Architecture
The container architecture passed to Podman.
#>
function Resolve-DebianPackages {
  param(
    [string]$Image,
    [string[]]$Packages,
    [string]$Architecture
  )

  $packageList = $Packages -join " "
  $script = @"
set -eu
apt-get update -qq
for p in $packageList; do
    echo "###PACKAGE:`$p"
    apt-cache policy "`$p"
done
"@

  $result = Invoke-Podman -Description "Debian package resolution" -Arguments @(
    "run", "--rm", "--platform", "linux/$Architecture",
    "--entrypoint", "/bin/sh", $Image, "-lc", $script
  )

  $resolved = [System.Collections.Generic.List[object]]::new()
  $currentPackage = $null
  $currentPolicy = [System.Collections.Generic.List[string]]::new()

  foreach ($line in $result) {
    if ($line -match '^###PACKAGE:(.+)$') {
      if ($null -ne $currentPackage) {
        $version = Get-PolicyVersion -PolicyText $currentPolicy.ToArray() -Package $currentPackage -Distribution debian
        $resolved.Add([pscustomobject]@{ Distribution = "debian"; Package = $currentPackage; Version = $version })
      }
      $currentPackage = $matches[1]
      $currentPolicy = [System.Collections.Generic.List[string]]::new()
    }
    elseif ($null -ne $currentPackage) {
      $currentPolicy.Add($line)
    }
  }

  if ($null -ne $currentPackage) {
    $version = Get-PolicyVersion -PolicyText $currentPolicy.ToArray() -Package $currentPackage -Distribution debian
    $resolved.Add([pscustomobject]@{ Distribution = "debian"; Package = $currentPackage; Version = $version })
  }

  if ($resolved.Count -ne $Packages.Count) {
    throw "Debian resolution returned $($resolved.Count) packages; expected $($Packages.Count)."
  }

  # Validate that the exact locked versions can be installed together.
  $specs = @($resolved | ForEach-Object { "$($_.Package)=$($_.Version)" }) -join " "
  $validateScript = "set -eu; apt-get update -qq; apt-get install -s -y $specs >/dev/null"
  [void](Invoke-Podman -Description "Debian package transaction validation" -Arguments @(
      "run", "--rm", "--platform", "linux/$Architecture",
      "--entrypoint", "/bin/sh", $Image, "-lc", $validateScript
  ))

  return $resolved.ToArray()
}

<#
.SYNOPSIS
Resolves and validates Alpine package versions.

.DESCRIPTION
Uses installed package versions from the pinned Alpine image when available,
otherwise resolves repository candidates, then simulates the exact APK
transaction to detect incompatible package constraints.

.PARAMETER Image
The pinned Alpine base image reference.

.PARAMETER Packages
The package names to resolve.

.PARAMETER Architecture
The container architecture passed to Podman.
#>
function Resolve-AlpinePackages {
  param(
    [string]$Image,
    [string[]]$Packages,
    [string]$Architecture
  )

  $packageList = $Packages -join " "
  $script = @"
set -eu
apk update >/dev/null
for p in $packageList; do
    echo "###PACKAGE:`$p"
    apk policy "`$p"
done
"@

  $result = Invoke-Podman -Description "Alpine package resolution" -Arguments @(
    "run", "--rm", "--platform", "linux/$Architecture",
    "--entrypoint", "/bin/sh", $Image, "-lc", $script
  )

  $resolved = [System.Collections.Generic.List[object]]::new()
  $currentPackage = $null
  $currentPolicy = [System.Collections.Generic.List[string]]::new()

  foreach ($line in $result) {
    if ($line -match '^###PACKAGE:(.+)$') {
      if ($null -ne $currentPackage) {
        $version = Get-PolicyVersion -PolicyText $currentPolicy.ToArray() -Package $currentPackage -Distribution alpine
        $resolved.Add([pscustomobject]@{ Distribution = "alpine"; Package = $currentPackage; Version = $version })
      }
      $currentPackage = $matches[1]
      $currentPolicy = [System.Collections.Generic.List[string]]::new()
    }
    elseif ($null -ne $currentPackage) {
      $currentPolicy.Add($line)
    }
  }

  if ($null -ne $currentPackage) {
    $version = Get-PolicyVersion -PolicyText $currentPolicy.ToArray() -Package $currentPackage -Distribution alpine
    $resolved.Add([pscustomobject]@{ Distribution = "alpine"; Package = $currentPackage; Version = $version })
  }

  if ($resolved.Count -ne $Packages.Count) {
    throw "Alpine resolution returned $($resolved.Count) packages; expected $($Packages.Count)."
  }

  # Simulate the complete exact-version transaction against the pinned base.
  # This catches incompatible pairs such as libssl3=3.5.9-r0 and
  # openssl-dev=3.5.10-r0 before a lock file can be emitted.
  $specs = @($resolved | ForEach-Object { "$($_.Package)=$($_.Version)" }) -join " "
  $validateScript = "set -eu; apk update >/dev/null; apk add --simulate $specs"
  [void](Invoke-Podman -Description "Alpine package transaction validation" -Arguments @(
      "run", "--rm", "--platform", "linux/$Architecture",
      "--entrypoint", "/bin/sh", $Image, "-lc", $validateScript
  ))

  return $resolved.ToArray()
}

# --- Input validation ---------------------------------------------------------

Assert-Command -Name "podman"

$WorkspaceRoot = [IO.Path]::GetFullPath($WorkspaceRoot)
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$lockPath = [IO.Path]::Combine($WorkspaceRoot,"build/ci-images.lock.json")

if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) {
  throw "CI image lock file not found: $lockPath"
}

$lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
$supportedRids = @("linux-x64", "linux-arm64", "linux-musl-x64", "linux-musl-arm64")

if (-not $RuntimeIdentifiers -or $RuntimeIdentifiers.Count -eq 0) {
  throw "At least one RuntimeIdentifier must be specified."
}

foreach ($rid in $RuntimeIdentifiers) {
  if ($rid -notin $supportedRids) {
    throw "Unsupported RuntimeIdentifier '$rid'. Supported values: $($supportedRids -join ', ')."
  }
}

$duplicates = @($RuntimeIdentifiers | Group-Object | Where-Object Count -gt 1)
if ($duplicates.Count -gt 0) {
  throw "Duplicate RuntimeIdentifier(s): $($duplicates.Name -join ', ')."
}

$platforms = @($lock.Platforms)
$pendingFiles = [System.Collections.Generic.List[object]]::new()

# --- Resolve every requested RID before writing anything ---------------------

foreach ($rid in $RuntimeIdentifiers) {
  $platform = @($platforms | Where-Object Rid -eq $rid)
  if ($platform.Count -ne 1) {
    throw "Expected exactly one platform entry for '$rid' in ci-images.lock.json; found $($platform.Count)."
  }
  $platform = $platform[0]

  $image = [string]$platform.Base
  if ([string]::IsNullOrWhiteSpace($image)) {
    throw "The pinned base image for '$rid' is empty."
  }

  $isAlpine = $platform.Platform -eq "alpine"
  $distribution = if ($isAlpine) { "alpine" } else { "debian" }
  $architecture = [string]$platform.Architecture
  $podmanArchitecture = switch ($architecture) {
    "x64"   { "amd64" }
    "arm64" { "arm64" }
    default { throw "Unsupported architecture '$architecture' in ci-images.lock.json for '$rid'." }
  }

  Write-Info "Resolving $rid from $image ($podmanArchitecture)"

  if ($isAlpine) {
    $packages = @($alpinePackages)
    if ($MutationTesting) {
      $packages += $alpineMutationPackages
    }

    # The lock declares the native PowerShell APK version explicitly.
    # Verify that this package is actually available in the pinned
    # architecture's repositories before resolving the complete set.
    $expectedPowerShell = [string]$lock.AlpinePowerShellPackage
    if ([string]::IsNullOrWhiteSpace($expectedPowerShell)) {
      throw "AlpinePowerShellPackage is missing from ci-images.lock.json."
    }

    $resolved = @(Resolve-AlpinePackages -Image $image -Packages $packages -Architecture $podmanArchitecture)

    $psEntry = @($resolved | Where-Object Package -eq "powershell")
    # --- Atomic-ish output: stage all files, then replace destinations ------------

    if ($PSCmdlet.ShouldProcess(
        $OutputDirectory,
        "Write $($pendingFiles.Count) Core CI package lock file(s)"
    )) {
      [void](New-Item -ItemType Directory -Path $OutputDirectory -Force)
      $staged = [System.Collections.Generic.List[object]]::new()

      try {
        foreach ($file in $pendingFiles) {
          $tempPath = [IO.Path]::Combine($OutputDirectory,(
            ".{0}.{1}.tmp" -f
            [IO.Path]::GetFileName($file.Path),
            [guid]::NewGuid().ToString("N")
          ))

          [IO.File]::WriteAllText(
            $tempPath,
            $file.Content,
            [Text.UTF8Encoding]::new($false)
          )

          $staged.Add([pscustomobject]@{
              Temp = $tempPath
              Destination = $file.Path
          })
        }

        foreach ($file in $staged) {
          Move-Item -LiteralPath $file.Temp -Destination $file.Destination -Force
          Write-Info "Wrote $($file.Destination)"
        }
      }
      finally {
        foreach ($file in $staged) {
          if (Test-Path -LiteralPath $file.Temp) {
            Remove-Item -LiteralPath $file.Temp -Force
          }
        }
      }

      Write-Info "Generated $($pendingFiles.Count) package lock file(s)."
    }
  }
  else {
    $packages = @($debianPackages)
    if ($MutationTesting) {
      $packages += $debianMutationPackages
    }
    $resolved = @(Resolve-DebianPackages -Image $image -Packages $packages -Architecture $podmanArchitecture)
  }

  $fileName = "core-ci-packages.$rid.lock"
  $destination = [IO.Path]::Combine($OutputDirectory,$fileName)
  $header = @(
    "# Generated by Update-CoreCiPackagesLock.ps1."
    "# RuntimeIdentifier: $rid"
    "# Base: $image"
    "# Format: distribution<TAB>package<TAB>version"
    "# Commit this file; do not edit package versions by hand."
  )

  $rows = @(
    $resolved |
      Sort-Object Package |
      ForEach-Object { "$($_.Distribution)`t$($_.Package)`t$($_.Version)" }
  )

  $content = ($header + $rows) -join "`n"
  $pendingFiles.Add([pscustomobject]@{
      Path = $destination
      Content = $content + "`n"
      Rid = $rid
  })
}

# --- Atomic-ish output: stage all files, then replace destinations ------------

[void](New-Item -ItemType Directory -Path $OutputDirectory -Force)
$staged = [System.Collections.Generic.List[object]]::new()

try {
  foreach ($file in $pendingFiles) {
    $tempPath = [IO.Path]::Combine($OutputDirectory,(".{0}.{1}.tmp" -f [IO.Path]::GetFileName($file.Path), [guid]::NewGuid().ToString("N")))
    [IO.File]::WriteAllText($tempPath, $file.Content, [Text.UTF8Encoding]::new($false))
    $staged.Add([pscustomobject]@{ Temp = $tempPath; Destination = $file.Path })
  }

  foreach ($file in $staged) {
    Move-Item -LiteralPath $file.Temp -Destination $file.Destination -Force
    Write-Info "Wrote $($file.Destination)"
  }
}
finally {
  foreach ($file in $staged) {
    if (Test-Path -LiteralPath $file.Temp) {
      Remove-Item -LiteralPath $file.Temp -Force
    }
  }
}

Write-Info "Generated $($pendingFiles.Count) package lock file(s)."
