<center>

# BackupFolder — Dev-Grade, Versioned Backups for Windows

A polished, production-ready PowerShell utility that creates fast, versioned 7‑Zip backups of any folder
Rich output, smart exclusions, and bulletproof handling of special characters and emoji paths.

![Windows + PowerShell](https://img.shields.io/badge/Windows-PowerShell-5391FE?logo=powershell&logoColor=white) ![Compression](https://img.shields.io/badge/Compression-7--Zip-3B5998) ![Emoji Paths](https://img.shields.io/badge/Emoji%20Paths-Supported-ff69b4) ![DX Focus](https://img.shields.io/badge/Developer%20Experience-First-brightgreen)

</center>

---

Sample visuals:
  
  ![Console Output — Initialization and Flow](assets/example_01.png)
> ...

  ![Console Output — Rich Sections and Stats](assets/example_02.png)

- Listings view (by date/size):
  
  ![Backups Listings — Compare versions by time and size](assets/listings_01.png)

---

## Why this project?

Reliably backing up real-world dev folders on Windows is tricky: you need fast scans, readable logs, safe compression, and robust handling of weird paths (yes, including emoji). BackupFolder solves this with:

- Clean, sectioned console output designed for humans
- Strict, formatted errors with actionable context
- Fast scanning with parallel workers
- A deterministic file list passed to 7‑Zip (`-i@`) so special characters are handled correctly
- Smart size checks and skip options when archives get big
- Centralized exclusion patterns for common dev artifacts

In short: practical engineering focused on reliability, performance, and day‑to‑day usability.

---

## Highlights

- Versioned archives: `!backups\vX.Y.Z.zip` created alongside your project
- Emoji/special character paths: always backed up correctly (deterministic file list)
- Fast scanning: optimized directory walk with parallel jobs
- Readable output by default; enable `-DebugMode` for deep diagnostics
- Smart size warnings and optional “skip large files” flow
- Disk space safety check with a 10% buffer
- Batch and PowerShell entry points for convenience

—

### Everyday Workflow (Private, Fast, and Simple)

- Create local backups without using GitHub — perfect for small projects and private work.
- Versioned archives let you “rename by version” (e.g., `v0.3.15.zip`) so you always know where you were.
- Quick review by size and date: Windows Explorer makes it trivial to sort your `!backups` by modified time; the console shows total backup size and stats.
- Skip large files: when archives get big, opt‑in to skipping files over a threshold to finish faster.
- Full preview: see the complete list of files and folders selected for backup directly in the console output.

---

## What you'll appreciate

- User‑centric output: Human‑readable sections (Initialization, Active Exclusions, Files/Folders selected, Backup Statistics)
- Defensive engineering: consistent `Write-FormattedError` with title/message/details and line references
- Robust path handling: always uses a deterministic file list (`-i@`) for 7‑Zip so special characters and emoji paths are safe
- Practical performance: single visible fast scan reused later, parallel jobs, and verbosity tuning
- Strong DX: batch wrappers, helper script to auto-pick the latest version, clear switches for behavior
- Maintainability: centralized exclusion rules; de‑duplicated and sorted file lists for stable output

---

## Quick Start

1) Prerequisites
- Windows with PowerShell
- 7‑Zip installed (configure path via `-SevenZipExe` if needed)

2) Run from PowerShell

```powershell
# From the folder you want to back up
./BackupFolder.ps1 -SourceDir (Get-Location).Path -BackupDir "!backups"

# Minimal: let the script default SourceDir to the current directory
./BackupFolder.ps1
```

3) Or use the batch wrapper (convenience)

```bat
REM Run in the folder you want to back up
.".BackupFolder.bat"
```

4) “Mobile” entry point to back up the current directory from anywhere

```bat
REM This finds the latest versioned PowerShell script and backs up the current folder
mobile_script.bat
```

---

## Usage Cheatsheet

```powershell
# Explicit source and backup directories
./BackupFolder.ps1 -SourceDir "C:\path\to\project" -BackupDir "C:\path\to\project\!backups"

# Enable fast scanning optimizations
./BackupFolder.ps1 -FastScan

# Show deeper diagnostics (7‑Zip command, first list entries, etc.)
./BackupFolder.ps1 -DebugMode

# Use a custom 7‑Zip path (if not installed in the default location)
./BackupFolder.ps1 -SevenZipExe "C:\Utilities\7-Zip\7z.exe"

# Adjust the parallelism of the scanner
./BackupFolder.ps1 -ParallelJobs 8

# Change size warning / skip thresholds
./BackupFolder.ps1 -SizeWarningMB 100 -SkipFileSizeMB 10
```

---

## Two Deployment Modes (Centralized Script + Per‑Project Controls)

1) Standard: Keep `BackupFolder.ps1` in the repo and run it directly (or via `.BackupFolder.bat`).

2) Centralized: House a single, canonical `BackupFolder.ps1` in a rooted folder (e.g., `C:\Scripts\Backup_Whole_Directories`). Then copy a tiny batch wrapper into each project. The batch wrapper:
- Calls the centralized PowerShell script
- Uses the current directory it’s placed in as the SourceDir (no re‑editing the one true PS1 logic)
- Lets each project define custom exclusions in the BAT without modifying the shared PS1

Result: you get one source of logic with per‑project controls, no duplication.

---

## Architecture at a glance

- BackupFolder.ps1
  - Parameters include `SourceDir`, `BackupDir`, `SevenZipExe`, `FastScan`, `ParallelJobs`, `SizeWarningMB`, `SkipFileSizeMB`, `DebugMode`
  - Centralized exclusion configuration for common dev folders and noisy artifacts
  - Writes a deterministic, de‑duplicated file list (UTF‑8, no BOM) and passes it to 7‑Zip via `-i@` for safe compression
  - Clear, packaged sections and formatted errors for all critical operations

- FindLatestBackupScript.ps1
  - Scans for `BackupFolder-v*.ps1`, parses semantic versions, and returns the latest script path

- .BackupFolder.bat and mobile_script.bat
  - Simple, friendly entry points to launch the PowerShell script from the current directory
  - Centralized setup supported: batch wrappers can live inside each project and call a rooted PS1 without changes to core logic

---

## Exclusions (curated for dev workflows)

Examples include:
- Folders: `venv`, `.venv`, `env`, `.env`, `node_modules`, `.git`, `dist`, `build`, `__pycache__`, `!backups`, `.next`, `.smart-env`
- Files/patterns: `.DS_Store`, `Thumbs.db`, `*.lock`, `*.log`, `*.tmp`, `*.temp`

These live in a centralized configuration so your backups stay clean by default and are easy to adjust.

---

## Roadmap & Ideas

- Percentages/filesize columns in the file preview (see `TO_DO.md` mockup)
- Optional removal of “Folders Selected for Backup” section if the file preview is sufficiently informative
- Utility script for scheduled backups via Windows Task Scheduler
- Split large script into helper modules for maintainability (see refactor plan)

---

## Contributing

This utility emphasizes safety and clarity. If you contribute:
- Use `Write-FormattedError` for all errors
- Keep console output readable; reserve deep details for `-DebugMode`
- Update README.md and logs under `logs/ai_sessions/` describing changes and reasoning

---

## License

Choose a license that best fits your needs (MIT/BSD/Apache). If this goes public, add a LICENSE file and reference it here.

---

## Credits

- Built with PowerShell and 7‑Zip
- Inspired by real‑world Windows dev workflows and the need for reliable, emoji‑safe backups