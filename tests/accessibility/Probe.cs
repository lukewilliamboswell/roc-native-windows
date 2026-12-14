using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

public enum ProbeMode
{
    Headless,
    Full
}

public enum UiaNotificationKind
{
    ItemAdded = 0,
    ItemRemoved = 1,
    ActionCompleted = 2,
    ActionAborted = 3,
    Other = 4
}

public enum UiaNotificationProcessing
{
    ImportantAll = 0,
    ImportantMostRecent = 1,
    All = 2,
    MostRecent = 3,
    CurrentThenMostRecent = 4,
    ImportantCurrentThenMostRecent = 5
}

[StructLayout(LayoutKind.Sequential)]
public struct UiaNativePoint
{
    public int X;
    public int Y;
}

[StructLayout(LayoutKind.Sequential)]
public struct UiaNativeRect
{
    public int Left;
    public int Top;
    public int Right;
    public int Bottom;
}

[ComImport, Guid("E22AD333-B25F-460C-83D0-0581107395C9")]
public class CUIAutomation8
{
}

[ComImport, Guid("352ffba8-0973-437c-a61f-f64cafd81df9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationCondition
{
}

[ComImport, Guid("14314595-b4bc-4055-95f2-58f2e42c9855"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationElementArray
{
    int Length { get; }
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement GetElement(int index);
}

[ComImport, Guid("146c3c17-f12e-4e22-8c27-f894b9b79c69"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationEventHandler
{
    void HandleAutomationEvent(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement sender,
        int eventId);
}

[ComImport, Guid("C7CB2637-E6C2-4D0C-85DE-4948C02175C7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationNotificationEventHandler
{
    void HandleNotificationEvent(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement sender,
        UiaNotificationKind notificationKind,
        UiaNotificationProcessing notificationProcessing,
        [MarshalAs(UnmanagedType.BStr)] string displayString,
        [MarshalAs(UnmanagedType.BStr)] string activityId);
}

[ComImport, Guid("c690fdb2-27a8-423c-812d-429773c9084e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationItemContainerPattern
{
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement FindItemByProperty(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement pStartAfter,
        int propertyId,
        [MarshalAs(UnmanagedType.Struct)] object value);
}

[ComImport, Guid("6ba3d7a6-04cf-4f11-8793-a8d1cde9969f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationVirtualizedItemPattern
{
    void Realize();
}

[ComImport, Guid("414c3cdc-856b-4f5b-8538-3131c6302550"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationGridPattern
{
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement GetItem(int row, int column);
    int CurrentRowCount { get; }
    int CurrentColumnCount { get; }
    int CachedRowCount { get; }
    int CachedColumnCount { get; }
}

[ComImport, Guid("620e691c-ea96-4710-a850-754b24ce2417"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationTablePattern
{
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCurrentRowHeaders();
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCurrentColumnHeaders();
    int CurrentRowOrColumnMajor { get; }
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCachedRowHeaders();
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCachedColumnHeaders();
    int CachedRowOrColumnMajor { get; }
}

[ComImport, Guid("0b964eb3-ef2e-4464-9c79-61d61737a27e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationTableItemPattern
{
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCurrentRowHeaderItems();
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCurrentColumnHeaderItems();
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCachedRowHeaderItems();
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray GetCachedColumnHeaderItems();
}

[ComImport, Guid("88f4d42a-e881-459d-a77c-73bbbb7e02dc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationScrollPattern
{
    void Scroll(int horizontalAmount, int verticalAmount);
    void SetScrollPercent(double horizontalPercent, double verticalPercent);
    double CurrentHorizontalScrollPercent { get; }
    double CurrentVerticalScrollPercent { get; }
    double CurrentHorizontalViewSize { get; }
    double CurrentVerticalViewSize { get; }
    bool CurrentHorizontallyScrollable { [return: MarshalAs(UnmanagedType.Bool)] get; }
    bool CurrentVerticallyScrollable { [return: MarshalAs(UnmanagedType.Bool)] get; }
    double CachedHorizontalScrollPercent { get; }
    double CachedVerticalScrollPercent { get; }
    double CachedHorizontalViewSize { get; }
    double CachedVerticalViewSize { get; }
    bool CachedHorizontallyScrollable { [return: MarshalAs(UnmanagedType.Bool)] get; }
    bool CachedVerticallyScrollable { [return: MarshalAs(UnmanagedType.Bool)] get; }
}

[ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomationElement
{
    // [0]
    void SetFocus();
    // [1]
    [return: MarshalAs(UnmanagedType.SafeArray, SafeArraySubType = VarEnum.VT_I4)]
    int[] GetRuntimeId();
    // [2]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement FindFirst(int scope, [MarshalAs(UnmanagedType.Interface)] IUIAutomationCondition condition);
    // [3]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElementArray FindAll(int scope, [MarshalAs(UnmanagedType.Interface)] IUIAutomationCondition condition);
    // [4]
    void _FindFirstBuildCache();
    // [5]
    void _FindAllBuildCache();
    // [6]
    void _BuildUpdatedCache();
    // [7]
    [return: MarshalAs(UnmanagedType.Struct)]
    object GetCurrentPropertyValue(int propertyId);
    // [8]
    [return: MarshalAs(UnmanagedType.Struct)]
    object GetCurrentPropertyValueEx(int propertyId, [MarshalAs(UnmanagedType.Bool)] bool ignoreDefaultValue);
    // [9]
    void _GetCachedPropertyValue();
    // [10]
    void _GetCachedPropertyValueEx();
    // [11]
    void _GetCurrentPatternAs();
    // [12]
    void _GetCachedPatternAs();
    // [13]
    [return: MarshalAs(UnmanagedType.IUnknown)]
    object GetCurrentPattern(int patternId);
    // [14]
    void _GetCachedPattern();
    // [15]
    void _GetCachedParent();
    // [16]
    void _GetCachedChildren();
    // [17]
    int CurrentProcessId { get; }
    // [18]
    int CurrentControlType { get; }
    // [19]
    string CurrentLocalizedControlType { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [20]
    string CurrentName { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [21]
    string CurrentAcceleratorKey { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [22]
    string CurrentAccessKey { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [23]
    bool CurrentHasKeyboardFocus { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [24]
    bool CurrentIsKeyboardFocusable { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [25]
    bool CurrentIsEnabled { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [26]
    string CurrentAutomationId { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [27]
    string CurrentClassName { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [28]
    string CurrentHelpText { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [29]
    int CurrentCulture { get; }
    // [30]
    bool CurrentIsControlElement { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [31]
    bool CurrentIsContentElement { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [32]
    bool CurrentIsPassword { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [33]
    IntPtr CurrentNativeWindowHandle { get; }
    // [34]
    string CurrentItemType { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [35]
    bool CurrentIsOffscreen { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [36]
    int CurrentOrientation { get; }
    // [37]
    string CurrentFrameworkId { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [38]
    bool CurrentIsRequiredForForm { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [39]
    string CurrentItemStatus { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [40]
    UiaNativeRect CurrentBoundingRectangle { get; }
    // [41]
    IUIAutomationElement CurrentLabeledBy { [return: MarshalAs(UnmanagedType.Interface)] get; }
    // [42]
    string CurrentAriaRole { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [43]
    string CurrentAriaProperties { [return: MarshalAs(UnmanagedType.BStr)] get; }
    // [44]
    bool CurrentIsDataValidForForm { [return: MarshalAs(UnmanagedType.Bool)] get; }
    // [45]
    IUIAutomationElementArray CurrentControllerFor { [return: MarshalAs(UnmanagedType.Interface)] get; }
    // [46]
    IUIAutomationElementArray CurrentDescribedBy { [return: MarshalAs(UnmanagedType.Interface)] get; }
    // [47]
    IUIAutomationElementArray CurrentFlowsTo { [return: MarshalAs(UnmanagedType.Interface)] get; }
    // [48]
    string CurrentProviderDescription { [return: MarshalAs(UnmanagedType.BStr)] get; }
}

[ComImport, Guid("25F700C8-D816-4057-A9DC-3CBDEE77E256"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IUIAutomation5
{
    // --- IUIAutomation (slots 0..54) ---
    // [0]
    [return: MarshalAs(UnmanagedType.Bool)]
    bool CompareElements(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement el1,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement el2);
    // [1]
    [return: MarshalAs(UnmanagedType.Bool)]
    bool CompareRuntimeIds(
        [MarshalAs(UnmanagedType.SafeArray, SafeArraySubType = VarEnum.VT_I4)] int[] runtimeId1,
        [MarshalAs(UnmanagedType.SafeArray, SafeArraySubType = VarEnum.VT_I4)] int[] runtimeId2);
    // [2]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement GetRootElement();
    // [3]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement ElementFromHandle(IntPtr hwnd);
    // [4]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement ElementFromPoint(UiaNativePoint pt);
    // [5]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationElement GetFocusedElement();
    // [6]
    void _GetRootElementBuildCache();
    // [7]
    void _ElementFromHandleBuildCache();
    // [8]
    void _ElementFromPointBuildCache();
    // [9]
    void _GetFocusedElementBuildCache();
    // [10]
    void _CreateTreeWalker();
    // [11]
    void _get_ControlViewWalker();
    // [12]
    void _get_ContentViewWalker();
    // [13]
    void _get_RawViewWalker();
    // [14]
    void _get_RawViewCondition();
    // [15]
    void _get_ControlViewCondition();
    // [16]
    void _get_ContentViewCondition();
    // [17]
    void _CreateCacheRequest();
    // [18]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationCondition CreateTrueCondition();
    // [19]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationCondition CreateFalseCondition();
    // [20]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationCondition CreatePropertyCondition(int propertyId, [MarshalAs(UnmanagedType.Struct)] object value);
    // [21]
    void _CreatePropertyConditionEx();
    // [22]
    [return: MarshalAs(UnmanagedType.Interface)]
    IUIAutomationCondition CreateAndCondition(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationCondition condition1,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationCondition condition2);
    // [23]
    void _CreateAndConditionFromArray();
    // [24]
    void _CreateAndConditionFromNativeArray();
    // [25]
    void _CreateOrCondition();
    // [26]
    void _CreateOrConditionFromArray();
    // [27]
    void _CreateOrConditionFromNativeArray();
    // [28]
    void _CreateNotCondition();
    // [29]
    void AddAutomationEventHandler(
        int eventId,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement element,
        int scope,
        IntPtr cacheRequest,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationEventHandler handler);
    // [30]
    void RemoveAutomationEventHandler(
        int eventId,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement element,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationEventHandler handler);
    // [31]
    void _AddPropertyChangedEventHandlerNativeArray();
    // [32]
    void _AddPropertyChangedEventHandler();
    // [33]
    void _RemovePropertyChangedEventHandler();
    // [34]
    void _AddStructureChangedEventHandler();
    // [35]
    void _RemoveStructureChangedEventHandler();
    // [36]
    void _AddFocusChangedEventHandler();
    // [37]
    void _RemoveFocusChangedEventHandler();
    // [38]
    void RemoveAllEventHandlers();
    // [39]
    void _IntNativeArrayToSafeArray();
    // [40]
    void _IntSafeArrayToNativeArray();
    // [41]
    void _RectToVariant();
    // [42]
    void _VariantToRect();
    // [43]
    void _SafeArrayToRectNativeArray();
    // [44]
    void _CreateProxyFactoryEntry();
    // [45]
    void _get_ProxyFactoryMapping();
    // [46]
    void _GetPropertyProgrammaticName();
    // [47]
    void _GetPatternProgrammaticName();
    // [48]
    void _PollForPotentialSupportedPatterns();
    // [49]
    void _PollForPotentialSupportedProperties();
    // [50]
    void _CheckNotSupported();
    // [51]
    void _get_ReservedNotSupportedValue();
    // [52]
    void _get_ReservedMixedAttributeValue();
    // [53]
    void _ElementFromIAccessible();
    // [54]
    void _ElementFromIAccessibleBuildCache();
    // --- IUIAutomation2 (slots 55..60) ---
    // [55]
    bool AutoSetFocus { [return: MarshalAs(UnmanagedType.Bool)] get; [param: MarshalAs(UnmanagedType.Bool)] set; }
    // [57]
    uint ConnectionTimeout { get; set; }
    // [59]
    uint TransactionTimeout { get; set; }
    // --- IUIAutomation3 (slots 61..62) ---
    // [61]
    void _AddTextEditTextChangedEventHandler();
    // [62]
    void _RemoveTextEditTextChangedEventHandler();
    // --- IUIAutomation4 (slots 63..64) ---
    // [63]
    void _AddChangesEventHandler();
    // [64]
    void _RemoveChangesEventHandler();
    // --- IUIAutomation5 (slots 65..66) ---
    // [65]
    void AddNotificationEventHandler(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement element,
        int scope,
        IntPtr cacheRequest,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationNotificationEventHandler handler);
    // [66]
    void RemoveNotificationEventHandler(
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationElement element,
        [MarshalAs(UnmanagedType.Interface)] IUIAutomationNotificationEventHandler handler);
}

public static class RocWindowsAccessibility
{
    private const int TreeScopeElement = 1;
    private const int TreeScopeDescendants = 4;
    private const int TreeScopeSubtree = 7;

    private const int UiaScrollPatternId = 10004;
    private const int UiaGridPatternId = 10006;
    private const int UiaTablePatternId = 10012;
    private const int UiaTableItemPatternId = 10013;
    private const int UiaItemContainerPatternId = 10019;
    private const int UiaVirtualizedItemPatternId = 10020;

    private const int UiaMenuOpenedEventId = 20003;
    private const int UiaMenuClosedEventId = 20007;
    private const int UiaWindowOpenedEventId = 20016;
    private const int UiaLiveRegionChangedEventId = 20024;

    private const int UiaRuntimeIdPropertyId = 30000;
    private const int UiaControlTypePropertyId = 30003;
    private const int UiaNamePropertyId = 30005;
    private const int UiaValueValuePropertyId = 30045;
    private const int UiaPositionInSetPropertyId = 30152;
    private const int UiaSizeOfSetPropertyId = 30153;
    private const int UiaFullDescriptionPropertyId = 30159;

    private const int UiaButtonControlTypeId = 50000;
    private const int UiaImageControlTypeId = 50006;
    private const int UiaDataGridControlTypeId = 50028;
    private const int UiaDocumentControlTypeId = 50030;
    private const int UiaPaneControlTypeId = 50033;

    private static readonly HashSet<string> ExcludedOverlayClasses = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "UAC_InputIndicatorOverlayWnd",
        "IME",
        "MSCTFIME UI",
        "CiceroUIWndFrame",
        "ApplicationFrameWindow"
    };

    public static void Check(Process process, string example)
    {
        Check(process, example, ProbeMode.Full);
    }

    public static void Check(Process process, string example, bool interactiveMode)
    {
        Check(process, example, interactiveMode ? ProbeMode.Full : ProbeMode.Headless);
    }

    public static void Check(Process process, string example, ProbeMode mode)
    {
        Require(Thread.CurrentThread.GetApartmentState() == ApartmentState.MTA,
                "The UI Automation client requires an MTA thread.");
        bool interactive = mode == ProbeMode.Full;
        using (var client = Process.GetCurrentProcess())
        {
            ushort native;
            var appMachine = ProcessMachine(process, out native);
            var clientMachine = ProcessMachine(client, out native);
            Console.WriteLine("OS {0}, app {1}, UI Automation client {2}, session {3}, mode {4}",
                MachineName(native), MachineName(appMachine), MachineName(clientMachine), client.SessionId, mode);
        }

        var uia = (IUIAutomation5)new CUIAutomation8();
        if (!interactive)
        {
            try { uia.AutoSetFocus = false; }
            catch (COMException) {}
        }

        var window = WaitForMainWindow(process);
        try
        {
            if (interactive && NeedsForeground(example))
                EnsureForeground(window);

            switch (example)
            {
                case "counter": Counter(window, uia, interactive); break;
                case "starter": Starter(window, uia, interactive); break;
                case "todos": Todos(window, uia, interactive); break;
                case "files": Files(window, uia, interactive); break;
                case "http": Http(window, uia, interactive); break;
                case "progress": Progress(window, uia, interactive); break;
                case "workers": Workers(window, uia, interactive); break;
                case "appearance": Appearance(window, uia, interactive); break;
                case "fluent": Fluent(window, uia, interactive); break;
                case "graphics": Graphics(window, uia, interactive); break;
                case "service-operations": ServiceOperations(window); break;
                case "virtual-grid": VirtualGrid(window, uia, interactive); break;
                default: throw new ArgumentOutOfRangeException("example", "Unknown accessibility probe target: " + example);
            }
        }
        catch (Exception error)
        {
            if (interactive)
            {
                throw new InvalidOperationException(
                    error.Message + "\nDiagnostics: " + ForegroundWindowDetails() + "\n" + TreeSummary(window),
                    error);
            }
            throw;
        }
    }

    private static bool NeedsForeground(string example)
    {
        return example == "counter" || example == "starter" || example == "todos" || example == "files"
            || example == "http" || example == "workers" || example == "appearance"
            || example == "fluent" || example == "graphics" || example == "virtual-grid";
    }

    private static ushort ProcessMachine(Process process, out ushort nativeMachine)
    {
        ushort machine;
        if (!IsWow64Process2(process.Handle, out machine, out nativeMachine))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not query the process architecture.");
        return machine == 0 ? nativeMachine : machine;
    }

    private static string MachineName(ushort machine)
    {
        switch (machine)
        {
            case 0x014c: return "x86";
            case 0x8664: return "x64";
            case 0xaa64: return "ARM64";
            default: return "0x" + machine.ToString("x4");
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWow64Process2(IntPtr process, out ushort machine, out ushort nativeMachine);

    private static void EnsureForeground(AutomationElement window)
    {
        var expected = new IntPtr(window.Current.NativeWindowHandle);
        var appPid = window.Current.ProcessId;
        Require(expected != IntPtr.Zero, "The app's UI Automation root has no native window handle.");
        if (GetForegroundWindow() == expected) return;
        AllowSetForegroundWindow((uint)appPid);
        var activated = SetForegroundWindow(expected);
        WaitFor("the app owns the interactive desktop foreground", () =>
        {
            if (GetForegroundWindow() == expected) return window;
            SetForegroundWindow(expected);
            return null;
        }, () => String.Format("Expected HWND 0x{0:x}, PID {1}. SetForegroundWindow returned {2}. {3}",
            expected.ToInt64(), appPid, activated, ForegroundWindowDetails()));
    }

    private static string ForegroundWindowDetails()
    {
        var foreground = GetForegroundWindow();
        uint pid;
        GetWindowThreadProcessId(foreground, out pid);
        string processName = "unavailable";
        if (pid != 0)
        {
            try
            {
                using (var process = Process.GetProcessById((int)pid)) processName = process.ProcessName;
            }
            catch (ArgumentException) {}
            catch (InvalidOperationException) {}
            catch (Win32Exception) {}
        }
        var className = foreground == IntPtr.Zero ? "" : WindowClassName(foreground);
        return String.Format("Observed foreground HWND 0x{0:x} (class '{1}'), PID {2} ({3}).",
            foreground.ToInt64(), className, pid, processName);
    }

    private static string TreeSummary(AutomationElement root)
    {
        try
        {
            return String.Format("Root '{0}' (FrameworkId '{1}'). Buttons: {2}. Edits: {3}. Status: {4}.",
                root.Current.Name, root.Current.FrameworkId,
                Describe(root, ControlType.Button),
                Describe(root, ControlType.Edit),
                Describe(root, ControlType.StatusBar));
        }
        catch (Exception error) { return "Tree summary unavailable: " + error.Message; }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AllowSetForegroundWindow(uint processId);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindowVisible(IntPtr window);

    [DllImport("user32.dll")]
    private static extern IntPtr GetWindow(IntPtr window, uint command);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern int GetWindowLong(IntPtr window, int index);

    [DllImport("user32.dll", EntryPoint = "GetClassNameW", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr window, StringBuilder buffer, int maxCount);

    private static string WindowClassName(IntPtr hwnd)
    {
        var buffer = new StringBuilder(256);
        int written = GetClassName(hwnd, buffer, buffer.Capacity);
        return written > 0 ? buffer.ToString(0, written) : "";
    }

    private static AutomationElement WaitForMainWindow(Process process)
    {
        var candidate = WaitFor("visible app window", () =>
        {
            process.Refresh();
            Require(!process.HasExited, "Application exited before its visible window was ready.");
            return FindMainWindow(process);
        });

        var hwnd = new IntPtr(candidate.Current.NativeWindowHandle);
        var className = hwnd == IntPtr.Zero ? "" : WindowClassName(hwnd);
        string lastFrameworkId = "";
        string lastName = "";
        var watch = Stopwatch.StartNew();
        while (watch.ElapsedMilliseconds < 5000)
        {
            process.Refresh();
            Require(!process.HasExited, "Application exited while waiting for AccessKit activation.");
            try
            {
                var current = hwnd != IntPtr.Zero ? AutomationElement.FromHandle(hwnd) : candidate;
                lastFrameworkId = current.Current.FrameworkId ?? "";
                lastName = current.Current.Name ?? "";
                if (String.Equals(lastFrameworkId, "AccessKit", StringComparison.Ordinal))
                    return current;
            }
            catch (ElementNotAvailableException) {}
            Thread.Sleep(50);
        }

        throw new InvalidOperationException(String.Format(
            "Main window HWND 0x{0:x} (class '{1}', name '{2}') reported FrameworkId '{3}' instead of 'AccessKit' after 5s. " +
            "This indicates AccessKit WM_GETOBJECT activation failed or fell back to the default Win32 proxy.",
            hwnd.ToInt64(), className, lastName, lastFrameworkId));
    }

    private static AutomationElement FindMainWindow(Process process)
    {
        const uint GW_OWNER = 4;
        const int GWL_EXSTYLE = -20;
        const int WS_EX_TOOLWINDOW = 0x00000080;
        const int WS_EX_NOACTIVATE = 0x08000000;

        // Process.MainWindowHandle can return Windows 11 in-process system overlays
        // (such as UAC_InputIndicatorOverlayWnd, WS_EX_TOPMOST | WS_EX_NOACTIVATE)
        // or IME/shell host windows that sit above the app's own top-level window.
        AutomationElement found = null;
        EnumWindows((hwnd, _) =>
        {
            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid != (uint)process.Id) return true;
            if (!IsWindowVisible(hwnd) || GetWindow(hwnd, GW_OWNER) != IntPtr.Zero) return true;
            int exStyle = GetWindowLong(hwnd, GWL_EXSTYLE);
            if ((exStyle & (WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)) != 0) return true;
            var className = WindowClassName(hwnd);
            if (ExcludedOverlayClasses.Contains(className)) return true;
            try
            {
                var element = AutomationElement.FromHandle(hwnd);
                if (element.Current.ProcessId == process.Id
                    && !element.Current.IsOffscreen
                    && element.Current.ControlType == ControlType.Window)
                {
                    found = element;
                    return false;
                }
            }
            catch (ElementNotAvailableException) {}
            return true;
        }, IntPtr.Zero);
        return found;
    }

    // -------------------------------------------------------------------------
    // 1. Counter
    // -------------------------------------------------------------------------
    private static void Counter(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var decrease = Find(root, "Decrease", ControlType.Button);
        var reset = Find(root, "Reset", ControlType.Button);
        var increase = Find(root, "Increase", ControlType.Button);
        Require(decrease.Current.FrameworkId == "AccessKit",
                "Counter Decrease button did not report FrameworkId == 'AccessKit'.");
        Invoke(increase);
        Find(root, "Count: 1", ControlType.Text);

        if (interactive)
        {
            FocusControl(decrease);
            FocusControl(reset);
            FocusControl(increase);
            PostSpace(increase, root);
            Find(root, "Count: 2", ControlType.Text);
        }
    }

    // -------------------------------------------------------------------------
    // 2. Appearance
    // -------------------------------------------------------------------------
    private static void Appearance(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var dark = Find(root, "Dark", ControlType.RadioButton);
        var mode = Pattern<SelectionItemPattern>(dark, SelectionItemPattern.Pattern);
        Require(!mode.Current.IsSelected, "Dark mode is selected before the probe chooses it.");
        mode.Select();
        WaitFor("Dark mode is selected", () => mode.Current.IsSelected ? dark : null);

        var theme = Find(root, "Theme", ControlType.ComboBox);
        Require(theme.Current.IsEnabled, "The Theme combo box is disabled.");
        var themeExpand = Pattern<ExpandCollapsePattern>(theme, ExpandCollapsePattern.Pattern);
        themeExpand.Expand();
        WaitFor("Theme combo box expands", () =>
            themeExpand.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? theme : null);
        themeExpand.Collapse();
        WaitFor("Theme combo box collapses", () =>
            themeExpand.Current.ExpandCollapseState == ExpandCollapseState.Collapsed ? theme : null);

        var hue = Find(root, "Accent hue", ControlType.Slider);
        Require(!hue.Current.IsEnabled, "Accent hue is enabled before Custom accent is on.");
        ToggleSwitch(root, "Accent title bar", interactive);
        ToggleSwitch(root, "Custom palette", interactive);
        Find(root, "Notifications", ControlType.CheckBox);
        var pages = Find(root, "Sample pages", ControlType.Tab);
        // A badged tab is named by its label alone, without its badge filler.
        Find(pages, "Components", ControlType.TabItem);

        // Compare with Windows' own maximized rectangle on this monitor.
        // Checking IsZoomed alone misses a maximized window stuck at 800 x 600.
        var hwnd = new IntPtr(root.Current.NativeWindowHandle);
        var unbounded = CaptionCommand(hwnd, true);
        CaptionCommand(hwnd, false);
        Invoke(Find(root, "Compact 480\u00d7360..800\u00d7600", ControlType.Button));
        Find(root, "Active bounds: 480\u00d7360 .. 800\u00d7600 DIP (re-clamps live)", ControlType.Text);
        var compact = ClientSize(hwnd);
        var maximized = CaptionCommand(hwnd, true);
        Require(maximized == unbounded, "Maximize with compact bounds produced " + maximized
            + " instead of the monitor's maximized rectangle " + unbounded);
        var restored = CaptionCommand(hwnd, false);
        Require(restored == compact, "Restore produced " + restored + " instead of " + compact);
    }

    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hwnd);

    [StructLayout(LayoutKind.Sequential)]
    private struct ClientRect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")]
    private static extern bool GetClientRect(IntPtr hwnd, out ClientRect rect);

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, UIntPtr command,
        IntPtr data, uint flags, uint timeout, out UIntPtr result);

    private static System.Windows.Size ClientSize(IntPtr hwnd)
    {
        ClientRect rect;
        Require(GetClientRect(hwnd, out rect), "Could not read the window's client area.");
        return new System.Windows.Size(rect.Right - rect.Left, rect.Bottom - rect.Top);
    }

    private static System.Windows.Size CaptionCommand(IntPtr hwnd, bool maximize)
    {
        const uint WM_SYSCOMMAND = 0x0112, SC_MAXIMIZE = 0xF030, SC_RESTORE = 0xF120;
        UIntPtr result;
        Require(SendMessageTimeout(hwnd, WM_SYSCOMMAND, new UIntPtr(maximize ? SC_MAXIMIZE : SC_RESTORE),
            IntPtr.Zero, 2, 5000, out result) != IntPtr.Zero, "The title bar command timed out.");
        Require(IsZoomed(hwnd) == maximize, "The window did not change its maximized state.");
        return ClientSize(hwnd);
    }

    private static void ToggleSwitch(AutomationElement root, string name, bool interactive)
    {
        var control = Find(root, name, ControlType.CheckBox);
        var toggle = Pattern<TogglePattern>(control, TogglePattern.Pattern);
        var initial = toggle.Current.ToggleState;
        Require(initial != ToggleState.Indeterminate, name + " reports a mixed state.");
        toggle.Toggle();
        WaitFor(name + " toggles through UI Automation", () =>
            toggle.Current.ToggleState != initial ? control : null);

        if (interactive)
        {
            FocusControl(control);
            PostSpace(control, root);
            WaitFor(name + " toggles back with Space", () =>
                toggle.Current.ToggleState == initial ? control : null);
        }
        else
        {
            toggle.Toggle();
            WaitFor(name + " toggles back through UI Automation", () =>
                toggle.Current.ToggleState == initial ? control : null);
        }
    }

    // -------------------------------------------------------------------------
    // 3. Starter (Reading List)
    // -------------------------------------------------------------------------
    private static void Starter(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var title = Find(root, "Title", ControlType.Edit);
        RequireLabeledBy(title, "Title");
        if (interactive) FocusControl(title);

        using (var change = new AutoResetEvent(false))
        {
            AutomationPropertyChangedEventHandler handler = (sender, args) =>
            {
                if (Equals(args.NewValue, "Accessibility proof"))
                {
                    try { change.Set(); } catch (ObjectDisposedException) {}
                }
            };
            Automation.AddAutomationPropertyChangedEventHandler(title, TreeScope.Element, handler, ValuePattern.ValueProperty);
            try
            {
                SetValue(title, "Accessibility proof");
                Require(change.WaitOne(4000), "Title Value did not raise its property change event.");
                Require(Value(title) == "Accessibility proof" && title.Current.Name == "Title",
                        "Title did not retain its name when its Value changed.");
            }
            finally { Automation.RemoveAutomationPropertyChangedEventHandler(title, handler); }
        }

        var statusFilter = Find(root, "Status filter", ControlType.ComboBox);
        Pattern<ExpandCollapsePattern>(statusFilter, ExpandCollapsePattern.Pattern);

        Invoke(Find(root, "Add", ControlType.Button));
        var report = Find(root, "Titles", ControlType.Table, ControlType.DataGrid, ControlType.List);
        Find(report, "Status", ControlType.HeaderItem);
        var row = Find(report, "Accessibility proof", ControlType.ListItem, ControlType.DataItem);
        if (report.Current.ControlType == ControlType.Table || report.Current.ControlType == ControlType.DataGrid)
        {
            var grid = Pattern<GridPattern>(report, GridPattern.Pattern);
            WaitFor("Titles table GridPattern dimensions", () =>
                grid.Current.ColumnCount >= 2 && grid.Current.RowCount >= 1 ? report : null,
                () => String.Format("Observed GridPattern dimensions: {0}x{1}.",
                    grid.Current.RowCount, grid.Current.ColumnCount));
            var table = Pattern<TablePattern>(report, TablePattern.Pattern);
            var headers = table.Current.GetColumnHeaders();
            Require(headers != null && headers.Any(item => item.Current.Name == "Status" && item.Current.ControlType == ControlType.HeaderItem),
                    "Titles TablePattern.GetColumnHeaders() did not include the Status HeaderItem.");
        }

        var selection = Pattern<SelectionItemPattern>(row, SelectionItemPattern.Pattern);
        selection.Select();
        WaitFor("Reading List row selected", () => selection.Current.IsSelected ? row : null);

        var commands = new[] { ControlType.Button, ControlType.MenuItem };
        var mark = Find(root, "Mark read", commands);
        WaitFor("Mark read enabled after selection", () => mark.Current.IsEnabled ? mark : null);
        Invoke(mark);
        Func<string> describe = () => "Buttons: " + Describe(root, ControlType.Button) +
            ". Menu items: " + Describe(root, ControlType.MenuItem) +
            ". Status: " + Describe(root, ControlType.StatusBar);
        var unmark = Find(root, "Mark unread", commands, describe);
        Require(unmark.Current.IsEnabled, "Mark unread is disabled for the selected title.");
        Require(selection.Current.IsSelected, "Marking the title lost the report selection.");
        Invoke(unmark);
        mark = Find(root, "Mark read", commands, describe);
        Require(mark.Current.IsEnabled, "Mark read did not remain enabled after unmarking the title.");
        Require(selection.Current.IsSelected, "Unmarking the title lost the report selection.");

        if (interactive)
        {
            FocusControl(statusFilter);
            FocusControl(mark);
        }
    }

    // -------------------------------------------------------------------------
    // 4. Todos
    // -------------------------------------------------------------------------
    private static void Todos(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var date = Find(root, "New due date", ControlType.Edit);
        var time = Find(root, "New due time", ControlType.Edit);
        foreach (var field in new[] { date, time })
        {
            RequireLabeledBy(field, field.Current.Name);
            var hint = field.Current.HelpText ?? "";
            Require(hint.Contains("Example") || hint.Contains("YYYY-MM-DD") || hint.Contains("HH:MM"),
                    field.Current.Name + " has no format hint (HelpText='" + hint + "').");
        }
        var dateHint = date.Current.HelpText ?? "";
        var timeHint = time.Current.HelpText ?? "";

        // Tier 1: validation feedback + NotificationEvent (including repeated identical submit).
        var comRoot = ComElementFromWindow(uia, root);
        using (var notifications = new NotificationCollector(uia, comRoot, UiaNotificationKind.ActionAborted))
        {
            if (interactive) FocusControl(date);
            else SetSceneFocus(uia, comRoot, date);

            SetValue(date, "1900-02-29");
            PostKey(date, 0x0d, root);
            WaitFor("invalid date exposes validation feedback", () =>
            {
                var text = ValidationFeedbackText(uia, comRoot, date);
                return text.Contains("valid date") || text.Contains("not on the calendar") ? date : null;
            }, () => "Observed feedback: '" + ValidationFeedbackText(uia, comRoot, date) + "'");

            Require(notifications.WaitForCount(1, 4000),
                    "Invalid date submission did not raise a UIA NotificationEvent.");
            var first = notifications.GetAt(0);
            Require(first.Processing == UiaNotificationProcessing.ImportantMostRecent,
                    String.Format("Unexpected NotificationEvent metadata: Kind={0}, Processing={1}, Text='{2}'.",
                        first.Kind, first.Processing, first.DisplayString));

            // Repeated identical invalid submission must raise a second NotificationEvent.
            PostKey(date, 0x0d, root);
            Require(notifications.WaitForCount(2, 4000),
                    "Repeated invalid date submission did not raise a second UIA NotificationEvent.");
        }

        if (interactive)
        {
            PostKey(date, 0x1b, root);
            WaitFor("Escape restores the hint on New due date", () =>
                (date.Current.HelpText ?? "") == dateHint && Value(date) == "" ? date : null);
        }

        // Valid leap day enables the time field.
        SetValue(date, "2000-02-29");
        PostKey(date, 0x0d, root);
        WaitFor("valid date enables the time field", () => time.Current.IsEnabled ? time : null,
            () => String.Format("date value '{0}', date help '{1}', feedback '{2}', time enabled {3}",
                Value(date), date.Current.HelpText, ValidationFeedbackText(uia, comRoot, date), time.Current.IsEnabled));

        if (interactive)
        {
            CheckCivilValidation(root, uia, comRoot, time, "24:01", new[] { "Enter a valid time.", "valid time", "HH:MM" }, timeHint);
            SetValue(time, "23:15");
            PostKey(time, 0x0d, root);
            WaitFor("valid time is committed", () =>
                (time.Current.HelpText ?? "") == timeHint && Value(time) != "" ? time : null);
            FocusControl(date);
            SetValue(date, "");
            PostKey(date, 0x0d, root);
            WaitFor("clearing the date clears the time and restores both hints", () =>
                (date.Current.HelpText ?? "") == dateHint && (time.Current.HelpText ?? "") == timeHint &&
                Value(date) == "" && Value(time) == "" && !time.Current.IsEnabled ? date : null);

            var chooser = Find(root, "Choose date", ControlType.Button);
            FocusControl(chooser);
            PostKey(chooser, 0x0d, root);
            var calendarPopup = WaitFor("date chooser opens", () =>
            {
                var popup = ActivePopup(root, "Choose date for New due date");
                if (popup != null) return popup;
                object pat;
                if (chooser.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out pat)
                    && ((ExpandCollapsePattern)pat).Current.ExpandCollapseState == ExpandCollapseState.Expanded)
                    return chooser;
                return null;
            });
            PostKey(calendarPopup, 0x1b, root);
            WaitFor("Escape closes the date chooser", () =>
            {
                if (ActivePopup(root) != null) return null;
                object pat;
                if (chooser.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out pat)
                    && ((ExpandCollapsePattern)pat).Current.ExpandCollapseState == ExpandCollapseState.Expanded)
                    return null;
                return root;
            });
            WaitFor("focus returns from the date chooser", () =>
                chooser.Current.HasKeyboardFocus ? chooser : null);
        }
        else
        {
            SetValue(date, "");
            PostKey(date, 0x0d, root);
            WaitFor("clearing the date disables the time field", () => !time.Current.IsEnabled ? date : null);
        }

        var draft = Find(root, "New to-do", ControlType.Edit);
        var add = Find(root, "Add", ControlType.Button);
        foreach (var name in new[] { "Accessibility task", "Second task" })
        {
            SetValue(draft, name);
            WaitFor("Add enables for " + name, () => add.Current.IsEnabled ? add : null);
            Invoke(add);
            Find(root, name, ControlType.CheckBox);
        }
        var task = Find(root, "Accessibility task", ControlType.CheckBox);
        Pattern<TogglePattern>(task, TogglePattern.Pattern).Toggle();
        var all = Find(root, "Complete all visible tasks", ControlType.CheckBox);
        var aggregate = Pattern<TogglePattern>(all, TogglePattern.Pattern);
        WaitFor("aggregate checkbox reports a mixed state", () =>
            aggregate.Current.ToggleState == ToggleState.Indeterminate ? all : null);

        var opener = Find(root, "Notes for Accessibility task", ControlType.Button);
        if (interactive) FocusControl(opener);
        Invoke(opener);
        var dialog = WaitFor("owned Notes window", () => FindDialog(root, "Notes for Accessibility task"));
        var dialogWindow = Pattern<WindowPattern>(dialog, WindowPattern.Pattern);
        Require(dialogWindow.Current.IsModal, "Notes dialog did not expose WindowPattern.IsModal == true.");
        var notes = Find(dialog, "Notes", ControlType.Document, ControlType.Edit);
        Pattern<TextPattern>(notes, TextPattern.Pattern);
        Invoke(Find(dialog, "Cancel", ControlType.Button));
        WaitFor("Notes dialog closes", () => FindDialog(root, "Notes for Accessibility task") == null ? root : null);
        if (interactive)
        {
            WaitFor("focus restored to the Notes opener", () =>
                opener.Current.HasKeyboardFocus ? opener : null);
        }
    }

    private static void CheckCivilValidation(
        AutomationElement root,
        IUIAutomation5 uia,
        IUIAutomationElement comRoot,
        AutomationElement field,
        string invalid,
        string[] expectedFragments,
        string hint)
    {
        FocusControl(field);
        SetValue(field, invalid);
        PostKey(field, 0x0d, root);
        WaitFor(expectedFragments[0] + " is exposed on the edit", () =>
        {
            var text = ValidationFeedbackText(uia, comRoot, field);
            return expectedFragments.Any(frag => text.Contains(frag)) ? field : null;
        });
        PostKey(field, 0x1b, root);
        WaitFor("Escape restores the hint on " + field.Current.Name, () =>
            (field.Current.HelpText ?? "") == hint && Value(field) == "" ? field : null);
    }

    // -------------------------------------------------------------------------
    // 5. Files
    // -------------------------------------------------------------------------
    private static void Files(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        Find(root, "Picked files", ControlType.List);
        // One radio of a group can be disabled on its own: Hex waits for the
        // bytes of a picked file, while Text stays available.
        Require(Find(root, "Text", ControlType.RadioButton).Current.IsEnabled,
                "The Text preview format is disabled without a file.");
        var hex = Find(root, "Hex", ControlType.RadioButton);
        Require(!hex.Current.IsEnabled, "The Hex preview format is enabled without a file.");
        Require(!hex.Current.IsKeyboardFocusable, "The disabled Hex radio is keyboard focusable.");
        var tabs = Find(root, "File details", ControlType.Tab);
        var fingerprint = Find(tabs, "Fingerprint", ControlType.TabItem);
        SelectTab(fingerprint);
        var copy = Find(root, "Copy SHA-256", ControlType.Button);
        Require(!copy.Current.IsEnabled, "Copy SHA-256 should be disabled without a file.");
        var image = Find(root, "A document in a folder", ControlType.Image);
        Require(image.Current.IsControlElement && image.Current.IsContentElement &&
                !image.Current.IsKeyboardFocusable, "The informative image has incorrect view membership or focusability.");

        var fixture = Path.GetFullPath(Path.Combine("tests", "fixtures", "hello.txt"));
        Require(File.Exists(fixture), "The Files probe could not find " + fixture + ".");
        Invoke(Find(root, "Choose Files\u2026", ControlType.Button));
        var dialog = WaitFor("native file picker", () => ActivePopup(root));
        var fileName = FindById(dialog, "1148", "file picker name field");
        if (fileName.Current.ControlType != ControlType.Edit)
            fileName = fileName.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
        Require(fileName != null, "The file picker did not expose an editable file name.");
        SetValue(fileName, fixture);
        Require(Value(fileName) == fixture, "The file picker did not retain the fixture path.");
        // IDOK is the common item dialog's standard confirmation command.
        var popupHandle = new IntPtr(dialog.Current.NativeWindowHandle);
        Require(PostMessage(popupHandle, 0x0111, new UIntPtr(1), IntPtr.Zero),
                "Could not confirm the file picker.");
        WaitFor("confirmed file picker closes", () => ActivePopup(root) == null ? root : null);
        if (interactive)
        {
            WaitFor("focus returns to the app after file picker closes", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ProcessId == root.Current.ProcessId ? focused : null;
            }, ForegroundWindowDetails);
        }
        WaitFor("fingerprint enables Copy SHA-256", () => copy.Current.IsEnabled ? copy : null,
            () => "Text: " + Describe(root, ControlType.Text) + ". Buttons: " + Describe(root, ControlType.Button));

        SelectTab(Find(tabs, "Preview", ControlType.TabItem));
        var contents = Find(root, "Contents", ControlType.Document, ControlType.Edit);
        var preview = Pattern<TextPattern>(contents, TextPattern.Pattern);
        WaitFor("read-only preview contains fixture text", () =>
            preview.DocumentRange.GetText(-1).Contains("from a fixture") ? contents : null);
        var readOnly = preview.DocumentRange.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
        Require(Equals(readOnly, true), "The fixture preview is editable.");
        var loadedHex = Find(root, "Hex", ControlType.RadioButton);
        WaitFor("Hex enables once the fixture's bytes are read", () => loadedHex.Current.IsEnabled ? loadedHex : null);

        var groupByType = Find(root, "Group by file type", ControlType.CheckBox);
        Pattern<TogglePattern>(groupByType, TogglePattern.Pattern).Toggle();
        var tree = Find(root, "Picked files", ControlType.Tree);
        var group = Find(tree, ".txt (1)", ControlType.TreeItem);
        var expansion = Pattern<ExpandCollapsePattern>(group, ExpandCollapsePattern.Pattern);
        WaitFor("selected file's group starts expanded", () =>
            expansion.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? group : null);
        expansion.Collapse();
        WaitFor("file group is collapsed", () =>
            expansion.Current.ExpandCollapseState == ExpandCollapseState.Collapsed ? group : null);
        expansion.Expand();
        WaitFor("file group is expanded again", () =>
            expansion.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? group : null);
        Find(group, "hello.txt", ControlType.TreeItem);

        SelectTab(fingerprint);
        var restoredCopy = Find(root, "Copy SHA-256", ControlType.Button);
        WaitFor("Copy SHA-256 stays enabled after returning to the fingerprint tab", () =>
            restoredCopy.Current.IsEnabled ? restoredCopy : null);
        Pattern<InvokePattern>(restoredCopy, InvokePattern.Pattern);
    }

    // -------------------------------------------------------------------------
    // 6. Http
    // -------------------------------------------------------------------------
    private static void Http(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        using (var response = new LoopbackResponse())
        using (var pending = new AutoResetEvent(false))
        using (var changed = new AutoResetEvent(false))
        {
            var url = Find(root, "URL", ControlType.Edit);
            SetValue(url, response.Url);
            if (interactive) FocusControl(url);

            var live = AutomationElementIdentifiers.LiveRegionChangedEvent;
            Require(live != null, "This UI Automation client does not support LiveRegionChanged.");
            var gate = new object();
            var watch = Stopwatch.StartNew();
            int completed = 0;
            int bridgeEchoes = 0;
            int[] firstCompletedRuntimeId = null;
            string firstCompletedName = null;
            long firstCompletedMs = -1;
            AutomationEventHandler handler = (source, args) =>
            {
                try
                {
                    var item = source as AutomationElement;
                    if (item == null) return;
                    var name = item.Current.Name;
                    if (name.StartsWith("Fetching", StringComparison.Ordinal)) pending.Set();
                    if (name.StartsWith("HTTP 200", StringComparison.Ordinal))
                    {
                        var runtimeId = item.GetRuntimeId();
                        long nowMs = watch.ElapsedMilliseconds;
                        bool notify = true;
                        lock (gate)
                        {
                            if (completed == 0)
                            {
                                completed = 1;
                                firstCompletedRuntimeId = runtimeId;
                                firstCompletedName = name;
                                firstCompletedMs = nowMs;
                            }
                            else if (bridgeEchoes == 0
                                && firstCompletedRuntimeId != null
                                && runtimeId != null
                                && firstCompletedRuntimeId.SequenceEqual(runtimeId)
                                && String.Equals(firstCompletedName, name, StringComparison.Ordinal)
                                && (nowMs - firstCompletedMs) <= 50)
                            {
                                // Windows 11 UIAutomationCore.dll echoes a single server-side
                                // UiaRaiseAutomationEvent once on its MSAA/WinEvent bridge thread
                                // (~10-25ms later) with identical RuntimeId and Name. Allow at most
                                // one such immediate bridge echo; any second server-side event,
                                // distinct node, distinct text, or delayed re-announcement still fails.
                                bridgeEchoes = 1;
                                notify = false;
                            }
                            else
                            {
                                completed++;
                            }
                        }
                        if (notify) changed.Set();
                    }
                }
                catch (ElementNotAvailableException) {}
                catch (ObjectDisposedException) {}
            };
            Automation.AddAutomationEventHandler(live, root, TreeScope.Subtree, handler);
            try
            {
                var fetch = Find(root, "Fetch", ControlType.Button);
                Invoke(fetch);
                Require(response.RequestReceived.WaitOne(4000), "The HTTP request did not reach loopback.");
                Require(pending.WaitOne(4000), "HTTP pending status did not raise a live-region event.");
                var animations = ClientAnimationsEnabled();
                var progress = Find(root, animations ? "Request progress" : "Request progress (busy)",
                    animations ? ControlType.ProgressBar : ControlType.Text);
                Require(!progress.Current.IsOffscreen, "The request progress indicator is offscreen.");

                AutomationElement focused = null;
                if (interactive)
                {
                    focused = AutomationElement.FocusedElement;
                    Require(focused != null && focused.Current.ProcessId == root.Current.ProcessId,
                            "The app lost keyboard focus before request completion. " + ForegroundWindowDetails());
                }

                response.Complete.Set();
                Require(changed.WaitOne(8000), "HTTP completion did not raise a live-region event.");
                Require(!changed.WaitOne(350) && completed == 1, "HTTP completion was announced more than once.");

                if (interactive)
                {
                    Require(Automation.Compare(focused, AutomationElement.FocusedElement),
                            "Status feedback moved focus from the control that held it during the request.");
                }
            }
            finally { Automation.RemoveAutomationEventHandler(live, root, handler); }
        }
    }

    // -------------------------------------------------------------------------
    // 7. Progress
    // -------------------------------------------------------------------------
    private static void Progress(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var progress = Find(root, "Transfer progress", ControlType.ProgressBar);
        var range = Pattern<RangeValuePattern>(progress, RangeValuePattern.Pattern).Current;
        Require(range.IsReadOnly, "Transfer progress is writable through UI Automation.");
        Require(range.Maximum > range.Minimum &&
                Math.Abs((range.Value - range.Minimum) / (range.Maximum - range.Minimum) - 0.25) < 0.001,
                "Transfer progress does not expose the expected quarter-complete value.");
    }

    // -------------------------------------------------------------------------
    // 8. Workers
    // -------------------------------------------------------------------------
    private static void Workers(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var grid = Find(root, "Stock counts", ControlType.DataGrid);
        var data = Pattern<GridPattern>(grid, GridPattern.Pattern);
        Require(data.Current.RowCount > 0 && data.Current.ColumnCount == 3, "Stock counts has incorrect grid dimensions.");

        var tablePattern = Pattern<TablePattern>(grid, TablePattern.Pattern);
        var columnHeaders = tablePattern.Current.GetColumnHeaders();
        Require(columnHeaders != null && columnHeaders.Length == 3,
                "Stock counts TablePattern.GetColumnHeaders() did not return 3 column headers.");
        foreach (var expectedHeader in new[] { "Product", "Expected", "Counted" })
        {
            Require(columnHeaders.Any(h => h.Current.Name == expectedHeader && h.Current.ControlType == ControlType.HeaderItem),
                    "Stock counts is missing HeaderItem '" + expectedHeader + "'.");
        }

        var selection = Pattern<SelectionPattern>(grid, SelectionPattern.Pattern);
        Require(selection.Current.CanSelectMultiple, "Stock counts SelectionPattern.CanSelectMultiple must be true.");

        var cell = GridItem(data, 0, 2);
        var cellItem = Pattern<GridItemPattern>(cell, GridItemPattern.Pattern);
        Require(cellItem.Current.Row == 0 && cellItem.Current.Column == 2,
                "Counted cell reported incorrect GridItem coordinates.");
        Require(Value(cell) == "4", "Counted cell did not expose the committed value.");
        Require(!Pattern<ValuePattern>(cell, ValuePattern.Pattern).Current.IsReadOnly, "Counted is read-only.");
        Require(Pattern<ValuePattern>(GridItem(data, 0, 1), ValuePattern.Pattern).Current.IsReadOnly,
                "Expected should be read-only.");
        var table = Pattern<TableItemPattern>(cell, TableItemPattern.Pattern);
        Require(ColumnHeaders(table).Any(item => item.Current.Name == "Counted"),
                "Counted cell has no Counted header.");

        var labelsCell = GridItem(data, 1, 2);
        var labelsItem = Pattern<GridItemPattern>(labelsCell, GridItemPattern.Pattern);
        var labelsRow = TreeWalker.RawViewWalker.GetParent(labelsCell);
        Require(labelsItem.Current.Row == 1, "The Labels cell did not expose its initial row index.");
        Require(labelsRow != null && labelsRow.Current.Name == "Labels",
                "The parent of the Labels cell should be the Labels row.");
        int[] labelsCellId = labelsCell.GetRuntimeId();
        int[] labelsRowId = labelsRow.GetRuntimeId();

        var paperSelection = Pattern<SelectionItemPattern>(cell, SelectionItemPattern.Pattern);
        var labelsSelection = Pattern<SelectionItemPattern>(labelsCell, SelectionItemPattern.Pattern);
        paperSelection.Select();
        WaitFor("Paper Counted cell is selected", () =>
            SelectionMatches(selection, cell) ? grid : null, () =>
                "Paper selected: " + paperSelection.Current.IsSelected +
                ". Selection count: " + selection.Current.GetSelection().Length);

        var comRoot = ComElementFromWindow(uia, root);
        int[] identity = cell.GetRuntimeId();
        SetValue(cell, "7");
        WaitFor("Counted committed from UI Automation", () => Value(GridItem(data, 0, 2)) == "7" ? grid : null);

        using (var notifications = new NotificationCollector(uia, comRoot))
        {
            SetValue(cell, "-2");
            WaitFor("Counted validation exposed", () =>
                ValidationFeedbackText(uia, comRoot, GridItem(data, 0, 2)).Contains("whole number") ? grid : null);
            Require(notifications.WaitForCount(1, 4000),
                    "Rejected Stock counts edit did not raise a UIA NotificationEvent.");
        }

        var sameCell = GridItem(data, 0, 2);
        Require(Value(sameCell) == "7" && identity.SequenceEqual(sameCell.GetRuntimeId()),
                "Rejected edit changed the committed value or live cell identity.");

        if (interactive)
        {
            sameCell.SetFocus();
            WaitFor("Counted cell takes focus", () => CurrentFocus(sameCell), ForegroundWindowDetails);
            PostKey(grid, 0x71, root); // F2 enters inline edit.
            var editor = WaitFor("native Counted editor takes focus", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ControlType == ControlType.Edit &&
                       focused.Current.ProcessId == root.Current.ProcessId &&
                       focused.Current.Name == "Counted" ? focused : null;
            }, () =>
            {
                var focus = AutomationElement.FocusedElement;
                var edit = root.FindFirst(TreeScope.Descendants,
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
                var focusedText = focus == null ? "none" : String.Format("'{0}' ({1}, has focus {2})",
                    focus.Current.Name, focus.Current.ControlType.ProgrammaticName, focus.Current.HasKeyboardFocus);
                var editorState = edit == null ? "none" : String.Format("'{0}' (has focus {1}, HWND {2})",
                    edit.Current.Name, edit.Current.HasKeyboardFocus, edit.Current.NativeWindowHandle);
                return "Focused element: " + focusedText + ". Native editor: " + editorState;
            });
            var parent = TreeWalker.RawViewWalker.GetParent(editor);
            Require(parent != null && Automation.Compare(parent, sameCell),
                    "The focused EDIT is missing from the Counted cell's fragment.");
            Require(Value(editor) == "7" && ValidationFeedbackText(uia, comRoot, editor).Contains("whole number"),
                    "The EDIT did not expose its draft and the cell's validation.");
            var editorText = Pattern<TextPattern>(editor, TextPattern.Pattern);
            Require(editorText.DocumentRange.GetText(-1) == "7", "The editor's TextPattern did not return the draft.");
            SetValue(editor, "9");
            Require(Value(editor) == "9" && Value(sameCell) == "7",
                    "The EDIT and the committed cell must expose their own values.");
            PostKey(editor, 0x1b, root); // Escape cancels the draft and refocuses the cell.
            WaitFor("Counted cell regains focus", () => CurrentFocus(sameCell));
            Require(Value(sameCell) == "7", "Escape committed the editor draft.");
        }

        labelsSelection.AddToSelection();
        WaitFor("Paper and Labels Counted cells are selected", () =>
            SelectionMatches(selection, cell, labelsCell) ? grid : null, () =>
                String.Format("Paper selected: {0}. Labels selected: {1}. Selection count: {2}.",
                    paperSelection.Current.IsSelected, labelsSelection.Current.IsSelected,
                    selection.Current.GetSelection().Length));
        Invoke(Find(root, "Reverse order", ControlType.Button));
        WaitFor("Labels moved to row 3 after reversal", () =>
            Value(GridItem(data, 2, 0)) == "Labels" ? grid : null);
        var movedCell = GridItem(data, 2, 2);
        var movedRow = TreeWalker.RawViewWalker.GetParent(movedCell);
        Require(labelsItem.Current.Row == 2 && labelsCellId.SequenceEqual(movedCell.GetRuntimeId()),
                "Sorting changed the identity of a surviving cell or left its row index stale.");
        Require(movedRow != null && movedRow.Current.Name == "Labels" &&
                labelsRowId.SequenceEqual(movedRow.GetRuntimeId()),
                "Sorting changed the identity of a surviving row.");
        WaitFor("Paper cell retired after leaving the mounted page", () =>
        {
            try { cell.GetCurrentPropertyValue(AutomationElement.NameProperty); return null; }
            catch (ElementNotAvailableException) { return grid; }
        });
    }

    // -------------------------------------------------------------------------
    // 9. Fluent 2 Gallery
    // -------------------------------------------------------------------------
    private static void Fluent(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var comRoot = ComElementFromWindow(uia, root);

        // SearchBox in sidebar: verify LabeledBy -> visible "Search gallery" label.
        var search = Find(root, "Search gallery", ControlType.Edit);
        RequireLabeledBy(search, "Search gallery");

        var categories = Find(root, "Categories", ControlType.List);

        // Page 2: Basic Input -> Slider (RangeValue).
        SelectListItem(categories, "Basic Input");
        var slider = Find(root, "Corner radius (DIP)", ControlType.Slider);
        var sliderRange = Pattern<RangeValuePattern>(slider, RangeValuePattern.Pattern);
        Require(!sliderRange.Current.IsReadOnly, "Corner radius slider must not be read-only.");
        Require(Math.Abs(sliderRange.Current.Minimum - 0.0) < 0.001 && Math.Abs(sliderRange.Current.Maximum - 16.0) < 0.001,
                "Corner radius slider reported unexpected min/max range.");
        sliderRange.SetValue(12.0);
        WaitFor("Corner radius slider updates to 12", () =>
            Math.Abs(sliderRange.Current.Value - 12.0) < 0.001 ? slider : null);

        // Page 4: Collections & Data -> TreeView & DataGrid.
        SelectListItem(categories, "Collections & Data");
        var tree = Find(root, "Project explorer", ControlType.Tree);
        var tokensItem = Find(tree, "Tokens", ControlType.TreeItem);
        var tokensExpand = Pattern<ExpandCollapsePattern>(tokensItem, ExpandCollapsePattern.Pattern);
        WaitFor("Tokens tree item starts expanded", () =>
            tokensExpand.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? tokensItem : null);
        Find(tokensItem, "Colors.roc", ControlType.TreeItem);
        tokensExpand.Collapse();
        WaitFor("Tokens tree item collapses", () =>
            tokensExpand.Current.ExpandCollapseState == ExpandCollapseState.Collapsed ? tokensItem : null);
        tokensExpand.Expand();
        WaitFor("Tokens tree item expands", () =>
            tokensExpand.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? tokensItem : null);
        Find(tokensItem, "Colors.roc", ControlType.TreeItem);

        var metricsGrid = Find(root, "Component quality metrics", ControlType.DataGrid);
        var metricsData = Pattern<GridPattern>(metricsGrid, GridPattern.Pattern);
        Require(metricsData.Current.RowCount == 5 && metricsData.Current.ColumnCount == 5,
                String.Format("Component quality metrics expected 5x5 grid, got {0}x{1}.",
                    metricsData.Current.RowCount, metricsData.Current.ColumnCount));
        var metricsTable = Pattern<TablePattern>(metricsGrid, TablePattern.Pattern);
        var metricsHeaders = metricsTable.Current.GetColumnHeaders();
        Require(metricsHeaders != null && metricsHeaders.Any(h => h.Current.Name == "Score" && h.Current.ControlType == ControlType.HeaderItem),
                "Component quality metrics TablePattern did not expose Score HeaderItem.");
        Find(metricsGrid, "Component", ControlType.HeaderItem);

        // Page 5: Layout & Navigation -> Expander (ExpandCollapse).
        SelectListItem(categories, "Layout & Navigation");
        var expander = Find(root, "Layout spacing guidelines", ControlType.Button);
        var expanderPattern = Pattern<ExpandCollapsePattern>(expander, ExpandCollapsePattern.Pattern);
        WaitFor("Expander starts expanded", () =>
            expanderPattern.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? expander : null);
        expanderPattern.Collapse();
        WaitFor("Expander collapses", () =>
            expanderPattern.Current.ExpandCollapseState == ExpandCollapseState.Collapsed ? expander : null);
        expanderPattern.Expand();
        WaitFor("Expander expands", () =>
            expanderPattern.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? expander : null);

        // Page 6: Status & Overlays -> InfoBar, MenuButton, ContentDialog.
        SelectListItem(categories, "Status & Overlays");

        // InfoBar: dismiss and restore while monitoring NotificationEvent / LiveRegionChanged.
        var infoBar = Find(root, "Informational: Tokens adapt to Light, Dark, and High Contrast.",
            ControlType.StatusBar, ControlType.Text);
        Invoke(Find(infoBar, "Close", ControlType.Button));
        var restoreLink = Find(root, "Restore informational banner", ControlType.Hyperlink);
        using (var notifications = new NotificationCollector(uia, comRoot))
        using (var liveEvent = new ComEventCollector(uia, comRoot, UiaLiveRegionChangedEventId, TreeScopeSubtree))
        {
            Invoke(restoreLink);
            Find(root, "Informational: Tokens adapt to Light, Dark, and High Contrast.",
                ControlType.StatusBar, ControlType.Text);
            Require(notifications.WaitForCount(1, 4000) || liveEvent.WaitForCount(1, 1000),
                    "Restoring the InfoBar raised neither NotificationEvent nor LiveRegionChanged.");
        }

        // MenuButton: ExpandCollapse + MenuOpened/MenuClosed + ControllerFor.
        var menuButton = Find(root, "Theme actions", ControlType.Button);
        var menuExpand = Pattern<ExpandCollapsePattern>(menuButton, ExpandCollapsePattern.Pattern);
        var desktopRoot = uia.GetRootElement();
        using (var menuOpened = new ComEventCollector(uia, desktopRoot, UiaMenuOpenedEventId, TreeScopeSubtree))
        using (var menuClosed = new ComEventCollector(uia, desktopRoot, UiaMenuClosedEventId, TreeScopeSubtree))
        {
            menuExpand.Expand();
            WaitFor("Theme actions menu expands", () =>
                menuExpand.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? menuButton : null);
            Require(menuOpened.WaitForCount(1, 4000), "Expanding Theme actions MenuButton did not raise MenuOpened.");

            var comMenuButton = FindComDescendant(uia, comRoot, "Theme actions", UiaButtonControlTypeId);
            Require(comMenuButton != null, "Could not locate COM element for Theme actions MenuButton.");
            WaitForCom("Theme actions ControllerFor points to open menu", () =>
            {
                var controllers = comMenuButton.CurrentControllerFor;
                return controllers != null && controllers.Length > 0 ? controllers.GetElement(0) : null;
            });

            menuExpand.Collapse();
            WaitFor("Theme actions menu collapses", () =>
                menuExpand.Current.ExpandCollapseState == ExpandCollapseState.Collapsed ? menuButton : null);
            Require(menuClosed.WaitForCount(1, 4000), "Collapsing Theme actions MenuButton did not raise MenuClosed.");
        }

        // ContentDialog: WindowOpened + IsModal == true + WindowPattern.Close() (or Cancel fallback).
        var openDialog = Find(root, "Open ContentDialog", ControlType.Button);
        using (var windowOpened = new ComEventCollector(uia, desktopRoot, UiaWindowOpenedEventId, TreeScopeSubtree))
        {
            Invoke(openDialog);
            var dialog = WaitFor("Fluent ContentDialog opens", () => FindDialog(root, "Apply Fluent 2 preset"));
            Require(windowOpened.WaitForCount(1, 4000), "Opening ContentDialog did not raise WindowOpened.");
            var dialogWindow = Pattern<WindowPattern>(dialog, WindowPattern.Pattern);
            Require(dialogWindow.Current.IsModal, "ContentDialog did not expose WindowPattern.IsModal == true.");

            bool closedViaPattern = false;
            try
            {
                dialogWindow.Close();
                closedViaPattern = WaitUntil(1500, () => FindDialog(root, "Apply Fluent 2 preset") == null);
            }
            catch (InvalidOperationException) {}
            catch (NotImplementedException) {}
            catch (COMException) {}
            // Windows' own HWND proxy answers Close on a desktop that isn't
            // the input desktop (the private desktop Headless probes use)
            // with "element not available", though the dialog stays open.
            catch (ElementNotAvailableException) {}

            if (!closedViaPattern)
            {
                var cancel = Find(dialog, "Cancel", ControlType.Button);
                Invoke(cancel);
                WaitFor("ContentDialog closes", () => FindDialog(root, "Apply Fluent 2 preset") == null ? root : null);
            }
        }

        // Tier 2 interactive foreground focus & Escape restoration checks.
        if (interactive)
        {
            FocusControl(menuButton);
            PostKey(menuButton, 0x0d, root); // Enter opens menu.
            WaitFor("Theme actions opens via Enter", () =>
                menuExpand.Current.ExpandCollapseState == ExpandCollapseState.Expanded ? menuButton : null);
            var menuPopup = ActivePopup(root);
            var escapeTarget = menuPopup ?? root;
            PostKey(escapeTarget, 0x28, root); // Down arrow inside menu.
            Thread.Sleep(50);
            PostKey(escapeTarget, 0x1b, root); // Escape closes menu and restores focus.
            WaitFor("Theme actions closes via Escape and restores focus", () =>
                menuExpand.Current.ExpandCollapseState == ExpandCollapseState.Collapsed &&
                menuButton.Current.HasKeyboardFocus ? menuButton : null, ForegroundWindowDetails);

            FocusControl(openDialog);
            Invoke(openDialog);
            var dialog = WaitFor("ContentDialog opens for Tier 2 focus check", () => FindDialog(root, "Apply Fluent 2 preset"));
            WaitFor("focus moves inside ContentDialog", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ProcessId == root.Current.ProcessId &&
                       !Automation.Compare(focused, openDialog) ? focused : null;
            }, ForegroundWindowDetails);
            PostKey(dialog, 0x1b, root); // Escape closes dialog and restores focus.
            WaitFor("ContentDialog Escape closes and restores focus to opener", () =>
                FindDialog(root, "Apply Fluent 2 preset") == null &&
                openDialog.Current.HasKeyboardFocus ? openDialog : null, ForegroundWindowDetails);
        }
    }

    // -------------------------------------------------------------------------
    // 10. Graphics
    // -------------------------------------------------------------------------
    private static void Graphics(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var comRoot = ComElementFromWindow(uia, root);

        // Initial tab ("Time series"): interactive high-density canvas + read-only sparkline.
        var seriesCanvas = Find(root, "Sensor readings", ControlType.Document);
        Require(seriesCanvas.Current.IsKeyboardFocusable, "Interactive Sensor readings canvas must be keyboard focusable.");

        // High-density time-series canvas (12,000 samples) must expose bounded descendants quickly.
        var comSeries = FindComDescendant(uia, comRoot, "Sensor readings", UiaDocumentControlTypeId);
        Require(comSeries != null, "Could not locate COM element for Sensor readings canvas.");
        var seriesDescWatch = Stopwatch.StartNew();
        var seriesDescendants = comSeries.FindAll(TreeScopeDescendants, uia.CreateTrueCondition());
        seriesDescWatch.Stop();
        int seriesCount = seriesDescendants == null ? 0 : seriesDescendants.Length;
        Require(seriesDescWatch.ElapsedMilliseconds < 500 && seriesCount <= 256,
                String.Format("High-density Sensor readings canvas FindAll took {0} ms with {1} descendants.",
                    seriesDescWatch.ElapsedMilliseconds, seriesCount));
        var seriesDesc = ValidationFeedbackText(uia, comRoot, seriesCanvas);
        Require(seriesDesc.Contains("12,000 samples"),
                "Sensor readings canvas did not expose summary description ('" + seriesDesc + "').");

        var sparkline = Find(root, "Whole series with the visible window", ControlType.Image);
        Require(!sparkline.Current.IsKeyboardFocusable, "Read-only sparkline canvas must not be keyboard focusable.");

        // Switch to "Node graph" tab: GraphicsDocument -> GraphicsObject layer -> GraphicsSymbol marks.
        var views = Find(root, "Views", ControlType.Tab);
        SelectTab(Find(views, "Node graph", ControlType.TabItem));

        var graphCanvas = Find(root, "Compiler stages", ControlType.Document);
        Require(graphCanvas.Current.IsKeyboardFocusable, "Interactive Compiler stages canvas must be keyboard focusable.");

        var stagesLayer = Find(graphCanvas, "Stages", ControlType.Pane);
        var layerRole = stagesLayer.Current.LocalizedControlType ?? "";
        Require(String.Equals(layerRole, "stage", StringComparison.OrdinalIgnoreCase) ||
                String.Equals(layerRole, "layer", StringComparison.OrdinalIgnoreCase),
                "Stages layer reported unexpected LocalizedControlType '" + layerRole + "'.");

        var sourceMark = Find(stagesLayer, "Source", ControlType.Image);
        var parserMark = Find(stagesLayer, "Parser", ControlType.Image);

        var comStages = FindComDescendant(uia, comRoot, "Stages", UiaPaneControlTypeId);
        Require(comStages != null, "Could not locate COM element for Stages layer.");
        var comSource = FindComDescendant(uia, comStages, "Source", UiaImageControlTypeId);
        var comParser = FindComDescendant(uia, comStages, "Parser", UiaImageControlTypeId);
        Require(comSource != null && comParser != null, "Could not locate COM GraphicsSymbol marks for Source/Parser.");

        int sourcePos = ComIntProperty(comSource, UiaPositionInSetPropertyId);
        int sourceSize = ComIntProperty(comSource, UiaSizeOfSetPropertyId);
        int parserPos = ComIntProperty(comParser, UiaPositionInSetPropertyId);
        int parserSize = ComIntProperty(comParser, UiaSizeOfSetPropertyId);
        Require(sourceSize == 12 && parserSize == 12,
                String.Format("Expected SizeOfSet == 12 on stage marks, got Source={0}, Parser={1}.", sourceSize, parserSize));
        Require(sourcePos >= 1 && parserPos > sourcePos,
                String.Format("Expected ordered PositionInSet on stage marks, got Source={0}, Parser={1}.", sourcePos, parserPos));

        // Invoke on GraphicsSymbol mark updates the selected stage readout.
        Invoke(parserMark);
        Find(root, "Selected stage: Parser", ControlType.StatusBar, ControlType.Text);

        // Tier 2: focus mark & arrow-key walk across GraphicsSymbol marks.
        if (interactive)
        {
            FocusControl(sourceMark);
            var initialFocus = AutomationElement.FocusedElement;
            Require(initialFocus != null && initialFocus.Current.Name == "Source",
                    "Focusing Source mark did not move FocusedElement to Source.");
            PostKey(graphCanvas, 0x27, root); // Right arrow advances to next mark.
            WaitFor("arrow key advances focus to next GraphicsSymbol mark", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ProcessId == root.Current.ProcessId &&
                       focused.Current.ControlType == ControlType.Image &&
                       focused.Current.Name != "Source" ? focused : null;
            }, ForegroundWindowDetails);
        }
    }

    // -------------------------------------------------------------------------
    // 11. VirtualGrid (100k-row virtualized DataGrid fixture)
    // -------------------------------------------------------------------------
    private static void VirtualGrid(AutomationElement root, IUIAutomation5 uia, bool interactive)
    {
        var grid = Find(root, "Virtual grid", ControlType.DataGrid);
        var comRoot = ComElementFromWindow(uia, root);
        var comGrid = WaitForCom("COM Virtual grid DataGrid element", () =>
            FindComDescendant(uia, comRoot, "Virtual grid", UiaDataGridControlTypeId));

        // 1. GridPattern logical dimensions: 100,000 rows x 4 columns.
        var gridPattern = GetComPattern<IUIAutomationGridPattern>(comGrid, UiaGridPatternId, "Virtual grid");
        Require(gridPattern.CurrentRowCount == 100000,
                "Virtual grid expected Grid.RowCount == 100000, got " + gridPattern.CurrentRowCount + ".");
        Require(gridPattern.CurrentColumnCount == 4,
                "Virtual grid expected Grid.ColumnCount == 4, got " + gridPattern.CurrentColumnCount + ".");

        // 2. Bounded tree exposure: FindAll(Descendants) < 250 ms and <= 80 rows.
        var allWatch = Stopwatch.StartNew();
        var descendants = comGrid.FindAll(TreeScopeDescendants, uia.CreateTrueCondition());
        allWatch.Stop();
        int rowCount = 0;
        if (descendants != null)
        {
            int len = descendants.Length;
            for (int i = 0; i < len; i++)
            {
                var item = descendants.GetElement(i);
                if (item != null && String.Equals(item.CurrentAriaRole, "row", StringComparison.OrdinalIgnoreCase))
                    rowCount++;
            }
        }
        Require(allWatch.ElapsedMilliseconds < 250,
                String.Format("Virtual grid FindAll(Descendants) took {0} ms (limit < 250 ms).", allWatch.ElapsedMilliseconds));
        Require(rowCount > 0 && rowCount <= 80,
                String.Format("Virtual grid materialized {0} rows (expected 1..80).", rowCount));

        // 3. ScrollPattern vertically scrollable.
        var scrollPattern = GetComPattern<IUIAutomationScrollPattern>(comGrid, UiaScrollPatternId, "Virtual grid");
        Require(scrollPattern.CurrentVerticallyScrollable, "Virtual grid must report ScrollPattern.VerticallyScrollable == true.");

        // 4. ItemContainer.FindItemByProperty(Name, "Row 75000") < 50 ms -> VirtualizedItem (IsOffscreen == true).
        var itemContainer = GetComPattern<IUIAutomationItemContainerPattern>(comGrid, UiaItemContainerPatternId, "Virtual grid");
        var findWatch = Stopwatch.StartNew();
        var virtualItem = itemContainer.FindItemByProperty(null, UiaNamePropertyId, "Row 75000");
        findWatch.Stop();
        Require(virtualItem != null, "ItemContainer.FindItemByProperty(Name, 'Row 75000') returned null.");
        Require(findWatch.ElapsedMilliseconds < 50,
                String.Format("FindItemByProperty(Name, 'Row 75000') took {0} ms (limit < 50 ms).", findWatch.ElapsedMilliseconds));
        Require(virtualItem.CurrentIsOffscreen,
                "Row 75000 should report IsOffscreen == true prior to Realize().");
        int[] virtualRuntimeId = virtualItem.GetRuntimeId();
        Require(virtualRuntimeId != null && virtualRuntimeId.Length > 0,
                "Virtualized Row 75000 returned an empty RuntimeId.");

        // 5. Realize() brings Row 75,000 into view and preserves RuntimeId.
        var virtualized = GetComPattern<IUIAutomationVirtualizedItemPattern>(virtualItem, UiaVirtualizedItemPatternId, "Row 75000");
        virtualized.Realize();

        var realizedCell = WaitForCom("Grid.GetItem(75000, 1) after Realize()", () =>
        {
            var cell = gridPattern.GetItem(75000, 1);
            if (cell == null) return null;
            return !cell.CurrentIsOffscreen ? cell : null;
        });
        var realizedCellName = realizedCell.CurrentName ?? "";
        var realizedCellValue = realizedCell.GetCurrentPropertyValue(UiaValueValuePropertyId) as string ?? "";
        Require(realizedCellName == "Code, Row 75001",
                "Grid.GetItem(75000, 1) returned unexpected name '" + realizedCellName + "'.");
        Require(realizedCellValue == "VG-75000",
                "Grid.GetItem(75000, 1) returned unexpected ValuePattern value '" + realizedCellValue + "'.");

        var realizedRow = FindComDescendant(uia, comGrid, "Row 75000", null);
        bool runtimeIdMatches = (realizedRow != null && uia.CompareRuntimeIds(virtualRuntimeId, realizedRow.GetRuntimeId()))
            || uia.CompareRuntimeIds(virtualRuntimeId, realizedCell.GetRuntimeId());
        Require(runtimeIdMatches,
                "Realizing Row 75000 did not preserve the virtualized item's RuntimeId.");

        // Re-fetching Grid.GetItem(75000, 1) must keep identical live cell RuntimeId.
        var repeatCell = gridPattern.GetItem(75000, 1);
        Require(repeatCell != null && uia.CompareRuntimeIds(realizedCell.GetRuntimeId(), repeatCell.GetRuntimeId()),
                "Grid.GetItem(75000, 1) did not return a stable live cell RuntimeId.");

        // Tier 2: focus realized row 75,000 cell and arrow down to 75,001.
        if (interactive)
        {
            realizedCell.SetFocus();
            WaitFor("realized row 75000 cell takes keyboard focus", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ProcessId == root.Current.ProcessId &&
                       (focused.Current.Name == "Code, Row 75001" || focused.Current.Name == "VG-75000") ? focused : null;
            }, ForegroundWindowDetails);
            PostKey(grid, 0x28, root); // Down arrow to row 75,001.
            WaitFor("Down arrow moves focus to row 75001 cell", () =>
            {
                var focused = AutomationElement.FocusedElement;
                return focused != null && focused.Current.ProcessId == root.Current.ProcessId &&
                       (focused.Current.Name == "Code, Row 75002" || focused.Current.Name == "VG-75001" || focused.Current.Name == "Row 75001") ? focused : null;
            }, ForegroundWindowDetails);
        }
    }

    // -------------------------------------------------------------------------
    // 12. Service Operations
    // -------------------------------------------------------------------------
    private static void ServiceOperations(AutomationElement root)
    {
        var workflow = Find(root, "Team hand-offs", ControlType.Document);
        Require(workflow.Current.IsKeyboardFocusable, "The order workflow must be keyboard focusable.");
        var details = Find(root, "Details", ControlType.Table, ControlType.DataGrid, ControlType.List);
        const string stock = "Stock check · Decision · Warehouse · 08:18 · held";
        Find(root, stock, ControlType.StatusBar);
        var intake = Find(workflow, "Step, Order intake, 08:15 · received, Store", ControlType.Image);
        Invoke(intake);
        Find(root, "Order intake · Step · Store · 08:15 · received", ControlType.StatusBar);
        var row = Find(details, "Order intake", ControlType.ListItem, ControlType.DataItem);
        var selection = Pattern<SelectionItemPattern>(row, SelectionItemPattern.Pattern);
        WaitFor("Diagram selection reaches the table", () => selection.Current.IsSelected ? row : null);

        var decision = Find(details, "Stock check", ControlType.ListItem, ControlType.DataItem);
        Pattern<SelectionItemPattern>(decision, SelectionItemPattern.Pattern).Select();
        Find(root, stock, ControlType.StatusBar);
    }

    // -------------------------------------------------------------------------
    // COM & UIA Helper Utilities
    // -------------------------------------------------------------------------
    private static IUIAutomationElement ComElementFromWindow(IUIAutomation5 uia, AutomationElement window)
    {
        var hwnd = new IntPtr(window.Current.NativeWindowHandle);
        Require(hwnd != IntPtr.Zero, "Window element has no native HWND.");
        var com = uia.ElementFromHandle(hwnd);
        Require(com != null, "IUIAutomation5.ElementFromHandle returned null.");
        return com;
    }

    private static IUIAutomationElement FindComDescendant(IUIAutomation5 uia, IUIAutomationElement parent, string name, int? controlTypeId)
    {
        IUIAutomationCondition condition = uia.CreatePropertyCondition(UiaNamePropertyId, name);
        if (controlTypeId.HasValue)
        {
            condition = uia.CreateAndCondition(
                condition,
                uia.CreatePropertyCondition(UiaControlTypePropertyId, controlTypeId.Value));
        }
        return parent.FindFirst(TreeScopeDescendants, condition);
    }

    private static T GetComPattern<T>(IUIAutomationElement element, int patternId, string label) where T : class
    {
        var raw = element.GetCurrentPattern(patternId);
        var typed = raw as T;
        Require(typed != null, String.Format("{0} lacks COM UIA pattern {1} ({2}).", label, patternId, typeof(T).Name));
        return typed;
    }

    private static int ComIntProperty(IUIAutomationElement element, int propertyId)
    {
        var val = element.GetCurrentPropertyValue(propertyId);
        if (val is int) return (int)val;
        return 0;
    }

    private static void SetSceneFocus(IUIAutomation5 uia, IUIAutomationElement comRoot, AutomationElement element)
    {
        try
        {
            var comTarget = FindComByRuntimeId(uia, comRoot, element.GetRuntimeId());
            if (comTarget != null)
            {
                comTarget.SetFocus();
                return;
            }
        }
        catch (COMException) {}
        catch (ElementNotAvailableException) {}
        element.SetFocus();
    }

    private static IUIAutomationElement FindComByRuntimeId(IUIAutomation5 uia, IUIAutomationElement comRoot, int[] runtimeId)
    {
        if (runtimeId == null || runtimeId.Length == 0) return null;
        try
        {
            var cond = uia.CreatePropertyCondition(UiaRuntimeIdPropertyId, runtimeId);
            return comRoot.FindFirst(TreeScopeSubtree, cond);
        }
        catch (COMException) { return null; }
    }

    private static string ValidationFeedbackText(IUIAutomation5 uia, IUIAutomationElement comRoot, AutomationElement element)
    {
        var parts = new List<string>();
        try
        {
            var help = element.Current.HelpText;
            if (!String.IsNullOrEmpty(help)) parts.Add(help);
        }
        catch (ElementNotAvailableException) {}

        try
        {
            var com = FindComByRuntimeId(uia, comRoot, element.GetRuntimeId());
            if (com != null)
            {
                var fullDesc = com.GetCurrentPropertyValue(UiaFullDescriptionPropertyId) as string;
                if (!String.IsNullOrEmpty(fullDesc)) parts.Add(fullDesc);
                var describedBy = com.CurrentDescribedBy;
                if (describedBy != null)
                {
                    int len = describedBy.Length;
                    for (int i = 0; i < len; i++)
                    {
                        var target = describedBy.GetElement(i);
                        if (target != null && !String.IsNullOrEmpty(target.CurrentName))
                            parts.Add(target.CurrentName);
                    }
                }
            }
        }
        catch (COMException) {}
        catch (ElementNotAvailableException) {}

        return String.Join(" ", parts);
    }

    private static void RequireLabeledBy(AutomationElement element, string expectedName)
    {
        var label = element.GetCurrentPropertyValue(AutomationElement.LabeledByProperty) as AutomationElement;
        Require(label != null && label.Current.Name == expectedName,
                expectedName + " has no associated visible LabeledBy element.");
    }

    private static void SelectListItem(AutomationElement list, string name)
    {
        var item = Find(list, name, ControlType.ListItem);
        var selection = Pattern<SelectionItemPattern>(item, SelectionItemPattern.Pattern);
        selection.Select();
        WaitFor(name + " list item is selected", () => selection.Current.IsSelected ? item : null);
    }

    private static void SelectTab(AutomationElement tab)
    {
        var selection = Pattern<SelectionItemPattern>(tab, SelectionItemPattern.Pattern);
        selection.Select();
        WaitFor(tab.Current.Name + " tab is selected", () => selection.Current.IsSelected ? tab : null);
    }

    private static AutomationElement FindById(AutomationElement parent, string id, string checkpoint)
    {
        var condition = new PropertyCondition(AutomationElement.AutomationIdProperty, id);
        return WaitFor(checkpoint, () => parent.FindFirst(TreeScope.Descendants, condition));
    }

    private static AutomationElement FindDialog(AutomationElement root, string title)
    {
        var popup = ActivePopup(root, title);
        if (popup != null) return popup;
        try
        {
            var condition = new AndCondition(
                new PropertyCondition(AutomationElement.NameProperty, title),
                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Window));
            return root.FindFirst(TreeScope.Descendants, condition);
        }
        catch (ElementNotAvailableException) { return null; }
    }

    private static AutomationElement ActivePopup(AutomationElement root, string caption = null)
    {
        // Windows can place owned dialogs under their owner in the UI Automation tree.
        var owner = new IntPtr(root.Current.NativeWindowHandle);
        var popup = GetLastActivePopup(owner);
        // GetLastActivePopup only reports a popup that has been active. On a
        // desktop without input, such as Headless mode's private desktop, a
        // new dialog may not be activated yet, so fall back to the topmost
        // visible window the app owns.
        if (popup == owner || popup == IntPtr.Zero) popup = TopOwnedWindow(owner);
        if (popup == IntPtr.Zero) return null;
        try
        {
            var element = AutomationElement.FromHandle(popup);
            if (element.Current.ProcessId == root.Current.ProcessId && !element.Current.IsOffscreen)
            {
                if (caption == null || element.Current.Name == caption) return element;
                var inner = element.FindFirst(TreeScope.Descendants,
                    new AndCondition(
                        new PropertyCondition(AutomationElement.NameProperty, caption),
                        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Window)));
                if (inner != null) return inner;
            }
        }
        catch (ElementNotAvailableException) {}
        return null;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetLastActivePopup(IntPtr window);

    private static IntPtr TopOwnedWindow(IntPtr owner)
    {
        var found = IntPtr.Zero;
        // EnumWindows walks the desktop in z-order, topmost first.
        EnumWindows((hwnd, _) =>
        {
            if (!IsWindowVisible(hwnd) || GetWindow(hwnd, 4 /* GW_OWNER */) != owner) return true;
            found = hwnd;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    private static bool ClientAnimationsEnabled()
    {
        // run.ps1 forces the app's motion setting with ROC_HOST_ANIMATIONS;
        // the probe inherits it, so both sides agree whatever the OS says.
        var forced = Environment.GetEnvironmentVariable("ROC_HOST_ANIMATIONS");
        if (forced != null && forced.Trim() == "0") return false;
        if (forced != null && forced.Trim() == "1") return true;
        bool enabled;
        Require(SystemParametersInfo(0x1042, 0, out enabled, 0), "Could not read the Windows client animation setting.");
        return enabled;
    }

    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SystemParametersInfo(uint action, uint parameter,
        [MarshalAs(UnmanagedType.Bool)] out bool value, uint flags);

    private static bool SelectionMatches(SelectionPattern selection, params AutomationElement[] expected)
    {
        var selected = selection.Current.GetSelection();
        return selected != null && selected.Length == expected.Length &&
            expected.All(item => selected.Any(actual => Automation.Compare(item, actual)));
    }

    private static AutomationElement GridItem(GridPattern grid, int row, int column)
    {
        try { return grid.GetItem(row, column); }
        catch (ElementNotAvailableException) { throw; }
        catch (Exception error)
        {
            throw new InvalidOperationException(String.Format("Stock counts Grid.GetItem({0}, {1}) failed.", row, column), error);
        }
    }

    private static AutomationElement[] ColumnHeaders(TableItemPattern cell)
    {
        try { return cell.Current.GetColumnHeaderItems(); }
        catch (Exception error)
        {
            throw new InvalidOperationException("Counted TableItem.GetColumnHeaderItems failed.", error);
        }
    }

    private static AutomationElement CurrentFocus(AutomationElement expected)
    {
        var focused = AutomationElement.FocusedElement;
        return focused != null && Automation.Compare(focused, expected) ? focused : null;
    }

    private static void FocusControl(AutomationElement control)
    {
        control.SetFocus();
        WaitFor(control.Current.Name + " takes keyboard focus", () =>
            control.Current.HasKeyboardFocus ? control : null, ForegroundWindowDetails);
    }

    private static IntPtr ResolveWindowHandle(AutomationElement target, AutomationElement fallbackRoot = null)
    {
        var current = target;
        while (current != null && !Automation.Compare(current, AutomationElement.RootElement))
        {
            var hwnd = new IntPtr(current.Current.NativeWindowHandle);
            if (hwnd != IntPtr.Zero) return hwnd;
            try
            {
                current = TreeWalker.RawViewWalker.GetParent(current);
            }
            catch (ElementNotAvailableException)
            {
                break;
            }
        }
        return fallbackRoot == null ? IntPtr.Zero : new IntPtr(fallbackRoot.Current.NativeWindowHandle);
    }

    private static void PostKey(AutomationElement target, int key, AutomationElement fallbackRoot = null)
    {
        var hwnd = ResolveWindowHandle(target, fallbackRoot);
        var name = target.Current.Name;
        Require(hwnd != IntPtr.Zero && PostMessage(hwnd, 0x100, new UIntPtr((uint)key), new IntPtr(1)),
                "Could not post a native key to " + name + ".");
    }

    private static void PostSpace(AutomationElement target, AutomationElement fallbackRoot)
    {
        var hwnd = ResolveWindowHandle(target, fallbackRoot);
        var name = target.Current.Name;
        Require(hwnd != IntPtr.Zero
                && PostMessage(hwnd, 0x100, new UIntPtr(0x20), new IntPtr(1))
                && PostMessage(hwnd, 0x101, new UIntPtr(0x20), new IntPtr(unchecked((int)0xC0000001))),
                "Could not post Space to " + name + ".");
    }

    [DllImport("user32.dll", EntryPoint = "PostMessageW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool PostMessage(IntPtr window, uint message, UIntPtr key, IntPtr flags);

    private static AutomationElement Find(AutomationElement parent, string name, params ControlType[] types)
    {
        return Find(parent, name, types, null);
    }

    private static AutomationElement Find(AutomationElement parent, string name, ControlType[] types, Func<string> describe)
    {
        return WaitFor(name + " [" + String.Join(", ", types.Select(type => type.ProgrammaticName)) + "]", () =>
        {
            foreach (var type in types)
            {
                var condition = new AndCondition(
                    new PropertyCondition(AutomationElement.NameProperty, name),
                    new PropertyCondition(AutomationElement.ControlTypeProperty, type));
                var result = parent.FindFirst(TreeScope.Descendants, condition);
                if (result != null) return result;
            }
            return null;
        }, describe);
    }

    private static string Describe(AutomationElement parent, ControlType type)
    {
        try
        {
            var condition = new PropertyCondition(AutomationElement.ControlTypeProperty, type);
            return String.Join(", ", parent.FindAll(TreeScope.Descendants, condition)
                .Cast<AutomationElement>().Take(12).Select(item =>
                {
                    var label = String.Format("'{0}' ({1})", item.Current.Name,
                                              item.Current.IsEnabled ? "enabled" : "disabled");
                    return type == ControlType.StatusBar ? label + " " + Describe(item, ControlType.Text) : label;
                }));
        }
        catch (Exception error) { return error.Message; }
    }

    private static AutomationElement WaitFor(string checkpoint, Func<AutomationElement> attempt, Func<string> describe = null)
    {
        var watch = Stopwatch.StartNew();
        while (watch.ElapsedMilliseconds < 5000)
        {
            try
            {
                var result = attempt();
                if (result != null) return result;
            }
            catch (ElementNotAvailableException) {}
            Thread.Sleep(50);
        }
        var details = describe == null ? "" : "\n" + describe();
        throw new InvalidOperationException("UI Automation checkpoint timed out: " + checkpoint + details);
    }

    private static IUIAutomationElement WaitForCom(string checkpoint, Func<IUIAutomationElement> attempt)
    {
        var watch = Stopwatch.StartNew();
        while (watch.ElapsedMilliseconds < 5000)
        {
            try
            {
                var result = attempt();
                if (result != null) return result;
            }
            catch (COMException) {}
            Thread.Sleep(50);
        }
        throw new InvalidOperationException("COM UI Automation checkpoint timed out: " + checkpoint);
    }

    private static bool WaitUntil(int timeoutMs, Func<bool> condition)
    {
        var watch = Stopwatch.StartNew();
        while (watch.ElapsedMilliseconds < timeoutMs)
        {
            try
            {
                if (condition()) return true;
            }
            catch (ElementNotAvailableException) {}
            catch (COMException) {}
            Thread.Sleep(50);
        }
        return false;
    }

    private static T Pattern<T>(AutomationElement element, AutomationPattern pattern) where T : class
    {
        object value;
        Require(element.TryGetCurrentPattern(pattern, out value), element.Current.Name + " lacks " + pattern.ProgrammaticName);
        return (T)value;
    }

    private static void Invoke(AutomationElement element)
    {
        Pattern<InvokePattern>(element, InvokePattern.Pattern).Invoke();
    }

    private static void SetValue(AutomationElement element, string value)
    {
        Pattern<ValuePattern>(element, ValuePattern.Pattern).SetValue(value);
    }

    private static string Value(AutomationElement element)
    {
        return Pattern<ValuePattern>(element, ValuePattern.Pattern).Current.Value;
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private sealed class NotificationRecord
    {
        public UiaNotificationKind Kind;
        public UiaNotificationProcessing Processing;
        public string DisplayString;
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    private sealed class NotificationCollector : IUIAutomationNotificationEventHandler, IDisposable
    {
        private readonly IUIAutomation5 uia;
        private readonly IUIAutomationElement scopeElement;
        private readonly object gate = new object();
        private readonly List<NotificationRecord> records = new List<NotificationRecord>();
        private readonly ManualResetEventSlim updated = new ManualResetEventSlim(false);
        private readonly UiaNotificationKind? onlyKind;
        private bool disposed;

        // With onlyKind, the collector keeps only notifications of that kind,
        // so other announcements in the window, such as a live region that
        // AccessKit reports as Kind=Other, cannot shift the indexes a check reads.
        public NotificationCollector(IUIAutomation5 uia, IUIAutomationElement scopeElement,
                                     UiaNotificationKind? onlyKind = null)
        {
            this.uia = uia;
            this.scopeElement = scopeElement;
            this.onlyKind = onlyKind;
            this.uia.AddNotificationEventHandler(scopeElement, TreeScopeSubtree, IntPtr.Zero, this);
        }

        public void HandleNotificationEvent(
            IUIAutomationElement sender,
            UiaNotificationKind notificationKind,
            UiaNotificationProcessing notificationProcessing,
            string displayString,
            string activityId)
        {
            lock (gate)
            {
                if (disposed) return;
                if (onlyKind.HasValue && notificationKind != onlyKind.Value) return;
                records.Add(new NotificationRecord
                {
                    Kind = notificationKind,
                    Processing = notificationProcessing,
                    DisplayString = displayString ?? ""
                });
                updated.Set();
            }
        }

        public bool WaitForCount(int expectedCount, int timeoutMs)
        {
            var watch = Stopwatch.StartNew();
            while (true)
            {
                lock (gate)
                {
                    if (records.Count >= expectedCount) return true;
                    updated.Reset();
                }
                int remaining = timeoutMs - (int)watch.ElapsedMilliseconds;
                if (remaining <= 0) return false;
                updated.Wait(Math.Min(remaining, 100));
            }
        }

        public NotificationRecord GetAt(int index)
        {
            lock (gate)
            {
                return records[index];
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                if (disposed) return;
                disposed = true;
            }
            try { uia.RemoveNotificationEventHandler(scopeElement, this); }
            catch (COMException) {}
            updated.Dispose();
        }
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    private sealed class ComEventCollector : IUIAutomationEventHandler, IDisposable
    {
        private readonly IUIAutomation5 uia;
        private readonly IUIAutomationElement scopeElement;
        private readonly int eventId;
        private readonly object gate = new object();
        private readonly ManualResetEventSlim updated = new ManualResetEventSlim(false);
        private int count;
        private bool disposed;

        public ComEventCollector(IUIAutomation5 uia, IUIAutomationElement scopeElement, int eventId, int scope)
        {
            this.uia = uia;
            this.scopeElement = scopeElement;
            this.eventId = eventId;
            this.uia.AddAutomationEventHandler(eventId, scopeElement, scope, IntPtr.Zero, this);
        }

        public void HandleAutomationEvent(IUIAutomationElement sender, int firedEventId)
        {
            lock (gate)
            {
                if (disposed) return;
                count++;
                updated.Set();
            }
        }

        public bool WaitForCount(int expectedCount, int timeoutMs)
        {
            var watch = Stopwatch.StartNew();
            while (true)
            {
                lock (gate)
                {
                    if (count >= expectedCount) return true;
                    updated.Reset();
                }
                int remaining = timeoutMs - (int)watch.ElapsedMilliseconds;
                if (remaining <= 0) return false;
                updated.Wait(Math.Min(remaining, 100));
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                if (disposed) return;
                disposed = true;
            }
            try { uia.RemoveAutomationEventHandler(eventId, scopeElement, this); }
            catch (COMException) {}
            updated.Dispose();
        }
    }

    private sealed class LoopbackResponse : IDisposable
    {
        // The HTTP example grants this endpoint in Win.Features.http.
        private readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 48393);
        private readonly Thread worker;
        public string Url { get; private set; }
        public readonly ManualResetEvent RequestReceived = new ManualResetEvent(false);
        public readonly ManualResetEvent Complete = new ManualResetEvent(false);

        public LoopbackResponse()
        {
            listener.Start();
            Url = "http://127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port + "/";
            worker = new Thread(Reply) { IsBackground = true };
            worker.Start();
        }

        private void Reply()
        {
            try
            {
                using (var client = listener.AcceptTcpClient())
                using (var stream = client.GetStream())
                {
                    client.ReceiveTimeout = 4000;
                    int matched = 0;
                    byte[] ending = { 13, 10, 13, 10 };
                    for (int read = 0; read < 8192 && matched < ending.Length; read++)
                    {
                        var next = stream.ReadByte();
                        if (next < 0) return;
                        matched = next == ending[matched] ? matched + 1 : next == 13 ? 1 : 0;
                    }
                    if (matched != ending.Length) return;
                    RequestReceived.Set();
                    if (!Complete.WaitOne(8000)) return;
                    var body = Encoding.ASCII.GetBytes("Local accessibility check.");
                    var headers = Encoding.ASCII.GetBytes(
                        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: text/plain\r\nContent-Length: "
                        + body.Length + "\r\n\r\n");
                    stream.Write(headers, 0, headers.Length);
                    stream.Write(body, 0, body.Length);
                }
            }
            catch (SocketException) {}
            catch (System.IO.IOException) {}
            catch (InvalidOperationException) {}
        }

        public void Dispose()
        {
            listener.Stop();
            Complete.Set();
            worker.Join(4500);
            RequestReceived.Dispose();
            Complete.Dispose();
        }
    }
}
