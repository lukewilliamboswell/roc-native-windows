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
