# 生成公开 Windows 安装包：先以公开模式（不注入本机凭据）重新构建 Windows 产物，
# 校验产物中不含 config\s3_build.json 里的凭据，再调用 Inno Setup 6 编译安装包。
# 个人配置构建请勿打包分发；如需个人使用，直接运行 build_windows.ps1 -Personal。
param(
  [string]$Drive = 'W:',
  [string]$IsccPath = ''
)
$ErrorActionPreference = 'Stop'

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build_windows.ps1') -Drive $Drive
if ($LASTEXITCODE -ne 0) {
  throw "公开 Windows 构建失败，已停止生成安装包。"
}

if (-not $IsccPath) {
  $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
  if ($cmd) {
    $IsccPath = $cmd.Source
  } else {
    $candidates = @(
      "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
      "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    )
    $IsccPath = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  }
}
if (-not $IsccPath -or -not (Test-Path -LiteralPath $IsccPath)) {
  throw "未找到 Inno Setup 6（ISCC.exe），请安装后重试或用 -IsccPath 指定路径。"
}

& $IsccPath (Join-Path $PSScriptRoot 'windows_installer.iss')
if ($LASTEXITCODE -ne 0) {
  throw "ISCC failed with exit code $LASTEXITCODE"
}
Write-Host "Windows 公开安装包已生成到 dist/。"
