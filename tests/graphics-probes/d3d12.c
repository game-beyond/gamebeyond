// DirectX 12 itself: device, reported capabilities, one frame drawn and read back
#include "probe.h"
#include <d3dcompiler.h>

static const char shader[] =
    "float4 vs(uint id : SV_VertexID) : SV_Position {\n"
    "  return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);\n"
    "}\n"
    "float4 ps(float4 position : SV_Position) : SV_Target { return float4(0, 1, 0, 1); }\n";

static ID3DBlob *compile(const char *entry, const char *target) {
  typedef HRESULT(WINAPI * Compile)(LPCVOID, SIZE_T, LPCSTR, const D3D_SHADER_MACRO *, ID3DInclude *, LPCSTR, LPCSTR, UINT, UINT, ID3DBlob **, ID3DBlob **);
  Compile compile_shader = (Compile)(void *)GetProcAddress(LoadLibraryA("d3dcompiler_47.dll"), "D3DCompile");
  ID3DBlob *code = NULL;
  if (!compile_shader) failed("d3dcompiler_47.dll has no D3DCompile");
  check(compile_shader(shader, sizeof(shader) - 1, NULL, NULL, NULL, entry, target, 0, 0, &code, NULL), entry);
  return code;
}

static void capabilities(void) {
  static const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_12_2, D3D_FEATURE_LEVEL_12_1, D3D_FEATURE_LEVEL_12_0, D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
  D3D12_FEATURE_DATA_FEATURE_LEVELS feature_levels = {ARRAYSIZE(levels), levels};
  D3D12_FEATURE_DATA_SHADER_MODEL model;
  D3D12_FEATURE_DATA_D3D12_OPTIONS options = {0};
  D3D12_FEATURE_DATA_D3D12_OPTIONS7 options7 = {0};
  int candidate;
  char text[16];

  check(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_FEATURE_LEVELS, &feature_levels, sizeof(feature_levels)), "FEATURE_LEVELS");
  snprintf(text, sizeof(text), "%d_%d", feature_levels.MaxSupportedFeatureLevel >> 12, (feature_levels.MaxSupportedFeatureLevel >> 8) & 15);
  json_string("feature_level", text);
  // an unknown model is refused, so ask downwards
  for (candidate = 0x69; candidate >= 0x51; candidate--) {
    model.HighestShaderModel = (D3D_SHADER_MODEL)candidate;
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_SHADER_MODEL, &model, sizeof(model)))) break;
  }
  snprintf(text, sizeof(text), "%d.%d", model.HighestShaderModel >> 4, model.HighestShaderModel & 15);
  json_string("shader_model", candidate < 0x51 ? "unknown" : text);
  check(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_D3D12_OPTIONS, &options, sizeof(options)), "OPTIONS");
  json_integer("resource_binding_tier", options.ResourceBindingTier);
  if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_D3D12_OPTIONS7, &options7, sizeof(options7))))
    json_integer("mesh_shader_tier", options7.MeshShaderTier);
}

int main(void) {
  enum { EDGE = 64 };
  static const float blue[4] = {0, 0, 1, 1};
  D3D12_ROOT_SIGNATURE_DESC root = {0};
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pipeline = {0};
  D3D12_VIEWPORT viewport = {0, 0, EDGE, EDGE, 0, 1};
  D3D12_RECT scissor = {0, 0, EDGE / 2, EDGE};
  D3D12_CPU_DESCRIPTOR_HANDLE view;
  ID3D12RootSignature *signature;
  ID3D12PipelineState *state = NULL;
  ID3D12Resource *target, *readback;
  ID3DBlob *vertex, *pixel;
  unsigned int *pixels, inside, outside;

  begin("d3d12");
  open_device();
  capabilities();

  root.Flags = D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT;
  signature = make_root_signature(&root);
  vertex = compile("vs", "vs_5_0");
  pixel = compile("ps", "ps_5_0");
  pipeline.pRootSignature = signature;
  pipeline.VS.pShaderBytecode = ID3D10Blob_GetBufferPointer(vertex);
  pipeline.VS.BytecodeLength = ID3D10Blob_GetBufferSize(vertex);
  pipeline.PS.pShaderBytecode = ID3D10Blob_GetBufferPointer(pixel);
  pipeline.PS.BytecodeLength = ID3D10Blob_GetBufferSize(pixel);
  pipeline.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
  pipeline.SampleMask = ~0u;
  pipeline.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
  pipeline.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
  pipeline.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  pipeline.NumRenderTargets = 1;
  pipeline.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pipeline.SampleDesc.Count = 1;
  check(ID3D12Device_CreateGraphicsPipelineState(device, &pipeline, &IID_ID3D12PipelineState, (void **)&state), "CreateGraphicsPipelineState");

  target = make_texture(EDGE, EDGE, DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_RENDER_TARGET);
  readback = make_buffer(ROW_PITCH(EDGE, 4) * EDGE, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
  view = heap_cpu(make_heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1), 0);
  ID3D12Device_CreateRenderTargetView(device, target, NULL, view);

  ID3D12GraphicsCommandList_ClearRenderTargetView(list, view, blue, 0, NULL);
  ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &view, FALSE, NULL);
  ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, signature);
  ID3D12GraphicsCommandList_SetPipelineState(list, state);
  ID3D12GraphicsCommandList_RSSetViewports(list, 1, &viewport);
  ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, &scissor);
  ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0);
  transition(target, D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_SOURCE);
  copy_texture(target, readback, EDGE, EDGE, DXGI_FORMAT_R8G8B8A8_UNORM, 4, 1);
  submit("draw");

  pixels = map(readback);
  inside = pixels[EDGE / 2 * ROW_PITCH(EDGE, 4) / 4 + EDGE / 4];
  outside = pixels[EDGE / 2 * ROW_PITCH(EDGE, 4) / 4 + EDGE * 3 / 4];
  json_hex("pixel_drawn", inside);
  json_hex("pixel_cleared", outside);
  if (inside != 0xff00ff00u || outside != 0xffff0000u) failed("the pixels read back are not what was drawn");
  works();
  return 0;
}
