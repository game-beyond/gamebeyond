/* Minimal console PE for the M4 smoke test. Built for both i386 and x86_64 by
 * scripts/smoke-test.sh with the pinned llvm-mingw toolchain.
 *
 * Every line prefixed "gbe:" is deterministic and asserted verbatim by the
 * harness; "info:" lines carry host-dependent values and are logged only.
 * The exit code is a fixed sentinel so a wine wrapper that swallows the child
 * status cannot be mistaken for a pass.
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>

#define SMOKE_EXIT 42

static int fail(const char *what)
{
    printf("gbe: FAIL %s (err %lu)\n", what, (unsigned long)GetLastError());
    return 1;
}

int main(void)
{
    SYSTEM_INFO si;
    OSVERSIONINFOA os;
    char path[MAX_PATH], tmp[MAX_PATH], file[MAX_PATH], back[64];
    HANDLE h;
    DWORD written = 0, got = 0;
    BOOL wow64 = FALSE;
    void *block;
    HKEY key;

    setvbuf(stdout, NULL, _IONBF, 0);
    printf("gbe: start\n");
    printf("gbe: pointer-bits %d\n", (int)(sizeof(void *) * 8));

    /* ntdll/kernel32 basics through the WoW64 thunks on the i386 build */
    if (!GetModuleFileNameA(NULL, path, sizeof(path))) return fail("GetModuleFileNameA");
    printf("gbe: module-name-ok\n");
    printf("info: module %s\n", path);

    GetSystemInfo(&si);
    if (!si.dwPageSize) return fail("GetSystemInfo");
    printf("gbe: sysinfo-ok\n");
    printf("info: processor-architecture %u page-size %lu cpus %lu\n",
           (unsigned)si.wProcessorArchitecture, (unsigned long)si.dwPageSize,
           (unsigned long)si.dwNumberOfProcessors);

    /* the point of the 32-bit run: it must be seen as a WoW64 process */
    if (!IsWow64Process(GetCurrentProcess(), &wow64)) return fail("IsWow64Process");
    printf("gbe: wow64 %s\n", wow64 ? "yes" : "no");

    os.dwOSVersionInfoSize = sizeof(os);
    if (!GetVersionExA(&os)) return fail("GetVersionExA");
    printf("gbe: osversion-ok\n");
    printf("info: windows %lu.%lu build %lu\n", (unsigned long)os.dwMajorVersion,
           (unsigned long)os.dwMinorVersion, (unsigned long)os.dwBuildNumber);

    /* heap */
    block = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, 1 << 20);
    if (!block) return fail("HeapAlloc");
    memset(block, 0x5a, 1 << 20);
    if (((unsigned char *)block)[(1 << 20) - 1] != 0x5a) return fail("heap readback");
    HeapFree(GetProcessHeap(), 0, block);
    printf("gbe: heap-ok\n");

    /* file i/o through the unix side */
    if (!GetTempPathA(sizeof(tmp), tmp)) return fail("GetTempPathA");
    snprintf(file, sizeof(file), "%sgbe-smoke-%lu.txt", tmp, (unsigned long)GetCurrentProcessId());
    h = CreateFileA(file, GENERIC_READ | GENERIC_WRITE, 0, NULL,
                    CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return fail("CreateFileA");
    if (!WriteFile(h, "gamebeyond", 10, &written, NULL) || written != 10) return fail("WriteFile");
    if (SetFilePointer(h, 0, NULL, FILE_BEGIN) != 0) return fail("SetFilePointer");
    memset(back, 0, sizeof(back));
    if (!ReadFile(h, back, 10, &got, NULL) || got != 10) return fail("ReadFile");
    CloseHandle(h);
    DeleteFileA(file);
    if (memcmp(back, "gamebeyond", 10)) return fail("file readback");
    printf("gbe: file-io-ok\n");

    /* registry, i.e. the wineserver round trip */
    if (RegOpenKeyExA(HKEY_LOCAL_MACHINE,
                      "Software\\Microsoft\\Windows NT\\CurrentVersion",
                      0, KEY_READ, &key) != ERROR_SUCCESS) return fail("RegOpenKeyExA");
    RegCloseKey(key);
    printf("gbe: registry-ok\n");

    printf("gbe: done\n");
    return SMOKE_EXIT;
}
