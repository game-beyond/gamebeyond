/*
 * SPDX-License-Identifier: MIT
 * Starts Rockstar Social Club's Chromium helper with the in-process ANGLE
 * SwiftShader path used by CrossOver when CEF 143 runs on Apple silicon.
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

#define EXTRA_FLAGS \
    L"--in-process-gpu --use-gl=angle --use-angle=swiftshader"
#define REAL_BINARY L"SocialClubHelper_real.exe"

/* Kept in the PE so the runtime can distinguish our shim from a vendor update. */
__declspec(dllexport) const char gamebeyond_wrapper_id[] =
    "GAMEBEYOND_SOCIALCLUB_WRAPPER_V1";

static wchar_t *real_binary_path(void)
{
    wchar_t self[MAX_PATH];
    DWORD length = GetModuleFileNameW(NULL, self, MAX_PATH);
    wchar_t *slash;
    wchar_t *real;
    size_t capacity;

    if (length == 0 || length >= MAX_PATH) return NULL;
    slash = wcsrchr(self, L'\\');
    if (!slash) return NULL;
    *(slash + 1) = L'\0';
    capacity = wcslen(self) + wcslen(REAL_BINARY) + 1;
    real = calloc(capacity, sizeof(*real));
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
    while (*command == L' ' || *command == L'\t') ++command;
    /* CreateProcess permits lpCommandLine to contain arguments only. */
    if (*command == L'-' || *command == L'/') return command;
    while (*command) {
        if (*command == L'"') quoted = !quoted;
        else if ((*command == L' ' || *command == L'\t') && !quoted) break;
        ++command;
    }
    while (*command == L' ' || *command == L'\t') ++command;
    return command;
}

int wmain(void)
{
    wchar_t *real = real_binary_path();
    const wchar_t *arguments;
    wchar_t *command;
    size_t capacity;
    STARTUPINFOW startup;
    PROCESS_INFORMATION process;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION job_limits;
    HANDLE job = NULL;
    BOOL started;
    DWORD exit_code = 1;

    if (!real) return 1;
    arguments = forwarded_arguments();
    capacity = wcslen(real) + wcslen(EXTRA_FLAGS) + wcslen(arguments) + 8;
    command = calloc(capacity, sizeof(*command));
    if (!command) {
        free(real);
        return 1;
    }
    _snwprintf(command, capacity, L"\"%ls\" %ls %ls",
               real, EXTRA_FLAGS, arguments);

    ZeroMemory(&startup, sizeof(startup));
    ZeroMemory(&process, sizeof(process));
    startup.cb = sizeof(startup);
    started = CreateProcessW(real, command, NULL, NULL, TRUE, CREATE_SUSPENDED,
                             NULL, NULL, &startup, &process);
    free(command);
    free(real);
    if (!started) return 1;
    job = CreateJobObjectW(NULL, NULL);
    if (job) {
        ZeroMemory(&job_limits, sizeof(job_limits));
        job_limits.BasicLimitInformation.LimitFlags =
            JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation,
                                     &job_limits, sizeof(job_limits)) ||
            !AssignProcessToJobObject(job, process.hProcess)) {
            CloseHandle(job);
            job = NULL;
        }
    }
    ResumeThread(process.hThread);
    WaitForSingleObject(process.hProcess, INFINITE);
    GetExitCodeProcess(process.hProcess, &exit_code);
    CloseHandle(process.hProcess);
    CloseHandle(process.hThread);
    if (job) CloseHandle(job);
    return (int)exit_code;
}
