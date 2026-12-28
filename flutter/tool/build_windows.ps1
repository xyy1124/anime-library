# Build the Flutter Windows app through an ASCII-only drive letter.
# CMake's Visual Studio generator corrupts non-ASCII project paths in the
# flutter_assemble custom build step, so map the parent of this project to
# W: (or -Drive) and run the build from W:\flutter.
#
# 默认是公开构建：不注入任何本机凭据，可用于分发或打 Windows 安装包。
# 个人配置构建请加 -Personal：会读取 gitignored 的 config\s3_build.json
# （S3 与弹弹play账号），产物含本机凭据，绝不能上传或分享。
param(
  [string]$Drive = 'W:',
  [string]$Configuration = 'release',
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

Push-Location -LiteralPath $target
try {
  $flutterArgs = @('build', 'windows', "--$Configuration")
  if ($Personal) {
    if (-not (Test-Path -LiteralPath $DefineFile)) {
      throw "个人配置构建需要 $DefineFile（包含本机凭据，已 gitignore）。"
    }
    $flutterArgs += @('--dart-define-from-file', $DefineFile)
  }
  & flutter @flutterArgs
  if ($LASTEXITCODE -ne 0) {
    throw "flutter build windows failed with exit code $LASTEXITCODE"
  }

  $profileName = switch ($Configuration.ToLowerInvariant()) {
    'release' { 'Release' }
    'profile' { 'Profile' }
    'debug' { 'Debug' }
    default { throw "Unsupported Configuration: $Configuration" }
  }
  $outputDir = Join-Path $target "build\windows\x64\runner\$profileName"
  $appSo = Join-Path $outputDir 'data\app.so'
  $secrets = @(Get-LocalBuildSecrets -DefineFile $DefineFile)
  if ($Personal) {
    Assert-AllKeysPresent -Path $appSo -Keys @('DANDANPLAY_ACCOUNT', 'DANDANPLAY_PASSWORD') -Secrets $secrets -Label 'Windows 个人构建产物'
    Remove-Item -LiteralPath (Join-Path $outputDir '.public_build_ok') -Force -ErrorAction SilentlyContinue
    Set-Content -LiteralPath (Join-Path $outputDir '.personal_build') -Value 'personal' -Encoding ASCII
    Write-Host "Windows 个人配置构建完成：已注入本机凭据，产物不可上传或分享。"
  } else {
    Assert-NoLocalSecrets -Path $appSo -Secrets $secrets -Label 'Windows 公开构建产物'
    Remove-Item -LiteralPath (Join-Path $outputDir '.personal_build') -Force -ErrorAction SilentlyContinue
    Set-Content -LiteralPath (Join-Path $outputDir '.public_build_ok') -Value 'public' -Encoding ASCII
    Write-Host "Windows 公开构建完成：未注入本地凭据，可打包分发。"
  }
} finally {
  Pop-Location
}
