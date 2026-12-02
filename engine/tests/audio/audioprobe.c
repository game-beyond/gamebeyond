/* audioprobe: what a Windows program sees as playback devices, from one long-lived process.
 *
 *   audioprobe.exe          probe once, then again every time Enter is pressed (q quits)
 *   audioprobe.exe --once   probe once and exit (run as a fresh process)
 *
 * Each probe makes a new IMMDeviceEnumerator, like a launcher's "sound card check" would,
 * lists render endpoints in every state, opens the default one through WASAPI
 * (Activate, GetMixFormat, Initialize, a short silent Start/Stop) and through XAudio2 2.9
 * (XAudio2Create, CreateMasteringVoice on the default device).
 *
 * build: x86_64-w64-mingw32-gcc -O1 -o audioprobe.exe audioprobe.c -lole32 -luuid
 */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <stdio.h>
#include <initguid.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <functiondiscoverykeys_devpkey.h>
#include <xaudio2.h>

static const char *state_name(DWORD state)
{
    switch (state)
    {
    case DEVICE_STATE_ACTIVE: return "ACTIVE";
    case DEVICE_STATE_DISABLED: return "DISABLED";
    case DEVICE_STATE_NOTPRESENT: return "NOTPRESENT";
    case DEVICE_STATE_UNPLUGGED: return "UNPLUGGED";
    }
    return "?";
}

static void print_device(const char *label, IMMDevice *device)
{
    IPropertyStore *store;
    PROPVARIANT name;
    WCHAR *id = NULL;
    DWORD state = 0;

    PropVariantInit(&name);
    IMMDevice_GetId(device, &id);
    IMMDevice_GetState(device, &state);
    if (SUCCEEDED(IMMDevice_OpenPropertyStore(device, STGM_READ, &store)))
    {
        IPropertyStore_GetValue(store, &PKEY_Device_FriendlyName, &name);
        IPropertyStore_Release(store);
    }
    printf("  %s %-10s %ls  %ls\n", label, state_name(state),
           name.vt == VT_LPWSTR ? name.pwszVal : L"(no name)", id ? id : L"(no id)");
    PropVariantClear(&name);
    CoTaskMemFree(id);
}

static void probe_wasapi(void)
{
    IMMDeviceEnumerator *enumerator;
    IMMDeviceCollection *devices;
    IMMDevice *device;
    IAudioClient *client;
    WAVEFORMATEX *format = NULL;
    UINT32 count, i, frames;
    HRESULT hr;

    hr = CoCreateInstance(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_INPROC_SERVER,
                          &IID_IMMDeviceEnumerator, (void **)&enumerator);
    if (FAILED(hr)) { printf("  MMDeviceEnumerator: %08lx\n", hr); return; }

    if (SUCCEEDED(IMMDeviceEnumerator_EnumAudioEndpoints(enumerator, eRender, DEVICE_STATEMASK_ALL, &devices)))
    {
        IMMDeviceCollection_GetCount(devices, &count);
        printf("render endpoints: %u\n", count);
        for (i = 0; i < count; i++)
            if (SUCCEEDED(IMMDeviceCollection_Item(devices, i, &device)))
            {
                print_device("   ", device);
                IMMDevice_Release(device);
            }
        IMMDeviceCollection_Release(devices);
    }

    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &device);
    printf("GetDefaultAudioEndpoint(eRender, eConsole): %08lx\n", hr);
    if (FAILED(hr)) goto done;
    print_device("def", device);

    hr = IMMDevice_Activate(device, &IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&client);
    printf("  Activate(IAudioClient): %08lx\n", hr);
    if (SUCCEEDED(hr))
    {
        hr = IAudioClient_GetMixFormat(client, &format);
        printf("  GetMixFormat: %08lx", hr);
        if (SUCCEEDED(hr))
            printf("  %u ch, %lu Hz, %u bit", format->nChannels, format->nSamplesPerSec, format->wBitsPerSample);
        printf("\n");
        if (SUCCEEDED(hr))
        {
            hr = IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED, 0, 10000000 / 10, 0, format, NULL);
            printf("  Initialize(shared, mix format): %08lx\n", hr);
            if (SUCCEEDED(hr) && SUCCEEDED(IAudioClient_GetBufferSize(client, &frames)))
            {
                printf("  buffer %u frames\n", frames);
                hr = IAudioClient_Start(client);
                printf("  Start: %08lx\n", hr);
                Sleep(200);
                IAudioClient_Stop(client);
            }
            CoTaskMemFree(format);
        }
        IAudioClient_Release(client);
    }
    IMMDevice_Release(device);
done:
    IMMDeviceEnumerator_Release(enumerator);
}

typedef HRESULT (WINAPI *xaudio2_create_func)(IXAudio2 **, UINT32, XAUDIO2_PROCESSOR);

static void probe_xaudio2(void)
{
    static HMODULE module;
    xaudio2_create_func create;
    IXAudio2MasteringVoice *master;
    IXAudio2 *xaudio;
    HRESULT hr;

    if (!module && !(module = LoadLibraryA("xaudio2_9.dll")))
    {
        printf("xaudio2_9.dll: not loadable (%lu)\n", GetLastError());
        return;
    }
    if (!(create = (xaudio2_create_func)GetProcAddress(module, "XAudio2Create")))
    {
        printf("XAudio2Create: not exported\n");
        return;
    }
    hr = create(&xaudio, 0, XAUDIO2_DEFAULT_PROCESSOR);
    printf("XAudio2Create: %08lx\n", hr);
    if (FAILED(hr)) return;
    hr = IXAudio2_CreateMasteringVoice(xaudio, &master, XAUDIO2_DEFAULT_CHANNELS,
                                       XAUDIO2_DEFAULT_SAMPLERATE, 0, NULL, NULL, AudioCategory_GameEffects);
    printf("  CreateMasteringVoice(default device): %08lx\n", hr);
    if (SUCCEEDED(hr)) IXAudio2MasteringVoice_DestroyVoice(master);
    IXAudio2_Release(xaudio);
}

static void probe(void)
{
    SYSTEMTIME now;

    GetLocalTime(&now);
    printf("\n--- probe pid %lu at %02u:%02u:%02u ---\n", GetCurrentProcessId(), now.wHour, now.wMinute, now.wSecond);
    probe_wasapi();
    probe_xaudio2();
    fflush(stdout);
}

int main(int argc, char **argv)
{
    int once = argc > 1 && !strcmp(argv[1], "--once");
    char line[16];

    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    probe();
    while (!once)
    {
        printf("Enter: probe again in this process, q: quit > ");
        fflush(stdout);
        if (!fgets(line, sizeof(line), stdin) || line[0] == 'q') break;
        probe();
    }
    CoUninitialize();
    return 0;
}
