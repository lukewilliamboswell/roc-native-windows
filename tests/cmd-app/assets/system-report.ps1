# system-report.ps1: the script the Programs example ships in its assets.
#
# The app runs it with Windows PowerShell 5.1, which every supported
# Windows includes:
#
#     powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File system-report.ps1
#
# It prints one "Label: value" line per fact about this Windows and this
# PowerShell. It only reads, and it prints no user or machine name.
$ErrorActionPreference = 'Stop'

$os = [Environment]::OSVersion.Version
$root = [IO.Path]::GetPathRoot([Environment]::SystemDirectory)
$drive = New-Object IO.DriveInfo $root
# The performance counter counts from boot, and does not wrap as
# [Environment]::TickCount does after 24.9 days.
$uptime = [TimeSpan]::FromSeconds([Diagnostics.Stopwatch]::GetTimestamp() / [Diagnostics.Stopwatch]::Frequency)

"Windows: {0}.{1} build {2}" -f $os.Major, $os.Minor, $os.Build
"PowerShell: {0}" -f $PSVersionTable.PSVersion
"Architecture: {0}" -f $env:PROCESSOR_ARCHITECTURE
"Processors: {0}" -f [Environment]::ProcessorCount
"System drive: {0:N1} GB free of {1:N1} GB" -f ($drive.AvailableFreeSpace / 1GB), ($drive.TotalSize / 1GB)
"Uptime: {0}d {1}h" -f $uptime.Days, $uptime.Hours
