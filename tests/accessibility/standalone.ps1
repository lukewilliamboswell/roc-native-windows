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
$project = Join-Path $scratch.FullName 'media-player'
$counter = Join-Path $scratch.FullName 'counter'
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

function Test-InstalledProject([string] $directory, [string[]] $options) {
    $code = Invoke-Compiler 900 $scratch.FullName (@('run', 'windows', 'init') + $options + @($directory))
    if ($code -ne 0) { throw "Could not generate $directory with the installed CLI." }
    if (Test-Path -LiteralPath (Join-Path $directory 'windows.roc')) {
        throw "Generated project $directory unexpectedly contains a local launcher."
    }
    $code = Invoke-Compiler 900 $directory @('run', 'windows', 'build', '--target', 'x64mingw', '--profile', 'dev')
    if ($code -ne 0) { throw "Could not build $directory with the installed CLI." }
    $code = Invoke-Compiler 1800 $directory @('run', 'windows', 'test', '--target', 'x64mingw')
    if ($code -ne 0) { throw "The standalone scenarios failed for $directory." }
}

function Get-PlatformUrl([string] $directory) {
    $source = Get-Content -LiteralPath (Join-Path $directory 'src/main.roc') -Raw
    if ($source -cnotmatch '\bpf:\s*platform\s+"(https?://[^"]+/roc-native-windows-[^"]+\.tar\.zst)"') {
        throw "Expected a release platform URL in $directory/src/main.roc."
    }
    $Matches[1]
}

function Test-ExamplesArchive([string] $directory) {
    $archives = @(Get-ChildItem -LiteralPath $directory -File -Filter 'roc-windows-examples-*.zip')
    if ($archives.Count -ne 1) { throw "Expected one examples ZIP in $directory." }
    $destination = Join-Path $scratch.FullName 'archive'
    Expand-Archive -LiteralPath $archives[0].FullName -DestinationPath $destination
    $examples = @(Get-ChildItem -LiteralPath (Join-Path $destination 'examples') -Directory)
    if (!$examples.Count) { throw 'The examples ZIP contains no projects.' }
    $expected = Get-PlatformUrl $project
    foreach ($example in $examples) {
        Write-Host "Checking archived example $($example.Name)"
        if ((Get-PlatformUrl $example.FullName) -cne $expected) {
            throw "$($example.Name) must use the same platform as Aurora ($expected)."
        }
        $code = Invoke-Compiler 900 $example.FullName @('run', 'windows', 'test', '--check', '--skip-expects')
        if ($code -ne 0) { throw "Could not check archived example $($example.Name)." }
    }
}

function New-PlayerInstallers($target, $destination) {
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    $destination = (Resolve-Path -LiteralPath $destination).Path
    $identity = "com.example.media-player.$([Guid]::NewGuid().ToString('N'))"
    foreach ($version in @('1.0.0', '1.0.1')) {
        $code = Invoke-Compiler 900 $project @('run', 'windows', 'package', '--target', $target, '--profile', 'dev', '--id', $identity, '--app-version', $version)
        if ($code -ne 0) { throw "Could not package Aurora $version for $target." }
        Move-Item -LiteralPath (Join-Path $project "dist/media-player-$target.msi") -Destination (Join-Path $destination "media-player-$target-$version.msi")
        (Get-FileHash -LiteralPath (Join-Path $project "build/$target/media-player.exe")).Hash |
            Set-Content -LiteralPath (Join-Path $destination "media-player-$target-$version.exe.sha256") -Encoding Ascii
    }
}

# Keep developer overrides and observatory settings out of the preview.
$originalSettings = @{}
try {
    foreach ($name in @('ROC_INSTALL_DIR', 'ROC_CACHE_DIR', 'ROC_HOST_OBSERVE', 'ROC_HOST_OBSERVE_DETAIL', 'ROC_WINDOWS_PLATFORM',
                         'ROC_WINDOWS_PLATFORM_SOURCE', 'ROC_WINDOWS_PLATFORM_BUNDLE', 'ROC_WINDOWS_MSI', 'ROC_WINDOWS_ROC')) {
        $originalSettings[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $null)
    }
    # Installs live outside the package cache. Isolate both so a developer's
    # existing shorthand cannot affect the release check.
    $env:ROC_INSTALL_DIR = Join-Path $scratch.FullName 'roc-install'
    $env:ROC_CACHE_DIR = Join-Path $scratch.FullName 'tool-cache'
    $env:ROC_WINDOWS_ROC = $compiler
    if ($ReleaseDirectory) {
        $release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
        $tools = @(Get-ChildItem -LiteralPath $release -File -Filter 'windows-*.tar.zst')
        if ($tools.Count -ne 1) { throw "Expected one standalone tool bundle in $release." }
        $serverBinary = Join-Path $scratch.FullName 'serve.exe'
        $serverLog = Join-Path $scratch.FullName 'serve.log'
        $serverErrors = Join-Path $scratch.FullName 'serve-errors.log'
        $code = Invoke-Compiler 600 $repo @('build', 'scripts/serve.roc', "--output=$serverBinary")
        if ($code -ne 0) { throw 'Could not build the release preview server.' }
        # scripts/release.roc --local embeds this port in the tool's asset URLs.
        $port = '8000'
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

    $code = Invoke-Compiler 900 $scratch.FullName @('install', 'windows', $ReleaseUrl.AbsoluteUri)
    if ($code -ne 0) { throw 'Could not install the Windows CLI.' }
    $env:ROC_CACHE_DIR = Join-Path $scratch.FullName 'app-cache'
    $code = Invoke-Compiler 900 $scratch.FullName @('install', 'windows', $ReleaseUrl.AbsoluteUri)
    if ($code -ne 0) { throw 'Reinstalling the same Windows CLI failed.' }
    Test-InstalledProject $project @()
    Test-InstalledProject $counter @('--simple')
    if ($ReleaseDirectory) { Test-ExamplesArchive $release }
    & (Join-Path $PSScriptRoot 'run.ps1') -Roc $compiler -Target x64mingw -Example media-player -Player $project
    if ($TestInstaller) {
        $installers = Join-Path $scratch.FullName 'x64-installers'
        New-PlayerInstallers x64mingw $installers
        & (Join-Path $PSScriptRoot 'installer.ps1') -PackageDirectory $installers -Target x64mingw
    }
    if ($ArmInstallersDirectory) { New-PlayerInstallers arm64mingw $ArmInstallersDirectory }
} finally {
    foreach ($name in $originalSettings.Keys) {
        [Environment]::SetEnvironmentVariable($name, $originalSettings[$name])
    }
    if ($server -and !$server.HasExited) {
        $server.Kill($true)
        [void] $server.WaitForExit(2000)
    }
    Remove-Item -LiteralPath $scratch.FullName -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $scratch.FullName) { Write-Warning "Could not remove $($scratch.FullName)." }
}
