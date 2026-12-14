# Build examples/shaders first. The app and UIA client share a private
# desktop. Measurements use the live render clock. The monitor may scan
# out fewer frames, especially in Uncapped mode.
# Example: pwsh -File tests/shader-throughput.ps1 -Study "Raymarched SDF"
# Add -CaptureDirectory build/shader-rates to cross-check against observed
# worker timings with Python 3. Recording adds overhead at high frame rates.
using namespace System.Windows.Automation

param(
    [string] $Executable = "$PSScriptRoot/../examples/shaders/build/x64mingw/shaders.exe",
    [ValidateSet("Cursor Field", "Raymarched SDF", "Ripple Waves", "Ambient Mesh")]
    [string] $Study = "Cursor Field",
    [ValidateSet("30 fps", "60 fps", "Display sync", "Uncapped")]
    [string[]] $Modes = @("30 fps", "60 fps", "Display sync", "Uncapped"),
    [ValidateRange(3, 60)] [int] $Samples = 8,
    [string] $CaptureDirectory,
    [int] $AppPid
)

$ErrorActionPreference = "Stop"

function Find-ByName($root, $name) {
    $condition = [PropertyCondition]::new([AutomationElement]::NameProperty, $name)
    $root.FindFirst([TreeScope]::Descendants, $condition)
}

if ($AppPid) {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
    $app = [Diagnostics.Process]::GetProcessById($AppPid)
    $mode = $Modes[0]
    $process = [PropertyCondition]::new([AutomationElement]::ProcessIdProperty, $AppPid)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($app.HasExited -or $clock.Elapsed.TotalSeconds -gt 15) { throw "Shader Studio failed to start." }
        Start-Sleep -Milliseconds 100
        foreach ($window in [AutomationElement]::RootElement.FindAll([TreeScope]::Children, $process)) {
            if (Find-ByName $window "Shader Studio") { $root = $window; break }
        }
    } until ($root)
    if ($Study -ne "Cursor Field") {
        $tab = Find-ByName $root $Study
        $tab.GetCurrentPattern([SelectionItemPattern]::Pattern).Select()
    }
    $button = Find-ByName $root $mode
    if (!$button) { throw "Missing pacing button '$mode'." }
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
    # Allow two complete 500 ms stats windows after switching. Space reads
    # far enough apart to avoid repeatedly sampling a single update.
    Start-Sleep -Milliseconds 1200
    if (!(Find-ByName $root "Pacing: $mode")) {
        throw "Shader Studio did not select '$mode'."
    }
    $selected = (Find-ByName $root $Study).GetCurrentPattern([SelectionItemPattern]::Pattern)
    if (!$selected.Current.IsSelected) { throw "Shader Studio did not select '$Study'." }
    $clock.Restart()
    $text = [PropertyCondition]::new([AutomationElement]::ControlTypeProperty, [ControlType]::Text)
    $rates = for ($i = 0; $i -lt $Samples; $i++) {
        Start-Sleep -Milliseconds 550
        $labels = foreach ($element in $root.FindAll([TreeScope]::Descendants, $text)) { $element.Current.Name }
        $badge = @($labels -match '^Render rate:')
        if ($badge.Count -ne 1 -or $badge[0] -notmatch '^Render rate: ([\d.,]+) fps .+ ms/frame$') {
            throw "Expected one live frame rate for $mode. Saw: $($labels -join ', ')"
        }
        [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    }
    $summary = $rates | Measure-Object -Average -Minimum -Maximum
    if ($summary.Minimum -le 0) { throw "Shader Studio reported no render progress for $mode." }
    Write-Host ("{0}, {1}, {2} samples over {3:F2}s: mean {4:F1} fps, range {5:F1}..{6:F1}" -f
        $Study, $mode, $Samples, $clock.Elapsed.TotalSeconds, $summary.Average, $summary.Minimum, $summary.Maximum)
    $root.GetCurrentPattern([WindowPattern]::Pattern).Close()
    exit 0
}

Add-Type -Path (Join-Path $PSScriptRoot "accessibility/PrivateDesktop.cs")
$path = (Resolve-Path -LiteralPath $Executable).Path
$directory = Split-Path $path
$desktop = [RocPrivateDesktop]::new()
$oldObserve = $env:ROC_HOST_OBSERVE
$oldMotion = $env:ROC_HOST_ANIMATIONS
try {
    $env:ROC_HOST_OBSERVE = $null
    $env:ROC_HOST_ANIMATIONS = '1'
    foreach ($mode in $Modes) {
        $command = '"{0}"' -f $path
        if ($CaptureDirectory) {
            $destination = New-Item -Path $CaptureDirectory -ItemType Directory -Force
            $capture = Join-Path $destination.FullName "$Study-$mode-$([guid]::NewGuid()).db"
            $command = '"{0}" "--host-observe={1}" --host-observe-detail=standard' -f $path, $capture
        }
        $app = $desktop.Start($command, $directory)
        $client = $null
        try {
            $arguments = 'powershell.exe -NoProfile -Mta -File "{0}" -AppPid {1} -Study "{2}" -Modes "{3}" -Samples {4}' -f
                $PSCommandPath, $app.Id, $Study, $mode, $Samples
            $client = $desktop.Start($arguments, $directory)
            if (!$client.WaitForExit(30000 + 1000 * $Samples)) { throw "UI Automation timed out for $mode." }
            if ($client.ExitCode -ne 0) { throw "Probe failed for $mode." }
            if (!$app.WaitForExit(10000) -or $app.ExitCode -ne 0) { throw "Shader Studio failed to close." }
            if ($CaptureDirectory) {
                python (Join-Path $PSScriptRoot "shader-throughput.py") $capture --seconds ($Samples / 2)
                if ($LASTEXITCODE -ne 0) { throw "Could not measure shader worker timings." }
            }
        } finally {
            foreach ($child in @($app, $client)) {
                if (!$child) { continue }
                if (!$child.HasExited) { $child.Kill(); [void] $child.WaitForExit(2000) }
                $child.Dispose()
            }
        }
    }
} finally {
    $env:ROC_HOST_OBSERVE = $oldObserve
    $env:ROC_HOST_ANIMATIONS = $oldMotion
    $desktop.Dispose()
}
