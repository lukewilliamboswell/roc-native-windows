[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Preview')] [string] $ReleaseDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Published')] [uri] $ReleaseUrl,
    [string] $Roc = "roc",
    [switch] $TestInstaller,
    [string] $ArmInstallersDirectory
)

$ErrorActionPreference = "Stop"
$compiler = (Get-Command $Roc -CommandType Application).Source
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$scratch = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "roc-windows-preview-$([Guid]::NewGuid())")
$project = Join-Path $scratch.FullName 'reading-list'
$server = $null

# Runs the compiler with a deadline, since these steps can download packages.
# The child shares this console, so its output streams as before.
function Invoke-Compiler([int] $seconds, [string] $directory, [string[]] $arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($compiler)
    foreach ($argument in $arguments) { $start.ArgumentList.Add($argument) }
    $start.WorkingDirectory = $directory
    $start.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($start)
    try {
        if (!$process.WaitForExit($seconds * 1000)) {
            $process.Kill($true)
            [void] $process.WaitForExit(5000)
            throw "roc $($arguments -join ' ') exceeded $seconds seconds."
        }
        $process.ExitCode
    } finally {
        $process.Dispose()
    }
}

function New-ReadingListInstallers($target, $destination) {
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    $destination = (Resolve-Path -LiteralPath $destination).Path
    $identity = "com.example.reading-list.$([Guid]::NewGuid().ToString('N'))"
    foreach ($version in @('1.0.0', '1.0.1')) {
        $code = Invoke-Compiler 900 $project @('windows.roc', '--', 'package', '--target', $target, '--profile', 'dev', '--id', $identity, '--app-version', $version)
        if ($code -ne 0) { throw "Could not package Reading List $version for $target." }
        Move-Item -LiteralPath (Join-Path $project "dist/reading-list-$target.msi") -Destination (Join-Path $destination "reading-list-$target-$version.msi")
        (Get-FileHash -LiteralPath (Join-Path $project "build/$target/reading-list.exe")).Hash |
            Set-Content -LiteralPath (Join-Path $destination "reading-list-$target-$version.exe.sha256") -Encoding Ascii
    }
}

$originalCache = $env:ROC_CACHE_DIR
# Apps launched below inherit this environment. Keep a developer's
# observatory setting from writing captures under %LOCALAPPDATA%.
$observeSettings = @{}
foreach ($name in @('ROC_HOST_OBSERVE', 'ROC_HOST_OBSERVE_DETAIL')) {
    $observeSettings[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
try {
    if ($ReleaseDirectory) {
        $release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
        $tools = @(Get-ChildItem -LiteralPath $release -File -Filter 'windows-*.tar.zst')
        if ($tools.Count -ne 1) { throw "Expected one standalone tool bundle in $release." }
        $serverBinary = Join-Path $scratch.FullName 'serve.exe'
        $serverLog = Join-Path $scratch.FullName 'serve.log'
        $serverErrors = Join-Path $scratch.FullName 'serve-errors.log'
        $code = Invoke-Compiler 600 $repo @('build', 'scripts/serve.roc', "--output=$serverBinary")
        if ($code -ne 0) { throw 'Could not build the release preview server.' }
        # A staged preview bakes its loopback URL (http://127.0.0.1:8000 for
        # `release.roc --local`) into the launcher and its SHA-256 into the tool
        # bundle, so the preview server must bind that exact port.
        $launchers = @(Get-ChildItem -LiteralPath $release -File -Filter 'windows-*.roc')
        if ($launchers.Count -ne 1) { throw "Expected one standalone launcher in $release." }
        $stamped = Select-String -LiteralPath $launchers[0].FullName -Pattern 'release_launcher = "http://127\.0\.0\.1:(\d+)/' | Select-Object -First 1
        if (!$stamped) { throw "Expected a 127.0.0.1 release_launcher URL in $($launchers[0].FullName)." }
        $port = $stamped.Matches[0].Groups[1].Value
        $server = Start-Process -FilePath $serverBinary -ArgumentList '--port', $port, '.' -WorkingDirectory $release `
            -WindowStyle Hidden -RedirectStandardOutput $serverLog -RedirectStandardError $serverErrors -PassThru
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        $served = $null
        do {
            if ($server.HasExited -or $deadline.Elapsed.TotalSeconds -ge 10) {
                Get-Content -LiteralPath $serverLog, $serverErrors
                throw 'The release preview server did not start.'
            }
            Start-Sleep -Milliseconds 100
            $served = Select-String -LiteralPath $serverLog -Pattern 'at (http://127\.0\.0\.1:\d+/)' | Select-Object -First 1
        } until ($served)
        $ReleaseUrl = "$($served.Matches[0].Groups[1].Value)$($tools[0].Name)"
    }

    $env:ROC_CACHE_DIR = Join-Path $scratch.FullName 'roc-cache'
    $code = Invoke-Compiler 900 $scratch.FullName @($ReleaseUrl.AbsoluteUri, '--', 'init', $project)
    if ($code -ne 0) { throw 'The standalone launcher could not generate Reading List.' }

    $code = Invoke-Compiler 1800 $project @('windows.roc', '--', 'test', '--target', 'x64mingw')
    if ($code -ne 0) { throw 'The standalone Reading List scenarios failed.' }
    & (Join-Path $PSScriptRoot 'run.ps1') -Roc $compiler -Target x64mingw -Example starter -Starter $project
    if ($TestInstaller) {
        $installers = Join-Path $scratch.FullName 'x64-installers'
        New-ReadingListInstallers x64mingw $installers
        & (Join-Path $PSScriptRoot 'installer.ps1') -PackageDirectory $installers -Target x64mingw
    }
    if ($ArmInstallersDirectory) { New-ReadingListInstallers arm64mingw $ArmInstallersDirectory }
} finally {
    $env:ROC_CACHE_DIR = $originalCache
    foreach ($name in $observeSettings.Keys) {
        [Environment]::SetEnvironmentVariable($name, $observeSettings[$name])
    }
    if ($server -and !$server.HasExited) {
        $server.Kill($true)
        [void] $server.WaitForExit(2000)
    }
    Remove-Item -LiteralPath $scratch.FullName -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $scratch.FullName) { Write-Warning "Could not remove $($scratch.FullName)." }
}
