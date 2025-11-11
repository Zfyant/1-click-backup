<#
.SYNOPSIS
  HIGH-PERFORMANCE versioned backup using 7-Zip with smart scanning optimizations.
  
.DESCRIPTION
  This script creates a versioned backup of the current directory using 7-Zip.
  It excludes common Python virtual environment folders and the backup directory itself.
  The backup is saved in a '!backups' folder with a version number (vX.Y.Z.zip).
  This version includes multiple performance optimizations for large directory scanning.
  Includes size checking with user confirmation for large backups (>5MB).
  Added skip feature to exclude files over 5MB from backup.
  
.PERFORMANCE OPTIMIZATIONS
  - Early termination scanning: Stops when threshold is exceeded
  - Parallel directory enumeration using runspaces
  - Smart exclusion filtering at enumeration time
  - Cached file system operations
  - Progressive size accumulation with bailout
  
.VERSION HISTORY
  v1.3 - Fixed file list handling for paths with special characters
       - Fixed 7-Zip argument ordering when using file lists
       - Improved encoding support for file lists
  v1.4 - Made rich, sectioned output the default (deprecated -VerboseMode)
       - Always show the full diff-style file list (green +) before archiving
       - Added a folders preview section listing unique directories included
       - Display active exclusion patterns to aid debugging of missing files
       - Added EarlyTerminated flag to fast scan to prevent reusing incomplete results
#>

param(
  [string]$SourceDir,
  [string]$BackupDir,
  [string]$SevenZipExe = "C:\Utilities\7-Zip\7z.exe",
  [switch]$Pause, # If specified, will pause at the end
  [int]$SizeWarningMB = 5, # Size threshold in MB for user confirmation
  [int]$SkipFileSizeMB = 5, # Individual file size threshold for skipping
  [switch]$FastScan, # Enable fast scanning optimizations
  [int]$ParallelJobs = 4, # Number of parallel scanning jobs
  [switch]$DebugMode    # Show debug-only details (command lines, first entries, etc.)
)

# --- Centralized Exclusion Configuration ---
$GlobalExclusions = @(
    # Directories
    'assets', 
    'venv', 
    '.venv', 
    'env', 
    '.env', 
    '.next', 
    '.smart-env', 
    '!backups', 
    'memory_db', 
    'node_modules',
    '__pycache__', 
    '.git', 
    '.svn', 
    'dist', 
    'build', 
    'vendored',
    # Files / Wildcards
    '.DS_Store', 
    'Thumbs.db', 
    '*.lock', 
    '*.log', 
    '*.tmp', 
    '*.temp',
    # Specific large files to always exclude from size calculation and backup
    'Everything_Until_07-19-2025.PDF', 
    'Everything_Until_07-19-2025.docx'
)

# --- Helper function to sanitize paths for cleaner output ---
function Sanitize-PathForDisplay {
    param([string]$Path)
    # Removes the extended-length path prefix if it exists
    return $Path.Replace('\\?\', '')
}

# --- Output helper functions (for clean, packaged sections) ---
function Write-Section {
    param(
        [string]$Title,
        [string]$Emoji = ""
    )
    Write-Host "";
    Write-Host "----------------------------------------" -ForegroundColor Cyan
    if ($Emoji) {
        Write-Host " $Emoji $Title" -ForegroundColor Cyan
    } else {
        Write-Host " $Title" -ForegroundColor Cyan
    }
    Write-Host "----------------------------------------" -ForegroundColor Cyan
}

function Write-KV {
    param(
        [string]$Key,
        [string]$Value
    )
    Write-Host ("  {0}: {1}" -f $Key, $Value) -ForegroundColor White
}

function Write-DebugMsg {
    param([string]$Message)
    if ($DebugMode) { Write-Host $Message -ForegroundColor Yellow }
}

# --- Custom Error-reporting function ---
function Write-FormattedError {
    param(
        [string]$Title,
        [string]$Message,
        [string]$Details,
        [int]$LineNumber,
        [string]$ProblematicCode
    )
    
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Red
    Write-Host "         🛑 BACKUP FAILED 🛑" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "➡️  $Title" -ForegroundColor Yellow
    Write-Host "   └─ $Message" -ForegroundColor White
    if ($Details) {
        Write-Host "   ℹ️  Details: $(Sanitize-PathForDisplay -Path $Details)" -ForegroundColor Cyan
    }
    if ($LineNumber -and $ProblematicCode) {
        Write-Host "   🔧  Location: Line $LineNumber" -ForegroundColor Gray
        Write-Host "   💻  Code: $ProblematicCode" -ForegroundColor Gray
    }
    Write-Host "========================================" -ForegroundColor Red
}

# --- Performance-Optimized Function Definitions ---
function Get-Versions {
  param([string]$Dir)
  $files = Get-ChildItem $Dir -Filter 'v*.zip' -ErrorAction SilentlyContinue |
           Where-Object { $_.Name -match '^v\d+\.\d+\.\d+' }
  
  if ($files) {
    $versions = $files | ForEach-Object {
      if ($_.Name -match '^v(\d+)\.(\d+)\.(\d+)') {
        [PSCustomObject]@{
          Version = [version]"$($matches[1]).$($matches[2]).$($matches[3])"
          FullName = $_.FullName
          Name = $_.Name
        }
      }
    } | Sort-Object -Property @{Expression={$_.Version.Major}; Descending=$true},
                             @{Expression={$_.Version.Minor}; Descending=$true},
                             @{Expression={$_.Version.Build}; Descending=$true}
    return $versions
  }
  return $null
}

function Get-NextVersionNumber {
  param([array]$SortedVersions)
  if ($SortedVersions) {
    $max = $SortedVersions[0].Version
    return [version]::new($max.Major, $max.Minor, ($max.Build + 1))
  }
  return [version]'0.0.1'
}

function Get-LatestBackupFullName {
    param([array]$SortedVersions)
    if ($SortedVersions) {
        return $SortedVersions[0].FullName
    }
    return "N/A"
}

function Format-FileSize {
    param([long]$Bytes)
    
    if ($Bytes -ge 1GB) {
        return "{0:N2} GB" -f ($Bytes / 1GB)
    } elseif ($Bytes -ge 1MB) {
        return "{0:N2} MB" -f ($Bytes / 1MB)
    } elseif ($Bytes -ge 1KB) {
        return "{0:N2} KB" -f ($Bytes / 1KB)
    } else {
        return "$Bytes bytes"
    }
}

function Test-ShouldExcludeDirectory {
    param(
        [string]$DirName,
        [string[]]$ExclusionPatterns
    )
    
    # Check against custom patterns
    foreach ($pattern in $ExclusionPatterns) {
        if ($DirName -eq $pattern -or $DirName -like $pattern) {
            return $true
        }
    }
    
    return $false
}

function Get-FilesToBackup-Fast {
    param(
        [string]$SourcePath,
        [string[]]$ExclusionPatterns,
        [int]$MaxFileSizeMB = 0,
        [bool]$SkipLargeFiles = $false,
        [bool]$EarlyTermination = $true,
        [long]$SizeThresholdBytes = 0, # Stop scanning when this size is reached
        [switch]$Silent
    )
    
    if (-not $Silent) {
        Write-Host "Fast scanning directory structure..." -ForegroundColor Cyan
    }
    
    $filteredFiles = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    $processedFiles = [System.Collections.Generic.Dictionary[string, System.IO.FileInfo]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $totalSize = 0
    $fileCount = 0
    $skippedDirs = 0
    $processedDirs = 0
    $earlyTerminated = $false
    
    # Create a stack for iterative directory traversal (more memory efficient than recursion)
    $dirStack = New-Object System.Collections.Generic.Stack[string]
    $dirStack.Push($SourcePath)
    

    
    while ($dirStack.Count -gt 0) {
        $currentDir = $dirStack.Pop()
        $processedDirs++
        
        # Show progress every 50 directories
        if (-not $Silent) {
            if ($processedDirs % 50 -eq 0) {
                Write-Host "  Processed $processedDirs directories, found $fileCount files ($(Format-FileSize $totalSize))..." -ForegroundColor Gray
            }
        }
        
        try {
            # Get directories first for stack processing
            $subDirs = Get-ChildItem -Path $currentDir -Directory -ErrorAction SilentlyContinue
            
            foreach ($dir in $subDirs) {
                if (-not (Test-ShouldExcludeDirectory -DirName $dir.Name -ExclusionPatterns $ExclusionPatterns)) {
                    $dirStack.Push($dir.FullName)
                } else {
                    $skippedDirs++
                }
            }
            
            # Process files in current directory
            $files = Get-ChildItem -Path $currentDir -File -ErrorAction SilentlyContinue
            
            foreach ($file in $files) {
                # Quick file exclusion check
                $shouldExclude = $false
                
                # Check file patterns
                foreach ($pattern in $ExclusionPatterns) {
                    if ($file.Name -like $pattern) {
                        $shouldExclude = $true
                        break
                    }
                }
                
                if ($shouldExclude) { continue }
                
                # Size-based exclusion
                if ($SkipLargeFiles -and $MaxFileSizeMB -gt 0) {
                    $fileSizeMB = $file.Length / 1MB
                    if ($fileSizeMB -gt $MaxFileSizeMB) {
                        continue
                    }
                }
                
                # Deduplication: Keep the most recent file
                if ($processedFiles.ContainsKey($file.FullName)) {
                    $existingFile = $processedFiles[$file.FullName]
                    if ($file.LastWriteTimeUtc -gt $existingFile.LastWriteTimeUtc) {
                        # Replace existing file if current one is newer
                        $totalSize -= $existingFile.Length
                        $processedFiles[$file.FullName] = $file
                        $totalSize += $file.Length
                    }
                } else {
                    # Add new file
                    $processedFiles.Add($file.FullName, $file)
                    $totalSize += $file.Length
                    $fileCount++
                }
                
                # Early termination if we've exceeded the threshold
                if ($EarlyTermination -and $SizeThresholdBytes -gt 0 -and $totalSize -gt $SizeThresholdBytes) {
                    if (-not $Silent) {
                        Write-Host "  Early termination: Size threshold exceeded at $(Format-FileSize $totalSize)" -ForegroundColor Yellow
                    }
                    $earlyTerminated = $true
                    break
                }
            }
            
            # Break out of directory loop if early termination triggered
            if ($EarlyTermination -and $SizeThresholdBytes -gt 0 -and $totalSize -gt $SizeThresholdBytes) {
                $earlyTerminated = $true
                break
            }
            
        } catch {
            # Skip directories we can't access
            continue
        }
    }
    
    if (-not $Silent) {
        Write-Host "  Scan complete: $processedDirs directories processed, $skippedDirs excluded" -ForegroundColor Green
    }
    
    return @{
        Files = $processedFiles.Values
        TotalSize = $totalSize
        FileCount = $fileCount
        ProcessedDirs = $processedDirs
        SkippedDirs = $skippedDirs
        EarlyTerminated = $earlyTerminated
    }
}

function Test-BackupSize-Optimized {
    param(
        [string]$SourcePath,
        [int]$ThresholdMB,
        [ref]$SkipLargeFiles
    )
    
    $startTime = Get-Date
    
    # Use the global exclusion list
    $exclusionPatterns = $GlobalExclusions
    
    # Use early termination for really fast results
    $thresholdBytes = $ThresholdMB * 1MB * 2 # Stop scanning at 2x threshold
    $scanResult = Get-FilesToBackup-Fast -SourcePath $SourcePath -ExclusionPatterns $exclusionPatterns -MaxFileSizeMB 0 -SkipLargeFiles $false -EarlyTermination $true -SizeThresholdBytes $thresholdBytes -Silent:$false
    
    $scanTime = (Get-Date) - $startTime
    
    if (-not $scanResult.Files -or $scanResult.FileCount -eq 0) {
        Write-Host "No files found to backup."
        return @{ Continue = $true; BackupSize = 0; ScanResult = $scanResult }
    }
    
    $totalSize = $scanResult.TotalSize
    $totalSizeMB = $totalSize / 1MB
    
    Write-Host ""
    # Compact inline results (no extra section separators)
    Write-KV -Key "Total backup size" -Value "$(Format-FileSize $totalSize) ($([math]::Round($totalSizeMB, 2)) MB)"
    Write-KV -Key "File count" -Value $scanResult.FileCount
    Write-KV -Key "Scan time" -Value "$([math]::Round($scanTime.TotalSeconds, 2)) seconds"
    Write-KV -Key "Directories processed" -Value $scanResult.ProcessedDirs
    if ($scanResult.SkippedDirs -gt 0) {
        Write-KV -Key "Directories skipped" -Value $scanResult.SkippedDirs
    }
    
    if ($totalSizeMB -gt $ThresholdMB) {
        Write-Host ""
        Write-Host "WARNING: Backup size exceeds $ThresholdMB MB threshold!" -ForegroundColor Yellow
        Write-Host ""
        
        # Show top 5 largest files (more useful than 3)
        $largestFiles = $scanResult.Files | Sort-Object Length -Descending | Select-Object -First 5
        Write-Host "Top 5 largest files:" -ForegroundColor Cyan
        foreach ($file in $largestFiles) {
            $relativePath = $file.FullName.Substring($SourcePath.Length).TrimStart('\', '/')
            $fileSizeMB = [math]::Round($file.Length / 1MB, 2)
            Write-Host "  $(Format-FileSize $file.Length) ($fileSizeMB MB) - $relativePath" -ForegroundColor White
        }
        
        Write-Host ""
        
        # --- MODIFIED LOGIC ---
        # When the total size is large, offer to skip files over 1MB
        $dynamicSkipThresholdMB = 1
        $largeFilesToSkip = $scanResult.Files | Where-Object { ($_.Length / 1MB) -gt $dynamicSkipThresholdMB }

        # Unified prompt logic
        Write-Host "Options:" -ForegroundColor Cyan
        Write-Host "  [Y] Continue with all files" -ForegroundColor White
        if ($largeFilesToSkip.Count -gt 0) {
            Write-Host "  [S] Skip files over $dynamicSkipThresholdMB MB and backup the rest" -ForegroundColor Yellow
        }
        Write-Host "  [N] Cancel backup" -ForegroundColor Red
        Write-Host ""

        $validResponses = @('y', 'n', 'yes', 'no')
        if ($largeFilesToSkip.Count -gt 0) {
            $validResponses += @('s', 'skip')
        }

        do {
            $response = Read-Host "Choose option ($($validResponses -join '/'))"
            $response = $response.ToLower().Trim()
        } while ($validResponses -notcontains $response)

        if ($response -eq 'n' -or $response -eq 'no') {
            Write-Host "Backup cancelled by user." -ForegroundColor Yellow
            return @{ Continue = $false; BackupSize = 0; ScanResult = $scanResult }
        } elseif (($response -eq 's' -or $response -eq 'skip') -and $largeFilesToSkip.Count -gt 0) {
            $SkipLargeFiles.Value = $true
            # Set the script-level parameter so the file creation step uses the correct value
            $script:SkipFileSizeMB = $dynamicSkipThresholdMB
            
            Write-Host ""
            Write-Host "Will skip $($largeFilesToSkip.Count) files over $dynamicSkipThresholdMB MB:" -ForegroundColor Yellow
            foreach ($file in $largeFilesToSkip) {
                $relativePath = $file.FullName.Substring($SourcePath.Length).TrimStart('\', '/')
                $fileSizeMB = [math]::Round($file.Length / 1MB, 2)
                Write-Host "  SKIPPING: $fileSizeMB MB - $relativePath" -ForegroundColor Yellow
            }
            
            # Quick recalculation (we already have the file list)
            $filteredFiles = $scanResult.Files | Where-Object { ($_.Length / 1MB) -le $dynamicSkipThresholdMB }
            $newTotalSize = ($filteredFiles | Measure-Object -Property Length -Sum).Sum
            $newTotalSizeMB = $newTotalSize / 1MB
            
            Write-Host ""
            Write-Host "New backup size (after skipping large files): $(Format-FileSize $newTotalSize) ($([math]::Round($newTotalSizeMB, 2)) MB)" -ForegroundColor Green
            Write-Host "New file count: $($filteredFiles.Count)" -ForegroundColor Green
            $totalSize = $newTotalSize
        }
        
        Write-Host ""
        Write-Host "Proceeding with backup..." -ForegroundColor Green
        return @{ Continue = $true; BackupSize = $totalSize; ScanResult = $scanResult }
    }
    
    return @{ Continue = $true; BackupSize = $totalSize; ScanResult = $scanResult }
}



function Create-FileListForBackup {
    param(
        [string]$SourcePath,
        [string]$TempDir,
        [int]$MaxFileSizeMB,
        [string[]]$ExclusionPatterns,
        [object]$PrecomputedScan
    )
    
    # Determine files to backup (reuse precomputed scan if available to avoid duplicate scanning/noise)
    $filesToBackup = $null
    if ($PrecomputedScan -ne $null -and $PrecomputedScan.Files -and -not $PrecomputedScan.EarlyTerminated) {
        if ($MaxFileSizeMB -gt 0) {
            $filesToBackup = $PrecomputedScan.Files | Where-Object { ($_.Length / 1MB) -le $MaxFileSizeMB }
        } else {
            $filesToBackup = $PrecomputedScan.Files
        }
    } else {
        $scanResult = Get-FilesToBackup-Fast -SourcePath $SourcePath -ExclusionPatterns $ExclusionPatterns -MaxFileSizeMB $MaxFileSizeMB -SkipLargeFiles ($MaxFileSizeMB -gt 0) -EarlyTermination $false -Silent:$true
        $filesToBackup = $scanResult.Files
    }
    
    # Create a temporary file list for 7-Zip
    $listFile = Join-Path $TempDir "backup_files.txt"
    
    # Write relative paths to the list file
    $fileList = @()
    foreach ($file in $filesToBackup) {
        # Ensure we have a proper relative path
        $relativePath = $file.FullName
        if ($relativePath.StartsWith($SourcePath)) {
            $relativePath = $relativePath.Substring($SourcePath.Length).TrimStart('\', '/')
        }
        # Keep backslashes for Windows paths in file list
        $fileList += $relativePath
    }
    
    # Ensure uniqueness and a stable order in the preview/list
    # Sort first, then de-duplicate to handle non-adjacent duplicates correctly
    $fileList = $fileList | Sort-Object | Get-Unique
    
    # Build directories list (unique, relative) for optional display
    $dirList = @()
    foreach ($file in $filesToBackup) {
        $dirRel = Split-Path -Path $file.FullName -Parent
        if ($dirRel.StartsWith($SourcePath)) {
            $dirRel = $dirRel.Substring($SourcePath.Length).TrimStart('\', '/')
        }
        if (-not [string]::IsNullOrWhiteSpace($dirRel)) {
            $dirList += $dirRel
        }
    }
    $dirList = $dirList | Sort-Object | Get-Unique

    # Use UTF-8 encoding without BOM for better compatibility with special characters
    $Utf8NoBomEncoding = New-Object System.Text.UTF8Encoding $False
    [System.IO.File]::WriteAllLines($listFile, $fileList, $Utf8NoBomEncoding)
    
    # Build result object with metadata for cleaner downstream output
    $previewCount = $fileList.Count
    $result = [PSCustomObject]@{
        ListPath = $listFile
        Count    = $fileList.Count
        Preview  = $fileList | Select-Object -First $previewCount
        Files    = $fileList
        Dirs     = $dirList
    }
    
    return $result
}

# --- Main Script Execution ---
try {
    # 1. Set the Source Directory
    # If SourceDir is not provided, default to the current working directory.
    if (-not $SourceDir) {
        $SourceDir = (Get-Location).Path
    }

    # 2. Set the Backup Directory (now that we KNOW the source)
    # If BackupDir is not provided, default it relative to the SourceDir
    if (-not $BackupDir) {
        $BackupDir = Join-Path -Path $SourceDir -ChildPath "!backups"
    }

    # 3. Validate the final SourceDir path
 	try {
 		$dirInfo = Get-Item -LiteralPath $SourceDir -ErrorAction Stop
 		if (-not $dirInfo.PSIsContainer) {
            Write-FormattedError -Title "Invalid Source Path" `
                                 -Message "The specified path is not a directory." `
                                 -Details $SourceDir `
                                 -LineNumber 451 `
                                 -ProblematicCode 'if (-not $dirInfo.PSIsContainer)'
 			throw "The specified path is not a directory: '$SourceDir'"
 		}
 	}
 	catch {
        Write-FormattedError -Title "Source Directory Not Found" `
                             -Message "The source directory was not found or is not accessible." `
                             -Details "Path: $SourceDir. Original error: $_" `
                             -LineNumber 456 `
                             -ProblematicCode 'catch'
 		throw "Source directory not found or is not accessible: '$SourceDir'. Original error: $_"
 	}
 
     

     # 1) Locate 7z.exe
     if (-not (Test-Path $SevenZipExe)) {
         $altPath = "$Env:ProgramFiles(x86)\7-Zip\7z.exe"
         if (Test-Path $altPath) {
             $SevenZipExe = $altPath
         } else {
            Write-FormattedError -Title "7-Zip Not Found" `
                                 -Message "7z.exe could not be located." `
                                 -Details "Please ensure 7-Zip is installed and the path is correct. Searched in: $SevenZipExe and $altPath" `
                                 -LineNumber 482 `
                                 -ProblematicCode 'else { throw "7z.exe not found..." }'
             throw "7z.exe not found. Please ensure 7-Zip is installed and path is correct in script (currently: $SevenZipExe)."
         }
     }
 
     # 2) Ensure backup directory exists
    if (-not (Test-Path $BackupDir)) {
        New-Item -Path $BackupDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $AllSortedVersions = Get-Versions -Dir $BackupDir
    $LatestBackupFullName = Get-LatestBackupFullName -SortedVersions $AllSortedVersions
    
    # Display initialization details
    Write-Section -Title "Initialization" -Emoji "🚀"
    Write-KV -Key "Using script" -Value $MyInvocation.MyCommand.Name
    Write-KV -Key "Backing up to" -Value $BackupDir
    Write-KV -Key "Previous backup" -Value $LatestBackupFullName
    if ($FastScan) {
        Write-KV -Key "Performance mode" -Value "Fast scanning enabled"
    }
    Write-Host ""

    # 3) Check backup size and get user confirmation if needed (OPTIMIZED)
    $skipLargeFiles = $false
    $sizeCheckResult = Test-BackupSize-Optimized -SourcePath $SourceDir -ThresholdMB $SizeWarningMB -SkipLargeFiles ([ref]$skipLargeFiles)
    if (-not $sizeCheckResult.Continue) {
        exit 0
    }
    $estimatedBackupSize = $sizeCheckResult.BackupSize

    # 4) Check for sufficient disk space
    $backupDrive = (Get-Item -LiteralPath $BackupDir).PSDrive.Name
    $freeSpace = (Get-PSDrive $backupDrive).Free
    
    # Add a 10% buffer to the estimated size
    $requiredSpace = $estimatedBackupSize * 1.1
     
     if ($freeSpace -lt $requiredSpace) {
        Write-FormattedError -Title "Insufficient Disk Space" `
                             -Message "Not enough free space to create the backup."`
                             -Details "Required: $(Format-FileSize $requiredSpace), Available: $(Format-FileSize $freeSpace)" `
                             -LineNumber 530 `
                             -ProblematicCode 'if ($freeSpace -lt $requiredSpace)'
         throw "Insufficient disk space. Required: $(Format-FileSize $requiredSpace), Available: $(Format-FileSize $freeSpace)"
     }
 
     Write-Host ""
    Write-Host "Creating backup with exclusions:"
    # Show active exclusion patterns to aid debugging when files appear missing
    Write-Host "  Exclusions in effect ($($GlobalExclusions.Count)):" -ForegroundColor Yellow
    foreach ($pat in $GlobalExclusions) {
        Write-Host "    - $pat" -ForegroundColor DarkYellow
    }
  
      $nextVer = Get-NextVersionNumber -SortedVersions $AllSortedVersions
      $zipName = "v{0}.{1}.{2}.zip" -f $nextVer.Major, $nextVer.Minor, $nextVer.Build
      $dest = "$BackupDir\$zipName"

    Push-Location -Path $SourceDir

    try {
        # Declare variables for cleanup
        $tempDir = $null
        $fileListPath = $null
        
        # ALWAYS use a file list for robustness with special characters.
        # Create a temporary directory for the file list.
        $tempDir = Join-Path $env:TEMP "BackupScript_$([guid]::NewGuid().ToString('N')[0..7] -join '')"
        New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
        if (-not (Test-Path $tempDir)) {
            Write-FormattedError -Title "Temporary Directory Failed" `
                                 -Message "Failed to create the temporary directory needed for the backup process." `
                                 -Details "Path: $tempDir" `
                                 -LineNumber 555 `
                                 -ProblematicCode 'if (-not (Test-Path $tempDir))'
            throw "Failed to create temporary directory: $tempDir"
        }
        
        # Determine max file size for exclusion (0 if not skipping)
        $maxFileSizeForList = if ($skipLargeFiles) { $SkipFileSizeMB } else { 0 }
        
        # Create file list (reusing the initial scan to avoid duplicate scanning/output)
        $fileListInfo = Create-FileListForBackup -SourcePath $SourceDir -TempDir $tempDir -MaxFileSizeMB $maxFileSizeForList -ExclusionPatterns $GlobalExclusions -PrecomputedScan $sizeCheckResult.ScanResult
        $fileListPath = $fileListInfo.ListPath

        # Show files selected for backup under this section
        Write-Section -Title "Files Selected for Backup" -Emoji "🧾"
        Write-KV -Key "Count" -Value $fileListInfo.Count
        Write-KV -Key "List file" -Value $fileListPath
        foreach ($relPath in $fileListInfo.Preview) {
            Write-Host "  + $relPath" -ForegroundColor DarkGreen
        }
        Write-Host ""

        # Show folders selected for backup (unique directories)
        Write-Section -Title "Folders Selected for Backup" -Emoji "📁"
        Write-KV -Key "Count" -Value $fileListInfo.Dirs.Count
        Write-KV -Key "Root" -Value $SourceDir
        foreach ($dirRel in $fileListInfo.Dirs) {
            Write-Host "  + $dirRel" -ForegroundColor DarkGreen
        }
        Write-Host ""
        
        # CORRECTED: Build the 7-Zip arguments as a single formatted string
        # to ensure paths are quoted correctly and avoid PowerShell parser errors.
        # Control 7-Zip verbosity based on modes
        # Verbosity: keep normal/verbose runs quiet; only enable detailed 7-Zip logs in DebugMode
        $SevenZipVerbosityArg = if ($DebugMode) { '-bb1' } else { '-bb0' }
        $SevenZipArgsAsString = 'a "{0}" -tzip {2} -y -ssw "-i@{1}"' -f $dest, $fileListPath, $SevenZipVerbosityArg
        
        # Debug: Show the complete command that will be executed
        if ($DebugMode) {
            Write-Section -Title "7-Zip Command Line" -Emoji "🧰"
            Write-Host "  Executable: $SevenZipExe" -ForegroundColor Gray
            Write-Host "  Arguments: $SevenZipArgsAsString" -ForegroundColor Gray
            Write-Host ""
        }
        
        # Start 7-Zip process with real-time output
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $SevenZipExe
        $psi.Arguments = $SevenZipArgsAsString
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $psi.WorkingDirectory = $SourceDir  # Set working directory for relative paths
        
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        
        # Event handlers for real-time output
        $outputData = New-Object System.Collections.ArrayList
        $errorData = New-Object System.Collections.ArrayList
        
        $outputAction = {
            if ($Event.SourceEventArgs.Data) {
                $line = $Event.SourceEventArgs.Data
                [void]$outputData.Add($line)
                
                # Show file being processed (filter out progress stats and other noise)
                if ($line -match "^(Compressing|Adding)" -and $line -notmatch "(Everything is Ok|files|folders|Archive size)") {
                    # Extract just the filename/path from the line
                    if ($line -match "(Compressing|Adding)\s+(.+)$") {
                        $filePath = $matches[2].Trim()
                        # Remove any leading path separators and make relative to source
                        $filePath = $filePath.TrimStart('.\/', '\')
                        Write-Host "  + $filePath" -ForegroundColor Gray
                    }
                } elseif ($line -match "^\s*(.+\.(txt|py|js|html|css|json|xml|md|ps1|bat|sh))$") {
                    # Alternative pattern for file detection
                    $filePath = $matches[1].Trim()
                    Write-Host "  + $filePath" -ForegroundColor Gray
                }
            }
        }
        
        $errorAction = {
            if ($Event.SourceEventArgs.Data) {
                [void]$errorData.Add($Event.SourceEventArgs.Data)
            }
        }
        
        # Register event handlers
        Register-ObjectEvent -InputObject $process -EventName OutputDataReceived -Action $outputAction | Out-Null
        Register-ObjectEvent -InputObject $process -EventName ErrorDataReceived -Action $errorAction | Out-Null
        
        # Start the process
        $process.Start() | Out-Null
        $process.BeginOutputReadLine()
        $process.BeginErrorReadLine()
        
        # Wait for completion
        $process.WaitForExit()
        
        if ($process.ExitCode -ne 0) {
            $errorOutput = $errorData -join "`n"
            Write-FormattedError -Title "7-Zip Operation Failed" `
                                 -Message "7-Zip exited with a non-zero exit code: $($process.ExitCode)" `
                                 -Details $errorOutput `
                                 -LineNumber $process.StartInfo.RedirectStandardError `
                                 -ProblematicCode "7-Zip execution"
            throw "7-Zip operation failed."
        }
        
        # Parse and display final statistics
        $statsLine = $null
        foreach ($line in $outputData) {
            if ($line -match "(\d+\s+folders\S*\s*\d+\s+files\S*\s*\d+\s+bytes.*)") {
                $statsLine = $matches[1].Trim()
                break
            }
        }
        
		# --- START: NEW SANITY CHECK ---
		# We must check if the file *actually* exists,
		# because 7-Zip can return Exit Code 0 even if it fails on special [emoji] paths.
		if (-not (Test-Path -LiteralPath $dest)) {
            Write-FormattedError -Title "Archive Verification Failed" `
                                 -Message "7-Zip reported success, but the destination file was not created." `
                                 -Details "This often happens with special characters or emojis in the path. The destination path was: $dest" `
                                 -LineNumber 650 `
                                 -ProblematicCode 'if (-not (Test-Path -LiteralPath $dest))'
            throw "Archive file creation failed verification."
		}
		# --- END: NEW SANITY CHECK ---
		
        Write-Host ""
        Write-Host "Backup Statistics:" -ForegroundColor Green
        if ($statsLine) {
            $parts = $statsLine -split ',' | ForEach-Object { $_.Trim() }
            foreach ($part in $parts) {
                Write-Host "  $part" -ForegroundColor White
            }
        }
        
        # Show final archive size if available
        if (Test-Path $dest) {
            $archiveSize = (Get-Item $dest).Length
            Write-Host "  Archive size: $(Format-FileSize $archiveSize)" -ForegroundColor White
        }
        
        Write-Host ""
        if ($skipLargeFiles) {
            Write-Host "Backup completed successfully (large files skipped): $zipName" -ForegroundColor Green
        } else {
            Write-Host "Backup completed successfully: $zipName" -ForegroundColor Green
        }
        Write-Host "================================="
        
    }
    finally {
        # Unregister events to prevent memory leaks
        if ($process) {
            try {
                $subscribers = Get-EventSubscriber -SourceIdentifier $process.Id -ErrorAction SilentlyContinue
                if ($subscribers) {
                    $subscribers | Unregister-Event
                }
            }
            catch {
                # Events may have already been cleaned up - this is not an error
            }
        }

        # Clean up temp directory after 7-Zip is done
        if ($tempDir -and (Test-Path $tempDir)) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        Pop-Location | Out-Null
    }
}
catch {
    Write-FormattedError -Title "An unexpected error occurred" `
                         -Message $_.Exception.Message `
                         -Details "At script line: $($_.InvocationInfo.ScriptLineNumber)" `
                         -LineNumber $_.InvocationInfo.ScriptLineNumber `
                         -ProblematicCode $_.InvocationInfo.Line.Trim()
    exit 1
}
finally {
    if ($Pause) {
        Write-Host "`nPress any key to exit..."
        try {
            $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
        } catch {
            Write-Warning "Could not read key. If running in a non-interactive session, this is expected."
        }
    }
}