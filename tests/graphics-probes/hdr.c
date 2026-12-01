// HDR output: a flip-model swap chain in HDR10 and scRGB, one presented frame
// each. Opens one 64x64 borderless window in the corner for under a second.
#include "probe.h"

enum { EDGE = 64 };

static int output_hdr;

static void report_output(IDXGISwapChain3 *chain) {
  IDXGIOutput *output = NULL;
  IDXGIOutput6 *output6 = NULL;
  DXGI_OUTPUT_DESC1 description;
  if (FAILED(IDXGISwapChain3_GetContainingOutput(chain, &output)) || !output) {
    json_string("output", "GetContainingOutput failed");
    return;
  }
  if (FAILED(IDXGIOutput_QueryInterface(output, &IID_IDXGIOutput6, (void **)&output6)) ||
      FAILED(IDXGIOutput6_GetDesc1(output6, &description))) {
    json_string("output", "no IDXGIOutput6::GetDesc1");
    return;
  }
  json_integer("output_color_space", description.ColorSpace);
  output_hdr = description.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 && description.MaxLuminance > 80;
  json_bool("output_is_hdr", output_hdr);
  json_number("max_luminance", description.MaxLuminance);
  json_number("min_luminance", description.MinLuminance);
  json_integer("bits_per_color", description.BitsPerColor);
}

// clear the current back buffer to a highlight and present it
static void present_frame(IDXGISwapChain3 *chain, const float *color, const char *stage) {
  D3D12_CPU_DESCRIPTOR_HANDLE view = heap_cpu(make_heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1), 0);
  ID3D12Resource *buffer = NULL;
  MSG message;
  check(IDXGISwapChain3_GetBuffer(chain, IDXGISwapChain3_GetCurrentBackBufferIndex(chain), &IID_ID3D12Resource, (void **)&buffer), stage);
  ID3D12Device_CreateRenderTargetView(device, buffer, NULL, view);
  transition(buffer, D3D12_RESOURCE_STATE_PRESENT, D3D12_RESOURCE_STATE_RENDER_TARGET);
  ID3D12GraphicsCommandList_ClearRenderTargetView(list, view, color, 0, NULL);
  transition(buffer, D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_PRESENT);
  submit(stage);
  ID3D12Resource_Release(buffer);
  check(IDXGISwapChain3_Present(chain, 0, 0), stage);
  while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&message);
}

static int try_color_space(IDXGISwapChain3 *chain, DXGI_COLOR_SPACE_TYPE space, const float *color, const char *name) {
  UINT support = 0;
  HRESULT checked = IDXGISwapChain3_CheckColorSpaceSupport(chain, space, &support), set, accepted;
  char key[64];
  snprintf(key, sizeof(key), "%s_check", name);
  json_hex(key, (unsigned long)checked);
  snprintf(key, sizeof(key), "%s_support", name);
  json_integer(key, support);
  set = IDXGISwapChain3_SetColorSpace1(chain, space);
  snprintf(key, sizeof(key), "%s_set", name);
  json_hex(key, (unsigned long)set);
  accepted = SUCCEEDED(checked) && (support & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT) && SUCCEEDED(set);
  if (accepted) present_frame(chain, color, name);
  return accepted;
}

int main(int argc, char **argv) {
  static const float pq[4] = {0.75f, 0.75f, 0.75f, 1}, scrgb[4] = {4, 4, 4, 1};
  DXGI_SWAP_CHAIN_DESC1 description = {0};
  WNDCLASSA window_class = {0};
  IDXGISwapChain1 *chain1 = NULL;
  IDXGISwapChain3 *chain = NULL;
  HWND window;
  int hdr10, scrgb_ok = 0;

  begin("hdr", argc, argv);
  open_device();
  window_class.lpfnWndProc = DefWindowProcA;
  window_class.hInstance = GetModuleHandleA(NULL);
  window_class.lpszClassName = "GameBeyondProbe";
  RegisterClassA(&window_class);
  window = CreateWindowExA(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, "GameBeyondProbe", "", WS_POPUP,
                           GetSystemMetrics(SM_CXSCREEN) - EDGE, GetSystemMetrics(SM_CYSCREEN) - EDGE, EDGE, EDGE, NULL, NULL, window_class.hInstance, NULL);
  if (!window) failed("no window");
  ShowWindow(window, SW_SHOWNOACTIVATE);

  description.Width = description.Height = EDGE;
  description.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
  description.SampleDesc.Count = 1;
  description.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  description.BufferCount = 2;
  description.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  check(IDXGIFactory4_CreateSwapChainForHwnd(factory, (IUnknown *)queue, window, &description, NULL, NULL, &chain1), "CreateSwapChainForHwnd");
  check(IDXGISwapChain1_QueryInterface(chain1, &IID_IDXGISwapChain3, (void **)&chain), "IDXGISwapChain3");
  report_output(chain);
  hdr10 = try_color_space(chain, DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020, pq, "hdr10");
  if (SUCCEEDED(IDXGISwapChain3_ResizeBuffers(chain, 2, EDGE, EDGE, DXGI_FORMAT_R16G16B16A16_FLOAT, 0)))
    scrgb_ok = try_color_space(chain, DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709, scrgb, "scrgb");
  json_bool("scrgb_presented", scrgb_ok);
  json_bool("hdr10_presented", hdr10);
  DestroyWindow(window);
  if (!hdr10 && !scrgb_ok) unsupported("neither HDR10 nor scRGB is accepted");
  if (!output_hdr) reported("the swap chain takes HDR colour spaces, but the display reports no HDR, so nothing HDR reached a screen");
  // what reaches the screen cannot be read back from here
  accepted("HDR colour space supported and set, a frame presented, and the display reports HDR with its luminance; the picture itself is not checked");
  return 0;
}
