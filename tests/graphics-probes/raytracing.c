// DirectX Raytracing: a bottom and a top level acceleration structure for one
// triangle, then inline rays (RayQuery) against it, hits and misses read back
#include "probe.h"
#include "rayquery_dxil.h"

enum { GRID = 8 };
// lopsided, so a mirrored or flipped result cannot pass
static const float triangle[3][3] = {{-0.75f, -0.75f, 0}, {0.75f, -0.25f, 0}, {-0.25f, 0.75f, 0}};

// the same test on the CPU, so the GPU's answer is compared with a known one
static int expect_hit(int x, int y) {
  float px = (x + 0.5f) / GRID * 2 - 1, py = (y + 0.5f) / GRID * 2 - 1;
  int edge, positive = 0, negative = 0;
  for (edge = 0; edge < 3; edge++) {
    const float *a = triangle[edge], *b = triangle[(edge + 1) % 3];
    float side = (b[0] - a[0]) * (py - a[1]) - (b[1] - a[1]) * (px - a[0]);
    if (side > 0) positive++;
    if (side < 0) negative++;
  }
  return !(positive && negative);
}

static ID3D12Device5 *device5;
static ID3D12GraphicsCommandList4 *list4;

static ID3D12Resource *build(const D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS *inputs, const char *stage) {
  D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info = {0};
  D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC description = {0};
  ID3D12Resource *result, *scratch;
  ID3D12Device5_GetRaytracingAccelerationStructurePrebuildInfo(device5, inputs, &info);
  probe_stage = stage;
  if (!info.ResultDataMaxSizeInBytes) failed("prebuild info is empty");
  json_integer(stage, (long long)info.ResultDataMaxSizeInBytes);
  result = make_buffer(info.ResultDataMaxSizeInBytes, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE);
  scratch = make_buffer(info.ScratchDataSizeInBytes, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  description.Inputs = *inputs;
  description.DestAccelerationStructureData = ID3D12Resource_GetGPUVirtualAddress(result);
  description.ScratchAccelerationStructureData = ID3D12Resource_GetGPUVirtualAddress(scratch);
  ID3D12GraphicsCommandList4_BuildRaytracingAccelerationStructure(list4, &description, 0, NULL);
  uav_barrier();
  submit(stage);
  return result;
}

int main(int argc, char **argv) {
  D3D12_FEATURE_DATA_D3D12_OPTIONS5 options = {0};
  D3D12_RAYTRACING_GEOMETRY_DESC geometry = {0};
  D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_INPUTS inputs = {0};
  D3D12_RAYTRACING_INSTANCE_DESC instance = {0};
  D3D12_ROOT_PARAMETER parameters[2] = {0};
  D3D12_ROOT_SIGNATURE_DESC root = {0};
  D3D12_COMPUTE_PIPELINE_STATE_DESC pipeline = {0};
  ID3D12Resource *vertices, *instances, *bottom, *top, *results, *readback;
  ID3D12RootSignature *signature;
  ID3D12PipelineState *state = NULL;
  unsigned int *values;
  int x, y, hits = 0, wrong = 0;
  HRESULT result;

  begin("raytracing", argc, argv);
  open_device();
  result = ID3D12Device_CheckFeatureSupport(device, D3D12_FEATURE_D3D12_OPTIONS5, &options, sizeof(options));
  json_string("reported_tier", FAILED(result) || !options.RaytracingTier ? "none" : options.RaytracingTier == D3D12_RAYTRACING_TIER_1_0 ? "1.0" : options.RaytracingTier == D3D12_RAYTRACING_TIER_1_1 ? "1.1" : "above 1.1");
  if (FAILED(result) || options.RaytracingTier == D3D12_RAYTRACING_TIER_NOT_SUPPORTED) unsupported("the device reports no ray tracing");
  check(ID3D12Device_QueryInterface(device, &IID_ID3D12Device5, (void **)&device5), "ID3D12Device5");
  check(ID3D12GraphicsCommandList_QueryInterface(list, &IID_ID3D12GraphicsCommandList4, (void **)&list4), "ID3D12GraphicsCommandList4");

  vertices = make_buffer(sizeof(triangle), D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_GENERIC_READ);
  memcpy(map(vertices), triangle, sizeof(triangle));
  geometry.Type = D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
  geometry.Flags = D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
  geometry.Triangles.VertexFormat = DXGI_FORMAT_R32G32B32_FLOAT;
  geometry.Triangles.VertexCount = 3;
  geometry.Triangles.VertexBuffer.StartAddress = ID3D12Resource_GetGPUVirtualAddress(vertices);
  geometry.Triangles.VertexBuffer.StrideInBytes = sizeof(triangle[0]);
  inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
  inputs.Flags = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_TRACE;
  inputs.NumDescs = 1;
  inputs.DescsLayout = D3D12_ELEMENTS_LAYOUT_ARRAY;
  inputs.pGeometryDescs = &geometry;
  bottom = build(&inputs, "bottom_level_bytes");

  instance.Transform[0][0] = instance.Transform[1][1] = instance.Transform[2][2] = 1;
  instance.InstanceMask = 0xff;
  instance.AccelerationStructure = ID3D12Resource_GetGPUVirtualAddress(bottom);
  instances = make_buffer(sizeof(instance), D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_GENERIC_READ);
  memcpy(map(instances), &instance, sizeof(instance));
  inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
  inputs.pGeometryDescs = NULL;
  inputs.InstanceDescs = ID3D12Resource_GetGPUVirtualAddress(instances);
  top = build(&inputs, "top_level_bytes");

  if (options.RaytracingTier < D3D12_RAYTRACING_TIER_1_1) {
    accepted("acceleration structures built; inline rays need tier 1.1, so no ray was traced");
  }
  parameters[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
  parameters[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
  root.NumParameters = 2;
  root.pParameters = parameters;
  signature = make_root_signature(&root);
  pipeline.pRootSignature = signature;
  pipeline.CS.pShaderBytecode = rayquery_dxil;
  pipeline.CS.BytecodeLength = sizeof(rayquery_dxil);
  check(ID3D12Device_CreateComputePipelineState(device, &pipeline, &IID_ID3D12PipelineState, (void **)&state), "RayQuery pipeline");

  results = make_buffer(GRID * GRID * 4, D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  readback = make_buffer(GRID * GRID * 4, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
  ID3D12GraphicsCommandList_SetComputeRootSignature(list, signature);
  ID3D12GraphicsCommandList_SetPipelineState(list, state);
  ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(list, 0, ID3D12Resource_GetGPUVirtualAddress(top));
  ID3D12GraphicsCommandList_SetComputeRootUnorderedAccessView(list, 1, ID3D12Resource_GetGPUVirtualAddress(results));
  ID3D12GraphicsCommandList_Dispatch(list, 1, 1, 1);
  transition(results, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
  ID3D12GraphicsCommandList_CopyResource(list, readback, results);
  submit("trace");

  values = map(readback);
  for (y = 0; y < GRID; y++)
    for (x = 0; x < GRID; x++) {
      // a hit is at distance 1, stored as thousandths
      unsigned int expected = expect_hit(x, y) ? 0x80000000u | 1000 : 1;
      hits += values[y * GRID + x] >> 31;
      wrong += values[y * GRID + x] != expected;
    }
  json_hex("pixel_hit", values[4 * GRID + 4]);
  json_hex("pixel_miss", values[0]);
  json_integer("rays_hit", hits);
  json_integer("rays_wrong", wrong);
  if (wrong) failed("the rays did not hit and miss where the triangle is");
  works();
  return 0;
}
