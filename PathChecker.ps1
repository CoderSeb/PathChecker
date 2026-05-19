#requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({
        if (-not (Test-Path -LiteralPath $_ -PathType Leaf)) {
            throw "Config file was not found: $_"
        }

        if ([System.IO.Path]::GetExtension($_) -ne ".psd1") {
            throw "Config file must be a .psd1 file."
        }

        $true
    })]
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Get-ConfigValue {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $DefaultValue
    )

    if ($Config.ContainsKey($Name) -and $null -ne $Config[$Name]) {
        return $Config[$Name]
    }

    return $DefaultValue
}

function Test-HasTrailingDirectorySeparator {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $trimmedPath = $Path.Trim()

    return (
        $trimmedPath.EndsWith('\') -or
        $trimmedPath.EndsWith('/')
    )
}

function Convert-ToCsvField {
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [string]$Value
    )

    if ($null -eq $Value) {
        return ""
    }

    if (
        $Value.Contains('"') -or
        $Value.Contains(';') -or
        $Value.Contains("`r") -or
        $Value.Contains("`n")
    ) {
        return '"' + $Value.Replace('"', '""') + '"'
    }

    return $Value
}

function Write-SemicolonCsvLine {
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.StreamWriter]$Writer,

        [Parameter(Mandatory = $true)]
        [string[]]$Values
    )

    $escapedValues = foreach ($value in $Values) {
        Convert-ToCsvField -Value $value
    }

    $Writer.WriteLine(($escapedValues -join ";"))
}

$workerScript = {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath,

        [Parameter(Mandatory = $true)]
        [bool]$RecursivePerFolder,

        [Parameter(Mandatory = $true)]
        [bool]$SkipReparsePoints,

        [Parameter(Mandatory = $true)]
        [bool]$IncludeFoldersWithoutFiles,

        [Parameter(Mandatory = $true)]
        [bool]$IncludeFilesWithoutExtension,

        [Parameter(Mandatory = $true)]
        [int]$DelayMillisecondsPerDirectory,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [string]$StopFilePath,

        [Parameter(Mandatory = $true)]
        [string]$ReportTempPath,

        [Parameter(Mandatory = $true)]
        [string]$ErrorTempPath,

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [string]$ProcessPriority
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = "Stop"

    function Set-WorkerPriority {
        param(
            [Parameter(Mandatory = $false)]
            [AllowNull()]
            [string]$Priority
        )

        if ([string]::IsNullOrWhiteSpace($Priority)) {
            return
        }

        try {
            $parsedPriority = [System.Enum]::Parse(
                [System.Diagnostics.ProcessPriorityClass],
                $Priority,
                $true
            )

            [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = $parsedPriority
        }
        catch {
            # Continue if process priority cannot be changed.
        }
    }

    function Test-StopRequested {
        param(
            [Parameter(Mandatory = $false)]
            [AllowNull()]
            [string]$Path
        )

        if ([string]::IsNullOrWhiteSpace($Path)) {
            return $false
        }

        return [System.IO.File]::Exists($Path)
    }

    function Get-ExtensionPatternFromPath {
        param(
            [Parameter(Mandatory = $true)]
            [string]$FilePath,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFilesWithoutExtension
        )

        $extension = [System.IO.Path]::GetExtension($FilePath)

        if ([string]::IsNullOrWhiteSpace($extension)) {
            if ($IncludeFilesWithoutExtension) {
                return "[no extension]"
            }

            return $null
        }

        return "*$($extension.ToLowerInvariant())"
    }

    function Test-IsReparsePoint {
        param(
            [Parameter(Mandatory = $true)]
            [string]$Path
        )

        try {
            $attributes = [System.IO.File]::GetAttributes($Path)
            return (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        }
        catch {
            return $false
        }
    }

    function Convert-ToCsvField {
        param(
            [Parameter(Mandatory = $false)]
            [AllowNull()]
            [string]$Value
        )

        if ($null -eq $Value) {
            return ""
        }

        if (
            $Value.Contains('"') -or
            $Value.Contains(';') -or
            $Value.Contains("`r") -or
            $Value.Contains("`n")
        ) {
            return '"' + $Value.Replace('"', '""') + '"'
        }

        return $Value
    }

    function Write-SemicolonCsvLine {
        param(
            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$Writer,

            [Parameter(Mandatory = $true)]
            [string[]]$Values
        )

        $escapedValues = foreach ($value in $Values) {
            Convert-ToCsvField -Value $value
        }

        $Writer.WriteLine(($escapedValues -join ";"))
    }

    function Write-ErrorRow {
        param(
            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ErrorWriter,

            [Parameter(Mandatory = $true)]
            [string]$RootPath,

            [Parameter(Mandatory = $true)]
            [string]$Path,

            [Parameter(Mandatory = $true)]
            [string]$ErrorMessage
        )

        Write-SemicolonCsvLine `
            -Writer $ErrorWriter `
            -Values @(
                $RootPath,
                $Path,
                $ErrorMessage
            )
    }

    function Get-DirectoryExtensions {
        param(
            [Parameter(Mandatory = $true)]
            [string]$DirectoryPath,

            [Parameter(Mandatory = $true)]
            [string]$RootPath,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFilesWithoutExtension,

            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ErrorWriter
        )

        $extensionSet = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase
        )

        try {
            foreach ($filePath in [System.IO.Directory]::EnumerateFiles($DirectoryPath)) {
                $extension = Get-ExtensionPatternFromPath `
                    -FilePath $filePath `
                    -IncludeFilesWithoutExtension $IncludeFilesWithoutExtension

                if (-not [string]::IsNullOrWhiteSpace($extension)) {
                    [void]$extensionSet.Add($extension)
                }
            }
        }
        catch {
            Write-ErrorRow `
                -ErrorWriter $ErrorWriter `
                -RootPath $RootPath `
                -Path $DirectoryPath `
                -ErrorMessage $_.Exception.Message
        }

        $sortedExtensions = @(
            $extensionSet |
                Sort-Object
        )

        return $sortedExtensions
    }

    function Write-FolderExtensionRow {
        param(
            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ReportWriter,

            [Parameter(Mandatory = $true)]
            [string]$RootPath,

            [Parameter(Mandatory = $true)]
            [string]$FolderPath,

            [Parameter(Mandatory = $false)]
            [AllowNull()]
            [AllowEmptyCollection()]
            [string[]]$Extensions,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFoldersWithoutFiles
        )

        $safeExtensions = @(
            $Extensions |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                Sort-Object -Unique
        )

        if ($safeExtensions.Count -eq 0 -and -not $IncludeFoldersWithoutFiles) {
            return $false
        }

        $extensionList = if ($safeExtensions.Count -gt 0) {
            $safeExtensions -join ", "
        }
        else {
            ""
        }

        Write-SemicolonCsvLine `
            -Writer $ReportWriter `
            -Values @(
                $RootPath,
                $FolderPath,
                $extensionList
            )

        return $true
    }

    function Invoke-CurrentFolderOnlyScan {
        param(
            [Parameter(Mandatory = $true)]
            [string]$RootPath,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFoldersWithoutFiles,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFilesWithoutExtension,

            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ReportWriter,

            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ErrorWriter
        )

        $extensions = @(
            Get-DirectoryExtensions `
                -DirectoryPath $RootPath `
                -RootPath $RootPath `
                -IncludeFilesWithoutExtension $IncludeFilesWithoutExtension `
                -ErrorWriter $ErrorWriter
        )

        $rowWritten = Write-FolderExtensionRow `
            -ReportWriter $ReportWriter `
            -RootPath $RootPath `
            -FolderPath $RootPath `
            -Extensions $extensions `
            -IncludeFoldersWithoutFiles $IncludeFoldersWithoutFiles

        return [pscustomobject]@{
            DirectoriesScanned = [long]1
            RowsWritten        = if ($rowWritten) { [long]1 } else { [long]0 }
            StoppedByStopFile  = $false
        }
    }

    function Invoke-RecursivePerFolderScan {
        param(
            [Parameter(Mandatory = $true)]
            [string]$RootPath,

            [Parameter(Mandatory = $true)]
            [bool]$SkipReparsePoints,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFoldersWithoutFiles,

            [Parameter(Mandatory = $true)]
            [bool]$IncludeFilesWithoutExtension,

            [Parameter(Mandatory = $true)]
            [int]$DelayMillisecondsPerDirectory,

            [Parameter(Mandatory = $false)]
            [AllowNull()]
            [string]$StopFilePath,

            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ReportWriter,

            [Parameter(Mandatory = $true)]
            [System.IO.StreamWriter]$ErrorWriter
        )

        $directoriesToScan = [System.Collections.Generic.Stack[string]]::new()
        $directoriesToScan.Push($RootPath)

        $directoriesScanned = [long]0
        $rowsWritten = [long]0
        $stoppedByStopFile = $false

        while ($directoriesToScan.Count -gt 0) {
            if (Test-StopRequested -Path $StopFilePath) {
                $stoppedByStopFile = $true
                break
            }

            $currentDirectory = $directoriesToScan.Pop()
            $directoriesScanned++

            $extensions = @(
                Get-DirectoryExtensions `
                    -DirectoryPath $currentDirectory `
                    -RootPath $RootPath `
                    -IncludeFilesWithoutExtension $IncludeFilesWithoutExtension `
                    -ErrorWriter $ErrorWriter
            )

            $rowWritten = Write-FolderExtensionRow `
                -ReportWriter $ReportWriter `
                -RootPath $RootPath `
                -FolderPath $currentDirectory `
                -Extensions $extensions `
                -IncludeFoldersWithoutFiles $IncludeFoldersWithoutFiles

            if ($rowWritten) {
                $rowsWritten++
            }

            try {
                foreach ($subDirectory in [System.IO.Directory]::EnumerateDirectories($currentDirectory)) {
                    if ($SkipReparsePoints -and (Test-IsReparsePoint -Path $subDirectory)) {
                        continue
                    }

                    $directoriesToScan.Push($subDirectory)
                }
            }
            catch {
                Write-ErrorRow `
                    -ErrorWriter $ErrorWriter `
                    -RootPath $RootPath `
                    -Path $currentDirectory `
                    -ErrorMessage $_.Exception.Message
            }

            if ($DelayMillisecondsPerDirectory -gt 0) {
                Start-Sleep -Milliseconds $DelayMillisecondsPerDirectory
            }
        }

        return [pscustomobject]@{
            DirectoriesScanned = $directoriesScanned
            RowsWritten        = $rowsWritten
            StoppedByStopFile  = $stoppedByStopFile
        }
    }

    Set-WorkerPriority -Priority $ProcessPriority

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $reportWriter = [System.IO.StreamWriter]::new($ReportTempPath, $false, $utf8NoBom)
    $errorWriter = [System.IO.StreamWriter]::new($ErrorTempPath, $false, $utf8NoBom)

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        if ($RecursivePerFolder) {
            $scanResult = Invoke-RecursivePerFolderScan `
                -RootPath $RootPath `
                -SkipReparsePoints $SkipReparsePoints `
                -IncludeFoldersWithoutFiles $IncludeFoldersWithoutFiles `
                -IncludeFilesWithoutExtension $IncludeFilesWithoutExtension `
                -DelayMillisecondsPerDirectory $DelayMillisecondsPerDirectory `
                -StopFilePath $StopFilePath `
                -ReportWriter $reportWriter `
                -ErrorWriter $errorWriter
        }
        else {
            $scanResult = Invoke-CurrentFolderOnlyScan `
                -RootPath $RootPath `
                -IncludeFoldersWithoutFiles $IncludeFoldersWithoutFiles `
                -IncludeFilesWithoutExtension $IncludeFilesWithoutExtension `
                -ReportWriter $reportWriter `
                -ErrorWriter $errorWriter
        }
    }
    finally {
        $reportWriter.Dispose()
        $errorWriter.Dispose()
        $stopwatch.Stop()
    }

    return [pscustomobject]@{
        RootPath           = $RootPath
        RecursivePerFolder = $RecursivePerFolder
        ReportTempPath     = $ReportTempPath
        ErrorTempPath      = $ErrorTempPath
        DirectoriesScanned = $scanResult.DirectoriesScanned
        RowsWritten        = $scanResult.RowsWritten
        StoppedByStopFile  = $scanResult.StoppedByStopFile
        ElapsedSeconds     = [math]::Round($stopwatch.Elapsed.TotalSeconds, 2)
    }
}

$resolvedConfigPath = (Resolve-Path -LiteralPath $ConfigPath).ProviderPath
$config = Import-PowerShellDataFile -Path $resolvedConfigPath

if (-not $config.ContainsKey("RootFolders") -or $null -eq $config.RootFolders) {
    throw "Config file must contain RootFolders."
}

$rootFolders = @(
    @($config.RootFolders) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
)

if ($rootFolders.Count -eq 0) {
    throw "RootFolders does not contain any valid folders."
}

$outputDirectory = [string](Get-ConfigValue `
    -Config $config `
    -Name "OutputDirectory" `
    -DefaultValue (Join-Path -Path (Get-Location) -ChildPath "FileExtensionReport"))

$maxParallelRootScans = [int](Get-ConfigValue `
    -Config $config `
    -Name "MaxParallelRootScans" `
    -DefaultValue 2)

if ($maxParallelRootScans -lt 1) {
    $maxParallelRootScans = 1
}

$skipReparsePoints = [bool](Get-ConfigValue `
    -Config $config `
    -Name "SkipReparsePoints" `
    -DefaultValue $true)

$includeFoldersWithoutFiles = [bool](Get-ConfigValue `
    -Config $config `
    -Name "IncludeFoldersWithoutFiles" `
    -DefaultValue $false)

$includeFilesWithoutExtension = [bool](Get-ConfigValue `
    -Config $config `
    -Name "IncludeFilesWithoutExtension" `
    -DefaultValue $false)

$delayMillisecondsPerDirectory = [int](Get-ConfigValue `
    -Config $config `
    -Name "DelayMillisecondsPerDirectory" `
    -DefaultValue 0)

$stopFilePath = [string](Get-ConfigValue `
    -Config $config `
    -Name "StopFilePath" `
    -DefaultValue "")

$processPriority = [string](Get-ConfigValue `
    -Config $config `
    -Name "ProcessPriority" `
    -DefaultValue "BelowNormal")

$cleanupTempDirectory = [bool](Get-ConfigValue `
    -Config $config `
    -Name "CleanupTempDirectory" `
    -DefaultValue $true)

New-Item -Path $outputDirectory -ItemType Directory -Force | Out-Null

$tempDirectory = Join-Path -Path $outputDirectory -ChildPath "_temp"

if (Test-Path -LiteralPath $tempDirectory) {
    Remove-Item -LiteralPath $tempDirectory -Recurse -Force
}

New-Item -Path $tempDirectory -ItemType Directory -Force | Out-Null

$outputPath = Join-Path -Path $outputDirectory -ChildPath "folder-extensions.csv"
$errorPath = Join-Path -Path $outputDirectory -ChildPath "scan-errors.csv"
$summaryPath = Join-Path -Path $outputDirectory -ChildPath "scan-summary.csv"

$tasks = [System.Collections.Generic.List[object]]::new()
$index = 0

foreach ($rootFolder in $rootFolders) {
    $rawRootFolder = [string]$rootFolder
    $recursivePerFolder = Test-HasTrailingDirectorySeparator -Path $rawRootFolder

    try {
        $resolvedRootPath = (Resolve-Path -LiteralPath $rawRootFolder -ErrorAction Stop).ProviderPath
    }
    catch {
        Write-Warning "Folder was not found: $rawRootFolder"
        continue
    }

    if (-not [System.IO.Directory]::Exists($resolvedRootPath)) {
        Write-Warning "Path is not a directory: $resolvedRootPath"
        continue
    }

    $taskId = "{0:D4}_{1}" -f $index, ([System.Guid]::NewGuid().ToString("N"))

    $tasks.Add([pscustomobject]@{
        Index              = $index
        RootPath           = $resolvedRootPath
        RecursivePerFolder = $recursivePerFolder
        ReportTempPath     = Join-Path -Path $tempDirectory -ChildPath "$taskId.report.csv"
        ErrorTempPath      = Join-Path -Path $tempDirectory -ChildPath "$taskId.errors.csv"
    }) | Out-Null

    $index++
}

if ($tasks.Count -eq 0) {
    throw "No valid root folders were found."
}

$pendingTasks = [System.Collections.Generic.Queue[object]]::new()

foreach ($task in $tasks) {
    $pendingTasks.Enqueue($task)
}

$runningJobs = @()
$completedResults = [System.Collections.Generic.List[object]]::new()

$totalStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

Write-Host "Starting scan with MaxParallelRootScans = $maxParallelRootScans" -ForegroundColor Cyan
Write-Host ""

try {
    while ($pendingTasks.Count -gt 0 -or @($runningJobs).Count -gt 0) {
        while ($pendingTasks.Count -gt 0 -and @($runningJobs).Count -lt $maxParallelRootScans) {
            if (-not [string]::IsNullOrWhiteSpace($stopFilePath) -and [System.IO.File]::Exists($stopFilePath)) {
                Write-Warning "Stop file found. No new jobs will be started: $stopFilePath"
                break
            }

            $task = $pendingTasks.Dequeue()

            $modeText = if ($task.RecursivePerFolder) {
                "recursive per folder"
            }
            else {
                "current folder only"
            }

            Write-Host "Starting job: $($task.RootPath) [$modeText]" -ForegroundColor Cyan

            $job = Start-Job `
                -Name "FileExtensionScan_$($task.Index)" `
                -ScriptBlock $workerScript `
                -ArgumentList @(
                    $task.RootPath,
                    $task.RecursivePerFolder,
                    $skipReparsePoints,
                    $includeFoldersWithoutFiles,
                    $includeFilesWithoutExtension,
                    $delayMillisecondsPerDirectory,
                    $stopFilePath,
                    $task.ReportTempPath,
                    $task.ErrorTempPath,
                    $processPriority
                )

            $runningJobs += [pscustomobject]@{
                Job  = $job
                Task = $task
            }
        }

        if (@($runningJobs).Count -eq 0) {
            break
        }

        [void](Wait-Job -Job @($runningJobs.Job) -Any -Timeout 2)

        $finishedRecords = @(
            $runningJobs |
                Where-Object {
                    $_.Job.State -in @("Completed", "Failed", "Stopped")
                }
        )

        foreach ($record in $finishedRecords) {
            $job = $record.Job
            $task = $record.Task

            try {
                $jobOutput = @(Receive-Job -Job $job -ErrorAction Stop)

                if ($jobOutput.Count -gt 0) {
                    $result = $jobOutput[-1]
                    $completedResults.Add($result) | Out-Null

                    $modeText = if ($result.RecursivePerFolder) {
                        "recursive per folder"
                    }
                    else {
                        "current folder only"
                    }

                    Write-Host "Completed: $($result.RootPath) [$modeText]" -ForegroundColor Green
                    Write-Host "  Directories scanned: $($result.DirectoriesScanned)"
                    Write-Host "  Rows written:        $($result.RowsWritten)"
                    Write-Host "  Time:                $($result.ElapsedSeconds) seconds"

                    if ($result.StoppedByStopFile) {
                        Write-Warning "Job was stopped by stop file: $($result.RootPath)"
                    }

                    Write-Host ""
                }
                else {
                    Write-Warning "Job returned no output: $($task.RootPath)"
                }
            }
            catch {
                Write-Warning "Job failed: $($task.RootPath). Error: $($_.Exception.Message)"
            }
            finally {
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }

            $runningJobs = @(
                $runningJobs |
                    Where-Object { $_.Job.Id -ne $job.Id }
            )
        }
    }
}
finally {
    foreach ($record in @($runningJobs)) {
        try {
            Stop-Job -Job $record.Job -ErrorAction SilentlyContinue
            Remove-Job -Job $record.Job -Force -ErrorAction SilentlyContinue
        }
        catch {
            # Ignore cleanup errors for jobs.
        }
    }
}

$totalStopwatch.Stop()

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$reportWriter = [System.IO.StreamWriter]::new($outputPath, $false, $utf8NoBom)
$errorWriter = [System.IO.StreamWriter]::new($errorPath, $false, $utf8NoBom)
$summaryWriter = [System.IO.StreamWriter]::new($summaryPath, $false, $utf8NoBom)

$mergeSucceeded = $false

try {
    Write-SemicolonCsvLine `
        -Writer $reportWriter `
        -Values @("RootPath", "FolderPath", "Extensions")

    Write-SemicolonCsvLine `
        -Writer $errorWriter `
        -Values @("RootPath", "Path", "Error")

    Write-SemicolonCsvLine `
        -Writer $summaryWriter `
        -Values @(
            "RootPath",
            "RecursivePerFolder",
            "DirectoriesScanned",
            "RowsWritten",
            "StoppedByStopFile",
            "ElapsedSeconds"
        )

    foreach ($task in @($tasks | Sort-Object Index)) {
        if ([System.IO.File]::Exists($task.ReportTempPath)) {
            foreach ($line in [System.IO.File]::ReadLines($task.ReportTempPath)) {
                $reportWriter.WriteLine($line)
            }
        }

        if ([System.IO.File]::Exists($task.ErrorTempPath)) {
            foreach ($line in [System.IO.File]::ReadLines($task.ErrorTempPath)) {
                $errorWriter.WriteLine($line)
            }
        }
    }

    foreach ($result in @($completedResults | Sort-Object RootPath)) {
        Write-SemicolonCsvLine `
            -Writer $summaryWriter `
            -Values @(
                [string]$result.RootPath,
                [string]$result.RecursivePerFolder,
                [string]$result.DirectoriesScanned,
                [string]$result.RowsWritten,
                [string]$result.StoppedByStopFile,
                [string]$result.ElapsedSeconds
            )
    }

    $mergeSucceeded = $true
}
finally {
    $reportWriter.Dispose()
    $errorWriter.Dispose()
    $summaryWriter.Dispose()
}

if ($cleanupTempDirectory -and $mergeSucceeded -and (Test-Path -LiteralPath $tempDirectory)) {
    Remove-Item -LiteralPath $tempDirectory -Recurse -Force
}

Write-Host ""
Write-Host "Reports created:" -ForegroundColor Green
Write-Host " - $outputPath"
Write-Host " - $errorPath"
Write-Host " - $summaryPath"

if ($cleanupTempDirectory -and $mergeSucceeded) {
    Write-Host ""
    Write-Host "Temporary directory removed:" -ForegroundColor Green
    Write-Host " - $tempDirectory"
}

Write-Host ""
Write-Host "Total runtime: $([math]::Round($totalStopwatch.Elapsed.TotalSeconds, 2)) seconds" -ForegroundColor Green