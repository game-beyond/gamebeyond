/* D3D12 probe (the D3D12 row of the renderer matrix).
 *
 * 64-bit only: no 32-bit D3D12 runtime exists on any platform, which is why
 * the matrix records that cell as n/a rather than as a failure.
 *
 * Two workloads, selected by --draws; see tests/pe/gfxprobe.h. The shaded one
 * runs vs_5_0/ps_5_0 bytecode from tests/pe/gfxshaders.h, compiled from the
 * same tests/pe/gfxworkload.hlsl as the SM3 and SM4 variants the other probes
 * run, over the same clip-space quad, with the same iteration count and the
 * same additive blend. D3D12 rejects anything below shader model 5.0, which is
 * the only reason its blobs differ from D3D10/D3D11's. Nothing is compiled at
 * run time and no d3dcompiler is loaded. Shader models and front ends still
 * differ between APIs, so a D3D12 number is only ever compared with another
 * D3D12 number.
 *
 * D3D12 has no "clear the back buffer" shortcut, so this is necessarily longer
 * than the D3D9/10/11 probes: a queue, an allocator, a list, a descriptor heap
 * and an explicit resource barrier per presented frame, plus a root signature,
 * a pipeline state and an upload-heap vertex buffer for the shaded path.
 *
 * Frame time is anchored on the fence, not on Present returning: every frame
 * signals the queue and waits for that value before the clock stops, so a
 * layer that queues command lists and returns immediately cannot look fast.
 * This is the one probe whose clear path was fence-anchored from the start;
 * `gpu-anchor=fence` says so for both workloads. Any failure of the signal or
 * the wait fails the run rather than being counted as a fast frame.
 *
 * Per-draw constants go through a 4x32-bit root constant rather than a
 * constant buffer, so no upload buffer is written inside a timed frame and
 * there is no per-frame descriptor lifetime to get wrong. `gbe_params` sits at
 * b0 as the implicit $Globals cbuffer of the same HLSL the other probes use.
 */
#define COBJMACROS
#include <d3d12.h>
#include <dxgi1_4.h>
#include "gfxshaders.h"
#include "gfxprobe.h"

typedef HRESULT (WINAPI *pfn_create12)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
typedef HRESULT (WINAPI *pfn_createdxgi)(UINT, REFIID, void **);
typedef HRESULT (WINAPI *pfn_serialize_rs)(const D3D12_ROOT_SIGNATURE_DESC *,
                                           D3D_ROOT_SIGNATURE_VERSION,
                                           ID3DBlob **, ID3DBlob **);

#define BUFFERS 2

static const D3D12_INPUT_ELEMENT_DESC d3d12_layout[] = {
  { "POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0,  0, D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0 },
  { "TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT,       0, 16, D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA, 0 },
};

int main(int argc, char **argv) {
  gfx_opts o;
  HMODULE d3d12lib, dxgilib;
  pfn_create12 create_device;
  pfn_createdxgi create_factory;
  pfn_serialize_rs serialize_rs;
  IDXGIFactory4 *factory = NULL;
  IDXGISwapChain1 *swap1 = NULL;
  IDXGISwapChain3 *swap = NULL;
  ID3D12Device *dev = NULL;
  ID3D12CommandQueue *queue = NULL;
  ID3D12CommandAllocator *alloc = NULL;
  ID3D12GraphicsCommandList *list = NULL;
  ID3D12DescriptorHeap *heap = NULL;
  ID3D12Resource *targets[BUFFERS] = { NULL, NULL };
  ID3D12Resource *offscreen = NULL;
  ID3D12Resource *vb = NULL;
  ID3D12RootSignature *root = NULL;
  ID3D12PipelineState *pso = NULL;
  ID3D12Fence *fence = NULL;
  const gbe_ps_variant *variant = NULL;
  D3D12_VERTEX_BUFFER_VIEW vbv;
  D3D12_VIEWPORT viewport;
  D3D12_RECT scissor;
  D3D12_CPU_DESCRIPTOR_HANDLE offscreen_rtv;
  HANDLE fence_event;
  UINT64 fence_value = 0;
  D3D12_COMMAND_QUEUE_DESC qd;
  D3D12_DESCRIPTOR_HEAP_DESC hd;
  DXGI_SWAP_CHAIN_DESC1 sd;
  D3D12_CPU_DESCRIPTOR_HANDLE rtv_base;
  UINT rtv_size;
  HWND hwnd;
  HRESULT hr;
  char buf[512];
  double t0, t1, tsub, shown;
  int i, n, iters_used = 0;

  memset(&vbv, 0, sizeof(vbv));
  memset(&offscreen_rtv, 0, sizeof(offscreen_rtv));

  gfx_parse(argc, argv, &o);
  gfx_begin("d3d12", &o);

  d3d12lib = LoadLibraryA("d3d12.dll");
  if (!d3d12lib) gfx_fail("d3d12.dll did not load");
  dxgilib = LoadLibraryA("dxgi.dll");
  if (!dxgilib) gfx_fail("dxgi.dll did not load");
  create_device  = (pfn_create12)(void *)GetProcAddress(d3d12lib, "D3D12CreateDevice");
  create_factory = (pfn_createdxgi)(void *)GetProcAddress(dxgilib, "CreateDXGIFactory2");
  serialize_rs   = (pfn_serialize_rs)(void *)GetProcAddress(d3d12lib,
                                                            "D3D12SerializeRootSignature");
  if (!create_device)  gfx_fail("D3D12CreateDevice missing");
  if (!create_factory) gfx_fail("CreateDXGIFactory2 missing");
  if (o.draws > 0 && !serialize_rs) gfx_fail("D3D12SerializeRootSignature missing");

  hr = create_device(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&dev);
  if (FAILED(hr) || !dev) {
    snprintf(buf, sizeof(buf), "D3D12CreateDevice hr=0x%08lx", (unsigned long)hr);
    gfx_fail(buf);
  }
  gfx_info("device-created", "ok");

  hr = create_factory(0, &IID_IDXGIFactory4, (void **)&factory);
  if (FAILED(hr)) gfx_fail("CreateDXGIFactory2");

  memset(&qd, 0, sizeof(qd));
  qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
  hr = ID3D12Device_CreateCommandQueue(dev, &qd, &IID_ID3D12CommandQueue, (void **)&queue);
  if (FAILED(hr)) gfx_fail("CreateCommandQueue");

  hwnd = gfx_window("gbe d3d12 probe", o.width, o.height);
  shown = gfx_now_ms();

  /* The swapchain is created even for --offscreen: it costs nothing per frame
   * when nothing is presented, and keeping the window and swapchain identical
   * across the two targets keeps the difference between them to the render
   * target alone. */
  memset(&sd, 0, sizeof(sd));
  sd.BufferCount = BUFFERS;
  sd.Width = o.width;
  sd.Height = o.height;
  sd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  sd.SampleDesc.Count = 1;
  hr = IDXGIFactory4_CreateSwapChainForHwnd(factory, (IUnknown *)queue, hwnd, &sd,
                                            NULL, NULL, &swap1);
  if (FAILED(hr)) {
    snprintf(buf, sizeof(buf), "CreateSwapChainForHwnd hr=0x%08lx", (unsigned long)hr);
    gfx_fail(buf);
  }
  hr = IDXGISwapChain1_QueryInterface(swap1, &IID_IDXGISwapChain3, (void **)&swap);
  if (FAILED(hr)) gfx_fail("IDXGISwapChain3 unavailable");

  memset(&hd, 0, sizeof(hd));
  hd.NumDescriptors = BUFFERS + 1;    /* the back buffers, then the offscreen target */
  hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
  hr = ID3D12Device_CreateDescriptorHeap(dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&heap);
  if (FAILED(hr)) gfx_fail("CreateDescriptorHeap");
  rtv_size = ID3D12Device_GetDescriptorHandleIncrementSize(dev, D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
  /* widl declares this aggregate-returning method only on the vtable when
   * C inline wrappers are on, so it is called through lpVtbl directly. */
  heap->lpVtbl->GetCPUDescriptorHandleForHeapStart(heap, &rtv_base);

  for (n = 0; n < BUFFERS; n++) {
    D3D12_CPU_DESCRIPTOR_HANDLE h = rtv_base;
    hr = IDXGISwapChain3_GetBuffer(swap, (UINT)n, &IID_ID3D12Resource, (void **)&targets[n]);
    if (FAILED(hr)) gfx_fail("swapchain GetBuffer");
    h.ptr += (SIZE_T)n * rtv_size;
    ID3D12Device_CreateRenderTargetView(dev, targets[n], NULL, h);
  }

  if (o.offscreen) {
    D3D12_HEAP_PROPERTIES hp;
    D3D12_RESOURCE_DESC rd;
    D3D12_CLEAR_VALUE clear;

    if (o.draws == 0) gfx_fail("--offscreen needs a shaded workload; pass --draws N");

    memset(&hp, 0, sizeof(hp));
    hp.Type = D3D12_HEAP_TYPE_DEFAULT;
    memset(&rd, 0, sizeof(rd));
    rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    rd.Width = (UINT64)o.width;
    rd.Height = (UINT)o.height;
    rd.DepthOrArraySize = 1;
    rd.MipLevels = 1;
    rd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    rd.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    memset(&clear, 0, sizeof(clear));
    clear.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    /* Created in RENDER_TARGET state and left there for the whole run: an
     * offscreen target is never presented, so it needs no per-frame barrier
     * and the loop measures the draws rather than a transition it does not
     * need. */
    hr = ID3D12Device_CreateCommittedResource(dev, &hp, D3D12_HEAP_FLAG_NONE, &rd,
                                              D3D12_RESOURCE_STATE_RENDER_TARGET, &clear,
                                              &IID_ID3D12Resource, (void **)&offscreen);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateCommittedResource(offscreen) hr=0x%08lx",
               (unsigned long)hr);
      gfx_fail(buf);
    }
    offscreen_rtv = rtv_base;
    offscreen_rtv.ptr += (SIZE_T)BUFFERS * rtv_size;
    ID3D12Device_CreateRenderTargetView(dev, offscreen, NULL, offscreen_rtv);
  }

  if (o.draws > 0) {
    D3D12_ROOT_PARAMETER param;
    D3D12_ROOT_SIGNATURE_DESC rs;
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pd;
    D3D12_HEAP_PROPERTIES hp;
    D3D12_RESOURCE_DESC rd;
    D3D12_RANGE read_none;
    ID3DBlob *rs_blob = NULL, *rs_error = NULL;
    void *mapped = NULL;

    variant = gbe_ps_pick(gbe_ps_sm5, o.pixel_iters);
    iters_used = variant->iters;
    gfx_info("shader-ps-sha256", variant->sha256);

    /* One 4x32-bit root constant at b0, visible to the pixel shader only --
     * the vertex shader does not reference gbe_params, so nothing else needs
     * to be bound and no descriptor heap is involved in a timed frame. */
    memset(&param, 0, sizeof(param));
    param.ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    param.Constants.ShaderRegister = 0;
    param.Constants.RegisterSpace = 0;
    param.Constants.Num32BitValues = 4;
    param.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

    memset(&rs, 0, sizeof(rs));
    rs.NumParameters = 1;
    rs.pParameters = &param;
    rs.Flags = D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT |
               D3D12_ROOT_SIGNATURE_FLAG_DENY_HULL_SHADER_ROOT_ACCESS |
               D3D12_ROOT_SIGNATURE_FLAG_DENY_DOMAIN_SHADER_ROOT_ACCESS |
               D3D12_ROOT_SIGNATURE_FLAG_DENY_GEOMETRY_SHADER_ROOT_ACCESS;
    hr = serialize_rs(&rs, D3D_ROOT_SIGNATURE_VERSION_1, &rs_blob, &rs_error);
    if (FAILED(hr) || !rs_blob) {
      snprintf(buf, sizeof(buf), "D3D12SerializeRootSignature hr=0x%08lx %s",
               (unsigned long)hr,
               rs_error ? (const char *)ID3D10Blob_GetBufferPointer(rs_error) : "");
      gfx_fail(buf);
    }
    hr = ID3D12Device_CreateRootSignature(dev, 0,
                                          ID3D10Blob_GetBufferPointer(rs_blob),
                                          ID3D10Blob_GetBufferSize(rs_blob),
                                          &IID_ID3D12RootSignature, (void **)&root);
    ID3D10Blob_Release(rs_blob);
    if (rs_error) ID3D10Blob_Release(rs_error);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateRootSignature hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }

    memset(&pd, 0, sizeof(pd));
    pd.pRootSignature = root;
    pd.VS.pShaderBytecode = gbe_vs_sm5;
    pd.VS.BytecodeLength = sizeof(gbe_vs_sm5);
    pd.PS.pShaderBytecode = variant->code;
    pd.PS.BytecodeLength = variant->size;
    pd.SampleMask = 0xffffffffu;
    pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pd.RasterizerState.DepthClipEnable = TRUE;
    /* Additive blending, for the reason spelled out in d3d9probe.c: opaque
     * overdraw is discarded by this host's tile-based GPU, so an unblended
     * draw loop does not shade the pixels it claims to. No depth-stencil view
     * is bound and depth test and write are off, so every draw shades every
     * pixel -- the same contract as the other APIs. */
    pd.BlendState.RenderTarget[0].BlendEnable = TRUE;
    pd.BlendState.RenderTarget[0].SrcBlend = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[0].DestBlend = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[0].BlendOp = D3D12_BLEND_OP_ADD;
    pd.BlendState.RenderTarget[0].SrcBlendAlpha = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[0].DestBlendAlpha = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[0].BlendOpAlpha = D3D12_BLEND_OP_ADD;
    pd.BlendState.RenderTarget[0].LogicOp = D3D12_LOGIC_OP_NOOP;
    pd.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pd.DepthStencilState.DepthEnable = FALSE;
    pd.DepthStencilState.StencilEnable = FALSE;
    pd.InputLayout.pInputElementDescs = d3d12_layout;
    pd.InputLayout.NumElements = 2;
    pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pd.NumRenderTargets = 1;
    pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
    pd.DSVFormat = DXGI_FORMAT_UNKNOWN;
    pd.SampleDesc.Count = 1;
    hr = ID3D12Device_CreateGraphicsPipelineState(dev, &pd, &IID_ID3D12PipelineState,
                                                  (void **)&pso);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateGraphicsPipelineState(vs_5_0/ps_5_0, %d iterations) "
               "hr=0x%08lx", variant->iters, (unsigned long)hr);
      gfx_fail(buf);
    }

    /* The quad lives in an upload heap, written once here and never touched
     * again, so the resource outlives every command list that reads it and no
     * copy or transition happens inside a timed frame. Four vertices read per
     * draw out of host-visible memory is not what these frames measure. */
    memset(&hp, 0, sizeof(hp));
    hp.Type = D3D12_HEAP_TYPE_UPLOAD;
    memset(&rd, 0, sizeof(rd));
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    rd.Width = sizeof(gfx_quad);
    rd.Height = 1;
    rd.DepthOrArraySize = 1;
    rd.MipLevels = 1;
    rd.Format = DXGI_FORMAT_UNKNOWN;
    rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    hr = ID3D12Device_CreateCommittedResource(dev, &hp, D3D12_HEAP_FLAG_NONE, &rd,
                                              D3D12_RESOURCE_STATE_GENERIC_READ, NULL,
                                              &IID_ID3D12Resource, (void **)&vb);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateCommittedResource(vertex) hr=0x%08lx",
               (unsigned long)hr);
      gfx_fail(buf);
    }
    read_none.Begin = 0; read_none.End = 0;       /* the CPU never reads it back */
    hr = ID3D12Resource_Map(vb, 0, &read_none, &mapped);
    if (FAILED(hr) || !mapped) gfx_fail("Map(vertex)");
    memcpy(mapped, gfx_quad, sizeof(gfx_quad));
    ID3D12Resource_Unmap(vb, 0, NULL);
    vbv.BufferLocation = ID3D12Resource_GetGPUVirtualAddress(vb);
    vbv.SizeInBytes = (UINT)sizeof(gfx_quad);
    vbv.StrideInBytes = (UINT)sizeof(gfx_vertex);

    memset(&viewport, 0, sizeof(viewport));
    viewport.Width = (FLOAT)o.width;
    viewport.Height = (FLOAT)o.height;
    viewport.MaxDepth = 1.0f;
    scissor.left = 0; scissor.top = 0;
    scissor.right = o.width; scissor.bottom = o.height;
  }

  hr = ID3D12Device_CreateCommandAllocator(dev, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                           &IID_ID3D12CommandAllocator, (void **)&alloc);
  if (FAILED(hr)) gfx_fail("CreateCommandAllocator");
  hr = ID3D12Device_CreateCommandList(dev, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, NULL,
                                      &IID_ID3D12GraphicsCommandList, (void **)&list);
  if (FAILED(hr)) gfx_fail("CreateCommandList");
  hr = ID3D12GraphicsCommandList_Close(list);
  if (FAILED(hr)) gfx_fail("initial command list Close");

  hr = ID3D12Device_CreateFence(dev, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence);
  if (FAILED(hr) || !fence) gfx_fail("CreateFence");
  fence_event = CreateEventA(NULL, FALSE, FALSE, NULL);
  if (!fence_event) gfx_fail("CreateEvent");

  /* Unlike the D3D9/D3D10/D3D11 probes, whose clear loops are submit-timed,
   * this one has always waited on the fence for both workloads; the anchor is
   * reported as such for both so the two are not filed differently. */
  gfx_report_workload(&o, iters_used, "fence");

  for (i = 0; i < o.frames; i++) {
    UINT index = 0;
    D3D12_CPU_DESCRIPTOR_HANDLE h;
    D3D12_RESOURCE_BARRIER b;
    ID3D12CommandList *lists[1];
    UINT64 completed;
    float c[4];
    int d;

    c[0] = (float)((i * 7) & 0xff) / 255.0f;
    c[1] = (float)((i * 3) & 0xff) / 255.0f;
    c[2] = (float)((i * 11) & 0xff) / 255.0f;
    c[3] = 1.0f;

    gfx_pump();
    t0 = gfx_now_ms();
    /* Safe without a second allocator: the frame before this one was waited
     * to completion below, so nothing the GPU still reads is being reset. */
    hr = ID3D12CommandAllocator_Reset(alloc);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "command allocator Reset hr=0x%08lx at frame %d",
               (unsigned long)hr, i);
      gfx_fail(buf);
    }
    hr = ID3D12GraphicsCommandList_Reset(list, alloc, pso);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "command list Reset hr=0x%08lx at frame %d",
               (unsigned long)hr, i);
      gfx_fail(buf);
    }

    if (o.offscreen) {
      h = offscreen_rtv;
    } else {
      index = IDXGISwapChain3_GetCurrentBackBufferIndex(swap);
      memset(&b, 0, sizeof(b));
      b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
      b.Transition.pResource = targets[index];
      b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
      b.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
      b.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
      ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &b);
      h = rtv_base;
      h.ptr += (SIZE_T)index * rtv_size;
    }

    ID3D12GraphicsCommandList_ClearRenderTargetView(list, h, c, 0, NULL);

    if (o.draws > 0) {
      ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &h, FALSE, NULL);
      ID3D12GraphicsCommandList_SetGraphicsRootSignature(list, root);
      ID3D12GraphicsCommandList_RSSetViewports(list, 1, &viewport);
      ID3D12GraphicsCommandList_RSSetScissorRects(list, 1, &scissor);
      ID3D12GraphicsCommandList_IASetPrimitiveTopology(list,
          D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
      ID3D12GraphicsCommandList_IASetVertexBuffers(list, 0, 1, &vbv);
      for (d = 0; d < o.draws; d++) {
        float params[4];
        params[0] = 0.01f + (float)(i & 15) * 0.001f;
        params[1] = (float)d / (float)o.draws;
        params[2] = 0.0f; params[3] = 0.0f;
        ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(list, 0, 4, params, 0);
        ID3D12GraphicsCommandList_DrawInstanced(list, 4, 1, 0, 0);
      }
    }

    if (!o.offscreen) {
      b.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
      b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
      ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &b);
    }
    hr = ID3D12GraphicsCommandList_Close(list);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "command list Close hr=0x%08lx at frame %d",
               (unsigned long)hr, i);
      gfx_fail(buf);
    }

    lists[0] = (ID3D12CommandList *)list;
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);

    if (!o.offscreen) {
      hr = IDXGISwapChain3_Present(swap, 0, 0);   /* 0 = no vsync; see d3d9probe.c */
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "Present hr=0x%08lx at frame %d", (unsigned long)hr, i);
        gfx_fail(buf);
      }
    }
    tsub = gfx_now_ms();

    /* Fence to completion: without it the loop times how fast lists can be
     * queued, which is not a frame time. Every step of the wait is checked,
     * because a fence that silently fails to advance would report the fastest
     * frames in the matrix. */
    fence_value++;
    hr = ID3D12CommandQueue_Signal(queue, fence, fence_value);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "fence Signal hr=0x%08lx at frame %d",
               (unsigned long)hr, i);
      gfx_fail(buf);
    }
    completed = ID3D12Fence_GetCompletedValue(fence);
    /* UINT64_MAX is D3D12's device-removed sentinel, not a fence value beyond
     * everything we asked for. Treating it as completion would manufacture a
     * very fast frame precisely when the device failed. */
    if (completed == ~(UINT64)0)
      gfx_fail("fence GetCompletedValue reported device removal");
    if (completed < fence_value) {
      DWORD waited;
      hr = ID3D12Fence_SetEventOnCompletion(fence, fence_value, fence_event);
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "fence SetEventOnCompletion hr=0x%08lx at frame %d",
                 (unsigned long)hr, i);
        gfx_fail(buf);
      }
      waited = WaitForSingleObject(fence_event, 5000);
      if (waited != WAIT_OBJECT_0) {
        snprintf(buf, sizeof(buf), "fence wait returned 0x%08lx at frame %d",
                 (unsigned long)waited, i);
        gfx_fail(buf);
      }
    }
    completed = ID3D12Fence_GetCompletedValue(fence);
    if (completed == ~(UINT64)0)
      gfx_fail("fence GetCompletedValue reported device removal after wait");
    if (completed < fence_value) {
      snprintf(buf, sizeof(buf), "fence did not reach %llu at frame %d",
               (unsigned long long)fence_value, i);
      gfx_fail(buf);
    }
    t1 = gfx_now_ms();
    gfx_times[i]  = t1 - t0;
    gfx_submit[i] = tsub - t0;
    gfx_wait[i]   = t1 - tsub;
    gfx_stamp[i]  = t1;
    if (i == 0) printf("probe: first-frame-ms=%.4f\n", t1 - shown);
  }

  gfx_report(o.frames, o.warmup);
  CloseHandle(fence_event);
  ID3D12Fence_Release(fence);
  ID3D12GraphicsCommandList_Release(list);
  ID3D12CommandAllocator_Release(alloc);
  if (pso) ID3D12PipelineState_Release(pso);
  if (root) ID3D12RootSignature_Release(root);
  if (vb) ID3D12Resource_Release(vb);
  if (offscreen) ID3D12Resource_Release(offscreen);
  for (n = 0; n < BUFFERS; n++)
    if (targets[n]) ID3D12Resource_Release(targets[n]);
  ID3D12DescriptorHeap_Release(heap);
  IDXGISwapChain3_Release(swap);
  IDXGISwapChain1_Release(swap1);
  IDXGIFactory4_Release(factory);
  ID3D12CommandQueue_Release(queue);
  ID3D12Device_Release(dev);
  DestroyWindow(hwnd);
  gfx_end();
  return PROBE_DONE;
}
