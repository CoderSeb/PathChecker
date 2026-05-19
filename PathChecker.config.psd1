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