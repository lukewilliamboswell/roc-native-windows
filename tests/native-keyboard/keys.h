// Keyboard input for the native keyboard probes. SendInput reaches whatever
// window is in front, so every key first checks that the app under test owns
// the foreground window and stops the probe otherwise.
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

#define PROBE_NOT_FOREGROUND 90

static HWND probe_window;

static int app_in_foreground(void) {
    DWORD app = 0, front = 0;
    HWND foreground = GetForegroundWindow();
    if (!foreground) return 0;
    GetWindowThreadProcessId(probe_window, &app);
    GetWindowThreadProcessId(foreground, &front);
    return app != 0 && app == front;
}

static void stop_unless_foreground(void) {
    if (app_in_foreground()) return;
    printf("the app under test lost the foreground before a key press "
           "(foreground=%p app=%p); stopped without sending input\n",
           (void *)GetForegroundWindow(), (void *)probe_window);
    fflush(stdout);
    PostMessageW(probe_window, WM_CLOSE, 0, 0);
    exit(PROBE_NOT_FOREGROUND);
}

// Brings the app to the front, or stops the probe when Windows refuses.
static void bring_to_front(HWND window) {
    probe_window = window;
    SetForegroundWindow(window);
    for (int attempt = 0; !app_in_foreground() && attempt < 40; ++attempt)
        Sleep(50);
    stop_unless_foreground();
}

static void add_key(INPUT *inputs, UINT *count, WORD code, DWORD flags) {
    inputs[*count] = (INPUT){ .type = INPUT_KEYBOARD };
    inputs[*count].ki.wVk = code;
    inputs[*count].ki.dwFlags = flags;
    ++*count;
}

// Sends one key, with Shift held when asked, as a single uninterrupted batch.
static void press(WORD code, int shift, DWORD pause) {
    INPUT inputs[4];
    UINT count = 0;
    if (shift) add_key(inputs, &count, VK_SHIFT, 0);
    add_key(inputs, &count, code, 0);
    add_key(inputs, &count, code, KEYEVENTF_KEYUP);
    if (shift) add_key(inputs, &count, VK_SHIFT, KEYEVENTF_KEYUP);
    stop_unless_foreground();
    if (SendInput(count, inputs, sizeof(INPUT)) != count) {
        printf("SendInput was blocked (error %lu)\n", GetLastError());
        PostMessageW(probe_window, WM_CLOSE, 0, 0);
        exit(PROBE_NOT_FOREGROUND + 1);
    }
    Sleep(pause);
}
