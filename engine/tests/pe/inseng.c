/* The Active Setup install engine (inseng.dll) as Microsoft's DirectX setup
 * (dxwsetup.exe, 2009-2011) drives it: register a callback, load a CIF, and
 * download a component from a base URL. Wine's stubbed engine answers the
 * callback with E_NOTIMPL and the setup ends in "An internal system error
 * occurred". Built 32-bit by scripts/smoke-test.sh; exits 42 when the file
 * arrives and every call succeeded. mingw has no inseng.h, so the two
 * interfaces are declared here in vtable order.
 */
#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <stdio.h>
#include <string.h>

static const CLSID CLSID_InstallEngine =
    {0x6e449686, 0xc509, 0x11cf, {0xaa, 0xfa, 0x00, 0xaa, 0x00, 0xb6, 0x01, 0x5c}};
static const IID IID_IInstallEngine2 =
    {0x6e449689, 0xc509, 0x11cf, {0xaa, 0xfa, 0x00, 0xaa, 0x00, 0xb6, 0x01, 0x5c}};
static const IID IID_IInstallEngineCallback =
    {0x6e449685, 0xc509, 0x11cf, {0xaa, 0xfa, 0x00, 0xaa, 0x00, 0xb6, 0x01, 0x5c}};

typedef struct callback callback;
typedef struct
{
    HRESULT (WINAPI *QueryInterface)(callback *, REFIID, void **);
    ULONG (WINAPI *AddRef)(callback *);
    ULONG (WINAPI *Release)(callback *);
    HRESULT (WINAPI *OnEngineStatusChange)(callback *, DWORD, DWORD);
    HRESULT (WINAPI *OnStartInstall)(callback *, DWORD, DWORD);
    HRESULT (WINAPI *OnStartComponent)(callback *, const char *, DWORD, DWORD, const char *);
    HRESULT (WINAPI *OnComponentProgress)(callback *, const char *, DWORD, const char *, const char *, ULONG, ULONG);
    HRESULT (WINAPI *OnStopComponent)(callback *, const char *, HRESULT, DWORD, const char *, DWORD);
    HRESULT (WINAPI *OnStopInstall)(callback *, HRESULT, const char *, DWORD);
    HRESULT (WINAPI *OnEngineProblem)(callback *, DWORD, DWORD *);
} callback_vtbl;
struct callback { const callback_vtbl *lpVtbl; HANDLE done; HRESULT result; };

typedef struct engine engine;
typedef struct
{
    HRESULT (WINAPI *QueryInterface)(engine *, REFIID, void **);
    ULONG (WINAPI *AddRef)(engine *);
    ULONG (WINAPI *Release)(engine *);
    HRESULT (WINAPI *GetEngineStatus)(engine *, DWORD *);
    HRESULT (WINAPI *SetCifFile)(engine *, const char *, const char *);
    HRESULT (WINAPI *DownloadComponents)(engine *, DWORD);
    HRESULT (WINAPI *InstallComponents)(engine *, DWORD);
    HRESULT (WINAPI *EnumInstallIDs)(engine *, UINT, char **);
    HRESULT (WINAPI *EnumDownloadIDs)(engine *, UINT, char **);
    HRESULT (WINAPI *IsComponentInstalled)(engine *, const char *, DWORD *);
    HRESULT (WINAPI *RegisterInstallEngineCallback)(engine *, callback *);
    HRESULT (WINAPI *UnregisterInstallEngineCallback)(engine *);
    HRESULT (WINAPI *SetAction)(engine *, const char *, DWORD, DWORD);
    HRESULT (WINAPI *GetSizes)(engine *, const char *, void *);
    HRESULT (WINAPI *LaunchExtraCommand)(engine *, const char *, const char *);
    HRESULT (WINAPI *GetDisplayName)(engine *, const char *, const char *);
    HRESULT (WINAPI *SetBaseUrl)(engine *, const char *);
    HRESULT (WINAPI *SetDownloadDir)(engine *, const char *);
    HRESULT (WINAPI *SetInstallDrive)(engine *, char);
    HRESULT (WINAPI *SetInstallOptions)(engine *, DWORD);
    HRESULT (WINAPI *SetHWND)(engine *, HWND);
    HRESULT (WINAPI *SetIStream)(engine *, void *);
    HRESULT (WINAPI *Abort)(engine *, DWORD);
    HRESULT (WINAPI *Suspend)(engine *);
    HRESULT (WINAPI *Resume)(engine *);
    HRESULT (WINAPI *SetLocalCif)(engine *, const char *);
    HRESULT (WINAPI *GetICifFile)(engine *, void **);
} engine_vtbl;
struct engine { const engine_vtbl *lpVtbl; };

static HRESULT WINAPI cb_QueryInterface(callback *cb, REFIID riid, void **out)
{
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IInstallEngineCallback))
    {
        *out = cb;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}
static ULONG WINAPI cb_AddRef(callback *cb) { return 2; }
static ULONG WINAPI cb_Release(callback *cb) { return 1; }
static HRESULT WINAPI cb_OnEngineStatusChange(callback *cb, DWORD status, DWORD sub) { return S_OK; }
static HRESULT WINAPI cb_OnStartInstall(callback *cb, DWORD dl, DWORD inst) { return S_OK; }
static HRESULT WINAPI cb_OnStartComponent(callback *cb, const char *id, DWORD dl, DWORD inst, const char *s) { return S_OK; }
static HRESULT WINAPI cb_OnComponentProgress(callback *cb, const char *id, DWORD phase, const char *s,
                                             const char *msg, ULONG progress, ULONG max) { return S_OK; }
static HRESULT WINAPI cb_OnStopComponent(callback *cb, const char *id, HRESULT hr, DWORD phase, const char *s, DWORD status)
{
    printf("gbe: component %s done, hr %#lx\n", id, hr);
    return S_OK;
}
static HRESULT WINAPI cb_OnStopInstall(callback *cb, HRESULT hr, const char *s, DWORD status)
{
    cb->result = hr;
    SetEvent(cb->done);
    return S_OK;
}
static HRESULT WINAPI cb_OnEngineProblem(callback *cb, DWORD problem, DWORD *action)
{
    *action = 0; /* no retry */
    return S_OK;
}

static const callback_vtbl cb_vtbl =
{
    cb_QueryInterface, cb_AddRef, cb_Release, cb_OnEngineStatusChange, cb_OnStartInstall,
    cb_OnStartComponent, cb_OnComponentProgress, cb_OnStopComponent, cb_OnStopInstall, cb_OnEngineProblem
};

static int check(const char *what, HRESULT hr)
{
    printf("gbe: %s %#lx\n", what, hr);
    return SUCCEEDED(hr);
}

static void write_file(const char *path, const char *text)
{
    FILE *f = fopen(path, "wb");
    if (f) { fputs(text, f); fclose(f); }
}

int main(void)
{
    char temp[MAX_PATH], src[MAX_PATH], dst[MAX_PATH], cif[MAX_PATH], url[MAX_PATH * 2], file[MAX_PATH], got[16] = {0};
    callback cb = { &cb_vtbl, NULL, E_PENDING };
    engine *eng = NULL;
    FILE *f;
    char *p;
    int ok = 1;

    GetTempPathA(sizeof(temp), temp);
    snprintf(src, sizeof(src), "%sgbe-inseng-src", temp);
    snprintf(dst, sizeof(dst), "%sgbe-inseng-dst", temp);
    snprintf(cif, sizeof(cif), "%s\\test.cif", src);
    CreateDirectoryA(src, NULL);
    CreateDirectoryA(dst, NULL);
    snprintf(file, sizeof(file), "%s\\payload.bin", src);
    write_file(file, "gamebeyond");
    write_file(cif, "[Version]\r\nDisplayName=GameBeyond test\r\n\r\n"
                    "[Payload]\r\nDisplayName=Payload\r\nURL1=\"payload.bin\",2\r\nSize=1,1\r\n");
    snprintf(file, sizeof(file), "%s\\payload.bin", dst);
    DeleteFileA(file);

    snprintf(url, sizeof(url), "file:///%s", src);
    for (p = url; *p; p++) if (*p == '\\') *p = '/';

    CoInitialize(NULL);
    cb.done = CreateEventA(NULL, TRUE, FALSE, NULL);
    if (!check("create", CoCreateInstance(&CLSID_InstallEngine, NULL, CLSCTX_INPROC_SERVER,
                                          &IID_IInstallEngine2, (void **)&eng)))
        return 1;
    ok &= check("register-callback", eng->lpVtbl->RegisterInstallEngineCallback(eng, &cb));
    ok &= check("base-url", eng->lpVtbl->SetBaseUrl(eng, url));
    ok &= check("download-dir", eng->lpVtbl->SetDownloadDir(eng, dst));
    ok &= check("local-cif", eng->lpVtbl->SetLocalCif(eng, cif));
    ok &= check("set-action", eng->lpVtbl->SetAction(eng, "Payload", 1, 0));
    if (ok && check("download", eng->lpVtbl->DownloadComponents(eng, 0)))
    {
        DWORD start = GetTickCount();
        MSG msg;

        /* the engine works on its own thread; keep this apartment's messages moving */
        while (MsgWaitForMultipleObjects(1, &cb.done, FALSE, 1000, QS_ALLINPUT) != WAIT_OBJECT_0
               && GetTickCount() - start < 30000)
            while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        ok &= check("download-finished", cb.result);
        if ((f = fopen(file, "rb"))) { fread(got, 1, sizeof(got) - 1, f); fclose(f); }
        printf("gbe: downloaded \"%s\"\n", got);
        ok &= !strcmp(got, "gamebeyond");
    }
    else ok = 0;
    ok &= check("unregister-callback", eng->lpVtbl->UnregisterInstallEngineCallback(eng));
    eng->lpVtbl->Release(eng);
    CoUninitialize();

    DeleteFileA(file);
    RemoveDirectoryA(dst);
    DeleteFileA(cif);
    snprintf(file, sizeof(file), "%s\\payload.bin", src);
    DeleteFileA(file);
    RemoveDirectoryA(src);
    return ok ? 42 : 1;
}
