// shared by the probes: one JSON line out, a D3D12 device with one command
// list, buffers, textures and readback.
//
// verdicts, strongest first:
//   works          exercised, output checked against an independent expectation
//   accepted       the calls succeeded and the output has the right shape;
//                  correctness not checked
//   reported       a capability flag only
//   not supported  absent here
//   failed         something that should have worked did not
// exit 0 for the three positive verdicts, 2 for not supported, 1 for failed
#ifndef GAMEBEYOND_PROBE_H
#define GAMEBEYOND_PROBE_H

#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

static char json_line[8192];
static size_t json_length;
static int json_overflow;
static const char *probe_name = "unknown", *probe_stage = "start", *probe_path = "";
// recursive: a verdict holds it to the end, so a watchdog cannot interleave
static CRITICAL_SECTION json_lock;

static void json_add(const char *format, ...) {
  va_list arguments;
  int written;
  EnterCriticalSection(&json_lock);
  va_start(arguments, format);
  written = vsnprintf(json_line + json_length, sizeof(json_line) - json_length, format, arguments);
  va_end(arguments);
  if (written < 0 || json_length + (size_t)written >= sizeof(json_line) - 64) json_overflow = 1;
  else json_length += (size_t)written;
  LeaveCriticalSection(&json_lock);
}

static void json_string(const char *key, const char *value) {
  char escaped[1024];
  size_t length = 0;
  for (; *value && length < sizeof(escaped) - 3; value++) {
    if (*value == '"' || *value == '\\') escaped[length++] = '\\';
    if ((unsigned char)*value >= 0x20) escaped[length++] = *value;
  }
  escaped[length] = 0;
  json_add(",\"%s\":\"%s\"", key, escaped);
}
static void json_wide(const char *key, const WCHAR *value) {
  char narrow[512];
  if (!WideCharToMultiByte(CP_UTF8, 0, value, -1, narrow, sizeof(narrow), NULL, NULL)) narrow[0] = 0;
  json_string(key, narrow);
}
static void json_integer(const char *key, long long value) { json_add(",\"%s\":%lld", key, value); }
// JSON has no nan or infinity
static void json_number(const char *key, double value) {
  if (isfinite(value)) json_add(",\"%s\":%.4f", key, value);
  else json_add(",\"%s\":null", key);
}
static void json_bool(const char *key, int value) { json_add(",\"%s\":%s", key, value ? "true" : "false"); }
static void json_hex(const char *key, unsigned long long value) { json_add(",\"%s\":\"0x%08llx\"", key, value); }

static void finish(const char *verdict, int status) {
  EnterCriticalSection(&json_lock);
  if (json_overflow) {
    printf("{\"probe\":\"%s\",\"verdict\":\"failed\",\"reason\":\"result line too long\"}\n", probe_name);
  } else {
    json_string("verdict", verdict);
    printf("%s}\n", json_line);
  }
  fflush(stdout);
  // a crash in a driver's own teardown must not change the verdict
  TerminateProcess(GetCurrentProcess(), (UINT)status);
}
static void works(void) { finish("works", 0); }
static void accepted(const char *what) { EnterCriticalSection(&json_lock); json_string("proven", what); finish("accepted", 0); }
static void reported(const char *what) { EnterCriticalSection(&json_lock); json_string("proven", what); finish("reported", 0); }
static void unsupported(const char *why) { EnterCriticalSection(&json_lock); json_string("reason", why); finish("not supported", 2); }
static void failed(const char *why) {
  EnterCriticalSection(&json_lock);
  json_string("stage", probe_stage);
  json_string("reason", why);
  finish("failed", 1);
}

static DWORD WINAPI watchdog(LPVOID seconds) {
  Sleep((DWORD)(ULONG_PTR)seconds * 1000);
  failed("timed out");
  return 0;
}
static LONG WINAPI crashed(EXCEPTION_POINTERS *exception) {
  char text[64];
  snprintf(text, sizeof(text), "crashed with 0x%08lx", exception->ExceptionRecord->ExceptionCode);
  failed(text);
  return EXCEPTION_EXECUTE_HANDLER;
}

// --path d3dmetal|open: which implementation the runner meant to start
static void begin(const char *probe, int argc, char **argv) {
  int index;
  InitializeCriticalSection(&json_lock);
  probe_name = probe;
  for (index = 1; index + 1 < argc; index++)
    if (!strcmp(argv[index], "--path")) probe_path = argv[index + 1];
  json_add("{\"probe\":\"%s\"", probe);
  SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
  SetUnhandledExceptionFilter(crashed);
  CreateThread(NULL, 0, watchdog, (LPVOID)(ULONG_PTR)45, 0, NULL);
}

static ID3D12Device *device;
static ID3D12CommandQueue *queue;
static ID3D12CommandAllocator *allocator;
static ID3D12GraphicsCommandList *list;
static ID3D12Fence *fence;
static UINT64 fence_value;
static IDXGIFactory4 *factory;
static HMODULE d3d12_module, dxgi_module;

// HRESULT check naming the step that failed, and why a device was lost
static void check(HRESULT result, const char *stage) {
  if (SUCCEEDED(result)) return;
  probe_stage = stage;
  json_hex("hresult", (unsigned long)result);
  if (device) json_hex("device_removed", (unsigned long)ID3D12Device_GetDeviceRemovedReason(device));
  failed(stage);
}

static void open_device(void) {
  typedef HRESULT(WINAPI * CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
  typedef HRESULT(WINAPI * CreateFactory)(UINT, REFIID, void **);
  CreateDevice create_device;
  CreateFactory create_factory;
  D3D12_COMMAND_QUEUE_DESC queue_description = {D3D12_COMMAND_LIST_TYPE_DIRECT};
  IDXGIAdapter *adapter;
  DXGI_ADAPTER_DESC description = {0};
  LUID luid;
  char path[MAX_PATH];

  probe_stage = "device";
  d3d12_module = LoadLibraryA("d3d12.dll");
  dxgi_module = LoadLibraryA("dxgi.dll");
  if (!d3d12_module || !dxgi_module) failed("d3d12.dll or dxgi.dll did not load");
  if (GetModuleFileNameA(d3d12_module, path, sizeof(path))) json_string("d3d12_module", path);
  create_device = (CreateDevice)(void *)GetProcAddress(d3d12_module, "D3D12CreateDevice");
  create_factory = (CreateFactory)(void *)GetProcAddress(dxgi_module, "CreateDXGIFactory2");
  if (!create_device || !create_factory) failed("D3D12CreateDevice or CreateDXGIFactory2 missing");
  check(create_factory(0, &IID_IDXGIFactory4, (void **)&factory), "CreateDXGIFactory2");
  check(create_device(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device), "D3D12CreateDevice");
  device->lpVtbl->GetAdapterLuid(device, &luid);
  if (SUCCEEDED(IDXGIFactory4_EnumAdapterByLuid(factory, luid, &IID_IDXGIAdapter, (void **)&adapter)) &&
      SUCCEEDED(IDXGIAdapter_GetDesc(adapter, &description))) {
    json_wide("adapter", description.Description);
    json_hex("vendor", description.VendorId);
  }
  // Wine's vkd3d presents the Mac's own GPU; D3DMetal poses as a PC card, so a
  // silently inert `d3dmetal on` cannot pass under the D3DMetal label
  json_string("implementation", description.VendorId == 0x106b ? "vkd3d" : description.VendorId ? "d3dmetal" : "unknown");
  if (!strcmp(probe_path, "d3dmetal") && description.VendorId == 0x106b) failed("D3DMetal was asked for but Wine's vkd3d answered");
  if (!strcmp(probe_path, "open") && description.VendorId != 0x106b) failed("the open path was asked for but another Direct3D 12 answered");
  check(ID3D12Device_CreateCommandQueue(device, &queue_description, &IID_ID3D12CommandQueue, (void **)&queue), "CreateCommandQueue");
  check(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT, &IID_ID3D12CommandAllocator, (void **)&allocator), "CreateCommandAllocator");
  check(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator, NULL, &IID_ID3D12GraphicsCommandList, (void **)&list), "CreateCommandList");
  check(ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence), "CreateFence");
}

// run what the list recorded, wait for the GPU, and start recording again
static void submit(const char *stage) {
  ID3D12CommandList *lists[1];
  HANDLE event = CreateEventA(NULL, FALSE, FALSE, NULL);
  probe_stage = stage;
  check(ID3D12GraphicsCommandList_Close(list), stage);
  lists[0] = (ID3D12CommandList *)list;
  ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);
  fence_value++;
  check(ID3D12CommandQueue_Signal(queue, fence, fence_value), stage);
  check(ID3D12Fence_SetEventOnCompletion(fence, fence_value, event), stage);
  if (WaitForSingleObject(event, 20000) != WAIT_OBJECT_0) failed("the GPU did not finish in 20 s");
  CloseHandle(event);
  // ~0 is the device-removed sentinel
  if (ID3D12Fence_GetCompletedValue(fence) == ~(UINT64)0) check(DXGI_ERROR_DEVICE_REMOVED, stage);
  check(ID3D12Device_GetDeviceRemovedReason(device), stage);
  check(ID3D12CommandAllocator_Reset(allocator), stage);
  check(ID3D12GraphicsCommandList_Reset(list, allocator, NULL), stage);
}

static ID3D12Resource *make_buffer(UINT64 size, D3D12_HEAP_TYPE heap, D3D12_RESOURCE_FLAGS flags, D3D12_RESOURCE_STATES state) {
  D3D12_HEAP_PROPERTIES properties = {heap};
  D3D12_RESOURCE_DESC description = {0};
  ID3D12Resource *resource = NULL;
  description.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  description.Width = size;
  description.Height = description.DepthOrArraySize = description.MipLevels = 1;
  description.SampleDesc.Count = 1;
  description.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  description.Flags = flags;
  check(ID3D12Device_CreateCommittedResource(device, &properties, D3D12_HEAP_FLAG_NONE, &description, state, NULL, &IID_ID3D12Resource, (void **)&resource), "create buffer");
  return resource;
}

static ID3D12Resource *make_texture(UINT width, UINT height, DXGI_FORMAT format, D3D12_RESOURCE_FLAGS flags, D3D12_RESOURCE_STATES state) {
  D3D12_HEAP_PROPERTIES properties = {D3D12_HEAP_TYPE_DEFAULT};
  D3D12_RESOURCE_DESC description = {0};
  ID3D12Resource *resource = NULL;
  description.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  description.Width = width;
  description.Height = height;
  description.DepthOrArraySize = description.MipLevels = 1;
  description.Format = format;
  description.SampleDesc.Count = 1;
  description.Flags = flags;
  check(ID3D12Device_CreateCommittedResource(device, &properties, D3D12_HEAP_FLAG_NONE, &description, state, NULL, &IID_ID3D12Resource, (void **)&resource), "create texture");
  return resource;
}

static void *map(ID3D12Resource *resource) {
  void *data = NULL;
  check(ID3D12Resource_Map(resource, 0, NULL, &data), "Map");
  return data;
}

static void transition(ID3D12Resource *resource, D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after) {
  D3D12_RESOURCE_BARRIER barrier = {0};
  if (before == after) return;
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource;
  barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  barrier.Transition.StateBefore = before;
  barrier.Transition.StateAfter = after;
  ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
}

static void uav_barrier(void) {
  D3D12_RESOURCE_BARRIER barrier = {0};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
  ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
}

#define ROW_PITCH(width, pixel_bytes) ((((width) * (pixel_bytes)) + 255u) & ~255u)

// texture <-> buffer copy of the whole image, 256-byte aligned rows
static void copy_texture(ID3D12Resource *texture, ID3D12Resource *buffer, UINT width, UINT height, DXGI_FORMAT format, UINT pixel_bytes, int to_buffer) {
  D3D12_TEXTURE_COPY_LOCATION image = {0}, linear = {0};
  image.pResource = texture;
  image.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
  linear.pResource = buffer;
  linear.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
  linear.PlacedFootprint.Footprint.Format = format;
  linear.PlacedFootprint.Footprint.Width = width;
  linear.PlacedFootprint.Footprint.Height = height;
  linear.PlacedFootprint.Footprint.Depth = 1;
  linear.PlacedFootprint.Footprint.RowPitch = ROW_PITCH(width, pixel_bytes);
  ID3D12GraphicsCommandList_CopyTextureRegion(list, to_buffer ? &linear : &image, 0, 0, 0, to_buffer ? &image : &linear, NULL);
}

static ID3D12DescriptorHeap *make_heap(D3D12_DESCRIPTOR_HEAP_TYPE type, UINT count) {
  D3D12_DESCRIPTOR_HEAP_DESC description = {type, count};
  ID3D12DescriptorHeap *heap = NULL;
  check(ID3D12Device_CreateDescriptorHeap(device, &description, &IID_ID3D12DescriptorHeap, (void **)&heap), "CreateDescriptorHeap");
  return heap;
}

static D3D12_CPU_DESCRIPTOR_HANDLE heap_cpu(ID3D12DescriptorHeap *heap, UINT index) {
  D3D12_CPU_DESCRIPTOR_HANDLE handle;
  D3D12_DESCRIPTOR_HEAP_DESC description;
  heap->lpVtbl->GetCPUDescriptorHandleForHeapStart(heap, &handle);
  heap->lpVtbl->GetDesc(heap, &description);
  handle.ptr += (SIZE_T)index * ID3D12Device_GetDescriptorHandleIncrementSize(device, description.Type);
  return handle;
}

static ID3D12RootSignature *make_root_signature(const D3D12_ROOT_SIGNATURE_DESC *description) {
  typedef HRESULT(WINAPI * Serialize)(const D3D12_ROOT_SIGNATURE_DESC *, D3D_ROOT_SIGNATURE_VERSION, ID3DBlob **, ID3DBlob **);
  Serialize serialize = (Serialize)(void *)GetProcAddress(d3d12_module, "D3D12SerializeRootSignature");
  ID3DBlob *blob = NULL;
  ID3D12RootSignature *signature = NULL;
  if (!serialize) failed("D3D12SerializeRootSignature missing");
  check(serialize(description, D3D_ROOT_SIGNATURE_VERSION_1, &blob, NULL), "D3D12SerializeRootSignature");
  check(ID3D12Device_CreateRootSignature(device, 0, ID3D10Blob_GetBufferPointer(blob), ID3D10Blob_GetBufferSize(blob), &IID_ID3D12RootSignature, (void **)&signature), "CreateRootSignature");
  return signature;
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

// the whole image back on the CPU, rows ROW_PITCH apart; the texture keeps its state
static const char *read_texture(ID3D12Resource *texture, UINT width, UINT height, DXGI_FORMAT format, UINT pixel_bytes, D3D12_RESOURCE_STATES state) {
  ID3D12Resource *readback = make_buffer(ROW_PITCH(width, pixel_bytes) * height, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
  transition(texture, state, D3D12_RESOURCE_STATE_COPY_SOURCE);
  copy_texture(texture, readback, width, height, format, pixel_bytes, 1);
  transition(texture, D3D12_RESOURCE_STATE_COPY_SOURCE, state);
  submit("readback");
  return map(readback);
}

#endif
