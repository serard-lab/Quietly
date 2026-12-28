#requires -Version 7.7
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
  # Image used by the build stage where these packages are installed.
  # Pinning the image by digest is recommended for reproducible builds.
  [string]$BaseImage = "docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf",

  # Direct packages to resolve. Dependencies installed or upgraded by APK
  # in the same transaction are also written to the lockfile.
  [string[]]$Packages = @(
    "curl",
    "build-base",
    "openssl-dev",
    "zlib-dev",
    "curl-dev",
    "expat-dev",
    "linux-headers"
  ),

  [string]$OutputPath = (
    [IO.Path]::Combine((Get-Location).Path,"tools-versions.alpine.lock")
  ),

  [string]$PodmanCommand = "podman"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Step {
  param([string]$Message)
  Write-Host "==> $Message" -ForegroundColor Cyan
}

# Quote one argument for a POSIX shell command line.
function ConvertTo-ShellArgument {
  param([Parameter(Mandatory)][string]$Value)
  return "'" + $Value.Replace("'", "'\''") + "'"
}

# Read package/version pairs from APK's installed database.
# This avoids parsing human-readable `apk info` output, where package names
# and versions both contain hyphens.
function Get-InstalledPackageMap {
  param(
    [string[]]$Lines,
    [string]$Section
  )

  $result = @{}
  foreach ($line in $Lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    $parts = $line -split "`t", 2
    if ($parts.Count -ne 2 -or
      [string]::IsNullOrWhiteSpace($parts[0]) -or
      [string]::IsNullOrWhiteSpace($parts[1])) {
      throw "Invalid APK database record in '$Section': $line"
    }

    $name = $parts[0].Trim()
    $version = $parts[1].Trim()
    if ($result.ContainsKey($name)) {
      throw "Duplicate APK package in '$Section' snapshot: $name"
    }
    $result[$name] = $version
  }
  return $result
}

function Get-MarkerSection {
  param(
    [string[]]$Lines,
    [string]$StartMarker,
    [string]$EndMarker
  )

  $start = [Array]::IndexOf($Lines, $StartMarker)
  $end = [Array]::IndexOf($Lines, $EndMarker)
  if ($start -lt 0 -or $end -le $start) {
    throw "Missing or invalid container markers: '$StartMarker' / '$EndMarker'."
  }
  if ($end -eq ($start + 1)) { return @() }
  return @($Lines[($start + 1)..($end - 1)])
}

# Validate inputs before invoking Podman.
if (-not $Packages -or $Packages.Count -eq 0) {
  throw "At least one Alpine package is required."
}
$Packages = @(
  $Packages |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ } |
    Sort-Object -Unique
)
if ($Packages.Count -eq 0) { throw "No valid package names were provided." }

foreach ($package in $Packages) {
  if ($package -notmatch '^[A-Za-z0-9+_.-]+$') {
    throw "Invalid Alpine package name: $package"
  }
}
if (-not (Get-Command $PodmanCommand -ErrorAction SilentlyContinue)) {
  throw "Podman executable not found: $PodmanCommand"
}

if (-not $PSCmdlet.ShouldProcess(
    $OutputPath,
    'Resolve Alpine dependencies and generate package lock'
)) {
  return
}

Write-Step "Base image: $BaseImage"
Write-Step "Requested packages: $($Packages -join ', ')"

$packageArguments = (
  $Packages | ForEach-Object { ConvertTo-ShellArgument $_ }
) -join " "

# Run a single APK transaction. Only the two snapshots are written to stdout;
# APK diagnostics go to stderr so they cannot corrupt the machine-readable data.
$containerScript = @"
set -eu

snapshot() {
    awk '
        /^P:/ { package = substr(`$0, 3) }
        /^V:/ {
            version = substr(`$0, 3)
            if (package != "" && version != "") {
                print package "\t" version
            }
        }
    ' /lib/apk/db/installed | sort
}

echo __ALPINE_LOCK_BEFORE__
snapshot

apk add --no-cache $packageArguments >&2

echo __ALPINE_LOCK_AFTER__
snapshot
"@

Write-Step "Pulling base image if necessary"
& $PodmanCommand pull $BaseImage
if ($LASTEXITCODE -ne 0) {
  throw "Unable to pull base image: $BaseImage"
}

Write-Step "Resolving Alpine dependencies"
$stderrPath = [System.IO.Path]::GetTempFileName()
try {
  # Keep stdout (the snapshots) and stderr (APK diagnostics) separate.
  $rawOutput = @(
    & $PodmanCommand run `
      --rm `
      --pull=never `
      --entrypoint sh `
      $BaseImage `
      -c $containerScript 2> $stderrPath
  )
  $containerExitCode = $LASTEXITCODE
  $stderrOutput = @(Get-Content -LiteralPath $stderrPath -ErrorAction SilentlyContinue)
}
finally {
  Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
}

if ($containerExitCode -ne 0) {
  $diagnostic = @($rawOutput) + @($stderrOutput)
  throw @"
Alpine dependency resolution failed.
Base image: $BaseImage
Packages:   $($Packages -join ', ')
Exit code:  $containerExitCode

Container output:
$($diagnostic -join [Environment]::NewLine)
"@
}

$lines = @($rawOutput | ForEach-Object { "$_".TrimEnd() })

Write-Step "Parsing APK package snapshots"
$beforeLines = Get-MarkerSection -Lines $lines `
  -StartMarker "__ALPINE_LOCK_BEFORE__" `
  -EndMarker "__ALPINE_LOCK_AFTER__"

$afterMarker = [Array]::IndexOf($lines, "__ALPINE_LOCK_AFTER__")
if ($afterMarker -lt 0) { throw "Missing final APK snapshot marker." }

$afterLines = @()
if ($afterMarker -lt ($lines.Count - 1)) {
  $afterLines = @($lines[($afterMarker + 1)..($lines.Count - 1)])
}

$before = Get-InstalledPackageMap -Lines $beforeLines -Section "before"
$after = Get-InstalledPackageMap -Lines $afterLines -Section "after"
if ($after.Count -eq 0) {
  throw "The APK installed-package snapshot is empty."
}

Write-Step "Building lock entries"
$lockPackages = [System.Collections.Generic.HashSet[string]]::new(
  [System.StringComparer]::Ordinal
)

# Always include requested packages, even if they were already in the image.
foreach ($package in $Packages) {
  if (-not $after.ContainsKey($package)) {
    throw "Requested package was not installed: $package"
  }
  [void]$lockPackages.Add($package)
}

# Include all packages newly installed or upgraded by the transaction.
foreach ($package in $after.Keys) {
  $changed = (
    -not $before.ContainsKey($package) -or
    $before[$package] -ne $after[$package]
  )
  if ($changed) { [void]$lockPackages.Add($package) }
}

$lockEntries = @(
  foreach ($package in $lockPackages) {
    [PSCustomObject]@{
      Distribution = "alpine"
      Package = $package
      Version = $after[$package]
    }
  }
) | Sort-Object Package

if ($lockEntries.Count -lt $Packages.Count) {
  throw "Incomplete Alpine lock output."
}

# APK packages in the OpenSSL family must resolve to one coherent release.
$opensslPackages = @("openssl-dev", "libcrypto3", "libssl3")
$opensslVersions = @{}
foreach ($package in $opensslPackages) {
  if ($after.ContainsKey($package)) {
    $opensslVersions[$package] = $after[$package]
  }
}
if ($opensslVersions.ContainsKey("openssl-dev") -and
  $opensslVersions.ContainsKey("libcrypto3") -and
  $opensslVersions.ContainsKey("libssl3")) {
  $expected = $opensslVersions["openssl-dev"]
  foreach ($package in @("libcrypto3", "libssl3")) {
    if ($opensslVersions[$package] -ne $expected) {
      throw "OpenSSL version mismatch: openssl-dev=$expected; $package=$($opensslVersions[$package])."
    }
  }
}

# Write atomically as UTF-8 without BOM.
$outputDirectory = Split-Path -Parent $OutputPath
if ($outputDirectory -and -not (Test-Path -LiteralPath $outputDirectory)) {
  New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
$tempPath = "$OutputPath.tmp"
$lockLines = @(
  "# Generated by Update-AlpineLock.ps1."
  "# Requested packages and newly installed/upgraded dependencies."
  "# All versions were observed after one APK transaction."
  "# Format: distribution<TAB>package<TAB>version"
)
foreach ($entry in $lockEntries) {
  $lockLines += "$($entry.Distribution)`t$($entry.Package)`t$($entry.Version)"
}
try {
  # LF on every host: the repository stores text with LF only.
  [System.IO.File]::WriteAllText(
    $tempPath,
    ((@($lockLines) -join "`n") + "`n"),
    [System.Text.UTF8Encoding]::new($false)
  )
  Move-Item -LiteralPath $tempPath -Destination $OutputPath -Force
}
finally {
  if (Test-Path -LiteralPath $tempPath) {
    Remove-Item -LiteralPath $tempPath -Force
  }
}

Write-Host ""
Write-Host "Alpine lock successfully generated." -ForegroundColor Green
$lockEntries | Format-Table Package, Version -AutoSize
Write-Host "Packages locked: $($lockEntries.Count)"
Write-Host "Output: $OutputPath"
