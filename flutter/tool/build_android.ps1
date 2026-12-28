# Build the Flutter Android APK through an ASCII-only drive letter.
# The project path contains non-ASCII characters; AGP / NDK tooling expects
# an ASCII project path, so map the repo root to W: (or -Drive) and build from
# W:\flutter.
#
# 默认是公开构建：不注入任何本机凭据，可用于分发。
# 个人配置构建请加 -Personal：会读取 gitignored 的 config\s3_build.json
# （S3 与弹弹play账号），产物含本机凭据，绝不能上传或分享。
param(
  [string]$Drive = 'W:',
  [string]$TargetPlatform = 'android-arm64',
  [switch]$Personal,
  [string]$DefineFile = 'config\s3_build.json'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'build_guard.ps1')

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
  if ($Personal) {
    if (-not (Test-Path -LiteralPath $DefineFile)) {
      throw "个人配置构建需要 $DefineFile（包含本机凭据，已 gitignore）。"
    }
    $flutterArgs += @('--dart-define-from-file', $DefineFile)
  }
  # 不加 --no-pub：需要让 Flutter 以 release 模式刷新 GeneratedPluginRegistrant，
  # 否则旧的开发模式注册文件会把 integration_test 等 dev 插件带进 release 编译。
  & flutter @flutterArgs
  if ($LASTEXITCODE -ne 0) {
    throw "flutter build apk failed with exit code $LASTEXITCODE"
  }

  $apk = Join-Path $target 'build\app\outputs\flutter-apk\app-release.apk'
  $secrets = @(Get-LocalBuildSecrets -DefineFile $DefineFile)
  if ($Personal) {
    Assert-AllKeysPresent -Path $apk -Keys @('DANDANPLAY_ACCOUNT', 'DANDANPLAY_PASSWORD') -Secrets $secrets -Label 'Android 个人构建 APK' -Apk
    Write-Host "Android 个人配置 APK 构建完成：已注入本机凭据，产物不可上传或分享。"
  } else {
    Assert-NoLocalSecrets -Path $apk -Secrets $secrets -Label 'Android 公开构建 APK' -Apk
    Write-Host "Android 公开 APK 构建完成：未注入本地凭据，可分发。"
  }
} finally {
  Pop-Location
}
