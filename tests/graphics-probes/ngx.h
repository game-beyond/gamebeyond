// NGX, the interface DLSS is reached through: exported function shapes and the
// parameter object's method order, written down as facts. The order is MSVC's
// for overloads: last declared first.
#ifndef GAMEBEYOND_NGX_H
#define GAMEBEYOND_NGX_H

#include "probe.h"

enum { NGX_SUCCESS = 1, NGX_API_VERSION = 0x15, NGX_SUPER_SAMPLING = 1, NGX_FRAME_GENERATION = 11 };
typedef unsigned int NgxResult;
typedef struct NgxHandle NgxHandle;
typedef struct NgxParameters NgxParameters;
struct NgxParameters {
  struct {
    void (*SetPointer)(NgxParameters *, const char *, void *);
    void (*SetD3D12)(NgxParameters *, const char *, ID3D12Resource *);
    void (*SetD3D11)(NgxParameters *, const char *, void *);
    void (*SetInt)(NgxParameters *, const char *, int);
    void (*SetUInt)(NgxParameters *, const char *, unsigned int);
    void (*SetDouble)(NgxParameters *, const char *, double);
    void (*SetFloat)(NgxParameters *, const char *, float);
    void (*SetULL)(NgxParameters *, const char *, unsigned long long);
    NgxResult (*GetPointer)(NgxParameters *, const char *, void **);
    NgxResult (*GetD3D12)(NgxParameters *, const char *, ID3D12Resource **);
    NgxResult (*GetD3D11)(NgxParameters *, const char *, void **);
    NgxResult (*GetInt)(NgxParameters *, const char *, int *);
    NgxResult (*GetUInt)(NgxParameters *, const char *, unsigned int *);
    NgxResult (*GetDouble)(NgxParameters *, const char *, double *);
    NgxResult (*GetFloat)(NgxParameters *, const char *, float *);
    NgxResult (*GetULL)(NgxParameters *, const char *, unsigned long long *);
    void (*Reset)(NgxParameters *);
  } *methods;
};

static NgxParameters *ngx;
static NgxResult (*ngx_create)(ID3D12GraphicsCommandList *, unsigned int, NgxParameters *, NgxHandle **);
static NgxResult (*ngx_evaluate)(ID3D12GraphicsCommandList *, const NgxHandle *, NgxParameters *, void *);

static void ngx_check(NgxResult result, const char *stage) {
  if (result == NGX_SUCCESS) return;
  probe_stage = stage;
  json_hex("ngx_result", result);
  json_hex("device_removed", (unsigned long)ID3D12Device_GetDeviceRemovedReason(device));
  failed(stage);
}

// -1 when the parameter is not there
static int ngx_int(const char *name) {
  int value = -1;
  return ngx->methods->GetInt(ngx, name, &value) == NGX_SUCCESS ? value : -1;
}

// the way the NGX SDK inside a game finds it: the registry names the folder
static void ngx_open(void) {
  WCHAR folder[MAX_PATH], path[MAX_PATH + 16];
  DWORD size = sizeof(folder);
  HMODULE module;
  NgxResult (*initialize)(const char *, unsigned int, const char *, const WCHAR *, ID3D12Device *, const void *, unsigned int);
  NgxResult (*capabilities)(NgxParameters **);
  NgxResult result;

  probe_stage = "ngx";
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"Software\\NVIDIA Corporation\\Global\\NGXCore", L"FullPath", RRF_RT_REG_SZ, NULL, folder, &size))
    unsupported("no NGXCore FullPath in the registry");
  json_wide("ngx_folder", folder);
  _snwprintf(path, ARRAYSIZE(path), L"%ls\\nvngx.dll", folder);
  module = LoadLibraryW(path);
  if (!module) {
    json_integer("load_error", GetLastError());
    unsupported("nvngx.dll did not load");
  }
  initialize = (void *)GetProcAddress(module, "NVSDK_NGX_D3D12_Init_ProjectID");
  capabilities = (void *)GetProcAddress(module, "NVSDK_NGX_D3D12_GetCapabilityParameters");
  ngx_create = (void *)GetProcAddress(module, "NVSDK_NGX_D3D12_CreateFeature");
  ngx_evaluate = (void *)GetProcAddress(module, "NVSDK_NGX_D3D12_EvaluateFeature");
  if (!initialize || !capabilities || !ngx_create || !ngx_evaluate) unsupported("nvngx.dll is a placeholder without NGX");
  // engine type 0 is "custom"
  result = initialize("a7d1c5f4-5d0f-4f5e-9d39-3c1d6f1a2b70", 0, "1.0", L"C:\\windows\\temp", device, NULL, NGX_API_VERSION);
  json_hex("ngx_init", result);
  if (result != NGX_SUCCESS) failed("NVSDK_NGX_D3D12_Init_ProjectID");
  ngx_check(capabilities(&ngx), "NVSDK_NGX_D3D12_GetCapabilityParameters");
  if (!ngx) failed("no capability parameters");
}

// a texture holding the given pixels, left in the given state
static ID3D12Resource *filled_texture(UINT width, UINT height, DXGI_FORMAT format, UINT pixel_bytes, const void *pixels, D3D12_RESOURCE_FLAGS flags, D3D12_RESOURCE_STATES state) {
  ID3D12Resource *texture = make_texture(width, height, format, flags, D3D12_RESOURCE_STATE_COPY_DEST);
  ID3D12Resource *upload = make_buffer(ROW_PITCH(width, pixel_bytes) * height, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_GENERIC_READ);
  char *rows = map(upload);
  UINT row;
  for (row = 0; row < height; row++)
    memcpy(rows + row * ROW_PITCH(width, pixel_bytes), (const char *)pixels + row * width * pixel_bytes, width * pixel_bytes);
  copy_texture(texture, upload, width, height, format, pixel_bytes, 0);
  transition(texture, D3D12_RESOURCE_STATE_COPY_DEST, state);
  return texture;
}

#endif
