# Build the Flutter Android APK through an ASCII-only drive letter.
# The project path contains non-ASCII characters; AGP / NDK tooling expects
# an ASCII project path, so map the repo root to W: (or -Drive) and build from
# W:\flutter. S3 defaults are injected from config\s3_build.json when present
# (that file contains credentials and is git-ignored; never share it).
param(
  [string]$Drive = 'W:',
  [string]$TargetPlatform = 'android-arm64',
  [string]$DefineFile = 'config\s3_build.json'
)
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
if (-not $env:ANDROID_HOME) {
  throw "ANDROID_HOME is not set. Point it to your Android SDK directory."
}
if (-not $env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT = $env:ANDROID_HOME }
if (-not $env:JAVA_HOME -and -not (Get-Command java -ErrorAction SilentlyContinue)) {
  throw "JAVA_HOME is not set and java was not found in PATH. Install JDK 17+ first."
}

Push-Location -LiteralPath $target
try {
  $flutterArgs = @('build', 'apk', '--release', '--target-platform', $TargetPlatform)
  if ($DefineFile -and (Test-Path -LiteralPath $DefineFile)) {
    $flutterArgs += @('--dart-define-from-file', $DefineFile)
  }
  & flutter @flutterArgs
  exit $LASTEXITCODE
} finally {
  Pop-Location
}
