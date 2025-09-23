## 📦 File Migration Scripts / 檔案搬家腳本

這組工具可以讓你在 Windows 系統 下，安全、可續跑地將大量專案資料夾或相片影音檔案搬到另一顆硬碟。
適合 冷備份、舊電腦 USB2.0 硬碟轉移、或需要 長時間搬運且避免中斷 的場景。

These scripts help you safely and resumably migrate large project folders or photo/video collections to another disk under Windows system.
They are designed for cold backups, old PC with USB2.0 external drives, or scenarios where long copy jobs may get interrupted.

---

### 💻 使用環境 / Environment

作業系統 (OS): Windows 10 / 11 (64-bit)

必須安裝 (Required): 7-Zip
 （安裝後確保 C:\Program Files\7-Zip\7z.exe 存在）

執行模式 (Execution Mode):

PowerShell 必須以 系統管理員模式 (Run as Administrator) 開啟

允許執行腳本：
```powerShell
Set-ExecutionPolicy RemoteSigned -Scope CurrentUser
```

硬體建議 (Hardware Suggestion):

舊電腦 + USB2.0：建議壓縮等級設為 0，確保速度與穩定性

新電腦 + USB3.0/SSD：可調高壓縮等級節省空間

### 📂 結構 / Structure

```bash
/copy-scripts
  ├─ controller.ps1       # 控制整體流程 / Master controller
  ├─ worker.ps1           # 搬程式碼專案用 / For source code projects
  └─ photo_worker.ps1     # 搬照片影音用 / For photos & videos
```
✨ 功能 / Features

✅ 單一資料夾逐一搬家：避免一次性錯誤
Migrate one folder at a time to reduce failure risk

✅ 壓縮再複製：減少 I/O，保證完整性
Compress before copying to reduce I/O and ensure integrity

✅ 多重驗證：檔案大小、7-Zip 測試、可選 SHA-256 校驗
Multi-level verification: file size, 7-Zip test, optional SHA-256

✅ 可續跑 (Checkpoint)：中斷後下次自動接續
Resume from last checkpoint after interruption

✅ 隔離刪除：可選將來源移到隔離區而不是直接刪除
Optionally move source to quarantine instead of immediate deletion

✅ 支援多種 Worker：可依檔案類型切換不同 Worker
Support multiple workers for different file types

### 🚀 使用方法 / Usage
1. 搬程式碼專案 / Source Code Projects
```powerShell
.\controller.ps1 `
  -SourceRoot "E:\Projects" `
  -DestRoot   "F:\Projects" `
  -LogsDir    "C:\_migration_logs\projects" `
  -Checkpoint "C:\_migration_logs\completed.csv" `
  -WorkerPath ".\worker.ps1"
```
2. 搬照片或影片（目的地自動解壓）

Photos / Videos (auto extract at destination)
```powershell
.\controller.ps1 `
  -SourceRoot "D:\Photos" `
  -DestRoot   "H:\Backup\Photos" `
  -LogsDir    "C:\_migration_logs\photos" `
  -Checkpoint "C:\_migration_logs\photos_completed.csv" `
  -WorkerPath ".\photo_worker.ps1" `
  -WorkerExtraArgs @('-ArchiveType','zip','-CompressionLevel','0','-ExtractAtDest')
```
### 📝 主要參數 / Key Parameters

Controller

- SourceRoot：來源根目錄 / Source root folder

- DestRoot：目的根目錄 / Destination root folder

- ListFile：指定要搬的資料夾清單 / List file for projects

- Checkpoint：續跑紀錄檔 (CSV) / Resume checkpoint (CSV)

- LogsDir：個別 Log 存放目錄 / Per-project logs directory

- MasterLog：總 Log 檔 / Master log file

- WorkerPath：要使用的 worker 腳本 / Worker script path

- WorkerExtraArgs：傳給 worker 的額外參數 / Extra args for worker

Worker

- Source：來源資料夾 / Source folder

- Dest：目的資料夾 / Destination folder

- Log：Log 檔路徑 / Log file path

- CompressionLevel：壓縮等級（0最快）/ Compression level (0 fastest)

- MakeSHA256：啟用 SHA-256 校驗 / Enable SHA-256 check

- DeleteSourceOnSuccess：成功後移動來源到隔離區 / Move source to quarantine on success

### 📊 狀態碼 / Status Codes

Done：完成 / Completed

Skip：已存在或來源遺失 / Skipped (exists/missing)

Fail：錯誤或驗證失敗 / Failed (error/verification mismatch)

⚠️ 注意事項 / Notes

- 7-Zip 必須安裝，否則壓縮無法執行
7-Zip must be installed, otherwise compression will fail

- 第一次建議先跑小資料夾測試，確認 log 與流程正常
Run a small test folder first to verify logs and flow

- 保留來源資料夾一段時間再刪除，避免誤刪
Keep source for a while before deleting