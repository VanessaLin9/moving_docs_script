param(
  [Parameter(Mandatory = $true)]
  [string]$Source,                       
  [Parameter(Mandatory = $true)]
  [string]$Dest,                         
  [Parameter(Mandatory = $true)]
  [string]$Log,

  [string]$SevenZipPath = "C:\Program Files\7-Zip\7z.exe",
  [ValidateSet("7z","zip")]
  [string]$ArchiveType = "zip",
  [ValidateSet("0","1","3","5","7","9")]
  [string]$CompressionLevel = "0",
  [string]$SplitSize = "",
  [string[]]$Exclude = @("Thumbs.db",".DS_Store",".Spotlight-V100\*",".Trashes\*","*.lrdata\*"),
  [switch]$MakeSHA256,
  [switch]$DeleteSourceOnSuccess,
  [string]$QuarantineRoot = "C:\_migration_logs\_quarantine",

  [switch]$ExtractAtDest,
  [ValidateSet("safe","overwrite")]
  [string]$ExtractMode = "safe",
  [switch]$DeleteArchivesAfterExtract
)

$ErrorActionPreference = "Stop"

function Note([string]$msg) {
  $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  $line = "[{0}] {1}" -f $ts, $msg
  $line | Add-Content -Path $Log -Encoding utf8
  Write-Host $line
}
function Require-Tool([string]$path) { if (-not (Test-Path -LiteralPath $path)) { throw "找不到 7-Zip：$path" } }

# 準備 Log
$logDir = Split-Path -Path $Log -Parent
if ([string]::IsNullOrWhiteSpace($logDir)) { $logDir = (Get-Location).Path }
$looksLikeRoot = $logDir -match '^[A-Za-z]:\\$'
if (-not $looksLikeRoot -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
if (-not (Test-Path -LiteralPath $Log)) { New-Item -ItemType File -Force -Path $Log | Out-Null }

# 檢查
if (-not (Test-Path -LiteralPath $Source)) { Note "來源不存在：$Source → 跳過"; exit 10 }
Require-Tool $SevenZipPath
if (-not (Test-Path -LiteralPath $Dest)) { New-Item -ItemType Directory -Force -Path $Dest | Out-Null }

# 路徑與檔名
$projectName   = Split-Path $Source -Leaf
if ($ArchiveType -eq 'zip') { $ext = 'zip' } else { $ext = '7z' }
$archiveName   = "$projectName.$ext"
$srcArchiveDir = Split-Path $Source -Parent
$srcArchive    = Join-Path $srcArchiveDir $archiveName
$dstArchive    = Join-Path $Dest $archiveName

# 避免覆蓋
if (Test-Path -LiteralPath $srcArchive) { $ts = Get-Date -Format "yyyyMMdd_HHmmss"; $srcArchive = Join-Path $srcArchiveDir ($projectName + "_$ts.$ext") }
if (Test-Path -LiteralPath $dstArchive) { $ts = Get-Date -Format "yyyyMMdd_HHmmss"; $dstArchive = Join-Path $Dest ($projectName + "_$ts.$ext") }

# 排除/切片參數
$excludeArgs = @(); foreach ($pat in $Exclude) { $excludeArgs += @('-x!' + $pat) }
$splitArgs   = @(); if ($SplitSize -and $SplitSize.Trim().Length -gt 0) { $splitArgs = @("-v$SplitSize") }

# 1) 壓縮
Note "開始壓縮：$Source → $srcArchive (type=$ArchiveType, mx=$CompressionLevel, split=$SplitSize)"
$startZip = Get-Date

if ($ArchiveType -eq 'zip') {
  $fmt    = 'zip'
  $zipArgs = @('a', "-t$fmt", "-mx=$CompressionLevel", '-mm=Copy', '-mmt=on') + `
            $splitArgs + @($srcArchive, '.') + $excludeArgs
} else {
  $fmt    = '7z'
  $zipArgs = @('a', "-t$fmt", "-mx=$CompressionLevel", '-mmt=on', '-ms=off') + `
            $splitArgs + @($srcArchive, '.') + $excludeArgs
}

$zp = Start-Process -FilePath $SevenZipPath -ArgumentList $zipArgs -WorkingDirectory $Source -Wait -NoNewWindow -PassThru
$zipExit = $zp.ExitCode
Note "壓縮結束，Exit=$zipExit，耗時：$((Get-Date)-$startZip)"
if ($zipExit -ne 0) { Note "壓縮失敗"; exit 2 }

# 定義測試與複製的基準檔
$baseForTestCopy     = $srcArchive
$baseForTestCopyDest = $dstArchive
if ($SplitSize) {
  if ($ArchiveType -eq 'zip') {
    if (Test-Path ($srcArchive + '.001')) {
      $baseForTestCopy     = $srcArchive + '.001'
      $baseForTestCopyDest = $dstArchive + '.001'
    }
  } else {
    $baseForTestCopy     = $srcArchive + '.001'
    $baseForTestCopyDest = $dstArchive + '.001'
  }
}

# （可選）來源端 SHA
if ($MakeSHA256) {
  Note "計算來源端 SHA-256..."
  $srcHash = (Get-FileHash -LiteralPath $baseForTestCopy -Algorithm SHA256).Hash
  Note "來源端 SHA-256: $srcHash"
}

# 2) 測試（來源端）
Note "測試壓縮檔（來源端）：$baseForTestCopy"
$tp = Start-Process -FilePath $SevenZipPath -ArgumentList @('t', $baseForTestCopy) -Wait -NoNewWindow -PassThru
$testExit1 = $tp.ExitCode
Note "來源端測試 Exit=$testExit1"
if ($testExit1 -ne 0) { Note "來源端測試失敗"; exit 2 }

# 3) 複製
Note "開始複製壓縮檔至目的地：$baseForTestCopyDest"
$Robo = Join-Path $env:SystemRoot "System32\robocopy.exe"

if ($SplitSize) {
  $pattern = "$archiveName.*"
  $rcArgs = @(
    (Split-Path $srcArchive),
    $Dest,
    $pattern,
    '/Z','/R:2','/W:5','/NP','/NFL','/NDL','/TEE',
    ('/LOG+:"{0}"' -f $Log)
  )
  Note ("Robocopy cmd: `"{0}`" {1}" -f $Robo, ($rcArgs -join ' '))
  $rp = Start-Process -FilePath $Robo -ArgumentList $rcArgs -Wait -NoNewWindow -PassThru
  $rcExit = $rp.ExitCode
  Note "Robocopy Exit=$rcExit"

  if (-not (Test-Path -LiteralPath $baseForTestCopyDest)) { Note "複製後第一片不存在：$baseForTestCopyDest"; exit 3 }
} else {
  $rcArgs = @(
    (Split-Path $baseForTestCopy),
    $Dest,
    (Split-Path $baseForTestCopy -Leaf),
    '/Z','/R:2','/W:5','/NP','/NFL','/NDL','/TEE',
    ('/LOG+:"{0}"' -f $Log)
  )
  Note ("Robocopy cmd: `"{0}`" {1}" -f $Robo, ($rcArgs -join ' '))
  $rp = Start-Process -FilePath $Robo -ArgumentList $rcArgs -Wait -NoNewWindow -PassThru
  $rcExit = $rp.ExitCode
  Note "Robocopy Exit=$rcExit"

  if (-not (Test-Path -LiteralPath $baseForTestCopyDest)) { Note "複製後目標檔不存在：$baseForTestCopyDest"; exit 3 }
  $srcLen = (Get-Item -LiteralPath $baseForTestCopy).Length
  $dstLen = (Get-Item -LiteralPath $baseForTestCopyDest).Length
  if ($rcExit -ge 8 -or $srcLen -ne $dstLen) {
    Note "複製檢查失敗：Exit=$rcExit，大小 src=$srcLen / dst=$dstLen"; exit 3
  }
}

# 4) 測試（目的端）
Note "測試壓縮檔（目的端）：$baseForTestCopyDest"
$tp2 = Start-Process -FilePath $SevenZipPath -ArgumentList @('t', $baseForTestCopyDest) -Wait -NoNewWindow -PassThru
$testExit2 = $tp2.ExitCode
Note "目的端測試 Exit=$testExit2"
if ($testExit2 -ne 0) { Note "目的端測試失敗"; exit 3 }

# （可選）比對 SHA
if ($MakeSHA256) {
  Note "計算目的端 SHA-256..."
  $dstHash = (Get-FileHash -LiteralPath $baseForTestCopyDest -Algorithm SHA256).Hash
  Note "目的端 SHA-256: $dstHash"
  if ($dstHash -ne $srcHash) { Note "SHA-256 不一致！"; exit 3 } else { Note "SHA-256 一致。" }
}

# 4.5) 解壓
if ($ExtractAtDest) {
  $destExtractDir = Join-Path $Dest $projectName
  if (Test-Path -LiteralPath $destExtractDir) {
    if ($ExtractMode -eq 'overwrite') {
      Note "ExtractMode=overwrite：將覆蓋現有目錄：$destExtractDir"
    } else {
      $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
      $destExtractDir = Join-Path $Dest ($projectName + "_" + $stamp)
      Note "ExtractMode=safe：目標已存在，改解到：$destExtractDir"
    }
  }
  New-Item -ItemType Directory -Force -Path $destExtractDir | Out-Null

  $archiveToExtract = $baseForTestCopyDest
  $extractArgs = @('x', $archiveToExtract, "-o$destExtractDir")
  if ($ExtractMode -eq 'overwrite') { $extractArgs += @('-y') }
  Note ("開始解壓到：{0}" -f $destExtractDir)
  $xp = Start-Process -FilePath $SevenZipPath -ArgumentList $extractArgs -Wait -NoNewWindow -PassThru
  $xExit = $xp.ExitCode
  Note "解壓 Exit=$xExit"
  if ($xExit -ne 0) { Note "解壓失敗"; exit 3 }

  if ($DeleteArchivesAfterExtract) {
    try {
      Note "解壓成功，清理目的地壓縮檔…"
      if ($SplitSize) {
        $base = [System.IO.Path]::GetFileName($archiveName)
        Get-ChildItem -LiteralPath $Dest -Filter "$base.*" | Remove-Item -Force -ErrorAction SilentlyContinue
      } else {
        Remove-Item -LiteralPath (Join-Path $Dest $archiveName) -Force -ErrorAction SilentlyContinue
      }
      Note "壓縮檔已清理。"
    } catch {
      Note "清理壓縮檔失敗：$($_.Exception.Message)"
    }
  }
}

# 5) 軟刪除（可選）
if ($DeleteSourceOnSuccess) {
  try {
    New-Item -ItemType Directory -Force -Path $QuarantineRoot | Out-Null
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $qPath = Join-Path $QuarantineRoot ($projectName + "_" + $stamp)
    Note "搬移來源專案到隔離區：$Source → $qPath"
    Get-ChildItem -LiteralPath $Source -Recurse -Force | ForEach-Object { try { attrib -r -s -h $_.FullName 2>$null } catch {} }
    Move-Item -LiteralPath $Source -Destination $qPath -Force
    Note "已移至隔離區（請觀察一段時間後再手動刪除）"
  } catch {
    Note "移動到隔離區失敗：$($_.Exception.Message)"; exit 4
  }
} else {
  Note "※ 未啟用 -DeleteSourceOnSuccess，保留來源資料夾。"
}

Note "全部流程成功完成。"
exit 0
