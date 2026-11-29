# Serve the one platform bundle in -Directory on loopback HTTP and point every
# later CI step at it: windows.roc then loads the bundle in place of this
# checkout's platform/main.roc, so apps build against its prebuilt hosts.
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

Start-Process -FilePath python -ArgumentList @("-I", "-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", $root) `
    -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err" | Out-Null

for ($attempt = 0; $attempt -lt 50; $attempt++) {
    try {
        Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing | Out-Null
        $source = Join-Path (Get-Location).Path "platform/main.roc"
        if ($env:GITHUB_ENV) {
            "ROC_WINDOWS_PLATFORM_BUNDLE=$url" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            "ROC_WINDOWS_PLATFORM_SOURCE=$source" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
        }
        Write-Output "Serving $name at $url in place of $source"
        exit 0
    } catch {
        Start-Sleep -Milliseconds 200
    }
}
Get-Content $log, "$log.err" -ErrorAction SilentlyContinue | Write-Error
throw "the bundle server did not start"
