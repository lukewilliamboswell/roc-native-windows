# Serve the one platform bundle in -Directory on loopback HTTP, or reuse the
# server an earlier call started, and point windows.roc at it in this
# PowerShell process: the bundle then loads in place of this checkout's
# platform/main.roc, so apps build against its prebuilt hosts. Call it in the
# same step as the commands that build apps, because the runner ends a
# step's processes when the step finishes.
param(
    [Parameter(Mandatory = $true)] [string] $Directory,
    [int] $Port = 48400
)
$ErrorActionPreference = "Stop"

$bundles = @(Get-ChildItem -Path $Directory -Filter *.tar.zst -File)
if ($bundles.Count -ne 1) {
    throw "expected one platform bundle in $Directory, found $($bundles.Count)"
}
$name = $bundles[0].Name
$url = "http://127.0.0.1:$Port/$name"
$root = (Resolve-Path $Directory).Path
$log = Join-Path ($env:RUNNER_TEMP ?? [IO.Path]::GetTempPath()) "serve-bundle.log"

function Test-Serving {
    try {
        Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing | Out-Null
        return $true
    } catch {
        return $false
    }
}

if (-not (Test-Serving)) {
    Start-Process -FilePath python -ArgumentList @("-I", "-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", $root) `
        -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err" | Out-Null
    for ($attempt = 0; $attempt -lt 50 -and -not (Test-Serving); $attempt++) {
        Start-Sleep -Milliseconds 200
    }
}
if (-not (Test-Serving)) {
    Get-Content $log, "$log.err" -ErrorAction SilentlyContinue | Write-Error
    throw "the bundle server did not start"
}

$source = Join-Path (Get-Location).Path "platform/main.roc"
$env:ROC_WINDOWS_PLATFORM_BUNDLE = $url
$env:ROC_WINDOWS_PLATFORM_SOURCE = $source
Write-Output "Serving $name at $url in place of $source"
