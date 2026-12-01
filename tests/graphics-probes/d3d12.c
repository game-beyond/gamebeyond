// DirectX 12 itself: which implementation answered, what it reports, and one
// textured triangle drawn from a vertex buffer, checked pixel by pixel
#include "probe.h"
#include <d3dcompiler.h>

enum { EDGE = 64 };

static const char shader[] =
    "Texture2D image : register(t0);\n"
    "SamplerState nearest : register(s0);\n"
    "struct Vertex { float4 position : SV_Position; float2 uv : TEXCOORD0; };\n"
    "Vertex vs(float2 position : POSITION, float2 uv : TEXCOORD0) {\n"
    "  Vertex output; output.position = float4(position, 0, 1); output.uv = uv; return output;\n"
    "}\n"
    "float4 ps(Vertex input) : SV_Target { return image.Sample(nearest, input.uv); }\n";

// x, y in clip space, then u, v; lopsided so a mirror or a swap shows
static const float triangle[3][4] = {{-0.8f, -0.8f, 0, 1}, {0.6f, -0.8f, 1, 1}, {-0.8f, 0.7f, 0, 0}};
// 2x2 texture, RGBA bytes as one little-endian word: red, green / blue, white
static const unsigned int texels[4] = {0xff0000ffu, 0xff00ff00u, 0xffff0000u, 0xffffffffu};
static const unsigned int cleared = 0xff404040u;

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
  json_string("reported_feature_level", text);
  // an unknown model is refused, so ask downwards
  for (candidate = 0x69; candidate >= 0x51; candidate--) {
    model.HighestShaderModel = (D3D_SHADER_MODEL)candidate;
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_SHADER_MODEL, &model, sizeof(model)))) break;
  }
  snprintf(text, sizeof(text), "%d.%d", model.HighestShaderModel >> 4, model.HighestShaderModel & 15);
  json_string("reported_shader_model", candidate < 0x51 ? "unknown" : text);
  check(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_D3D12_OPTIONS, &options, sizeof(options)), "OPTIONS");
  json_integer("reported_binding_tier", options.ResourceBindingTier);
  if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_D3D12_OPTIONS7, &options7, sizeof(options7))))
    json_integer("reported_mesh_shader_tier", options7.MeshShaderTier);
}

static float edge_function(const float *a, const float *b, float x, float y) {
  return (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]);
}

// what each pixel must be, or 0 where rasterisation or sampling rules may go either way
static unsigned int expected_pixel(int x, int y) {
  float screen[3][2], weights[3], area, u, v;
  float px = x + 0.5f, py = y + 0.5f;
  int corner, inside = 1, uncertain = 0;
  for (corner = 0; corner < 3; corner++) {
    screen[corner][0] = (triangle[corner][0] + 1) / 2 * EDGE;
    screen[corner][1] = (1 - triangle[corner][1]) / 2 * EDGE;
  }
  area = edge_function(screen[0], screen[1], screen[2][0], screen[2][1]);
  for (corner = 0; corner < 3; corner++) {
    const float *a = screen[(corner + 1) % 3], *b = screen[(corner + 2) % 3];
    float length = sqrtf((b[0] - a[0]) * (b[0] - a[0]) + (b[1] - a[1]) * (b[1] - a[1]));
    weights[corner] = edge_function(a, b, px, py) / area;
    if (fabsf(edge_function(a, b, px, py)) / length < 1) uncertain = 1;
    if (weights[corner] < 0) inside = 0;
  }
  if (uncertain) return 0;
  if (!inside) return cleared;
  u = weights[0] * triangle[0][2] + weights[1] * triangle[1][2] + weights[2] * triangle[2][2];
  v = weights[0] * triangle[0][3] + weights[1] * triangle[1][3] + weights[2] * triangle[2][3];
  if (fabsf(u - 0.5f) < 0.03f || fabsf(v - 0.5f) < 0.03f) return 0;
  return texels[(v > 0.5f) * 2 + (u > 0.5f)];
}

int main(int argc, char **argv) {
  static const float clear_color[4] = {0.25098f, 0.25098f, 0.25098f, 1};
  static const D3D12_INPUT_ELEMENT_DESC layout[] = {
      {"POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0},
      {"TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 8, D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0}};
  D3D12_DESCRIPTOR_RANGE range = {D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 1, 0, 0, 0};
  D3D12_ROOT_PARAMETER parameter = {0};
  D3D12_STATIC_SAMPLER_DESC sampler = {0};
  D3D12_ROOT_SIGNATURE_DESC root = {0};
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pipeline = {0};
  D3D12_VIEWPORT viewport = {0, 0, EDGE, EDGE, 0, 1};
  D3D12_RECT scissor = {0, 0, EDGE, EDGE};
  D3D12_VERTEX_BUFFER_VIEW vertex_view;
  D3D12_CPU_DESCRIPTOR_HANDLE view;
  D3D12_GPU_DESCRIPTOR_HANDLE table;
  ID3D12DescriptorHeap *shader_heap;
  ID3D12RootSignature *signature;
  ID3D12PipelineState *state = NULL;
  ID3D12Resource *target, *vertices, *image;
  ID3DBlob *vertex, *pixel;
  const char *rows;
  int x, y, checked = 0, wrong = 0, drawn = 0;

  begin("d3d12", argc, argv);
  open_device();
  capabilities();

  parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  parameter.DescriptorTable.NumDescriptorRanges = 1;
  parameter.DescriptorTable.pDescriptorRanges = &range;
  parameter.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  sampler.Filter = D3D12_FILTER_MIN_MAG_MIP_POINT;
  sampler.AddressU = sampler.AddressV = sampler.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
  sampler.MaxLOD = D3D12_FLOAT32_MAX;
  sampler.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  root.NumParameters = 1;
  root.pParameters = &parameter;
  root.NumStaticSamplers = 1;
  root.pStaticSamplers = &sampler;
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
  pipeline.InputLayout.pInputElementDescs = layout;
  pipeline.InputLayout.NumElements = 2;
  pipeline.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  pipeline.NumRenderTargets = 1;
  pipeline.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pipeline.SampleDesc.Count = 1;
  check(ID3D12Device_CreateGraphicsPipelineState(device, &pipeline, &IID_ID3D12PipelineState, (void **)&state), "CreateGraphicsPipelineState");

  vertices = make_buffer(sizeof(triangle), D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_GENERIC_READ);
  memcpy(map(vertices), triangle, sizeof(triangle));
  vertex_view.BufferLocation = ID3D12Resource_GetGPUVirtualAddress(vertices);
  vertex_view.SizeInBytes = sizeof(triangle);
  vertex_view.StrideInBytes = sizeof(triangle[0]);
  image = filled_texture(2, 2, DXGI_FORMAT_R8G8B8A8_UNORM, 4, texels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
  {
    D3D12_DESCRIPTOR_HEAP_DESC description = {D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 1, D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE};
    check(ID3D12Device_CreateDescriptorHeap(device, &description, &IID_ID3D12DescriptorHeap, (void **)&shader_heap), "CreateDescriptorHeap");
  }
  ID3D12Device_CreateShaderResourceView(device, image, NULL, heap_cpu(shader_heap, 0));
  shader_heap->lpVtbl->GetGPUDescriptorHandleForHeapStart(shader_heap, &table);

  target = make_texture(EDGE, EDGE, DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_RENDER_TARGET);
  view = heap_cpu(make_heap(D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1), 0);
  ID3D12Device_CreateRenderTargetView(device, target, NULL, view);

  ID3D12GraphicsCommandList_ClearRenderTargetView(list, view, clear_color, 0, NULL);
  ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &view, FALSE, NULL);
  ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, signature);
  ID3D12GraphicsCommandList_SetDescriptorHeaps(list, 1, &shader_heap);
  ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(list, 0, table);
  ID3D12GraphicsCommandList_SetPipelineState(list, state);
  ID3D12GraphicsCommandList_RSSetViewports(list, 1, &viewport);
  ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, &scissor);
  ID3D12GraphicsCommandList_IASetPrimitiveTopology(list, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  ID3D12GraphicsCommandList_IASetVertexBuffers(list, 0, 1, &vertex_view);
  ID3D12GraphicsCommandList_DrawInstanced(list, 3, 1, 0, 0);
  probe_stage = "draw";
  rows = read_texture(target, EDGE, EDGE, DXGI_FORMAT_R8G8B8A8_UNORM, 4, D3D12_RESOURCE_STATE_RENDER_TARGET);

  for (y = 0; y < EDGE; y++)
    for (x = 0; x < EDGE; x++) {
      unsigned int expected = expected_pixel(x, y), actual = *(const unsigned int *)(rows + y * ROW_PITCH(EDGE, 4) + x * 4);
      if (!expected) continue;
      checked++;
      drawn += expected != cleared;
      wrong += actual != expected;
    }
  json_integer("pixels_checked", checked);
  json_integer("pixels_in_triangle", drawn);
  json_integer("pixels_wrong", wrong);
  if (wrong) failed("the image read back is not the textured triangle that was drawn");
  works();
  return 0;
}
