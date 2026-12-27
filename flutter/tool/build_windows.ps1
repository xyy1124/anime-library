# Build the Flutter Windows app through an ASCII-only drive letter.
# CMake's Visual Studio generator corrupts non-ASCII project paths in the
# flutter_assemble custom build step, so map the parent of this project to
# W: (or -Drive) and run the build from W:\flutter.
param([string]$Drive = 'W:', [string]$Configuration = 'release')
$ErrorActionPreference = 'Stop'

$flutterProject = Split-Path -Parent $PSScriptRoot
$root = Split-Path -Parent $flutterProject
$target = "$Drive\flutter"
$mapped = $false
if (Test-Path -LiteralPath $target) {
  if (Test-Path -LiteralPath "$target\pubspec.yaml") {
    $mapped = $true
  } else {
    throw "$Drive is already mapped to another path. Run 'subst $Drive /D' first."
  }
}
if (-not $mapped) {
  & subst.exe $Drive $root
  if ($LASTEXITCODE -ne 0) { throw "subst $Drive failed with exit code $LASTEXITCODE" }
}

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  throw "flutter command not found. Add the Flutter SDK bin directory to PATH first."
}

Push-Location -LiteralPath $target
try {
  & flutter build windows "--$Configuration"
  exit $LASTEXITCODE
} finally {
  Pop-Location
}
