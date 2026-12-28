# 构建隔离辅助：个人配置构建（个人 Windows / APK）才注入 config\s3_build.json，
# 公开构建默认不注入；构建后扫描产物，防止把本机凭据误打进公开安装包。
# 只返回/输出配置键名，绝不回显任何凭据值。

$script:SecretKeyPattern = '(?i)(SECRET|PASSWORD|TOKEN|ACCESS_KEY|API_KEY|ACCOUNT)$'
$script:Latin1 = [System.Text.Encoding]::GetEncoding(28591)

function Get-LocalBuildSecrets {
  param([string]$DefineFile)
  $list = New-Object System.Collections.Generic.List[object]
  if (-not $DefineFile -or -not (Test-Path -LiteralPath $DefineFile)) {
    return $list
  }
  try {
    $json = Get-Content -Raw -LiteralPath $DefineFile | ConvertFrom-Json
  } catch {
    throw "无法解析构建配置文件：$DefineFile"
  }
  foreach ($prop in $json.PSObject.Properties) {
    if ($prop.Name -match $script:SecretKeyPattern -and $prop.Value -is [string]) {
      $value = $prop.Value.Trim()
      if ($value.Length -ge 6) {
        $list.Add([pscustomobject]@{ Name = $prop.Name; Value = $value })
      }
    }
  }
  return $list
}

function Test-StreamContainsSecrets {
  param(
    [System.IO.Stream]$Stream,
    [object[]]$Secrets
  )
  $entries = @($Secrets | Where-Object { $_ -and $_.Value })
  if ($entries.Count -eq 0) { return $null }
  $maxLen = ($entries | ForEach-Object { $_.Value.Length } | Measure-Object -Maximum).Maximum
  $carrySize = [Math]::Max(0, $maxLen - 1)
  $buffer = New-Object byte[] (1MB)
  $carry = New-Object byte[] 0
  while (($read = $Stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
    $total = $carry.Length + $read
    $combined = New-Object byte[] $total
    if ($carry.Length -gt 0) {
      [Array]::Copy($carry, 0, $combined, 0, $carry.Length)
    }
    [Array]::Copy($buffer, 0, $combined, $carry.Length, $read)
    $text = $script:Latin1.GetString($combined)
    foreach ($entry in $entries) {
      if ($text.IndexOf($entry.Value, [StringComparison]::Ordinal) -ge 0) {
        return $entry.Name
      }
    }
    if ($carrySize -eq 0) {
      $carry = New-Object byte[] 0
    } else {
      $keep = [Math]::Min($carrySize, $total)
      $carry = New-Object byte[] $keep
      [Array]::Copy($combined, $total - $keep, $carry, 0, $keep)
    }
  }
  return $null
}

function Find-SecretInFile {
  param(
    [string]$Path,
    [object[]]$Secrets
  )
  if (-not (Test-Path -LiteralPath $Path)) {
    throw "未找到构建产物：$Path"
  }
  if (-not $Secrets -or @($Secrets).Count -eq 0) { return $null }
  $stream = [System.IO.File]::OpenRead($Path)
  try {
    return Test-StreamContainsSecrets -Stream $stream -Secrets $Secrets
  } finally {
    $stream.Dispose()
  }
}

function Find-SecretInApk {
  param(
    [string]$Path,
    [object[]]$Secrets
  )
  if (-not (Test-Path -LiteralPath $Path)) {
    throw "未找到 APK 产物：$Path"
  }
  if (-not $Secrets -or @($Secrets).Count -eq 0) { return $null }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $entries = @($zip.Entries | Where-Object { $_.FullName -match '^lib/[^/]+/libapp\.so$' })
    if ($entries.Count -eq 0) {
      throw "APK 中未找到 libapp.so：$Path"
    }
    foreach ($entry in $entries) {
      $stream = $entry.Open()
      try {
        $hit = Test-StreamContainsSecrets -Stream $stream -Secrets $Secrets
      } finally {
        $stream.Dispose()
      }
      if ($hit) { return $hit }
    }
  } finally {
    $zip.Dispose()
  }
  return $null
}

function Assert-AllKeysPresent {
  param(
    [string]$Path,
    [string[]]$Keys,
    [object[]]$Secrets,
    [string]$Label,
    [switch]$Apk
  )
  foreach ($key in $Keys) {
    $target = @($Secrets | Where-Object { $_.Name -eq $key })
    if ($target.Count -eq 0) {
      throw "个人配置构建需要在 config\s3_build.json 中配置 $key。"
    }
    $hit = if ($Apk) {
      Find-SecretInApk -Path $Path -Secrets $target
    } else {
      Find-SecretInFile -Path $Path -Secrets $target
    }
    if ($hit -ne $key) {
      throw "$Label 中未找到编译期注入的 $key，请确认 --dart-define-from-file 已生效并重新构建。"
    }
  }
}

function Assert-NoLocalSecrets {
  param(
    [string]$Path,
    [object[]]$Secrets,
    [string]$Label,
    [switch]$Apk
  )
  $hit = if ($Apk) {
    Find-SecretInApk -Path $Path -Secrets $Secrets
  } else {
    Find-SecretInFile -Path $Path -Secrets $Secrets
  }
  if ($hit) {
    throw "$Label 中检测到本地构建凭据 $hit：当前产物可能仍是个人配置构建。请用公开模式重新构建，再打包或分发。"
  }
}
