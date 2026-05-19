
# File Extension Folder Scanner

A PowerShell tool for scanning folders and producing a simple report of which file extensions exist in which folders.

The script was created for situations where you need to prepare exception lists for Windows Defender, Microsoft Defender for Endpoint, or other antivirus/security products. In large file shares it can be surprisingly tedious to answer a simple question:

> Which file extensions exist in which folders?

This is especially relevant when security teams need well-scoped exclusions, instead of broad folder-based exclusions.

## What the script does

The script reads a list of root folders from a `.psd1` configuration file and creates a semicolon-separated CSV report.

Example output:

```text
RootPath;FolderPath;Extensions
D:\Movies;D:\Movies;*.mkv, *.mov, *.vlc
D:\Movies;D:\Movies\Action;*.mkv, *.mov
C:\Temp;C:\Temp;*.txt, *.log
```

## Scan behavior

The script uses the trailing slash in the configured path to decide how the folder should be scanned.

Without trailing slash
'C:\Temp'

Only files directly in C:\Temp are scanned. Subfolders are ignored.

With trailing slash
'D:\Movies\'

The root folder and all subfolders are scanned. The report contains one row per folder.

## Features
- Scans multiple root folders
- Supports controlled parallel scanning per root path
- Outputs one row per scanned folder
- Lists extensions as *.txt, *.pdf, *.xml, etc.
- Can ignore files without extensions
- Can skip reparse points / symlinks
- Writes temporary worker output per job and merges it at the end
- Cleans up the _temp directory after successful execution
- Supports graceful stop via stop file
- Does not read file contents
- Does not modify files or folders on the scanned share

## Configuration

Create a file named FileExtensionScan.config.psd1:
```pwsh
@{
    RootFolders = @(
        'D:\Movies\'
        'D:\Music\'
        'C:\Temp'
    )

    OutputDirectory = '.\PathCheckerOutput'

    MaxParallelRootScans = 2

    SkipReparsePoints = $true
    IncludeFoldersWithoutFiles = $false
    IncludeFilesWithoutExtension = $false

    DelayMillisecondsPerDirectory = 0

    StopFilePath = '.\PathCheckerOutput\STOP.txt'

    ProcessPriority = 'BelowNormal'

    CleanupTempDirectory = $true
}
```


## Usage

Run the script with the config file:
```pwsh
# Powershell
.\PathChecker.ps1 -ConfigPath .\PathChecker.config.psd1
```

## Output

The script creates these files in OutputDirectory:

```text
folder-extensions.csv
scan-errors.csv
scan-summary.csv
```

Main Report.

```text
folder-extensions.csv
RootPath;FolderPath;Extensions
```

Contains folders that could not be read, for example because of permissions or inaccessible paths.

```text
scan-errors.csv
RootPath;Path;Error
```

Contains runtime information per root path.

```text
scan-summary.csv
RootPath;RecursivePerFolder;DirectoriesScanned;RowsWritten;StoppedByStopFile;ElapsedSeconds
```







## Performance notes

For large network shares, start with a conservative parallelism level:
```pwsh
MaxParallelRootScans = 2
```

If the file server handles the scan well, increase it carefully:
```pwsh
MaxParallelRootScans = 4
```

Avoid setting this too high on production shares. The script does not modify files, but directory enumeration still creates metadata load on the file server.

## Graceful stop

To stop a running scan gracefully, create the configured stop file:
```text
.\PathCheckerOutput\STOP.txt
```

The script will stop starting new jobs and running workers will exit when they detect the file.

## Safety

The script only enumerates directories and file names. It does not open file contents and does not write anything to the scanned paths.

For extra safety, run it with an account that only has read/list permissions on the shares being scanned.
