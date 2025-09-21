param(
  [Parameter(Mandatory = $true)]
  [string]$Source,                   # 來源專案資料夾 (E:\Projects\ProjA)
  [Parameter(Mandatory = $true)]
  [string]$Dest,                     # 目的根目錄 (F:\Projects)；壓縮檔會放在 F:\Projects\ProjA.7z
  [Parameter(Mandatory = $true)]
  [string]$Log,                      # 專案 log (C:\_migration_logs\projects\ProjA.log)

  [string]$SevenZipPath = "C:\Program Files\7-Zip\7z.exe",
  [ValidateSet("0", "1", "3", "5", "7", "9")]
  [string]$CompressionLevel = "0",   # 0=存儲最快最穩；1=快速；越高越吃 CPU
  [switch]$MakeSHA256,               # 產生並比對 SHA-256（可選）
  [switch]$DeleteSourceOnSuccess,    # 成功後移到隔離區（軟刪除）
  [string]$QuarantineRoot = "C:\_migration_logs\_quarantine"  # 隔離區
)

$ErrorActionPreference = "Stop"

function Note([string]$msg) {
  $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  $line = "[{0}] {1}" -f $ts, $msg
  $line | Add-Content -Path $Log -Encoding utf8
  Write-Host $line
}

function Require-Tool([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { throw "找不到 7-Zip：$path" }
}

function Long([string]$p) {
  if ($p -match '^[\\]{2}\?\\') { return $p }
  if ($p -match '^[\\]{2}') { return "\\?\UNC\" + $p.TrimStart('\') }
  return "\\?\" + $p
}

# --- 準備 log 目錄/檔案（允許 -Log 是資料夾或完整檔名） ---
$projectName = Split-Path $Source -Leaf

# 如果 -Log 指到已存在的資料夾 → 在裡面自動生成檔名
if ((Test-Path -LiteralPath $Log) -and (Get-Item -LiteralPath $Log).PSIsContainer) {
  $logDir = $Log
  $Log = Join-Path $logDir ("{0}_{1}.log" -f $projectName, (Get-Date -Format 'yyyyMMdd_HHmmss'))
}
else {
  # 沒有副檔名，視為資料夾
  if ([string]::IsNullOrWhiteSpace([System.IO.Path]::GetExtension($Log))) {
    $logDir = $Log
    $Log    = Join-Path $logDir ("{0}_{1}.log" -f $projectName, (Get-Date -Format 'yyyyMMdd_HHmmss'))
  }
  else {
    $logDir = Split-Path -Path $Log -Parent
    if ([string]::IsNullOrWhiteSpace($logDir)) { $logDir = (Get-Location).Path }
  }
}

# 建立目錄與檔案（避開磁碟根目錄新建）
$looksLikeRoot = $logDir -match '^[A-Za-z]:\\$'
if (-not $looksLikeRoot -and -not (Test-Path -LiteralPath $logDir)) {
  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
}
if (-not (Test-Path -LiteralPath $Log)) {
  New-Item -ItemType File -Force -Path $Log | Out-Null
}

# 路徑
$projectName   = Split-Path $Source -Leaf
$archiveName   = "$projectName.7z"
$srcArchiveDir = Split-Path $Source -Parent
$dstArchive    = Join-Path $Dest $archiveName
$srcArchive    = Join-Path $srcArchiveDir $archiveName   # 先放來源同層，減少跨碟 I/O

# 避免覆蓋同名壓縮檔
if (Test-Path -LiteralPath $srcArchive) {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  $srcArchive = Join-Path $srcArchiveDir ($projectName + "_$ts.7z")
}
if (Test-Path -LiteralPath $dstArchive) {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  $dstArchive = Join-Path $Dest ($projectName + "_$ts.7z")
}

# 1) 壓縮（以來源為工作目錄，用 '.' 打包整個資料夾）
Note "開始壓縮：$Source → $srcArchive (mx=$CompressionLevel)"
$startZip = Get-Date
$zipArgs = @('a','-t7z',"-mx=$CompressionLevel",'-mmt=on', $srcArchive, '.')
$zp = Start-Process -FilePath $SevenZipPath -ArgumentList $zipArgs -WorkingDirectory $Source -Wait -NoNewWindow -PassThru
$zipExit = $zp.ExitCode
Note "壓縮結束，Exit=$zipExit，耗時：$((Get-Date)-$startZip)"
if ($zipExit -ne 0) { Note "壓縮失敗"; exit 2 }

# 可選：來源端 SHA-256
if ($MakeSHA256) {
  Note "計算來源端 SHA-256..."
  $srcHash = (Get-FileHash -LiteralPath $srcArchive -Algorithm SHA256).Hash
  Note "來源端 SHA-256: $srcHash"
}

# 2) 測試壓縮包（來源端）
Note "測試壓縮檔（來源端）：$srcArchive"
$tp = Start-Process -FilePath $SevenZipPath -ArgumentList @('t', $srcArchive) -Wait -NoNewWindow -PassThru
$testExit1 = $tp.ExitCode
Note "來源端測試 Exit=$testExit1"
if ($testExit1 -ne 0) { Note "來源端測試失敗"; exit 2 }

# 3) 複製到目的地（單檔）
Note "開始複製壓縮檔至目的地：$dstArchive"
$rcArgs = @((Split-Path $srcArchive), $Dest, (Split-Path $srcArchive -Leaf), '/ZB','/R:2','/W:5','/NP','/NFL','/NDL','/TEE',"/LOG+:$Log")
$rp = Start-Process -FilePath "robocopy.exe" -ArgumentList $rcArgs -Wait -NoNewWindow -PassThru
$rcExit = $rp.ExitCode
Note "Robocopy Exit=$rcExit"
# robocopy 的 0~7 多半視為成功；我們再加檔案存在/大小一致的雙重檢查
if (-not (Test-Path -LiteralPath $dstArchive)) { Note "複製後目標檔不存在：$dstArchive"; exit 3 }
$srcLen = (Get-Item -LiteralPath $srcArchive).Length
$dstLen = (Get-Item -LiteralPath $dstArchive).Length
if ($rcExit -ge 8 -or $srcLen -ne $dstLen) {
  Note "複製檢查失敗：Exit=$rcExit，大小 src=$srcLen / dst=$dstLen"
  exit 3
}

# 4) 測試壓縮包（目的端）
Note "測試壓縮檔（目的端）：$dstArchive"
$tp2 = Start-Process -FilePath $SevenZipPath -ArgumentList @('t', $dstArchive) -Wait -NoNewWindow -PassThru
$testExit2 = $tp2.ExitCode
Note "目的端測試 Exit=$testExit2"
if ($testExit2 -ne 0) { Note "目的端測試失敗"; exit 3 }

# 可選：比對 SHA-256
if ($MakeSHA256) {
  Note "計算目的端 SHA-256..."
  $dstHash = (Get-FileHash -LiteralPath $dstArchive -Algorithm SHA256).Hash
  Note "目的端 SHA-256: $dstHash"
  if ($dstHash -ne $srcHash) {
    Note "SHA-256 不一致！"; exit 3
  } else {
    Note "SHA-256 一致。"
  }
}

# 5) 成功後（可選）移動來源資料夾到隔離區（軟刪除）
if ($DeleteSourceOnSuccess) {
  try {
    New-Item -ItemType Directory -Force -Path $QuarantineRoot | Out-Null
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $qPath = Join-Path $QuarantineRoot ($projectName + "_" + $stamp)
    Note "搬移來源專案到隔離區：$Source → $qPath"
    # 先移除唯讀/系統屬性，避免檔案被阻擋
    Get-ChildItem -LiteralPath $Source -Recurse -Force | ForEach-Object {
      try { attrib -r -s -h $_.FullName 2>$null } catch {}
    }
    Move-Item -LiteralPath $Source -Destination $qPath -Force
    Note "已移至隔離區（請觀察一段時間後再手動刪除）"
  } catch {
    Note "移動到隔離區失敗：$($_.Exception.Message)"
    exit 4
  }
} else {
  Note "※ 未啟用 -DeleteSourceOnSuccess，保留來源資料夾。"
}

Note "全部流程成功完成。"
exit 0
