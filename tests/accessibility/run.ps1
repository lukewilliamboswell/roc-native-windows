param(
    [string] $Roc = "roc",
    [ValidateSet("x64mingw", "arm64mingw")] [string] $Target,
    [ValidateSet("dev", "size", "speed")] [string] $BuildProfile = "dev",
    # Headless runs on a private desktop that real input can't reach. Full
    # drives the real input desktop with SendInput and foreground changes,
    # so it only runs when asked for.
    [ValidateSet("Headless", "Full")] [string] $Mode = "Headless",
    [ValidateSet("counter", "media-player", "todos", "files", "http", "workers", "progress", "fluent", "graphics", "business-dashboard", "virtual-grid")] [string[]] $Example,
    [string] $Player,
    [switch] $FreshPlayer,
    [string] $BuiltApps,
    # Each probe runs with the app's animations forced on and forced off
    # (ROC_HOST_ANIMATIONS), so results never depend on this machine's
    # setting. System uses the OS setting instead.
    [ValidateSet("Both", "On", "Off", "System")] [string] $Motion = "Both",
    [int] $AppPid,
    [string] $Check
)

$ErrorActionPreference = "Stop"
if ($AppPid -gt 0) {
    try {
        Add-Type -AssemblyName "UIAutomationClient", "UIAutomationTypes", "WindowsBase"
        $references = @(
            "System.dll", "System.Core.dll",
            [System.Windows.Automation.AutomationElement].Assembly.Location,
            [System.Windows.Automation.AutomationElementIdentifiers].Assembly.Location,
            [System.Windows.Rect].Assembly.Location
        )
        Add-Type -Path (Join-Path $PSScriptRoot "Probe.cs") -ReferencedAssemblies $references
        $probeMode = if ($Mode -eq "Headless") { [ProbeMode]::Headless } else { [ProbeMode]::Full }
        [RocWindowsAccessibility]::Check([Diagnostics.Process]::GetProcessById($AppPid), $Check, $probeMode)
        exit 0
    } catch {
        [Console]::Error.WriteLine("$Check accessibility check failed ($Mode).")
        [Console]::Error.WriteLine($_.Exception.ToString())
        exit 1
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class RocDesktopSession {
    private const uint DesktopReadObjects = 0x0001;

    public static bool CanOpenInputDesktop() {
        IntPtr desktop = OpenInputDesktop(0, false, DesktopReadObjects);
        if (desktop == IntPtr.Zero) return false;
        CloseDesktop(desktop);
        return true;
    }

    public static bool HasForegroundWindow() {
        return GetForegroundWindow() != IntPtr.Zero;
    }

    public static uint ForegroundProcessId() {
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return 0;
        uint processId;
        GetWindowThreadProcessId(fg, out processId);
        return processId;
    }

    public static uint DismissOverlay(uint processId) {
        if (ForegroundProcessId() != processId) return 0;
        var keyUp = EscapeKey(2); // KEYEVENTF_KEYUP
        var size = Marshal.SizeOf(typeof(Input));
        var sent = SendInput(2, new[] { EscapeKey(0), keyUp }, size);
        if (sent == 1) SendInput(1, new[] { keyUp }, size);
        return sent;
    }

    private static Input EscapeKey(uint flags) {
        return new Input {
            Type = 1,
            Data = new InputData {
                Keyboard = new KeyboardInput { Key = 0x1b, Flags = flags }
            }
        };
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Input { public uint Type; public InputData Data; }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputData {
        [FieldOffset(0)] public KeyboardInput Keyboard;
        [FieldOffset(0)] public MouseInput Mouse;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardInput { public ushort Key, Scan; public uint Flags, Time; public UIntPtr Extra; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseInput { public int X, Y; public uint Data, Flags, Time; public UIntPtr Extra; }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr OpenInputDesktop(uint flags, [MarshalAs(UnmanagedType.Bool)] bool inherit, uint desiredAccess);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("user32.dll")]
    private static extern uint SendInput(uint count, [In] Input[] inputs, int size);
}
'@

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;

// A desktop of this window station that is never the input desktop: the
// user's keyboard and mouse can't reach windows on it and they never show
// on screen. Headless probes start the app and the UIA client on it.
public sealed class RocPrivateDesktop : IDisposable {
    private const uint DesktopAllAccess = 0x01FF | 0x000F0000;
    private const int StartfUseStdHandles = 0x00000100;
    private const uint HandleFlagInherit = 0x00000001;
    private IntPtr handle;
    public readonly string Name;

    public RocPrivateDesktop() {
        Name = "roc-native-windows-probe-" + Guid.NewGuid().ToString("N");
        handle = CreateDesktopW(Name, IntPtr.Zero, IntPtr.Zero, 0, DesktopAllAccess, IntPtr.Zero);
        if (handle == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateDesktop");
    }

    // Start a process on this desktop. It inherits the environment and this
    // console's standard handles, so its output reaches the same log.
    public System.Diagnostics.Process Start(string commandLine, string directory) {
        var info = new StartupInfo();
        info.cb = Marshal.SizeOf(typeof(StartupInfo));
        info.lpDesktop = Name;
        info.dwFlags = StartfUseStdHandles;
        info.hStdInput = Inheritable(GetStdHandle(-10));
        info.hStdOutput = Inheritable(GetStdHandle(-11));
        info.hStdError = Inheritable(GetStdHandle(-12));
        ProcessInformation process;
        if (!CreateProcessW(null, commandLine, IntPtr.Zero, IntPtr.Zero, true, 0, IntPtr.Zero, directory, ref info, out process))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcess " + commandLine);
        CloseHandle(process.hThread);
        try {
            // Open the Process (and its handle) while ours still pins the
            // process, so its exit code stays readable.
            var started = System.Diagnostics.Process.GetProcessById(process.dwProcessId);
            var pinned = started.Handle;
            return started;
        } finally {
            CloseHandle(process.hProcess);
        }
    }

    private static IntPtr Inheritable(IntPtr std) {
        if (std != IntPtr.Zero && std != new IntPtr(-1)) SetHandleInformation(std, HandleFlagInherit, HandleFlagInherit);
        return std;
    }

    public void Dispose() {
        if (handle != IntPtr.Zero) { CloseDesktop(handle); handle = IntPtr.Zero; }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr mode, uint flags, uint access, IntPtr attributes);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string application, string commandLine, IntPtr processAttributes, IntPtr threadAttributes,
        bool inheritHandles, uint flags, IntPtr environment, string directory, ref StartupInfo startup, out ProcessInformation information);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int which);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetHandleInformation(IntPtr handle, uint mask, uint flags);
}
'@

function Test-InteractiveDesktopUnlocked {
    if (-not [Environment]::UserInteractive) { return $false }
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    if ($session -le 0) { return $false }
    if (-not [RocDesktopSession]::CanOpenInputDesktop()) { return $false }
    $logonUi = @(Get-Process -Name "LogonUI" -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    if ($logonUi.Count -gt 0) { return $false }
    if (-not [RocDesktopSession]::HasForegroundWindow()) { return $false }
    return $true
}

function Clear-DesktopOverlays {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $isHostedRunner = ($env:GITHUB_ACTIONS -eq "true" -and $env:RUNNER_ENVIRONMENT -eq "github-hosted")
    if ($isHostedRunner) {
        try {
            $policy = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE"
            New-Item -Path $policy -Force | Out-Null
            New-ItemProperty -Path $policy -Name DisablePrivacyExperience -PropertyType DWord -Value 1 -Force | Out-Null
        } catch {
            Write-Output "Could not update OOBE privacy policy key: $_"
        }
    }

    $deadline = [Diagnostics.Stopwatch]::StartNew()
    $clear = [Diagnostics.Stopwatch]::StartNew()
    $settleSeconds = if ($isHostedRunner) { 2.0 } else { 0.0 }
    while ($deadline.Elapsed.TotalSeconds -lt 20) {
        $foregroundId = [RocDesktopSession]::ForegroundProcessId()
        $foreground = if ($foregroundId) { Get-Process -Id $foregroundId -ErrorAction SilentlyContinue }
        $blocked = $false
        if ($foreground -and $foreground.SessionId -eq $session) {
            if ($foreground.ProcessName -eq "WWAHost") {
                $blocked = $true
                $clear.Restart()
                [void] $foreground.Handle
                if ([RocDesktopSession]::ForegroundProcessId() -eq $foreground.Id -and -not $foreground.HasExited) {
                    Write-Output "Closing foreground WWAHost overlay (PID $foregroundId)."
                    $foreground.Kill()
                    [void] $foreground.WaitForExit(3000)
                }
            } elseif ($foreground.ProcessName -in @("StartMenuExperienceHost", "SearchHost")) {
                $blocked = $true
                $clear.Restart()
                Write-Output "Dismissing foreground $($foreground.ProcessName) overlay (PID $foregroundId)."
                [void] [RocDesktopSession]::DismissOverlay($foreground.Id)
            }
        }
        if (-not $blocked -and $clear.Elapsed.TotalSeconds -ge $settleSeconds) {
            return
        }
        Start-Sleep -Milliseconds 250
    }
    Write-Warning "A desktop overlay (WWAHost, StartMenuExperienceHost, or SearchHost) remained in the foreground."
}

if ($Mode -eq "Full") {
    if (-not (Test-InteractiveDesktopUnlocked)) {
        throw "An interactive, unlocked Windows desktop is required for Full UI Automation verification. Use -Mode Headless."
    }
    $effectiveMode = "Full"
    Write-Output "Running Tier 1 + Tier 2 Full UI Automation checks on the input desktop; they take the keyboard and mouse."
} else {
    $effectiveMode = "Headless"
    Write-Output "Running Tier 1 Headless COM UIA checks on a private desktop."
}

if ($effectiveMode -eq "Full") {
    Clear-DesktopOverlays
}

if (-not $Target) {
    $Target = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64" -or $env:PROCESSOR_ARCHITEW6432 -eq "ARM64") { "arm64mingw" } else { "x64mingw" }
}
if (-not $Example) {
    $Example = @("counter", "media-player", "todos", "files", "http", "workers", "progress", "fluent", "graphics", "business-dashboard", "virtual-grid")
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
if ($BuiltApps) {
    if ($Player) { throw "-Player and -BuiltApps cannot be combined." }
    $BuiltApps = (Resolve-Path -LiteralPath $BuiltApps).Path
}
$env:ROC_WINDOWS_ROC = $Roc
$windows = Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
Write-Output "Windows build $($windows.CurrentBuild).$($windows.UBR), app target $Target, mode $effectiveMode"

$motions = switch ($Motion) {
    "Both" { @("1", "0") }
    "On" { @("1") }
    "Off" { @("0") }
    "System" { @($null) }
}

function Invoke-ExampleProbe($name, $directory, $tool, $label, $builtDirectory) {
    Push-Location -LiteralPath $directory
    try {
        if (-not $builtDirectory) {
            if ($tool) {
                & $Roc $tool -- build --target $Target --profile $BuildProfile
            } else {
                & $Roc run windows build --target $Target --profile $BuildProfile
            }
            if ($LASTEXITCODE -ne 0) { throw "Could not build $label for $Target." }
            $builtDirectory = "build/$Target"
        }
        $exe = @(Get-ChildItem -LiteralPath $builtDirectory -File -Filter "*.exe")
        if ($exe.Count -ne 1) { throw "Expected exactly one built executable for $label in $builtDirectory." }
        foreach ($animations in $motions) {
            Invoke-ProbeRun $name $directory $label $exe[0].FullName $animations
        }
    } finally {
        Pop-Location
    }
}

function Invoke-ProbeRun($name, $directory, $label, $exePath, $animations) {
    $motionLabel = switch ($animations) { "1" { "motion on" } "0" { "motion off" } default { "system motion" } }
    $savedAnimations = $env:ROC_HOST_ANIMATIONS
    $env:ROC_HOST_ANIMATIONS = $animations
    try {
        # The app inherits this shell's environment. Clear the observatory
        # variables for its launch only, so a probe never records into the
        # default observatory under %LOCALAPPDATA%.
        $observe = $env:ROC_HOST_OBSERVE
        $observeDetail = $env:ROC_HOST_OBSERVE_DETAIL
        try {
            $env:ROC_HOST_OBSERVE = $null
            $env:ROC_HOST_OBSERVE_DETAIL = $null
            $app = if ($privateDesktop) {
                $privateDesktop.Start(('"' + $exePath + '"'), $directory)
            } else {
                Start-Process -FilePath $exePath -WorkingDirectory $directory -PassThru
            }
        } finally {
            $env:ROC_HOST_OBSERVE = $observe
            $env:ROC_HOST_OBSERVE_DETAIL = $observeDetail
        }
        $probe = $null
        try {
            $probeArguments = @(
                "-NoProfile", "-Mta", "-File", ('"' + $PSCommandPath + '"'),
                "-AppPid", $app.Id, "-Check", $name, "-Mode", $effectiveMode
            )
            $probe = if ($privateDesktop) {
                $privateDesktop.Start("powershell.exe " + ($probeArguments -join " "), $directory)
            } else {
                Start-Process -FilePath "powershell.exe" -ArgumentList $probeArguments -WorkingDirectory $directory -NoNewWindow -PassThru
            }
            [void] $probe.Handle
            if (-not $probe.WaitForExit(60000)) { throw "$label UI Automation client exceeded 60 seconds ($motionLabel)." }
            if ($probe.ExitCode -ne 0) { throw "$label UI Automation client exited with code $($probe.ExitCode) ($motionLabel)." }
            Write-Output "PASS $label accessibility ($Target, $effectiveMode, $motionLabel)"
        } finally {
            if ($probe -and -not $probe.HasExited) {
                $probe.Kill()
                [void] $probe.WaitForExit(2000)
            }
            if (-not $app.HasExited) {
                [void] $app.CloseMainWindow()
                if (-not $app.WaitForExit(2000)) {
                    $app.Kill()
                    [void] $app.WaitForExit(2000)
                }
            }
        }
    } finally {
        $env:ROC_HOST_ANIMATIONS = $savedAnimations
    }
}

$launcher = Join-Path $repo "cli/windows.roc"
$privateDesktop = if ($effectiveMode -eq "Headless") { [RocPrivateDesktop]::new() }
$failures = @()
foreach ($name in $Example) {
    try {
        if ($Player -and $name -eq "media-player") {
            $directory = (Resolve-Path $Player).Path
            Invoke-ExampleProbe $name $directory $null "supplied media player"
        } else {
            $directory = if ($name -eq "progress") {
                Join-Path $PSScriptRoot "progress"
            } elseif ($name -eq "virtual-grid") {
                Join-Path $PSScriptRoot "virtual-grid"
            } elseif ($name -eq "todos") {
                Join-Path $repo "tests/todos-fixture"
            } elseif ($name -eq "workers") {
                Join-Path $repo "tests/workers-fixture"
            } else {
                Join-Path $repo "examples/$name"
            }
            $label = if ($name -eq "progress") {
                "determinate progress fixture"
            } elseif ($name -eq "virtual-grid") {
                "virtualized 100k-row grid fixture"
            } else {
                $name
            }
            $builtDirectory = if ($BuiltApps) { Join-Path $BuiltApps $name }
            Invoke-ExampleProbe $name $directory $launcher $label $builtDirectory
        }
    } catch {
        $failures += "$name ($Target, $effectiveMode): $_"
    }
}

if ($FreshPlayer) {
    $scratch = Join-Path $repo "build/accessibility-$([Guid]::NewGuid().ToString('N'))"
    $directory = Join-Path $scratch "media-player"
    try {
        if ($BuiltApps) {
            $directory = Join-Path $BuiltApps "fresh-player"
            Invoke-ExampleProbe "media-player" $directory $null "fresh media player" $directory
        } else {
            Push-Location $repo
            try {
                & $Roc $launcher -- init --platform platform/main.roc $directory
                if ($LASTEXITCODE -ne 0) { throw "Could not initialize the fresh Aurora project." }
            } finally {
                Pop-Location
            }
            Invoke-ExampleProbe "media-player" $directory $launcher "fresh media player"
        }
    } catch {
        $failures += "fresh media player ($Target, $effectiveMode): $_"
    } finally {
        if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
    }
}

if ($privateDesktop) { $privateDesktop.Dispose() }

if ($failures.Count -gt 0) {
    throw "UI Automation verification failed:`n$($failures -join "`n")"
}
