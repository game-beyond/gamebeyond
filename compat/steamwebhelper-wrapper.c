/*
 * SPDX-License-Identifier: MIT
 * Derived from notpop/steam-on-m1-wine (commit 540037e).
 * Adds the Chromium flags needed by Steam under Wine on Apple silicon.
 */
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif

#include <windows.h>
#include <stdlib.h>
#include <wchar.h>

#define EXTRA_FLAGS L"--disable-gpu --single-process"
#define REAL_BINARY L"steamwebhelper_real.exe"

static wchar_t *real_binary_path(void)
{
    wchar_t self[MAX_PATH];
    DWORD length = GetModuleFileNameW(NULL, self, MAX_PATH);
    if (length == 0 || length >= MAX_PATH) return NULL;
    wchar_t *slash = wcsrchr(self, L'\\');
    if (!slash) return NULL;
    *(slash + 1) = L'\0';

    size_t capacity = wcslen(self) + wcslen(REAL_BINARY) + 1;
    wchar_t *real = calloc(capacity, sizeof(*real));
    if (!real) return NULL;
    wcscpy(real, self);
    wcscat(real, REAL_BINARY);
    return real;
}

static const wchar_t *forwarded_arguments(void)
{
    const wchar_t *command = GetCommandLineW();
    int quoted = 0;
    if (!command) return L"";
    while (*command) {
        if (*command == L'"') quoted = !quoted;
        else if (*command == L' ' && !quoted) break;
        ++command;
    }
    while (*command == L' ') ++command;
    return command;
}

int wmain(void)
{
    wchar_t *real = real_binary_path();
    if (!real) return 1;
    const wchar_t *arguments = forwarded_arguments();
    size_t capacity = wcslen(real) + wcslen(EXTRA_FLAGS) +
                      wcslen(arguments) + 8;
    wchar_t *command = calloc(capacity, sizeof(*command));
    if (!command) {
        free(real);
        return 1;
    }
    _snwprintf(command, capacity, L"\"%ls\" %ls %ls",
               real, EXTRA_FLAGS, arguments);

    STARTUPINFOW startup;
    PROCESS_INFORMATION process;
    ZeroMemory(&startup, sizeof(startup));
    ZeroMemory(&process, sizeof(process));
    startup.cb = sizeof(startup);
    BOOL started = CreateProcessW(real, command, NULL, NULL, TRUE, 0,
                                  NULL, NULL, &startup, &process);
    free(command);
    free(real);
    if (!started) return 1;
    WaitForSingleObject(process.hProcess, INFINITE);
    DWORD exit_code = 1;
    GetExitCodeProcess(process.hProcess, &exit_code);
    CloseHandle(process.hProcess);
    CloseHandle(process.hThread);
    return (int)exit_code;
}
