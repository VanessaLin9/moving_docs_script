<# 
  controller.ps1
  批次呼叫 worker（可自由更換成 worker.ps1 / photo_worker.ps1），逐一處理 SourceRoot 下的子資料夾。

  範例：
  .\controller.ps1 `
    -SourceRoot "D:\Photos" `
    -DestRoot   "H:\Backup\Photos" `
    -LogsDir    "C:\_migration_logs\photos" `
    -Checkpoint "C:\_migration_logs\completed.csv" `
    -MasterLog  "C:\_migration_logs\master.log" `
    -WorkerPath ".\photo_worker.ps1" `
    -WorkerExtraArgs @('-ArchiveType','zip','-CompressionLevel','0','-ExtractAtDest')

#>

param(
  [Parameter(Mandatory=$true)]
  [string]$SourceRoot,                         # 來源根資料夾：內含多個要處理的子資料夾

  [Parameter(Mandatory=$true)]
  [string]$DestRoot,                           # 目的根資料夾：每個子資料夾對應一個目的地子路徑

  [string]$ListFile = "",                      # （可選）每行一個子資料夾名稱；空白則自動掃描 SourceRoot 的第一層目錄

  [string]$Checkpoint = "C:\_migration_logs\completed.csv",   # 續跑清單
  [string]$LogsDir    = "C:\_migration_logs\projects",        # 每個專案的 log 所在資料夾
  [string]$MasterLog  = "C:\_migration_logs\master.log",      # 總覽 log

  [string]$WorkerPath = "",                    # 要呼叫的 worker（預設抓與本檔同資料夾的 worker.ps1）

  [string[]]$WorkerExtraArgs = @()             # 傳給 worker 的額外參數（字串陣列，安全處理空白/引號）
)

# ---------------- 初始設定 ----------------
$ErrorActionPreference = "Stop"

# 準備目錄與檔案
$checkpointDir = Split-Path -Parent $Checkpoint
if (-not [string]::IsNullOrWhiteSpace($checkpointDir) -and -not (Test-Path $checkpointDir)) {
  New-Item -ItemType Directory -Force -Path $checkpointDir | Out-Null
}
if (-not (Test-Path $LogsDir)) {
  New-Item -ItemType Directory -Force -Path $LogsDir | Out-Null
}
if (-not (Test-Path $MasterLog)) {
  New-Item -ItemType File -Force -Path $MasterLog | Out-Null
}

# Worker 預設位置
if (-not $WorkerPath -or -not (Test-Path -LiteralPath $WorkerPath)) {
  $here = Split-Path -Parent $MyInvocation.MyCommand.Path
  $WorkerPath = Join-Path $here "worker.ps1"
}
if (-not (Test-Path -LiteralPath $WorkerPath)) {
  Write-Host "找不到 worker：$WorkerPath" -ForegroundColor Red
  exit 99
}

# 檢查來源根
if (-not (Test-Path -LiteralPath $SourceRoot)) {
  Write-Host "來源根目錄不存在：$SourceRoot" -ForegroundColor Red
  exit 98
}

# 建立 checkpoint 標頭
if (-not (Test-Path -LiteralPath $Checkpoint) -or (Get-Item $Checkpoint).Length -eq 0) {
  "Project,Status,When,WorkerExit,Note" | Out-File -FilePath $Checkpoint -Encoding utf8
}

# 讀取已完成狀態（取每個 Project 的最後一筆）
$completedMap = @{}
if (Test-Path -LiteralPath $Checkpoint) {
  $rows = Import-Csv -Path $Checkpoint
  foreach ($g in $rows | Group-Object Project) {
    $last = $g.Group | Select-Object -Last 1
    $completedMap[$g.Name] = $last
  }
}

# 取得要處理的清單
$list = @()
if ($ListFile -and (Test-Path -LiteralPath $ListFile)) {
  $list = Get-Content -LiteralPath $ListFile |
          Where-Object { $_ -and $_.Trim().Length -gt 0 -and -not $_.Trim().StartsWith('#') } |
          ForEach-Object { $_.Trim() }
} else {
  $list = Get-ChildItem -LiteralPath $SourceRoot -Directory | Select-Object -ExpandProperty Name
}

if ($list.Count -eq 0) {
  Write-Host "沒有可搬的子資料夾。" -ForegroundColor Yellow
  exit 0
}

# ---------------- 主流程 ----------------
$done = 0; $skip = 0; $fail = 0
$summary = [System.Collections.Generic.List[string]]::new()
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

# 記錄本次設定
$startBanner = ("[{0}] Start batch | SourceRoot={1} | DestRoot={2} | Worker={3}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $SourceRoot, $DestRoot, $WorkerPath)
$startBanner | Add-Content -Path $MasterLog -Encoding utf8
if ($ListFile) { ("[{0}] ListFile={1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $ListFile) | Add-Content -Path $MasterLog -Encoding utf8 }
if ($WorkerExtraArgs.Count -gt 0) { ("[{0}] WorkerExtraArgs={1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), ($WorkerExtraArgs -join ' ')) | Add-Content -Path $MasterLog -Encoding utf8 }

foreach ($proj in $list) {
  $src = Join-Path $SourceRoot $proj
  $dst = Join-Path $DestRoot $proj
  $projLog = Join-Path $LogsDir ($proj + ".log")

  # 若已完成（Done/Skip），則跳過；Fail 允許重跑
  if ($completedMap.ContainsKey($proj)) {
    $last = $completedMap[$proj]
    if ($last.Status -in @("Done","Skip")) {
      $msg = "[SKIP:checkpoint] $proj 已於 $($last.When) 狀態=$($last.Status) Exit=$($last.WorkerExit)"
      $summary.Add($msg)
      $msg | Add-Content -Path $MasterLog -Encoding utf8
      continue
    }
  }

  Write-Host ">> 開始處理：$proj" -ForegroundColor Cyan
  $projStart = Get-Date

  # 準備 worker 引數（陣列，避免空白/引號問題）
  $args = @(
    "-NoProfile","-ExecutionPolicy","Bypass",
    "-File",$WorkerPath,
    "-Source",$src,"-Dest",$dst,"-Log",$projLog
  ) + $WorkerExtraArgs

  $now = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  ("[{0}] Invoke worker: powershell.exe {1}" -f $now, ($args -join ' ')) | Add-Content -Path $MasterLog -Encoding utf8

  # 呼叫 worker
  $p = Start-Process -FilePath "powershell.exe" -ArgumentList $args -Wait -NoNewWindow -PassThru
  $exit = $p.ExitCode

  # 依退出碼決定狀態
  $status = "Fail"; $note = ""
  switch ($exit) {
    0  { $status = "Done"; $done++ ; $note = "OK or identical" }
    10 { $status = "Skip"; $skip++ ; $note = "Source missing/empty" }
    2  { $status = "Fail"; $fail++ ; $note = "Post-copy/verify error" }
    3  { $status = "Fail"; $fail++ ; $note = "Copy/size mismatch or dest test failed" }
    4  { $status = "Fail"; $fail++ ; $note = "Quarantine move failed" }
    default { $status = "Fail"; $fail++ ; $note = "Worker exit $exit" }
  }

  # 寫入 checkpoint & master
  $now = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  "$proj,$status,$now,$exit,""$note""" | Add-Content -Path $Checkpoint -Encoding utf8
  ("[{0}] {1} => Status={2} Exit={3} Note={4}" -f $now,$proj,$status,$exit,$note) | Add-Content -Path $MasterLog -Encoding utf8

  $elapsed = (Get-Date) - $projStart
  Write-Host ("<< 結束：{0}（耗時 {1:mm\:ss}）狀態={2}" -f $proj,$elapsed,$status) -ForegroundColor Gray
}

$stopwatch.Stop()
$footer = "=== 完成：全部 {0}，Done={1} Skip={2} Fail={3}，總耗時 {4:hh\:mm\:ss} ===" -f $list.Count,$done,$skip,$fail,$stopwatch.Elapsed
$footer | Add-Content -Path $MasterLog -Encoding utf8
Write-Host $footer -ForegroundColor Green
