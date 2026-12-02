/* Minimal GUI-subsystem PE for the M4 smoke test: creates a real top-level
 * window, waits until the display driver has actually painted it, then closes
 * itself. No manual interaction, and a watchdog timer guarantees termination
 * even if the driver never delivers a message.
 *
 * argv[1], when present, is a log file; the same "gbe:" lines go to stdout so
 * the harness can assert them whichever way wine wires up the std handles.
 */
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#define SMOKE_EXIT      43
#define TIMER_CLOSE     1
#define TIMER_WATCHDOG  2
#define WATCHDOG_MS     15000

static FILE *logfile;
static int paints;
static int created;

static void note(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    fflush(stdout);
    if (logfile)
    {
        va_start(ap, fmt);
        vfprintf(logfile, fmt, ap);
        va_end(ap);
        fflush(logfile);
    }
}

static LRESULT CALLBACK proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    PAINTSTRUCT ps;
    HDC dc;

    switch (msg)
    {
    case WM_CREATE:
        created = 1;
        note("gbe: wm-create\n");
        return 0;
    case WM_PAINT:
        dc = BeginPaint(hwnd, &ps);
        if (dc) FillRect(dc, &ps.rcPaint, (HBRUSH)(COLOR_WINDOW + 1));
        EndPaint(hwnd, &ps);
        if (!paints++)
        {
            note("gbe: wm-paint\n");
            /* first paint proves the driver is live; close shortly after so a
             * human watching sees a window and the harness never blocks */
            SetTimer(hwnd, TIMER_CLOSE, 700, NULL);
        }
        return 0;
    case WM_TIMER:
        if (wp == TIMER_CLOSE)
        {
            KillTimer(hwnd, TIMER_CLOSE);
            note("gbe: self-close\n");
            PostMessageW(hwnd, WM_CLOSE, 0, 0);
        }
        else if (wp == TIMER_WATCHDOG)
        {
            note("gbe: FAIL watchdog fired after %d ms, paints=%d\n", WATCHDOG_MS, paints);
            PostQuitMessage(1);
        }
        return 0;
    case WM_CLOSE:
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        note("gbe: wm-destroy\n");
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

int main(int argc, char **argv)
{
    WNDCLASSEXW wc;
    MSG msg;
    HWND hwnd;
    RECT rect;
    int cx, cy;

    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc > 1 && (logfile = fopen(argv[1], "w")) == NULL)
    {
        printf("gbe: FAIL cannot open log %s\n", argv[1]);
        return 1;
    }

    note("gbe: start\n");
    note("gbe: pointer-bits %d\n", (int)(sizeof(void *) * 8));

    /* the null display driver reports a zero-sized screen; winemac.drv does not */
    cx = GetSystemMetrics(SM_CXSCREEN);
    cy = GetSystemMetrics(SM_CYSCREEN);
    if (cx <= 0 || cy <= 0)
    {
        note("gbe: FAIL no display driver (screen %dx%d)\n", cx, cy);
        return 1;
    }
    note("gbe: display-driver-ok\n");
    note("info: screen %dx%d monitors %d\n", cx, cy, GetSystemMetrics(SM_CMONITORS));

    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = proc;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.hCursor = LoadCursorW(NULL, (const WCHAR *)IDC_ARROW);
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    wc.lpszClassName = L"GameBeyondSmoke";
    if (!RegisterClassExW(&wc))
    {
        note("gbe: FAIL RegisterClassExW (err %lu)\n", (unsigned long)GetLastError());
        return 1;
    }

    hwnd = CreateWindowExW(0, L"GameBeyondSmoke", L"GameBeyond smoke test",
                           WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                           480, 320, NULL, NULL, wc.hInstance, NULL);
    if (!hwnd || !created)
    {
        note("gbe: FAIL CreateWindowExW (err %lu)\n", (unsigned long)GetLastError());
        return 1;
    }
    note("gbe: window-created\n");

    SetTimer(hwnd, TIMER_WATCHDOG, WATCHDOG_MS, NULL);
    ShowWindow(hwnd, SW_SHOWNORMAL);
    UpdateWindow(hwnd);

    if (!IsWindowVisible(hwnd))
    {
        note("gbe: FAIL window is not visible\n");
        return 1;
    }
    if (!GetWindowRect(hwnd, &rect) || rect.right <= rect.left)
    {
        note("gbe: FAIL GetWindowRect\n");
        return 1;
    }
    note("gbe: window-visible\n");
    note("info: window rect %ldx%ld at %ld,%ld\n", (long)(rect.right - rect.left),
         (long)(rect.bottom - rect.top), (long)rect.left, (long)rect.top);

    while (GetMessageW(&msg, NULL, 0, 0) > 0)
    {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    if (msg.wParam != 0)
    {
        note("gbe: FAIL message loop exited with %d\n", (int)msg.wParam);
        return 1;
    }
    if (!paints)
    {
        note("gbe: FAIL window was never painted\n");
        return 1;
    }
    if (IsWindow(hwnd))
    {
        note("gbe: FAIL window still exists after WM_DESTROY\n");
        return 1;
    }
    note("gbe: window-closed\n");
    note("gbe: done\n");
    if (logfile) fclose(logfile);
    return SMOKE_EXIT;
}
