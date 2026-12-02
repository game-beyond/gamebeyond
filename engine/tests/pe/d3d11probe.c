/* D3D11 probe (the D3D11 rows of the renderer matrix).
 *
 * D3D11CreateDeviceAndSwapChain is resolved from d3d11.dll by name so that a
 * stack without a D3D11 layer reports a missing entry point rather than
 * failing to launch. The achieved feature level is printed because it is the
 * headline difference between the layers on this platform: WineD3D over
 * macOS's OpenGL 4.1 cannot reach the levels a Vulkan or Metal backend can.
 *
 * Two workloads, selected by --draws; see tests/pe/gfxprobe.h. The shaded one
 * runs vs_4_0/ps_4_0 bytecode from tests/pe/gfxshaders.h, compiled from the
 * same tests/pe/gfxworkload.hlsl as the D3D9 probe's SM3 variants, over the
 * same clip-space quad, with the same iteration count. Nothing is compiled at
 * run time and no d3dcompiler is loaded.
 *
 * Frame time is anchored on a D3D11_QUERY_EVENT, not on Present returning. The
 * immediate context is explicitly flushed before waiting, because End() alone
 * does not submit and GetData would otherwise spin against a command list that
 * has not been handed to the GPU.
 */
#define COBJMACROS
#include <d3d11.h>
#include <dxgi.h>
#include "gfxshaders.h"
#include "gfxprobe.h"

typedef HRESULT (WINAPI *pfn_create11)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
                                       const D3D_FEATURE_LEVEL *, UINT, UINT,
                                       const DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **,
                                       ID3D11Device **, D3D_FEATURE_LEVEL *,
                                       ID3D11DeviceContext **);

static const D3D11_INPUT_ELEMENT_DESC d3d11_layout[] = {
  { "POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0,  0, D3D11_INPUT_PER_VERTEX_DATA, 0 },
  { "TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT,       0, 16, D3D11_INPUT_PER_VERTEX_DATA, 0 },
};

int main(int argc, char **argv) {
  gfx_opts o;
  HMODULE lib;
  pfn_create11 create;
  DXGI_SWAP_CHAIN_DESC sd;
  IDXGISwapChain *swap = NULL;
  ID3D11Device *dev = NULL;
  ID3D11DeviceContext *ctx = NULL;
  ID3D11Texture2D *back = NULL, *offscreen = NULL;
  ID3D11RenderTargetView *rtv = NULL;
  ID3D11VertexShader *vs = NULL;
  ID3D11PixelShader *ps = NULL;
  ID3D11InputLayout *layout = NULL;
  ID3D11Buffer *vb = NULL, *cb = NULL;
  ID3D11Query *fence = NULL;
  ID3D11BlendState *blend = NULL;
  IDXGIDevice *dxgi_dev = NULL;
  IDXGIAdapter *adapter = NULL;
  D3D_FEATURE_LEVEL got = 0;
  const gbe_ps_variant *variant = NULL;
  const char *anchor = "submit-only";
  HWND hwnd;
  HRESULT hr;
  char buf[512];
  UINT stride = (UINT)sizeof(gfx_vertex), offset = 0;
  double t0, t1, tsub, shown;
  int i, d, iters_used = 0;

  static const D3D_FEATURE_LEVEL levels[] = {
    D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0,
    D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0,
    D3D_FEATURE_LEVEL_9_3,  D3D_FEATURE_LEVEL_9_2, D3D_FEATURE_LEVEL_9_1,
  };

  gfx_parse(argc, argv, &o);
  gfx_begin("d3d11", &o);

  lib = LoadLibraryA("d3d11.dll");
  if (!lib) gfx_fail("d3d11.dll did not load");
  create = (pfn_create11)(void *)GetProcAddress(lib, "D3D11CreateDeviceAndSwapChain");
  if (!create) gfx_fail("D3D11CreateDeviceAndSwapChain missing");

  hwnd = gfx_window("gbe d3d11 probe", o.width, o.height);
  shown = gfx_now_ms();

  memset(&sd, 0, sizeof(sd));
  sd.BufferCount = 2;
  sd.BufferDesc.Width = o.width;
  sd.BufferDesc.Height = o.height;
  sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sd.OutputWindow = hwnd;
  sd.SampleDesc.Count = 1;
  sd.Windowed = TRUE;
  sd.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;

  hr = create(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, levels,
              (UINT)(sizeof(levels) / sizeof(levels[0])), D3D11_SDK_VERSION,
              &sd, &swap, &dev, &got, &ctx);
  if (FAILED(hr) || !dev || !swap) {
    snprintf(buf, sizeof(buf), "D3D11CreateDeviceAndSwapChain hr=0x%08lx", (unsigned long)hr);
    gfx_fail(buf);
  }
  snprintf(buf, sizeof(buf), "%x_%x", (unsigned)(got >> 12) & 0xf, (unsigned)(got >> 8) & 0xf);
  gfx_info("feature-level", buf);
  gfx_info("device-created", "ok");

  if (SUCCEEDED(ID3D11Device_QueryInterface(dev, &IID_IDXGIDevice, (void **)&dxgi_dev)) &&
      SUCCEEDED(IDXGIDevice_GetAdapter(dxgi_dev, &adapter))) {
    DXGI_ADAPTER_DESC ad;
    if (SUCCEEDED(IDXGIAdapter_GetDesc(adapter, &ad))) {
      WideCharToMultiByte(CP_UTF8, 0, ad.Description, -1, buf, sizeof(buf), NULL, NULL);
      gfx_info("adapter", buf);
      snprintf(buf, sizeof(buf), "%04x", (unsigned)ad.VendorId);
      gfx_info("adapter-vendor", buf);
    }
    IDXGIAdapter_Release(adapter);
    IDXGIDevice_Release(dxgi_dev);
  }

  /* Only the shaded workload is anchored; see d3d9probe.c. */
  if (o.draws > 0) {
    D3D11_QUERY_DESC qd;
    memset(&qd, 0, sizeof(qd));
    qd.Query = D3D11_QUERY_EVENT;
    if (SUCCEEDED(ID3D11Device_CreateQuery(dev, &qd, &fence)) && fence)
      anchor = "event-query";
    else
      anchor = "none";
  }

  if (o.offscreen) {
    D3D11_TEXTURE2D_DESC td;
    memset(&td, 0, sizeof(td));
    td.Width = (UINT)o.width; td.Height = (UINT)o.height;
    td.MipLevels = 1; td.ArraySize = 1;
    td.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    td.SampleDesc.Count = 1;
    td.Usage = D3D11_USAGE_DEFAULT;
    td.BindFlags = D3D11_BIND_RENDER_TARGET;
    if (o.draws == 0) gfx_fail("--offscreen needs a shaded workload; pass --draws N");
    hr = ID3D11Device_CreateTexture2D(dev, &td, NULL, &offscreen);
    if (FAILED(hr)) gfx_fail("CreateTexture2D(offscreen)");
    hr = ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)offscreen, NULL, &rtv);
    if (FAILED(hr)) gfx_fail("CreateRenderTargetView(offscreen)");
  } else {
    hr = IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&back);
    if (FAILED(hr)) gfx_fail("GetBuffer");
    hr = ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)back, NULL, &rtv);
    if (FAILED(hr)) gfx_fail("CreateRenderTargetView");
  }

  if (o.draws > 0) {
    D3D11_BUFFER_DESC bd;
    D3D11_SUBRESOURCE_DATA init;
    D3D11_VIEWPORT vp;

    variant = gbe_ps_pick(gbe_ps_sm4, o.pixel_iters);
    iters_used = variant->iters;

    hr = ID3D11Device_CreateVertexShader(dev, gbe_vs_sm4, sizeof(gbe_vs_sm4), NULL, &vs);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateVertexShader(vs_4_0) hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
    hr = ID3D11Device_CreatePixelShader(dev, variant->code, variant->size, NULL, &ps);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreatePixelShader(ps_4_0, %d iterations) hr=0x%08lx",
               variant->iters, (unsigned long)hr);
      gfx_fail(buf);
    }
    gfx_info("shader-ps-sha256", variant->sha256);

    hr = ID3D11Device_CreateInputLayout(dev, d3d11_layout, 2, gbe_vs_sm4,
                                        sizeof(gbe_vs_sm4), &layout);
    if (FAILED(hr)) gfx_fail("CreateInputLayout");

    memset(&bd, 0, sizeof(bd));
    bd.ByteWidth = (UINT)sizeof(gfx_quad);
    bd.Usage = D3D11_USAGE_IMMUTABLE;
    bd.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    memset(&init, 0, sizeof(init));
    init.pSysMem = gfx_quad;
    if (FAILED(ID3D11Device_CreateBuffer(dev, &bd, &init, &vb))) gfx_fail("CreateBuffer(vertex)");

    memset(&bd, 0, sizeof(bd));
    bd.ByteWidth = 16;                       /* one float4, cbuffer minimum */
    bd.Usage = D3D11_USAGE_DEFAULT;
    bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    if (FAILED(ID3D11Device_CreateBuffer(dev, &bd, NULL, &cb))) gfx_fail("CreateBuffer(constant)");

    {
      /* Additive blending, for the reason spelled out in d3d9probe.c: opaque
       * overdraw is discarded by this host's tile-based GPU, so an unblended
       * draw loop does not shade the pixels it claims to. */
      D3D11_BLEND_DESC bs;
      memset(&bs, 0, sizeof(bs));
      bs.RenderTarget[0].BlendEnable = TRUE;
      bs.RenderTarget[0].SrcBlend = D3D11_BLEND_ONE;
      bs.RenderTarget[0].DestBlend = D3D11_BLEND_ONE;
      bs.RenderTarget[0].BlendOp = D3D11_BLEND_OP_ADD;
      bs.RenderTarget[0].SrcBlendAlpha = D3D11_BLEND_ONE;
      bs.RenderTarget[0].DestBlendAlpha = D3D11_BLEND_ONE;
      bs.RenderTarget[0].BlendOpAlpha = D3D11_BLEND_OP_ADD;
      bs.RenderTarget[0].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
      if (FAILED(ID3D11Device_CreateBlendState(dev, &bs, &blend)))
        gfx_fail("CreateBlendState");
      ID3D11DeviceContext_OMSetBlendState(ctx, blend, NULL, 0xffffffff);
    }

    memset(&vp, 0, sizeof(vp));
    vp.Width = (FLOAT)o.width; vp.Height = (FLOAT)o.height; vp.MaxDepth = 1.0f;
    ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
    ID3D11DeviceContext_IASetInputLayout(ctx, layout);
    ID3D11DeviceContext_IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &offset);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
    ID3D11DeviceContext_PSSetConstantBuffers(ctx, 0, 1, &cb);
    /* No depth-stencil view is bound and the default state has no depth test;
     * with the blend state above every draw shades every pixel -- the same
     * contract as the D3D9 side. */
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
  }

  gfx_report_workload(&o, iters_used, anchor);

  for (i = 0; i < o.frames; i++) {
    float c[4];
    c[0] = (float)((i * 7) & 0xff) / 255.0f;
    c[1] = (float)((i * 3) & 0xff) / 255.0f;
    c[2] = (float)((i * 11) & 0xff) / 255.0f;
    c[3] = 1.0f;
    gfx_pump();
    t0 = gfx_now_ms();
    ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, c);
    for (d = 0; d < o.draws; d++) {
      float params[4];
      params[0] = 0.01f + (float)(i & 15) * 0.001f;
      params[1] = (float)d / (float)o.draws;
      params[2] = 0.0f; params[3] = 0.0f;
      ID3D11DeviceContext_UpdateSubresource(ctx, (ID3D11Resource *)cb, 0, NULL, params, 0, 0);
      ID3D11DeviceContext_Draw(ctx, 4, 0);
    }
    if (!o.offscreen) {
      hr = IDXGISwapChain_Present(swap, 0, 0);   /* 0 = no vsync; see d3d9probe.c */
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "Present hr=0x%08lx at frame %d", (unsigned long)hr, i);
        gfx_fail(buf);
      }
    }
    tsub = gfx_now_ms();
    if (fence) {
      HRESULT query_hr;
      ID3D11DeviceContext_End(ctx, (ID3D11Asynchronous *)fence);
      ID3D11DeviceContext_Flush(ctx);
      do {
        query_hr = ID3D11DeviceContext_GetData(ctx, (ID3D11Asynchronous *)fence,
                                               NULL, 0, 0);
      } while (query_hr == S_FALSE);
      if (query_hr != S_OK) {
        snprintf(buf, sizeof(buf), "event-query GetData hr=0x%08lx at frame %d",
                 (unsigned long)query_hr, i);
        gfx_fail(buf);
      }
    }
    t1 = gfx_now_ms();
    gfx_times[i]  = t1 - t0;
    gfx_submit[i] = tsub - t0;
    gfx_wait[i]   = t1 - tsub;
    gfx_stamp[i]  = t1;
    if (i == 0) printf("probe: first-frame-ms=%.4f\n", t1 - shown);
  }

  gfx_report(o.frames, o.warmup);
  if (fence) ID3D11Query_Release(fence);
  if (blend) ID3D11BlendState_Release(blend);
  if (cb) ID3D11Buffer_Release(cb);
  if (vb) ID3D11Buffer_Release(vb);
  if (layout) ID3D11InputLayout_Release(layout);
  if (ps) ID3D11PixelShader_Release(ps);
  if (vs) ID3D11VertexShader_Release(vs);
  ID3D11RenderTargetView_Release(rtv);
  if (offscreen) ID3D11Texture2D_Release(offscreen);
  if (back) ID3D11Texture2D_Release(back);
  ID3D11DeviceContext_Release(ctx);
  IDXGISwapChain_Release(swap);
  ID3D11Device_Release(dev);
  DestroyWindow(hwnd);
  gfx_end();
  return PROBE_DONE;
}
