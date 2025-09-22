param(
  [Parameter(Mandatory=$true)]
  [string]$SourceRoot,
  [Parameter(Mandatory=$true)]
  [string]$DestRoot,
  [string]$ListFile = "",
  [string]$Checkpoint = "C:\_migration_logs\completed.csv",
  [string]$LogsDir = "C:\_migration_logs\projects",
  [string]$MasterLog = "C:\_migration_logs\master.log",
  [string]$WorkerPath = ""      # 預設同資料夾的 worker.ps1
)

# ---------- 初始化 ----------
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path (Split-Path $Checkpoint) | Out-Null
New-Item -ItemType Directory -Force -Path $LogsDir | Out-Null
if (-not (Test-Path $MasterLog)) {
  New-Item -ItemType File -Force -Path $MasterLog | Out-Null
}

if (-not $WorkerPath -or -not (Test-Path $WorkerPath)) {
  $here = Split-Path -Parent $MyInvocation.MyCommand.Path
  $WorkerPath = Join-Path $here "worker.ps1"
}
if (-not (Test-Path $WorkerPath)) {
  Write-Host "找不到 worker.ps1：$WorkerPath" -ForegroundColor Red
  exit 99
}

# 寫 checkpoint 標頭（如不存在）
if (-not (Test-Path $Checkpoint) -or (Get-Item $Checkpoint).Length -eq 0) {
  "Project,Status,When,WorkerExit,Note" | Out-File -FilePath $Checkpoint -Encoding utf8
}

# 讀取已完成清單（只取最後一次紀錄）
$completedMap = @{}
if (Test-Path $Checkpoint) {
  $rows = Import-Csv -Path $Checkpoint
  foreach ($g in $rows | Group-Object Project) {
    $last = $g.Group | Select-Object -Last 1
    $completedMap[$g.Name] = $last
  }
}

# 取得要搬的專案清單
$list = @()
if ($ListFile -and (Test-Path $ListFile)) {
  $list = Get-Content -LiteralPath $ListFile |
          Where-Object { $_ -and $_.Trim().Length -gt 0 -and -not $_.Trim().StartsWith("#") } |
          ForEach-Object { $_.Trim() }
} else {
  if (-not (Test-Path $SourceRoot)) {
    Write-Host "來源根目錄不存在：$SourceRoot" -ForegroundColor Red
    exit 98
  }
  $list = Get-ChildItem -LiteralPath $SourceRoot -Directory | Select-Object -ExpandProperty Name
}

if ($list.Count -eq 0) {
  Write-Host "沒有可搬的專案資料夾。" -ForegroundColor Yellow
  exit 0
}

# ---------- 主迴圈 ----------
$summary = [System.Collections.Generic.List[string]]::new()
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$done = 0; $skip = 0; $fail = 0

foreach ($proj in $list) {
  $src = Join-Path $SourceRoot $proj
  $dst = Join-Path $DestRoot $proj
  $projLog = Join-Path $LogsDir ($proj + ".log")

  # 若已完成（狀態 Done 或 Skip），就跳過（失敗允許重試）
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
  $startTick = Get-Date

  # 呼叫 worker（把命令列寫進 master log 方便對照）
  $args = @("-NoProfile","-ExecutionPolicy","Bypass","-File",$WorkerPath,"-Source",$src,"-Dest",$dst,"-Log",$projLog)
  $now = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  ("[{0}] Invoke worker: powershell.exe {1}" -f $now, ($args -join ' ')) | Add-Content -Path $MasterLog -Encoding utf8

  $p = Start-Process -FilePath "powershell.exe" -ArgumentList $args -Wait -NoNewWindow -PassThru
  $exit = $p.ExitCode   # << 關鍵改這裡

  $status = "Fail"
  $note = ""
  switch ($exit) {
    0  { $status = "Done"; $done++ ; $note = "OK or identical" }
    10 { $status = "Skip"; $skip++ ; $note = "Source missing/empty" }
    2  { $status = "Fail"; $fail++ ; $note = "Post-copy verify difference" }
    default { $status = "Fail"; $fail++ ; $note = "Worker exit $exit" }
  }

  # 記錄 checkpoint & master log
  $now = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  "$proj,$status,$now,$exit,""$note""" | Add-Content -Path $Checkpoint -Encoding utf8
  $line = ("[{0}] {1} => Status={2} Exit={3} Note={4}" -f $now,$proj,$status,$exit,$note)
  $summary.Add($line)
  $line | Add-Content -Path $MasterLog -Encoding utf8

  $elapsed = (Get-Date) - $startTick
  Write-Host ("<< 結束：{0}（耗時 {1:mm\:ss}）狀態={2}" -f $proj,$elapsed,$status) -ForegroundColor Gray
}

$stopwatch.Stop()
$footer = "=== 完成：全部 {0}，Done={1} Skip={2} Fail={3}，總耗時 {4:hh\:mm\:ss} ===" -f $list.Count,$done,$skip,$fail,$stopwatch.Elapsed
$footer | Add-Content -Path $MasterLog -Encoding utf8
Write-Host $footer -ForegroundColor Green
